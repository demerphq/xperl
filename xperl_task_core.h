/* The scheduler's hot path: registering, queueing, waiting on, finishing
 * and waking tasks, and running a task until it suspends. Tasks stay the
 * blessed hashes that XPerl::Task and its helpers already use, so code
 * written in Perl can still read and change them. These functions handle
 * plain executions, timers and results. Collections, groups, channels and
 * native I/O registrations keep their Perl implementations, which these
 * functions hand off to before changing anything.
 *
 * Signals are held while these functions run, so no handler can see a
 * half-updated scheduler. Values removed from a task are freed at the
 * caller's next statement boundary rather than immediately, so their
 * destructors cannot run in the middle of an update either. */
#ifndef PERL_XPERL_TASK_CORE_H
#define PERL_XPERL_TASK_CORE_H

/* Keys are bare names from TC_KEY_LIST, such as TC_MAP(facade, tokens). Each
 * names a shared key SV the interpreter caches, so a lookup uses the
 * key's stored hash and finds the entry by its shared key's address
 * rather than hashing and comparing the name each time. */
#define TC_KEY(key)         S_tc_key(aTHX_ TCK_##key)
#define TC_GET(hv, key)     S_tc_get(aTHX_ (hv), TC_KEY(key))
#define TC_IV(hv, key)      S_tc_iv(aTHX_ (hv), TC_KEY(key))
#define TC_TRUE(hv, key)    S_tc_true(aTHX_ (hv), TC_KEY(key))
#define TC_DEFINED(hv, key) S_tc_defined(aTHX_ (hv), TC_KEY(key))
#define TC_SET_IV(hv, key, value) S_tc_set_iv(aTHX_ (hv), TC_KEY(key), (value))
#define TC_EXISTS(hv, key)  hv_exists_ent((hv), TC_KEY(key), 0)
#define TC_MAP(hv, key)     S_tc_map(aTHX_ (hv), TC_KEY(key))
#define TC_ARRAY(hv, key)   S_tc_array(aTHX_ (hv), TC_KEY(key))
/* The value slot, created when lvalue is true, or NULL. */
#define TC_SLOT(hv, key, lvalue) S_tc_slot(aTHX_ (hv), TC_KEY(key), (lvalue))
#define TC_STORE(hv, key, value) hv_store_ent((hv), TC_KEY(key), (value), 0)
/* Removes an entry. The value lives until the next FREETMPS. */
#define TC_DELETE(hv, key)  ((void)hv_delete_ent((hv), TC_KEY(key), 0, 0))
#define TC_DELETE_FLAGS(hv, key, flags) hv_delete_ent((hv), TC_KEY(key), (flags), 0)

/* The subs and variables the driver uses by name. Looking a name up walks
 * one stash per package level, which cost more than the work most calls
 * do, so each interpreter keeps the GVs in PL_task_cache once used. Calls
 * go through the GV, so a local replacement of the sub still takes
 * effect. */
#define TC_GV_LIST(X) \
    X(TC_GV_SCHEDULER, "XPerl::Task::SCHEDULER", SVt_PV) \
    X(TC_GV_OBSERVE_COLLECTION, "XPerl::Task::_observe_collection", SVt_PVCV) \
    X(TC_GV_WAKE_PP, "XPerl::Task::_wake_pp", SVt_PVCV) \
    X(TC_GV_ENQUEUE_PP, "XPerl::Task::_enqueue_pp", SVt_PVCV) \
    X(TC_GV_BIND_OWNER, "XPerl::Task::_bind_owner", SVt_PVCV) \
    X(TC_GV_REGISTRATION_OWNER, "XPerl::Task::REGISTRATION_OWNER", SVt_PV) \
    X(TC_GV_FINISH_PP, "XPerl::Task::_finish_pp", SVt_PVCV) \
    X(TC_GV_WAIT_PP, "XPerl::Task::_wait_pp", SVt_PVCV) \
    X(TC_GV_STEP, "XPerl::Task::_step", SVt_PVCV) \
    X(TC_GV_HANDLE_VALID, "XPerl::Async::IO::UV::_handle_valid", SVt_PVCV) \
    X(TC_GV_NEXT_ID, "XPerl::Task::Backend::Libuv::_next_id", SVt_PVCV) \
    X(TC_GV_WATCH, "XPerl::Task::Backend::Libuv::_watch", SVt_PVCV) \
    X(TC_GV_RELEASE, "XPerl::Task::Backend::Libuv::_release", SVt_PVCV) \
    X(TC_GV_IO_ERROR, "XPerl::Task::_io_error", SVt_PVCV) \
    X(TC_GV_DRIVE_PP, "XPerl::Task::_drive_pp", SVt_PVCV) \
    X(TC_GV_DRIVE_BODY, "XPerl::Task::_drive_body", SVt_PVCV) \
    X(TC_GV_NOW, "XPerl::Task::_now", SVt_PVCV) \
    X(TC_GV_POLL_TIMERS_PP, "XPerl::Task::_poll_timers_pp", SVt_PVCV) \
    X(TC_GV_POLL_TIMERS, "XPerl::Task::_poll_timers", SVt_PVCV) \
    X(TC_GV_HAS_SERVICE, "XPerl::Task::Backend::Libuv::_has_service", SVt_PVCV) \
    X(TC_GV_PENDING, "XPerl::Task::Backend::Libuv::_pending", SVt_PVCV) \
    X(TC_GV_BACKEND_PENDING, "XPerl::Task::_backend_pending", SVt_PVCV) \
    X(TC_GV_EVENTS, "XPerl::Task::Backend::Libuv::_events", SVt_PVCV) \
    X(TC_GV_IO_SWEEP_DUE, "XPerl::Task::_io_sweep_due", SVt_PVCV) \
    X(TC_GV_PUMP_UNLESS_WRITING, "XPerl::Task::Backend::Libuv::_pump_unless_writing", SVt_PVCV) \
    X(TC_GV_READY, "XPerl::Task::Backend::Libuv::_ready", SVt_PVCV) \
    X(TC_GV_POLL_IO, "XPerl::Task::_poll_io", SVt_PVCV) \
    X(TC_GV_OWNER_SETTLE_DUE, "XPerl::Task::_owner_settle_due", SVt_PVCV)

#define TC_GV_ENUM(id, name, type) id,
typedef enum { TC_GV_LIST(TC_GV_ENUM) TC_GV_COUNT } tc_gv_index;
#undef TC_GV_ENUM

#define TC_GV_NAME(id, name, type) name,
static const char * const tc_gv_names[] = { TC_GV_LIST(TC_GV_NAME) };
#undef TC_GV_NAME

#define TC_GV_TYPE(id, name, type) type,
static const svtype tc_gv_types[] = { TC_GV_LIST(TC_GV_TYPE) };
#undef TC_GV_TYPE

/* The cache holds a reference to each GV, so deleting a glob from its
 * stash cannot leave a dangling pointer here. */
static GV *
S_tc_gv(pTHX_ tc_gv_index index)
{
    SV **slot;
    GV *gv;
    if (!PL_task_cache)
        PL_task_cache = newAV();
    slot = av_fetch(PL_task_cache, index, 0);
    if (slot && isGV_with_GP(*slot))
        return MUTABLE_GV(*slot);
    gv = gv_fetchpv(tc_gv_names[index], GV_ADD, tc_gv_types[index]);
    (void)av_store(PL_task_cache, index, SvREFCNT_inc_simple_NN(MUTABLE_SV(gv)));
    return gv;
}

/* The hash keys the driver uses, kept in PL_task_cache after the GVs. */
#define TC_KEY_LIST(X) \
    X(editing_waiters) \
    X(fd) \
    X(interest) \
    X(requests) \
    X(settling) \
    X(timeout_error) \
    X(timeout_errors) \
    X(tokens)

#define TC_KEY_ENUM(key) TCK_##key,
typedef enum { TC_KEY_LIST(TC_KEY_ENUM) TC_KEY_COUNT } tc_key_index;
#undef TC_KEY_ENUM

#define TC_KEY_NAME(key) #key,
static const char * const tc_key_names[] = { TC_KEY_LIST(TC_KEY_NAME) };
#undef TC_KEY_NAME

static SV *
S_tc_key_slow(pTHX_ tc_key_index index)
{
    SV * const key = newSVpvn_share(tc_key_names[index],
                                    (I32)strlen(tc_key_names[index]), 0);
    if (!PL_task_cache)
        PL_task_cache = newAV();
    (void)av_store(PL_task_cache, TC_GV_COUNT + (SSize_t)index, key);
    return key;
}

PERL_STATIC_INLINE SV *
S_tc_key(pTHX_ tc_key_index index)
{
    AV * const cache = PL_task_cache;
    const SSize_t at = TC_GV_COUNT + (SSize_t)index;
    if (cache && AvFILLp(cache) >= at && AvARRAY(cache)[at])
        return AvARRAY(cache)[at];
    return S_tc_key_slow(aTHX_ index);
}

PERL_STATIC_INLINE SV **
S_tc_slot(pTHX_ HV *hv, SV *key, bool lvalue)
{
    HE * const entry = hv_fetch_ent(hv, key, lvalue ? 1 : 0, 0);
    return entry ? &HeVAL(entry) : NULL;
}

PERL_STATIC_INLINE SV *
S_tc_get(pTHX_ HV *hv, SV *key)
{
    HE *entry;
    /* A task's hash is usually empty, now that its fields live in its
     * structure. */
    if (!HvTOTALKEYS(hv))
        return NULL;
    entry = hv_fetch_ent(hv, key, 0, 0);
    return entry ? HeVAL(entry) : NULL;
}

PERL_STATIC_INLINE IV
S_tc_iv(pTHX_ HV *hv, SV *key)
{
    SV * const value = S_tc_get(aTHX_ hv, key);
    return value && SvOK(value) ? SvIV(value) : 0;
}

PERL_STATIC_INLINE bool
S_tc_true(pTHX_ HV *hv, SV *key)
{
    SV * const value = S_tc_get(aTHX_ hv, key);
    return value && SvTRUE(value);
}

PERL_STATIC_INLINE bool
S_tc_defined(pTHX_ HV *hv, SV *key)
{
    SV * const value = S_tc_get(aTHX_ hv, key);
    return value && SvOK(value);
}

PERL_STATIC_INLINE void
S_tc_set_iv(pTHX_ HV *hv, SV *key, IV value)
{
    HE * const entry = hv_fetch_ent(hv, key, 1, 0);
    sv_setiv(HeVAL(entry), value);
}

PERL_STATIC_INLINE HV *
S_tc_map(pTHX_ HV *hv, SV *key)
{
    SV * const value = S_tc_get(aTHX_ hv, key);
    return value && SvROK(value) && SvTYPE(SvRV(value)) == SVt_PVHV
        ? MUTABLE_HV(SvRV(value)) : NULL;
}

PERL_STATIC_INLINE AV *
S_tc_array(pTHX_ HV *hv, SV *key)
{
    SV * const value = S_tc_get(aTHX_ hv, key);
    return value && SvROK(value) && SvTYPE(SvRV(value)) == SVt_PVAV
        ? MUTABLE_AV(SvRV(value)) : NULL;
}

/* The task a reference names, or NULL. Weak references to freed tasks
 * are undefined and also give NULL. */
PERL_STATIC_INLINE HV *
S_tc_task(pTHX_ SV *reference)
{
    PERL_UNUSED_CONTEXT;
    return reference && SvROK(reference) && SvTYPE(SvRV(reference)) == SVt_PVHV
        ? MUTABLE_HV(SvRV(reference)) : NULL;
}

/* A task keeps the fields the driver uses in a structure attached to its
 * hash, so the driver reads them without hash lookups. Collection
 * observers carry one as well, since they wait on tasks as tasks do. Perl
 * code reaches these fields through the accessors registered below. The
 * hash still holds the fields Perl code localizes, such as settling, and
 * those only Perl code uses.
 *
 * A slot is NULL when its field is absent, as a missing hash entry was.
 * The integer fields and flags read as zero when absent. */
#include "xperl_task_data.h"

#define TC_SLOT_NAME(name) #name,
static const char * const tc_slot_names[] = { TC_SLOT_LIST(TC_SLOT_NAME) };
#undef TC_SLOT_NAME

/* The integer fields, as the accessors and constructor name them. */
#define TC_INT_LIST(X) \
    X(state) \
    X(stale_waiters)

#define TC_INT_ENUM(name) TCI_##name,
typedef enum { TC_INT_LIST(TC_INT_ENUM) TCI_COUNT } tc_int_index;
#undef TC_INT_ENUM

PERL_STATIC_INLINE IV *
S_tc_int(tc_data *data, I32 index)
{
    return index == TCI_state ? &data->state : &data->stale_waiters;
}

static void
S_tc_report_unobserved(pTHX_ void *saved)
{
    const I32 index = PTR2IV(saved);
    PERL_WARN_WARNING_ASYNC_UNOBSERVED_TASK_FAILURE(PL_savestack[index].any_sv);
}

/* Nothing can observe a task's failure once the task is gone, so a
 * failure nobody took is reported now. A warning hook can throw, which
 * must not interrupt this free, so the report waits for the enclosing
 * scope to end. The save entry owns the exception until then. During
 * global destruction the exception may already have been cursed and
 * there is no scope left to report from. */
static void
S_tc_defer_unobserved(pTHX_ SV *error)
{
    const I32 index = PL_savestack_ix;
    SAVEFREESV(error);
    SAVEDESTRUCTOR_X(S_tc_report_unobserved, INT2PTR(void *, (IV)index));
}

static int
S_tc_data_free(pTHX_ SV *holder, MAGIC *magic)
{
    tc_data * const data = (tc_data *)magic->mg_ptr;
    I32 index;
    PERL_UNUSED_ARG(holder);
    magic->mg_ptr = NULL;
    if (!data)
        return 0;
    if (UNLIKELY(data->state == 3)
        && !(data->flags & (TCF_failure_observed | TCF_detached))
        && data->slot[TCS_error] && SvOK(data->slot[TCS_error])
        && PL_phase != PERL_PHASE_DESTRUCT) {
        S_tc_defer_unobserved(aTHX_ data->slot[TCS_error]);
        data->slot[TCS_error] = NULL;
    }
    for (index = 0; index < TCS_COUNT; ++index)
        SvREFCNT_dec(data->slot[index]);
    Safefree(data);
    return 0;
}

