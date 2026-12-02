#define PERL_NO_GET_CONTEXT
#include "EXTERN.h"
#include "perl.h"
#include "XSUB.h"
#include <dirent.h>
#include <pthread.h>
#include <sched.h>
#include <stddef.h>

EXTERN_C void boot_DynaLoader(pTHX_ CV *cv);

static void
xs_init(pTHX)
{
    newXS("DynaLoader::boot_DynaLoader", boot_DynaLoader, __FILE__);
}

static const char context_source[] =
    "use XPerl::Task::Backend::Libuv; "
    "pipe(our $reader, our $writer) or die $!; "
    "our $stream = XPerl::Task::Backend::Libuv::adopt_duplicate($reader, 1); "
    "our $id = XPerl::Task::Backend::Libuv::_next_id(); "
    "XPerl::Task::Backend::Libuv::_submit($id, $stream->{id}, 1, 1, -1);";

struct context_arguments {
    char program[1], option[3], code[sizeof(context_source)];
    char *values[6];
};

static PerlInterpreter *
create_context(char *core_option, char *proof_option)
{
    PerlInterpreter *my_perl = perl_alloc();
    struct context_arguments *arguments = calloc(1, sizeof(*arguments));
    if (!my_perl || !arguments) abort();
    memcpy(arguments->option, "-e", 3);
    memcpy(arguments->code, context_source, sizeof(context_source));
    arguments->values[0] = arguments->program;
    arguments->values[1] = core_option;
    arguments->values[2] = proof_option;
    arguments->values[3] = arguments->option;
    arguments->values[4] = arguments->code;
    PERL_SET_CONTEXT(my_perl);
    perl_construct(my_perl);
    PL_exit_flags |= PERL_EXIT_DESTRUCT_END;
    if (perl_parse(my_perl, xs_init, 5, arguments->values, NULL) || perl_run(my_perl)) abort();
    return my_perl;
}

static void
destroy_context(PerlInterpreter *my_perl)
{
    struct context_arguments *arguments;
    PERL_SET_CONTEXT(my_perl);
    /* perl_parse retains argv. Its storage follows the interpreter, even
     * when a different thread performs the final destruction. */
    arguments = (struct context_arguments *)
        ((char *)PL_origargv - offsetof(struct context_arguments, values));
    assert(PL_origargc == 5 && !strcmp(PL_origargv[3], "-e")
           && !strcmp(PL_origargv[4], context_source));
    PL_perl_destruct_level = 2;
    perl_destruct(my_perl);
    perl_free(my_perl);
    free(arguments);
}

static int
count_descriptors(void)
{
    DIR *directory = opendir("/proc/self/fd");
    struct dirent *entry;
    int count = 0;
    if (!directory) { perror("opendir"); abort(); }
    errno = 0;
    while ((entry = readdir(directory))) {
        if (entry->d_name[0] != '.') ++count;
    }
    if (errno) { perror("readdir"); abort(); }
    if (closedir(directory)) { perror("closedir"); abort(); }
    return count;
}

static void *
foreign_destroy(void *context)
{
    destroy_context((PerlInterpreter *)context);
    return NULL;
}

static PerlInterpreter *
create_busy_context(char **arguments)
{
    PerlInterpreter *my_perl = create_context(arguments[1], arguments[2]);
    eval_pv(arguments[3], TRUE);
    return my_perl;
}

struct owner_test {
    char **arguments;
    int failed;
};

static void *
run_owner(void *data)
{
    struct owner_test *test = (struct owner_test *)data;
    char **arguments = test->arguments;
    PerlInterpreter *my_perl = create_context(arguments[1], arguments[2]);
    int expected = count_descriptors();
    int iteration;

    for (iteration = 1; iteration <= 4; ++iteration) {
        pthread_t destroyer;
        int actual;
        PerlInterpreter *other = create_busy_context(arguments);
        /* The destroyer has exclusive use of the other interpreter. Join
         * before measuring so its remaining descriptors belong to services
         * that survived destruction. The creator and its own loop are live. */
        PERL_SET_CONTEXT(my_perl);
        if (pthread_create(&destroyer, NULL, foreign_destroy, other)) abort();
        if (pthread_join(destroyer, NULL)) abort();
        actual = count_descriptors();
        if (actual != expected) {
            fprintf(stderr, "foreign destruction %d: expected %d descriptors, found %d\n",
                    iteration, expected, actual);
            test->failed = 1;
        }
        eval_pv("our $sequence; $sequence //= 0; my $byte = chr(65 + $sequence++);"
                "syswrite($writer, $byte) == 1 or die 'survivor write failed';"
                "XPerl::Task::Backend::Libuv::_pump(0);"
                "my ($row) = @{XPerl::Task::Backend::Libuv::_events()};"
                "die 'survivor read failed' unless $row && $row->[0] == $id"
                " && !$row->[1] && $row->[2] eq $byte;"
                "XPerl::Task::Backend::Libuv::_release($id, 0);"
                "die 'survivor acceptance failed' unless XPerl::Task::_run("
                "XPerl::Task::Backend::Libuv::read_task($stream, 1)) eq $byte;"
                "$id = XPerl::Task::Backend::Libuv::_next_id();"
                "XPerl::Task::Backend::Libuv::_submit($id, $stream->{id}, 1, 1, -1);"
                "die 'survivor read is not parked' unless XPerl::Task::Backend::Libuv::_stats()->[1] == 1;", TRUE);
    }
    destroy_context(my_perl);
    return NULL;
}

