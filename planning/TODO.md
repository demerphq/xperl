# Master TODO list

The single list of open XPerl work. Keep each item short and link to the
note that holds its details. Remove items when they land; git history
records completed work.

## Async wrap-up

Goal: async support better in every way than Perl 5 plus any event
framework. Fix traps in the runtime rather than documenting them.

1. Directory-handle leak ownership: fix rather than document.
2. Task overhead. Judge speed on an unthreaded `-O3` build. At dba1d5f860
   (2026-12-03), compared with c030106845: awaiting an async sub that
   returns at once costs 11.5 µs (was 23), `delay(0)` 5.5 µs (21), a read
   with data waiting 15 µs (41), a write with room 19 µs (49), and a pipe
   round trip between two tasks 171 µs (470). The scheduler core and the
   pipe and socket read and write steps are in C, and each I/O operation is
   one task. What remains is Perl: parking and readiness delivery
   (`_enqueue_pp`, the libuv facade's watch, wait and release,
   `_deliver_io_slice`, `_io_rearm`) and the request side
   (`_read_request`, `_state`, `_check_layers`). Each park also dups the
   descriptor and adds and removes an epoll registration. Files and TLS
   still run as async subs.
3. Fix the `$!` yield trap: reading `$!` leaves a save-stack entry, so a
   later `await` or `cede` in the same scope fails with "Cannot yield with
   an unsupported localization still in scope". XPerl::Async::IO works
   around it with `_errno`; user code has no such guard.
4. Decisions needed: Windows (Gate B), static libuv, Encode-blocked codecs,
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