#ifdef USE_ITHREADS
static int
S_tc_data_dup(pTHX_ MAGIC *magic, CLONE_PARAMS *parameters)
{
    const tc_data * const from = (const tc_data *)magic->mg_ptr;
    tc_data *data;
    I32 index;
    if (!from)
        return 0;
    Newx(data, 1, tc_data);
    *data = *from;
    for (index = 0; index < TCS_COUNT; ++index)
        data->slot[index] = sv_dup_inc(from->slot[index], parameters);
    magic->mg_ptr = (char *)data;
    return 0;
}
#endif

static MGVTBL tc_data_vtbl = {
    0, 0, 0, 0, S_tc_data_free, 0,
#ifdef USE_ITHREADS
    S_tc_data_dup,
#else
    0,
#endif
    0
};

/* The magic needs no hooks on access, so the hash is not marked magical
 * and Perl code's own fields keep the plain hash path. */
static tc_data *
S_tc_data_attach(pTHX_ HV *hv)
{
    tc_data *data;
    MAGIC *magic;
    Newxz(data, 1, tc_data);
    magic = sv_magicext(MUTABLE_SV(hv), NULL, PERL_MAGIC_ext, &tc_data_vtbl,
                        (const char *)data, 0);
#ifdef USE_ITHREADS
    magic->mg_flags |= MGf_DUP;
#else
    PERL_UNUSED_VAR(magic);
#endif
    SvRMAGICAL_off(hv);
    return data;
}

/* The fields of a task or observer, or NULL for any other hash. */
PERL_STATIC_INLINE tc_data *
S_tc_data_find(const HV *hv)
{
    MAGIC *magic;
    for (magic = SvMAGIC(hv); magic; magic = magic->mg_moremagic)
        if (magic->mg_virtual == &tc_data_vtbl)
            return (tc_data *)magic->mg_ptr;
    return NULL;
}

PERL_STATIC_INLINE tc_data *
S_tc_data(pTHX_ HV *hv)
{
    tc_data * const data = S_tc_data_find(hv);
    if (!data)
        PERL_THROW_ERROR_ASYNC_TASK_RECORD();
    return data;
}

/* Field access. TD_SET takes ownership of the new value. Values replaced
 * or removed live until the next FREETMPS, as hash deletion leaves them,
 * so their destructors cannot run partway through an update. */
#define TD(hv)                S_tc_data(aTHX_ (hv))
#define TD_TRUE(data, name)   S_tc_sv_true(aTHX_ TD_GET(data, name))
#define TD_DEFINED(data, name) S_tc_sv_defined(TD_GET(data, name))
#define TD_SET(data, name, value) S_tc_slot_set(aTHX_ &(data)->slot[TCS_##name], (value))
#define TD_DELETE(data, name) S_tc_slot_set(aTHX_ &(data)->slot[TCS_##name], NULL)
/* The value slot, created undefined if absent, for assignment in place. */
#define TD_LVALUE(data, name) S_tc_slot_lvalue(aTHX_ &(data)->slot[TCS_##name])

/* The core finds the structure inline; xperl_task_publish.h uses this. */
#define TASK_DATA_FIND(hv)    S_tc_data_find(hv)
#define TASK_SCHED_FIND(hv)   S_sc_data_find(hv)

PERL_STATIC_INLINE bool
S_tc_sv_true(pTHX_ SV *value)
{
    return value && SvTRUE(value);
}

PERL_STATIC_INLINE bool
S_tc_sv_defined(SV *value)
{
    return value && SvOK(value);
}

/* Returns the old value, mortal, or NULL. */
PERL_STATIC_INLINE SV *
S_tc_slot_set(pTHX_ SV **slot, SV *value)
{
    SV * const old = *slot;
    *slot = value;
    return old ? sv_2mortal(old) : NULL;
}

PERL_STATIC_INLINE SV *
S_tc_slot_lvalue(pTHX_ SV **slot)
{
    if (!*slot)
        *slot = newSV(0);
    return *slot;
}

PERL_STATIC_INLINE AV *
S_tc_sv_array(SV *value)
{
    return value && SvROK(value) && SvTYPE(SvRV(value)) == SVt_PVAV
        ? MUTABLE_AV(SvRV(value)) : NULL;
}

PERL_STATIC_INLINE HV *
S_tc_sv_map(SV *value)
{
    return value && SvROK(value) && SvTYPE(SvRV(value)) == SVt_PVHV
        ? MUTABLE_HV(SvRV(value)) : NULL;
}

/* A running scheduler keeps the fields the core reads on every turn in a
 * structure attached to its hash, as a task does. Perl code reaches them
 * through the _sched_ accessors. The hash holds the fields only Perl
 * code uses, including those it localizes. */
#define SC_SLOT_NAME(name) #name,
static const char * const sc_slot_names[] = { SC_SLOT_LIST(SC_SLOT_NAME) };
#undef SC_SLOT_NAME

static int
S_sc_data_free(pTHX_ SV *holder, MAGIC *magic)
{
    sc_data * const data = (sc_data *)magic->mg_ptr;
    I32 index;
    PERL_UNUSED_ARG(holder);
    magic->mg_ptr = NULL;
    if (!data)
        return 0;
    if (data->tasks) {
        /* Detach the registry first: freeing a task can run code that
         * looks for it. */
        INTHASH_t * const tasks = data->tasks;
        INTHASH_ITER_t iter;
        INTHASH_ENTRY_t *entry;
        data->tasks = NULL;
        inthash_iter_init(tasks, &iter);
        while ((entry = inthash_iter_next(&iter)))
            SvREFCNT_dec((SV *)entry->value);
        inthash_free(tasks);
    }
    for (index = 0; index < SCS_COUNT; ++index)
        SvREFCNT_dec(data->slot[index]);
    Safefree(data);
    return 0;
}

#ifdef USE_ITHREADS
static int
S_sc_data_dup(pTHX_ MAGIC *magic, CLONE_PARAMS *parameters)
{
    const sc_data * const from = (const sc_data *)magic->mg_ptr;
    sc_data *data;
    I32 index;
    if (!from)
        return 0;
    Newx(data, 1, sc_data);
    for (index = 0; index < SCS_COUNT; ++index)
        data->slot[index] = sv_dup_inc(from->slot[index], parameters);
    data->tasks = NULL;
    if (from->tasks) {
        /* The clones have new addresses, so rebuild the registry. */
        INTHASH_ITER_t iter;
        INTHASH_ENTRY_t *entry;
        data->tasks = inthash_new_size(inthash_count(from->tasks));
        inthash_iter_init(from->tasks, &iter);
        while ((entry = inthash_iter_next(&iter))) {
            SV * const task = sv_dup_inc((SV *)entry->value, parameters);
            (void)inthash_store(data->tasks, PTR2UV(task), task);
        }
    }
    magic->mg_ptr = (char *)data;
    return 0;
}
#endif

static MGVTBL sc_data_vtbl = {
    0, 0, 0, 0, S_sc_data_free, 0,
#ifdef USE_ITHREADS
    S_sc_data_dup,
#else
    0,
#endif
    0
};

static sc_data *
S_sc_data_attach(pTHX_ HV *hv)
{
    sc_data *data;
    MAGIC *magic;
    Newxz(data, 1, sc_data);
    magic = sv_magicext(MUTABLE_SV(hv), NULL, PERL_MAGIC_ext, &sc_data_vtbl,
                        (const char *)data, 0);
#ifdef USE_ITHREADS
    magic->mg_flags |= MGf_DUP;
#else
    PERL_UNUSED_VAR(magic);
#endif
    SvRMAGICAL_off(hv);
    return data;
}

PERL_STATIC_INLINE sc_data *
S_sc_data_find(const HV *hv)
{
    MAGIC *magic;
    for (magic = SvMAGIC(hv); magic; magic = magic->mg_moremagic)
        if (magic->mg_virtual == &sc_data_vtbl)
            return (sc_data *)magic->mg_ptr;
    return NULL;
}

PERL_STATIC_INLINE sc_data *
S_sc_data(pTHX_ HV *hv)
{
    sc_data * const data = S_sc_data_find(hv);
    if (!data)
        PERL_THROW_ERROR_ASYNC_SCHEDULER_RECORD();
    return data;
}

PERL_STATIC_INLINE IV
S_tc_sv_iv(pTHX_ SV *value)
{
    return value && SvOK(value) ? SvIV(value) : 0;
}

/* Scheduler field access, in the shapes of the TC_ hash macros above.
 * SC_STORE takes ownership of the new value. Values replaced or removed
 * live until the next FREETMPS, as hash deletion leaves them. */
#define SC(hv)                  S_sc_data(aTHX_ (hv))
#define SC_GET(hv, name)        (SC(hv)->slot[SCS_##name])
#define SC_EXISTS(hv, name)     (SC_GET(hv, name) != NULL)
#define SC_IV(hv, name)         S_tc_sv_iv(aTHX_ SC_GET(hv, name))
#define SC_TRUE(hv, name)       S_tc_sv_true(aTHX_ SC_GET(hv, name))
#define SC_DEFINED(hv, name)    S_tc_sv_defined(SC_GET(hv, name))
#define SC_MAP(hv, name)        S_tc_sv_map(SC_GET(hv, name))
#define SC_ARRAY(hv, name)      S_tc_sv_array(SC_GET(hv, name))
#define SC_LVALUE(hv, name)     S_tc_slot_lvalue(aTHX_ &SC(hv)->slot[SCS_##name])
#define SC_SET_IV(hv, name, value) sv_setiv(SC_LVALUE(hv, name), (value))
#define SC_STORE(hv, name, value) ((void)S_tc_slot_set(aTHX_ &SC(hv)->slot[SCS_##name], (value)))
#define SC_DELETE(hv, name)     SC_STORE(hv, name, NULL)

static HV *
S_tc_scheduler(pTHX)
{
    GV * const gv = S_tc_gv(aTHX_ TC_GV_SCHEDULER);
    SV * const active = gv ? GvSV(gv) : NULL;
    return active && SvROK(active) && SvTYPE(SvRV(active)) == SVt_PVHV
        ? MUTABLE_HV(SvRV(active)) : NULL;
}

/* The registries key tasks by refaddr, as Perl code does. */
typedef struct {
    char bytes[TYPE_DIGITS(UV) + 1];
    I32 length;
} tc_id;

static void
S_tc_id(HV *task, tc_id *id)
{
    UV value = PTR2UV(task);
    char *end = id->bytes + sizeof(id->bytes);
    char *start = end;
    do {
        *--start = (char)('0' + value % 10);
        value /= 10;
    } while (value);
    id->length = (I32)(end - start);
    Move(start, id->bytes, id->length, char);
}

/* Timers
 *
 * The timers hash is the record of pending timers, keyed like the other
 * registries. Code in many places deletes from it when a timer is
 * cancelled or its task finishes. Beside it, a binary heap orders the
 * deadlines, so that a poll and the idle wait look only at the earliest
 * instead of scanning every timer.
 *
 * The heap is lazy. Deletions do not touch it. Each entry is checked
 * against the hash when it reaches the top, and dropped if its task has
 * left the hash, finished or now has a different deadline. When stale
 * entries outnumber live ones the heap is filtered and rebuilt. Python's
 * asyncio keeps cancelled timer handles in its heap the same way.
 *
 * An entry is one SV: the deadline in its NV slot, the registration order
 * in its UV slot, which keeps equal deadlines in the order they were set,
 * and the task's registry key in its PV. Comparing entries runs no Perl
 * code. A deadline object compares through its overloading, which could,
 * so a timer with one switches the scheduler to scanning the hash until
 * the hash is next empty. So does finding the heap empty while the hash
 * is not, which a missed registration would cause. */

/* Rebuild when the heap holds this many entries and twice the live ones. */
#define TC_TIMER_COMPACT_MIN 64

static int
S_tc_timer_cmp(pTHX_ void *a, void *b, void *ctx)
{
    const NV x = SvNVX((SV *)a);
    const NV y = SvNVX((SV *)b);
    PERL_UNUSED_CONTEXT;
    PERL_UNUSED_ARG(ctx);
    if (x != y)
        return x < y ? -1 : 1;
    return SvUVX((SV *)a) < SvUVX((SV *)b) ? -1 : 1;
}

static const heap_ops tc_timer_ops = { S_tc_timer_cmp, NULL, NULL };

/* Whether a deadline can go in the heap: a plain number, read without
 * running code. */
PERL_STATIC_INLINE bool
S_tc_timer_plain(SV *deadline)
{
    return deadline && SvOK(deadline) && !SvROK(deadline) && !SvGMAGICAL(deadline);
}

static AV *
S_tc_timer_heap(pTHX_ HV *scheduler)
{
    SV * const slot = SC_GET(scheduler, timer_heap);
    AV *heap;
    if (slot && SvROK(slot) && SvTYPE(SvRV(slot)) == SVt_PVAV)
        return MUTABLE_AV(SvRV(slot));
    heap = newAV();
    SC_STORE(scheduler, timer_heap, newRV_noinc(MUTABLE_SV(heap)));
    return heap;
}

/* The task an entry stands for, or NULL if the entry is stale. */
static HV *
S_tc_timer_live(pTHX_ HV *timers, SV *entry)
{
    SV ** const value = hv_fetch(timers, SvPVX(entry), (I32)SvCUR(entry), 0);
    HV * const task = value ? S_tc_task(aTHX_ *value) : NULL;
    tc_data * const data = task ? S_tc_data_find(task) : NULL;
    SV *deadline;
    if (!data || data->state >= 2)
        return NULL;
    deadline = TD_GET(data, deadline);
    if (!S_tc_timer_plain(deadline) || SvNV(deadline) != SvNVX(entry))
        return NULL;
    return task;
}

static void
S_tc_timer_push(pTHX_ AV *heap, SV *entry)
{
    SSize_t count = AvFILLp(heap) + 1;
    av_extend(heap, count);
    heap_push((void **)AvARRAY(heap), &count, entry, &tc_timer_ops);
    AvFILLp(heap) = count - 1;
}

