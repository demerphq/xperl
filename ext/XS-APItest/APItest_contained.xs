MODULE = XS::APItest            PACKAGE = XS::APItest::contained

void
call(sub, ...)
        SV *sub
    ALIAS:
        call_trap_exit = 1
    PREINIT:
        AV *args;
        SSize_t count;
        bool exited = FALSE;
        I32 i;
    PPCODE:
        args = MUTABLE_AV(sv_2mortal(MUTABLE_SV(newAV())));
        for (i = 1; i < items; i++)
            av_push(args, newSVsv(ST(i)));
        PUTBACK;
        count = call_sv_contained(sub, G_LIST | G_EVAL, AvARRAY(args),
                                  items - 1, ix ? &exited : NULL);
        if (exited) {
            /* The stacks are gone; end the process as fork code would. */
            PerlIO_printf(PerlIO_stdout(), "exited with %d\n", (int)STATUS_EXIT);
            PerlIO_flush(PerlIO_stdout());
            PerlProc__exit(STATUS_EXIT);
        }
        SPAGAIN;
        PERL_UNUSED_VAR(count);
