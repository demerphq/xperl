MODULE = XS::APItest            PACKAGE = XS::APItest::sub_index

void
cvs(name)
        const char *name
    PREINIT:
#define APITEST_SUB_INDEX_NAME_(n) #n,
        static const char * const names[] = {
            PERL_SUB_INDEX_NAMES(APITEST_SUB_INDEX_NAME_)
        };
#undef APITEST_SUB_INDEX_NAME_
        U32 id;
        AV *found;
        SSize_t i;
        SSize_t n;
    PPCODE:
        for (id = 0; id < PERL_SUB_INDEX_COUNT; id++)
            if (strEQ(name, names[id]))
                break;
        if (id == PERL_SUB_INDEX_COUNT)
            croak("%s is not an indexed sub name", name);
        found = sub_index_cvs(id, NULL);
        n = av_top_index(found) + 1;
        EXTEND(SP, n);
        for (i = 0; i < n; i++)
            mPUSHs(newRV_inc(AvARRAY(found)[i]));

void
stashes()
    PREINIT:
        AV *found;
        SSize_t i;
        SSize_t n;
    PPCODE:
        found = sub_index_stashes();
        n = av_top_index(found) + 1;
        EXTEND(SP, n);
        for (i = 0; i < n; i++)
            mPUSHs(newSVpv(HvENAME((HV *)AvARRAY(found)[i]), 0));
