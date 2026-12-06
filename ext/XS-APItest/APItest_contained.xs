MODULE = XS::APItest            PACKAGE = XS::APItest::contained

void
call(sub, ...)
        SV *sub
    ALIAS:
        call_exit_now = 1
        call_as_fork_hook = 2
        call_as_fork_sub_body = 3
    PREINIT:
        AV *args;
        I32 i;
    PPCODE:
        args = MUTABLE_AV(sv_2mortal(MUTABLE_SV(newAV())));
        for (i = 1; i < items; i++)
            av_push(args, newSVsv(ST(i)));
        PUTBACK;
        (void)call_sv_contained(sub, G_LIST | G_EVAL, AvARRAY(args),
                                items - 1,
                                ix == 1 ? PERL_CALL_CONTAINED_EXIT_NOW
                              : ix == 2 ? PERL_CALL_CONTAINED_KIND(PERL_CONTAINED_FORK_HOOK)
                              : ix == 3 ? PERL_CALL_CONTAINED_KIND(PERL_CONTAINED_FORK_SUB_BODY)
                              : 0);
        SPAGAIN;
