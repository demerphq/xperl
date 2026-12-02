# Master TODO list

The single list of open XPerl work. Keep each item short and link to the
note that holds its details. Remove items when they land; git history
records completed work.

## Async wrap-up

Goal: async support better in every way than Perl 5 plus any event
framework. Fix traps in the runtime rather than documenting them.

1. Tasks owned by an object ([design](async-owned-tasks.md)). Suspended
   tasks no longer pin their call arguments. Next: weaken the frame's
   references to its owner while it is suspended, and stop owned tasks when
   the owner is destroyed.
2. Exceptions thrown by signal handlers can be swallowed by an `eval`
   inside the scheduler or backend loading code that the handler happened
   to interrupt. Seen while diagnosing the cancel hang. Decide how handler
   failures should reach the run.
3. Exact `tell`/`seek` cookies after a transformed prefix.
4. Audit `:via`, `:stdio` and scalar handles with the async IO methods.
5. Exit-status precedence. Reproduce on blead first.
6. Fork wait hooks against libuv's child reaping.
7. Directory-handle leak ownership: fix rather than document.
8. Scaling: per-turn dispatch bounds and the `_poll_io` scan.
9. Decisions needed: Windows (Gate B), static libuv, Encode-blocked codecs,
   async DBI, file-transport extensions.

## Exceptions and diagnostics

- Make structured errors easy for extensions and libraries, then convert
  the plain-string error sites
  ([remaining work](perl-core-structured-errors.md#structured-errors-from-extensions-and-libraries)).
- Speed up the diagnostic report generators that `make regen` runs:
  `class_tree.pl` and the source-reference report take minutes.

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
