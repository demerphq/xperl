# Async regular-file transport design

Implement regular-file counterparts to open/sysopen without running codec
callbacks on a native worker. A worker-backed PerlIO transport sits below
ordinary buffering/encoding layers, so synchronous and task IO share the
same logical buffers. Native workers receive C-owned paths, bytes,
descriptors and offsets only.

The implementation is committed in the nbio worktree. Focused debug,
threaded and sanitizer checks pass. The fresh complete checkpoint finished
with only the previously recorded op/defer.t assertion. Async and Porting
tests passed. This document records the design and its constraints.

## Transport and readiness

Add an experimental terminal-transport registration alongside the existing
layer capability registration. The transport registers an exact static table,
a nonblocking capability query, and a readiness-descriptor callback. A
registered terminal transport can replace the builtin unix bottom. Its
public Fileno callback reports the source descriptor, while the readiness
callback supplies the notification descriptor used in native wait results.

This avoids a fake writable unix layer on a read-only notification pipe.
Keep the current unix-stream qualification unchanged. A transport query must
validate its own ownership and availability without blocking; the core checks
that its notification descriptor supports the reported nonblocking wait.
Unknown terminal layers remain unsupported. Clone/teardown must copy/free
all registry fields, preserving per-interpreter ownership.

Teach the facade to accept only its exact native file transport before
accepting regular files. Its wait helper uses a separate notification handle
and retains a native handle-generation token. It must not fstat the regular
file on the interpreter thread to establish identity. The open worker supplies
source identity metadata; layer lifetime/generation validates subsequent IO.
Raw descriptor takeover of worker-backed files remains unsupported.

## Worker ownership and data operations

A file owns a dedicated native worker pool and its notification pipe. Open
runs in the existing worker service, creates a per-file pool and transfers
its C pointer as the result. Unclaimed-result cleanup stops that pool without
blocking the interpreter; the pool worker closes its source descriptor at
shutdown. Accepted handles own the pool through their PerlIO layer.

Reads enqueue a bounded request and report notification read readiness until
completion. Completed read bytes stay with the layer across cancellation.
Writes copy and accept a bounded prefix once, then retain their job until
flush observes completion. A subsequent write waits for that job before
accepting different bytes; cancellation cannot attribute an earlier job's
progress to a new payload. Flush reports real write errors and finish uses
the established codec/finalization contract.

Initially reject duplication/cloning of open file transports rather than
silently giving duplicated open-file descriptions independent offsets.
Positional IO with a layer-owned position is safe only within that explicit
restriction. Append is a separate worker path: preserve O_APPEND and use
actual append writes, never stat-end followed by pwrite. Reconcile logical
position after append completion; seek/tell controls must cover append mode
and writes by other processes.

Completion collection drains the notification reader and takes completed jobs
under the same pool mutex used to append results and notify. Recheck job
completion before returning WAIT. This prevents a lost wakeup between drain
and rearm, and prevents stale notification bytes from causing a busy loop.
Retain at most one data job per file in this first version.

## Close and synchronous operations

Graceful close first drains/finalizes, then queues physical descriptor close
on the file worker, awaits its result, and closes the PerlIO notification
stack. Once queued, a layer-owned closing state persists across task
cancellation. New IO is rejected; a later close adopts the same pending or
completed close rather than closing a recycled descriptor number.

Withdraw the public source descriptor when close is queued. A retry resolves
the live layer-generation token rather than fstat/fileno identity checks.
Core PerlIO teardown must not try to close the source descriptor again. A
physical close failure still leaves the handle unusable and must preserve
its errno while disposing of the owning layer. Abortive close stops the pool
without joining a blocked filesystem call. Worker shutdown owns final
source-descriptor disposal.

Synchronous reads on a handle left nonblocking by this API may return EAGAIN
while a worker job is pending, as ordinary IO does on existing nonblocking
stream handles. They must see the same retained bytes and codec state.
If supporting a later explicit blocking-mode change, wait for the pending
job on the native condition variable before performing synchronous IO; do
not create a second conflicting operation.

