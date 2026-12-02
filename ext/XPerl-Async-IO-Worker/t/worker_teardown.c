#define PERL_NO_GET_CONTEXT
#include "EXTERN.h"
#include "perl.h"
#include "XSUB.h"
#include <dlfcn.h>
#include <poll.h>
#include <unistd.h>

EXTERN_C void boot_DynaLoader(pTHX_ CV *cv);

static void
xs_init(pTHX)
{
    newXS("DynaLoader::boot_DynaLoader", boot_DynaLoader, __FILE__);
}

struct context_arguments {
    char name[1], option[3];
    char *values[5];
};

static PerlInterpreter *
start_context(struct context_arguments *arguments, char *include, char *code)
{
    PerlInterpreter *my_perl = perl_alloc();
    strcpy(arguments->option, "-e");
    arguments->values[0] = arguments->name;
    arguments->values[1] = include;
    arguments->values[2] = arguments->option;
    arguments->values[3] = code;
    if (!my_perl) abort();
    PERL_SET_CONTEXT(my_perl);
    perl_construct(my_perl);
    PL_exit_flags |= PERL_EXIT_DESTRUCT_END;
    if (perl_parse(my_perl, xs_init, 4, arguments->values, NULL) || perl_run(my_perl))
        abort();
    return my_perl;
}

static void
destroy_context(PerlInterpreter *my_perl)
{
    PERL_SET_CONTEXT(my_perl);
    PL_perl_destruct_level = 2;
    perl_destruct(my_perl);
    perl_free(my_perl);
}

int
main(int argc, char **argv, char **env)
{
    int ready[2], release[2], notification, service;
    char number[32], byte;
    struct pollfd watch;
    /* perl_parse retains its argument vector through destruction. */
    struct context_arguments first_arguments = {0}, second_arguments = {0};
    PerlInterpreter *my_perl;
    char first[] =
        "use async; no warnings 'experimental::builtin'; "
        "use XPerl::Async::IO::DNS; use XPerl::Async::IO::Worker; "
        "use Socket qw(SOCK_STREAM AI_NUMERICHOST AI_NUMERICSERV); "
        "async sub main () { "
        "my $task = XPerl::Async::IO::DNS->resolve('xperl-delayed-resolver.invalid', '443', "
        "{socktype => SOCK_STREAM, flags => AI_NUMERICHOST|AI_NUMERICSERV}); "
        "open my $ready, '<&', $ENV{XPERL_RESOLVER_READY_READ_FD} or die $!; "
        "await XPerl::Async::IO->_readable($ready, 5); "
        "$task->cancel; eval { await $task }; "
        "die 'lookup was not cancelled' unless ref($@) && "
        "$@->contents->[0]->code eq 'ERROR_ASYNC_TASK_CANCELLED'; "
        "} run(main()); "
        "die 'expected a native event service' unless XPerl::Async::IO::UV::_has_service();";
    char second[] =
        "use async; no warnings 'experimental::builtin'; "
        "use XPerl::Async::IO::DNS; use XPerl::Async::IO::Disk; "
        "use XPerl::Task::Backend::Libuv; XPerl::Async::IO::UV::_stats(); "
        "my $rows = run(XPerl::Async::IO::DNS->resolve('127.0.0.1', '443')); "
        "die 'new interpreter lookup failed' unless @$rows; "
        "die 'new interpreter disk read failed' unless "
        "run(XPerl::Async::IO::Disk->read_at($ENV{XPERL_REPLACEMENT_FILE}, 0, 8, 5)) eq '#!./perl';";
    char first_disk[] =
        "use XPerl::Async::IO::Worker; use XPerl::Task::Backend::Libuv; use Time::HiRes (); "
        "my $id = XPerl::Async::IO::Worker::_submit_fd(10, $ENV{XPERL_WORKER_RELEASE_FD}, 0, 1) // die $!; "
        "my $end = Time::HiRes::time() + 5; "
        "while (XPerl::Async::IO::Worker::_debug_state()->{active} != $id) { "
        "die 'worker did not start' if Time::HiRes::time() > $end; Time::HiRes::sleep(.001); } "
        "XPerl::Async::IO::UV::_watch(XPerl::Async::IO::UV::_next_id(), XPerl::Async::IO::Worker::_notification_fd(), 1);";
    if (argc != 3 || (strcmp(argv[2], "disk") && strcmp(argv[2], "dns"))) return 2;
    service = strcmp(argv[2], "disk") ? 1 : 0;
    if (service && !dlsym(RTLD_DEFAULT, "xperl_delayed_resolver_probe")) return 2;
    alarm(15);
    if (pipe(ready) || pipe(release)) return 3;
    snprintf(number, sizeof number, "%d", ready[1]);
    if (setenv("XPERL_RESOLVER_READY_FD", number, 1)) return 3;
    snprintf(number, sizeof number, "%d", ready[0]);
    if (setenv("XPERL_RESOLVER_READY_READ_FD", number, 1)) return 3;
    snprintf(number, sizeof number, "%d", release[0]);
    if (setenv("XPERL_WORKER_RELEASE_FD", number, 1)) return 3;
    PERL_SYS_INIT3(&argc, &argv, &env);
    my_perl = start_context(&first_arguments, argv[1], service ? first : first_disk);
    if (service && read(ready[0], &byte, 1) != 1) abort();
    notification = dup(SvIV(eval_pv(service
        ? "XPerl::Async::IO::Worker::_notification_fd(1)"
        : "XPerl::Async::IO::Worker::_notification_fd()", TRUE)));
    if (notification < 0) abort();
    destroy_context(my_perl);

    /* The old worker is blocked in native code. A fresh interpreter must
     * run before it returns, and must survive its eventual retirement. */
    my_perl = start_context(&second_arguments, argv[1], second);
    watch.fd = notification;
    watch.events = POLLIN | POLLHUP;
    if (poll(&watch, 1, 0) < 0 || (watch.revents & POLLHUP)) abort();
    if (write(release[1], "x", 1) != 1) abort();
    for (;;) {
        ssize_t count;
        if (poll(&watch, 1, 3000) <= 0) abort();
        count = read(notification, &byte, 1);
        if (count == 0) break;
        if (count < 0 && errno != EAGAIN && errno != EINTR) abort();
    }
    eval_pv("use async; no warnings 'experimental::builtin'; "
            "die 'later lookup failed' unless @{run(XPerl::Async::IO::DNS->resolve('127.0.0.1', '80'))}; "
            "die 'later disk read failed' unless "
            "run(XPerl::Async::IO::Disk->read_at($ENV{XPERL_REPLACEMENT_FILE}, 0, 8, 5)) eq '#!./perl';", TRUE);
    destroy_context(my_perl);
    close(notification);
    close(ready[0]); close(ready[1]);
    close(release[0]); close(release[1]);
    PERL_SYS_TERM();
    puts(service ? "late DNS completion survives interpreter replacement"
                 : "late disk completion survives interpreter replacement");
    return 0;
}
