MODULE = XS::APItest            PACKAGE = XS::APItest

#ifdef MULTIPLICITY

UV
independent_uniprop_caches(bool construct_both, bool destroy_first, bool fold)
    CODE:
    {
        PerlInterpreter *parent = aTHX;
        PerlInterpreter *interps[2];
        char arg0[] = "";
        char arg1[] = "-e";
        char arg2[] = "0";
        char *args[] = { arg0, arg1, arg2, NULL };
        const char *definitions[] = {
            "sub Shared::IsPolicy { sprintf '%x', ord 'A' }",
            "sub Shared::IsPolicy { sprintf '%x', ord 'B' }"
        };
        const char *probes[] = {
            "my $p = '\\p{Shared::IsPolicy}';"
            "'A' =~ /$p/ && 'B' !~ /$p/",
            "my $p = '\\p{Shared::IsPolicy}';"
            "'B' =~ /$p/ && 'A' !~ /$p/",
            "my $p = '\\p{Shared::IsPolicy}';"
            "'A' =~ /$p/i && 'B' !~ /$p/i",
            "my $p = '\\p{Shared::IsPolicy}';"
            "'B' =~ /$p/i && 'A' !~ /$p/i"
        };
        unsigned int i;
        unsigned int survivor = destroy_first ? 1 : 0;
        UV result = 0;

        for (i = 0; i < 2; i++) {
            interps[i] = perl_alloc();
            PERL_SET_CONTEXT(interps[i]);
            perl_construct(interps[i]);
            perl_parse(interps[i], NULL, 3, args, NULL);
            {
                dTHXa(interps[i]);
                PL_perl_destruct_level = 2;
                eval_pv(definitions[i], TRUE);
                if (!construct_both)
                    eval_pv(probes[i + (fold ? 2 : 0)], TRUE);
            }
        }

        /* Compile afresh on each visit so the property cache is consulted. */
        for (i = 0; i < 3; i++) {
            unsigned int which = i % 2;
            dTHXa(interps[which]);
            PERL_SET_CONTEXT(interps[which]);
            if (SvTRUE(eval_pv(probes[which + (fold ? 2 : 0)], TRUE)))
                result |= (UV)1 << i;
        }

        PERL_SET_CONTEXT(interps[1 - survivor]);
        perl_destruct(interps[1 - survivor]);
        perl_free(interps[1 - survivor]);

        {
            dTHXa(interps[survivor]);
            PERL_SET_CONTEXT(interps[survivor]);
            if (SvTRUE(eval_pv(probes[survivor + (fold ? 2 : 0)], TRUE)))
                result |= (UV)1 << 3;
        }

        perl_destruct(interps[survivor]);
        perl_free(interps[survivor]);
        PERL_SET_CONTEXT(parent);
        RETVAL = result;
    }
    OUTPUT:
        RETVAL

#endif
