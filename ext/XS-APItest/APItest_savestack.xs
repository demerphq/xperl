MODULE = XS::APItest            PACKAGE = XS::APItest::savestack

IV
get_savestack_ix()
    CODE:
        RETVAL = PL_savestack_ix;
    OUTPUT:
        RETVAL

void
leave_pending_cleanup(SV *counter)
    CODE:
        /* Leave a C cleanup pending in the caller's scope, as XS code
         * that runs in a caller's scope can. entersub wraps an XSUB in a
         * scope of its own, so close it, save into the caller's scope,
         * and open a new one for entersub to close. */
        if (!SvROK(counter))
            croak_xs_usage(cv, "\\$count");
        LEAVE;
        SAVEDESTRUCTOR_X(pending_cleanup_run, SvREFCNT_inc_simple_NN(SvRV(counter)));
        ENTER;
