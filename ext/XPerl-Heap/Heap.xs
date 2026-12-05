/* XPerl::Heap - a priority queue of keyed values with handles.
 *
 * The heap is an array of entry pointers ordered by the interpreter's
 * heap functions (heap.c). Each entry holds its key, its value, an
 * insertion sequence number and its current index in the array.
 *
 * Numeric keys are stored as NVs, so the common case compares two doubles
 * without touching an SV or running Perl code. String keys keep their SV
 * and use the core string comparison, which honours overloading. A custom
 * comparison sub is called the way sort calls its block. Ties are broken
 * by the sequence number, so equal keys come out in insertion order.
 *
 * Ownership: the heap object's magic owns the heap struct. Entries are
 * reference counted. The heap holds one count on each entry it contains,
 * and each handle object holds one more. A handle does not keep the heap
 * alive. When the heap goes away, or the entry is popped or removed, the
 * entry's heap pointer is cleared and the handle reports it inactive.
 */

#define PERL_NO_GET_CONTEXT
#define PERL_EXT
#include "EXTERN.h"
#include "perl.h"
#include "XSUB.h"

typedef enum {
    XPH_KEYS_NUM,
    XPH_KEYS_STR,
    XPH_KEYS_CMP
} xph_keys;

typedef struct xph_heap xph_heap;

typedef struct {
    NV        nkey;     /* the key in numeric mode */
    SV       *key;      /* the key in the other modes, else NULL */
    SV       *value;
    UV        seq;      /* insertion order, the tie-break */
    SSize_t   index;    /* slot in heap->entries while active */
    xph_heap *heap;     /* the containing heap, or NULL once removed */
    U32       refcnt;
} xph_entry;

struct xph_heap {
    xph_entry **entries;
    SSize_t     count;
    SSize_t     size;
    UV          next_seq;
    heap_ops    ops;
    xph_keys    keys;
    bool        max;
    /* Set while an operation can run Perl code, to refuse changes from
     * inside a comparison. */
    bool        busy;
    /* Set while a sift is in progress. It stays set if a comparison dies
     * part way through, and the next operation rebuilds the heap order. */
    bool        needs_repair;
    /* The entry insert() is sifting, until its push finishes. */
    xph_entry  *inserting;
    SV         *cmp;    /* the comparison sub in cmp mode */
    GV         *agv;    /* $a and $b in the sub's package */
    GV         *bgv;
};

static int xph_heap_free(pTHX_ SV *sv, MAGIC *mg);
static int xph_handle_free(pTHX_ SV *sv, MAGIC *mg);
#ifdef USE_ITHREADS
static int xph_heap_mg_dup(pTHX_ MAGIC *mg, CLONE_PARAMS *param);
static int xph_handle_mg_dup(pTHX_ MAGIC *mg, CLONE_PARAMS *param);
#else
#  define xph_heap_mg_dup   NULL
#  define xph_handle_mg_dup NULL
#endif

static const MGVTBL xph_heap_vtbl = {
    NULL, NULL, NULL, NULL, xph_heap_free, NULL, xph_heap_mg_dup, NULL
};

static const MGVTBL xph_handle_vtbl = {
    NULL, NULL, NULL, NULL, xph_handle_free, NULL, xph_handle_mg_dup, NULL
};

/* Entries */

static void
S_entry_release(pTHX_ xph_entry *entry)
{
    assert(entry->refcnt > 0);
    if (--entry->refcnt)
        return;

    SvREFCNT_dec(entry->key);
    SvREFCNT_dec(entry->value);
    Safefree(entry);
}

/* Comparators. Each compares the keys in the heap's order, then falls back
 * to insertion order. */

#define XPH_ORDERED(heap, cmp) ((heap)->max ? -(cmp) : (cmp))

#define XPH_BY_SEQ(x, y) \
    ((x)->seq < (y)->seq ? -1 : (x)->seq > (y)->seq ? 1 : 0)

static int
S_cmp_num(pTHX_ void *a, void *b, void *ctx)
{
    const xph_entry *x = (const xph_entry *)a;
    const xph_entry *y = (const xph_entry *)b;

    PERL_UNUSED_CONTEXT;

    if (x->nkey < y->nkey)
        return XPH_ORDERED((xph_heap *)ctx, -1);
    if (x->nkey > y->nkey)
        return XPH_ORDERED((xph_heap *)ctx, 1);
    return XPH_BY_SEQ(x, y);
}

