MODULE = XS::APItest            PACKAGE = XS::APItest::contained

void
call(sub, ...)
        SV *sub
    ALIAS:
        call_exit_now = 1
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
                                ix ? PERL_CALL_CONTAINED_EXIT_NOW : 0);
        SPAGAIN;
