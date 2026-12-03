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
| `open`, `sysopen` | Implemented for regular files through a native worker transport. Modes, layer specifications, permissions and caller lexical defaults are captured before dispatch. PerlIO layers run on their owning interpreter. |
| `binmode` | Implemented for qualified streams: own both directions, drain output, then apply ordinary layer changes. Retained input stays below newly pushed layers; cancellation during draining leaves the old configuration. |
| `read` | Implemented for the audited stacks: logical characters on text handles, bytes otherwise, with retained decoder state and logical length bounds. |
| `getc` | Implemented using the logical read task, with one character or byte and undef at EOF. |
| `readline`, slurp | Implemented with stream-owned record buffering, captured separators, paragraph/fixed/slurp modes, scalar EOF behavior and synchronous handoff. Buffer growth is proportional to the record; bounded framing remains a separate explicit adapter. |
| `print`, `say` | Implemented using core formatting and the logical writer. Values are an array reference followed by the optional timeout. Snapshots preserve values, overload results, separators and caller warning policy. |
| Formatted output | `print` and `say` are implemented. A separate `printf` method is follow-up work; callers can pass an `sprintf` result to `write_all`. |
| `write`, `write_all` | Implemented for the audited stacks: honor string representation, character counts and partial logical progress; retain transformed suffixes across waits. |
| `flush` | Implemented with retry-safe draining of currently encodable output. Incomplete codec input stays with the layer until more input or explicit finalization. |
| `close` | Implemented as the graceful awaited operation, with `close_now` for immediate cleanup. Existing callers have been migrated. |
| `eof`, `fileno` | Implemented: awaited EOF probes retain logical input; fileno is an immediate ordinary descriptor query. |
| `seek`, `tell` | Implemented for worker-backed files using logical layer positions and worker-prepared metadata. Saved positions are opaque cookies. Partially consumed transformed record prefixes keep exact cookies, except inside a mixed-ending buffer of `:crlf:encoding(UTF-8)` whose raw bytes are no longer buffered. |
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

Regular-file adapter work continued separately in the nbio worktree.
Initial tests covered raw/UTF-8/CRLF file round trips with graceful physical
close, append, explicit open flags, missing files, relative-path directory
snapshots across rename, and rejected output on a read-only handle.
Position controls and cancellation/failure stress were unfinished at that
point. Those local checks did not establish file-adapter stability or
replace a new threaded/sanitizer/full-core checkpoint after integration.

## Regular-file closeout, 2026-12-02

The supported async scope is implemented and documented in XPerl::Async::IO.
The facade is version 0.11, Worker is 0.09, and PerlIO::encoding is 0.35.
The layered file adapter is committed as 7fe1042b0b. Generic position guards
and clone-failure handling are separated into 0dd8b96ed3 and 5cd186916d.

File controls cover raw, UTF-8 and CRLF IO, record boundaries, EOF probes,
saved-position seeks, fresh end metadata, append after another handle's
output, duplex position changes, retained prefixes, physical-close adoption
after descriptor reuse, fork cleanup and rejected interpreter cloning.
Native reads and records preserve input taint. The main and threaded debug
file/native controls pass. ASan/LSan file controls pass with destruction
level 2 in an untraced tmux shell. The earlier stale-test failures were
corrected and rerun. They are not represented as passing runs.

A fresh detached tree at 7fe1042b0b was configured with usethreads,
DEBUGGING, GCC through the local ccache, and -O2 -g. Its complete core and
Porting run finished: 3,751 files and 1,570,875 tests in 428 seconds. The
only failure was the previously recorded op/defer.t context-stack assertion.
All async and Porting tests passed. This is a complete-suite result with
that explicit failure, not a clean complete-core pass. Logs and exit status
are under workspace tmp with the nbio-file-checkpoint- prefix.

The later portable integer-type change passes the focused file controls and
a compile with native workers disabled. The documented Unicode copy example
runs against the main worktree and passes its POD check. These later checks
are separate from the immutable complete-suite revision.

