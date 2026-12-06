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

On Windows `fork` is emulated by cloning the interpreter into a new
thread, the pseudo-process. `perl_clone` runs `CLONE` and copies the
index and the `at_fork` registrations. `prepare` runs in the parent
before the clone and `parent` in the parent after it. The pseudo-process
never returns through `pp_fork`: it starts in `win32_start_child` at the
op after the fork. Its `child` hooks run there, after its pseudo-PID is
assigned and before the first op, from a fresh snapshot of its cloned
registrations; `CLONE` therefore precedes `FORK_CHILD`.

Where a real child would call `_exit`, `exit_now` in a pseudo-process
jumps straight back to a buffer set up in `win32_start_child`. That
buffer is not on the JMPENV chain, so no ordinary die or exit lands
there. The thread then skips `perl_destruct`: no `END`, `DESTROY` or
PerlIO layer method runs. It drops the PerlIO reference count of each
descriptor under its handles and closes those no other handle uses, so
pipes to the parent reach end of file. It closes its handles to its own
children without waiting, clears its Windows state, which destroys its
message window and timer, and deletes its `CPerlHost`. The host's
private `VMem` pool tracks every allocation on a linked list and frees
them all in its destructor, interpreter included. The thread returns the
exit status, which `waitpid` in the parent reads as for a normal
pseudo-process exit. Shared- and parse-pool allocations, such as ops
compiled in the pseudo-process, leak, as do resources extensions hold
outside Perl memory. Once `perl_destruct` reaches `sys_intern_clear`,
`exit_now` ends the whole process instead.

None of the Windows code has been compiled or run here. It needs a build
and the fork hook and `die_and_exit` tests on the Windows VM and in
Windows CI. An `exit_now` in an ithread started inside a pseudo-process
still calls `_exit` and ends the real process; the Linux equivalent ends
the process too, but here that process includes the parent.

## 4. Child records, process objects and the exit hook

Revised after the cross-checks (Sol, Astra, Fable and the second Codex
review). The reference is the decisions section of
`fork-infra-summary.md`; this section follows it.

### The common pool

Each interpreter keeps a table of every child it creates: the common
pool. It is not a user array, and there is no default user array. A new
child and a new thread or clone start with an empty table, and the
interpreter generation is bumped there; a record from another generation
gets no wait, kill or callbacks.

Every child gets a record flagged with how it started: `fork`, a pipe
open without a command, a pipe open with a command, `system`, or
backticks. Only `fork` and commandless pipe children run Perl hooks, and
only they fire `FORK_EXIT`, once, whichever path completes them.
`children()` lists all records with their kind. `fork` and `open` keep
returning plain PIDs; `XPerl::Fork::child($pid)` reaches the object.

The record is published and pinned in C before any Perl code or signal
check runs after the fork, before the first `parent` hook and before the
signal mask is restored. A status found while the hook bracket is open
is recorded at once, and the record's exit hooks are queued. Exit hooks
never run inside the bracket: they run at the next hook point outside
it. Implicit pipe closes during global destruction are queued the same
way and dropped if no hook point follows. On PID reuse, the new record
is published before the old child's exit hooks run.

### Completed versus delivered

Completing a record and delivering it are separate. `reap()`, a sweep,
or the first wait that collects the child completes it: the kernel reap,
the stored status and the exit hooks. Delivery hands the status to a
waiter. A later `waitpid` for that PID or object answers from the record
and sets `$?`, and `wait` and `waitpid(-1)` hand out completed,
undelivered records before asking the kernel. The table holds a
completed record until it is delivered, which costs no more than the
zombie it replaces. A record completed as lost has nothing to deliver
and is dropped once its exit hooks have run. So reaping everything
changes when exit hooks fire, never what a wait returns.

`reap()` with no arguments reaps the whole common pool;
`reap(@children)` reaps only those. It is nonblocking and returns the
objects it completed, including losses. Core never sweeps on its own;
`fork_sub` sweeps by default.

### Pipe, system and backtick children

