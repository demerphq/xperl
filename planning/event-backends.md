# Event backends for async I/O

A program asks to read bytes, connect a socket or resolve a name. On Unix
the driver can wait until a socket is readable and try the read again. On
Windows it may be more natural to submit a read and collect the bytes when
it finishes. Both deliver the same task result. The choice belongs inside
the I/O implementation. The prototype's readable and writable helpers are
now private to the adapters that need them.

This document describes the current private interface. The reviewed
[production plan](async-production-plan.md) targets libuv as the production
backend, subject to native ownership, compatibility and platform gates.
Its native service is intended to belong to an interpreter, with logical
registrations belonging to individual runs. The current Poll object has a
shorter lifetime and does not establish the native service's ownership model.

## What the driver owns

XPerl keeps the ready queue, deadlines, cancellation, exceptions and the
decision to resume a task. It creates an event backend when a run first
needs one and closes it when that run ends. A backend belongs to one
interpreter. Child interpreters start with their own driver.

The private interface has two optional operations. A readiness backend
watches a handle for reading or writing. A completion backend accepts a
request and eventually returns its result or an error. An implementation
may support either or both. Supported Linux builds use libuv by default,
with IO::Poll as a fallback. Disk and DNS workers notify it through pipes.
A test backend submits
work and delivers results without watching a handle.

Each registration gets a fresh token for the life of the run. The backend's
wait returns a batch of events, each identified by its token. The driver
queues that snapshot and examines at most 64 rows on an ordinary turn,
including stale and duplicate rows. A ready task can run between slices.
Only the driver resumes Perl code.

A queued observation is not a terminal task result. Timers are checked
before each slice, so expiry or cancellation can withdraw a queued token.
Within a slice, live rows retain their returned order. Native read bytes
remain unconsumed until the existing atomic publisher accepts them.

The driver drains a finite snapshot before polling again. Otherwise a
native provider could repeatedly return the same unacknowledged rows.
Queued rows count as driver work even after their tokens have retired, so
a stale suffix cannot cause sleep or a stalled run. New native arrivals
may wait while an older snapshot drains.

An explicit zero-time probe is synchronous. It drains outstanding rows,
takes a fresh zero-time snapshot for its newly registered handle, and
drains those observations before returning. It preserves unrelated events.
Probes are outside the ordinary-turn row budget.

| Private method | Meaning |
|---|---|
| `watch(token, handle, interest)` | Register interest in reading, writing or both. Optional. |
| `submit(token, request)` | Start a backend-specific operation. Optional. |
| `wait(seconds)` | Return a batch. Zero checks immediately, and an undefined timeout permits an indefinite wait. |
| `release(token, reason)` | Remove logical interest after delivery, cancellation or submission rejection. An unknown or finished token is harmless. |
| `close()` | End this run's association with the backend once all logical registrations have been retired. |
| `needs_pump()` | Optional: physical work or close callbacks need service even without logical registrations. |
| `prepare_expiry(tokens)` | Optional: withdraw the observed due batch and prepare any exact timeout metadata before publication. |
| `publish(task, token, observation)` | Optional: atomically commit reserved input, its terminal result and durable waiter notification. |

Each event is a ready token, a completed token with its result, or a
failed token with its exception. Timers that expired during the wait or
between slices take precedence over observations in the next slice.

Before settling due registrations, the driver can prepare the entire batch
observed at that clock reading. A backend which needs final timeout metadata
must withdraw all those operations before pumping a shared native loop.
It may then harvest native-only callbacks and validate the metadata. It must
not run Perl continuations. Nested driver pumping during preparation is
rejected. Release after publication preparation remains idempotent.

The hook returns undef when no exception needs replacing. Otherwise it
returns a map from due tokens to final timeout exceptions. The driver
validates and installs the complete map before settling any of that batch.
Constructing final exceptions keeps already-created diagnostic parameters
unchanged. A task cancelled during preparation retains its own result.

