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
   `_deliver_io_slice`, `_io_rearm`) and the request side
   (`_read_request`, `_state`, `_check_layers`). Each park also dups the
   descriptor and adds and removes an epoll registration. Files and TLS
   still run as async subs.
2. Windows becomes a native production platform: port the libuv backend
   and pass Gate B on Windows (sockets, CRT descriptors, pipe handles,
   write progress). Static libuv linking is still undecided.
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
   rejected: stdio buffering hides readiness and `:via` runs Perl callbacks
   that do synchronous IO. Scalar handles complete at once. The `pending`
   layer, pushed-back input on a stack without a buffer, has no
   nonblocking query, so such a handle is refused until the input is read.
   Encodings finalize at EOF (UTF-8 by fallback, the others by EILSEQ),
   and their output is bounded by their input. A synchronous dup shares
   the codec object, so a byte order read from a BOM carries over.
   CPAN trials on an installed XPerl at dd68fa4294 (2026-12-05): the
   own tests of PerlIO::utf8_strict 0.010, PerlIO::gzip 0.20,
   PerlIO::via::gzip 0.03, AnyEvent 7.17, Net::SSLeay and
   IO::Socket::SSL 2.099 pass. IO::Async 0.805 needs its registered
   `xperl-exception-worker` patch (its worker checks `ref $@`) and then
   passes. All three layers work on ordinary handles and are refused by
   async IO; `:gzip` reads its header while pushed and now gets the same
   clear refusal. Still to do: qualify `:utf8_strict` for nonblocking IO
   like `:encoding`, and try XPerl tasks alongside an AnyEvent or
   IO::Async loop in one program. The native PerlIO contract allows one
   descriptor with a read/write mask; several descriptors or an external
   completion source need an extended contract.

## Generators and tasks

- Decide whether `$,`, `$\`, `$;`, `$|`, locale and regex state belong to
  each execution, then implement and document the answer. perlgenerator
  covers only `$/`, the selected handle and hints.
- Support or keep rejecting, across suspension: aggregate element locals,
  `local %SIG`, `*SIG` and `%ENV`, tied, `@ISA` and stash aggregates,
  `delete local`, and owner-side glob or topic saves that overlap the error
  roots. Remove the discard fallback afterwards.
- Validate `ss_dup` of the reversible-local save records under
  `CLONEf_COPY_STACKS`; ordinary thread tests do not exercise it.
- Yield finds owner records by a linear search per live frame, quadratic
  in distinct CVs. Measure before changing it.

## Core data structures

- A good heap (priority queue) in core. Decided 2026-12-05: an object
  interface, implemented in C, with insert, peek and pop and removal or
  rekeying through the handle insert returns; numeric and string keys in
  either order, and an optional comparator. Also bundle Yves's
  Algorithm::Heapify::XS (0.08) for heaps kept in ordinary arrays, and
  share one C sift implementation between the two where practical. The
  scheduler's timers are the first user: they live in a hash that is
  scanned, and on a threaded DEBUGGING build at 0a150203bb a pending-timer
  count of 100,000 slowed a two-task pipe ping-pong from 45 to 386 µs per
  round trip and a `delay(0)` loop from 26 to 296 µs. Design draft:
  [heap.md](heap.md).

## Calls

- Re-measure call overhead (the 2026-09 profile predates async), then try
  fusing classical `my (...) = @_`, binding signature parameters straight
  from the argument stack, a cheaper leaf-call frame, and method-cache
  lookup on its own. The cases are in `t/perf/benchmarks`.

## Exceptions and diagnostics

- Make structured errors easy for extensions and libraries, then convert
  the remaining plain-string error sites
  ([remaining work](perl-core-structured-errors.md)).
- Speed up `regen/diag_pack.pl`, or change how and when it runs. The
  harness runs it through `regen.pl --tap` as part of `t/porting/regen.t`,
  and in the 2026-12-03 threaded DEBUGGING validation it ran for over
  three minutes.
- Translations: the [language queue](diagnostic-language-queue.md) and the
  [translation review proposal](diagnostic-translation-review.md).

## Bundled modules and libraries

- Apply the "Modified for XPerl" convention to every bundled module XPerl
  has modified: `$XPERL_VERSION`, a MODIFIED FOR XPERL POD section, a
  Maintainers link to the ports patch set, and a porting test that enforces
  them. JSON::PP and Cpanel::JSON::XS already follow it.
- Move JSON::PP users in core tooling to Cpanel::JSON::XS or XPerl::JSON.
- Sereal, then Protobuf ([checklist](serialization-integration.md)).
- XGraph: catalog diagnostics instead of `croak("XPERL.GRAPH…")`,
  generator integration, frozen-store sharing between ithreads
  ([remaining phases](xgraph.md)).
- XStats: exact scalar variance and standard deviation, consistent with
  the exact covariance; per-object numeric formats; the cost of wider-NV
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
- Whether to bundle Path::Tiny and Capture::Tiny (recommended: yes), and
  Moo and Type::Tiny. For Protobuf the parked prep work recommends plain
  Perl upstream instead ([checklist](serialization-integration.md)).
  Log::Any stays out.

## After the wrap-up

- Blead ports and anything that involves p5p.
