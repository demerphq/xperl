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

/* Keys are bare names from TC_KEY_LIST, such as TC_GET(task, state). Each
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
    X(TC_GV_POLL_IO, "XPerl::Task::_poll_io", SVt_PVCV)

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
    X(args) \
    X(backend) \
    X(backend_error) \
    X(cancel_request) \
    X(channel_op) \
    X(closing) \
    X(collection) \
    X(collection_owner) \
    X(current) \
    X(deadline) \
    X(dependency) \
    X(editing_waiters) \
    X(epoch) \
    X(error) \
    X(external) \
    X(fd) \
    X(fiber) \
    X(group) \
    X(group_owner) \
    X(interrupted_io) \
    X(io) \
    X(io_batches) \
    X(interest) \
    X(io_scan_remaining) \
    X(next_token) \
    X(owner) \
    X(owner_gone) \
    X(preparing_expiry) \
    X(queued) \
    X(ready) \
    X(request) \
    X(requests) \
    X(resume_error) \
    X(resume_value) \
    X(root) \
    X(settling) \
    X(stale_waiters) \
    X(state) \
    X(step) \
    X(tasks) \
    X(timeout_error) \
    X(timeout_errors) \
    X(timer_hint) \
    X(timers) \
    X(token) \
    X(tokens) \
    X(value) \
    X(waiters)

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
    HE * const entry = hv_fetch_ent(hv, key, 0, 0);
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

static void
S_tc_bump_epoch(pTHX_ HV *scheduler)
{
    SV ** const slot = TC_SLOT(scheduler, epoch, 1);
    sv_setuv(*slot, (SvOK(*slot) ? SvUV(*slot) : 0) + 1);
}

/* Calls a sub in scalar context with the arguments already pushed after a
 * mark, and leaves its result on the stack. Many of the driver's calls go
 * to XSUBs, such as the libuv facade's queries, and call_sv costs more
 * than they do. An XSUB is called directly, as pp_entersub would call it,
 * under a scalar-context op as call_sv provides, keeping only the last
 * value it returns. Returns the number of values left, 0 or 1. */
