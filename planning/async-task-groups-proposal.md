# Task groups after channels

Design sketch against XPerl `87880ba52c`. The proposed API names are examples.

The first milestone is now implemented by `XPerl::Task::Group`, including
`spawn_task` for owned synchronous factories. Its lifecycle coverage is in
`t/op/async_group.t`. Group tokens, `request_cancel` and `shutdown` implement
the cooperative request and grace-period milestone below.
`XPerl::Task::CleanupScope` supplies the separate awaited cleanup policy.

## What exists today

`run` cancels unfinished participating tasks when its root finishes. A failed child can go unobserved, and cancelling a waiter leaves its borrowed dependency alone. `all_settled` joins a fixed list. `race` and `with_timeout` can bound an observer's wait. Calling an async function does not make the caller the new task's owner. [Task implementation](../lib/XPerl/Task.pm) · [Async reference](../pod/perlasync.pod)

The coordination fixture keeps a shared connection reader alive while a failing request releases its child to clean up, awaits it, then publishes an end notification. The escalation fixture cancels a child whose cleanup exceeds its grace period. Both preserve the application exception. [Coordination fixture](../t/op/async_coordination.t) · [Escalation fixture](../t/op/async_races.t) · [Library checklist](async-production-plan.md)

## First milestone

Let a group create and own its body, children, and subgroups inside an active run. Here a request and its audit subgroup both consume a result owned by the connection.

```perl
use xperl;
use XPerl::Task::Group;

async sub handle_request ($shared_read) {
    my $request = XPerl::Task::Group->start(sub ($group) {
        my $reply = $group->spawn(sub { return await $shared_read });
        $group->subgroup(sub ($audit) {
            $audit->spawn(sub { count_reply(await $shared_read); return });
            return;
        });
        return await $reply;
    });
    return await $request->join;
}
```

`start` and `subgroup` return group handles. `spawn` returns the fresh task that executes its ordinary Perl callback. The callback can await normally. A task it obtains from an ordinary async call also needs explicit ownership if the group must terminate that operation.

* **Normal exit.** The body returns one scalar and closes admission to its group. Existing subgroups finish their own work. The group publishes the body's scalar once every owned member is terminal. A saved group handle rejects late spawns. The driver owns a live group even if its caller drops the handle.
* **Failure and stopping.** The first observed body or child failure closes admission and records the primary exception. A caller can also invoke an idempotent `stop($reason)`. Record the first reason before terminating the remaining owned work. Schedule termination at a driver boundary so a member can call `stop` without attempting to unwind its own running frame. Group completion follows the last owned unwind. A sibling's cancellation or cleanup failure cannot replace the primary exception. Independent driver failures still follow `run`'s error rules.
* **Joining.** Each `join` returns a distinct task observing the same private completion. Cancelling one view withdraws that wait. Other joiners and the group continue. A parent group stopping a subgroup uses its ownership handle. An enclosing root must await its group if the run is to stay alive for a normal join.

## Primitive needed

Install membership and its completion subscription before a new member can run. Calling an ordinary async factory and then recording its returned task leaves a gap if a signal throws between those steps. Reuse the collection machinery's weak source-side subscriptions and native terminal publication. The group keeps strong references to live members and releases each after accounting for its outcome. Reading an arbitrary child success payload is unnecessary. One execution per user body suffices. Membership checks belong in group operations and task completion.

Admission, sealing, and the final member notification must agree on one outstanding count. An interrupted handoff needs recoverable scheduled work or a durable driver failure. Expose live membership edges to the existing cycle check so a child joining its own group cannot park forever. During forced root teardown, settle the group after its members unwind, without depending on another ordinary driver turn.

## Cooperative cancellation and asynchronous cleanup

A later milestone can give each owner a latched request carrying its reason. A worker can check it at an explicit checkpoint or wait for it alongside work. Receiving the request lets the worker run ordinary Perl and await cleanup. The worker's terminal result acknowledges completion. A worker that never checks can remain active. An owner that wants a grace period can time its join, then explicitly terminate remaining owned work and await the end. `Task->cancel` keeps its existing destructive behavior, and `defer` remains synchronous. To guarantee asynchronous cleanup, keep the owning root pending throughout that cleanup.

## Acceptance cases

1. Return from the body with an unfinished child and a nested subgroup. Independent joiners receive the same body result after the final child finishes. Cancelling one join view leaves the others usable.
2. Fail a child while the body waits on a shared read. Its owned siblings unwind. An unrelated request still receives the read. A second child failure does not replace the first canonical exception.
3. Stop from inside a member, race a spawn against sealing, and inject an exception at admission and final notification. Every admitted member has one owner and one outcome. No rejected member starts. No escaped join remains pending after forced teardown.
4. Reject a child waiting unconditionally on its own group's join. Allow it to wait on a race between that join and an independent timer. Check that completed members and subgroups release their references.
5. In the later cooperative milestone, exercise a worker that acknowledges after awaited cleanup and one that ignores the request. Verify the grace timeout leaves work active until the owner escalates, and end notification follows the unwind.
