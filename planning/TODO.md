# Master TODO list

The single list of open XPerl work. Keep each item short and link to the
note that holds its details. Remove items when they land; git history
records completed work. Ideas without a plan go in [IDEAS.md](IDEAS.md).

## Async wrap-up

Goal: async support better in every way than Perl 5 plus any event
framework. Fix traps in the runtime rather than documenting them.

1. Task overhead. Judge speed on an unthreaded `-O3` build. At dba1d5f860
   (2026-12-03), compared with c030106845: awaiting an async sub that
   returns at once costs 11.5 µs (was 23), `delay(0)` 5.5 µs (21), a read
   with data waiting 15 µs (41), a write with room 19 µs (49), and a pipe
   round trip between two tasks 171 µs (470). The scheduler core and the
   pipe and socket read and write steps are in C, and each I/O operation is
   one task. What remains is Perl: parking and readiness delivery
   (`_enqueue_pp`, the libuv facade's watch, wait and release,
   `_deliver_io_slice`, `_io_rearm`) and the request side (`_read_request`,
   `_state`, `_check_layers`). Each park also dups the descriptor and adds
   and removes an epoll registration. Files and TLS still run as async subs.
   These figures predate the timer heap and the call-overhead work;
   re-measure before choosing the next step.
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
9. Move disk, DNS and async file I/O onto libuv's thread pool, decided
   2026-12-05. Today each interpreter has one disk thread, shared by Disk
   requests and async opens, one DNS thread, and a thread per open async
   file, so a slow call holds up everything queued behind it. The pool runs
   several jobs at once, works on Windows, and needs no thread per file. The
   [plan](libuv-threadpool.md) covers the conditions: per-interpreter limits
   and fair admission, a shutdown that never waits for a stuck syscall, and
   a new transport for async files.

## Generators and tasks

- Support or keep rejecting, across suspension: aggregate element locals,
  `local %SIG`, `*SIG` and `%ENV`, tied, `@ISA` and stash aggregates,
  `delete local`, and owner-side glob or topic saves that overlap the error
  roots. Remove the discard fallback afterwards.
- When an iterator dies inside `iter()`, mark it failed and rethrow the
  exception unchanged, as generators already do. Errors from the loop body
  or the stop-value comparison must not mark it, and a plain callable has no
  state to mark. `perliterator`, `perlgenerator`, `iterator.pm` and
  `perldelta` now say that dying leaves the state alone.
- Add `step`, `items` and `result` to the iterator class, and an `ITER` that
  returns the object itself. State must be out of band: nothing may infer the
  end from the values. `$it->step(@args)` takes one step and gives only
  whether there was one, `$it->items` (name proposed) gives everything that
  step produced, and `$it->result` gives a generator's `return` value. Values
  beyond what the caller takes are dropped. Still to settle: what `step` does
  about items an `iter()` left waiting.

- Fix what the 2026-12-10 review of the merged generator and iterator work
  found: collecting from `iter()` cannot wait in a task; a plain callable in
  a task can leave the loop it feeds; `iterator->new` works once per sub;
  `yield_from($g) + 1` misparses; freeing a very deep generator chain
  overflows the C stack; a cancelled task never destroys its locals. Then
  bring the documentation up to date, starting `perliterator` with
  definitions of iterable, iterator, generator and plain callable.
- A hand-written iterator ends as a generator does: the call which sets
  `COMPLETED` gives no item, and what it returns is the result.

## Calls

- Call overhead: twelve commits landed on 2026-12-06 (`f6c1c17eaf` to
  `558ceb761f`), about 14% fewer instructions per call on ordinary and RC
  builds. Measurements, design questions and next steps are in
  [call-overhead.md](call-overhead.md). Left: a per-call-site method cache,
  the biggest contained win for OO code, and eliding `@_` for subs that
  never use it, both waiting on Yves as design questions, and a
  wall-clock comparison on an idle machine.

## Exceptions and diagnostics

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
