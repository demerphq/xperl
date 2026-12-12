/* The structure attached to a task's hash. The scheduler core owns it
 * (see xperl_task_core.h). The core extensions that run or publish tasks
 * in C find it with Perl_task_data and use the field macros below. */
#ifndef PERL_XPERL_TASK_DATA_H
#define PERL_XPERL_TASK_DATA_H

#include "inthash.h"

#define TC_SLOT_LIST(X) \
    X(args) \
    X(cancel_request) \
    X(channel_op) \
    X(collection) \
    X(collection_owner) \
    X(deadline) \
    X(dependency) \
    X(error) \
    X(fiber) \
    X(group) \
    X(group_owner) \
    X(io) \
    X(op) \
    X(owner) \
    X(request) \
    X(resume_error) \
    X(resume_value) \
    X(step) \
    X(timeout_error) \
    X(token) \
    X(value) \
    X(waiters)

#define TC_SLOT_ENUM(name) TCS_##name,
typedef enum { TC_SLOT_LIST(TC_SLOT_ENUM) TCS_COUNT } tc_slot_index;
#undef TC_SLOT_ENUM

/* failure_observed: a failure was handed to an observer, or the task was
 * cancelled. detached: the creator does not want its failure reported.
 * A failed task freed with neither set is reported; see S_tc_data_free. */
#define TC_FLAG_LIST(X) \
    X(queued, 0x01) \
    X(owner_gone, 0x02) \
    X(external, 0x04) \
    X(running, 0x08) \
    X(failure_observed, 0x10) \
    X(detached, 0x20)

#define TC_FLAG_ENUM(name, bit) TCF_##name = bit,
typedef enum { TC_FLAG_LIST(TC_FLAG_ENUM) TCF_NONE = 0 } tc_flag;
#undef TC_FLAG_ENUM

/* An absent value field is NULL, as a missing hash key was. */
struct xperl_task_data {
    SV *slot[TCS_COUNT];
    IV state;           /* 0 pending, 2 completed, 3 failed */
    IV stale_waiters;   /* waiters entries that no longer wait here */
    U32 flags;          /* TCF_* */
};
typedef struct xperl_task_data tc_data;

/* The structure attached to the hash of a running scheduler, which
 * XPerl::Task::_sched_new makes. It holds the fields the core reads on
 * every turn. Extensions find it with Perl_task_scheduler_data. */
#define SC_SLOT_LIST(X) \
    X(backend) \
    X(backend_error) \
    X(closing) \
    X(current) \
    X(epoch) \
    X(interrupted_io) \
    X(io) \
    X(io_batches) \
    X(io_scan_remaining) \
    X(next_token) \
    X(preparing_expiry) \
    X(ready) \
    X(root) \
    X(timer_heap) \
    X(timer_hint) \
    X(timer_scan) \
    X(timer_seq) \
    X(timers)

#define SC_SLOT_ENUM(name) SCS_##name,
typedef enum { SC_SLOT_LIST(SC_SLOT_ENUM) SCS_COUNT } sc_slot_index;
#undef SC_SLOT_ENUM

struct xperl_sched_data {
    SV *slot[SCS_COUNT];
    INTHASH_t *tasks;   /* registered tasks, keyed by address; see below */
};
typedef struct xperl_sched_data sc_data;

#define SD_GET(data, name)    ((data)->slot[SCS_##name])

/* The scheduler registers every task it drives until the task finishes,
 * so a run that ends can cancel what is still unfinished. The registry
 * maps the task hash's address to the hash and holds a reference to it.
 * Removing a task hands that reference to the caller. None of these
 * allocate except when adding a task grows the table. */
PERL_STATIC_INLINE bool
S_task_registry_has(const sc_data *sched, const HV *task)
{
    return sched->tasks && inthash_find(sched->tasks, PTR2UV(task)) != NULL;
}

PERL_STATIC_INLINE void
S_task_registry_add(sc_data *sched, HV *task)
{
    INTHASH_ENTRY_t *entry;
    bool added;
    if (!sched->tasks)
        sched->tasks = inthash_new();
    entry = inthash_lvalue(sched->tasks, PTR2UV(task), &added);
    if (added) {
        entry->value = task;
        SvREFCNT_inc_simple_void_NN(MUTABLE_SV(task));
    }
}

/* Returns whether the task was registered. If it was, the caller owns
 * the reference the registry held. */
PERL_STATIC_INLINE bool
S_task_registry_remove(sc_data *sched, const HV *task)
{
    return sched->tasks && inthash_delete(sched->tasks, PTR2UV(task), NULL);
}

#define TD_GET(data, name)    ((data)->slot[TCS_##name])
#define TD_HAS(data, name)    ((data)->slot[TCS_##name] != NULL)
#define TD_FLAG(data, name)   cBOOL((data)->flags & TCF_##name)
#define TD_FLAG_SET(data, name, on) \
    ((data)->flags = (on) ? ((data)->flags | TCF_##name) : ((data)->flags & ~(U32)TCF_##name))

#endif
