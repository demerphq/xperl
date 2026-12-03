# Master TODO list

The single list of open XPerl work. Keep each item short and link to the
note that holds its details. Remove items when they land; git history
records completed work.

## Async wrap-up

Goal: async support better in every way than Perl 5 plus any event
framework. Fix traps in the runtime rather than documenting them.

1. Directory-handle leak ownership: fix rather than document.
2. Scaling: per-turn dispatch bounds. The `_poll_io` sweep now runs only
   after descriptor changes; timer scans measured cheap
   ([measurements](libuv-backend.md)). The per-turn CPU cost of a task
   switch is the remaining cost: about 1 ms of CPU per pipe round trip in
   a threaded DEBUGGING build. NYTProf (statements only; its sub profiler
   cannot follow fiber switches) shows no hot spot, but ten task steps and
   about 1,500 Perl statements per round trip: each operation is a public
   task, an inner async sub and a readiness task. Speeding this up needs a
   synchronous fast path that tries the syscall before building tasks, and
   fewer layers. Measure an optimized build first.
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
