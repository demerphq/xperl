/* Support for t/heap.t, which drives the core heap functions directly.
 *
 * The elements are small records holding an integer key and the index the
 * heap last reported for them through the moved callback. The comparator
 * can be told to croak on a given comparison, so the test can check that
 * a sift interrupted at any point leaves every element in the array and
 * every recorded index correct. The state is static because the test runs
 * one scenario at a time in one thread.
 */

typedef struct {
    IV      key;
    SSize_t index;      /* -1 while not in the heap */
} apitest_heap_elem;

static apitest_heap_elem  *apitest_heap_elems;
static void              **apitest_heap_base;
static SSize_t             apitest_heap_n;
static SSize_t             apitest_heap_count;
static IV                  apitest_heap_die_after;

static int
apitest_heap_cmp(pTHX_ void *a, void *b, void *ctx)
{
    const IV x = ((apitest_heap_elem *)a)->key;
    const IV y = ((apitest_heap_elem *)b)->key;

    PERL_UNUSED_ARG(ctx);

    if (apitest_heap_die_after > 0 && --apitest_heap_die_after == 0)
        croak("heap test comparator died");

    return (x > y) - (x < y);
}

static void
apitest_heap_moved(pTHX_ void *elem, SSize_t index, void *ctx)
{
    PERL_UNUSED_CONTEXT;
    PERL_UNUSED_ARG(ctx);

    ((apitest_heap_elem *)elem)->index = index;
}

static const heap_ops apitest_heap_ops = {
    apitest_heap_cmp, apitest_heap_moved, NULL
};

static void
apitest_heap_free(void)
{
    Safefree(apitest_heap_elems);
    Safefree(apitest_heap_base);
    apitest_heap_elems = NULL;
    apitest_heap_base = NULL;
    apitest_heap_n = apitest_heap_count = 0;
}

static apitest_heap_elem *
apitest_heap_find(pTHX_ IV key)
{
    for (SSize_t i = 0; i < apitest_heap_n; i++) {
        if (apitest_heap_elems[i].key == key && apitest_heap_elems[i].index >= 0)
            return &apitest_heap_elems[i];
    }

    croak("heap test has no element with key %" IVdf, key);
}
