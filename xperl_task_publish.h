/* Publish a producer's result and observer notification together. Native
 * I/O can accept its reserved input in the same commit, so a throwing
 * signal cannot leave consumed bytes without a successful task result.
 * Deferred resolvers share this publication path. */
#ifndef PERL_XPERL_TASK_PUBLISH_H
#define PERL_XPERL_TASK_PUBLISH_H

#include "xperl_task_data.h"

/* Extensions find a task's structure through the exported accessor. */
#ifndef TASK_DATA_FIND
#  define TASK_DATA_FIND(hv) Perl_task_data(aTHX_ (hv))
#endif
#ifndef TASK_SCHED_FIND
#  define TASK_SCHED_FIND(hv) Perl_task_scheduler_data(aTHX_ (hv))
#endif

/* FieldHash identity metadata, weak-reference bookkeeping and extension
 * data without access callbacks, such as the identity facts the async I/O
 * worker keeps on a handle, do not change access. Tied variables and other
 * access hooks cannot be used here. */
static bool
S_task_identity_magic_only(pTHX_ SV *fields)
{
    MAGIC *mg;
    PERL_UNUSED_CONTEXT;
    for (mg = SvMAGIC(fields); mg; mg = mg->mg_moremagic) {
        const MGVTBL * const vtbl = mg->mg_virtual;
        if (mg->mg_type == PERL_MAGIC_backref)
            continue;
        if (mg->mg_type != PERL_MAGIC_ext)
            return FALSE;
        if (vtbl && (vtbl->svt_get || vtbl->svt_set || vtbl->svt_len || vtbl->svt_clear
                     || vtbl->svt_copy || vtbl->svt_local))
            return FALSE;
    }
    return TRUE;
}

/* A native producer validates its reservation after result preparation.
 * Neither callback may run Perl. Commit must also avoid allocations and
 * fallible calls, so no signal or exception can split input acceptance
 * from task publication. Both phases run on the interpreter thread. */
typedef struct {
    SV *backend, *token;
    void *data;
    bool (*validate)(pTHX_ void *data, SV *payload, bool success);
    void (*commit)(pTHX_ void *data, bool success);
} task_io_publication;

/* A producer publishes its owned state with one terminal Task. Result
 * preparation and observer reservation happen before validate. Commit must
 * neither allocate nor call Perl, so item ownership and terminal Task state
 * cannot be split by a signal or exception. Channels use this for item
 * transfers and groups use it for member accounting. */
typedef struct {
    void *data;
    bool (*validate)(pTHX_ void *data, SV *payload, bool success);
    void (*commit)(pTHX_ void *data, bool success);
} task_state_publication;

/* Internal identifiers do not inherit a result's taint or annotations. */
static SV *
S_task_new_identity(pTHX_ UV value)
{
    SV *number = newSV_type(SVt_IV);
    SvUV_set(number, value);
    (void)SvIOK_only(number);
    SvIsUV_on(number);
    return number;
}

/* The plain hash a value refers to, or NULL. */
static HV *
S_task_plain_ref_map(pTHX_ SV *value)
{
    PERL_UNUSED_CONTEXT;
    if (!value || SvMAGICAL(value) || !SvROK(value)
        || SvTYPE(SvRV(value)) != SVt_PVHV || SvMAGICAL(SvRV(value))
        || SvREADONLY(SvRV(value)))
        return NULL;
    return MUTABLE_HV(SvRV(value));
}

static HV *
S_task_plain_map(pTHX_ HV *container, const char *name, I32 length)
{
    SV ** const slot = hv_fetch(container, name, length, 0);
    return S_task_plain_ref_map(aTHX_ slot ? *slot : NULL);
}

/* Holds a task field's value until the next FREETMPS, so clearing the
 * field during a commit cannot free it. */
static void
S_task_hold_field(pTHX_ SV *value)
{
    if (value)
        sv_2mortal(SvREFCNT_inc_simple_NN(value));
}

/* Clears a field whose value S_task_hold_field holds. */
#define TASK_CLEAR_HELD_FIELD(data, name) \
    STMT_START { \
        SvREFCNT_dec(TD_GET(data, name)); \
        TD_GET(data, name) = NULL; \
    } STMT_END

static void
S_task_clear_resolver(pTHX_ HV *owner)
{
    if (owner) {
        (void)hv_deletes(owner, "task", G_DISCARD);
        (void)hv_deletes(owner, "abandonment", G_DISCARD);
    }
}

/* A two-entry compact hash allocates a singleton when one key is deleted.
 * Promote maps that can cross that boundary before the commit starts.
 * Promotion can move entry slots, but preserves the stored SVs. */
static void
S_task_prepare_deletes(pTHX_ HV *map, UV deletes)
{
    const UV keys = HvTOTALKEYS(map);
    if (HvIS_LINEAR(map) && keys >= 2 && keys <= deletes + 1)
        (void)hv_reserve_buckets(map, 1);
}