/* Removes the top entry and gives the caller its reference count. */
static SV *
S_tc_timer_pop(pTHX_ AV *heap)
{
    SSize_t count = AvFILLp(heap) + 1;
    SV * const entry = (SV *)heap_pop((void **)AvARRAY(heap), &count, &tc_timer_ops);
    AvARRAY(heap)[count] = NULL;
    AvFILLp(heap) = count - 1;
    return entry;
}

/* Drops the stale entries and restores the heap order. */
static void
S_tc_timer_compact(pTHX_ AV *heap, HV *timers)
{
    SV ** const entries = AvARRAY(heap);
    const SSize_t count = AvFILLp(heap) + 1;
    SSize_t from, kept = 0;
    for (from = 0; from < count; ++from) {
        SV * const entry = entries[from];
        entries[from] = NULL;
        if (S_tc_timer_live(aTHX_ timers, entry))
            entries[kept++] = entry;
        else
            SvREFCNT_dec_NN(entry);
    }
    AvFILLp(heap) = kept - 1;
    heap_heapify((void **)entries, kept, &tc_timer_ops);
}

/* Forgets the heap and leaves scanning mode. For use once the hash is
 * empty, when no entry can be live. */
static void
S_tc_timer_reset(pTHX_ HV *scheduler)
{
    SV * const slot = SC_GET(scheduler, timer_heap);
    if (slot && SvROK(slot) && SvTYPE(SvRV(slot)) == SVt_PVAV)
        av_clear(MUTABLE_AV(SvRV(slot)));
    if (SC_EXISTS(scheduler, timer_scan))
        SC_DELETE(scheduler, timer_scan);
}

/* Registers a task, whose deadline is set, as a pending timer. */
static void
S_tc_timer_add(pTHX_ HV *scheduler, HV *timers, HV *task)
{
    SV * const deadline = TD_GET(TD(task), deadline);
    tc_id id;
    AV *heap;
    SV *entry;
    UV seq;

    if (!HvUSEDKEYS(timers))
        S_tc_timer_reset(aTHX_ scheduler);
    S_tc_id(task, &id);
    (void)hv_store(timers, id.bytes, id.length, newRV_inc(MUTABLE_SV(task)), 0);

    if (!S_tc_timer_plain(deadline)) {
        SC_STORE(scheduler, timer_scan, newSViv(1));
        return;
    }
    if (SC_TRUE(scheduler, timer_scan))
        return;

    heap = S_tc_timer_heap(aTHX_ scheduler);
    if (AvFILLp(heap) + 1 >= TC_TIMER_COMPACT_MIN
        && AvFILLp(heap) + 1 > 2 * (SSize_t)HvUSEDKEYS(timers))
        S_tc_timer_compact(aTHX_ heap, timers);

    seq = SC_DEFINED(scheduler, timer_seq) ? SvUV(SC_GET(scheduler, timer_seq)) : 0;
    sv_setuv(SC_LVALUE(scheduler, timer_seq), seq + 1);
    entry = newSVpvn(id.bytes, id.length);
    (void)SvUPGRADE(entry, SVt_PVNV);
    SvNV_set(entry, SvNV(deadline));
    SvUV_set(entry, seq);
    S_tc_timer_push(aTHX_ heap, entry);
}

/* The earliest live entry, discarding stale ones above it, or NULL when
 * the heap cannot answer and the caller must scan the hash. */
static SV *
S_tc_timer_first(pTHX_ HV *scheduler, HV *timers)
{
    AV *heap;
    if (SC_TRUE(scheduler, timer_scan))
        return NULL;
    heap = S_tc_timer_heap(aTHX_ scheduler);
    while (AvFILLp(heap) >= 0) {
        SV * const top = AvARRAY(heap)[0];
        if (S_tc_timer_live(aTHX_ timers, top))
            return top;
        SvREFCNT_dec_NN(S_tc_timer_pop(aTHX_ heap));
    }
    return NULL;
}

static void
S_tc_bump_epoch(pTHX_ HV *scheduler)
{
    SV * const epoch = SC_LVALUE(scheduler, epoch);
    sv_setuv(epoch, (SvOK(epoch) ? SvUV(epoch) : 0) + 1);
}

/* Calls a sub in scalar context with the arguments already pushed after a
 * mark, and leaves its result on the stack. Many of the driver's calls go
 * to XSUBs, such as the libuv facade's queries, and call_sv costs more
 * than they do. An XSUB is called directly, as pp_entersub would call it,
 * under a scalar-context op as call_sv provides, keeping only the last
 * value it returns. Returns the number of values left, 0 or 1.
 *
 * A reference-counted stack needs the wrapping pp_entersub gives an XSUB,
 * so there the direct call is made only while the stack is not counted, as
 * inside another XSUB. The driver also runs between ops, where it is. */
static I32
S_tc_call_scalar(pTHX_ SV *callee)
{
    CV *cv = NULL;
    if (callee && isGV_with_GP(callee))
        cv = GvCV((GV *)callee);
    else if (callee && SvTYPE(callee) == SVt_PVCV)
        cv = (CV *)callee;
    if (cv && CvISXSUB(cv)
#ifdef PERL_RC_STACK
        && !rpp_stack_is_rc()
#endif
        ) {
        dSP;
        const SSize_t base = TOPMARK;
        OP * const caller_op = PL_op;
        OP scalar_op;
        Zero(&scalar_op, 1, OP);
        scalar_op.op_flags = OPf_WANT_SCALAR;
        PL_op = &scalar_op;
        CvXSUB(cv)(aTHX_ cv);
        PL_op = caller_op;
        SPAGAIN;
        if (SP - PL_stack_base > base) {
            PL_stack_base[base + 1] = *SP;
            SP = PL_stack_base + base + 1;
            PUTBACK;
            return 1;
        }
        PL_stack_sp = PL_stack_base + base;
        return 0;
    }
    return call_sv(callee, G_SCALAR);
}

/* Calls a Perl implementation that handles the rarer kinds of task. Its
 * exceptions propagate. */
static SV *
S_tc_call_perl(pTHX_ tc_gv_index name, SV *first, SV *second, SV *third,
               SV *fourth)
{
    dSP;
    SV *result;
    I32 count;
    ENTER;
    SAVETMPS;
    PUSHMARK(SP);
    EXTEND(SP, 4);
    if (first)
        PUSHs(first);
    if (second)
        PUSHs(second);
    if (third)
        PUSHs(third);
    if (fourth)
        PUSHs(fourth);
    PUTBACK;
    count = S_tc_call_scalar(aTHX_ MUTABLE_SV(S_tc_gv(aTHX_ name)));
    SPAGAIN;
    result = count ? newSVsv(POPs) : newSV(0);
    PUTBACK;
    FREETMPS;
    LEAVE;
    return sv_2mortal(result);
}

static void
S_tc_queue_runnable(pTHX_ HV *scheduler, HV *task)
{
    tc_data * const data = TD(task);
    AV *ready;
    if (!scheduler || data->state >= 2 || TD_FLAG(data, queued)
        || TD_DEFINED(data, dependency) || SC_TRUE(scheduler, closing))
        return;
    ready = SC_ARRAY(scheduler, ready);
    if (!ready)
        return;
    TD_FLAG_SET(data, queued, 1);
    av_push(ready, newRV_inc(MUTABLE_SV(task)));
}

/* Drops waiters that no longer wait on this task once they make up most
 * of its queue. Cancelled waiters leave their entries behind. */
static void
S_tc_compact_waiters(pTHX_ HV *source)
{
    tc_data * const data = TD(source);
    AV *queue;
    SSize_t length, index, retained = 0;
    if (data->state >= 2)
        return;
    queue = S_tc_sv_array(TD_GET(data, waiters));
    if (!queue)
        return;
    length = av_count(queue);
    if (data->stale_waiters < 32 || data->stale_waiters * 2 < length
        || TC_TRUE(source, editing_waiters))
        return;
    data->stale_waiters = 0;
    for (index = 0; index < length; ++index) {
        SV ** const slot = av_fetch(queue, index, 0);
        HV * const waiter = slot ? S_tc_task(aTHX_ *slot) : NULL;
        tc_data * const waiting = waiter ? S_tc_data_find(waiter) : NULL;
        SV *dependency;
        if (!waiting || waiting->state >= 2)
            continue;
        dependency = TD_GET(waiting, dependency);
        if (!dependency || !SvROK(dependency) || SvRV(dependency) != MUTABLE_SV(source))
            continue;
        if (retained != index) {
            SV * const copy = newRV_inc(MUTABLE_SV(waiter));
            sv_rvweaken(copy);
            av_store(queue, retained, copy);
        }
        ++retained;
    }
    av_fill(queue, retained - 1);
}

/* Hands a finished task's result to one waiter. The waiter's dependency
 * marks it as waiting; its numeric state is never written here, so a
 * cancellation cannot be overwritten. */
static void
S_tc_resume_waiter(pTHX_ HV *scheduler, SV *source_ref, HV *source, SV *waiter_ref)
{
    HV * const waiter = S_tc_task(aTHX_ waiter_ref);
    tc_data * const waiting = waiter ? S_tc_data_find(waiter) : NULL;
    tc_data *data;
    SV *dependency;
    if (!waiting || waiting->state >= 2)
        return;
    dependency = TD_GET(waiting, dependency);
    if (dependency)
        SvGETMAGIC(dependency);
    if (!dependency || !SvROK(dependency) || SvRV(dependency) != MUTABLE_SV(source))
        return;
    if (TD_HAS(waiting, collection_owner)) {
        (void)S_tc_call_perl(aTHX_ TC_GV_OBSERVE_COLLECTION,
                             source_ref, waiter_ref, NULL, NULL);
        return;
    }
    (void)TD_DELETE(waiting, dependency);
    data = TD(source);
    if (data->state == 3) {
        SV * const error = TD_GET(data, error);
        TD_FLAG_SET(data, failure_observed, 1);
        (void)TD_SET(waiting, resume_error, error ? newSVsv(error) : newSV(0));
    }
    else {
        SV * const value = TD_GET(data, value);
        (void)TD_SET(waiting, resume_value, value ? newSVsv(value) : newSV(0));
    }
    S_tc_queue_runnable(aTHX_ scheduler, waiter);
}

/* Whether handing this task's result to its waiters could run Perl code:
 * a collection observes its inputs in Perl, and reading a tied field runs
 * its FETCH. Either can throw partway through, and the Perl implementation
 * knows how to recover from that. */
static bool
S_tc_wake_needs_perl(pTHX_ HV *task)
{
    tc_data * const data = TD(task);
    AV * const waiters = S_tc_sv_array(TD_GET(data, waiters));
    SV *result;
    SSize_t index;
    const SSize_t count = waiters ? av_count(waiters) : 0;
    if (!count)
        return FALSE;
    result = TD_GET(data, value);
    if (result && SvMAGICAL(result))
        return TRUE;
    result = TD_GET(data, error);
    if (result && SvMAGICAL(result))
        return TRUE;
    for (index = 0; index < count; ++index) {
        SV ** const slot = av_fetch(waiters, index, 0);
        HV * const waiter = slot ? S_tc_task(aTHX_ *slot) : NULL;
        tc_data * const waiting = waiter ? S_tc_data_find(waiter) : NULL;
        SV *dependency;
        if (!waiting)
            continue;
        if (TD_HAS(waiting, collection_owner))
            return TRUE;
        dependency = TD_GET(waiting, dependency);
        if (dependency && SvMAGICAL(dependency))
            return TRUE;
    }
    return FALSE;
}

static void
S_tc_wake(pTHX_ HV *scheduler, SV *task_ref, HV *task)
{
    tc_data * const data = TD(task);
    AV * const waiters = S_tc_sv_array(TD_GET(data, waiters));
    SSize_t index, count;
    if (!waiters || !(count = av_count(waiters)))
        return;
    if (S_tc_wake_needs_perl(aTHX_ task)) {
        (void)S_tc_call_perl(aTHX_ TC_GV_WAKE_PP, task_ref, NULL, NULL, NULL);
        return;
    }
    sv_2mortal(SvREFCNT_inc_simple_NN(MUTABLE_SV(waiters)));
    data->stale_waiters = 0;
    (void)TD_DELETE(data, waiters);
    for (index = 0; index < count; ++index) {
        SV ** const slot = av_fetch(waiters, index, 0);
        if (slot)
            S_tc_resume_waiter(aTHX_ scheduler, task_ref, task, *slot);
    }
}

static void
S_tc_enqueue(pTHX_ HV *scheduler, SV *task_ref, HV *task)
{
    tc_data *data;
    if (!scheduler || SC_TRUE(scheduler, closing))
        return;
    data = TD(task);
    if (data->state >= 2 || TD_FLAG(data, queued))
        return;
    if (TD_TRUE(data, collection) || TD_TRUE(data, channel_op)
        || TD_TRUE(data, group) || TD_HAS(data, io)
        || TD_HAS(data, request)) {
        (void)S_tc_call_perl(aTHX_ TC_GV_ENQUEUE_PP, task_ref, NULL, NULL, NULL);
        return;
    }
    S_tc_bump_epoch(aTHX_ scheduler);
    S_task_registry_add(SC(scheduler), task);
    if (TD_HAS(data, deadline)) {
        HV * const timers = SC_MAP(scheduler, timers);
        if (timers)
            S_tc_timer_add(aTHX_ scheduler, timers, task);
        return;
    }
    if (TD_FLAG(data, external))
        return;
    S_tc_queue_runnable(aTHX_ scheduler, task);
}

static void
S_tc_register(pTHX_ SV *task_ref)
{
    HV * const scheduler = S_tc_scheduler(aTHX);
    SV *owners;
    if (scheduler) {
        HV * const current = S_tc_task(aTHX_ SC_GET(scheduler, current));
        tc_data * const running = current ? S_tc_data_find(current) : NULL;
        SV * const owner = running ? TD_GET(running, owner) : NULL;
        if (owner && SvOK(owner))
            (void)S_tc_call_perl(aTHX_ TC_GV_BIND_OWNER, task_ref, owner,
                                 NULL, NULL);
    }
    /* Record private factory results before enrollment can expose them to
     * the driver. The caller can unwind them even if the factory throws. */
    owners = GvSV(S_tc_gv(aTHX_ TC_GV_REGISTRATION_OWNER));
    if (owners && SvROK(owners) && SvTYPE(SvRV(owners)) == SVt_PVAV)
        av_push(MUTABLE_AV(SvRV(owners)), newSVsv(task_ref));
    if (scheduler)
        S_tc_enqueue(aTHX_ scheduler, task_ref, MUTABLE_HV(SvRV(task_ref)));
}

