# Master TODO list

The single list of open XPerl work. Keep each item short and link to the
note that holds its details. Remove items when they land; git history
records completed work. Ideas without a plan go in [IDEAS.md](IDEAS.md).

## Async wrap-up

Goal: async support better in every way than Perl 5 plus any event
framework. Fix traps in the runtime rather than documenting them.

1. Task overhead. Judge speed on an unthreaded `-O3` build, pinned. Re-measured
   2026-12-08 at e137ec310c against dba1d5f860 with the same script: awaiting
   an async sub that returns at once costs 3.8 µs (was 8.2), `delay(0)` 3.0
   µs (5.7), a read with data waiting 2.9 µs (13.8), a write with room 4.0 µs
   (17.5), and a pipe round trip between two tasks 35 µs (175). A read with
   data waiting is now almost all C, and its largest cost is 15 heap
   allocations; [async-task-overhead.md](async-task-overhead.md) has the
   profile and the candidates. The round trip still parks in Perl
   (`_enqueue_pp`, the libuv facade's watch, wait and release,
   `_deliver_io_slice`, `_io_rearm`), and each park dups the descriptor and
   adds and removes an epoll registration. Files and TLS still run as async
   subs.
2. Windows becomes a native production platform. Since 2026-12-06
   (`db7fcaf134`) the libuv backend serves sockets and pipes on 64-bit MSVC
   builds, and the async tests pass there in CI; sockets use readiness and
   nonblocking `recv` and `send`, because Perl creates them without
   overlapped I/O. Still open: Gate B on Windows (zero-time reads and
   writes, the adversarial cases), native disk and DNS (item 9), native
   process capture, running the CI test loop as one harness run again, and
   the MSVC size conversion warnings in UV.xs, which the 2026-12-06 review
   found cannot truncate real values. Static libuv linking is still
   undecided.
