# Fork substrate: hooks, child records and process objects

## Purpose

`fork` is the most widely used process primitive in Perl, and every fork
manager on CPAN keeps its own PID table beside it. Libraries that hold
connections, locks, random state or event loops need to act around a fork but
have no common place to do so. The aim is a core substrate that lets libraries
cooperate: hooks that run around every Perl fork, child records the core keeps
for every child it creates, and an exit notification that fires exactly once
for each of them, however the child was collected.

The observable `fork` API stays as it is: `fork` returns a plain
integer. `wait` and `waitpid` return a process object for a child they
have reaped, which numifies and stringifies to the PID, so existing code
keeps working. Nothing sweeps children behind the program's back;
`XPerl::Fork::reap()` does that when asked.

This branch (`xperl/fork_infra`) is experimental. It builds on the two commits
of `xperl/main-sub-glob`, which give every named sub a real glob so that
`gv_magicalize` sees every sub name, and keep a sub's name when its glob is
freed.

## Phases

1. A reusable name index of package subs.
2. `Perl_die_and_exit()` and its diagnostic.
3. Fork hooks.
4. Child records, process objects and the exit hook.
5. Later layers, not on this branch: awaiting a child from async code,
   `fork_sub { ... }`, and a modern `wait_for_children`.

## 1. The sub name index

One table, defined in one place, lists the indexed sub names. For now these
are `FORK_PREPARE`, `FORK_PARENT`, `FORK_CHILD` and `FORK_EXIT`.

- `gv_magicalize` calls a helper whenever a glob is created. A cheap
  prefilter on the name's length and first character rejects almost
  every name. For an indexed name the helper records the stash, once, in
  a per-interpreter list for that name. The order is that of first glob
  creation, not first definition: any mention of the name, even a
  lookup, creates the glob before the sub may exist.
- Users look the sub up at call time, so a sub that was never defined, or has
  been undefined since, is skipped. The index records only where to look.
- A glob whose GvCVGEN is nonzero is a method-cache entry, not a
  definition. Calling `Derived->FORK_CHILD` caches the inherited sub in
  a `FORK_CHILD` glob in `Derived`'s stash. Counting it would run the
  hook twice, reorder the hooks, and keep a deleted hook alive in the
  cache, so lookups skip such globs. A stash entry stored directly,
  without a glob, is undefined territory already (perlmod) and is not
  indexed.
- The list holds weak references to the stashes, so a freed stash leaves an
  undefined entry rather than a dangling pointer. Users skip such entries.
- `perl_clone` copies the index, so threads and the Windows fork emulation see
  the same subs.
- Each user decides how to call the subs. Fork calls them as plain subs in
  their stash: no method resolution and no inheritance, so a class does not
  run its parent's hook twice and a hook cannot be inherited by accident.

Why not walk the symbol table at fork time, as the Perl prototype did? A walk
costs time proportional to the whole program on every fork, and its order is
the hash order of the stashes rather than the order the program defined the
hooks in. Why not `CLONE`-style method calls? `CLONE` is called as a method on
every package, so `@ISA` makes a parent's `CLONE` run once for each subclass.
The index visits each defining package once.

The index depends on every named sub having a glob. Before
`xperl/main-sub-glob`, a sub declared in `main` was stored as a bare code
reference and `gv_magicalize` never saw its name.

## 2. `Perl_die_and_exit()`

A child that cannot continue must not return into the parent's code, and must
not run the parent's `END` blocks or global destruction: `File::Temp` would
delete the parent's files, and `Test::More` would print a second summary.
Every careful fork manager ends a failed child with `_exit`. The core needs
the same exit for a failed child hook, and the later `fork_sub` layer needs it
for a failed child body.

`Perl_die_and_exit(pTHX_ SV *exception, int code, U32 flags)`:

- delivers the exception as an uncaught `die` would: it runs `__EXCEPT__`,
  `$SIG{__DIE__}` and the diagnostic hooks, and prints the message;
- runs the hooks in a frame they cannot leave. A `die` in a hook cannot
  `longjmp` into an outer `eval`, loop control cannot leave it, and anything a
  hook throws is reported too;
- flushes the output handles and calls `_exit(code)`.

