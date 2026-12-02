# Nonblocking PerlIO

Work branch: `xperl/nbio`, based on `xperl/main` at `154adb44de`.
The separate worktree is `../nbio`; the main `../xperl` checkout is free
for other work.

## Closeout status

The experimental interface now includes character and record IO, formatted
output, EOF probes, layer changes and graceful close through
`XPerl::Async::IO`. Worker-backed regular files add open/sysopen and guarded
seek/tell while retaining the ordinary buffering and encoding layers.
`planning/async-io-parity.md` and `planning/async-file-transport.md` record the
integration checks and limits. The original runtime changes are separated into:

- `fe1dbba9b6`: generic PerlIO retry safety and the native operation contract.
  This commit is marked suitable for a separate Perl5 port; it has not been
  validated on a Perl5 checkout.
- `db558607da`: the XPerl task adapter, framing/queue integration and raw
  transport takeover checks.

The generic guarded position API is `0dd8b96ed3`, clone-failure handling is
`5cd186916d`, and the layered file adapter is `7fe1042b0b`. These extend the
earlier results recorded below. A fresh complete checkpoint of the file
integration is recorded in the parity plan. Earlier complete-harness
failures remain recorded and are not represented as passing runs.

Additional layer and codec audits and validation on other platforms remain
follow-up work. Unknown stacks do not inherit nonblocking eligibility.
`planning/cpan-perlio-layer-report.md` records representative CPAN layers
and a proposed compatibility matrix. It does not claim module installation
or third-party compatibility testing.

## Experimental native interface

The sections below record the implementation and validation stages. Later
sections extend the initial byte-only task adapter with character IO,
records and worker-backed files. The current public contract is documented
in `XPerl::Async::IO` and summarized in `planning/async-io-parity.md`.

The scheduler stays outside PerlIO. Experimental C entry points now query
stack capabilities and attempt bounded reads, writes, and flushes. Their
results distinguish progress, waiting, EOF, completion, unsupported stacks,
and permanent errors. A wait reports the descriptor and actual event mask;
the adapter does not infer a direction from errno. Partial progress remains
visible when an attempt also reports a permanent error.

Layer classes opt in through an interpreter-owned registration keyed by
their method-table address. The existing method-table layout is unchanged.
Clones inherit independent registrations. Unknown layers remain unsupported,
even if they copy a supported table or inherit its buffering helpers.

The initial supported stacks use nonblocking Unix pipes or stream sockets,
ordinary byte buffers, CRLF translation, and qualified native UTF-8 codecs.
Qualification checks the effective codec methods against references retained
by that interpreter. Ordinary unix regular-file stacks, datagrams, blocking
descriptors, unqualified codecs, and other layers are rejected before
attempting IO. Worker-backed files use a separately registered transport.

Run the prototype from the built worktree:

```sh
./perl -Ilib planning/probes/perlio-nbio.pl
./perl -Ilib planning/probes/perlio-nbio.pl --async
```

It drives both ends of a nonblocking pipe through UTF-8 encoding layers.
It attempts layered operations before waiting, tracks accepted input by
byte offset, retries flushes, and closes the writer only after flushing.
The returned input must match the original text's internal UTF-8 bytes.
This is a restricted Unix pipe experiment, not a general async stream API.

The `--async` mode connects thin XS bindings for this C API to XPerl's existing
readiness tasks. A timer completes while an empty layered read is pending.
The sender and receiver then suspend and resume independently under input
and output backpressure. Their private readiness waits are cancelled if
the owning operation unwinds. The default driver pumps both endpoints
itself and uses `select` only when neither endpoint makes progress.

## Audit findings

The common Perl5 ancestor is `80a7e7220d9dcbd84cc4fe27a0a2868e6627f09c`.
The buffering and encoding defects below are present there. Changes to
those paths can be separated from future scheduler integration.

