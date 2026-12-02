# Async IO with ordinary Perl handle semantics

The user-facing target is a counterpart to ordinary Perl IO whose main
difference is awaiting completion. Retry-safe native byte operations are
the substrate, not the completed interface. Application code should not
encode/decode manually to compensate for an encoding layer's async adapter.

## Interface contract

`read`, `write`, and `write_all` honor the effective handle text flag. Text
handles consume/produce Perl character strings and count characters; binary
handles consume/produce bytes and count bytes. Layers own incremental codec
state and expansion buffers. Reads do not return half an internal character.
Short writes expose resumable logical offsets rather than half a code point.
Progress diagnostics use the same units as their operation.

Explicit byte operations serve protocol framing and internal transport
adapters. They must be named and documented as such, rather than define the
default API's semantics. The native C operation contract retains its byte
representation. Mixing byte access into an incomplete text unit requires
an explicit contract, not silently flagging malformed UTF-8 as characters.

Cancellation or timeout releases operation ownership and readiness waits.
Unconsumed decoder input and accepted output stay with the handle's layers.
Synchronous and async operations must see the same retained PerlIO data when
ownership changes. Callers must not use a handle concurrently outside its
operation owner.

## Parity work

| Ordinary operation | Async counterpart and required work |
| --- | --- |
| `open`, `sysopen` | Preserve modes, layer specifications, permissions and error behavior. Move blocking open work behind the operation, then construct the PerlIO stack in its owning interpreter. Integrate regular files with the existing disk worker without sharing interpreter-owned objects across threads. |
| `binmode` | Implemented for qualified streams: own both directions, drain output, then apply ordinary layer changes. Retained input stays below newly pushed layers; cancellation during draining leaves the old configuration. |
| `read` | Implemented for the audited stacks: logical characters on text handles, bytes otherwise, with retained decoder state and logical length bounds. |
| `getc` | Implemented using the logical read task, with one character or byte and undef at EOF. |
| `readline`, slurp | Implemented with stream-owned record buffering, captured separators, paragraph/fixed/slurp modes, scalar EOF behavior and synchronous handoff. Buffer growth is proportional to the record; bounded framing remains a separate explicit adapter. |
| `print`, `say` | Implemented using core formatting and the logical writer. Values are an array reference followed by the optional timeout. Snapshots preserve values, overload results, separators and caller warning policy. |
| Formatted output | Add a formatted-output counterpart after deciding its argument and timeout interface. |
| `write`, `write_all` | Implemented for the audited stacks: honor string representation, character counts and partial logical progress; retain transformed suffixes across waits. |
| `flush` | Drain currently encodable output without pretending incomplete codec input is finalized. Existing operation needs text-progress integration checks. |
| `close` | Implemented as the graceful awaited operation, with `close_now` for immediate cleanup. Existing callers have been migrated. |
| `eof`, `fileno` | Implemented: awaited EOF probes retain logical input; fileno is an immediate ordinary descriptor query. |
| `seek`, `tell` | Integrate logical layer positions with regular-file worker transport. Source descriptor offsets alone are insufficient. |
| Socket operations | Preserve existing adapters and distinguish connect, accept, shutdown, TLS shutdown and descriptor close. |

## Implementation and evidence

1. Establish character IO parity with synchronous controls using native
   UTF-8 and CRLF, including Latin-1 byte scalars written to encoding handles,
   every read boundary, output backpressure, callback close, cancellation,
   timeout/resumption, and synchronous handoff through retained buffers.
2. Update framing/queue consumers to select explicit byte semantics. Replace
   the misleading caller-side Encode example and byte-only public docs.
3. Implement record-oriented input and Perl-style output against those
   semantics, then unify open/regular-file work and graceful close naming.
4. Audit additional codecs and custom layers using the migration guide and
   installer workflow. A codec that needs a whole record may accumulate it
   internally and suspend until enough input arrives. Buffering and latency
   are performance properties, not reasons to expose codec internals in
   every application. Explicit resource limits and unsupported execution
   contexts need useful structured diagnostics.
5. Validate platforms independently. Keep unsupported readiness mechanisms
   explicit until implemented, without silently bypassing layers.

Installer migration guide revision 2 describes this corrected public API
and includes a working character-string example without caller-side Encode
calls. Do not claim ordinary-IO parity from native byte tests or successful
third-party installation alone.

## Character implementation validation, 2026-12-02

Validation uses the existing GCC debug configurations based on `cfc6699136`
with this change applied. The native scalar-read bridge owns partial-unit
assembly and rollback under the native lifetime guard. Controls cover
decoded characters spanning waits, repeated positive short native reads,
invalid byte/text boundaries with explicit byte recovery, reused scalar
flags, EOF and zero-length reads. Text operation controls cover direct
Unicode/CRLF round trips, Latin-1 scalar upgrading, character bounds and
counts, timeout progress and exact suffix resumption, cancellation and
synchronous handoff through retained decoder input.