The flag `PERL_DIE_AND_EXIT_NORMAL` selects a normal `exit` instead, for
callers who own the whole process.

The child hook failure uses it with the catalog diagnostic
`ERROR_FORK_CHILD_HOOK_FAILED`, which wraps the original exception and names
the hook. The exit code is the named constant
`XPerl::Fork::EXIT_CHILD_HOOK_FAILED`, 120. It avoids die's usual 255, the
shell's 126 and 127 and its 128 + signal codes, `timeout`'s 124,
`git bisect`'s 125, and the `sysexits.h` range 64 to 78. `die` can also exit
with any `errno` value, and nothing below 134 is safe from that on Linux; 120
is `EISNAM`, a Xenix leftover that no modern system call returns.

## 3. Fork hooks

`prepare` runs in the parent before the fork, `parent` in the parent after it,
and `child` in the child after it, as with `pthread_atfork`.

Registration has two forms:

- package subs named `FORK_PREPARE`, `FORK_PARENT`, `FORK_CHILD` and
  `FORK_EXIT`, found through the index;
- `XPerl::Fork::at_fork(%hooks)`, with `prepare`, `parent`, `child` and `exit`
  keys, which returns a guard object. Dropping the guard deregisters the
  hooks.

`prepare` runs in reverse registration order; `parent`, `child` and
`exit` run in registration order. Package subs count as registered
before every `at_fork` registration, in the order their packages first
created a glob of that name. Package subs are normally compiled when a
module loads, so lower-level libraries tend to come first, and their
`prepare` hooks run last, closest to the fork.

Hooks run for Perl's `fork` and for a piped open with no command (`-|` or
`|-`), which forks and returns into Perl code in the child. They do not run
for `system`, backticks or a piped open with a command, which exec straight
away.

Each fork attempt takes one snapshot of the participating hooks before
the first `prepare` hook runs, and uses it for `prepare`, `parent` and
`child`. A hook registered or removed by another hook takes part from
the next fork. The snapshot remembers which registration, a package or
an `at_fork` entry, each hook came from, so that an abandoned fork can
be unwound.

Errors:

- A fork is abandoned when a `prepare` hook dies, when setup before the
  kernel fork fails (the pipe of a commandless piped open), or when the
  fork itself fails. The `parent` hooks of every registration that
  completed `prepare` then run with `undef` for the PID, and the
  original error propagates. A registration without a `prepare` hook
  counts as prepared; one whose `prepare` hook died or had not run yet
  is left out. This follows glibc's `pthread_atfork`, and needs no new
  hook type. A `parent` hook that dies during the unwind is reported as
  a warning.
- A dying `child` hook makes the child report the exception, wrapped in
  `ERROR_FORK_CHILD_HOOK_FAILED`, and `_exit` with
  `EXIT_CHILD_HOOK_FAILED`. `fork` never returns in that child.
- A dying `parent` hook does not stop the other `parent` hooks, and does
  not fail the fork: `fork` returns the PID as usual, so retry code
  cannot mistake a live child for a failed spawn. Each failure is issued
  as the structured warning `WARNING_MISC_FORK_PARENT_HOOK_FAILED` once
  the hooks have run, and the failures, wrapped in
  `ERROR_FORK_PARENT_HOOK_FAILED` with the child's PID, are attached to
  the child's record. A stricter policy belongs in `fork_sub`.

Hooks cannot leave their call by control flow. Each runs through
`call_sv_contained()`, which calls a sub on a fresh stackinfo, as signal
handlers get, so the stack holds no loop, block or label of the caller:
`last`, `next`, `redo` or `goto` naming an outer label fails with the
usual "Label not found" error, which counts as the hook dying. A fresh
stackinfo was chosen over a `CXt_NULL` pseudo-block because it also
bounds `dopoptoeval`, and `die_and_exit` already used it. The helper can
also trap `exit`: an `exit` in a `child` hook ends the child with
`_exit` and the requested status, without the parent's `END` blocks or
global destruction. `fork_sub` will reuse the helper for its body.

On Windows `fork` is emulated by cloning the interpreter into a new thread.
`perl_clone` runs `CLONE` and copies the index and the `at_fork`
registrations. `prepare` runs in the parent before the clone, `parent` in the
parent after it, and `child` in the new pseudo-process, before `fork` returns
there. The code compiles for that path but is untested.