/* A new XPerl::Task with its fields attached, mortal. */
static SV *
S_tc_task_create(pTHX_ tc_data **data)
{
    HV * const task = newHV();
    SV * const reference = sv_2mortal(newRV_noinc(MUTABLE_SV(task)));
    *data = S_tc_data_attach(aTHX_ task);
    sv_bless(reference, gv_stashpvs("XPerl::Task", GV_ADD));
    return reference;
}

static SV *
S_tc_new(pTHX_ SV *fiber, SV *args)
{
    tc_data *data;
    SV * const reference = S_tc_task_create(aTHX_ &data);
    TD_GET(data, fiber) = newSVsv(fiber);
    TD_GET(data, args) = newSVsv(args);
    TD_GET(data, waiters) = newRV_noinc(MUTABLE_SV(newAV()));
    S_tc_register(aTHX_ reference);
    return reference;
}

/* Returns whether this call settled the task. */
static bool
S_tc_finish(pTHX_ SV *task_ref, IV state, SV *value, SV *release)
{
    HV * const task = MUTABLE_HV(SvRV(task_ref));
    tc_data * const data = TD(task);
    HV *scheduler, *timers = NULL, *source;
    sc_data *sched = NULL;
    tc_id id;
    if (data->state >= 2 || TC_TRUE(task, settling))
        return FALSE;
    /* Native interest must be released and group accounting published
     * before the result. Those paths, and collection observers, are Perl. */
    if (TD_DEFINED(data, token) || TD_TRUE(data, group_owner)
        || TD_TRUE(data, group)
        || S_tc_wake_needs_perl(aTHX_ task)) {
        SV * const result = S_tc_call_perl(aTHX_ TC_GV_FINISH_PP,
            task_ref, sv_2mortal(newSViv(state)), value,
            release ? release : sv_2mortal(newSVpvs("cancelled")));
        return SvTRUE(result);
    }
    scheduler = S_tc_scheduler(aTHX);
    S_tc_id(task, &id);
    if (scheduler) {
        sched = SC(scheduler);
        timers = SC_MAP(scheduler, timers);
        S_tc_bump_epoch(aTHX_ scheduler);
        /* A caught exception can interrupt settlement after the terminal
         * state is stored but before the timer is removed. The next poll
         * must visit that entry to retire it. */
        if (TD_HAS(data, deadline) && SC_TRUE(scheduler, timer_hint)
            && timers && hv_exists(timers, id.bytes, id.length))
            SC_DELETE(scheduler, timer_hint);
        if (state == 2 && SC_EXISTS(scheduler, backend_error)
            && S_task_registry_has(sched, task)) {
            state = 3;
            value = sv_mortalcopy(SC_GET(scheduler, backend_error));
        }
    }
    sv_setsv(state == 2 ? TD_LVALUE(data, value) : TD_LVALUE(data, error), value);
    data->state = state;
    source = S_tc_task(aTHX_ TD_DELETE(data, dependency));
    if (source) {
        tc_data * const awaited = S_tc_data_find(source);
        if (awaited && awaited->state < 2) {
            ++awaited->stale_waiters;
            S_tc_compact_waiters(aTHX_ source);
        }
    }
    (void)TD_DELETE(data, resume_value);
    (void)TD_DELETE(data, resume_error);
    (void)TD_DELETE(data, args);
    (void)TD_DELETE(data, fiber);
    (void)TD_DELETE(data, io);
    (void)TD_DELETE(data, request);
    S_tc_wake(aTHX_ scheduler, task_ref, task);
    /* Free the task at the caller's next statement boundary, as hash
     * deletion did. */
    if (sched && S_task_registry_remove(sched, task))
        sv_2mortal(MUTABLE_SV(task));
    if (timers)
        (void)hv_delete(timers, id.bytes, id.length, 0);
    return TRUE;
}

static void
S_tc_wait(pTHX_ SV *task_ref, SV *dependency_ref)
{
    HV * const task = MUTABLE_HV(SvRV(task_ref));
    tc_data * const data = TD(task);
    HV * const dependency = S_tc_task(aTHX_ dependency_ref);
    tc_data * const awaited = dependency ? S_tc_data_find(dependency) : NULL;
    HV *cursor, *scheduler;
    tc_data *link;
    AV *queue;
    SV *slot;
    SV *weak;
    if (!awaited)
        PERL_THROW_ERROR_ASYNC_TASK_REQUIRED();
    for (cursor = dependency, link = awaited; link; ) {
        if (cursor == task)
            PERL_THROW_ERROR_ASYNC_TASK_CIRCULAR_DEPENDENCY();
        /* Collections and groups need the full cycle analysis. */
        if (TD_TRUE(link, collection) || TD_TRUE(link, group)) {
            (void)S_tc_call_perl(aTHX_ TC_GV_WAIT_PP, task_ref,
                                 dependency_ref, NULL, NULL);
            return;
        }
        cursor = S_tc_task(aTHX_ TD_GET(link, dependency));
        link = cursor ? S_tc_data_find(cursor) : NULL;
    }
    scheduler = S_tc_scheduler(aTHX);
    (void)TD_SET(data, dependency, newRV_inc(MUTABLE_SV(dependency)));
    slot = TD_LVALUE(awaited, waiters);
    if (SvROK(slot) && SvTYPE(SvRV(slot)) == SVt_PVAV)
        queue = MUTABLE_AV(SvRV(slot));
    else {
        queue = newAV();
        sv_setrv_noinc(slot, MUTABLE_SV(queue));
    }
    weak = newRV_inc(MUTABLE_SV(task));
    sv_rvweaken(weak);
    av_push(queue, weak);
    if (awaited->stale_waiters)
        S_tc_compact_waiters(aTHX_ dependency);
    if (awaited->state >= 2) {
        S_tc_wake(aTHX_ scheduler, dependency_ref, dependency);
        S_tc_resume_waiter(aTHX_ scheduler, dependency_ref, dependency, task_ref);
    }
    else {
        S_tc_enqueue(aTHX_ scheduler, dependency_ref, dependency);
    }
}

/* One step of a task body, run inside an eval by S_tc_drive: resume the
 * execution, then act on how it suspended or finished. */
static XS(S_tc_drive_body)
{
    dXSARGS;
    SV * const task_ref = ST(0);
    HV * const task = MUTABLE_HV(SvRV(task_ref));
    tc_data * const data = TD(task);
    HV *scheduler;
    SV *args, *error, *fiber, *packet;
    AV *fields;
    I32 count;
    IV kind;
    PERL_UNUSED_VAR(items);
    args = TD_DELETE(data, args);
    if (!args || !SvOK(args)) {
        AV * const resume = newAV();
        SV * const value = TD_DELETE(data, resume_value);
        av_push(resume, value ? newSVsv(value) : newSV(0));
        args = sv_2mortal(newRV_noinc(MUTABLE_SV(resume)));
    }
    error = TD_DELETE(data, resume_error);
    fiber = TD_GET(data, fiber);
    SP -= items;
    PUSHMARK(SP);
    EXTEND(SP, 3);
    PUSHs(fiber ? fiber : &PL_sv_undef);
    PUSHs(args);
    PUSHs(error ? error : &PL_sv_undef);
    PUTBACK;
    count = call_sv(MUTABLE_SV(S_tc_gv(aTHX_ TC_GV_STEP)), G_SCALAR);
    SPAGAIN;
    packet = count ? POPs : &PL_sv_undef;
    PUTBACK;
    if (!SvROK(packet) || SvTYPE(SvRV(packet)) != SVt_PVAV)
        PERL_THROW_ERROR_ASYNC_TASK_STEP_RESULT();
    fields = MUTABLE_AV(SvRV(packet));
    scheduler = S_tc_scheduler(aTHX);
    if (scheduler && SC_EXISTS(scheduler, backend_error))
        Perl_diag_propagate_exception(aTHX_ sv_mortalcopy(SC_GET(scheduler, backend_error)));
    {
        SV ** const slot = av_fetch(fields, 0, 0);
        kind = slot ? SvIV(*slot) : -1;
    }
    if (kind == 0) {
        SV ** const slot = av_fetch(fields, 1, 0);
        (void)S_tc_finish(aTHX_ task_ref, 2, slot ? *slot : &PL_sv_undef, NULL);
    }
    else if (kind == 2) {
        SV ** const slot = av_fetch(fields, 1, 0);
        S_tc_wait(aTHX_ task_ref, slot ? *slot : &PL_sv_undef);
    }
    else if (kind == 3) {
        (void)TD_SET(data, args, newRV_noinc(MUTABLE_SV(newAV())));
        S_tc_queue_runnable(aTHX_ scheduler, task);
    }
    else {
        PERL_THROW_ERROR_ASYNC_TASK_GENERATOR_YIELD();
    }
    XSRETURN_YES;
}

static bool S_tc_backend_is_libuv(pTHX_ SV *backend);

/* Restores the error variables S_tc_save_errors found clear. */
static void
S_tc_clear_errors(pTHX_ void *unused)
{
    PERL_UNUSED_ARG(unused);
    CLEAR_ERRSV();
    if (SvOK(PERL_ERROR_OBJ))
        PERL_CLEAR_ERROR_OBJ();
}

/* Localizes $@ and ${^ERROR_OBJ} around a call that catches its own
 * exception, as local would, until the enclosing LEAVE. Localizing a
 * variable with magic copies the magic to a new scalar and runs its set
 * magic, both on entry and on restore. The scheduler calls this before
 * every task step, and the variables are almost always clear, so in that
 * case it leaves the scalars in place: it undefines $@, which needs no set
 * magic while ${^ERROR_OBJ} is undefined, and clears both again at LEAVE.
 * That is what restoring them would do. */
static void
S_tc_save_errors(pTHX)
{
    SV * const errsv = GvSV(PL_errgv);
    SV * const object = GvSV(PL_errorobjgv);
    if (errsv && (!object || !SvOK(object)) && SvPOK(errsv) && !SvCUR(errsv)
        && !(SvFLAGS(errsv) & (SVf_ROK | SVf_IOK | SVf_NOK | SVf_READONLY))
        && !(TAINTING_get && SvTAINTED(errsv))) {
        SvOK_off(errsv);
        SAVEDESTRUCTOR_X(S_tc_clear_errors, NULL);
        return;
    }
    save_scalar(PL_errgv);
    save_scalar(PL_errorobjgv);
}

/* Calls a sub and catches its exception. Returns the result, or NULL with
 * the exception in *failure. */
static SV *
S_tc_call_eval(pTHX_ tc_gv_index name, SV *first, SV *second, SV *third,
               SV **failure)
{
    dSP;
    SV *result = NULL;
    I32 count;
    ENTER;
    SAVETMPS;
    S_tc_save_errors(aTHX);
    PUSHMARK(SP);
    EXTEND(SP, 3);
    if (first)
        PUSHs(first);
    if (second)
        PUSHs(second);
    if (third)
        PUSHs(third);
    PUTBACK;
    count = call_sv(MUTABLE_SV(S_tc_gv(aTHX_ name)), G_SCALAR | G_EVAL);
    SPAGAIN;
    if (count)
        result = newSVsv(POPs);
    PUTBACK;
    /* G_EVAL leaves an empty or undefined result when the call died. An
     * exception object can be false, so check the error variables. */
    if (SvOK(PERL_ERROR_OBJ) || SvTRUE(ERRSV)) {
        *failure = sv_mortalcopy(SvOK(PERL_ERROR_OBJ) ? PERL_ERROR_OBJ : ERRSV);
        SvREFCNT_inc_simple_void_NN(*failure);
        SvREFCNT_dec(result);
        result = NULL;
    }
    FREETMPS;
    LEAVE;
    if (*failure)
        sv_2mortal(*failure);
    return result ? sv_2mortal(result) : NULL;
}

/* True when the libuv extension can confirm a parked handle's identity
 * without Perl. An undefined answer leaves the decision to _io_valid. */
static bool
S_tc_handle_valid(pTHX_ SV *io_ref)
{
    SV * const valid = S_tc_call_perl(aTHX_ TC_GV_HANDLE_VALID,
                                      io_ref, NULL, NULL, NULL);
    return SvOK(valid) && SvTRUE(valid);
}

/* Parks a step task on the readiness it requested, as _enqueue_pp and the
 * libuv facade's watch do, for the usual case of a plain task on the
 * native backend. Returns FALSE without changing anything when the task
 * needs the Perl path, which also reports any problem with the handle. */