| Area | Finding | First implementation |
| --- | --- | --- |
| `:unix` | Recognizes `EAGAIN`, but not a distinct `EWOULDBLOCK` | Treat both as temporary |
| `PerlIOBuf_fill` | Sets a persistent error after would-block | Preserve retryability |
| `PerlIOBuf_flush` | Discards unwritten bytes after a failed downstream write | Retain only the unaccepted suffix |
| `PerlIOBuf_write` | Returns failure after accepting input into its buffer | Return the accepted input count |
| `PerlIOBuf_flush` | Spins when a downstream write returns zero without an error | Report `EIO` and retain pending data |
| Encoding input | Marks would-block as an error; line-based decoders can treat it as end of input | Return before decoding or finalizing on would-block |
| Encoding output | Discards a short or failed write's encoded result | Own pending encoded bytes and their accepted offset |
| Buffered input | Descriptor readiness does not include read-ahead | Attempt the operation before waiting |

The encoder's pending output is distinct from its input buffer. Encoding
may consume an input prefix while retaining an incomplete character.
A downstream retry must send the saved encoded suffix, without encoding
the consumed input again. Both queues remain bounded by the layer's
existing buffer and the output of one encoding call, subject to the
encoding implementation's own expansion and line-buffering behavior.

The native operations deliberately use byte strings. With an encoding layer
those are PerlIO's internal UTF-8 representation, not the descriptor's
external encoding. A future character interface must settle character
counts and offsets independently of these native byte counts.

A UTF-16LE round trip preserves data but emits partial-character warnings
when a decoder input buffer ends inside a UTF-16 character, including a
split code unit or surrogate pair. Encode::Unicode's
trailing-partial-unit path warns without checking `STOP_AT_PARTIAL`.
That CPAN-owned decoder needs an upstream fix before advertising general
nonblocking UTF-16 input support. The output regression independently
checks UTF-8 input transcoded to UTF-16LE under backpressure.

## Follow-up work

The implementation does not establish that arbitrary layers support
nonblocking operation. `XPerl::Async::IO` uses the capability checks for layered
reads, writes and flushes. Its raw operations and TLS takeover retain the
byte-layer checks and reject pending PerlIO data rather than bypassing it.

The native contract currently represents one descriptor with a read/write
event mask. The shared duplex-stream regression demonstrates a read waiting
for output progress. Multiple descriptors and external completion sources
would require an extended contract. `XPerl::Async::IO` provides character
operations on text handles. Its explicit byte operations expose the native
byte contract, including internal UTF-8 bytes for encoding stacks.

Audit `:stdio`, `:via`, scalar handles, pending layers, custom
encoders, and stateful encodings before advertising support. Test decoder
finalization at EOF, expansion limits, cancellation, failure after partial
progress, and duplication before expanding support. Current regressions
cover UTF-8 EOF fallback, interpreter cloning, recursive attempts, codec
exceptions, warning handlers closing streams, and callbacks changing the
descriptor to blocking mode. User callbacks still execute synchronously.
The native ownership guard retains layer allocations through callback
unwinding, and Unix IO rechecks nonblocking mode before each syscall.
Duplication keeps the existing fresh-buffer behavior: pending encoded output
and partial decoder input remain with the original stream. Drain output and
avoid duplicating an incomplete input prefix; cloning registrations does not
make an in-flight transform transferable.

Ordinary close flushes and then closes even when flushing fails. The finish
and graceful-close extension below separates resumable finalization and
draining from the ordinary descriptor close. Socket shutdown is separate.

## Validation

The new pipe regressions fail on the base interpreter, including persistent
error flags, lost output, and unreported accepted input. The deterministic
sink fixture exercises a successful prefix followed by would-block, a
permanent error, or a zero-progress downstream write.

Validation on 2026-12-01 uses base revision
`154adb44de9908d84f9f888789dbe769e2a170cd` plus this patch series,
on Linux x86_64 with GCC, `DEBUGGING`, and `-O2 -g`, without ithreads or
multiplicity. The worktree was configured and built from clean products.
`PerlIO::encoding` is now version 0.33.