static int
foreign_teardown(char **arguments)
{
    struct owner_test test = {arguments, 0};
    pthread_t owner;
    int expected, actual;
    /* Load both the extensions and their process-wide resources before
     * taking the baseline for the owner thread's complete lifetime. */
    destroy_context(create_busy_context(arguments));
    expected = count_descriptors();
    if (pthread_create(&owner, NULL, run_owner, &test)) abort();
    if (pthread_join(owner, NULL)) abort();
    actual = count_descriptors();
    if (actual != expected) {
        fprintf(stderr, "after owner exit: expected %d descriptors, found %d\n",
                expected, actual);
        test.failed = 1;
    }
    return test.failed;
}

struct exit_test {
    char **arguments;
    pthread_barrier_t created;
    PerlInterpreter *contexts[4];
    int three_context_fds;
};

static void *
create_for_thread_exit(void *data)
{
    struct exit_test *test = (struct exit_test *)data;
    PerlInterpreter *my_perl;
    int i;
    for (i = 0; i < 4; ++i) {
        if (i == 3) test->three_context_fds = count_descriptors();
        my_perl = create_context(test->arguments[1], test->arguments[2]);
        test->contexts[i] = my_perl;
    }
    eval_pv("XPerl::Async::IO::UV::_test_pause_owner_exit()", TRUE);
    pthread_barrier_wait(&test->created);
    return NULL;
}

static int
paused_owner_exit(char **arguments)
{
    struct exit_test test;
    PerlInterpreter *my_perl = create_context(arguments[1], arguments[2]);
    int baseline = count_descriptors();
    int iteration, failed = 0;
    test.arguments = arguments;
    if (pthread_barrier_init(&test.created, NULL, 2)) abort();
    /* Catch a deadlock if thread exit holds the owner lock during its pause. */
    alarm(60);
    for (iteration = 1; iteration <= 8; ++iteration) {
        pthread_t owner;
        int actual;
        if (pthread_create(&owner, NULL, create_for_thread_exit, &test)) abort();
        pthread_barrier_wait(&test.created);
        while (SvIV(eval_pv("XPerl::Async::IO::UV::_test_owner_exit_state()", TRUE)) != 1)
            sched_yield();

        /* Exit has claimed context 3, leaving 2, 1, 0 on its list. Remove
         * the middle entry and check that its descriptors close during the
         * pause. Context 3 can then lose its interpreter reference while
         * the exit callback holds its cleanup reference. */
        destroy_context(test.contexts[1]);
        actual = count_descriptors();
        if (actual != test.three_context_fds) {
            fprintf(stderr, "middle unlink %d: expected %d descriptors, found %d\n",
                    iteration, test.three_context_fds, actual);
            failed = 1;
        }
        destroy_context(test.contexts[3]);
        destroy_context(test.contexts[0]);
        PERL_SET_CONTEXT(my_perl);
        eval_pv("XPerl::Async::IO::UV::_test_release_owner_exit()", TRUE);
        if (pthread_join(owner, NULL)) abort();
        destroy_context(test.contexts[2]);
        PERL_SET_CONTEXT(my_perl);
        actual = count_descriptors();
        if (actual != baseline) {
            fprintf(stderr, "after exit race %d: expected %d descriptors, found %d\n",
                    iteration, baseline, actual);
            failed = 1;
        }
    }
    alarm(0);
    if (pthread_barrier_destroy(&test.created)) abort();
    destroy_context(my_perl);
    return failed;
}

int
main(int argc, char **argv, char **env)
{
    int iteration;
#ifndef MULTIPLICITY
    fputs("simultaneous interpreter proof requires MULTIPLICITY\n", stderr);
    return 77;
#endif
    if (argc != 3 && argc != 4) return 2;
    PERL_SYS_INIT3(&argc, &argv, &env);
    if (argc == 4) {
        int failed = strEQ(argv[3], "--paused-owner-exit")
            ? paused_owner_exit(argv) : foreign_teardown(argv);
        PERL_SYS_TERM();
        return failed;
    }
    for (iteration = 0; iteration < 8; ++iteration) {
        PerlInterpreter *first = create_context(argv[1], argv[2]);
        PerlInterpreter *second = create_context(argv[1], argv[2]);
        PerlInterpreter *my_perl = iteration % 2 ? first : second;
        destroy_context(iteration % 2 ? second : first);
        PERL_SET_CONTEXT(my_perl);
        eval_pv("die 'other loop was damaged' unless XPerl::Task::Backend::Libuv::_stats()->[1] == 1", TRUE);
        destroy_context(my_perl);
    }
    PERL_SYS_TERM();
    puts("independent loops survive repeated interpreter teardown");
    return 0;
}
