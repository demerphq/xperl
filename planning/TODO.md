# Master TODO list

The single list of open XPerl work. Keep each item short and link to the
note that holds its details. Remove items when they land; git history
records completed work.

## Async wrap-up

Goal: async support better in every way than Perl 5 plus any event
framework. Fix traps in the runtime rather than documenting them.

1. Directory-handle leak ownership: fix rather than document.
2. Task overhead. The `_poll_io` sweep now runs only after descriptor
   changes, and timer scans measured cheap
   ([measurements](libuv-backend.md)). Judge speed on an unthreaded `-O3`
   build. There, on 2026-12-03 at c030106845, a pipe round trip costs
   about 470 µs, nearly all of it user CPU. Awaiting an async sub that
   returns at once costs about 23 µs and `delay(0)` about 21 µs, while a
   bare `cede` costs 5 µs. NYTProf (statements only; its sub profiler
   cannot follow fiber switches) finds no hot spot. Each task runs about
   200 Perl statements through `_register`, `_enqueue`, `_drive`, `_wait`,
   `_finish` and `_wake`, and each I/O operation stacks three tasks
   (public, inner async sub, readiness). Syscalls are about 10%: a dup,
   epoll add and delete and a close for every parked wait, SIGPIPE masking
   around reads, and a getpid in every libuv call. Approaching the cost of
   a function call needs the task core (state, waiters, ready queue,
   settle and wake) in C, a synchronous attempt before any task is built,
   and readiness waits that suspend the operation's own task rather than
   creating another.
3. Decisions needed: Windows (Gate B), static libuv, Encode-blocked codecs,
   async DBI, file-transport extensions.

## Exceptions and diagnostics

- Make structured errors easy for extensions and libraries, then convert
  the plain-string error sites
  ([remaining work](perl-core-structured-errors.md#structured-errors-from-extensions-and-libraries)).
- Speed up the diagnostic report generators that `make regen` runs:
  `class_tree.pl` and the source-reference report take minutes.
- Speed up `regen/diag_pack.pl`, or change how and when it runs. The
  harness runs it through `regen.pl --tap` as part of `t/porting/regen.t`,
  and in the 2026-12-03 threaded DEBUGGING validation it ran for over
  three minutes.

## Bundled modules

- Apply the "Modified for XPerl" convention to every bundled module XPerl
  has modified: `$XPERL_VERSION`, a MODIFIED FOR XPERL POD section, a
  Maintainers link to the ports patch set, and a porting test that enforces
  them. JSON::PP and Cpanel::JSON::XS already follow it.
- Move JSON::PP users in core tooling to Cpanel::JSON::XS or XPerl::JSON.
- Sereal, then Protobuf ([checklist](serialization-integration.md)).

## Planning upkeep

- Curate this directory: retire notes whose work has landed. Show the plan
  before deleting anything.

## Waiting on Yves

- Push local `xperl/main` and the `xperl-cpan-ports` registry commit.
- Delete superseded branches and worktrees.
- Accept the `perl_core_skillz` mirror changes.
- Whether to build DBD::SQLite's `sqlite3.c` at `-O2`.

## After the wrap-up

- Blead ports and anything that involves p5p.