static bool
S_tc_park_native(pTHX_ HV *scheduler, SV *task_ref, HV *task)
{
    SV * const backend = SC_GET(scheduler, backend);
    tc_data * const data = TD(task);
    SV *io_ref, *token, *id, *failure = NULL;
    HV *facade, *tokens, *requests, *io_map, *timers;
    UV next;

    if (!S_tc_backend_is_libuv(aTHX_ backend) || SC_TRUE(scheduler, closing)
        || SC_EXISTS(scheduler, backend_error) || SC_TRUE(scheduler, preparing_expiry))
        return FALSE;
    if (data->state >= 2 || TD_FLAG(data, queued) || TD_HAS(data, token)
        || TD_HAS(data, request) || TD_TRUE(data, collection)
        || TD_TRUE(data, channel_op) || TD_TRUE(data, group) || TD_FLAG(data, external))
        return FALSE;
    io_ref = TD_GET(data, io);
    if (!io_ref || !SvROK(io_ref) || SvTYPE(SvRV(io_ref)) != SVt_PVHV)
        return FALSE;
    facade = MUTABLE_HV(SvRV(backend));
    tokens = TC_MAP(facade, tokens);
    requests = TC_MAP(facade, requests);
    io_map = SC_MAP(scheduler, io);
    timers = SC_MAP(scheduler, timers);
    if (!tokens || !requests || !io_map || !timers
        || !S_tc_handle_valid(aTHX_ io_ref))
        return FALSE;

    /* Register the task as _enqueue_pp does. */
    S_tc_bump_epoch(aTHX_ scheduler);
    S_task_registry_add(SC(scheduler), task);
    next = SC_DEFINED(scheduler, next_token) ? SvUV(SC_GET(scheduler, next_token)) + 1 : 1;
    token = sv_2mortal(newSVuv(next));
    (void)SC_STORE(scheduler, next_token, newSVuv(next));
    (void)TD_SET(data, token, newSVuv(next));
    (void)hv_store_ent(io_map, token, newRV_inc(MUTABLE_SV(task)), 0);
    if (TD_HAS(data, deadline))
        S_tc_timer_add(aTHX_ scheduler, timers, task);

    /* Watch the descriptor as the facade does, mapping its native ID to
     * the token both ways before the watch can report anything. */
    id = S_tc_call_eval(aTHX_ TC_GV_NEXT_ID, NULL, NULL, NULL, &failure);
    if (id) {
        (void)hv_store_ent(tokens, token, newSVsv(id), 0);
        (void)hv_store_ent(requests, id, newSVsv(token), 0);
        (void)S_tc_call_eval(aTHX_ TC_GV_WATCH, id,
            TC_GET(MUTABLE_HV(SvRV(io_ref)), fd), TC_GET(MUTABLE_HV(SvRV(io_ref)), interest),
            &failure);
        if (!failure && !hv_exists_ent(requests, id, 0))
            (void)S_tc_call_eval(aTHX_ TC_GV_RELEASE, id,
                sv_2mortal(newSViv(0)), NULL, &failure);
    }
    if (failure) {
        SV * const error = S_tc_call_perl(aTHX_ TC_GV_IO_ERROR, task_ref,
                                          failure, NULL, NULL);
        (void)S_tc_finish(aTHX_ task_ref, 3, error, sv_2mortal(newSVpvs("rejected")));
    }
    return TRUE;
}

/* Returns a parked step task to the ready queue after readiness, as
 * _io_rearm and the facade's release do. */
static void
S_tc_rearm_native(pTHX_ HV *scheduler, HV *facade, HV *task, SV *token, SV *id)
{
    SV * const task_ref = sv_2mortal(newRV_inc(MUTABLE_SV(task)));
    HV * const io_map = SC_MAP(scheduler, io);
    HV * const timers = SC_MAP(scheduler, timers);
    tc_data * const data = TD(task);
    SV *failure = NULL;
    tc_id key;

    token = sv_mortalcopy(token);
    id = sv_mortalcopy(id);
    (void)TD_DELETE(data, token);
    if (io_map)
        (void)hv_delete_ent(io_map, token, G_DISCARD, 0);
    (void)TD_DELETE(data, io);

    /* The deadline bounds the wait, and readiness ended it. Parking again
     * restores the deadline. */
    S_tc_id(task, &key);
    if (timers)
        (void)hv_delete(timers, key.bytes, key.length, G_DISCARD);
    (void)TD_DELETE(data, deadline);
    (void)TD_DELETE(data, timeout_error);

    /* Keep the IDs until native retirement succeeds, so run cleanup can
     * retry it. */
    (void)S_tc_call_eval(aTHX_ TC_GV_RELEASE, id,
                         sv_2mortal(newSViv(1)), NULL, &failure);
    if (failure) {
        HV * const interrupted = SC_MAP(scheduler, interrupted_io);
        if (interrupted)
            (void)hv_store_ent(interrupted, token, newRV_inc(MUTABLE_SV(task)), 0);
        (void)S_tc_finish(aTHX_ task_ref, 3, failure, NULL);
        return;
    }
    {
        HV * const requests = TC_MAP(facade, requests);
        HV * const timeout_errors = TC_MAP(facade, timeout_errors);
        HV * const tokens = TC_MAP(facade, tokens);
        if (requests)
            (void)hv_delete_ent(requests, id, G_DISCARD, 0);
        if (timeout_errors)
            (void)hv_delete_ent(timeout_errors, id, G_DISCARD, 0);
        if (tokens)
            (void)hv_delete_ent(tokens, token, G_DISCARD, 0);
    }
    S_tc_queue_runnable(aTHX_ scheduler, task);
}

/* Runs one step of a step task (see _step_task in XPerl/Task.pm). The
 * step has no fiber, so it cannot suspend. It reports what the task does
 * next: finish with a value, park on the readiness it set in its io
 * field, or go to the back of the ready queue. */
static void
S_tc_step(pTHX_ HV *scheduler, SV *task_ref, HV *task)
{
    SV * const step = TD_GET(TD(task), step);
    SV *failure = NULL;
    SV *value = &PL_sv_undef;
    IV next = -1;
    ENTER;
    S_tc_save_errors(aTHX);
    {
        dSP;
        I32 count;
        PUSHMARK(SP);
        XPUSHs(task_ref);
        PUTBACK;
        count = call_sv(step, G_LIST | G_EVAL);
        SPAGAIN;
        /* A step always returns its decision, so an empty list means it
         * died. An exception object can be false, so do not test it. */
        if (count) {
            SV ** const base = SP - count + 1;
            next = SvIV(base[0]);
            if (count > 1)
                value = sv_mortalcopy(base[1]);
        }
        else
            failure = sv_mortalcopy(SvOK(PERL_ERROR_OBJ) ? PERL_ERROR_OBJ : ERRSV);
        SP -= count;
        PUTBACK;
    }
    LEAVE;
    if (failure)
        (void)S_tc_finish(aTHX_ task_ref, 3, failure, NULL);
    else if (next == 0)
        (void)S_tc_finish(aTHX_ task_ref, 2, value, NULL);
    else if (next == 1) {
        bool parked;
        ENTER;
        SAVEI32(PL_sig_hold);
        ++PL_sig_hold;
        parked = S_tc_park_native(aTHX_ scheduler, task_ref, task);
        LEAVE;
        if (!parked)
            S_tc_enqueue(aTHX_ scheduler, task_ref, task);
    }
    else if (next == 2)
        S_tc_queue_runnable(aTHX_ scheduler, task);
    else
        PERL_THROW_ERROR_ASYNC_TASK_STEP_RESULT();
}

static void
S_tc_drive(pTHX_ SV *task_ref)
{
    HV * const scheduler = S_tc_scheduler(aTHX);
    HV *task;
    tc_data *data;
    bool was_running;
    SV *outer_current;
    SV *failure = NULL;
    if (scheduler && SC_EXISTS(scheduler, backend_error))
        Perl_diag_propagate_exception(aTHX_ sv_mortalcopy(SC_GET(scheduler, backend_error)));
    /* Notifications queued alongside ordinary tasks, and groups. */
    if (!SvROK(task_ref) || SvTYPE(SvRV(task_ref)) != SVt_PVHV
        || TD_TRUE(TD(MUTABLE_HV(SvRV(task_ref))), group)) {
        if (SvROK(task_ref) && SvTYPE(SvRV(task_ref)) == SVt_PVHV
            && TD(MUTABLE_HV(SvRV(task_ref)))->state >= 2)
            return;
        (void)S_tc_call_perl(aTHX_ TC_GV_DRIVE_PP, task_ref, NULL, NULL, NULL);
        return;
    }
    task = MUTABLE_HV(SvRV(task_ref));
    data = TD(task);
    if (data->state >= 2)
        return;
    TD_FLAG_SET(data, queued, 0);
    if (TD_FLAG(data, owner_gone)) {
        /* The body's references to its owner are undefined now. Cancel
         * the task rather than resume it. */
        dSP;
        PUSHMARK(SP);
        XPUSHs(task_ref);
        PUTBACK;
        (void)call_method("cancel", G_DISCARD);
        return;
    }
    if (TD_HAS(data, step)) {
        S_tc_step(aTHX_ scheduler, task_ref, task);
        return;
    }
    ENTER;
    S_tc_save_errors(aTHX);
    /* The task runs until this step ends, as local would mark it. */
    was_running = TD_FLAG(data, running);
    TD_FLAG_SET(data, running, 1);
    /* Localize the current task as Perl's local would. The body's
     * statement boundaries can free mortals made here, so the scheduler is
     * held by an explicit reference until the field is restored. */
    SvREFCNT_inc_simple_void_NN(scheduler);
    outer_current = SC_GET(scheduler, current);
    SC_GET(scheduler, current) = newSVsv(task_ref);
    {
        dSP;
        CV * const body = GvCV(S_tc_gv(aTHX_ TC_GV_DRIVE_BODY));
        I32 count;
        bool ok;
        PUSHMARK(SP);
        XPUSHs(task_ref);
        PUTBACK;
        count = call_sv(MUTABLE_SV(body), G_SCALAR | G_EVAL);
        SPAGAIN;
        ok = count == 1 && SvTRUE(POPs);
        PUTBACK;
        if (!ok)
            failure = sv_mortalcopy(SvOK(PERL_ERROR_OBJ) ? PERL_ERROR_OBJ : ERRSV);
    }
    SC_STORE(scheduler, current, outer_current);
    SvREFCNT_dec_NN(scheduler);
    TD_FLAG_SET(data, running, was_running);
    if (failure)
        (void)S_tc_finish(aTHX_ task_ref, 3, failure, NULL);
    /* A cancellation requested while the body ran applies now that it has
     * suspended. A body that finished first has already settled the task. */
    if (TD_HAS(data, cancel_request)) {
        SV * const error = TD_DELETE(data, cancel_request);
        if (data->state < 2) {
            dSP;
            PUSHMARK(SP);
            XPUSHs(task_ref);
            XPUSHs(error ? error : &PL_sv_undef);
            PUTBACK;
            (void)call_method("cancel", G_DISCARD);
        }
    }
    LEAVE;
}

/* The XSUBs replace Perl subs of the same names. Each holds signals for
 * its whole run. */
#define TC_HOLD_SIGNALS \
    ENTER; SAVEI32(PL_sig_hold); ++PL_sig_hold

static HV *
S_tc_task_arg(pTHX_ SV *argument)
{
    HV * const task = S_tc_task(aTHX_ argument);
    if (!task)
        PERL_THROW_ERROR_ASYNC_TASK_REQUIRED();
    return task;
}

static XS(S_tc_xs_queue_runnable)
{
    dXSARGS;
    HV *task;
    if (items != 1)
        croak_xs_usage(cv, "task");
    task = S_tc_task_arg(aTHX_ ST(0));
    TC_HOLD_SIGNALS;
    S_tc_queue_runnable(aTHX_ S_tc_scheduler(aTHX), task);
    LEAVE;
    XSRETURN_EMPTY;
}

static XS(S_tc_xs_compact_waiters)
{
    dXSARGS;
    HV *task;
    if (items != 1)
        croak_xs_usage(cv, "task");
    task = S_tc_task_arg(aTHX_ ST(0));
    TC_HOLD_SIGNALS;
    S_tc_compact_waiters(aTHX_ task);
    LEAVE;
    XSRETURN_EMPTY;
}

static XS(S_tc_xs_resume_waiter)
{
    dXSARGS;
    HV *source;
    if (items != 2)
        croak_xs_usage(cv, "source, waiter");
    source = S_tc_task_arg(aTHX_ ST(0));
    TC_HOLD_SIGNALS;
    S_tc_resume_waiter(aTHX_ S_tc_scheduler(aTHX), ST(0), source, ST(1));
    LEAVE;
    XSRETURN_EMPTY;
}

static XS(S_tc_xs_wake)
{
    dXSARGS;
    HV *task;
    if (items != 1)
        croak_xs_usage(cv, "task");
    task = S_tc_task_arg(aTHX_ ST(0));
    TC_HOLD_SIGNALS;
    S_tc_wake(aTHX_ S_tc_scheduler(aTHX), ST(0), task);
    LEAVE;
    XSRETURN_EMPTY;
}

static XS(S_tc_xs_enqueue)
{
    dXSARGS;
    HV *task;
    if (items != 1)
        croak_xs_usage(cv, "task");
    task = S_tc_task_arg(aTHX_ ST(0));
    TC_HOLD_SIGNALS;
    S_tc_enqueue(aTHX_ S_tc_scheduler(aTHX), ST(0), task);
    LEAVE;
    XSRETURN_EMPTY;
}

static XS(S_tc_xs_register)
{
    dXSARGS;
    if (items != 1)
        croak_xs_usage(cv, "task");
    (void)S_tc_task_arg(aTHX_ ST(0));
    TC_HOLD_SIGNALS;
    S_tc_register(aTHX_ ST(0));
    LEAVE;
    XSRETURN(1);
}

static XS(S_tc_xs_new)
{
    dXSARGS;
    SV *task;
    if (items != 2)
        croak_xs_usage(cv, "fiber, arguments");
    TC_HOLD_SIGNALS;
    task = S_tc_new(aTHX_ ST(0), ST(1));
    LEAVE;
    ST(0) = task;
    XSRETURN(1);
}

static XS(S_tc_xs_finish)
{
    dXSARGS;
    bool settled;
    if (items < 3 || items > 4)
        croak_xs_usage(cv, "task, state, value [, release]");
    (void)S_tc_task_arg(aTHX_ ST(0));
    TC_HOLD_SIGNALS;
    settled = S_tc_finish(aTHX_ ST(0), SvIV(ST(1)), ST(2), items > 3 ? ST(3) : NULL);
    LEAVE;
    ST(0) = sv_2mortal(newSViv(settled));
    XSRETURN(1);
}

static XS(S_tc_xs_wait)
{
    dXSARGS;
    if (items != 2)
        croak_xs_usage(cv, "task, dependency");
    (void)S_tc_task_arg(aTHX_ ST(0));
    TC_HOLD_SIGNALS;
    S_tc_wait(aTHX_ ST(0), ST(1));
    LEAVE;
    XSRETURN_EMPTY;
}

/* The driver holds signals for the whole run; task bodies receive them
 * in their own contexts. */
static XS(S_tc_xs_drive)
{
    dXSARGS;
    if (items != 1)
        croak_xs_usage(cv, "task");
    S_tc_drive(aTHX_ ST(0));
    XSRETURN_EMPTY;
}

/* Driver turns. */