The focused command is:

```sh
TEST_JOBS=8 make -j8 test_harness TEST_FILES='io/*.t ../ext/PerlIO-encoding/t/*.t ../ext/PerlIO-via/t/*.t ../ext/XS-APItest/t/perlio_nbio.t ../ext/XS-APItest/t/perlio_nonblocking.t op/async_io*.t'
```

That I/O scope passes. The standalone driver and its `--async` mode each
preserve 1,179,648 internal UTF-8 bytes. The async run suspends readers and
writers independently and verifies that a timer runs while a layered read
is pending. The native regression passes with `PERL_DESTRUCT_LEVEL=2` too.
This is not a sanitizer or threaded validation result.

The native API update passes the expanded IO scope above: 58 files and
19,821 tests on the same nonthreaded DEBUGGING configuration. Both drivers
use the explicit native wait results and preserve the same payload. The
native API regression also passes with `PERL_DESTRUCT_LEVEL=2`.

A separate clean build in `../tmp/nbio-threads-debug` uses the same base
and patch with `DEBUGGING`, `-O2 -g`, and `-Dusethreads` (including
multiplicity). On 2026-12-01 its focused encoding, via, native API,
nonblocking, PerlIO, and signal IO scope passes: 10 files and 193 tests.
That includes independent capability-registration replacement in a clone
and native UTF-8 decoding using cloned qualification references. This is
subsystem validation, not a complete threaded harness or sanitizer result.

A complete harness run finished with failures in `porting/utils.t`,
`porting/cmp_version.t`, `porting/readme.t`, and `op/defer.t`. The version
check ran before the encoding version bump. The utility checks report a
missing optional database driver and a missing index entry for the existing
database probe. The defer test reports a context-stack assertion outside
the paths changed here. Those failures do not establish an I/O failure,
and the complete harness is not claimed to pass. Further utility checks
were stopped to keep this work focused on PerlIO.

Independent review covered partial-progress accounting, queue ownership,
signal-driven close, recursive draining, and propagation of permanent
downstream flush errors. The resulting regressions include stacked byte
buffers, a controlled encoded prefix ending inside a UTF-16 code unit,
recursive flush attempts, and encoded output closed by a signal handler.

## Task adapter integration

`XPerl::Async::IO` 0.02 now uses private native bindings in `XPerl::Async::IO::Worker`
for supported Unix stream operations. No worker thread is started for these
calls. Native results supply the actual readiness mask. Buffered input is
attempted before waiting; successful writes drain pending output. The new
`flush` task resumes output retained after timeout or cancellation. Error
progress counts include accepted input retained in layer buffers. Reads
deliver consumed data before surfacing a retained permanent stream error.

The byte contract is unchanged: encoding stacks accept and return internal
UTF-8 byte strings, not Perl character strings. BufferedReader and
QueuedWriter use the same path. Their application buffers are separate from
storage owned by the underlying PerlIO layers. Unknown stacks remain
unsupported. Legacy builds without the native adapter keep the previous
raw byte transport.

Shared duplex buffers with unread input or an incomplete decoder prefix
withhold write capability. Switching such a buffer to output previously
overwrote input on unseekable transports. The native write helper rejects
the switch defensively. Raw transport takeover rejects retained input or
output, including a TLS task created before a later plaintext read. TLS
rechecks at task execution and native adoption. Explicit close uses SIGPIPE
protection; implicit destruction follows ordinary synchronous PerlIO rules.

The generic retry and capability changes remain separable from the
XPerl-specific task adapter and its diagnostics.

Validation on 2026-12-01 uses the same base plus this patch series in
both DEBUGGING configurations described above. The expanded scope is:

```sh
TEST_JOBS=8 make -j8 test_harness TEST_FILES='op/async*.t io/*.t ../ext/PerlIO-encoding/t/*.t ../ext/PerlIO-via/t/*.t ../ext/XS-APItest/t/perlio_nbio.t ../ext/XS-APItest/t/perlio_nonblocking.t'
```

This passes 106 files with 23,062 tests without threads and 23,083 tests
with threads and multiplicity. Coverage includes UTF-8 backpressure,
buffered read-ahead, retained output after timeout and cancellation,
partial read errors, continuously writable stream fairness, duplex
direction switches, TLS takeover timing, framing and queued adapters,
and the existing TLS, UDP, disk, DNS and event-backend tests. No complete
core/Porting or sanitizer pass is claimed for this integration step.

## Lifecycle stress driver

`planning/probes/perlio-nbio-stress.pl` selects randomized operations using
a numeric seed. OS readiness and scheduling can still vary. It varies native
byte chunks over pipes and socket pairs,
with raw or UTF-8 layers. Each case probes read timeout and cancellation,
then exercises output backpressure, write timeout, cancellation, short writes,
flush recovery and EOF. Selected raw cases explicitly close a blocked writer
and permit its buffered suffix to be discarded.

The oracle observes native accepted-input counts through the private binding
without changing its results. This lets the test resume the exact suffix
after cancellation; the public cancellation API does not expose that offset.
Completed streams must equal the entire accepted input, including a known
prefill. Abandoned streams must retain that prefill and be exact prefixes
of the accepted input. Closing the writer may discard its buffered suffix,
but cannot discard bytes already accepted by the kernel.
The driver checks readiness cleanup and prints its seed, case and recent
operations on failure. Byte totals received include the prefill.

Run it from a built tree:

```sh
./perl -Ilib planning/probes/perlio-nbio-stress.pl 1 2000
./perl -Ilib planning/probes/perlio-nbio-stress.pl 3735928559 2000
PERL_DESTRUCT_LEVEL=2 ./perl -Ilib planning/probes/perlio-nbio-stress.pl 42 3000
```

On 2026-12-01 the first two runs pass in the nonthreaded DEBUGGING build.
The final run passes in the threaded DEBUGGING build with full destruction
checks. These runs exercise stream integrity and lifecycle transitions;
they do not establish application-protocol recovery after cancellation.

The documentation audit updated `perlasync`, the module manuals and the
native result contract. It distinguishes top-layer progress from lower-layer
work, currently encodable output from unfinished character prefixes, timeout
recovery from unknown cancellation offsets, and native SIGPIPE protection
from the raw socket path. Targeted POD syntax checks pass.

## Sanitizer checkpoint

The isolated `../tmp/nbio-asan-debug` build uses the same base and patch,
GCC AddressSanitizer, `DEBUGGING`, ithreads/multiplicity, system malloc and
`-g -O1`. Configure and compilation used `ASAN_OPTIONS=detect_leaks=0`,
`-Accflags=-fsanitize=address` and `-Aldflags=-fsanitize=address`.
The build is retained for follow-up runs.

On 2026-12-01, with `PERL_DESTRUCT_LEVEL=2` and
`ASAN_OPTIONS=detect_leaks=0:abort_on_error=1`, the focused native API,
nonblocking, encoding, PerlIO, signal IO, layered task IO, framed reader,
queued writer and fairness scope passes: 13 files and 431 tests.
The stress driver also passes seed `314159265` with 1,000 cases under
the same settings. No AddressSanitizer report was emitted.

Separate LeakSanitizer runs use
`ASAN_OPTIONS=detect_leaks=1:abort_on_error=1` and
`PERL_DESTRUCT_LEVEL=2` from an ordinary tmux shell. The instrumented
interpreter reports `TracerPid: 0`. A minimal interpreter baseline,
`ext/XS-APItest/t/perlio_nbio.t` (including callback close, exceptions and
cloning), and stress seed `271828182` with 500 cases all exit successfully
without sanitizer reports. These are focused results, not a complete
sanitized harness or evidence of portability beyond this Linux build.

