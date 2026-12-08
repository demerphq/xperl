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
5. Later layers: `fork_sub`, a modern `wait_for_children`, and
   awaiting a child from async code through
   `XPerl::Async::IO::Process->wait`, which watches a duplicate of the
   record's pidfd on Linux and polls with a growing delay elsewhere.

Phases 1 to 4 are on main as well.

## 1. The sub name index

One table, defined in one place, lists the indexed sub names. For now these
are `FORK_PREPARE`, `FORK_PARENT`, `FORK_CHILD` and `FORK_EXIT`.

- `gv_init_pvn` calls a helper whenever a glob is created, whether
  through `gv_fetchpvn_flags` or by an extension such as
  Package::Stash::XS calling `gv_init` itself. A cheap prefilter on the
  name's length and first character rejects almost every name. For an
  indexed name the helper records the stash, once, in a per-interpreter
  list shared by all the names. The order is that of first glob
  creation, not first definition: any mention of the name, even a
  lookup, creates the glob before the sub may exist. A method-cache glob
  counts too, so calling an inherited hook as a method can place a
  package earlier than its own definition would.
- Users look the sub up at call time, so a sub that was never defined, or has
  been undefined since, is skipped. The index records only where to look.
- A glob whose GvCVGEN is nonzero is a method-cache entry, not a
  definition. Calling `Derived->FORK_CHILD` caches the inherited sub in
  a `FORK_CHILD` glob in `Derived`'s stash. Counting it would run the
  hook twice, reorder the hooks, and keep a deleted hook alive in the
  cache, so lookups skip such globs. A stash entry stored directly,
  without a glob, is undefined territory already (perlmod) and is not
  indexed.
- The list holds weak references to the stashes, so a freed stash leaves
  an undefined entry rather than a dangling pointer. Users skip such
  entries. Each reference is paired with the sequence number the stash
  got when it was recorded, drawn from `PL_registration_seq`, which
  `at_fork` also uses, so that package and `at_fork` registrations can
  be merged into one order. `sub_index_stashes(seqs)` returns the
  numbers alongside the stashes.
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

Rendering the exception can itself run Perl code, a string overload, so
the text for descriptor 2 is recorded before the render: `Died`, or the
text the caller passes to `die_and_exit_fallback()`. A render that dies
or exits still leaves a report. The fork child passes the
`ERROR_FORK_CHILD_HOOK_FAILED` diagnostic alone, and renders a thrown
object itself, contained under an exit trap with that fallback, so its
report shows the object as the parent warning does.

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
`exit` run in registration order. Packages and `at_fork` registrations
share one order, the order they were made: both draw sequence numbers
from one counter, `PL_registration_seq`. A package registers when it
first creates a glob with any indexed name, which is normally when the
module defining the subs is compiled; an `at_fork` registration when
`at_fork` is called. Lower-level libraries tend to load first, so their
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

Each unique hook sub runs at most once per phase, in both forms: a sub
installed in several packages, imported, or registered by several
`at_fork` calls runs once, at its first place in the order the phase
runs in (the reverse order for `prepare`). Identity is the CV: closures
created separately are distinct subs and each runs. The merge happens at
call time over the registrations eligible for that phase, not in the
snapshot, so pairing holds. A shared `parent` hook runs if any
registration holding it completed `prepare`; `child` hooks merge over
all registrations, and exit hooks, per child, over the registrations
that ran in that child. If a shared `prepare` hook dies, every
registration holding it counts as not having completed `prepare`. Each
`at_fork` registration keeps its own guard, and dropping one leaves the
sub running for the others that hold it. This replaced a rule that gave
an imported named sub to its home package only.

A sub that is the same kind of hook of two packages, while the package
it belongs to (the stash of its glob, when that stash holds it under the
same name) does not hold it, gets a `misc` warning,
`WARNING_SYSTEM_PROCESS_FORK_HOOK_SHARED_BY_PACKAGES`, once per sub per
interpreter. It is checked when a fork takes its snapshot, since subs
reach stashes by too many paths to catch at install time, and it honours
the warnings in effect at the `fork`. A library hook imported into
callers, `at_fork` sharing, and a mix of the two are silent.