static int
S_cmp_str(pTHX_ void *a, void *b, void *ctx)
{
    const xph_entry *x = (const xph_entry *)a;
    const xph_entry *y = (const xph_entry *)b;
    const I32 cmp = heap_sv_strcmp(x->key, y->key);

    if (cmp)
        return XPH_ORDERED((xph_heap *)ctx, cmp);
    return XPH_BY_SEQ(x, y);
}

/* Call the user's sub with the keys in $a and $b of its own package, and
 * in @_, so both a sort-style block and a signature sub work. The
 * operation that started the sift has localized $a and $b. */
static int
S_cmp_sub(pTHX_ void *a, void *b, void *ctx)
{
    const xph_entry *x = (const xph_entry *)a;
    const xph_entry *y = (const xph_entry *)b;
    xph_heap *heap = (xph_heap *)ctx;
    SV *old;
    SV *result;
    I32 cmp;
    dSP;

    old = GvSV(heap->agv);
    GvSV(heap->agv) = SvREFCNT_inc_simple_NN(x->key);
    SvREFCNT_dec(old);
    old = GvSV(heap->bgv);
    GvSV(heap->bgv) = SvREFCNT_inc_simple_NN(y->key);
    SvREFCNT_dec(old);

    ENTER;
    SAVETMPS;

    PUSHMARK(SP);
    EXTEND(SP, 2);
    PUSHs(x->key);
    PUSHs(y->key);
    PUTBACK;

    (void)call_sv(heap->cmp, G_SCALAR);

    SPAGAIN;
    result = POPs;
    PUTBACK;

    if (SvIOK(result) && !SvIsUV(result)) {
        const IV iv = SvIVX(result);
        cmp = (iv > 0) - (iv < 0);
    }
    else {
        const NV nv = SvNV(result);
        cmp = (nv > 0) - (nv < 0);
    }

    FREETMPS;
    LEAVE;

    if (cmp)
        return XPH_ORDERED(heap, cmp);
    return XPH_BY_SEQ(x, y);
}

static void
S_moved(pTHX_ void *elem, SSize_t index, void *ctx)
{
    PERL_UNUSED_CONTEXT;
    PERL_UNUSED_ARG(ctx);

    ((xph_entry *)elem)->index = index;
}

/* Objects */

static xph_heap *
S_heap_from_sv(pTHX_ SV *self)
{
    if (SvROK(self)) {
        MAGIC *mg = mg_findext(SvRV(self), PERL_MAGIC_ext, &xph_heap_vtbl);

        if (mg)
            return (xph_heap *)mg->mg_ptr;
    }

    PERL_THROW_ERROR_HEAP_OBJECT_INVALID("XPerl::Heap");
}

static xph_entry *
S_entry_from_sv(pTHX_ SV *handle)
{
    if (SvROK(handle)) {
        MAGIC *mg = mg_findext(SvRV(handle), PERL_MAGIC_ext,
                               &xph_handle_vtbl);

        if (mg)
            return (xph_entry *)mg->mg_ptr;
    }

    PERL_THROW_ERROR_HEAP_OBJECT_INVALID("XPerl::Heap::Handle");
}

static SV *
S_new_object(pTHX_ const char *class_name, HV *stash, const MGVTBL *vtbl,
             void *ptr)
{
    SV *obj = newSV_type(SVt_PVMG);
    MAGIC *mg = sv_magicext(obj, NULL, PERL_MAGIC_ext, vtbl, (char *)ptr, 0);
    SV *rv;

    mg->mg_flags |= MGf_DUP;

    rv = newRV_noinc(obj);
    sv_bless(rv, stash ? stash : gv_stashpv(class_name, GV_ADD));
    return rv;
}

static SV *
S_new_handle(pTHX_ xph_entry *entry)
{
    entry->refcnt++;
    return S_new_object(aTHX_ "XPerl::Heap::Handle", NULL, &xph_handle_vtbl,
                        entry);
}

static void
S_heap_destroy(pTHX_ xph_heap *heap)
{
    for (SSize_t i = 0; i < heap->count; i++) {
        xph_entry *entry = heap->entries[i];

        entry->heap = NULL;
        S_entry_release(aTHX_ entry);
    }

    Safefree(heap->entries);
    SvREFCNT_dec(heap->cmp);
    SvREFCNT_dec(heap->agv);
    SvREFCNT_dec(heap->bgv);
    Safefree(heap);
}