Preparation failure is fatal to that run, including when a probe caller
catches it. The driver records the original error, rejects further native
admission and cleans up before reporting it. Cleanup must not pump a partly
withdrawn batch. The native [write-progress proof](libuv-write-progress.md)
exercises the publication boundary and explains why per-task pumping is
insufficient.

`wait` returns an array reference containing `[token, 'ready']`,
`[token, 'done', value]` or `[token, 'error', exception]` records. Readiness
tokens accept `ready` or `error`; submitted operations accept `done` or
`error`. An empty array means no events. An undefined return reports an
OS wait failure through `$!`; interrupted waits may be retried. A backend
may throw an exception for other failures. A zero timeout must not block.
Registration and submission may throw after partial initialization, so
`release` must tolerate that case.

The backend transfers a fresh, mutable outer array to the driver. It must
not modify that array after returning it. The driver clears handled slots
as it goes, so payload destruction does not accumulate at the last slice.
A caught exception which interrupts a claimed row before its task settles
is fatal to the run: a one-shot producer cannot be required to return that
row again. An exception after successful atomic publication does not undo
the committed result.
Interrupted ordinary settlement is fatal even when its token was already
deregistered. The driver retains the task and retries idempotent retirement
during cleanup. Native backends must keep the native identity until
retirement is safe, so a signal cannot discard the only route to release it.

The release reason is `delivered` for either successful or failed delivery,
`cancelled` for withdrawn interest, including timeout and run teardown, and
`rejected` when submission throws. Delivery does not request cancellation.
Rejection requires cleaning up any partial initialization. Cancellation may
request best-effort native cancellation, but does not authorize freeing
storage that native work still uses.

When a task times out or is cancelled the driver retires its token. A
late result can then be discarded without waking another task. A native
backend still owns the request, buffers and handles until the operating
system has finished with them. If releasing a registration throws, the driver
still wakes its waiters and clears the deadline. A successful operation
then reports the cleanup exception. A failed operation keeps its original
exception. Ending a run must also sever its route back into
Perl, even if a worker takes longer to finish.

Backends queue immediate completions and return them from `wait`; submission
must not call the scheduler or settle tasks directly. Events in a batch are
processed in their returned order. The first accepted terminal event wins.
Duplicates and events for retired tokens are ignored. Readiness registrations
are logically one-shot, although a native watcher may serve later tokens.

Tests replace both the scheduler clock and its timer-only sleep operation.
This permits deterministic deadline tests without real sleeps or a native
backend. The libuv prototype exercises retirement during a later timer-only
run. It does not provide background progress between runs. The current
run-owned Poll facade does not provide that service lifetime.

At run entry the driver can obtain a facade for an existing native service
without creating a new one. It pumps retirement work during that run,
including a timer-only run. Ordinary timer-only sleep suffices after the
service becomes quiescent. On supported native builds, timer-only sleep
uses the native signal-mask and epoch check without creating a loop or
opening descriptors. Fallback builds retain `Time::HiRes::sleep` and its
signal-at-entry wakeup limitation. No background progress between runs is implied.
The native [libuv proof](libuv-backend.md) exercises this path.

## Validation of the first separation

The async and generator suites pass on the main threaded ordinary-stack
build. Focused async, stream, disk, DNS and TLS tests pass on unthreaded
RC/debug and threaded ASan/debug builds. The threaded RC/debug build passes
the async suite. An unthreaded ASan/debug build passes the focused checks
without TLS. Manifest and POD checks pass too.

Sanitizer runs use full interpreter destruction. The unsuppressed threaded
TLS check reports a retained allocation from IO::Socket::SSL's default DH
parameters. Loading IO::Socket::SSL alone reproduces it without async code.
The threaded TLS checks pass with only that allocation suppressed. The
first sandboxed runs could not open local listeners or run LeakSanitizer
under tracing; those results were replaced by host runs.