Errors:

- A fork is abandoned when a `prepare` hook dies, when the flush after
  the `prepare` hooks dies, when setup before the kernel fork fails (the
  pipe of a commandless piped open), or when the fork itself fails. The
  `parent` hooks of every registration whose `prepare` hook ran to
  completion then run with `undef` for the PID, in the inverse of the
  order they prepared, and the original error propagates without being
  passed to `$SIG{__DIE__}` again. A registration without a `prepare`
  hook has nothing to undo and is left out, as is one whose `prepare`
  hook died or had not run yet (Fable h18). This follows glibc's
  `pthread_atfork`, and needs no new hook type. A `parent` hook that
  dies during the unwind is reported as a warning.
- A dying `child` hook makes the child report the exception, wrapped in
  `ERROR_FORK_CHILD_HOOK_FAILED`, and `_exit` with
  `EXIT_CHILD_HOOK_FAILED`. `fork` never returns in that child.
- A dying `parent` hook does not stop the other `parent` hooks, and does
  not fail the fork: `fork` returns the PID as usual, so retry code
  cannot mistake a live child for a failed spawn. Each failure is issued
  as the structured warning `WARNING_SYSTEM_PROCESS_FORK_PARENT_HOOK_FAILED` once
  the hooks have run, and the failures, wrapped in
  `ERROR_FORK_PARENT_HOOK_FAILED` with the child's PID, are attached to
  the child's record. A stricter policy belongs in `fork_sub`.

Hooks cannot leave their call by control flow. Each runs through
`call_sv_contained()`, which calls a sub on a fresh stackinfo, as signal
handlers get, so the stack holds no loop, block or label of the caller.
When `last`, `next`, `redo` or `goto` finds no loop or label inside the
contained code and there is code outside it, the error is
`ERROR_CONTROL_FLOW_SCOPE_CONTAINED_ESCAPE`, as in "Can't "last" out of
a fork hook", which counts as the hook dying. The caller names what it
runs through `PERL_CALL_CONTAINED_KIND()` in the cflags (a fork hook, a
`fork_sub` body, or a contained sub otherwise), and the catalog selects
the wording. A fresh stackinfo was chosen over a `CXt_NULL` pseudo-block
because it also bounds `dopoptoeval`, and `die_and_exit` already used
it. The helper can also trap `exit`: an `exit` in a `child` hook ends
the child with `_exit` and the requested status, after flushing every
handle, without the parent's `END` blocks or global destruction.
`fork_sub` will reuse the helper for its body.

Hook calls are bracketed. Safe signals are held from the first `prepare`
hook to the last `parent` hook, and in the child until its `child` hooks
are done, so a handler that forks or dies runs just after `fork`
returns. The hold is an interpreter-wide count, `PL_fork_bracket`, which
`Perl_despatch_signals` checks beside `PL_sig_hold`. `PL_sig_hold`
belongs to an execution context: a generator a hook runs starts with its
own, and `$XPerl::Task::SIGNAL_HOLD` sets it from Perl, so it cannot
carry the guarantee. Each hook call also restores the context count. The
release is bound to a scope, so no unwind out of the parent or abandon
path can leave the hold set. Callers flush every handle before the
`prepare` hooks, since a `:via` layer may run Perl code, and
`fork_prepare_hooks` flushes again, contained, after them so that output
a hook buffered is not duplicated in the child. Hooks leave `$?`,
`${^CHILD_ERROR_NATIVE}` and errno as they were, and an exception object
counts as a failure even if its boolean overload is false.

A parent hook failure is rendered for its warning inside the contained
warning call, since a string overload on it runs Perl code. If that
render throws, the warning shows the reference as `overload::StrVal`
would, and what was thrown is reported as well.