static int
xph_heap_free(pTHX_ SV *sv, MAGIC *mg)
{
    PERL_UNUSED_ARG(sv);

    S_heap_destroy(aTHX_ (xph_heap *)mg->mg_ptr);
    mg->mg_ptr = NULL;
    return 0;
}

static int
xph_handle_free(pTHX_ SV *sv, MAGIC *mg)
{
    PERL_UNUSED_ARG(sv);

    S_entry_release(aTHX_ (xph_entry *)mg->mg_ptr);
    mg->mg_ptr = NULL;
    return 0;
}

#ifdef USE_ITHREADS

/* A new thread gets its own copy of every heap and entry. A heap and the
 * handles to its entries are cloned through separate magic, in no
 * particular order, so both paths share the copies through PL_ptr_table.
 * Each copy is recorded there before anything it points to is cloned. */

static xph_heap *S_heap_dup(pTHX_ xph_heap *old, CLONE_PARAMS *param);

static xph_entry *
S_entry_dup(pTHX_ xph_entry *old, CLONE_PARAMS *param)
{
    xph_entry *entry = (xph_entry *)ptr_table_fetch(PL_ptr_table, old);

    if (entry)
        return entry;

    Newx(entry, 1, xph_entry);
    ptr_table_store(PL_ptr_table, old, entry);

    entry->nkey   = old->nkey;
    entry->key    = sv_dup_inc(old->key, param);
    entry->value  = sv_dup_inc(old->value, param);
    entry->seq    = old->seq;
    entry->index  = old->index;
    entry->refcnt = 0;
    entry->heap   = NULL;
    if (old->heap)
        entry->heap = S_heap_dup(aTHX_ old->heap, param);

    return entry;
}

static xph_heap *
S_heap_dup(pTHX_ xph_heap *old, CLONE_PARAMS *param)
{
    xph_heap *heap = (xph_heap *)ptr_table_fetch(PL_ptr_table, old);

    if (heap)
        return heap;

    Newx(heap, 1, xph_heap);
    ptr_table_store(PL_ptr_table, old, heap);

    StructCopy(old, heap, xph_heap);
    heap->ops.ctx = heap;
    heap->busy    = FALSE;
    heap->inserting = NULL;
    heap->cmp     = sv_dup_inc(old->cmp, param);
    heap->agv     = MUTABLE_GV(sv_dup_inc((const SV *)old->agv, param));
    heap->bgv     = MUTABLE_GV(sv_dup_inc((const SV *)old->bgv, param));

    Newx(heap->entries, heap->size, xph_entry *);
    for (SSize_t i = 0; i < heap->count; i++) {
        xph_entry *entry = S_entry_dup(aTHX_ old->entries[i], param);

        entry->refcnt++;
        heap->entries[i] = entry;
    }

    return heap;
}

static int
xph_heap_mg_dup(pTHX_ MAGIC *mg, CLONE_PARAMS *param)
{
    mg->mg_ptr = (char *)S_heap_dup(aTHX_ (xph_heap *)mg->mg_ptr, param);
    return 0;
}

static int
xph_handle_mg_dup(pTHX_ MAGIC *mg, CLONE_PARAMS *param)
{
    xph_entry *entry = S_entry_dup(aTHX_ (xph_entry *)mg->mg_ptr, param);

    entry->refcnt++;
    mg->mg_ptr = (char *)entry;
    return 0;
}

#endif /* USE_ITHREADS */

/* Operations */

static void
S_heap_unbusy(pTHX_ void *heap)
{
    ((xph_heap *)heap)->busy = FALSE;
}

/* If a comparison dies while insert() sifts its new entry, the caller
 * never receives a handle for it. Take the entry back out as the stack
 * unwinds, without comparing anything: needs_repair is still set, so the
 * next operation rebuilds the order. insert() clears heap->inserting once
 * the push has finished. */
static void
S_insert_abandon(pTHX_ void *p)
{
    xph_heap * const heap = (xph_heap *)p;
    xph_entry * const entry = heap->inserting;
    xph_entry *last;

    if (!entry)
        return;
    heap->inserting = NULL;

    last = heap->entries[heap->count - 1];
    heap->entries[entry->index] = last;
    last->index = entry->index;
    heap->count--;

    entry->heap = NULL;
    S_entry_release(aTHX_ entry);
}

/* Prepare for an operation that compares keys. Call it inside ENTER and
 * LEAVE.
 *
 * Only string and cmp keys can run Perl code. For them, keep the heap
 * object alive while the operation runs, refuse a nested change from
 * inside a comparison, and localize $a and $b for the comparison sub.
 * Then repair the order if an earlier comparison died during a sift. */