A pipe handle points at its record: `PL_fdpid` maps to the record rather
than a bare PID. `close` (`my_pclose`, `wait4pid`) delivers that record.
If `reap()` completed it earlier, `close` returns the stored status
rather than setting `$?` to -1, and still reports real I/O errors. If
`close` collects first, it completes the same record, so `FORK_EXIT`
fires once either way. A record owned by a handle counts as delivered to
it: `wait` and `waitpid(-1)` skip it without an error. An explicit
`waitpid($pid)` on a pipe child, polling with `WNOHANG` or after a
`kill`, gets the status without taking it from the handle, so `close`
still returns the right status.

`system` and backticks deliver their own records before returning. This
also stops a `$SIG{CHLD}` handler calling `waitpid(-1)` from taking
their statuses (Fable probe p11).

### Reconciliation

At `fork`, before the `prepare` hooks, open records are checked with
`waitid(P_PID, pid, WEXITED|WNOHANG|WNOWAIT)`. That collects nothing, so
a waitable zombie is left for its waiter. A record whose child is gone
completes as lost: `lost_by => 'ignored'` when the real disposition,
queried with `sigaction` and including `SA_NOCLDWAIT`, discards
statuses, and `'foreign'` otherwise. Under IGNORE or `SA_NOCLDWAIT` this
runs at every fork, otherwise when the table has doubled since the last
pass. `children()` peeks the same way. `ECHILD` from `wait` or
`waitpid(-1)` completes every open record as lost. Every PID the
interpreter creates (`my_popen` with a command, `my_popen_list`,
`pp_system`, the async spawn) is checked against the table.
`XPerl::Fork::report_exit($pid, $status)` and a C equivalent let a loop
that reaps in C hand a status over.

Another Perl thread that collects a status leaves the owner with
`ECHILD`, recorded as `foreign` for now. Routing statuses to the owning
interpreter is a follow-up. In C, "unknown" is a flag beside the integer
status, never a sentinel value.

Stop and continue events (`WUNTRACED`, `WCONTINUED`) are not terminal:
the record stays open and nothing fires. Core installs no `SIGCHLD`
handler of its own; one makes `sleep` and `select` return early in every
program that forks. A dying exit hook does not stop the others or fail
the wait that ran it; each failure becomes a structured warning attached
to the record. Exit hooks may fork, since respawning is their obvious
use, which is why they never run inside the bracket. Nested waits inside
exit hooks save and restore the outer wait's result, `$?`,
`${^CHILD_ERROR_NATIVE}` and errno.

### Process objects

`wait` and `waitpid` return an `XPerl::Fork::Process` object when they
deliver a terminal status. -1, 0 and the PID of a stop or continue event
stay plain integers. `while ((my $p = waitpid(-1, WNOHANG)) > 0)` keeps
working: the object numifies and stringifies to the PID, and `$?` and
`${^CHILD_ERROR_NATIVE}` are set as now. It has a `TO_JSON` method. The
object keeps its status and whether it has exited after delivery, so
every holder can read them.

Accessors: `pid`, `kind`, `generation`, `exited`, `has_status`,
`status`, `lost_by`, `reaped_by`, `started`, `exit_code`, `signal`,
`core_dumped` and `hook_failures`. `status` is undefined while the child
runs and dies with `ERROR_FORK_STATUS_LOST` once the status is known to
be lost.

`kill` and `syscall` numify process objects. `$child->kill($sig)`
refuses once the record is complete and uses a pidfd when one is held. A
pidfd per child costs a descriptor for the child's life, so whether
every record holds one is still open.

### Forks for children that exec

A fork for a child that will exec skips the `child` hooks and is allowed
inside hooks, like POSIX `_Fork`. XPerl's IPC::Open3 uses it, so a
`child` hook that starts a helper, and every `open3` child, no longer
run all `child` hooks before exec (Fable h11).

## 5. Later layers

Not for this branch. Phase 4 (records) follows the decisions above;
these layers come after it:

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