static SV *
S_tc_call_cv(pTHX_ CV *callee, SV *first, SV *second, SV *third)
{
    dSP;
    SV *result;
    I32 count;
    ENTER;
    SAVETMPS;
    PUSHMARK(SP);
    EXTEND(SP, 3);
    if (first)
        PUSHs(first);
    if (second)
        PUSHs(second);
    if (third)
        PUSHs(third);
    PUTBACK;
    count = S_tc_call_scalar(aTHX_ MUTABLE_SV(callee));
    SPAGAIN;
    result = count ? newSVsv(POPs) : newSV(0);
    PUTBACK;
    FREETMPS;
    LEAVE;
    return sv_2mortal(result);
}

/* A sub's current definition when something has replaced the native one,
 * otherwise NULL. Tests replace the clock and some driver steps, and the
 * driver must call a replacement through its name. */
static CV *
S_tc_replaced(pTHX_ tc_gv_index name, XSUBADDR_t native)
{
    GV * const gv = S_tc_gv(aTHX_ name);
    CV * const callee = gv ? GvCV(gv) : NULL;
    if (!callee)
        PERL_THROW_ERROR_CALL_LOOKUP_UNDEFINED_NAMED_SUBROUTINE(sv_2mortal(newSVpv(tc_gv_names[name], 0)));
    return CvISXSUB(callee) && CvXSUB(callee) == native ? NULL : callee;
}

#if defined(CLOCK_MONOTONIC) && defined(_POSIX_TIMERS) && _POSIX_TIMERS > 0
#  define TC_NATIVE_CLOCK

static NV
S_tc_clock(pTHX)
{
    struct timespec now;
    if (clock_gettime(CLOCK_MONOTONIC, &now))
        PERL_THROW_ERROR_ASYNC_CLOCK_UNAVAILABLE();
    return (NV)now.tv_sec + (NV)now.tv_nsec / 1e9;
}

/* The scheduler's clock. Timers, I/O deadlines and the libuv backend all
 * measure seconds on this same monotonic clock. */
static XS(S_tc_xs_now)
{
    dXSARGS;
    if (items)
        croak_xs_usage(cv, "");
    XSRETURN_NV(S_tc_clock(aTHX));
}
#endif

static NV
S_tc_now(pTHX)
{
#ifdef TC_NATIVE_CLOCK
    CV * const replaced = S_tc_replaced(aTHX_ TC_GV_NOW, S_tc_xs_now);
    if (!replaced)
        return S_tc_clock(aTHX);
#else
    CV * const replaced = GvCV(S_tc_gv(aTHX_ TC_GV_NOW));
#endif
    return SvNV(S_tc_call_cv(aTHX_ replaced, NULL, NULL, NULL));
}

/* The driver's delivery point: run pending handlers now, outside any of
 * its evals, so that an exception from one ends the run. */
static void
S_tc_dispatch_signals(pTHX)
{
    if (PL_sig_pending) {
        ENTER;
        SAVEI32(PL_sig_hold);
        PL_sig_hold = 0;
        PL_signalhook(aTHX);
        LEAVE;
    }
}

/* Finishes the due timers, unless an earlier one in the batch finished
 * them already. */
static void
S_tc_timers_finish(pTHX_ HV *timers, AV *due)
{
    Size_t index;
    for (index = 0; index < av_count(due); ++index) {
        SV * const task_ref = AvARRAY(due)[index];
        HV * const task = MUTABLE_HV(SvRV(task_ref));
        tc_data * const data = TD(task);
        HV *io;
        tc_id id;
        if (data->state >= 2)
            continue;
        S_tc_id(task, &id);
        (void)hv_delete(timers, id.bytes, id.length, 0);
        if ((io = S_tc_sv_map(TD_GET(data, io)))) {
            SV * const error = TC_GET(io, timeout_error);
            (void)S_tc_finish(aTHX_ task_ref, 3, error ? error : &PL_sv_undef, NULL);
        }
        else if (TD_HAS(data, timeout_error)) {
            (void)S_tc_finish(aTHX_ task_ref, 3, TD_GET(data, timeout_error), NULL);
        }
        else {
            (void)S_tc_finish(aTHX_ task_ref, 2, &PL_sv_undef, NULL);
        }
    }
}

/* Whether a due task has a native request, whose backend must withdraw
 * the whole due batch before any of it finishes. The Perl implementation
 * does that. */
static bool
S_tc_timers_native_request(pTHX_ AV *due)
{
    Size_t index;
    for (index = 0; index < av_count(due); ++index)
        if (TD_HAS(TD(MUTABLE_HV(SvRV(AvARRAY(due)[index]))), token))
            return TRUE;
    return FALSE;
}

/* Finishes the due timers from the heap. Returns FALSE, having changed
 * nothing, when the heap cannot answer and the caller must scan. */
static bool
S_tc_poll_timers_heap(pTHX_ HV *scheduler, HV *timers, NV now)
{
    AV *heap, *due, *taken;
    SV *top;

    if (!S_tc_timer_first(aTHX_ scheduler, timers))
        return FALSE;

    heap = S_tc_timer_heap(aTHX_ scheduler);
    due = MUTABLE_AV(sv_2mortal(MUTABLE_SV(newAV())));
    taken = MUTABLE_AV(sv_2mortal(MUTABLE_SV(newAV())));
    while ((top = S_tc_timer_first(aTHX_ scheduler, timers)) && SvNVX(top) <= now) {
        HV * const task = S_tc_timer_live(aTHX_ timers, top);
        av_push(taken, S_tc_timer_pop(aTHX_ heap));
        av_push(due, newRV_inc(MUTABLE_SV(task)));
    }
    if (!av_count(due))
        return TRUE;

    if (S_tc_timers_native_request(aTHX_ due)) {
        /* The Perl implementation finds the batch in the hash. Put the
         * entries back for any timer it leaves pending. */
        SV *entry;
        while ((entry = av_pop(taken)) != &PL_sv_undef)
            S_tc_timer_push(aTHX_ heap, entry);
        (void)S_tc_call_perl(aTHX_ TC_GV_POLL_TIMERS_PP, NULL, NULL, NULL, NULL);
        return TRUE;
    }
    S_tc_timers_finish(aTHX_ timers, due);
    return TRUE;
}

/* Finishes the timers that are due. The heap finds them, unless it cannot
 * answer. Then the hash is scanned, and registries of 64 or more use the
 * Perl implementation's scan boundary, as do deadlines on native requests,
 * whose backend must withdraw the whole due batch first. */
static void
S_tc_poll_timers_native(pTHX_ HV *scheduler)
{
    HV *timers;
    AV *due, *stale;
    HE *entry;
    NV now;
    Size_t index;
    if (SC_EXISTS(scheduler, backend_error))
        Perl_diag_propagate_exception(aTHX_ sv_mortalcopy(SC_GET(scheduler, backend_error)));
    timers = SC_MAP(scheduler, timers);
    if (!timers)
        return;
    if (!HvUSEDKEYS(timers)) {
        S_tc_timer_reset(aTHX_ scheduler);
        return;
    }
    now = S_tc_now(aTHX);
    if (S_tc_poll_timers_heap(aTHX_ scheduler, timers, now))
        return;
    if (HvUSEDKEYS(timers) >= 64) {
        (void)S_tc_call_perl(aTHX_ TC_GV_POLL_TIMERS_PP, NULL, NULL, NULL, NULL);
        return;
    }
    due = MUTABLE_AV(sv_2mortal(MUTABLE_SV(newAV())));
    stale = MUTABLE_AV(sv_2mortal(MUTABLE_SV(newAV())));
    (void)hv_iterinit(timers);
    while ((entry = hv_iternext(timers))) {
        SV * const value = HeVAL(entry);
        HV * const task = S_tc_task(aTHX_ value);
        tc_data * const data = task ? S_tc_data_find(task) : NULL;
        SV *deadline;
        if (!SvTRUE(value))
            continue;
        if (!data) {
            (void)S_tc_call_perl(aTHX_ TC_GV_POLL_TIMERS_PP, NULL, NULL, NULL, NULL);
            return;
        }
        if (data->state >= 2) {
            av_push(stale, newSVhek(HeKEY_hek(entry)));
            continue;
        }
        /* An object deadline compares through its overloading. */
        deadline = TD_GET(data, deadline);
        if (!deadline || SvROK(deadline) || SvGMAGICAL(deadline)) {
            (void)S_tc_call_perl(aTHX_ TC_GV_POLL_TIMERS_PP, NULL, NULL, NULL, NULL);
            return;
        }
        if (SvNV(deadline) <= now)
            av_push(due, newRV_inc(MUTABLE_SV(task)));
    }
    for (index = 0; index < av_count(stale); ++index)
        (void)hv_delete_ent(timers, AvARRAY(stale)[index], 0, 0);
    if (!av_count(due))
        return;
    if (S_tc_timers_native_request(aTHX_ due)) {
        (void)S_tc_call_perl(aTHX_ TC_GV_POLL_TIMERS_PP, NULL, NULL, NULL, NULL);
        return;
    }
    S_tc_timers_finish(aTHX_ timers, due);
}

/* _timer_add($task) registers a task whose deadline is set as a pending
 * timer of the running scheduler. */
static XS(S_tc_xs_timer_add)
{
    dXSARGS;
    HV *scheduler, *timers, *task;
    if (items != 1)
        croak_xs_usage(cv, "task");
    scheduler = S_tc_scheduler(aTHX);
    timers = scheduler ? SC_MAP(scheduler, timers) : NULL;
    task = S_tc_task(aTHX_ ST(0));
    if (timers && task)
        S_tc_timer_add(aTHX_ scheduler, timers, task);
    XSRETURN_EMPTY;
}

/* _timer_next() returns (1, $deadline) for the earliest pending timer,
 * (1, undef) when there is none, and an empty list when the heap cannot
 * answer and the caller must scan the timers itself. */
static XS(S_tc_xs_timer_next)
{
    dXSARGS;
    HV *scheduler, *timers;
    SV *top;
    if (items)
        croak_xs_usage(cv, "");
    scheduler = S_tc_scheduler(aTHX);
    if (!scheduler)
        XSRETURN_EMPTY;
    timers = SC_MAP(scheduler, timers);
    EXTEND(SP, 2);
    if (!timers || !HvUSEDKEYS(timers)) {
        ST(0) = &PL_sv_yes;
        ST(1) = &PL_sv_undef;
        XSRETURN(2);
    }
    top = S_tc_timer_first(aTHX_ scheduler, timers);
    if (!top)
        XSRETURN_EMPTY;
    ST(0) = &PL_sv_yes;
    ST(1) = sv_2mortal(newSVnv(SvNVX(top)));
    XSRETURN(2);
}

static XS(S_tc_xs_poll_timers);

static void
S_tc_poll_timers(pTHX_ HV *scheduler)
{
    CV * const replaced = S_tc_replaced(aTHX_ TC_GV_POLL_TIMERS, S_tc_xs_poll_timers);
    if (replaced)
        (void)S_tc_call_cv(aTHX_ replaced, NULL, NULL, NULL);
    else
        S_tc_poll_timers_native(aTHX_ scheduler);
}

static XS(S_tc_xs_poll_timers)
{
    dXSARGS;
    HV *scheduler;
    if (items)
        croak_xs_usage(cv, "");
    scheduler = S_tc_scheduler(aTHX);
    if (scheduler) {
        TC_HOLD_SIGNALS;
        S_tc_poll_timers_native(aTHX_ scheduler);
        LEAVE;
    }
    XSRETURN_EMPTY;
}

/* Whether the backend has native work outstanding that needs pumping even
 * though no task watches a handle. */
static bool
S_tc_backend_pending_native(pTHX_ HV *scheduler)
{
    SV * const backend = scheduler ? SC_GET(scheduler, backend) : NULL;
    bool pending;
    if (!backend || !SvTRUE(backend) || !SvROK(backend) || !SvOBJECT(SvRV(backend))
        || !gv_fetchmeth_pvn(SvSTASH(SvRV(backend)), "needs_pump", 10, -1, 0))
        return FALSE;
    /* The libuv facade's needs_pump asks its extension both questions. */
    if (S_tc_backend_is_libuv(aTHX_ backend))
        return SvTRUE(S_tc_call_perl(aTHX_ TC_GV_HAS_SERVICE,
                                     NULL, NULL, NULL, NULL))
            && SvTRUE(S_tc_call_perl(aTHX_ TC_GV_PENDING,
                                     NULL, NULL, NULL, NULL));
    {
        dSP;
        I32 count;
        ENTER;
        SAVETMPS;
        PUSHMARK(SP);
        XPUSHs(backend);
        PUTBACK;
        count = call_method("needs_pump", G_SCALAR);
        SPAGAIN;
        pending = count && SvTRUE(POPs);
        PUTBACK;
        FREETMPS;
        LEAVE;
    }
    return pending;
}

static XS(S_tc_xs_backend_pending)
{
    dXSARGS;
    if (items)
        croak_xs_usage(cv, "");
    ST(0) = boolSV(S_tc_backend_pending_native(aTHX_ S_tc_scheduler(aTHX)));
    XSRETURN(1);
}

static bool
S_tc_backend_pending(pTHX_ HV *scheduler)
{
    CV * const replaced = S_tc_replaced(aTHX_ TC_GV_BACKEND_PENDING,
                                        S_tc_xs_backend_pending);
    if (replaced)
        return SvTRUE(S_tc_call_cv(aTHX_ replaced, NULL, NULL, NULL));
    return S_tc_backend_pending_native(aTHX_ scheduler);
}

static bool
S_tc_io_waiting(pTHX_ HV *scheduler)
{
    HV *map = SC_MAP(scheduler, io_batches);
    if (map && HvUSEDKEYS(map))
        return TRUE;
    map = SC_MAP(scheduler, io);
    if (map && HvUSEDKEYS(map))
        return TRUE;
    return S_tc_backend_pending(aTHX_ scheduler);
}

static bool
S_tc_backend_is_libuv(pTHX_ SV *backend)
{
    const char *name;
    if (!backend || !SvROK(backend) || !SvOBJECT(SvRV(backend)))
        return FALSE;
    name = HvNAME(SvSTASH(SvRV(backend)));
    return name && strEQ(name, "XPerl::Task::Backend::Libuv");
}

/* Delivers readiness to parked step tasks without entering Perl, in the
 * order libuv reports it and at most as many rows as a Perl delivery slice.
 * Native rows stay listed until they are released, so at the first row
 * this cannot handle it returns FALSE, and _poll_io collects that row and
 * the ones after it. */