## Resumable finish and graceful close

`PerlIO_nbio_finish` adds explicit output finalization through the
`PERLIO_NBIO_FINISH` capability. It finishes layers from the top down,
preserves final output across waits, and skips completed layers on retry.
The function table is unchanged. Once a layer starts finishing, native
writes cannot append input, including after a cancelled or timed-out wait.

UTF-8 encoders apply the configured final-input fallback instead of
retaining incomplete internal input indefinitely. A rejecting policy fails
finish and leaves the descriptor open. The same source-consumption fix
handles zero fallback at input EOF. Explicit abandonment after failed
finish closes the descriptor and reports discarded partial input as an
error instead of raising the old partial-character close exception.

`XPerl::Async::IO` 0.03 adds `finish` (writer ownership, descriptor remains open)
and `close` (both directions owned, finish then close). Cancellation
or timeout while waiting leaves the descriptor open for another finish or
graceful close. Finalization is irreversible. The final descriptor close is
ordinary synchronous close, with its platform and socket-linger behavior.
No kernel shutdown is performed by finish. `PerlIO::encoding` is 0.34.

On 2026-12-01 the expanded async/IO scope passes with the new finish tests:
107 files and 23,137 tests without threads, and 23,158 with threads and
multiplicity. The focused AddressSanitizer scope passes 11 files and 364
tests with full destruction checks. LeakSanitizer runs of the native API
and task finish tests exit cleanly from an untraced tmux shell, including
callback close, thrown references, retries and final-input policy failures.

The stress driver now closes completed streams through `close`.
Seed `123456789` passes 2,000 cases in the normal debug build. Seed
`987654321` passes 1,000 cases with AddressSanitizer, leak detection and
`PERL_DESTRUCT_LEVEL=2`. Targeted POD and generated API assertion checks
pass. No full sanitized harness or additional platform validation is claimed.

## Final descriptor-close audit

