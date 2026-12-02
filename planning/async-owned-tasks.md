# Tasks owned by an object

Status: step 1 landed on xperl/async-wrapup (6545f892dd). Steps 2 and 3
are next.

## Problem

An object that runs one of its own async methods in the background, and
keeps the task so it can cancel it later, forms a reference cycle:

    object --- field ---> task --- suspended frame ---> $self

Perl frees by reference count, so the object is never destroyed while the
task is pending. A DESTROY that cancels the task never runs, and the
object, the task, the handle and everything they reference stay alive
until the run ends. Confirmed on xperl/async-wrapup (2026-12-02): a
`class Conn` whose `start` stores `$self->read_loop()` in a field was not
destroyed after its last outside reference was dropped. It was freed only
when `run` tore down the remaining tasks.

The code that triggers this looks correct, which makes it a trap rather
than a misuse. Event frameworks without cycle collection (IO::Async,
Mojo, AnyEvent) leave it to users, who learn to `weaken` by hand.

## Goals

- The common pattern works without `weaken`: dropping the last outside
  reference destroys the object and stops its background work.
- A task never resumes with a freed `$self`.
- No cost for tasks that are not owned by an object.
- Builds on task groups rather than adding a parallel lifetime mechanism.

## Options considered

1. Document an idiom only (explicit `close`/`stop`, or weak task handles).
   Cheap, but it keeps the trap.
2. Owner-bound tasks. A task bound to an owner holds the owner weakly
   while it is suspended and strongly while it runs. Destroying the owner
   stops its tasks.
3. A task-graph reachability check run by the driver when idle, cancelling
   or reporting suspended tasks reachable only from their own frames. No
   API change, and it catches more cases, but it is a costly walk over live
   data and easy to get wrong. Possibly useful later as a debug-build leak
   report rather than as collection.
4. Weak captures for every suspended task. Too broad: fire-and-forget tasks
   need their captures kept alive.

Recommendation: option 2, with documentation for the cases it cannot see.

## Proposed design

An owner gets a task group whose lifetime is tied to the owner:

    class Conn {
        field $fh :param;
        field $tasks = XPerl::Task::Group->owned_by($self);

        method start () { $tasks->spawn_method($self, 'read_loop') }

        async method read_loop () { ... }
    }

- `owned_by($owner)` creates a group that holds the owner weakly and
  registers for the owner's destruction. When the owner is destroyed, the
  group is stopped (forced termination, since DESTROY cannot await).
- `spawn_method($owner, $name, @args)` starts the method as a member. While
  the member is suspended, the runtime weakens the frame's reference to
  the owner in its `$self` slot. It makes the reference strong again before
  the frame resumes. If the owner has gone by then, the member is cancelled
  instead of resuming.
- For `class` methods `$self` has a fixed pad slot, so the runtime knows
  which reference to weaken. Blessed-hash methods take `$self` from `@_`
  into an ordinary lexical, so they would need the slot named explicitly,
  or support could be limited to `class` code at first.
- Other strong copies made by the body, such as `my $s = $self` or a
  closure capturing `$self`, still form cycles. Document this. A debug
  build could report an owner whose refcount stays above its outside
  references while all its members are suspended.

## Where a suspended frame holds the owner

Measured on xperl/async-wrapup (2026-12-02, non-RC-stack DEBUGGING
build). Before step 1, a suspended task also held every call argument
through the generator's `initial_args`, although the body reads it only
when it starts. Step 1 releases it at the first suspension after
reifying each frame's `@_`.

What remains for a suspended `class` method is the `$self` pad slot and,
for a method with a signature, `$_[0]`. That is inherited from blead
(b1f152e440): a signature method binds `$self` as a signature parameter
and leaves the invocant in `@_`. The `@_` copy is the factory's own copy
of the invocant, so the frame owns it alone and can weaken it with the
pad slot.

Step 2 should weaken every frame-owned reference to the owner: pad
entries and `@_` elements whose SV has no other owner, including copies
such as `my $s = $self`. A shared SV, such as a variable captured by a
closure, must not be weakened, because the change would be visible to the
other owner. Those remain documented cycles.

## Implementation steps

1. Stop suspended tasks pinning their call arguments. Release
   `initial_args` at the first suspension after reifying `@_`. This is
   useful on its own: large arguments are no longer kept alive by a waiting
   task.
2. Owner-bound groups: `XPerl::Task::Group->owned_by($owner)` and
   `spawn_method`. Weaken the `$self` slot while a member is suspended,
   restore it before resume, and cancel instead of resuming if the owner has
   gone. Stop members from owner-destruction magic.
3. Documentation in perlasync for the pattern, the API, and the strong-copy
   cases it cannot see.

## Decisions (2026-12-02)

Options 2 and 1 together, option 3 later if needed. Yves left the
remaining choices to the implementer: start with `class` code, stop
members silently, use magic on the owner for the destruction hook, and
keep owner-bound members from migrating between groups. The questions
below record what was considered.

## Questions

- Is `class`/`method` code the primary audience, or must blessed-hash
  objects work from the start?
- Should owner destruction stop members silently, or also warn when live
  members remain? Silent stop matches "dropping the object stops it".
- Where does the destruction hook live: magic on the owner, a field
  destructor in the class feature, or an explicit DESTROY call to
  `$tasks->stop`? Magic avoids requiring every class to remember DESTROY.
- How does this interact with interpreter cloning and with tasks that
  migrate between groups?

## Validation plan

- The `Conn` reproducer: the object is destroyed after its last outside
  reference is dropped, and its read loop is stopped without resuming.
- A member suspended in I/O, a timer and a nested await.
- An owner destroyed while its member is running (not suspended).
- Strong-copy cases still leak, and the debug report finds them.
- ASan/LSan with `PERL_DESTRUCT_LEVEL=2`.