Generic PerlIO support is committed separately as `300159029a` and marked
suitable for a separate Perl5 port. It has not been validated on blead.

The nonthreaded async/IO/PerlIO run passes 135 files and 39,897 tests. The
threaded IO/TLS/queue/native scope passes 19 files and 979 tests. Focused
ASan tests pass; native scalar and text tests pass leak checks with
`PERL_DESTRUCT_LEVEL=2` outside tracing. The final zero-length/EOF addition
passes focused normal, threaded and leak checks. A codec warning handler
closing the handle during a character read passes these checks too.
The generated argument
assertion audit and POD checks pass. These are subsystem results; the
earlier complete-core failures remain recorded in the nbio work report.

The stress probe now uses normal character operations for UTF-8 streams,
including CRLF, and explicit byte operations for binary streams. Its private
oracle converts accepted native chunks to logical progress before comparing
timeout counts and resumption. Normal seed `161803398` and ASan/LSan seed
`141421356` each pass 1,000 cases. Summed progress uses each stream's logical
units and is not an external-byte throughput measurement.

The guide's full example runs against this worktree and preserves its entire
Unicode round trip. Installer guide snapshot/protocol checks pass with the
installed XPerl; they are synthetic installer tests, not external module
compatibility trials. The installed interpreter was not replaced.

## Async namespace, 2026-12-02

The public facade and adapters now use `XPerl::Async::IO`. Native Worker
and UV extensions use matching package, bootstrap and loader identities,
with source directories under `ext/XPerl-Async-IO-*`. The manifest,
ownership metadata, CI, diagnostics, probes and documentation follow these
paths. Vendored libuv contents retain their upstream checksums. Earlier
work reports use the current module spelling; their commit IDs identify
the historical implementations.

Configure enumerates the renamed extensions, and the original compiler,
flags, optimization, threading, multiplicity and allocator settings are
preserved. The native loader check confirms the new Worker and UV shared
library paths. The character-string example using `use xperl` passes under
the new namespace.

The async and native extension scopes pass on both debug builds: 66 files
and 3,845 tests without threads, and 66 files and 3,862 tests with threads.
Manifest and ownership checks pass, as do the module/tutorial POD checks.
Installer migration guide revision 3 and the repair prompt use the new
namespace; its snapshot/protocol checks pass with the installed XPerl.
These are subsystem results rather than a complete-core validation claim.

## Character and Perl-style output methods, 2026-12-02

Based on `3fb8f8968c`, the facade now supplies `getc`, `print` and `say`.
They use the existing reader/writer tasks directly, retaining their ownership,
cancellation and timeout cleanup. `getc` distinguishes the input string
`"0"` from undef at EOF and shares read-ahead with ordinary synchronous IO.

Output formatting runs against a scalar handle before the task starts.
Core output supplies stringification, separators, newlines and warnings.
Cached fixed-source formatters retain the caller's warning bitmap, including
disabled and fatal uninitialized-value warnings. Formatted output passes
through the destination's normal layer stack. Output diagnostics identify
the public operation and count its accepted formatted prefix in logical
units. A timed-out output operation leaves that prefix available to flush.

Both existing GCC debug configurations pass the async scope: 56 files and
3,616 tests without threads, and 56 files and 3,631 tests with threads.
The focused text suite passes 60 assertions, including output snapshot
mutation, overload invocation, separators, CRLF/encoding, backpressure,
logical prefix retention, warning policy, EOF and cancelled reader handoff.
The facade POD check passes. These are subsystem checks, not a new complete
core validation run.

Record reads are the next implementation step. Their unreturned prefix must
belong to PerlIO, with an incremental scan cursor. A task-local prefix would
lose data after cancellation; replaying the whole prefix after each wait
would repeatedly decode and scan it. Ordinary synchronous reads must see
the retained prefix and invalidate cached record-scanning state when they
consume it. Controls need literal, paragraph, fixed-length and slurp modes,
separator changes, read-ahead, EOF, cancellation, timeout, close callbacks,
duplex direction changes and interpreter cloning.

## Record input, 2026-12-02

Based on `5eac349bb3`, record tasks retain their unreturned prefix in an
internal PerlIO layer. Literal separators use incremental prefix matching;
paragraph and fixed-length scans retain their own cursor. Cancellation and
timeout release the task claim without moving this data out of the stream.
Ordinary reads consume the same buffer and reset its scanner. Duplication
and interpreter cloning copy unread bytes into independent layer state.
Fully consumed buffer storage is released rather than kept for the life
of the handle.

The record state is pinned across the enclosing native read attempt and its
callback cleanup. A codec callback closing the handle cannot free that state
while the record step examines the result. Downstream errors take precedence
over EOF, including an EIO/EOF combination raised during the read callback.
The generic XS::APItest fixture for that combination is separately committed
as `fe6313bdd0`; it is marked suitable for a separate Perl5 port and has not
been tested on blead.