static void
S_task_hold_delete_value(pTHX_ HV *map, const char *key, I32 length)
{
    SV **value = hv_fetch(map, key, length, 0);
    if (value)
        sv_2mortal(SvREFCNT_inc(*value));
}

/* A producer can catch a signal exception around publication. Prepare the
 * result and its ready entry before committing any native input or exposing
 * terminal state. Ordinary task returns and await do not use this path. */
static bool
S_task_publish(pTHX_ CV *cv, SV *task, IV outcome, SV *input,
               HV *owner, task_io_publication *io,
               task_state_publication *publication, bool retire_collection)
{
    HV *fields, *scheduler = NULL, *registry = NULL;
    sc_data *sched = NULL;
    HV *interests = NULL, *timers = NULL;
    tc_data *data;
    AV *ready = NULL;
    SV **slot, *payload, *old_payload, *notice = NULL;
    SV *epoch = NULL, *key;
    bool registered;
    STRLEN key_length;
    const char *key_bytes;
    STRLEN token_length = 0;
    const char *token_bytes = NULL;
    const char *usage = io ? "backend, task, token, request id, bytes"
                           : "resolver, terminal state, value";

    if (!SvROK(task) || SvTYPE(SvRV(task)) != SVt_PVHV
        || (SvMAGICAL(SvRV(task))
            && !S_task_identity_magic_only(aTHX_ SvRV(task))))
        croak_xs_usage(cv, usage);
    fields = MUTABLE_HV(SvRV(task));
    data = TASK_DATA_FIND(fields);
    if (!data)
        croak_xs_usage(cv, usage);
    if (data->state >= 2) {
        S_task_clear_resolver(aTHX_ owner);
        return FALSE;
    }

    /* Copying the input can run its magic, which can settle the task. */
    payload = sv_mortalcopy(input);
    if (data->state >= 2) {
        S_task_clear_resolver(aTHX_ owner);
        return FALSE;
    }
    key = sv_2mortal(S_task_new_identity(aTHX_ PTR2UV(fields)));
    key_bytes = SvPV(key, key_length);
    {
        SV *active = get_sv("XPerl::Task::SCHEDULER", 0);
        if (active && SvROK(active) && SvTYPE(SvRV(active)) == SVt_PVHV
            && !SvMAGICAL(SvRV(active))) {
            sched = TASK_SCHED_FIND(MUTABLE_HV(SvRV(active)));
            if (sched) {
                SV * const tasks = SD_GET(sched, tasks);
                scheduler = MUTABLE_HV(SvRV(active));
                if (tasks && SvROK(tasks) && SvTYPE(SvRV(tasks)) == SVt_PVHV
                    && !SvMAGICAL(SvRV(tasks)))
                    registry = MUTABLE_HV(SvRV(tasks));
            }
        }
    }
    registered = registry && hv_exists(registry, key_bytes, key_length);
    if (registered && outcome == 2 && SD_GET(sched, backend_error)) {
        payload = sv_mortalcopy(SD_GET(sched, backend_error));
        outcome = 3;
    }
    if (registered) {
        epoch = SD_GET(sched, epoch);
        if (!epoch || SvMAGICAL(epoch) || !SvIOK(epoch) || SvREADONLY(epoch)
            || SvROK(epoch) || SvOOK(epoch))
            croak_xs_usage(cv, usage);
    }
    slot = &TD_GET(data, waiters);
    if (scheduler && *slot && SvROK(*slot) && SvTYPE(SvRV(*slot)) == SVt_PVAV
        && AvFILLp(MUTABLE_AV(SvRV(*slot))) >= 0) {
        AV *record;
        SV * const queue = SD_GET(sched, ready);
        if (!queue || !SvROK(queue) || SvTYPE(SvRV(queue)) != SVt_PVAV
            || SvMAGICAL(SvRV(queue)))
            croak_xs_usage(cv, usage);
        ready = MUTABLE_AV(SvRV(queue));
        if (SvREADONLY(ready))
            croak_xs_usage(cv, usage);
        epoch = SD_GET(sched, epoch);
        if (!epoch || SvMAGICAL(epoch) || !SvIOK(epoch) || SvREADONLY(epoch)
            || SvROK(epoch) || SvOOK(epoch))
            croak_xs_usage(cv, usage);
        record = newAV();
        notice = sv_2mortal(newRV_noinc(MUTABLE_SV(record)));
        av_push(record, newSVsv(task));
        av_extend(ready, AvFILLp(ready) + 1);
    }
    if (owner)
        S_task_prepare_deletes(aTHX_ owner, 2);
    if (registry)
        S_task_prepare_deletes(aTHX_ registry, 1);
    if (retire_collection && SvREADONLY(fields))
        croak_xs_usage(cv, usage);
    if (publication) {
        if (SvREADONLY(fields))
            croak_xs_usage(cv, usage);
        S_task_prepare_deletes(aTHX_ fields, 1);
    }
    if (io && publication)
        croak_xs_usage(cv, usage);
    if (io) {
        if (!registered || SvREADONLY(registry) || SvREADONLY(fields))
            croak_xs_usage(cv, usage);
        interests = S_task_plain_ref_map(aTHX_ SD_GET(sched, io));
        timers = S_task_plain_ref_map(aTHX_ SD_GET(sched, timers));
        if (!interests || !timers)
            croak_xs_usage(cv, usage);
        S_task_prepare_deletes(aTHX_ interests, 1);
        S_task_prepare_deletes(aTHX_ timers, 1);
    }
    slot = outcome == 2 ? &TD_GET(data, value) : &TD_GET(data, error);
    if (!*slot)
        *slot = newSV(0);
    old_payload = *slot;
    if (SvMAGICAL(old_payload))
        croak_xs_usage(cv, usage);
    /* Input magic may have settled the task while its value was fetched. */
    if (data->state >= 2) {
        S_task_clear_resolver(aTHX_ owner);
        return FALSE;
    }
    {
        SV **guard = hv_fetchs(fields, "settling", 0);
        if (guard && (SvMAGICAL(*guard) || SvTRUE(*guard)))
            return FALSE;
    }

    if (io) {
        SV * const backend = SD_GET(sched, backend);
        token_bytes = SvPV(io->token, token_length);
        if (!backend || !SvROK(backend) || SvRV(backend) != SvRV(io->backend))
            croak_xs_usage(cv, usage);
        SV **interest = hv_fetch(interests, token_bytes, token_length, 0);
        SV * const token = TD_GET(data, token);
        SV * const request = TD_GET(data, request);
        if (!interest || !SvROK(*interest) || SvRV(*interest) != (SV *)fields
            || !token || SvMAGICAL(token) || !SvIOK(token)
            || SvUV(token) != SvUV(io->token))
            croak_xs_usage(cv, usage);
        if (!request || !SvROK(request) || SvTYPE(SvRV(request)) != SVt_PVAV)
            croak_xs_usage(cv, usage);
        if (!io->validate(aTHX_ io->data, payload, outcome == 2))
            croak_xs_usage(cv, usage);
    }
    if (publication && !publication->validate(aTHX_ publication->data, payload, outcome == 2)) {
        S_task_clear_resolver(aTHX_ owner);
        return FALSE;
    }

    /* Keep deleted containers as well as their referents alive. Annotation
     * cleanup on an otherwise plain value must not enter Perl mid-commit. */
    sv_2mortal(SvREFCNT_inc(old_payload));
    if (registry)
        S_task_hold_delete_value(aTHX_ registry, key_bytes, key_length);
    if (owner) {
        S_task_hold_delete_value(aTHX_ owner, STR_WITH_LEN("task"));
        S_task_hold_delete_value(aTHX_ owner, STR_WITH_LEN("abandonment"));
    }
    if (retire_collection)
        S_task_hold_field(aTHX_ TD_GET(data, collection));
    if (io) {
        S_task_hold_delete_value(aTHX_ interests, token_bytes, token_length);
        S_task_hold_delete_value(aTHX_ timers, key_bytes, key_length);
        S_task_hold_field(aTHX_ TD_GET(data, token));
        /* The request may hold the last stream owner. */
        S_task_hold_field(aTHX_ TD_GET(data, request));
    }

    /* Generic setters can apply ambient taint or call annotation hooks.
     * These prevalidated integer slots are bookkeeping, not input values. */
    *slot = SvREFCNT_inc(payload);
    data->state = outcome;
    if (ready) {
        av_push(ready, SvREFCNT_inc(notice));
    }
    if (epoch) {
        const UV next = (SvIsUV(epoch) ? SvUVX(epoch) : (UV)SvIVX(epoch)) + 1;
        (void)SvIOK_only(epoch);
        SvUV_set(epoch, next);
        SvIsUV_on(epoch);
    }
    if (io) {
        io->commit(aTHX_ io->data, outcome == 2);
        (void)hv_delete(interests, token_bytes, token_length, G_DISCARD);
        (void)hv_delete(timers, key_bytes, key_length, G_DISCARD);
        TASK_CLEAR_HELD_FIELD(data, token);
        TASK_CLEAR_HELD_FIELD(data, request);
    }
    if (publication)
        publication->commit(aTHX_ publication->data, outcome == 2);
    if (registry)
        (void)hv_delete(registry, key_bytes, key_length, G_DISCARD);
    /* A finished collection must release its inputs even if a signal
     * interrupts its caller immediately after publication. The held old
     * state defers any destructors until this commit is complete. */
    if (retire_collection)
        TASK_CLEAR_HELD_FIELD(data, collection);
    S_task_clear_resolver(aTHX_ owner);
    SvREFCNT_dec(old_payload);
    return TRUE;
}

#endif
