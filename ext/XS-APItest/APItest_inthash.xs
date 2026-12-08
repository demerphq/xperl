MODULE = XS::APItest            PACKAGE = XS::APItest::inthash

void
inthash_reset(UV size)
    PPCODE:
        inthash_free(apitest_inthash);
        apitest_inthash = inthash_new_size(size);

void
inthash_release()
    PPCODE:
        inthash_free(apitest_inthash);
        apitest_inthash = NULL;

void
inthash_store(UV key, IV value)
    PPCODE:
        (void)inthash_store(apitest_inthash_table(aTHX), key, INT2PTR(void *, value));

void
inthash_fetch(UV key)
    PPCODE:
    {
        INTHASH_ENTRY_t * const entry = inthash_find(apitest_inthash_table(aTHX), key);
        if (entry)
            mXPUSHi(PTR2IV(entry->value));
    }

void
inthash_delete(UV key)
    PPCODE:
    {
        void *value;
        if (inthash_delete(apitest_inthash_table(aTHX), key, &value))
            mXPUSHi(PTR2IV(value));
    }

UV
inthash_count()
    CODE:
        RETVAL = inthash_count(apitest_inthash_table(aTHX));
    OUTPUT:
        RETVAL

UV
inthash_slots()
    CODE:
        RETVAL = apitest_inthash_table(aTHX)->index
                 ? apitest_inthash_table(aTHX)->mask + 1 : 0;
    OUTPUT:
        RETVAL

void
inthash_clear()
    PPCODE:
        inthash_clear(apitest_inthash_table(aTHX));

void
inthash_check()
    PPCODE:
    {
        const char * const problem = apitest_inthash_check(aTHX_ apitest_inthash_table(aTHX));
        if (problem)
            XPUSHs(sv_2mortal(newSVpv(problem, 0)));
    }

=pod

Returns a missing key that probes from an empty slot with the lowest
possible tag. See apitest_inthash_edge_key.

=cut

UV
inthash_edge_key()
    CODE:
        RETVAL = apitest_inthash_edge_key(apitest_inthash_table(aTHX));
    OUTPUT:
        RETVAL

=pod

Walks the table and returns the keys in the order visited. When delete_every
is positive, deletes every delete_every-th entry as the iterator returns it.

=cut

void
inthash_walk(UV delete_every)
    PPCODE:
    {
        INTHASH_t * const table = apitest_inthash_table(aTHX);
        INTHASH_ITER_t iter;
        INTHASH_ENTRY_t *entry;
        UV seen = 0;

        inthash_iter_init(table, &iter);
        while ((entry = inthash_iter_next(&iter))) {
            const UV key = entry->key;
            mXPUSHu(key);
            if (delete_every && ++seen % delete_every == 0)
                (void)inthash_delete(table, key, NULL);
        }
    }

=pod

Starts a walk, then stores key (when store is true) or deletes it after the
first entry the walk returns, and continues the walk. Returns the number
of entries visited; the table should croak instead.

=cut

UV
inthash_walk_mutate(UV key, bool store)
    CODE:
    {
        INTHASH_t * const table = apitest_inthash_table(aTHX);
        INTHASH_ITER_t iter;
        INTHASH_ENTRY_t *entry;
        RETVAL = 0;
        inthash_iter_init(table, &iter);
        while ((entry = inthash_iter_next(&iter))) {
            if (!RETVAL++) {
                if (store)
                    (void)inthash_store(table, key, NULL);
                else
                    (void)inthash_delete(table, key, NULL);
            }
        }
    }
    OUTPUT:
        RETVAL

=pod

Clears the table after the first entry a walk returns, and continues the
walk. The table should croak.

=cut

void
inthash_walk_clear()
    PPCODE:
    {
        INTHASH_t * const table = apitest_inthash_table(aTHX);
        INTHASH_ITER_t iter;
        bool first = TRUE;
        inthash_iter_init(table, &iter);
        while (inthash_iter_next(&iter)) {
            if (first)
                inthash_clear(table);
            first = FALSE;
        }
    }

=pod

Finds or adds key, storing value if it was added. Returns whether it was
added.

=cut

bool
inthash_lvalue(UV key, IV value)
    CODE:
    {
        INTHASH_ENTRY_t * const entry
            = inthash_lvalue(apitest_inthash_table(aTHX), key, &RETVAL);
        if (RETVAL)
            entry->value = INT2PTR(void *, value);
    }
    OUTPUT:
        RETVAL