## 4. Child records, process objects and the exit hook

Each interpreter keeps a table of the children it forked. `pp_fork`
creates a record per child with the PID, the start time, the status, how
the child was reaped, and any `parent` hook failures. A new thread and a
forked child start with an empty table: the interpreter that forked owns
the child.

A record leaves the table when the program collects it with `wait`,
`waitpid`, `XPerl::Fork::reap()` or the `close` of a piped open. After
that it lives only while someone holds the returned object.
`XPerl::Fork::children()` lists the table: running children, and exited
ones whose exit hook has not run.

### Reaping

The exit hook fires exactly once per tracked child. Core never sweeps on
its own: not at `fork`, and not in `wait` or `waitpid`. Callers and
higher layers decide when to collect. A pool with two kinds of worker
might wait for list A and then list B, and an implicit sweep would break
that order; it would also take statuses away from native waiters and
make a specific-PID wait cost time proportional to the number of tracked
children.

1. `wait` and `waitpid` record only the child they actually collect, and
   fire that child's exit hook before returning.
2. `XPerl::Fork::reap()` is the explicit, nonblocking sweep. It checks
   each running tracked child with `waitpid(pid, WNOHANG)`, records the
   statuses it gets, and fires their exit hooks. It returns the process
   objects of the children it completed.
3. The `close` of a piped open collects its child as before; the record
   is completed and the exit hook fires there.

Core installs no `SIGCHLD` handler of its own. A handler makes `sleep`
and `select` return early in every program that forks: `sleep 1`
returned after 0.11 s with one installed.

The record is updated in C immediately after the kernel returns the
status, with no safe point in between. In the Perl prototype, a deferred
signal handler ran in that gap and the status was lost.

Stop and continue events (`WUNTRACED`, `WCONTINUED`) are not terminal.
The record stays open and the exit hook stays pending; only a real exit
or death by signal completes a record.

Statuses that cannot be known:

1. Under `$SIG{CHLD} = 'IGNORE'` the kernel reaps the child itself, and
   a wait for it fails with `ECHILD`. There is no emulation. The record
   completes with the status unknown and `lost_by` set to `ignored`.
2. XS or C code that calls `waitpid(2)` directly can take the status
   first. The record is then marked unknown with `lost_by` set to
   `foreign`.
3. Another Perl thread can collect the status; the owning interpreter
   just gets `ECHILD`, which cannot be told apart from a foreign XS
   reap. For now this is also `foreign`. Routing statuses back to the
   owning interpreter is a follow-up.

In C, "unknown" is a flag beside the integer status, never a sentinel
value, so it cannot be confused with "not yet known".

A PID that already has an open record when `fork` returns it means the
old child was reaped without our knowledge and the PID reused. The old
record completes first, as a `foreign` loss with its exit hook, and then
the new record is created. This is not a sweep: it touches only the PID
the kernel just handed back.

`POSIX::waitpid` is `CORE::waitpid`, so it is covered without changes.

A dying exit hook does not stop the other exit hooks for that child, and
does not fail the wait that ran it, which has already collected the
child. Each failure is issued as a structured warning and attached to
the record, as for `parent` hooks.

### Process objects

`wait` and `waitpid` return an `XPerl::Fork::Process` object when they
have actually reaped a child, with no feature gate: XPerl itself is the
feature bundle. -1 and 0 (no child, or nothing ready under `WNOHANG`)
stay plain integers, and so does the PID returned for a stop or continue
event, since nothing was reaped.
`while ((my $p = waitpid(-1, WNOHANG)) > 0)` keeps working. The object
numifies and stringifies to the PID, and `$?` and
`${^CHILD_ERROR_NATIVE}` are set exactly as now. `ref`, serializers and
XS type checks can see the object; callers who care can coerce it. It
has a `TO_JSON` method.

Accessors: `pid`, `exited`, `has_status`, `status`, `lost_by`,
`reaped_by`, `started`, `exit_code`, `signal`, `core_dumped` and
`hook_failures`. `status` is undefined while the child runs and dies
with `ERROR_FORK_STATUS_LOST` once the status is known to be lost, so a
lost status is never mistaken for one not yet known. `fork` itself keeps
returning a plain integer.