static xph_heap *
S_heap_begin(pTHX_ SV *self)
{
    xph_heap *heap = S_heap_from_sv(aTHX_ self);

    if (heap->busy)
        PERL_THROW_ERROR_HEAP_BUSY();

    if (heap->keys != XPH_KEYS_NUM) {
        SvREFCNT_inc_simple_void_NN(SvRV(self));
        SAVEFREESV(SvRV(self));

        heap->busy = TRUE;
        SAVEDESTRUCTOR_X(S_heap_unbusy, heap);
    }

    if (heap->keys == XPH_KEYS_CMP) {
        SAVEGENERICSV(GvSVn(heap->agv));
        SvREFCNT_inc_simple_void(GvSV(heap->agv));
        SAVEGENERICSV(GvSVn(heap->bgv));
        SvREFCNT_inc_simple_void(GvSV(heap->bgv));
    }

    if (heap->needs_repair) {
        heap_heapify((void **)heap->entries, heap->count, &heap->ops);
        heap->needs_repair = FALSE;
    }

    return heap;
}

/* Convert and check a key before the operation looks at the heap. This
 * can run Perl code, through get magic or overloading, which could die or
 * change this same heap. Numeric keys become an NV, and other keys a
 * mortal copy that the entry takes a reference to. */
static void
S_prepare_key(pTHX_ xph_keys keys, SV *key, NV *nvp, SV **svp)
{
    if (keys == XPH_KEYS_NUM) {
        const NV nv = SvNV(key);

        if (Perl_isnan(nv))
            PERL_THROW_ERROR_HEAP_KEY_NAN();
        *nvp = nv;
        *svp = NULL;
    }
    else {
        *nvp = 0;
        *svp = sv_mortalcopy(key);
    }
}

static void
S_store_key(pTHX_ xph_entry *entry, NV nv, SV *sv)
{
    entry->nkey = nv;
    if (sv) {
        SV *old = entry->key;

        entry->key = SvREFCNT_inc_simple_NN(sv);
        SvREFCNT_dec(old);
    }
}

static SV *
S_key_sv(pTHX_ const xph_heap *heap, const xph_entry *entry)
{
    PERL_UNUSED_ARG(heap);

    if (!entry->key)
        return sv_2mortal(newSVnv(entry->nkey));
    return sv_mortalcopy(entry->key);
}

static xph_entry *
S_active_entry(pTHX_ xph_heap *heap, SV *handle)
{
    xph_entry *entry = S_entry_from_sv(aTHX_ handle);

    if (!entry->heap)
        PERL_THROW_ERROR_HEAP_HANDLE_INACTIVE();
    if (entry->heap != heap)
        PERL_THROW_ERROR_HEAP_HANDLE_FOREIGN();

    return entry;
}

/* Remove the entry at index and return it. The caller owns the heap's
 * reference to it afterwards. */
static xph_entry *
S_remove_at(pTHX_ xph_heap *heap, SSize_t index)
{
    xph_entry *entry;

    heap->needs_repair = TRUE;
    entry = (xph_entry *)heap_remove_at((void **)heap->entries,
                                        &heap->count, index, &heap->ops);
    heap->needs_repair = FALSE;

    entry->heap = NULL;
    return entry;
}

/* Push the key and value of a removed entry and drop the heap's reference
 * to it. A list-context caller gets both, otherwise only the value. */
#define XPH_RETURN_ENTRY(heap, entry)                                   \
    STMT_START {                                                        \
        SV *value_ = sv_mortalcopy((entry)->value);                     \
        if (GIMME_V == G_LIST) {                                        \
            SV *key_ = S_key_sv(aTHX_ (heap), (entry));                 \
            S_entry_release(aTHX_ (entry));                             \
            ST(0) = key_;                                               \
            ST(1) = value_;                                             \
            XSRETURN(2);                                                \
        }                                                               \
        S_entry_release(aTHX_ (entry));                                 \
        ST(0) = value_;                                                 \
        XSRETURN(1);                                                    \
    } STMT_END