static I32
S_tc_call_scalar(pTHX_ SV *callee)
{
    CV *cv = NULL;
    if (callee && isGV_with_GP(callee))
        cv = GvCV((GV *)callee);
    else if (callee && SvTYPE(callee) == SVt_PVCV)
        cv = (CV *)callee;
    if (cv && CvISXSUB(cv)) {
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
    AV *ready;
    if (!scheduler || TC_TRUE(scheduler, closing) || TC_IV(task, state) >= 2
        || TC_TRUE(task, queued) || TC_DEFINED(task, dependency))
        return;
    ready = TC_ARRAY(scheduler, ready);
    if (!ready)
        return;
    TC_SET_IV(task, queued, 1);
    av_push(ready, newRV_inc(MUTABLE_SV(task)));
}

/* Drops waiters that no longer wait on this task once they make up most
 * of its queue. Cancelled waiters leave their entries behind. */
static void
S_tc_compact_waiters(pTHX_ HV *source)
{
    AV *queue;
    SSize_t length, index, retained = 0;
    IV stale;
    if (TC_IV(source, state) >= 2 || TC_TRUE(source, editing_waiters))
        return;
    stale = TC_IV(source, stale_waiters);
    queue = TC_ARRAY(source, waiters);
    if (!queue)
        return;
    length = av_count(queue);
    if (stale < 32 || stale * 2 < length)
        return;
    (void)TC_DELETE_FLAGS(source, stale_waiters, G_DISCARD);
    for (index = 0; index < length; ++index) {
        SV ** const slot = av_fetch(queue, index, 0);
        HV * const waiter = slot ? S_tc_task(aTHX_ *slot) : NULL;
        SV *dependency;
        if (!waiter || TC_IV(waiter, state) >= 2)
            continue;
        dependency = TC_GET(waiter, dependency);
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
    SV *dependency;
    if (!waiter || TC_IV(waiter, state) >= 2)
        return;
    dependency = TC_GET(waiter, dependency);
    if (dependency)
        SvGETMAGIC(dependency);
    if (!dependency || !SvROK(dependency) || SvRV(dependency) != MUTABLE_SV(source))
        return;
    if (TC_EXISTS(waiter, collection_owner)) {
        (void)S_tc_call_perl(aTHX_ TC_GV_OBSERVE_COLLECTION,
                             source_ref, waiter_ref, NULL, NULL);
        return;
    }
    TC_DELETE(waiter, dependency);
    if (TC_IV(source, state) == 3) {
        SV * const error = TC_GET(source, error);
        (void)TC_STORE(waiter, resume_error, error ? newSVsv(error) : newSV(0));
    }
    else {
        SV * const value = TC_GET(source, value);
        (void)TC_STORE(waiter, resume_value, value ? newSVsv(value) : newSV(0));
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
    AV * const waiters = TC_ARRAY(task, waiters);
    SV *result;
    SSize_t index;
    const SSize_t count = waiters ? av_count(waiters) : 0;
    if (!count)
        return FALSE;
    result = TC_GET(task, value);
    if (result && SvMAGICAL(result))
        return TRUE;
    result = TC_GET(task, error);
    if (result && SvMAGICAL(result))
        return TRUE;
    for (index = 0; index < count; ++index) {
        SV ** const slot = av_fetch(waiters, index, 0);
        HV * const waiter = slot ? S_tc_task(aTHX_ *slot) : NULL;
        SV *dependency;
        if (!waiter)
            continue;
        if (TC_EXISTS(waiter, collection_owner))
            return TRUE;
        dependency = TC_GET(waiter, dependency);
        if (dependency && SvMAGICAL(dependency))
            return TRUE;
    }
    return FALSE;
}

static void
S_tc_wake(pTHX_ HV *scheduler, SV *task_ref, HV *task)
{
    AV * const waiters = TC_ARRAY(task, waiters);
    SSize_t index, count;
    if (!waiters || !(count = av_count(waiters)))
        return;
    if (S_tc_wake_needs_perl(aTHX_ task)) {
        (void)S_tc_call_perl(aTHX_ TC_GV_WAKE_PP, task_ref, NULL, NULL, NULL);
        return;
    }
    sv_2mortal(SvREFCNT_inc_simple_NN(MUTABLE_SV(waiters)));
    (void)TC_DELETE_FLAGS(task, stale_waiters, G_DISCARD);
    TC_DELETE(task, waiters);
    for (index = 0; index < count; ++index) {
        SV ** const slot = av_fetch(waiters, index, 0);
        if (slot)
            S_tc_resume_waiter(aTHX_ scheduler, task_ref, task, *slot);
    }
}

static void
S_tc_enqueue(pTHX_ HV *scheduler, SV *task_ref, HV *task)
{
    HV *registry;
    tc_id id;
    if (!scheduler || TC_TRUE(scheduler, closing))
        return;
    if (TC_IV(task, state) >= 2 || TC_TRUE(task, queued))
        return;
    if (TC_TRUE(task, collection) || TC_TRUE(task, channel_op)
        || TC_TRUE(task, group) || TC_EXISTS(task, io)
        || TC_EXISTS(task, request)) {
        (void)S_tc_call_perl(aTHX_ TC_GV_ENQUEUE_PP, task_ref, NULL, NULL, NULL);
        return;
    }
    S_tc_bump_epoch(aTHX_ scheduler);
    S_tc_id(task, &id);
    registry = TC_MAP(scheduler, tasks);
    if (registry)
        (void)hv_store(registry, id.bytes, id.length, newRV_inc(MUTABLE_SV(task)), 0);
    if (TC_EXISTS(task, deadline)) {
        HV * const timers = TC_MAP(scheduler, timers);
        if (timers)
            (void)hv_store(timers, id.bytes, id.length, newRV_inc(MUTABLE_SV(task)), 0);
        return;
    }
    if (TC_TRUE(task, external))
        return;
    S_tc_queue_runnable(aTHX_ scheduler, task);
}

static void
S_tc_register(pTHX_ SV *task_ref)
{
    HV * const scheduler = S_tc_scheduler(aTHX);
    SV *owners;
    if (scheduler) {
        HV * const current = S_tc_task(aTHX_ TC_GET(scheduler, current));
        SV * const owner = current ? TC_GET(current, owner) : NULL;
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

static SV *
S_tc_new(pTHX_ SV *fiber, SV *args)
{
    HV * const task = newHV();
    SV * const reference = sv_2mortal(newRV_noinc(MUTABLE_SV(task)));
    (void)TC_STORE(task, state, newSViv(0));
    (void)TC_STORE(task, fiber, newSVsv(fiber));
    (void)TC_STORE(task, args, newSVsv(args));
    (void)TC_STORE(task, waiters, newRV_noinc(MUTABLE_SV(newAV())));
    sv_bless(reference, gv_stashpvs("XPerl::Task", GV_ADD));
    S_tc_register(aTHX_ reference);
    return reference;
}

/* Returns whether this call settled the task. */
static bool
S_tc_finish(pTHX_ SV *task_ref, IV state, SV *value, SV *release)
{
    HV * const task = MUTABLE_HV(SvRV(task_ref));
    HV *scheduler, *registry = NULL, *timers = NULL;
    SV *dependency;
    tc_id id;
    if (TC_IV(task, state) >= 2 || TC_TRUE(task, settling))
        return FALSE;
    /* Native interest must be released and group accounting published
     * before the result. Those paths, and collection observers, are Perl. */
    if (TC_DEFINED(task, token) || TC_TRUE(task, group_owner)
        || TC_TRUE(task, group)
        || S_tc_wake_needs_perl(aTHX_ task)) {
        SV * const result = S_tc_call_perl(aTHX_ TC_GV_FINISH_PP,
            task_ref, sv_2mortal(newSViv(state)), value,
            release ? release : sv_2mortal(newSVpvs("cancelled")));
        return SvTRUE(result);
    }
    scheduler = S_tc_scheduler(aTHX);
    S_tc_id(task, &id);
    if (scheduler) {
        registry = TC_MAP(scheduler, tasks);
        timers = TC_MAP(scheduler, timers);
        S_tc_bump_epoch(aTHX_ scheduler);
        /* A caught exception can interrupt settlement after the terminal
         * state is stored but before the timer is removed. The next poll
         * must visit that entry to retire it. */
        if (TC_TRUE(scheduler, timer_hint) && TC_EXISTS(task, deadline)
            && timers && hv_exists(timers, id.bytes, id.length))
            TC_DELETE(scheduler, timer_hint);
        if (state == 2 && TC_EXISTS(scheduler, backend_error)
            && registry && hv_exists(registry, id.bytes, id.length)) {
            state = 3;
            value = sv_mortalcopy(TC_GET(scheduler, backend_error));
        }
    }
    {
        SV ** const slot = state == 2 ? TC_SLOT(task, value, 1)
                                      : TC_SLOT(task, error, 1);
        sv_setsv(*slot, value);
    }
    TC_SET_IV(task, state, state);
    dependency = TC_DELETE_FLAGS(task, dependency, 0);
    if (dependency && SvROK(dependency)) {
        HV * const source = MUTABLE_HV(SvRV(dependency));
        if (TC_IV(source, state) < 2) {
            SV ** const slot = TC_SLOT(source, stale_waiters, 1);
            sv_setiv(*slot, (SvOK(*slot) ? SvIV(*slot) : 0) + 1);
            S_tc_compact_waiters(aTHX_ source);
        }
    }
    TC_DELETE(task, resume_value);
    TC_DELETE(task, resume_error);
    TC_DELETE(task, args);
    TC_DELETE(task, fiber);
    TC_DELETE(task, io);
    TC_DELETE(task, request);
    S_tc_wake(aTHX_ scheduler, task_ref, task);
    if (registry)
        (void)hv_delete(registry, id.bytes, id.length, 0);
    if (timers)
        (void)hv_delete(timers, id.bytes, id.length, 0);
    return TRUE;
}

static void
S_tc_wait(pTHX_ SV *task_ref, SV *dependency_ref)
{
    HV * const task = MUTABLE_HV(SvRV(task_ref));
    HV * const dependency = S_tc_task(aTHX_ dependency_ref);
    HV *cursor, *scheduler;
    AV *queue;
    SV **slot;
    SV *weak;
    if (!dependency)
        PERL_THROW_ERROR_ASYNC_TASK_REQUIRED();
    for (cursor = dependency; cursor; cursor = S_tc_task(aTHX_ TC_GET(cursor, dependency))) {
        if (cursor == task)
            PERL_THROW_ERROR_ASYNC_TASK_CIRCULAR_DEPENDENCY();
        /* Collections and groups need the full cycle analysis. */
        if (TC_TRUE(cursor, collection) || TC_TRUE(cursor, group)) {
            (void)S_tc_call_perl(aTHX_ TC_GV_WAIT_PP, task_ref,
                                 dependency_ref, NULL, NULL);
            return;
        }
    }
    scheduler = S_tc_scheduler(aTHX);
    (void)TC_STORE(task, dependency, newRV_inc(MUTABLE_SV(dependency)));
    slot = TC_SLOT(dependency, waiters, 1);
    if (SvROK(*slot) && SvTYPE(SvRV(*slot)) == SVt_PVAV)
        queue = MUTABLE_AV(SvRV(*slot));
    else {
        queue = newAV();
        sv_setrv_noinc(*slot, MUTABLE_SV(queue));
    }
    weak = newRV_inc(MUTABLE_SV(task));
    sv_rvweaken(weak);
    av_push(queue, weak);
    if (TC_TRUE(dependency, stale_waiters))
        S_tc_compact_waiters(aTHX_ dependency);
    if (TC_IV(dependency, state) >= 2) {
        S_tc_wake(aTHX_ scheduler, dependency_ref, dependency);
        S_tc_resume_waiter(aTHX_ scheduler, dependency_ref, dependency, task_ref);
    }
    else {
        S_tc_enqueue(aTHX_ scheduler, dependency_ref, dependency);
    }
}

/* Restores a hash entry changed for the length of one drive step, as
 * local would. */
typedef struct {
    HV *hash;
    const char *key;
    I32 length;
    SV *old;
    bool existed;
} tc_local;

static void
S_tc_local_set(pTHX_ tc_local *local, HV *hash, const char *key, I32 length, SV *value)
{
    SV **slot;
    local->hash = hash;
    local->key = key;
    local->length = length;
    slot = hv_fetch(hash, key, length, 0);
    local->existed = slot != NULL;
    local->old = slot ? newSVsv(*slot) : NULL;
    slot = hv_fetch(hash, key, length, 1);
    sv_setsv(*slot, value);
}

static void
S_tc_local_restore(pTHX_ tc_local *local)
{
    if (local->existed) {
        SV ** const slot = hv_fetch(local->hash, local->key, local->length, 1);
        sv_setsv(*slot, local->old);
        SvREFCNT_dec(local->old);
    }
    else {
        (void)hv_delete(local->hash, local->key, local->length, G_DISCARD);
    }
}

/* One step of a task body, run inside an eval by S_tc_drive: resume the
 * execution, then act on how it suspended or finished. */
static XS(S_tc_drive_body)
{
    dXSARGS;
    SV * const task_ref = ST(0);
    HV * const task = MUTABLE_HV(SvRV(task_ref));
    HV *scheduler;
    SV *args, *error, *fiber, *packet;
    AV *fields;
    I32 count;
    IV kind;
    PERL_UNUSED_VAR(items);
    args = TC_DELETE_FLAGS(task, args, 0);
    if (!args || !SvOK(args)) {
        AV * const resume = newAV();
        SV * const value = TC_DELETE_FLAGS(task, resume_value, 0);
        av_push(resume, value ? newSVsv(value) : newSV(0));
        args = sv_2mortal(newRV_noinc(MUTABLE_SV(resume)));
    }
    error = TC_DELETE_FLAGS(task, resume_error, 0);
    fiber = TC_GET(task, fiber);
    SP -= items;
    PUSHMARK(SP);
    EXTEND(SP, 4);
    PUSHs(fiber ? fiber : &PL_sv_undef);
    PUSHs(args);
    PUSHs(error ? error : &PL_sv_undef);
    PUSHs(&PL_sv_undef);
    PUTBACK;
    count = call_sv(MUTABLE_SV(S_tc_gv(aTHX_ TC_GV_STEP)), G_SCALAR);
    SPAGAIN;
    packet = count ? POPs : &PL_sv_undef;
    PUTBACK;
    if (!SvROK(packet) || SvTYPE(SvRV(packet)) != SVt_PVAV)
        PERL_THROW_ERROR_ASYNC_TASK_STEP_RESULT();
    fields = MUTABLE_AV(SvRV(packet));
    scheduler = S_tc_scheduler(aTHX);
    if (scheduler && TC_EXISTS(scheduler, backend_error))
        Perl_diag_propagate_exception(aTHX_ sv_mortalcopy(TC_GET(scheduler, backend_error)));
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
        (void)TC_STORE(task, args, newRV_noinc(MUTABLE_SV(newAV())));
        S_tc_queue_runnable(aTHX_ scheduler, task);
    }
    else {
        PERL_THROW_ERROR_ASYNC_TASK_GENERATOR_YIELD();
    }
    XSRETURN_YES;
}

static bool S_tc_backend_is_libuv(pTHX_ SV *backend);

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
    save_scalar(PL_errgv);
    save_scalar(PL_errorobjgv);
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
    SV * const backend = TC_GET(scheduler, backend);
    SV *io_ref, *token, *id, *failure = NULL;
    HV *facade, *tokens, *requests, *io_map, *registry, *timers;
    tc_id key;
    UV next;

    if (!S_tc_backend_is_libuv(aTHX_ backend) || TC_TRUE(scheduler, closing)
        || TC_EXISTS(scheduler, backend_error) || TC_TRUE(scheduler, preparing_expiry))
        return FALSE;
    if (TC_IV(task, state) >= 2 || TC_TRUE(task, queued) || TC_EXISTS(task, token)
        || TC_EXISTS(task, request) || TC_TRUE(task, collection)
        || TC_TRUE(task, channel_op) || TC_TRUE(task, group) || TC_TRUE(task, external))
        return FALSE;
    io_ref = TC_GET(task, io);
    if (!io_ref || !SvROK(io_ref) || SvTYPE(SvRV(io_ref)) != SVt_PVHV)
        return FALSE;
    facade = MUTABLE_HV(SvRV(backend));
    tokens = TC_MAP(facade, tokens);
    requests = TC_MAP(facade, requests);
    io_map = TC_MAP(scheduler, io);
    registry = TC_MAP(scheduler, tasks);
    timers = TC_MAP(scheduler, timers);
    if (!tokens || !requests || !io_map || !registry || !timers
        || !S_tc_handle_valid(aTHX_ io_ref))
        return FALSE;

    /* Register the task as _enqueue_pp does. */
    S_tc_bump_epoch(aTHX_ scheduler);
    S_tc_id(task, &key);
    (void)hv_store(registry, key.bytes, key.length, newRV_inc(MUTABLE_SV(task)), 0);
    next = TC_DEFINED(scheduler, next_token) ? SvUV(TC_GET(scheduler, next_token)) + 1 : 1;
    token = sv_2mortal(newSVuv(next));
    (void)TC_STORE(scheduler, next_token, newSVuv(next));
    (void)TC_STORE(task, token, newSVuv(next));
    (void)hv_store_ent(io_map, token, newRV_inc(MUTABLE_SV(task)), 0);
    if (TC_EXISTS(task, deadline))
        (void)hv_store(timers, key.bytes, key.length, newRV_inc(MUTABLE_SV(task)), 0);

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
    HV * const io_map = TC_MAP(scheduler, io);
    HV * const timers = TC_MAP(scheduler, timers);
    SV *failure = NULL;
    tc_id key;

    token = sv_mortalcopy(token);
    id = sv_mortalcopy(id);
    TC_DELETE(task, token);
    if (io_map)
        (void)hv_delete_ent(io_map, token, G_DISCARD, 0);
    TC_DELETE(task, io);

    /* The deadline bounds the wait, and readiness ended it. Parking again
     * restores the deadline. */
    S_tc_id(task, &key);
    if (timers)
        (void)hv_delete(timers, key.bytes, key.length, G_DISCARD);
    TC_DELETE(task, deadline);
    TC_DELETE(task, timeout_error);

    /* Keep the IDs until native retirement succeeds, so run cleanup can
     * retry it. */
    (void)S_tc_call_eval(aTHX_ TC_GV_RELEASE, id,
                         sv_2mortal(newSViv(1)), NULL, &failure);
    if (failure) {
        HV * const interrupted = TC_MAP(scheduler, interrupted_io);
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
    SV * const step = TC_GET(task, step);
    SV *failure = NULL;
    SV *value = &PL_sv_undef;
    IV next = -1;
    ENTER;
    save_scalar(PL_errgv);
    save_scalar(PL_errorobjgv);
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
    tc_local running, current;
    SV *failure = NULL;
    if (scheduler && TC_EXISTS(scheduler, backend_error))
        Perl_diag_propagate_exception(aTHX_ sv_mortalcopy(TC_GET(scheduler, backend_error)));
    /* Notifications queued alongside ordinary tasks, and groups. */
    if (!SvROK(task_ref) || SvTYPE(SvRV(task_ref)) != SVt_PVHV
        || TC_TRUE(MUTABLE_HV(SvRV(task_ref)), group)) {
        if (SvROK(task_ref) && SvTYPE(SvRV(task_ref)) == SVt_PVHV
            && TC_IV(MUTABLE_HV(SvRV(task_ref)), state) >= 2)
            return;
        (void)S_tc_call_perl(aTHX_ TC_GV_DRIVE_PP, task_ref, NULL, NULL, NULL);
        return;
    }
    task = MUTABLE_HV(SvRV(task_ref));
    if (TC_IV(task, state) >= 2)
        return;
    TC_SET_IV(task, queued, 0);
    if (TC_TRUE(task, owner_gone)) {
        /* The body's references to its owner are undefined now. Cancel
         * the task rather than resume it. */
        dSP;
        PUSHMARK(SP);
        XPUSHs(task_ref);
        PUTBACK;
        (void)call_method("cancel", G_DISCARD);
        return;
    }
    if (TC_EXISTS(task, step)) {
        S_tc_step(aTHX_ scheduler, task_ref, task);
        return;
    }
    ENTER;
    save_scalar(PL_errgv);
    save_scalar(PL_errorobjgv);
    S_tc_local_set(aTHX_ &running, task, STR_WITH_LEN("running"), &PL_sv_yes);
    S_tc_local_set(aTHX_ &current, scheduler, STR_WITH_LEN("current"), task_ref);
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
    S_tc_local_restore(aTHX_ &current);
    S_tc_local_restore(aTHX_ &running);
    if (failure)
        (void)S_tc_finish(aTHX_ task_ref, 3, failure, NULL);
    /* A cancellation requested while the body ran applies now that it has
     * suspended. A body that finished first has already settled the task. */
    if (TC_EXISTS(task, cancel_request)) {
        SV * const error = TC_DELETE_FLAGS(task, cancel_request, 0);
        if (TC_IV(task, state) < 2) {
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

/* Finishes the timers that are due. Registries of 64 or more use the Perl
 * implementation's scan boundary, as do deadlines on native requests,
 * whose backend must withdraw the whole due batch first. */
static void
S_tc_poll_timers_native(pTHX_ HV *scheduler)
{
    HV *timers;
    AV *due, *stale;
    HE *entry;
    NV now;
    Size_t index;
    if (TC_EXISTS(scheduler, backend_error))
        Perl_diag_propagate_exception(aTHX_ sv_mortalcopy(TC_GET(scheduler, backend_error)));
    timers = TC_MAP(scheduler, timers);
    if (!timers || !HvUSEDKEYS(timers))
        return;
    if (HvUSEDKEYS(timers) >= 64) {
        (void)S_tc_call_perl(aTHX_ TC_GV_POLL_TIMERS_PP, NULL, NULL, NULL, NULL);
        return;
    }
    now = S_tc_now(aTHX);
    due = MUTABLE_AV(sv_2mortal(MUTABLE_SV(newAV())));
    stale = MUTABLE_AV(sv_2mortal(MUTABLE_SV(newAV())));
    (void)hv_iterinit(timers);
    while ((entry = hv_iternext(timers))) {
        SV * const value = HeVAL(entry);
        HV * const task = S_tc_task(aTHX_ value);
        SV *deadline;
        if (!SvTRUE(value))
            continue;
        if (!task) {
            (void)S_tc_call_perl(aTHX_ TC_GV_POLL_TIMERS_PP, NULL, NULL, NULL, NULL);
            return;
        }
        if (TC_IV(task, state) >= 2) {
            av_push(stale, newSVhek(HeKEY_hek(entry)));
            continue;
        }
        /* An object deadline compares through its overloading. */
        deadline = TC_GET(task, deadline);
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
    for (index = 0; index < av_count(due); ++index) {
        if (TC_EXISTS(MUTABLE_HV(SvRV(AvARRAY(due)[index])), token)) {
            (void)S_tc_call_perl(aTHX_ TC_GV_POLL_TIMERS_PP, NULL, NULL, NULL, NULL);
            return;
        }
    }
    for (index = 0; index < av_count(due); ++index) {
        SV * const task_ref = AvARRAY(due)[index];
        HV * const task = MUTABLE_HV(SvRV(task_ref));
        HV *io;
        tc_id id;
        if (TC_IV(task, state) >= 2)
            continue;
        S_tc_id(task, &id);
        (void)hv_delete(timers, id.bytes, id.length, 0);
        if ((io = TC_MAP(task, io))) {
            SV * const error = TC_GET(io, timeout_error);
            (void)S_tc_finish(aTHX_ task_ref, 3, error ? error : &PL_sv_undef, NULL);
        }
        else if (TC_EXISTS(task, timeout_error)) {
            (void)S_tc_finish(aTHX_ task_ref, 3, TC_GET(task, timeout_error), NULL);
        }
        else {
            (void)S_tc_finish(aTHX_ task_ref, 2, &PL_sv_undef, NULL);
        }
    }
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
    SV * const backend = scheduler ? TC_GET(scheduler, backend) : NULL;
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
    HV *map = TC_MAP(scheduler, io_batches);
    if (map && HvUSEDKEYS(map))
        return TRUE;
    map = TC_MAP(scheduler, io);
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
    SV * const backend = TC_GET(scheduler, backend);
    SV * const root_ref = TC_GET(scheduler, root);
    HV *facade, *requests, *io_map, *root;
    SV *rows_ref;
    AV *rows;
    SSize_t index, count;
    IV delivered = 0;

    if (!root_ref || !SvROK(root_ref))
        return FALSE;
    root = MUTABLE_HV(SvRV(root_ref));
    facade = MUTABLE_HV(SvRV(backend));
    requests = TC_MAP(facade, requests);
    io_map = TC_MAP(scheduler, io);
    if (!requests || !io_map)
        return FALSE;

    /* A Perl delivery slice finishes due timers first. */
    S_tc_poll_timers(aTHX_ scheduler);
    if (TC_EXISTS(scheduler, backend_error))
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

        if (TC_IV(root, state) >= 2 || delivered >= 64)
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
        io_ref = TC_GET(task, io);
        if (!TC_EXISTS(task, step) || TC_IV(task, state) >= 2
            || !io_ref || !SvROK(io_ref) || !S_tc_handle_valid(aTHX_ io_ref))
            return FALSE;
        S_tc_rearm_native(aTHX_ scheduler, facade, task, token, *id);
        ++delivered;
        if (TC_EXISTS(scheduler, backend_error))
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
    SV * const backend = TC_GET(scheduler, backend);
    bool validate = TRUE;
    if (S_tc_backend_is_libuv(aTHX_ backend)) {
        IV remaining = TC_IV(scheduler, io_scan_remaining);
        validate = FALSE;
        if (!remaining) {
            validate = SvTRUE(S_tc_call_perl(aTHX_ TC_GV_IO_SWEEP_DUE,
                                             NULL, NULL, NULL, NULL));
            remaining = 64;
        }
        TC_SET_IV(scheduler, io_scan_remaining, remaining - 1);
    }
    else {
        TC_SET_IV(scheduler, io_scan_remaining, 0);
    }
    if (!S_tc_io_waiting(aTHX_ scheduler))
        return;
    /* Most turns find nothing ready. With no sweep due and no batch
     * queued, pump the loop and check for events without entering Perl.
     * As in _poll_io, an empty poll still finishes due timers. Readiness
     * for parked step tasks is delivered here too. A pending libuv write
     * needs the facade's guarded pump, so it takes the Perl path, as does
     * any other event. */
    if (!validate && !TC_EXISTS(scheduler, backend_error)
        && !TC_TRUE(scheduler, closing) && !TC_TRUE(scheduler, preparing_expiry)) {
        HV * const batches = TC_MAP(scheduler, io_batches);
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
 * decision to the caller, or FALSE once the root has finished. */
static bool
S_tc_run_ready(pTHX_ HV *scheduler, HV *root)
{
    bool idle = FALSE;
    ENTER;
    SAVETMPS;
    for (;;) {
        AV *ready;
        SV *task;
        if (TC_IV(root, state) >= 2)
            break;
        S_tc_dispatch_signals(aTHX);
        S_tc_poll_timers(aTHX_ scheduler);
        if (TC_IV(root, state) >= 2)
            break;
        ready = TC_ARRAY(scheduler, ready);
        if (!ready || !av_count(ready)) {
            TC_SET_IV(scheduler, io_scan_remaining, 0);
            idle = TRUE;
            break;
        }
        S_tc_pump_io(aTHX_ scheduler);
        if (TC_IV(root, state) >= 2)
            break;
        ready = TC_ARRAY(scheduler, ready);
        if (!ready || !av_count(ready)) {
            idle = TRUE;
            break;
        }
        task = sv_2mortal(av_shift(ready));
        S_tc_drive(aTHX_ task);
        FREETMPS;
    }
    FREETMPS;
    LEAVE;
    return idle;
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

static void
S_tc_boot(pTHX)
{
#ifdef TC_NATIVE_CLOCK
    newXS_flags("XPerl::Task::_now", S_tc_xs_now, __FILE__, "", 0);
#endif
    newXS_flags("XPerl::Task::_poll_timers", S_tc_xs_poll_timers, __FILE__, "", 0);
    newXS_flags("XPerl::Task::_backend_pending", S_tc_xs_backend_pending, __FILE__, "", 0);
    newXS_flags("XPerl::Task::_run_ready", S_tc_xs_run_ready, __FILE__, "$", 0);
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