## Open and positioning

Capture modes, permissions, path and layer specifications when requested.
Resolve relative paths against request-time cwd, or retain an opened directory
fd for openat, so another task's chdir cannot redirect queued work. Apply
layers only in the owning interpreter. Preserve useful errno/progress
parameters, and reject unsupported modes before beginning side effects.

Track position as input is consumed or output is accepted. Buffer tell/seek
calculations must preserve this logical position. Prepare seeks on the
worker, then commit a completed absolute position through PerlIO seek
callbacks. Cancellation before commit retains the old logical position and
decoder/read-ahead state. A seek must not discard buffered input before its
worker result can be committed.

Use the current C worker queue and cleanup invariants. No Perl allocations or
interpreter callbacks run on its threads. Per-file completions stay separate
from the shared disk/resolver completion pump. Document the dedicated thread
cost, bounded request storage, unsupported duplicate/clone cases and remaining
platform/codec limits. Never fall back silently to blocking filesystem IO.

## Implementation sequence

1. Land and validate the terminal-transport C API independently of the file
   adapter. Keep portable API tests and documentation in that commit.
2. Add C-owned per-file pool state, descriptor-open result ownership and
   bounded file jobs to the native worker. Ordinary disk jobs retain their
   current positional interfaces.
3. Add the terminal file layer and notification-handle bridge. Preserve
   accepted write jobs and completed read buffers across task cancellation.
4. Add open/sysopen facade methods, explicit source/layer snapshots and
   supported-mode validation. Returned objects are real Perl handles whose
   layers run on the interpreter thread.
5. Add worker-mediated position operations and a persistent physical-close
   state. Do not claim completion until cancellations, append, source-fd
   reuse, callback close, clone rejection and failed-open cleanup are tested.
6. Run isolated clean-build/full-core and Porting checkpoints alongside
   focused debug, threaded and sanitizer controls. Update migration guidance
   with actual feature checks and exact supported semantics.

## Integration status, 2026-12-02

The facade has open/sysopen and seek/tell tasks. End-relative seeks prepare
fresh worker metadata before changing the layered position. The persistent
physical-close phase withdraws the source descriptor before publication and
allows a later close to collect the same result. Tests deliberately reuse
that descriptor before adoption and confirm the replacement remains open.

Record collection stops at the record boundary in lower fast buffers.
EOF inspection borrows those bytes without consuming them. Retained raw
prefixes track logical position across partial reads. For transformed text the
record layer records which newlines a CRLF layer translated, or checkpoints
exact cookies at each refill when translation happens below the decoder
(2026-12-03). Only a mixed-ending buffer whose raw bytes are gone has no
cookie inside it.

The generic guarded position API is committed as 0dd8b96ed3. A separate
generic clone fix, 5cd186916d, allows a layer to decline interpreter cloning
without storing a null pointer-table value. File transports reject cloning
and descriptor duplication. The parent keeps its live worker and position.

Main debug async scope passed before the final prefix/clone controls were
added. The updated file and native API controls pass in both debug builds.
ASan/LSan file controls pass with PERL_DESTRUCT_LEVEL=2 in an untraced tmux
shell. The complete Porting suite passes. Installer guide revision 5 passes
its agent/repair protocol tests with the installed XPerl. This does not
replace the complete checkpoint recorded below.

A clean threaded GCC debug build at 7fe1042b0b completed the full
core/Porting run: 3,751 files and 1,570,875 tests in 428 seconds. Only the
previously recorded op/defer.t context-stack assertion failed. Logs are
under workspace tmp with the nbio-file-checkpoint- prefix. Subsequent
changes add the Unicode file-copy example and use PERL_UINTMAX_T in the
XS position-range check. The example runs successfully, its POD check
passes, and the XS binding compiles with native workers disabled. The
updated binding also passes the focused file controls in the main build.
