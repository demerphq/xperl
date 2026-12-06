MODULE = XS::APItest            PACKAGE = XS::APItest::die_and_exit

void
die_and_exit(exception, code, normal = 0)
        SV *exception
        int code
        bool normal
    CODE:
        die_and_exit(exception, code, normal ? PERL_DIE_AND_EXIT_NORMAL : 0);
