# Native libuv backend

The native extension lives in `ext/XPerl-Async-IO-UV`, its scheduler adapter in
`lib/XPerl/Task/Backend/Libuv.pm`, and its stream regressions in `t/op/async_uv*.t`.
The normal core build compiles the bundled library directly. Production
gates for the whole async stack are in
[async-production-plan.md](async-production-plan.md). Dated measurement
reports were removed on 2026-12-04; git history has them.

We bundle libuv **1.53.0**, commit
`840404ce8ba7cc0204be52389a6cfff9f2c90fb6`. Its headers
and loaded library must both report that version. The system libuv is
not used. The upstream sources, licenses and import digests are under the
extension's `libuv/` directory. `README.vendor` explains how to update them.

The native backend builds on Linux and on 64-bit Windows with MSVC 2022 or
later, both with dynamic extensions. Other configurations, including
MinGW, build an unavailable stub. Windows has its own handle rules,
described under [Windows](#windows). Supported Linux builds
use this service for public socket and pipe readiness, TLS, and disk/DNS
worker notifications. Raw public operations consume bytes in their own
task. TLS owns its socket and selects native stream input and output when
the run uses libuv, the socket identity can be checked exactly, and native
stream capacity is available. Otherwise that connection uses readiness.

The native completion path accepts connected Unix-domain stream sockets
as well as TCP sockets and FIFOs. It detects the socket family and selects
libuv's pipe stream handle for Unix-domain connections. The stream owns a
duplicate, so closing the original Perl handle leaves the native owner
usable. The shared nonblocking flag affects surviving descriptor aliases.
Raw public I/O uses the readiness transport without taking ownership of
the caller's handle or reading ahead.

Native outgoing shutdown drains accepted TCP and Unix-domain writes,
including a successor waiting for a cancelled write's callback. Input stays
usable after output closes. Cancellation before native submission removes
the reservation. After acceptance it ends logical interest while the native
request lives through its callback. Repeated shutdown returns that callback's
outcome, including failure. FIFOs reject shutdown before libuv can disable
output. Half-close affects all descriptor aliases, including the original
Perl filehandle.

Poll is the fallback for unsupported builds, unsafe Perl signal mode,
and forked children with inherited native state. The child does not enter
or close the parent's libuv loop. Forking with active native operations
remains unsupported. A fresh timer-only wait can load the extension but uses
an FD-free native sleep, without creating a libuv service or loop.

## Public readiness

### TLS completion transport

TLS has a privately selected completion writer. It keeps an immutable
ciphertext prefix until the native write finishes, and the pump can
receive and decrypt peer input while that write is pending. Completion only
wakes the pump. It does not call OpenSSL or resume a Perl body from a
native callback. Submission runs outside the SSL engine guard.

The prefix stays in the TLS output queue until acknowledgment, so its flush
target and queue limit include pending output. The native request owns an
additional copy until physical retirement. Cancellation and timeout close
both the native owner and the original transport. Cleanup checks descriptor
identity so it cannot close an unrelated replacement.

Native ciphertext input uses the same owner. A completed read stays on the
connection until its bytes have entered the BIO. Idle cleanup cancels
speculative reads, then checks whether publication won that cancellation.
It keeps successful bytes, EOF and genuine failures for the next run. Once
selected, native input never falls back to raw reads, which could skip a
prefix retained by native read-ahead. Zero-time reads use a nonblocking
scheduler probe before deciding that input is unavailable.

The native stream's 64 KiB read buffer and a terminal task's maximum 32 KiB
result are separate from the BIO's 64 KiB input limit. OpenSSL allocations
and Perl temporaries need their own accounting.

TLS selects this transport during the handshake when the run uses libuv and
a native owner can be admitted. Capacity is checked after PerlIO callbacks,
before descriptor duplication. A full service selects readiness without
raising a capacity exception. The choice is fixed for the connection, so
later capacity changes cannot skip input retained by either transport.
Native adoption compares descriptor, device and inode with the socket
identified before the handshake. Builds unable to represent that identity
exactly select readiness instead. This does not enable the optional native
SSL codec helper.

### Socket watches

Socket aliases share one poll handle and duplicate descriptor. Each task
keeps its own one-shot read or write subscription. A ready subscription
does not finish subscriptions for the other direction, and cancellation
does not remove another task's interest. Pipes use independent watches
because different opens of a named FIFO can have different hangup state.

Pending subscriptions share groups according to their readiness mask. A
callback queues at most four groups without allocating a record per
subscriber, so callback work on one socket does not grow with quiet
subscribers in the other direction. The snapshot merges observations in
admission order and returns the whole ready batch. Total polling, event
construction and task dispatch still depend on the ready load.

Releasing the final subscription unregisters and closes the duplicate
immediately. Its native close callback only frees storage. Keeping the
duplicate until that callback would delay peer EOF after the caller closes
the original handle. The driver checks the original handle's identity
before delivering readiness and before the public syscall.

The native harvest does not execute Perl continuations. An idle wait uses
`ppoll` on libuv's notification descriptor, bounded by libuv's timeout and
the scheduler's deadline. This lets deferred Perl signals interrupt the
wait instead of being retried inside libuv. A scheduler epoch detects work
made runnable while entering the wait. The signal-mask handoff also checks
pending signals before atomically unblocking them in `ppoll`.

Readiness-only harvesting needs no SIGPIPE guard. If private native writes
can run, harvesting uses the guard, with the write check and unguarded pump
in one native call. The guard never spans the idle wait.

### Immediate native writes

Public socket writes retain `MSG_NOSIGNAL`. Libuv's immediate write path
uses `write` or `writev`, so replacing that send with a thread signal guard
would change how an independently delivered SIGPIPE is handled. A FIFO
wrapper would add handle and descriptor ownership around the same guarded
write, without supplying an asynchronous operation. We defer both changes.

## Ownership and byte handling

| Owner | Lifetime and responsibility |
| --- | --- |
| Interpreter | Owns its native service association, submission authority and route back into Perl |
| Native service | Owns the loop, native handles, request registry, event queue and resource charges |
| Native owner thread | Holds a cleanup reference until thread exit or final interpreter teardown claims the service |
| Scheduler run | Owns logical registrations and runnable tasks for one run generation |
| Task | Owns one logical result, dependencies and its Perl execution if it has one |
| Native request | Owns its submitted work and buffers until physical completion and retirement |
| Connection/provider | Owns stream ordering, buffered input, direction admission and handle-close policy |

The native service belongs to an interpreter and survives separate `run()`
calls. Each run has a facade mapping its tokens to native request identities.
A run ending invalidates logical delivery for that generation. It does not
destroy a live native loop or authorize freeing request storage. Libuv
callbacks record C results. After `uv_run` returns, the driver accepts
those results and decides which Perl tasks to resume.

Successful delivery, logical cancellation and physical retirement are
separate. Timeout, explicit cancellation and run teardown remove logical
interest first, then request best-effort native cancellation. Releasing a
delivered result never becomes a call to `uv_cancel`. Cancelled native work
and undelivered results stay charged against bounds, and a late event
cannot resolve another run's task.

A read result is itself the submitted task. Bytes remain in the native
stream until native acknowledgment. If a deadline wins before that point,
the next reader can receive them. A shorter read leaves the suffix.

Native reads accept input while publishing the terminal task result and
queuing observer notification in one nonthrowing C commit. Deferred
resolvers and native completion reads share the private publication helper.
It prepares storage first, then checks the task, run token, native request
and reserved prefix before committing. Preparation includes small hashes
which would otherwise allocate while deleting an entry, and removed values
stay alive until after publication, so their cleanup cannot run Perl
halfway through accepting input. This fixed a bug where a throwing signal
between acknowledgment and publication lost the consumed prefix.

A write owns a C copy until its callback runs. Cancellation removes logical
interest without freeing that copy. A successor can be accepted while the
old write retires, but native submission waits behind it. Requests and
bytes stay charged until retirement. Readiness watches connect the existing
disk worker's notification pipe. The worker remains the sole drainer and
holds no pointer to a libuv handle through this bridge.

The scheduler can attach to an existing service and retire old work during
a later timer-only run. There is no background progress between runs.

### Exact write progress at timeout

The public timeout error reports how many bytes were written, so callers
can find the unsent suffix. A completion transport must keep that
guarantee. Libuv 1.53.0 makes a cancelled write's final count available
through `uv_write_nwritten` only inside the write callback, so the private
`timeout_write_task` in `lib/XPerl/Task/Backend/Libuv.pm` copies the count
there and treats it as unknown until then. Pumping the shared loop while
withdrawing one expired write can advance another already-expired write,
so the driver's `prepare_expiry` hook withdraws the whole due batch, pumps
once, and only then publishes timeouts. A missing count fails the run
rather than reporting zero.

On Windows, pipes cancel asynchronously through libuv, and adopted sockets
use the readiness-driven stream described under Windows below.
`t/op/async_uv_progress.t` passed unchanged there on 2026-12-05 for pipes,
TCP and loopback socketpairs (run 47573101953, `d2ccd159b2`, MSVC Debug),
including the due-batch check with a TCP sibling. Overlapped sends had
failed that check, because one send handed the kernel the whole payload.

## Thread lifetime

An ithread's interpreter can be destroyed by its joining or detaching thread.
The first proof aborted because its interpreter exit hook attempted to
close libuv on that foreign OS thread. Interpreter lifetime alone is
insufficient to own loop cleanup.

The interpreter and native cleanup each hold a reference. A small owner
record keeps the thread's service list alive independently of its
interpreters. Final interpreter destruction or thread exit claims a service
under that record's mutex and removes it from the list. The claimant closes
and drains it outside the lock. The last service reference frees its storage.
The record survives until both the thread and its services have released it.

This avoids retention when a foreign thread destroys an interpreter while
its creator stays alive. The embedding host must stop executing the
interpreter first. Ordinary loop operations keep their original thread
affinity. This exclusive final-close path is validated against the pinned
Linux backend, not a portable live-loop migration API. Native close
callbacks use no Perl state. Record identity avoids depending on a possibly
reused pthread id. The shared object is linked `-z nodelete`, so native
thread-exit cleanup cannot call code unloaded during interpreter
destruction.

## Adoption and bounds

Adoption explicitly owns a close-on-exec duplicate above descriptors 0–2.
It accepts connected Internet and Unix-domain stream sockets and POSIX
pipes. Duplicate wrappers for an endpoint and access mode are rejected.
Closing the original Perl handle leaves the duplicate alive. Nonblocking
flags affect aliases, so callers must not consume the endpoint through
another API while the native owner holds its input.

The private wrapper owns the duplicate. Pending operations retain that
wrapper from construction through logical settlement, including before the
first `run`. Dropping its final reference schedules native close without
pumping the loop. Explicit `close_stream` and service teardown can close it
earlier. Constructing the wrapper before native adoption also protects
against a signal throwing just after the duplicate was installed.

Adoption errors retain OS errno or the signed libuv status and name through
the ordinary exception framework, and report known zero progress. Failed
adoption closes its duplicate before delivering an exception, so a handler
can reset the service or reuse the descriptor safely. The wrapper passes
the live Perl handle into XS. Perl callbacks during conversion can close a
handle or reset the service, so native adoption resolves the descriptor
before looking up the service. Tied handles are rejected.

Destruction only visits an existing service on its owning thread. It does
not create a loop, pump events or throw on a stale ID. A cancelled write can
outlive its logical task, and closing the last owner can stop its remaining
output. Native buffers survive until their callbacks retire them.

Experimental completion limits (`PROOF_*` in `UV.xs`) are sixteen live
streams, a 64 KiB input buffer per stream, 128 outstanding requests and
sixteen MiB of write storage. These are proof limits, not proposed
defaults. Public readiness subscriptions and callback fan-out have no fixed
cap. Capacity rejections report the resource, limit, retained and requested
amounts through `ERROR_ASYNC_IO_LIMIT`, with no bytes transferred. Counts
include native resources awaiting retirement, so cancelling an older task
does not automatically make room.

## Windows

Windows builds compile libuv's `src/win` sources with the core's
`ccflags`, so libuv shares Perl's C runtime and descriptor table. The DLL
exports only the boot function. It pins itself on load, as Linux uses
`-z nodelete`, because fiber-local cleanup can run after the interpreter
has gone. That cleanup does nothing while the process is exiting.

Perl's sockets are non-overlapped Winsock handles wrapped as CRT
descriptors, and `pipe` creates non-overlapped anonymous pipes. Neither
`stat` field identifies them, so `_identity_supported` is false and the
extension compares kernel objects with `CompareObjectHandles` (Windows 10).

Adoption rules:

- A pipe stream must be a pipe handle that is not a socket. The service
  duplicates the handle, wraps the duplicate in a non-inheritable CRT
  descriptor and gives it to `uv_pipe_open`. Libuv reads and writes
  non-overlapped pipes on helper threads and cancels a running write with
  `CancelSynchronousIo`.
- A socket stream must be a connected `AF_INET` or `AF_INET6` stream
  socket. Perl's Windows `socketpair` returns a loopback TCP pair, so it
  qualifies. Real Unix-domain sockets, which `IO::Socket::UNIX` can create
  on Windows 10, are rejected. The service duplicates the handle and polls
  the duplicate with `uv_poll_init_socket`, which sets `FIONBIO`. That mode
  is shared with the original handle, as the nonblocking flag is on Unix.
- Adopted sockets do not use libuv's TCP stream. Perl opens sockets
  without `WSA_FLAG_OVERLAPPED`, and a duplicate shares that synchronous
  socket object, so `CreateIoCompletionPort` fails and libuv emulates
  its port. Overlapped calls on such a socket wait inside the call: the
  zero-byte `WSARecv` that starts every libuv TCP read blocked the
  thread until input arrived. The stream instead polls for readiness and
  calls `recv` and `send` itself (`proof_sock_ready` in `UV.xs`). A
  write sends at most `SO_SNDBUF` bytes per call, because Winsock
  accepts a whole send whenever its buffer is not full and would keep
  sending a large accepted payload after cancellation. libuv asks AFD
  about a reset only for `UV_READABLE`, so a write polls readable as
  well until it sees unread input or EOF; after that it relies on the
  writable wakeup, which a reset also produced in testing. Write and
  shutdown results arrive on a later loop turn, also when the stream is
  closing, and cancellation stops sending at once. Closing the stream
  closes the duplicate at once on AFD sockets, as libuv does on Unix,
  and in the close callback on libuv's slow poll, whose helper thread
  may still be selecting on it.
- A second owner of the same kernel object and direction is rejected
  while the first is open. Other rejections report errno as system
  failures, as on Linux. libuv's AFD poll requests are exclusive, so two
  poll handles on one socket cancel each other without end, even in
  separate interpreters. A process-wide list of polled sockets therefore
  refuses a second poll: adopting a watched socket, watching an adopted
  one, or using a socket from two interpreters. A service shares one
  watch among its subscriptions, and a subscription without interest may
  sit beside the service's own adopted stream, since it never polls.
  Without `CompareObjectHandles`, before Windows 10 1607, sockets match
  only through the same caller handle value, so a socket reached through
  two different handles goes undetected there.
- Pipe input arrives through a helper thread, so a nonblocking pump just
  after the peer writes may not see it yet. The driver waits for
  completions; only tests assumed that one pump delivers them.
- Readiness watches accept sockets only, since libuv polls through AFD.
  Pipes have no readiness notification on Windows, and Perl cannot make an
  anonymous pipe nonblocking. Public readiness operations on pipes are
  therefore unavailable, and their tests skip on Windows.

Windows never raises SIGPIPE. A broken pipe or connection is a write
error, so the worker's guard is an empty token and `_sigpipe_available` is
true. Native process capture is not ported; `_process_available` is false
and `XPerl::Async::IO::Process` reports that.

Perl emulates `alarm` and signals to pseudo-processes with thread
messages. It handles them only while it sleeps or every few thousand ops.
The native wait therefore runs the loop in slices of at most 50 ms. A
pending message is dispatched between slices, which may run a handler,
and the wait returns EINTR. An idle wait uses `MsgWaitForMultipleObjects`.
`kill` on the current process terminates it rather than raising a Perl
signal, and pseudo-fork children cannot use `POSIX::_exit`, so tests that
rely on either skip there.

## Reproduce

From a configured `xperl/` build:

```sh
make -j8 test_prep
cd t
./perl TEST -v op/async_uv.t op/async_uv_progress.t op/async_backend.t
cd ..
./perl -Ilib Porting/async-io-bench.pl 256 5
```

No CMake or installed libuv is required. Fresh Configure runs discover the
extension normally. A reused configuration with a fixed `dynamic_ext` list
must include `XPerl/Async/IO/UV` and `XPerl/Async/IO/Worker`.

For sanitizer checks, configure a separate core build with ASan. The vendor
rules preserve the core's sanitizer flags. Run with `PERL_DESTRUCT_LEVEL=2` and
`ASAN_OPTIONS=detect_leaks=1:abort_on_error=1` outside process tracing.

## Before Gate B passes

- Complete cross-platform exact write progress at an earlier logical
  timeout, as described above. The service-wide statistic checks one
  cancellation's peer count, not a per-request error contract. String
  errors in the proof are not a proposed API.
- Broaden resource-exhaustion and embedding stress beyond the validated
  foreign final-teardown and owner-exit races. Live service migration and
  fork reuse remain unsupported.
- Test self-detach and dying-thread cleanup. Finished-thread detach in both
  orders (`t/op/async_uv.t`) and poll and adoption allocation failures
  (`ext/XPerl-Async-IO-UV/t/`) are covered. Then broaden fairness, resource
  and scalability measurements.
- Complete the remaining platform build support and CI coverage.

Public readiness uses this service, while the byte-transfer contract stays
with the existing public operations. Gate B is not passed for
completion-driven streams.