5. Async DBI is deferred until the upstream interface settles. CJ
   Collier's draft is [DBI PR #185](https://github.com/perl5-dbi/dbi/pull/185),
   with companion driver PRs; its review asked on 2026-12-04 for the
   user-facing design to come first. The
   [design](async-database-drivers.md#dbi-pr-185) records how XPerl would
   sit on top of it.
6. Production gates that remain open are listed in the
   [production plan](async-production-plan.md); the libuv ones in
   [libuv-backend.md](libuv-backend.md).
8. Layer qualification, audited 2026-12-05. `:stdio` and `:via` stay
   rejected: stdio buffering hides readiness and `:via` runs Perl
   callbacks that do synchronous IO. Scalar handles complete at once. The
   `pending` layer, pushed-back input on a stack without a buffer, has no
   nonblocking query, so such a handle is refused until the input is read.
   Encodings finalize at EOF (UTF-8 by fallback, the others by EILSEQ),
   and their output is bounded by their input. A synchronous dup shares
   the codec object, so a byte order read from a BOM carries over. CPAN
   trials on an installed XPerl at dd68fa4294 (2026-12-05): the own tests
   of PerlIO::utf8_strict 0.010, PerlIO::gzip 0.20, PerlIO::via::gzip
   0.03, AnyEvent 7.17, Net::SSLeay and IO::Socket::SSL 2.099 pass.
   IO::Async 0.805 needs its registered `xperl-exception-worker` patch
   (its worker checks `ref $@`) and then passes. `:gzip` reads its header
   while pushed and gets a clear refusal from async IO. `:utf8_strict`
   lost the start of a split character when a nonblocking read would
   block, on ordinary Perl too; the ports registry patch
   `keep-split-character-on-would-block` (ports 550c9680) fixes that and
   registers the layer, so async IO accepts it. Running XPerl tasks beside
   an AnyEvent loop works but each loop blocks the other while it waits;
   perlasync now says so. The native PerlIO contract allows one descriptor
   with a read/write mask; several descriptors or an external completion
   source need an extended contract.
9. Disk, DNS and async file I/O run on libuv's thread pool. All four
   stages of the [plan](libuv-threadpool.md) landed on 2026-12-15
   (`86be2da982`) for Unix builds with the libuv backend, and those builds
   start no thread per service or per file. Left: the pool table on
   Windows, where native disk and DNS wait on it (item 2), and an ASan and
   leak-checking run of the pool tests.

## Generators and tasks

- Support or keep rejecting, across suspension: aggregate element locals,
  `local %SIG`, `*SIG` and `%ENV`, tied, `@ISA` and stash aggregates,
  `delete local`, and owner-side glob or topic saves that overlap the error
  roots. Remove the discard fallback afterwards.

## Calls

- Call overhead: twelve commits landed on 2026-12-06 (`f6c1c17eaf` to
  `558ceb761f`), about 14% fewer instructions per call on ordinary and RC
  builds. Measurements, design questions and next steps are in
  [call-overhead.md](call-overhead.md). Left: a per-call-site method cache,
  the biggest contained win for OO code, and eliding `@_` for subs that
  never use it, both waiting on Yves as design questions, and a
  wall-clock comparison on an idle machine.

## Language consistency

- Conceptual-integrity review ([plan](conceptual-integrity-plan.md),
  [review](conceptual-integrity.md)). Every decided item has landed, the
  last on 2026-12-15 (`a7eca9b923`). Left are design notes before any
  code: a declared public class shape (the plan's section 4 proposes a
  field-level `:shape`), how binding and matching compose, and
  `__SUB__` in async bodies.
- Revisit D14, the `Diagnostic('CODE')` dispatch predicate that landed
  in `f4ea1c2d88`. Its name and its codes-only matching were an agent's
  pick, not a settled decision. Settle both before code depends on it.

- Meta-object protocol ([plan](mop-plan.md)). A proposal for read-only
  reflection on packages, classes, roles, subs, signatures and multisub
  clauses. No code yet. Decisions M1 to M17 come first, then one branch
  for each of its nine phases.

## Core bugs

- `dist/threads-shared/t/stress.t` segfaults when thread creation runs
  out of address space. Under the agents' 1.5 GiB `ulimit -v` it starts
  20 of its 50 threads and then crashes, at `ee78a338af` and later. It
  passes with 4 GiB. Running out of memory there should give an error,
  not a crash. Check whether blead behaves the same.
- `XPerl::Fork`'s `_result_failed` (`lib/XPerl/Fork.pm`) raises
  `ERROR_FORK_SUB_RESULT_IO` through `XPerl::Exception->_from_code`, but
  that code is not on the allow-list in `pp_ctl.c`. A failure reading a
  forked sub's result therefore dies with `_from_code`'s usage message
  instead of the real I/O error. Reproduced at `a7eca9b923`. Fix with a
  TODO test first; the exception proposal would drop the allow-list.

## Exceptions and diagnostics

- Exception model proposal ([proposal](exception-model-proposal.md)):
  container relations and diagnostic roles in the catalog, a
  `conditions` view, `trap` clauses inside `catch`, and public
  construction, `derive`, notes and `split`. Its open decisions E1-E15
  need answers before phase 1 starts. It replaces D14.
- Make structured errors easy for extensions and libraries, then convert
  the remaining plain-string error sites
  ([remaining work](perl-core-structured-errors.md)).
- Translation update by Codex once the new iterator messages have settled:
  fill in what is missing in every pack.
- Translations: the [language queue](diagnostic-language-queue.md) and the
  [translation review proposal](diagnostic-translation-review.md).

## Bundled modules and libraries

- Apply the "Modified for XPerl" convention to every bundled module XPerl
  has modified: `$XPERL_VERSION`, a MODIFIED FOR XPERL POD section, a
  Maintainers link to the ports patch set, and a porting test that enforces
  them. JSON::PP and Cpanel::JSON::XS already follow it.
- Protobuf ([checklist](serialization-integration.md)). Sereal,
  Sereal::Encoder and Sereal::Decoder 7.012 are bundled without changes.
  The Sereal session owns Sereal commits; we send it findings and proposed diffs.
- XGraph: the duplicate-edge warning
  ([remaining phases](xgraph.md)).
- XStats: per-object numeric formats; the cost of wider-NV
  limb storage; adversarial tests on other NV formats and 32-bit builds,
  sanitizer and leak runs, and XBench measurements of resampling, merge
  and order statistics.
- RNG fast path: set a timing target on a quiet pinned host and measure
  `rand()` through `${^RNG}` against it; run the NV-format, RC-stack,
  32-bit and LSan matrix; decide whether bundled providers reseed after
  fork or thread creation.
- dispatch/on: the [open and deferred items](dispatch_on_todo.md).
- Convert `perlbug` to create issues in XPerl's own GitHub repository
  (`demerphq/xperl`). It still mails Perl5's mailing list by default and
  points people at Perl5's tracker. Issues must be turned on in the
  repository first, as they are off at present.

## Waiting on Yves

- Whether to support static linking of libuv.
- The decisions M1 to M17 in the [MOP plan](mop-plan.md#open-decisions),
  and a review of it by Stevan.
- Moo and Type::Tiny are not being bundled for now (decided 2026-12-10).
  For Protobuf the parked prep work recommends plain Perl upstream instead
  ([checklist](serialization-integration.md)). Log::Any stays out.

## After the wrap-up

- Blead ports and anything that involves p5p.
- Event-loop adapters, bundled in XPerl's own tree, so CPAN async code
  runs on XPerl's driver instead of beside it. Inside a task, an adapter's
  blocking wait (`$cv->recv`, `$future->get`) awaits on behalf of its
  task, as Coro::AnyEvent does for Coro threads, so other tasks keep
  running. A first version can implement callback watchers as small tasks
  without core changes; busy programs would later want native callback
  watchers and a public run-one-turn entry. Order:
  `Future::IO::Impl::XPerl` (smallest), then `IO::Async::Loop::XPerl`
  (documented loop interface, Future-based), then `AnyEvent::Impl::XPerl`
  only if AnyEvent users appear. Demand is unproven. Proposed 2026-12-05,
  after the production work.
- Fork substrate ([design and phases](fork-substrate.md)). On main since
  2026-12-08: core fork hooks, child records with a lazily fired exit
  hook, process objects from wait and waitpid, Perl_die_and_exit,
  `fork_sub` (with `result => 1` returning the body's values through
  Sereal), `wait_for_children`, and awaiting a forked child from async
  code with `XPerl::Async::IO::Process->wait`, all tested on Windows
  pseudo-fork too (see perlfork). Left: a child forked inside a run that
  has used native I/O cannot keep using that run and fails with
  `ERROR_ASYNC_LIBUV_FORKED` (documented in XPerl::Task); a child hook
  can later give it a working scheduler.
