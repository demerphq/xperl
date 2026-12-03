# Tasks owned by an object

Status: implemented on xperl/async-wrapup (2026-12-02). The user-facing
description is in perlasync, "Tasks owned by an object". This note keeps
the reasoning and the open limits.

## Problem

An object that runs one of its own async methods in the background, and
keeps the task so it can cancel it later, forms a reference cycle:

    object --- field ---> task --- suspended frame ---> $self

Perl frees by reference count, so neither is ever freed. Event frameworks
without cycle collection (IO::Async, Mojo, AnyEvent) leave this to users,
who learn to `weaken` by hand. The code that triggers it looks correct, so
XPerl fixes it in the runtime instead.

## Options considered

1. Document an idiom only. Rejected: it keeps the trap.
2. Owner-bound tasks: the task holds its owner weakly while suspended and
   is cancelled when the owner is freed. Chosen.
3. A reachability check over suspended tasks, run when the driver is idle.
   Catches more cases but is a costly walk over live data. Possible later,
   probably as a debug-build leak report.
4. Weak captures for every suspended task. Rejected: fire-and-forget tasks
   need their captures kept alive.

## Design as built

- `$task->owned_by($owner)` binds a task to an owner, given as any
  reference. The task keeps a weak reference to it, the owner carries ext
  magic with weak references to its tasks, and the task's generator records
  the owner.
- At each suspension the generator weakens the references to the owner
  that only it holds: pad entries of its frames, elements of their `@_`
  and its temporaries. An `@_` element that aliases a caller's variable is
  first replaced by the frame's own copy. At resume they are made strong
  again before the body runs. Unwinding leaves them weak, so cleanup
  cannot resurrect an owner whose destructor is running.
- The owner's free magic marks its pending tasks and queues them for the
  driver, which cancels them. Cancelling inside the free hook would run
  cleanup while the owner's weak references were still being cleared.
- Tasks registered while an owned task runs inherit its owner: awaited
  methods and the I/O they start.
- Related fixes made for this: suspended tasks release their call
  arguments at the first suspension, and the task factory frees its
  temporaries before returning, so an awaiting caller does not keep the
  invocant copy.

## Open limits

- A reference the execution shares with other code still keeps the owner
  alive: a closure capturing `$self` that other code holds, or a global
  or another object storing it. Documented, with weak captures or an
  explicit stop as the remedy. Since 2026-12-03 this applies only while
  the other code still holds it:
  - Closures held only by the suspended frames have their captures
    weakened with the frame's own at suspension (one level: a closure held
    through another closure still counts as shared).
  - The generator remembers the references it had to leave strong, and
    the frames' closures. When the driver is idle, at most once a second,
    `_owner_settle` weakens any that have since become private. A driver
    that never idles never checks.
  - The debug-build report (option 3) was dropped: what remains is a
    reference that other live code can still use, which is usually
    intended, so a report would mostly be noise.
- Group members inherit an owner like any other task, but a group handle
  itself is not owner-aware.