static bool
S_tc_deliver_native(pTHX_ HV *scheduler)
{
    SV * const backend = SC_GET(scheduler, backend);
    SV * const root_ref = SC_GET(scheduler, root);
    HV *facade, *requests, *io_map;
    tc_data *root;
    SV *rows_ref;
    AV *rows;
    SSize_t index, count;
    IV delivered = 0;

    if (!root_ref || !SvROK(root_ref))
        return FALSE;
    root = TD(MUTABLE_HV(SvRV(root_ref)));
    facade = MUTABLE_HV(SvRV(backend));
    requests = TC_MAP(facade, requests);
    io_map = SC_MAP(scheduler, io);
    if (!requests || !io_map)
        return FALSE;

    /* A Perl delivery slice finishes due timers first. */
    S_tc_poll_timers(aTHX_ scheduler);
    if (SC_EXISTS(scheduler, backend_error))
        return FALSE;

    rows_ref = S_tc_call_perl(aTHX_ TC_GV_EVENTS,
                              NULL, NULL, NULL, NULL);
    if (!SvROK(rows_ref) || SvTYPE(SvRV(rows_ref)) != SVt_PVAV)
        return FALSE;
    rows = MUTABLE_AV(SvRV(rows_ref));
    count = av_count(rows);
    for (index = 0; index < count; ++index) {
        SV ** const row_slot = av_fetch(rows, index, 0);
        AV *row;
        SV **id, **kind, *io_ref;
        HE *entry;
        SV *token;
        HV *task;
        tc_data *data;

        if (root->state >= 2 || delivered >= 64)
            return TRUE;
        if (!row_slot || !SvROK(*row_slot) || SvTYPE(SvRV(*row_slot)) != SVt_PVAV)
            return FALSE;
        row = MUTABLE_AV(SvRV(*row_slot));
        id = av_fetch(row, 0, 0);
        kind = av_fetch(row, 3, 0);
        if (!id || !kind || !SvOK(*kind) || !strEQ(SvPV_nolen(*kind), "ready"))
            return FALSE;

        /* The facade skips a row whose watch it has already forgotten. */
        entry = hv_fetch_ent(requests, *id, 0, 0);
        if (!entry)
            continue;
        token = HeVAL(entry);
        entry = hv_fetch_ent(io_map, token, 0, 0);
        if (!entry || !SvROK(HeVAL(entry)))
            return FALSE;
        task = MUTABLE_HV(SvRV(HeVAL(entry)));
        data = TD(task);
        io_ref = TD_GET(data, io);
        if (!TD_HAS(data, step) || data->state >= 2
            || !io_ref || !SvROK(io_ref) || !S_tc_handle_valid(aTHX_ io_ref))
            return FALSE;
        S_tc_rearm_native(aTHX_ scheduler, facade, task, token, *id);
        ++delivered;
        if (SC_EXISTS(scheduler, backend_error))
            return FALSE;
    }
    return TRUE;
}

/* Pumps I/O events before a ready task runs, so readiness is seen before
 * the next task can change the clock. Native watches own duplicates, so
 * they keep watching the original endpoint if a caller replaces its
 * descriptor. The defensive sweep of parked handles runs at most once in
 * 64 turns, and only when the descriptor count has moved, so quiet handles
 * do not make every turn expensive. Admission and delivery check identity
 * separately. */
static void
S_tc_pump_io(pTHX_ HV *scheduler)
{
    SV * const backend = SC_GET(scheduler, backend);
    bool validate = TRUE;
    if (S_tc_backend_is_libuv(aTHX_ backend)) {
        IV remaining = SC_IV(scheduler, io_scan_remaining);
        validate = FALSE;
        if (!remaining) {
            validate = SvTRUE(S_tc_call_perl(aTHX_ TC_GV_IO_SWEEP_DUE,
                                             NULL, NULL, NULL, NULL));
            remaining = 64;
        }
        SC_SET_IV(scheduler, io_scan_remaining, remaining - 1);
    }
    else {
        SC_SET_IV(scheduler, io_scan_remaining, 0);
    }
    if (!S_tc_io_waiting(aTHX_ scheduler))
        return;
    /* Most turns find nothing ready. With no sweep due and no batch
     * queued, pump the loop and check for events without entering Perl.
     * As in _poll_io, an empty poll still finishes due timers. Readiness
     * for parked step tasks is delivered here too. A pending libuv write
     * needs the facade's guarded pump, so it takes the Perl path, as does
     * any other event. */
    if (!validate && !SC_EXISTS(scheduler, backend_error)
        && !SC_TRUE(scheduler, closing) && !SC_TRUE(scheduler, preparing_expiry)) {
        HV * const batches = SC_MAP(scheduler, io_batches);
        if ((!batches || !HvUSEDKEYS(batches))
            && SvTRUE(S_tc_call_perl(aTHX_ TC_GV_HAS_SERVICE,
                                     NULL, NULL, NULL, NULL))
            && SvTRUE(S_tc_call_perl(aTHX_ TC_GV_PUMP_UNLESS_WRITING,
                                     NULL, NULL, NULL, NULL))) {
            bool done;
            if (!SvTRUE(S_tc_call_perl(aTHX_ TC_GV_READY,
                                       NULL, NULL, NULL, NULL))) {
                S_tc_poll_timers(aTHX_ scheduler);
                return;
            }
            ENTER;
            SAVEI32(PL_sig_hold);
            ++PL_sig_hold;
            done = S_tc_deliver_native(aTHX_ scheduler);
            LEAVE;
            if (done)
                return;
        }
    }
    (void)S_tc_call_perl(aTHX_ TC_GV_POLL_IO, sv_2mortal(newSViv(0)),
                             sv_2mortal(newSViv(0)), boolSV(validate), NULL);
}

/* Runs driver turns while a task is ready. Each turn delivers signals,
 * finishes due timers, pumps I/O and runs one ready task. Returns TRUE
 * when nothing is ready and the root is unfinished, leaving the idle
 * decision to the caller, or FALSE once the root has finished.
 *
 * The idle driver checks owned tasks for released owners. A driver that
 * always has work never gets there, so every TC_OWNER_SETTLE_TURNS turns
 * this loop offers the same check. _owner_settle_due limits itself to once
 * a second and returns at once when no task is owned. */
#define TC_OWNER_SETTLE_TURNS 256

static bool
S_tc_run_ready(pTHX_ HV *scheduler, HV *root_hv)
{
    tc_data * const root = TD(root_hv);
    bool idle = FALSE;
    U32 settle_countdown = TC_OWNER_SETTLE_TURNS;
    ENTER;
    SAVETMPS;
    for (;;) {
        AV *ready;
        SV *task;
        if (root->state >= 2)
            break;
        S_tc_dispatch_signals(aTHX);
        S_tc_poll_timers(aTHX_ scheduler);
        if (root->state >= 2)
            break;
        ready = SC_ARRAY(scheduler, ready);
        if (!ready || !av_count(ready)) {
            SC_SET_IV(scheduler, io_scan_remaining, 0);
            idle = TRUE;
            break;
        }
        S_tc_pump_io(aTHX_ scheduler);
        if (root->state >= 2)
            break;
        ready = SC_ARRAY(scheduler, ready);
        if (!ready || !av_count(ready)) {
            idle = TRUE;
            break;
        }
        task = sv_2mortal(av_shift(ready));
        S_tc_drive(aTHX_ task);
        FREETMPS;
        if (!--settle_countdown) {
            settle_countdown = TC_OWNER_SETTLE_TURNS;
            (void)S_tc_call_perl(aTHX_ TC_GV_OWNER_SETTLE_DUE,
                                 NULL, NULL, NULL, NULL);
            FREETMPS;
        }
    }
    FREETMPS;
    LEAVE;
    return idle;
}

/* _bump_epoch() records that the running scheduler's state changed. */
static XS(S_tc_xs_bump_epoch)
{
    dXSARGS;
    HV *scheduler;
    if (items)
        croak_xs_usage(cv, "");
    scheduler = S_tc_scheduler(aTHX);
    if (!scheduler)
        PERL_THROW_ERROR_ASYNC_DRIVER_NOT_RUNNING();
    S_tc_bump_epoch(aTHX_ scheduler);
    XSRETURN_EMPTY;
}

static XS(S_tc_xs_run_ready)
{
    dXSARGS;
    HV *scheduler, *root;
    if (items != 1)
        croak_xs_usage(cv, "root");
    root = S_tc_task_arg(aTHX_ ST(0));
    scheduler = S_tc_scheduler(aTHX);
    if (!scheduler)
        PERL_THROW_ERROR_ASYNC_DRIVER_NOT_RUNNING();
    ST(0) = boolSV(S_tc_run_ready(aTHX_ scheduler, root));
    XSRETURN(1);
}

/* Perl code reads and changes the fields in a task's structure through
 * accessors: _get_NAME, _set_NAME, _has_NAME and _delete_NAME for the
 * value fields, and _get_NAME and _set_NAME for the integers and flags.
 * They take the task as an ordinary argument, so they also work on the
 * unblessed observer records of collections. Each accessor is registered
 * once per field, which it finds in XSANY. */
static tc_data *
S_tc_data_arg(pTHX_ SV *argument)
{
    HV * const hv = S_tc_task(aTHX_ argument);
    tc_data * const data = hv ? S_tc_data_find(hv) : NULL;
    if (!data)
        PERL_THROW_ERROR_ASYNC_TASK_RECORD();
    return data;
}

/* Gives the field itself, as a hash element would, so its magic applies
 * when the caller reads it. */
static XS(S_tc_xs_slot_get)
{
    dXSARGS;
    dXSI32;
    tc_data *data;
    if (items != 1)
        croak_xs_usage(cv, "task");
    data = S_tc_data_arg(aTHX_ ST(0));
    ST(0) = data->slot[ix] ? data->slot[ix] : &PL_sv_undef;
    XSRETURN(1);
}

/* Assigns in place, as assigning to a hash element does. */
static XS(S_tc_xs_slot_set)
{
    dXSARGS;
    dXSI32;
    tc_data *data;
    if (items != 2)
        croak_xs_usage(cv, "task, value");
    data = S_tc_data_arg(aTHX_ ST(0));
    if (data->slot[ix])
        sv_setsv_mg(data->slot[ix], ST(1));
    else
        data->slot[ix] = newSVsv(ST(1));
    XSRETURN_EMPTY;
}

static XS(S_tc_xs_slot_has)
{
    dXSARGS;
    dXSI32;
    tc_data *data;
    if (items != 1)
        croak_xs_usage(cv, "task");
    data = S_tc_data_arg(aTHX_ ST(0));
    ST(0) = boolSV(data->slot[ix]);
    XSRETURN(1);
}

static XS(S_tc_xs_slot_delete)
{
    dXSARGS;
    dXSI32;
    tc_data *data;
    SV *old;
    if (items != 1)
        croak_xs_usage(cv, "task");
    data = S_tc_data_arg(aTHX_ ST(0));
    old = data->slot[ix];
    data->slot[ix] = NULL;
    ST(0) = old ? sv_2mortal(old) : &PL_sv_undef;
    XSRETURN(1);
}

static XS(S_tc_xs_int_get)
{
    dXSARGS;
    dXSI32;
    tc_data *data;
    if (items != 1)
        croak_xs_usage(cv, "task");
    data = S_tc_data_arg(aTHX_ ST(0));
    XSRETURN_IV(*S_tc_int(data, ix));
}

static XS(S_tc_xs_int_set)
{
    dXSARGS;
    dXSI32;
    tc_data *data;
    if (items != 2)
        croak_xs_usage(cv, "task, value");
    data = S_tc_data_arg(aTHX_ ST(0));
    *S_tc_int(data, ix) = SvIV(ST(1));
    XSRETURN_EMPTY;
}

static XS(S_tc_xs_flag_get)
{
    dXSARGS;
    dXSI32;
    tc_data *data;
    if (items != 1)
        croak_xs_usage(cv, "task");
    data = S_tc_data_arg(aTHX_ ST(0));
    ST(0) = boolSV(data->flags & (U32)ix);
    XSRETURN(1);
}

static XS(S_tc_xs_flag_set)
{
    dXSARGS;
    dXSI32;
    tc_data *data;
    if (items != 2)
        croak_xs_usage(cv, "task, value");
    data = S_tc_data_arg(aTHX_ ST(0));
    if (SvTRUE(ST(1)))
        data->flags |= (U32)ix;
    else
        data->flags &= ~(U32)ix;
    XSRETURN_EMPTY;
}

/* The scheduler accessors: _sched_get_NAME, _sched_set_NAME,
 * _sched_has_NAME and _sched_delete_NAME, which take the scheduler hash
 * and behave as the task slot accessors do. */
static sc_data *
S_sc_data_arg(pTHX_ SV *argument)
{
    sc_data * const data = SvROK(argument) && SvTYPE(SvRV(argument)) == SVt_PVHV
        ? S_sc_data_find(MUTABLE_HV(SvRV(argument))) : NULL;
    if (!data)
        PERL_THROW_ERROR_ASYNC_SCHEDULER_RECORD();
    return data;
}

/* The task registry for Perl code, which passes the scheduler and the
 * task as references:
 *
 *   _sched_register_task($scheduler, $task)
 *   _sched_unregister_task($scheduler, $task)  whether it was registered
 *   _sched_task_registered($scheduler, $task)
 *   _sched_registered_tasks($scheduler)        references to every task
 *   _sched_registered_count($scheduler)
 */
static HV *
S_sc_xs_hash_arg(pTHX_ CV *cv, SV *arg, const char *usage)
{
    if (!SvROK(arg) || SvTYPE(SvRV(arg)) != SVt_PVHV)
        croak_xs_usage(cv, usage);
    return MUTABLE_HV(SvRV(arg));
}

static XS(S_sc_xs_register_task)
{
    dXSARGS;
    if (items != 2)
        croak_xs_usage(cv, "scheduler, task");
    S_task_registry_add(SC(S_sc_xs_hash_arg(aTHX_ cv, ST(0), "scheduler, task")),
                        S_sc_xs_hash_arg(aTHX_ cv, ST(1), "scheduler, task"));
    XSRETURN_EMPTY;
}