Outside the guarantees: with `PERL_SIGNALS=unsafe` handlers run inside
hooks, as does the croak for too many pending signals. A signal that
arrives during the `child` hooks is delivered in the child once `fork`
returns there, as just after a stock `fork`, so a dying handler unwinds
into the code around the `fork` in the child. An `exit` in a `prepare`
or `parent` hook is an ordinary exit of the parent. A bare `dump` in a
`child` hook aborts the child with `SIGABRT` rather than ending it with
status 120, as `kill` or `POSIX::_exit` would end it in their own way.
Loop control from a sort block, tie method, overload, `DESTROY` or
handler inside a hook reports `Label not found` rather than the
contained wording; it is contained either way, and the wording is left
as it is.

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
open without a command, a pipe open with a command, `system`, backticks,
or the fork for a child that will exec. Only `fork` and commandless pipe
children run Perl hooks, and only they fire `FORK_EXIT`, once, whichever
path completes them. `children()` lists all records with their kind.
`fork` and `open` keep returning plain PIDs; `XPerl::Fork::child($pid)`
reaches the object. A record also holds the generation and start time,
the status with a flag saying whether it is known, `lost_by`, the owning
handle for a pipe child, any `parent` hook failures, the child's process
group, read just before the kernel reap, and on Linux a pidfd. A new
child detaches the inherited table without running destructors.

The record is published and pinned in C before any Perl code or signal
check runs after the fork, before the first `parent` hook and before the
signal mask is restored. A status found while the hook bracket is open
is recorded at once, and the record's exit hooks are queued. Exit hooks
never run inside the bracket: they run at the next hook point outside
it. Implicit pipe closes during global destruction are queued the same
way and dropped if no hook point follows. On PID reuse, the new record
is published before the old child's exit hooks run.

### Completed versus delivered

Completing a record and delivering it are separate. Completing it means
the kernel reap, the stored status and the exit hooks. Delivering it
means handing its status to a waiter.

- `reap()` completes every record whose child has exited, without
  blocking. `reap(\@children)` completes only those, and an empty array
  reference does nothing: `reap(@pool)` with an empty pool would pass no
  arguments and mean everything. Either form may be followed by options,
  whose names are validated.
- In list context `reap` returns the objects it completed and counts
  them as delivered, so a program that only reaps does not accumulate
  records. In void context they stay for a later wait. The `deliver`
  option overrides context: `deliver => 0` returns the objects without
  consuming them, and `deliver => 1` in void context discards them, as
  in `reap(\@pool, deliver => 1)` or `reap(deliver => 0)`.
- A later `waitpid` for a completed child answers from the record and
  sets `$?` and `${^CHILD_ERROR_NATIVE}` from the raw `waitpid` status,
  not from `waitid`'s `si_status`. `wait` and `waitpid(-1)` hand out
  completed, undelivered records before asking the kernel; `waitpid(0)`
  and `waitpid(-PGID)` do the same for records in the matching process
  group, which is read just before the kernel reap. `system` and
  backtick records never enter this queue. So reaping changes when exit
  hooks fire, never what a wait returns.
- The table holds a completed record until it is delivered, which costs
  no more than the zombie it replaces. A record completed as lost has
  nothing to deliver and is dropped once its exit hooks have run.
- `fork`, `wait` and `waitpid` never sweep on their own; `fork_sub`
  sweeps its own pool by default.

### Pipe, system and backtick children

- A pipe handle points at its record: `PL_fdpid` maps to the record
  rather than a bare PID. The record holds its handle weakly, so it
  never stops the handle closing at scope exit.
- Waits select children exactly as in stock Perl: `wait` and
  `waitpid(-1)` may collect a pipe child. Skipping one is not possible,
  as a kernel wait that returns it has already consumed its status.
- The handle keeps its own claim on its child's status, apart from the
  public delivery. If a wait or a `$SIG{CHLD}` reaper collected the
  child first, `close` returns the stored real status instead of
  `$? = -1`, and its own I/O errors take precedence. Otherwise `close`
  completes the record itself, so `FORK_EXIT` fires once either way.
- `system` and backticks deliver their own records before returning,
  which stops a `$SIG{CHLD}` handler calling `waitpid(-1)` from taking
  their statuses (Fable probe p11).

### Reconciliation

- `IGNORE` is not emulated. The kernel discards the status, which even a
  pidfd `waitid` cannot recover. The record completes with the status
  unknown and `lost_by => 'ignored'`. A status taken by XS or C code,
  such as libev's reaper, gives `lost_by => 'foreign'`. In C, "unknown"
  is a flag beside the integer status, never a sentinel value.
