MODULE = XS::APItest            PACKAGE = XS::APItest

IV
fake_regex_engine(bool has_op_comp = false)
    CODE:
        /* for $^H{regcomp} */
        RETVAL = PTR2IV(has_op_comp ? &fake_regex_engine_op_comp
                                    : &fake_regex_engine_plain);
    OUTPUT:
        RETVAL

UV
regmatch_slab_count()
    CODE:
        /* How many slabs of backtrack states the interpreter holds */
        RETVAL = PL_regmatch_slab ? PL_regmatch_slab->first->count : 0;
    OUTPUT:
        RETVAL