## 5. Later layers

Not for this branch:

- Awaiting a child from async code. On Linux `pidfd_open(pid)` gives a
  descriptor to watch; the await is a wait and fires the exit hook. Elsewhere
  it needs a waiter thread or `SIGCHLD`.
- `fork_sub { ... }`: a contained child body that cannot fall back into
  the parent's code (through `call_sv_contained()`), an exit policy
  built on `Perl_die_and_exit`, and result transport to the parent.
  `fork_sub` sweeps by default: before forking it calls `reap()` on the
  tracked children, so their exit hooks fire. `auto_sweep => 0` turns
  that off for callers that control collection order themselves. Raw
  `fork` never sweeps. It may also offer a stricter policy for `parent`
  hook failures.
- A modern `wait_for_children`, after `Fork::Supervisor`'s: a deadline,
  `TERM`-then-`KILL` escalation, per-exit callbacks, a single-pass mode
  and an `auto_sweep` option, built on the core records rather than its
  own PID table.
- Routing a status collected by another Perl thread back to the
  interpreter that owns the child, so a cross-thread wait is not
  reported as a `foreign` loss.

### Supervision layer shape

Agreed 2026-12-06. These keep the concepts of `Process.pm`'s
`fork_child` and `wait_for_children`, restructured where that helps:

1. `fork_sub \@pool, sub { ... }, %args` pushes the new process object
   into `@pool`. Without a pool, a per-interpreter default pool is used.
   Auto-sweep sweeps only the pool given.
2. The object keeps the caller's `%args`, with arbitrary keys such as
   `job => $job`, in its own slot (`$child->args`), so they cannot clash
   with the record's fields and methods.
3. Every callback is called as `->($child, \%wait_args)`, with context
   from the fork and from the wait. The wait arguments include `pool`. A
   callback given at fork time overrides the wait-level one.
4. `wait_for_children(\@pool)` collects from that pool and removes what
   it collects. Callers choose the order, for example all of one pool
   before another.
5. A process object may be in any number of pools, since they hold
   references to one object. The kernel reap and the exit hooks happen
   once. Another pool then finds the child exited, runs its own
   callbacks with its own wait arguments, and removes it.
6. A sweep fires only the library-level exit hooks (`FORK_EXIT`,
   `at_fork(exit => ...)`). Pool callbacks run when the pool collects.

For this layer the process object must keep its status, and whether it
has exited, after it has been collected and has left the core table, so
a second holder can still read them. The record therefore lives in the
object, not in the table: the table only references it.

## Evidence from the experiments

The prototype `ForkTrack.pm` overrode `CORE::GLOBAL::fork`, `wait` and
`waitpid` in Perl, and `t1.c` probed the kernel. Results on Linux 7.0:

- `fork` with `SIGCHLD` ignored: a `pidfd` becomes readable at exit, but
  `waitid(P_PIDFD)` and a later `waitpid(pid)` both fail with `ECHILD`. The
  status is gone.
- `fork` with a handler: `waitid(P_PIDFD)` returns the status and the handler
  sees one `SIGCHLD`.
- `clone3` with `exit_signal = 0`: the `pidfd` and `waitid(P_PIDFD)` work
  under either disposition and no `SIGCHLD` is sent, but `waitpid(-1)` does
  not see the child. This is how XPerl's async process supervisor works; a
  Perl `fork` cannot use it without breaking `wait`.
- The prototype's own `SIGCHLD` reaper worked for every way of waiting, but
  made `sleep` and `select` return early, and a deferred signal ran between
  its kernel reap and its record update and lost a status until the reaper
  blocked `SIGCHLD` around `waitpid`. Hence lazy reaping in C.
- `system` was unaffected by the prototype, because the reaper only checked
  PIDs it had recorded. Core keeps that rule: it never calls `waitpid(-1)` on
  the program's behalf.

`Fork::Supervisor` (`Process.pm`) supplied the policy side: `fork_child` wraps
the child body in a block so loop control cannot escape it and ends a failed
child with exit code 123 and optional `_exit`, and `wait_for_children` polls
with `waitpid(pid, WNOHANG)` and escalates timeouts from `TERM` to `KILL`.

## Status

Record the date, revision, configuration and scope of validation here as the
phases land.
