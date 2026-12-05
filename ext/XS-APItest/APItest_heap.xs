MODULE = XS::APItest            PACKAGE = XS::APItest::heap

void
heap_reset(AV *keys)
    PPCODE:
    {
        const SSize_t n = av_count(keys);

        apitest_heap_free();
        apitest_heap_die_after = 0;
        Newxz(apitest_heap_elems, n ? n : 1, apitest_heap_elem);
        Newxz(apitest_heap_base, n ? n : 1, void *);
        apitest_heap_n = n;

        for (SSize_t i = 0; i < n; i++) {
            SV **svp = av_fetch(keys, i, 0);

            apitest_heap_elems[i].key = svp ? SvIV(*svp) : 0;
            apitest_heap_elems[i].index = -1;
        }
    }

void
heap_die_after(IV n)
    PPCODE:
        apitest_heap_die_after = n;

void
heap_push(IV key)
    PPCODE:
    {
        SSize_t i;

        /* Push the first element with this key that is not in the heap. */
        for (i = 0; i < apitest_heap_n; i++) {
            if (apitest_heap_elems[i].key == key && apitest_heap_elems[i].index < 0)
                break;
        }
        if (i == apitest_heap_n)
            croak("heap test has no free element with key %" IVdf, key);

        heap_push(apitest_heap_base, &apitest_heap_count,
                  &apitest_heap_elems[i], &apitest_heap_ops);
    }

void
heap_load_all()
    PPCODE:
    {
        /* Store every element unordered, then heapify. */
        for (SSize_t i = 0; i < apitest_heap_n; i++) {
            apitest_heap_base[i] = &apitest_heap_elems[i];
            apitest_heap_elems[i].index = i;
        }
        apitest_heap_count = apitest_heap_n;
        heap_heapify(apitest_heap_base, apitest_heap_count, &apitest_heap_ops);
    }

void
heap_heapify()
    PPCODE:
        heap_heapify(apitest_heap_base, apitest_heap_count, &apitest_heap_ops);

void
heap_pop()
    PPCODE:
    {
        apitest_heap_elem *elem;

        if (!apitest_heap_count)
            XSRETURN_EMPTY;

        elem = (apitest_heap_elem *)heap_pop(apitest_heap_base,
                                             &apitest_heap_count,
                                             &apitest_heap_ops);
        if (apitest_heap_base[apitest_heap_count] != elem)
            croak("heap_pop did not leave the element after the heap");

        elem->index = -1;
        mXPUSHi(elem->key);
    }

void
heap_remove(IV key)
    PPCODE:
    {
        apitest_heap_elem *elem = apitest_heap_find(aTHX_ key);
        apitest_heap_elem *got;

        got = (apitest_heap_elem *)heap_remove_at(apitest_heap_base,
                                                  &apitest_heap_count,
                                                  elem->index,
                                                  &apitest_heap_ops);
        if (got != elem || apitest_heap_base[apitest_heap_count] != elem)
            croak("heap_remove_at returned the wrong element");

        elem->index = -1;
        mXPUSHi(elem->key);
    }

void
heap_rekey(IV key, IV new_key)
    PPCODE:
    {
        apitest_heap_elem *elem = apitest_heap_find(aTHX_ key);

        elem->key = new_key;
        heap_adjust_at(apitest_heap_base, apitest_heap_count, elem->index,
                       &apitest_heap_ops);
    }

void
heap_sift(IV index, IV new_key)
    PPCODE:
    {
        /* Change a key and repair with an explicit sift direction. */
        apitest_heap_elem *elem = (apitest_heap_elem *)apitest_heap_base[index];
        const IV old_key = elem->key;

        elem->key = new_key;
        if (new_key < old_key)
            heap_sift_up(apitest_heap_base, index, &apitest_heap_ops);
        else
            heap_sift_down(apitest_heap_base, apitest_heap_count, index,
                           &apitest_heap_ops);
    }

void
heap_state()
    PPCODE:
    {
        /* Return the count, then whether every element is accounted for
         * with a correct index, then whether the heap order holds. */
        bool indexes_ok = TRUE;
        bool ordered = TRUE;
        SSize_t in_heap = 0;

        for (SSize_t i = 0; i < apitest_heap_n; i++) {
            const SSize_t index = apitest_heap_elems[i].index;

            if (index < 0)
                continue;
            in_heap++;
            if (index >= apitest_heap_count
                || apitest_heap_base[index] != &apitest_heap_elems[i])
                indexes_ok = FALSE;
        }
        if (in_heap != apitest_heap_count)
            indexes_ok = FALSE;

        for (SSize_t i = 1; i < apitest_heap_count; i++) {
            const apitest_heap_elem *child  = (apitest_heap_elem *)apitest_heap_base[i];
            const apitest_heap_elem *parent = (apitest_heap_elem *)apitest_heap_base[(i - 1) / 2];

            if (child->key < parent->key)
                ordered = FALSE;
        }

        EXTEND(SP, 3);
        mPUSHi(apitest_heap_count);
        PUSHs(boolSV(indexes_ok));
        PUSHs(boolSV(ordered));
    }

void
heap_sv_compare(SV *a, SV *b)
    PPCODE:
        EXTEND(SP, 2);
        mPUSHi(heap_sv_numcmp(a, b));
        mPUSHi(heap_sv_strcmp(a, b));
