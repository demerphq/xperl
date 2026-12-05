/* The structure attached to a task's hash. The scheduler core owns it
 * (see xperl_task_core.h). The core extensions that run or publish tasks
 * in C find it with Perl_task_data and use the field macros below. */
#ifndef PERL_XPERL_TASK_DATA_H
#define PERL_XPERL_TASK_DATA_H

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

#define TC_FLAG_LIST(X) \
    X(queued, 0x01) \
    X(owner_gone, 0x02) \
    X(external, 0x04) \
    X(running, 0x08)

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
    X(tasks) \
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
};
typedef struct xperl_sched_data sc_data;

#define SD_GET(data, name)    ((data)->slot[SCS_##name])

#define TD_GET(data, name)    ((data)->slot[TCS_##name])
#define TD_HAS(data, name)    ((data)->slot[TCS_##name] != NULL)
#define TD_FLAG(data, name)   cBOOL((data)->flags & TCF_##name)
#define TD_FLAG_SET(data, name, on) \
    ((data)->flags = (on) ? ((data)->flags | TCF_##name) : ((data)->flags & ~(U32)TCF_##name))

#endif