These checks validate the private interface and existing transports. They
do not establish native libuv safety, Windows support or scalability. Logs
and the module-load control are in `tmp/async-backend-20261128/` in the
workspace. The reused temporary build trees have unchanged suspension C
sources and refreshed Perl adapters and async tests.

## Evaluate libuv before adding platform pollers

Libuv already handles epoll, kqueue and Windows completion ports. Start
with a private libuv backend and compare it with IO::Poll before taking
on separate platform implementations. Keep IO::Poll during validation.
Retain it afterwards only for demonstrated testing or portability value.
Permanent support for multiple production backends is not an objective.
The backend interface and its tests are in place. Public Linux socket,
pipe operations and disk/DNS notifications use bundled libuv readiness.
TLS selects native stream input and output when its run and socket support
it and capacity is available; otherwise it uses readiness. Private raw
completion-stream experiments have POSIX byte,
lifecycle and throughput results. Production lifetime, scalability and
platform validation remain open.
[Libuv design](https://docs.libuv.org/en/v1.x/design.html)

Give the prototype an explicitly owned loop and OS-thread affinity. The
default loop could belong to an embedding application, and a libuv loop
cannot run recursively. Prove native teardown before choosing the final
service lifetime and thread arrangement. Use a nonblocking loop iteration
when Perl has work and a one-shot timer to bound a blocking iteration by
XPerl's next deadline.
Native callbacks should append events to a queue. Transfer those events to
Perl after the loop returns. Cross-thread wakeups can coalesce, so a single
wakeup must allow the receiver to drain every queued result.
[Loop](https://docs.libuv.org/en/v1.x/loop.html) · [Cross-thread wakeups](https://docs.libuv.org/en/v1.x/async.html)

On Unix a single libuv poll handle can serve several tasks waiting on
the same descriptor. On Windows libuv's poll handles accept sockets only.
Use its native pipe and stream operations when evaluating Windows support.
The port needs an explicit agreement about who owns an existing Perl
handle and when it may be closed. Test real sockets and pipes on Windows.
[Poll handles](https://docs.libuv.org/en/v1.x/poll.html) · [Streams](https://docs.libuv.org/en/v1.x/stream.html)

Libuv can cancel some queued filesystem, resolver and worker requests.
Work already running may finish normally. Even successful cancellation
delivers a final callback. Closing handles also takes a loop iteration, and
closing a loop with active requests or handles fails. Before choosing this
backend, demonstrate that a stalled resolver can outlive a cancelled run
without delaying its caller or touching a destroyed interpreter. Compare
disk latency under DNS load, since libuv normally serves both through a
process-wide worker pool and XPerl currently keeps separate workers.
[Request cancellation](https://docs.libuv.org/en/v1.x/request.html) · [Handle close](https://docs.libuv.org/en/v1.x/handle.html) · [Worker pool](https://docs.libuv.org/en/v1.x/threadpool.html)

## Bundled library and production adoption

We bundle libuv 1.53.0 under `ext/XPerl-Async-IO-UV/libuv` and compile it through
the normal extension build. Its import manifest, digests and license notices
ship with the source. Linux dynamic builds supply the native service.
Other configurations build an unavailable stub. Windows and cross-build
validation remain explicit work, and no system libuv is required.
[Build instructions](https://github.com/libuv/libuv#build-instructions) · [Platform support](https://github.com/libuv/libuv/blob/v1.x/SUPPORTED_PLATFORMS.md) · [Additional licenses](https://github.com/libuv/libuv/blob/v1.x/LICENSE-extra)

Run the same socket, pipe, disk, DNS and TLS workloads through both
backends. Measure idle CPU, timer lateness under I/O load, and the cost of
registering and waking many connections. Exercise cancellation during a
partial write, repeated runs, thread creation, and interpreter destruction
with native work in flight. These results and the cost of maintaining the
dependency must pass the production plan's gates before it becomes the
default.