/* Parse the options to new(). */
static void
S_heap_options(pTHX_ xph_heap *heap, SV **args, I32 nargs)
{
    bool have_keys = FALSE;

    if (nargs % 2)
        PERL_THROW_ERROR_HEAP_OPTIONS_ODD();

    for (I32 i = 0; i < nargs; i += 2) {
        SV *name = args[i];
        SV *value = args[i + 1];
        STRLEN len;
        const char *pv = SvPV_const(name, len);

        if (memEQs(pv, len, "order")) {
            STRLEN vlen;
            const char *vpv = SvPV_const(value, vlen);

            if (memEQs(vpv, vlen, "min"))
                heap->max = FALSE;
            else if (memEQs(vpv, vlen, "max"))
                heap->max = TRUE;
            else
                PERL_THROW_ERROR_HEAP_OPTION_VALUE(name, value);
        }
        else if (memEQs(pv, len, "keys")) {
            STRLEN vlen;
            const char *vpv = SvPV_const(value, vlen);

            if (heap->cmp)
                PERL_THROW_ERROR_HEAP_OPTION_CONFLICT();
            if (memEQs(vpv, vlen, "num"))
                heap->keys = XPH_KEYS_NUM;
            else if (memEQs(vpv, vlen, "str"))
                heap->keys = XPH_KEYS_STR;
            else
                PERL_THROW_ERROR_HEAP_OPTION_VALUE(name, value);
            have_keys = TRUE;
        }
        else if (memEQs(pv, len, "cmp")) {
            HV *stash;
            GV *gv;
            CV *cv = NULL;

            SvGETMAGIC(value);
            if (SvROK(value) && SvTYPE(SvRV(value)) == SVt_PVCV)
                cv = (CV *)SvRV(value);
            if (!cv)
                PERL_THROW_ERROR_HEAP_OPTION_VALUE(name, value);
            if (have_keys)
                PERL_THROW_ERROR_HEAP_OPTION_CONFLICT();

            /* A later cmp option replaces an earlier one. */
            SvREFCNT_dec(heap->cmp);
            SvREFCNT_dec(heap->agv);
            SvREFCNT_dec(heap->bgv);
            heap->cmp = SvREFCNT_inc_simple_NN((SV *)cv);
            heap->agv = heap->bgv = NULL;

            stash = CvSTASH(cv) ? CvSTASH(cv) : PL_defstash;
            gv = (GV *)*hv_fetchs(stash, "a", TRUE);
            if (!isGV(gv))
                gv_init_pvn(gv, stash, "a", 1, GV_ADDMULTI);
            heap->agv = (GV *)SvREFCNT_inc_simple_NN(gv);
            gv = (GV *)*hv_fetchs(stash, "b", TRUE);
            if (!isGV(gv))
                gv_init_pvn(gv, stash, "b", 1, GV_ADDMULTI);
            heap->bgv = (GV *)SvREFCNT_inc_simple_NN(gv);

            heap->keys = XPH_KEYS_CMP;
        }
        else {
            PERL_THROW_ERROR_HEAP_OPTION_UNKNOWN(name);
        }
    }

    switch (heap->keys) {
    case XPH_KEYS_NUM: heap->ops.cmp = S_cmp_num; break;
    case XPH_KEYS_STR: heap->ops.cmp = S_cmp_str; break;
    case XPH_KEYS_CMP: heap->ops.cmp = S_cmp_sub; break;
    }
}

MODULE = XPerl::Heap		PACKAGE = XPerl::Heap

PROTOTYPES: DISABLE

SV *
new(package, ...)
    SV *package
PREINIT:
    xph_heap *heap;
    SV *self;
    HV *stash;
CODE:
    stash = gv_stashsv(package, GV_ADD);

    Newxz(heap, 1, xph_heap);
    heap->ops.moved = S_moved;
    heap->ops.ctx = heap;
    heap->keys = XPH_KEYS_NUM;

    /* Own the struct before parsing, so a bad option frees it. */
    self = sv_2mortal(S_new_object(aTHX_ "XPerl::Heap", stash, &xph_heap_vtbl,
                                   heap));
    S_heap_options(aTHX_ heap, &ST(1), items - 1);

    RETVAL = SvREFCNT_inc_simple_NN(self);
OUTPUT:
    RETVAL

void
insert(self, key, value = &PL_sv_undef)
    SV *self
    SV *key
    SV *value
PREINIT:
    xph_heap *heap;
    xph_entry *entry;
    SV *handle;
    NV nkey;
    SV *skey;
