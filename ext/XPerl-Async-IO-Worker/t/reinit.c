#include "EXTERN.h"
#include "perl.h"
#include "XSUB.h"

EXTERN_C void boot_DynaLoader(pTHX_ CV *cv);

static void
xs_init(pTHX)
{
    newXS("DynaLoader::boot_DynaLoader", boot_DynaLoader, __FILE__);
}

int
main(int argc, char **argv, char **env)
{
    int iteration;
    if (argc != 2) return 2;
    PERL_SYS_INIT3(&argc, &argv, &env);
    for (iteration = 0; iteration < 2; ++iteration) {
        PerlInterpreter *my_perl = perl_alloc();
        char program[] = "";
        char option[] = "-e";
        char code[] = "use XPerl::Async::IO::Worker; "
            "print XPerl::Async::IO::Worker::_notification_fd() >= 0 ? qq(open\\n) : qq(closed\\n);";
        char *arguments[] = {program, argv[1], option, code, NULL};
        PERL_SET_CONTEXT(my_perl);
        perl_construct(my_perl);
        PL_exit_flags |= PERL_EXIT_DESTRUCT_END;
        if (perl_parse(my_perl, xs_init, 4, arguments, NULL)) return 1;
        if (perl_run(my_perl)) return 1;
        PL_perl_destruct_level = 2;
        perl_destruct(my_perl);
        perl_free(my_perl);
    }
    PERL_SYS_TERM();
    return 0;
}
