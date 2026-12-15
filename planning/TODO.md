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
- Decide the E-series in the exception model proposal on
  `xperl/exception-proposal`. D14, the `Diagnostic('CODE')` dispatch
  predicate, was withdrawn in its favour: matching caught errors by
  diagnostic belongs in a selective `trap` clause inside `catch`.

## Core bugs

- `dist/threads-shared/t/stress.t` segfaults when thread creation runs
  out of address space. Under the agents' 1.5 GiB `ulimit -v` it starts
  20 of its 50 threads and then crashes, at `ee78a338af` and later. It
  passes with 4 GiB. Running out of memory there should give an error,
  not a crash. Check whether blead behaves the same.
- `locale.c` `S_bool_setlocale_2008_i` switches the thread to the C
  locale object, then throws a catchable panic if `duplocale()` fails
  without restoring the entry locale. The thread stays in C while
  `PL_cur_locale_obj` still names the entry object, so the program goes on
  with the two out of step. A failed `newlocale()` takes the
  `must_restore_state` path, and this one should too, or duplicate before
  the switch. Blead has the same code. Testing it needs a way to make
  `duplocale()` fail. `Blead-port: suitable`.
- `B::Deparse` drops named parameters when signatures are not in its
  ambient pragmas. The plain-perl fallback in `deparse_multiparam` checks
  only the positional count and never declares the named variables, so
  `sub (:$key) { $key }` deparses to code that rejects valid calls.
  Blead has the same fallback. `Blead-port: suitable`.
- `dispatch_pattern_aux.always_matches` (`op.h`) is read in `pp_ctl.c`
  but never set, so the identity-pattern fast path it promises does not
  exist. Remove it, or set it where `S_multisub_shadowing_clause` already
  works out the same fact.

## Exceptions and diagnostics

- Two `NOTE_*` codes have the wrong catalog severity.
  `NOTE_OMISSION_NAMED_PARAMETER_DIAGNOSTICS` is `FATAL_ERROR`, and a
  name check in `Perl_diag_reclassify_last` rewrites it to `NOTE` at run
  time. `NOTE_HINT_STACK_UNWIND_DEFERRED` is `WARNING`. Move both to the
  `NOTE` section, drop the run-time override and regenerate. Add a check
  that every `NOTE_*` code and every `Note::*` class has severity `NOTE`.
- `die $exception` appends a rethrow context to the object itself, so
  every other awaiter of the same failed task sees the extra root.
  That breaks the rule that one operation must not change an exception
  another has observed. The fix is copy on rethrow (E6), planned as
  `xperl/exception-copy` in the exception proposal.
- Check whether `INVALID_PACKAGE_CODE_SUFFIX` (`perl.c`) should carry the
  `ERROR_` prefix like every other error code.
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