PPCODE:
    S_prepare_key(aTHX_ S_heap_from_sv(aTHX_ self)->keys, key, &nkey, &skey);
    value = sv_mortalcopy(value);

    ENTER;
    heap = S_heap_begin(aTHX_ self);

    /* Nothing below can die before heap_push() has stored the entry. */
    Newxz(entry, 1, xph_entry);
    S_store_key(aTHX_ entry, nkey, skey);
    entry->value = SvREFCNT_inc_simple_NN(value);
    entry->refcnt = 1;

    if (heap->count == heap->size) {
        heap->size = heap->size ? heap->size * 2 : 8;
        Renew(heap->entries, heap->size, xph_entry *);
    }
    entry->seq = heap->next_seq++;
    entry->heap = heap;

    heap->inserting = entry;
    SAVEDESTRUCTOR_X(S_insert_abandon, heap);

    heap->needs_repair = TRUE;
    heap_push((void **)heap->entries, &heap->count, entry, &heap->ops);
    heap->needs_repair = FALSE;
    heap->inserting = NULL;

    /* Take the handle before LEAVE. If a comparison dropped the last
     * reference to the heap, LEAVE frees it and its entries. */
    handle = GIMME_V == G_VOID ? NULL : sv_2mortal(S_new_handle(aTHX_ entry));
    LEAVE;

    if (!handle)
        XSRETURN_EMPTY;
    ST(0) = handle;
    XSRETURN(1);

void
peek(self)
    SV *self
PREINIT:
    xph_heap *heap;
    xph_entry *entry;
PPCODE:
    heap = S_heap_from_sv(aTHX_ self);
    if (heap->needs_repair) {
        ENTER;
        heap = S_heap_begin(aTHX_ self);
        LEAVE;
        heap = S_heap_from_sv(aTHX_ self);
    }

    if (!heap->count)
        XSRETURN_EMPTY;

    entry = heap->entries[0];
    if (GIMME_V == G_LIST) {
        EXTEND(SP, 2);
        ST(0) = S_key_sv(aTHX_ heap, entry);
        ST(1) = sv_mortalcopy(entry->value);
        XSRETURN(2);
    }
    ST(0) = sv_mortalcopy(entry->value);
    XSRETURN(1);

void
pop(self)
    SV *self
PREINIT:
    xph_heap *heap;
    xph_entry *entry = NULL;
PPCODE:
    ENTER;
    heap = S_heap_begin(aTHX_ self);
    if (heap->count)
        entry = S_remove_at(aTHX_ heap, 0);
    LEAVE;

    if (!entry)
        XSRETURN_EMPTY;
    EXTEND(SP, 2);
    XPH_RETURN_ENTRY(heap, entry);

void
remove(self, handle)
    SV *self
    SV *handle
PREINIT:
    xph_heap *heap;
    xph_entry *entry;
PPCODE:
    ENTER;
    heap = S_heap_begin(aTHX_ self);
    entry = S_active_entry(aTHX_ heap, handle);
    entry = S_remove_at(aTHX_ heap, entry->index);
    LEAVE;

    EXTEND(SP, 2);
    XPH_RETURN_ENTRY(heap, entry);

void
rekey(self, handle, key)
    SV *self
    SV *handle
    SV *key
PREINIT:
    xph_heap *heap;
    xph_entry *entry;
    NV nkey;
    SV *skey;
PPCODE:
    S_prepare_key(aTHX_ S_heap_from_sv(aTHX_ self)->keys, key, &nkey, &skey);

    ENTER;
    heap = S_heap_begin(aTHX_ self);
    entry = S_active_entry(aTHX_ heap, handle);

    heap->needs_repair = TRUE;
    S_store_key(aTHX_ entry, nkey, skey);
    heap_adjust_at((void **)heap->entries, heap->count, entry->index,
                   &heap->ops);
    heap->needs_repair = FALSE;
    LEAVE;

    XSRETURN_EMPTY;

IV
size(self)
    SV *self
CODE:
    RETVAL = S_heap_from_sv(aTHX_ self)->count;
OUTPUT:
    RETVAL

MODULE = XPerl::Heap		PACKAGE = XPerl::Heap::Handle

void
key(handle)
    SV *handle
PREINIT:
    xph_entry *entry;
PPCODE:
    entry = S_entry_from_sv(aTHX_ handle);
    ST(0) = entry->key ? sv_mortalcopy(entry->key)
                       : sv_2mortal(newSVnv(entry->nkey));
    XSRETURN(1);

void
value(handle)
    SV *handle
PPCODE:
    ST(0) = sv_mortalcopy(S_entry_from_sv(aTHX_ handle)->value);
    XSRETURN(1);

void
active(handle)
    SV *handle
PPCODE:
    ST(0) = boolSV(S_entry_from_sv(aTHX_ handle)->heap != NULL);
    XSRETURN(1);