- At `fork`, before the `prepare` hooks, records are checked with
  `waitid(P_PID, pid, WEXITED|WNOHANG|WNOWAIT)`, which collects nothing,
  so a waitable zombie is left for its waiter. `P_ALL` would be useless
  under `IGNORE`. A record whose child is gone completes as lost:
  `ignored` if the real disposition, queried with `sigaction` and
  including `SA_NOCLDWAIT`, discards statuses, `foreign` otherwise, and
  `unknown` if the disposition changed since the child started.
- Each fork checks a bounded batch of records in rotation, larger under
  `IGNORE` or `SA_NOCLDWAIT`, rather than a full pass, which would cost
  quadratic time in a burst of forks. A lookup checks its own record and
  `children()` checks them all. Completions found by a pass are queued,
  and their exit hooks run after it, since they may fork.
- `ECHILD` from `wait` or `waitpid(-1)` completes every open record as
  lost. Every PID the interpreter creates (`my_popen` with a command,
  `my_popen_list`, `pp_system`, the async spawn) is checked against the
  table, so a stale record is completed before the PID is reused.
- `XPerl::Fork::report_exit($token, $status)`, with a C equivalent, lets
  a loop that reaps in C hand a status over. The token comes from the
  spawn, so a late report cannot complete a later child with the same
  PID.
- Another Perl thread that collects a status leaves the owner with
  `ECHILD`, recorded as `foreign` for now. Routing statuses to the
  owning interpreter is a follow-up.
- Stop and continue events (`WUNTRACED`, `WCONTINUED`) are not terminal:
  the record stays open and nothing fires. Core installs no `SIGCHLD`
  handler of its own; one makes `sleep` and `select` return early in
  every program that forks. A dying exit hook does not stop the others
  or fail the wait that ran it; each failure becomes a structured
  warning attached to the record. Exit hooks may fork, which is why they
  never run inside the bracket. Nested waits inside exit hooks save and
  restore the outer wait's result, `$?`, `${^CHILD_ERROR_NATIVE}` and
  errno.

### Identity

The generation stamp tells interpreters apart, not processes. A numeric
wait or `kill` reaches whatever process holds the PID now, which may be
a foreign child after outside code reaped ours. On Linux the parent
takes a pidfd in C straight after the fork, before any safe point;
`pidfd_open` later could race an auto-reap or another waiter. Records
close their pidfds on completion, so the cost is one descriptor per
outstanding child. Close-on-exec does not cover fork, so a forked child
closes the inherited pidfds when it detaches the table. On `EMFILE` the
record falls back to the PID and says so. Without a pidfd,
`$child->kill` is best effort, and the documentation says so.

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
refuses once the record is complete and signals through the pidfd when
the record holds one; without one it is best effort (see Identity).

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
  `fork_sub` sweeps its own pool by default with `reap(\@pool)`, so
  those children's exit hooks fire; `auto_sweep => 0` turns that off.
  Raw `fork` never sweeps. It may also offer a stricter policy for
  `parent` hook failures.
- `fork_sub`: its caller handles the body's exception after the
  contained call returns, and must render it under the same rule as a
  parent hook failure: inside a protected call, with a fallback that
  runs no Perl code.
- A modern `wait_for_children`, after `Fork::Supervisor`'s: a deadline,
  `TERM`-then-`KILL` escalation, per-exit callbacks, a single-pass mode
  and an `auto_sweep` option, built on the core records rather than its
  own PID table.
- Routing a status collected by another Perl thread back to the
  interpreter that owns the child, so a cross-thread wait is not
  reported as a `foreign` loss.

### Supervision layer shape

Agreed 2026-12-06 and revised after the cross-checks. These keep the
concepts of `Process.pm`'s `fork_child` and `wait_for_children`:

1. `fork_sub \@pool, sub { ... }, %args` pushes the new process object
   into `@pool`, a user pool. A user pool is a slice: a plain array
   referencing objects from the common pool. There is no default user
   pool. `fork_sub(undef, ...)` works by ordinary autovivification: a
   variable holding undef becomes an array reference, and a literal
   undef gets an anonymous one.
