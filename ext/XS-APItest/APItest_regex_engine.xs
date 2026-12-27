MODULE = XS::APItest            PACKAGE = XS::APItest

IV
fake_regex_engine(bool has_op_comp = false)
    CODE:
        /* for $^H{regcomp} */
        RETVAL = PTR2IV(has_op_comp ? &fake_regex_engine_op_comp
                                    : &fake_regex_engine_plain);
    OUTPUT:
        RETVAL