static XS(S_sc_xs_unregister_task)
{
    dXSARGS;
    HV *task;
    bool removed;
    if (items != 2)
        croak_xs_usage(cv, "scheduler, task");
    task = S_sc_xs_hash_arg(aTHX_ cv, ST(1), "scheduler, task");
    removed = S_task_registry_remove(SC(S_sc_xs_hash_arg(aTHX_ cv, ST(0),
                                                          "scheduler, task")), task);
    /* The task lives to the end of the caller's statement, as a value
     * deleted from a hash does. */
    if (removed)
        sv_2mortal(MUTABLE_SV(task));
    ST(0) = boolSV(removed);
    XSRETURN(1);
}

static XS(S_sc_xs_task_registered)
{
    dXSARGS;
    if (items != 2)
        croak_xs_usage(cv, "scheduler, task");
    ST(0) = boolSV(S_task_registry_has(
        SC(S_sc_xs_hash_arg(aTHX_ cv, ST(0), "scheduler, task")),
        S_sc_xs_hash_arg(aTHX_ cv, ST(1), "scheduler, task")));
    XSRETURN(1);
}

static XS(S_sc_xs_registered_tasks)
{
    dXSARGS;
    sc_data *sched;
    if (items != 1)
        croak_xs_usage(cv, "scheduler");
    sched = SC(S_sc_xs_hash_arg(aTHX_ cv, ST(0), "scheduler"));
    SP -= items;
    if (sched->tasks) {
        INTHASH_ITER_t iter;
        INTHASH_ENTRY_t *entry;
        EXTEND(SP, (SSize_t)inthash_count(sched->tasks));
        inthash_iter_init(sched->tasks, &iter);
        while ((entry = inthash_iter_next(&iter)))
            mPUSHs(newRV_inc((SV *)entry->value));
    }
    PUTBACK;
}

static XS(S_sc_xs_registered_count)
{
    dXSARGS;
    sc_data *sched;
    if (items != 1)
        croak_xs_usage(cv, "scheduler");
    sched = SC(S_sc_xs_hash_arg(aTHX_ cv, ST(0), "scheduler"));
    XSRETURN_UV(sched->tasks ? inthash_count(sched->tasks) : 0);
}

static XS(S_sc_xs_slot_get)
{
    dXSARGS;
    dXSI32;
    sc_data *data;
    if (items != 1)
        croak_xs_usage(cv, "scheduler");
    data = S_sc_data_arg(aTHX_ ST(0));
    ST(0) = data->slot[ix] ? data->slot[ix] : &PL_sv_undef;
    XSRETURN(1);
}

static XS(S_sc_xs_slot_set)
{
    dXSARGS;
    dXSI32;
    sc_data *data;
    if (items != 2)
        croak_xs_usage(cv, "scheduler, value");
    data = S_sc_data_arg(aTHX_ ST(0));
    if (data->slot[ix])
        sv_setsv_mg(data->slot[ix], ST(1));
    else
        data->slot[ix] = newSVsv(ST(1));
    XSRETURN_EMPTY;
}

static XS(S_sc_xs_slot_has)
{
    dXSARGS;
    dXSI32;
    sc_data *data;
    if (items != 1)
        croak_xs_usage(cv, "scheduler");
    data = S_sc_data_arg(aTHX_ ST(0));
    ST(0) = boolSV(data->slot[ix]);
    XSRETURN(1);
}

static XS(S_sc_xs_slot_delete)
{
    dXSARGS;
    dXSI32;
    sc_data *data;
    SV *old;
    if (items != 1)
        croak_xs_usage(cv, "scheduler");
    data = S_sc_data_arg(aTHX_ ST(0));
    old = data->slot[ix];
    data->slot[ix] = NULL;
    ST(0) = old ? sv_2mortal(old) : &PL_sv_undef;
    XSRETURN(1);
}

/* _sched_new(name => value, ...) makes an unblessed scheduler hash. Its
 * structure takes the fields named in SC_SLOT_LIST, and the hash the
 * rest. */
static XS(S_sc_xs_new)
{
    dXSARGS;
    HV *hv;
    sc_data *data;
    SV *reference;
    I32 index;
    if (items & 1)
        croak_xs_usage(cv, "name => value, ...");
    hv = newHV();
    reference = sv_2mortal(newRV_noinc(MUTABLE_SV(hv)));
    data = S_sc_data_attach(aTHX_ hv);
    for (index = 0; index < items; index += 2) {
        STRLEN length;
        const char * const key = SvPV_const(ST(index), length);
        I32 slot;
        for (slot = 0; slot < SCS_COUNT; ++slot)
            if (strlen(sc_slot_names[slot]) == length
                && memEQ(key, sc_slot_names[slot], length))
                break;
        if (slot < SCS_COUNT) {
            SvREFCNT_dec(data->slot[slot]);
            data->slot[slot] = newSVsv(ST(index + 1));
        }
        else
            (void)hv_store_ent(hv, ST(index), newSVsv(ST(index + 1)), 0);
    }
    ST(0) = reference;
    XSRETURN(1);
}

/* Stores one constructor argument: a structure field when the name is
 * one, otherwise a hash entry. */
static void
S_tc_init_field(pTHX_ HV *hv, tc_data *data, SV *name, SV *value)
{
    STRLEN length;
    const char * const key = SvPV_const(name, length);
    I32 index;
#define TC_INIT_NAME_IS(text) (length == sizeof(text) - 1 && memEQ(key, text, length))
    for (index = 0; index < TCS_COUNT; ++index) {
        if (strlen(tc_slot_names[index]) == length
            && memEQ(key, tc_slot_names[index], length)) {
            SvREFCNT_dec(data->slot[index]);
            data->slot[index] = newSVsv(value);
            return;
        }
    }
    if (TC_INIT_NAME_IS("state"))
        data->state = SvIV(value);
    else if (TC_INIT_NAME_IS("stale_waiters"))
        data->stale_waiters = SvIV(value);
#define TC_INIT_FLAG(flag, bit) \
    else if (TC_INIT_NAME_IS(#flag)) \
        TD_FLAG_SET(data, flag, SvTRUE(value));
    TC_FLAG_LIST(TC_INIT_FLAG)
#undef TC_INIT_FLAG
    else
        (void)hv_store_ent(hv, name, newSVsv(value), 0);
#undef TC_INIT_NAME_IS
}

/* _task_new($class, name => value, ...) makes a task, or with an
 * undefined class an unblessed record such as a collection's observer. */
static XS(S_tc_xs_task_new)
{
    dXSARGS;
    HV *hv, *stash = NULL;
    tc_data *data;
    SV *reference;
    I32 index;
    if (items < 1 || !(items & 1))
        croak_xs_usage(cv, "class, name => value, ...");
    /* Callers pass the invocant of a class method. Check it as bless
     * would, before anything is built. */
    if (SvOK(ST(0))) {
        SvGETMAGIC(ST(0));
        if (SvROK(ST(0)) && !SvAMAGIC(ST(0)))
            PERL_THROW_ERROR_OBJECT_BLESS_INVALID_CLASS_NAME_REFERENCE();
        stash = gv_stashsv(ST(0), GV_ADD);
        if (SvROK(ST(0)) && !SvAMAGIC(ST(0)))
            PERL_THROW_ERROR_OBJECT_BLESS_INVALID_CLASS_NAME_REFERENCE();
    }
    hv = newHV();
    reference = sv_2mortal(newRV_noinc(MUTABLE_SV(hv)));
    data = S_tc_data_attach(aTHX_ hv);
    for (index = 1; index < items; index += 2)
        S_tc_init_field(aTHX_ hv, data, ST(index), ST(index + 1));
    if (stash)
        sv_bless(reference, stash);
    ST(0) = reference;
    XSRETURN(1);
}

/* _new_step($step, $operation) makes and registers a step task, as
 * _step_task does. */
static XS(S_tc_xs_new_step)
{
    dXSARGS;
    tc_data *data;
    SV *reference;
    if (items != 2)
        croak_xs_usage(cv, "step, operation");
    TC_HOLD_SIGNALS;
    reference = S_tc_task_create(aTHX_ &data);
    TD_GET(data, waiters) = newRV_noinc(MUTABLE_SV(newAV()));
    TD_GET(data, step) = newSVsv(ST(0));
    TD_GET(data, op) = newSVsv(ST(1));
    S_tc_register(aTHX_ reference);
    LEAVE;
    ST(0) = reference;
    XSRETURN(1);
}

static void
S_tc_boot_field(pTHX_ const char *action, const char *field, XSUBADDR_t xsub,
                const char *prototype, I32 index)
{
    SV * const name = sv_2mortal(Perl_newSVpvf(aTHX_ "XPerl::Task::_%s_%s",
                                               action, field));
    CV * const cv = newXS_flags(SvPV_nolen(name), xsub, __FILE__, prototype, 0);
    CvXSUBANY(cv).any_i32 = index;
}

/* Installs the field accessors. XPerl::Task calls this as it loads, so
 * programs that never use tasks do not pay for them. */
static XS(S_tc_xs_boot_fields)
{
    dXSARGS;
    I32 index;
    if (items)
        croak_xs_usage(cv, "");
    for (index = 0; index < TCS_COUNT; ++index) {
        S_tc_boot_field(aTHX_ "get", tc_slot_names[index], S_tc_xs_slot_get, "$", index);
        S_tc_boot_field(aTHX_ "set", tc_slot_names[index], S_tc_xs_slot_set, "$$", index);
        S_tc_boot_field(aTHX_ "has", tc_slot_names[index], S_tc_xs_slot_has, "$", index);
        S_tc_boot_field(aTHX_ "delete", tc_slot_names[index], S_tc_xs_slot_delete, "$", index);
    }
#define TC_BOOT_INT(name) \
    S_tc_boot_field(aTHX_ "get", #name, S_tc_xs_int_get, "$", TCI_##name); \
    S_tc_boot_field(aTHX_ "set", #name, S_tc_xs_int_set, "$$", TCI_##name);
    TC_INT_LIST(TC_BOOT_INT)
#undef TC_BOOT_INT
#define TC_BOOT_FLAG(name, bit) \
    S_tc_boot_field(aTHX_ "get", #name, S_tc_xs_flag_get, "$", bit); \
    S_tc_boot_field(aTHX_ "set", #name, S_tc_xs_flag_set, "$$", bit);
    TC_FLAG_LIST(TC_BOOT_FLAG)
#undef TC_BOOT_FLAG
    for (index = 0; index < SCS_COUNT; ++index) {
        S_tc_boot_field(aTHX_ "sched_get", sc_slot_names[index], S_sc_xs_slot_get, "$", index);
        S_tc_boot_field(aTHX_ "sched_set", sc_slot_names[index], S_sc_xs_slot_set, "$$", index);
        S_tc_boot_field(aTHX_ "sched_has", sc_slot_names[index], S_sc_xs_slot_has, "$", index);
        S_tc_boot_field(aTHX_ "sched_delete", sc_slot_names[index], S_sc_xs_slot_delete, "$", index);
    }
    newXS_flags("XPerl::Task::_sched_new", S_sc_xs_new, __FILE__, "@", 0);
    newXS_flags("XPerl::Task::_sched_register_task", S_sc_xs_register_task, __FILE__, "$$", 0);
    newXS_flags("XPerl::Task::_sched_unregister_task", S_sc_xs_unregister_task, __FILE__, "$$", 0);
    newXS_flags("XPerl::Task::_sched_task_registered", S_sc_xs_task_registered, __FILE__, "$$", 0);
    newXS_flags("XPerl::Task::_sched_registered_tasks", S_sc_xs_registered_tasks, __FILE__, "$", 0);
    newXS_flags("XPerl::Task::_sched_registered_count", S_sc_xs_registered_count, __FILE__, "$", 0);
    newXS_flags("XPerl::Task::_task_new", S_tc_xs_task_new, __FILE__, "$@", 0);
    newXS_flags("XPerl::Task::_new_step", S_tc_xs_new_step, __FILE__, "$$", 0);
    XSRETURN_EMPTY;
}

static void
S_tc_boot(pTHX)
{
    newXS_flags("XPerl::Task::_boot_fields", S_tc_xs_boot_fields, __FILE__, "", 0);
#ifdef TC_NATIVE_CLOCK
    newXS_flags("XPerl::Task::_now", S_tc_xs_now, __FILE__, "", 0);
#endif
    newXS_flags("XPerl::Task::_poll_timers", S_tc_xs_poll_timers, __FILE__, "", 0);
    newXS_flags("XPerl::Task::_timer_add", S_tc_xs_timer_add, __FILE__, "$", 0);
    newXS_flags("XPerl::Task::_timer_next", S_tc_xs_timer_next, __FILE__, "", 0);
    newXS_flags("XPerl::Task::_backend_pending", S_tc_xs_backend_pending, __FILE__, "", 0);
    newXS_flags("XPerl::Task::_run_ready", S_tc_xs_run_ready, __FILE__, "$", 0);
    newXS_flags("XPerl::Task::_bump_epoch", S_tc_xs_bump_epoch, __FILE__, "", 0);
    newXS_flags("XPerl::Task::_queue_runnable", S_tc_xs_queue_runnable, __FILE__, "$", 0);
    newXS_flags("XPerl::Task::_compact_waiters", S_tc_xs_compact_waiters, __FILE__, "$", 0);
    newXS_flags("XPerl::Task::_resume_waiter", S_tc_xs_resume_waiter, __FILE__, "$$", 0);
    newXS_flags("XPerl::Task::_wake", S_tc_xs_wake, __FILE__, "$", 0);
    newXS_flags("XPerl::Task::_enqueue", S_tc_xs_enqueue, __FILE__, "$", 0);
    newXS_flags("XPerl::Task::_register", S_tc_xs_register, __FILE__, "$", 0);
    newXS_flags("XPerl::Task::_new", S_tc_xs_new, __FILE__, "$$", 0);
    newXS_flags("XPerl::Task::_finish", S_tc_xs_finish, __FILE__, "$$$;$", 0);
    newXS_flags("XPerl::Task::_wait", S_tc_xs_wait, __FILE__, "$$", 0);
    newXS_flags("XPerl::Task::_drive", S_tc_xs_drive, __FILE__, "$", 0);
    newXS_flags("XPerl::Task::_drive_body", S_tc_drive_body, __FILE__, "$", 0);
}

#endif