2. Options are validated. The caller's own data lives under one key and
   is returned by `$child->args`, so it cannot clash with options,
   fields or methods.
3. Every callback is called as `->($child, \%wait_args)`. Callbacks
   reach the pool through `$wait_args->{pool}`. Fork-time callbacks
   belong to the object and run once, at its first delivery. Wait-level
   callbacks run once per pool.
4. `wait_for_children(\@slice)` works on its own members only and
   removes what it collects. Callers choose the order, for example all
   of one pool before another. A record from another interpreter
   generation is dropped silently.
5. A process object may be in any number of pools. The kernel reap and
   the exit hooks happen once; each pool then delivers and runs its own
   callbacks.
6. A sweep completes records and fires only the library exit hooks
   (`FORK_EXIT`, `at_fork(exit => ...)`). Pool callbacks run at
   delivery, in the caller's order.
7. `fork_sub` takes the pinned object straight from the fork, sweeps its
   own pool before forking with `reap(\@pool)` by default
   (`auto_sweep => 0` turns that off), and runs its body through
   `call_sv_contained()` with the `fork_sub` body kind, ending it
   through `exit_now()` or `die_and_exit()`. In the child, signal
   handlers are reset to their defaults before any start jitter.

Notes from the cross-checks, for this layer: libraries should use
explicit pools; a collect-and-discard pass avoids quadratic sweeps;
one-shot work belongs to core completion or a single owner pool; the
fixed exit code is a convention, so an optional close-on-exec setup pipe
could report a failed child setup; async needs a wake source (a pidfd,
or a bounded timer). See the supervision sketches in the Sol, Astra and
Fable reviews.

## Open questions

- A pseudo-process ended by `exit_now` on Windows releases its private
  memory pool but leaks shared- and parse-pool allocations, such as ops
  compiled in the pseudo-process, and whatever extensions hold outside
  Perl memory.
- An ithread started inside a Windows pseudo-process that calls
  `exit_now` still calls `_exit`, which ends the real process and with
  it the parent and every other pseudo-process.
- `at_fork` called in void context: register permanently, or require an
  explicit `permanent => 1`.
- Whether `status` should keep dying on a lost status, or whether
  `state` and `success` accessors and an `on_lost` callback are enough.
- A distinct exit code for a failed `fork_sub` body.
- Process groups for workers with descendants, parent-death notification
  (`PR_SET_PDEATHSIG` or a watched pipe), and `$child->pidfd`.
- Async: awaiting a child sweeps only awaited children, the scheduler
  drops the parent's tasks in a forked child, and `XPerl-Async-IO-UV`
  moves from its own `pthread_atfork` to `FORK_CHILD`.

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

Phases 1 to 3 are on `xperl/fork_infra`, with the Windows work written
but unbuilt. Phase 4 has not started. Validation records:

- 2026-12-06 19:01, tree of `11b6f376be` (contained-escape diagnostic,
  on top of the cross-check fixes and the Windows commit), Linux,
  threaded `-DDEBUGGING`, `-g3 -ggdb3`: `make test_porting` with
  `TEST_JOBS=8` passed in full. The focused set (fork hooks, fork, gv,
  stash, sub, die, caller, pipes, threads, magic, exec, PerlIO and
  `:via`, Deparse, the XS-APItest `call_sv_contained`, `sub_index` and
  `die_and_exit` tests and `dist/threads`) passed with
  `PERL_DESTRUCT_LEVEL=2`, as did every diagnostic pack test. The full
  core suite was not run.
- Fable probes rerun on the same build: h1, h3, h4, h6, h7, h8, h9, h10,
  h14, h16, h17 and h18 behave as fixed. h6 now shows the
  `pthread_atfork` order across an `at_fork` registration and a package.
  h5 and h10 scale linearly. h11 cases 2 and 3 (`open3` children run
  `child` hooks) and p11 case 2 (backticks status taken by a `CHLD`
  handler) wait for phase 4. h15 could not make the fork limit bite
  here.
- Not yet validated: the Windows code (needs a Windows VM build and CI),
  intermediate commits built on their own, and a full core suite.