Installer migration guide revision 5, committed as d63e7c5, documents file
feature checks, worker ownership, position qualification and close adoption.
Its agent and repair tests pass using the installed XPerl v5.45.5. No
installed interpreter was replaced and no third-party compatibility trial
is claimed. Luna's source-based survey and proposed later matrix are in
planning/cpan-perlio-layer-report.md.

Remaining support boundaries are explicit: additional codecs, arbitrary
custom/CPAN layers, broader platform validation, and exact external position
cookies after partial consumption of an interrupted transformed prefix.
The latter rejects tell/relative seek until the prefix is drained while
allowing absolute seek to a saved cookie. These are follow-up scopes, not
unimplemented work hidden behind the supported file API. The separate
NetSSLeay/OpenSSL allocation report remains outside this closeout.

## Archived integration validation, 2026-12-02

This checkpoint describes the original series preserved at
`archive/nbio-before-review-20261202`. Its commit IDs identify that tested
history. The revised IO series excludes the independently maintained scope
and database-probe corrections. New validation of the revised series must
be recorded separately rather than inheriting this result.

The supported experimental IO scope is complete on `xperl/nbio`. The
list-loop boundary correction is integrated separately as `f37dbae042`,
adapted from the reviewed Perl5 fix in `33d63d6100` and its regression
coverage in `147b2475d6`. XPerl already refreshes context pointers in
`CX_LEAVE_SCOPE`, so it needs no replacement cleanup macro. This resolves
the `op/defer.t` failure recorded in the earlier full checkpoints.

A fresh detached tree at `69fe20278d083a5ee1b767dfb06d25a09136a191` was
configured with GCC through the workspace ccache, DEBUGGING, usethreads,
multiplicity and `-O2 -g`, without `PERL_RC_STACK`. Build preparation used
`test_prep`, followed by the complete core and Porting harness through
`make_test`, both with the workspace aliases' 16 jobs. All 3,751 files and
1,570,884 tests passed in 463 seconds, with exit status zero. This is a
complete-suite result, including async IO, native extensions, `op/defer.t`
and Porting checks.

The clean build is retained under `tmp/nbio-closeout-checkpoint`. Its
revision, Configure, build, harness and exit-status records are adjacent
files with that same prefix. The primary `xperl/` checkout was not changed.

The existing nonthreaded DEBUGGING build passes the focused async, native
PerlIO and defer scope after the boundary correction: 60 files and 3,910
tests. Later documentation-only corrections in `cdc3d63ef4` clarify logical
progress and awaited close, and pass the POD Porting check. They are not
part of the immutable complete-suite revision. No fresh sanitizer run is
claimed here; the earlier sanitizer evidence remains recorded above.

Installer migration guide revision 5 at `d63e7c5` passes the agent and
repair protocol fixtures with installed XPerl v5.45.5. The installed
interpreter was not replaced. This validates guidance delivery, not
third-party layer compatibility.

The [CPAN layer survey](cpan-perlio-layer-report.md) remains the follow-up
audit plan. No CPAN layer distributions were installed or qualified during
this closeout. Additional codecs, arbitrary custom layers, broader platform
validation, a separate `printf` method, and exact position cookies for a
partially consumed interrupted transformed prefix remain outside the
supported scope. The known position limitation is documented in the public
API. These follow-ups do not prevent integration of the supported scope.

## Review preparation and validation, 2026-12-02

The reviewed series separates the ordinary PerlIO retry correction from the
experimental API. The retry-only branch, `xperl/perlio-nonblocking-retry`,
ends at `9517fae596` and is the first commit of the reviewed IO series.
It uses the existing layer interface and has no dependency on the new API.
The API begins in `7c32f04b4f`. Portable interface proposals now carry
`Blead-port: proposal` and need p5p design agreement before a port. Ordinary
corrections and portable regression fixtures use `Blead-port: suitable`.
The canonical agent guidance and its legacy mirror describe that distinction.