On 2026-12-02 a loopback TCP probe reproduced a blocking final close despite
`O_NONBLOCK`: with small socket buffers and `SO_LINGER` enabled for one
second, close took 1.050 seconds after accepting 12,288 bytes while the peer
did not read. This agrees with the configured network wait described by
the Linux [socket manual](https://man7.org/linux/man-pages/man7/socket.7.html).

`XPerl::Async::IO` and its private native binding are now 0.04. `close` checks
native socket linger policy before starting finalization and again after
finish, before closing. An enabled nonzero interval produces the existing
unsupported-operation diagnostic and leaves the descriptor open. It does
not rewrite socket options. Early rejection preserves writable output;
late rejection preserves the irreversible finished state. The caller can
disable linger and request close again. Zero-time linger retains its
platform abort semantics. Descriptor aliases must not change policy while
close is pending.

The production query uses the native C `struct linger`, including its
platform field layout, and reports inspection errors rather than assuming
close is safe. Pipes need no socket-policy query. Ordinary synchronous
close retains the caller's configured policy.

The expanded async/IO scope passes on the nonthreaded debug build:
107 files and 23,159 tests. Threaded IO/TLS coverage passes 14 files and
840 tests. The focused AddressSanitizer scope passes the finish and layered
IO tests. The finish tests and stress seed `246813579` with 500 cases pass
with leak detection and `PERL_DESTRUCT_LEVEL=2`. Coverage includes deferred
task execution, policy changed by a codec warning callback, late retry
without repeated output, zero-time policy preservation and pipe close.

## CRLF layer audit, 2026-12-02

The native interface now qualifies the exact built-in `:crlf` layer on
nonblocking Unix pipes and stream sockets. It supports byte translation
and translation below a qualified encoding, for example
`:crlf:encoding(UTF-8)`. A CRLF layer with the UTF-8 flag is unsupported.
The XPerl adapter and private binding are now version 0.05.

Generic CRLF changes are committed as `2dd795084a`, separately from the
XPerl adapter integration, and marked suitable for a separate Perl5 port.

CRLF output checks every flush result. It buffers an entire expanded
newline before accepting that input byte, so a downstream write stopping
between CR and LF retains the LF without repeating CR on retry. Counts
refer to input bytes before expansion. Input retains a trailing CR across
would-block, timeout and cancellation, and resolves it against the next
byte or EOF. Refill keeps the allocation pointer fixed across downstream
calls, allowing a signal handler to close the stream safely. A successful
refill exposes data to upper buffers instead of presenting a pending CR
as false EOF.

The shared duplex restriction applies to CRLF read-ahead: native writes
and finish are unavailable until retained input is consumed. Finish and
graceful close use the existing resumable output contract. Raw transport
takeover continues to reject active translation and retained input/output.

Validation uses the existing GCC debug configurations based on `3cf8e0937f`
with these changes applied. The nonthreaded async, IO and PerlIO scope passes
134 files and 39,868 tests. The threaded native/IO/TLS scope passes 20 files
and 18,306 tests. Focused ASan coverage passes, including CRLF through-IO,
signal-handler close, native operations, async layers and finish. The final
duplex and output-flush checks pass in nonthreaded and threaded builds.
Native and signal-close tests pass with leak detection enabled and
`PERL_DESTRUCT_LEVEL=2` in an untraced tmux shell.

The stress probe now combines raw or UTF-8 layers with CRLF translation.
Payloads contain bare CR and CRLF, and random read/write boundaries can
split either. Normal seed `314159265` and ASan/LSan seed `271828182` each
pass 1,000 cases, including timeout/cancellation recovery, pipes,
socketpairs and graceful completion. Explicit abort checks retain their
raw byte scope because a truncated external CRLF need not decode to a
prefix of accepted input. POD and whitespace checks pass. These are
subsystem results, not a complete-core or cross-platform validation claim.

A separate leak check of the full async layer test reports 576 bytes in
Net::SSLeay/OpenSSL DH-parameter allocations. The unchanged test from
`3cf8e0937f` reproduces the same report in this build. Native CRLF tests,
signal-handler close and the stress probe pass their leak checks. The TLS
fixture report is recorded separately rather than treated as a CRLF leak
or repaired as part of this layer audit.

## Migration guidance and ecosystem follow-up

`pod/perliol.pod` now contains a migration sequence and an instance-query
example for an audited byte-buffer subclass. It covers feature guards,
registration, callback lifetime, retry/final-input behavior and required
behavioral evidence. The example query compiles against nonthreaded and
threaded headers from this series.

The sibling installer ships `XPerl::Installer::Migration`, including an
async pipe example using `:crlf:encoding(UTF-8)`. The example runs against
this worktree and compares the complete Unicode round trip after output
backpressure. The guide defines staged audits for independent XS layers,
compression trailers, the Perl-level via bridge, event-loop consumers,
TLS/native-library lifetime, codecs and additional platforms.

Every installer repair request retains the guide outside the CPAN source
with a SHA-256 digest. Built-in and custom agents receive it without needing
a distribution-specific registry recipe. Agents must check the actual
installed interpreter's APIs and preserve existing synchronous interfaces.
Installing successfully does not establish native async eligibility, and
optional async feature adoption is a separate task from repairing a build.

Initial external candidates are `PerlIO::utf8_strict`, `PerlIO::gzip` and
`PerlIO::via::gzip`; consumer controls are `IO::Async` and `AnyEvent`, with
`IO::Socket::SSL` and `Net::SSLeay` for TLS boundaries. These are an audit
queue, not an allowlist. No third-party module trials are claimed by the
installer's synthetic `E/EX/EXAMPLE` protocol tests. Use an installed XPerl
containing the intended core changes and an isolated module prefix for
those trials, then record exact archives, build identities, changes and
behavioral coverage before expanding native support.