Binary record buffers permit raw/TLS takeover after retained input is fully
consumed, while a nonempty prefix still blocks takeover. Text buffers retain
the destination stack's encoding and CRLF behavior. The separator and fixed
length are captured at request time. Completed records update the handle's
line count; timeout progress remains zero because no record was delivered.

The existing nonthreaded debug async/native scope passes, as does the
threaded debug scope (58 files and 3,720 tests). Metadata checks pass after
adding the new distribution files to Git and MANIFEST (2 files and 32,945
tests). The fresh GCC ASan debug build passes the focused record suite with
leak detection enabled and `PERL_DESTRUCT_LEVEL=2` from an untraced tmux shell.
Its focused suite passes 67 assertions; the threaded run additionally executes
the clone controls that the nonthreaded configurations skip. The facade POD
check passes. These are subsystem results rather than full-core validation.

## Graceful close name, 2026-12-02

`close` now returns the graceful finalization/close task. The method `close_now` retains the immediate cleanup
operation that
cancels pending waits. Existing cleanup callers, tutorials and probes have
been migrated explicitly. This is an intentional experimental API change;
callers using an immediate return value must select `close_now`.

The complete async scope passes on the existing debug builds: 57 files and
3,688 tests without threads, and 57 files and 3,703 tests with threads.
The focused finish/close suite passes ASan/LSan with destruction level 2,
including task-return behavior, delayed close start and physical closure. Module and tutorial POD checks pass. Socket/pipe
final descriptor close remains synchronous after the asynchronous drain,
with the existing nonzero-linger guard.

## EOF, descriptor queries and layer changes, 2026-12-02

`eof` inspects one logical unit through the stream-owned record buffer without
consuming input or advancing line counts. Empty slurp behavior now follows
ordinary IO's record-seen flag independently of cached EOF, including prior
ordinary/async record reads and EOF probes. `fileno` is an immediate query.
`binmode` owns both directions while draining output and applying the layer
specification; cancelling the drain leaves the old configuration in place.

A control that pushes an encoding above an existing record buffer exposed
zero-on-EAGAIN from the lower buffered reader. The unbuffered record callback
now returns -1 for that wait, preventing an upper buffer from mistaking it
for EOF. Callback revalidation is restricted to native guarded calls; an
ordinary unguarded callback does not inspect possibly closed layer state
on return from a codec. Stream-error/EOF controls cover each public operation
on a fresh failing handle.

Both existing debug builds pass the full async scope: 57 files and 3,719
tests without threads, and 57 files and 3,734 tests with threads. The focused
record/handle suite passes 98 assertions under ASan/LSan with destruction
level 2 in an untraced tmux shell. Native extension loading is checked before
that run; an earlier stale extension version caused a skipped run and is not
counted as validation. The facade POD check passes.

Installer migration guide revision 4 documents record/output methods and the
close naming transition, checking `close_now` availability rather than
assuming a version. Its agent/repair protocol tests pass with the installed
XPerl v5.45.5. These are synthetic installer fixtures, not third-party module
compatibility trials; the installed interpreter has not been replaced.

## Terminal readiness registration, 2026-12-02

Generic transport support is committed separately as `0bf9b0a3f9`, marked
suitable for a separate Perl5 port but not tested on blead. The exact
registered terminal table supplies a pure readiness-descriptor callback,
independent of public Fileno. Capability checks validate the descriptor, and
WAIT publication validates the actual post-operation target again. Builtin
unix qualification still checks its real descriptor; re-registration cannot
substitute a notification pipe to qualify ordinary blocking regular-file IO.

The nonthreaded async/native/API argument/export/header scope passes 61 files
and 3,832 tests. The threaded async/native scope passes 58 files and 3,777
tests, including callback inheritance. The native API suite passes ASan/LSan
with destruction level 2. Generated headers and API documentation have been
regenerated. These are subsystem results.

A fresh threaded GCC debug checkpoint at `0bf9b0a3f9` completed the full
core/Porting run under `tmp/nbio-checkpoint`. It ran 3,750 files and
1,570,562 tests. It failed on long POD lines, optional database-driver
loading, regenerated library cleanup metadata, a missing Porting README
entry, and the previously recorded op/defer.t context-stack assertion.
The first four issues have local corrections pending validation. The defer
failure remains outside this async IO work. All async tests in that
checkpoint passed. Logs use the workspace tmp `nbio-checkpoint-` prefix.

Regular-file adapter work continues separately in the nbio worktree.
Initial tests cover raw/UTF-8/CRLF file round trips with graceful physical
close, append, explicit open flags, missing files, relative-path directory
snapshots across rename, and rejected output on a read-only handle.
Position controls and cancellation/failure stress are unfinished. These
local checks do not establish file-adapter stability or replace a new
threaded/sanitizer/full-core checkpoint after integration.