Graceful `close` is presented from its introducing commit. The unreleased
public `close_async` alias is removed, and callers use `close` or `close_now`
according to their ownership and cleanup requirements. Build and documentation
corrections are folded into their owning commits. The namespace rename keeps
its original position in the series.

`PerlIOWouldBlock` is restricted to `PERL_CORE`. Encoding and record layers
use file-local predicates, so the retry correction adds no extension-facing
errno helper API. The retry-only nonthreaded DEBUGGING build passes its
ordinary PerlIO and EINTR regressions: 2 files and 57 tests. Compilation
probes pass with the predicate present for core and absent for extensions.
These records use the workspace tmp `nbio-retry-private` prefix.

The IO-only checkpoint at `7db8b951f1`, before the predicate visibility
refinement, completed 3,751 files and 1,570,726 tests in 475 seconds. It had
only the independently identified baseline failures: `op/defer.t`,
`porting/utils.t` requiring unavailable DBD::Pg during probe compilation,
and the missing probe entry checked by `porting/readme.t`. All IO tests
passed. The record prefix is `nbio-reviewed-checkpoint`.

The probe index entry is now a separate main-branch commit, `aac0f28dda`.
The remaining corrections are on `xperl/fix-list-loop-boundaries` at
`df6caf5d02` and `xperl/async-database-drivers` at `22de6dff73`. The scope
message cites Perl5 PR #25137 without treating its source fix as another
upstream port. Neither correction belongs to the reviewed IO history.

The final combined checkpoint is
`8c03a7984c2f15e445c7e13f90e4188df9f4e34e`, retained on
`validation/nbio-reviewed-integration-20261202`. Its parent is the final IO
implementation at `c8c2035229`; it adds only those independent baseline
corrections and the probe index entry. With GCC, DEBUGGING, usethreads,
multiplicity and `-O2 -g`, without `PERL_RC_STACK`, the complete core and
Porting harness passed: 3,751 files and 1,570,934 tests in 502 seconds,
exit status zero. Core and extension header-visibility probes passed before
the harness. Logs, revision and exit status use the workspace tmp
`nbio-reviewed-integration` prefix. This is a combined integration result,
not an unqualified complete-suite pass for the IO-only baseline.

Installer migration guide revision 6 at `fbdebd2` uses graceful `close`
without the prototype alias. Its agent and repair protocol fixtures pass
with installed XPerl v5.45.5. No installed interpreter was replaced and no
CPAN layer compatibility trial is claimed. The CPAN survey remains the
separate plan for extending the audited layer set. The closing report edit
does not change the implementation exercised by the final checkpoint.

## Integration into xperl/main, 2026-12-02

The list-loop boundary fix and the database probe correction landed first,
as `29307dc601` and `9c3a035755`. The probe commit message now names the
`porting/utils.t` compile failure it fixes. The reviewed IO series was then
rebased onto them and `xperl/main` fast-forwarded to `157b07a6fe`. History
stays linear. The reviewed tip before the rebase is kept on
`backup/nbio-reviewed-20261202`.

The tree at `157b07a6fe` differs from the combined checkpoint `8c03a7984c`
only in `AGENTS.md`, `CLAUDE.md` and this report. A fresh detached tree at
`157b07a6fe` was configured with usethreads, DEBUGGING, GCC through the
workspace ccache and `-O2 -g`. Its complete core and Porting run passed:
3,751 files and 1,571,065 tests in 476 seconds, exit status zero. Logs,
revision and exit status use the workspace tmp `main-integration-20261202`
prefix. The guidance commits that followed change no code.

The separate branches `xperl/fix-list-loop-boundaries`,
`xperl/async-database-drivers` and `xperl/perlio-nonblocking-retry` keep
their pre-landing commit IDs. The retry branch remains the reference for a
Perl5 port of the retry correction.
