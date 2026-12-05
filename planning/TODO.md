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
3. `:encoding(...)` layers: make Encode and PerlIO::encoding safe for
   partial, nonblocking IO where possible. Change XPerl's bundled copies;
   upstream can wait.
4. Files: accept a descriptor already open on a regular file, such as
   STDIN redirected from a file, by taking a duplicate with its own
   position. Require the original handle's buffers to be empty. Duplicating
   an async file returns an ordinary synchronous handle; async-to-async
   duplication and cloning into another thread stay rejected.
5. Async DBI is deferred. Follow up on the async-friendly DBI patches in
   flight (from CJ Collier, to be confirmed) before reviving the
   [design](async-database-drivers.md).
6. Production gates that remain open are listed in the
   [production plan](async-production-plan.md); the libuv ones in
   [libuv-backend.md](libuv-backend.md).
7. `owned_by`: group handles are not owner-aware, and shared references
   settle only while the driver idles. Settle a bounded amount on every
   turn too, so a driver that is never idle still frees released tasks.
8. Layer qualification: audit `:stdio`, `:via`, scalar handles, pending
   layers and stateful encodings (decoder finalization at EOF, expansion
   limits, duplication mid-transform) before claiming nonblocking support
   for them. Then trial PerlIO::utf8_strict, PerlIO::gzip,
   PerlIO::via::gzip, IO::Async, AnyEvent and IO::Socket::SSL on an
   installed XPerl. The native PerlIO contract allows one descriptor with a
   read/write mask; several descriptors or an external completion source
   need an extended contract.
9. ASan: `threads/t/libc.t` localtime stress failed under the threaded
   ASan build. Check that build's `HAS_LOCALTIME_R` first; a misconfigured
   build showed the same failure.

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

## After the wrap-up

- Blead ports and anything that involves p5p.
