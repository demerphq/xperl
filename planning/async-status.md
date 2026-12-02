# XPerl async status

Updated 2026-12-01 on `xperl/main`.

XPerl has working experimental async execution, a task driver, and socket,
pipe, UDP, disk, directory, DNS, subprocess and TLS operations on their
documented supported builds. The remaining work is turning this into
a supported production system. The public I/O API uses the bundled libuv
event backend on supported Linux builds. TLS uses native stream completion
when its run, socket and available capacity permit it. Broader platform
support and sustained-load validation need more work.

## How the layers fit together

| Layer | What it does | Current state |
| --- | --- | --- |
| Execution | Saves a Perl call stack and resumes it later | Shared by generators and async tasks. Ordinary nested Perl helpers can await. |
| Tasks | Hold a result or exception and track dependencies | Async calls return `XPerl::Task` objects. Deferred results, collections, races, observer timeouts, cooperative cancellation, nested owned groups and awaited cleanup scopes are available. |
| Driver | Chooses which task runs next and handles timers | Built-in `run()` works. Execution is cooperative, with no scheduling checks added to ordinary opcode dispatch. |
| Event backend | Reports readiness or completed native work | The private interface supports both. Supported Linux builds select libuv; other configurations use Poll. |
| I/O services | Supply streams, datagrams, files, directories, child processes, name resolution and TLS | Raw streams and UDP use readiness; TLS selects native completion when eligible. Disk and DNS have separate native workers. Linux native subprocess capture owns the child and standard streams. |

Native callbacks collect results. The driver resumes Perl tasks after
collecting those results. This keeps Perl exceptions, cancellation and
cleanup under XPerl's control.

## What works today

`async sub`, lexical async functions, async methods and async multi
declarations create tasks. Awaiting an unfinished task can suspend the Perl
call chain; a finished task supplies its outcome immediately. `cede`
explicitly suspends and reschedules the current task. Supported localized
bindings and regex captures survive the
switch. Unsupported active localizations reject suspension before the
execution is detached.

Generators use the same suspension machinery. Ordinary generator calls
and task-owned `for` loops over `iter` relay awaits and `cede` while obtaining
values. The explicit `next_value` adapter remains available. `map` and
`grep` producer pulls retain their synchronous boundary.

The public I/O layer supports asynchronous stream reads and writes,
connection establishment and acceptance, deadlines and cancellation.
Disk and DNS use bounded native workers with separate queues. TLS supports
client and server connections and simultaneous reading and writing.
Ordinary blocking Perl I/O keeps its existing behavior.

`XPerl::Async::IO::UDP` preserves datagrams and empty messages on borrowed sockets.
`XPerl::Async::IO::Disk->read_dir` returns bounded complete directory listings and
closes the native directory before publication. `XPerl::Async::IO::Process->capture`
feeds input while draining bounded stdout and stderr, observes child exit,
and retains native responsibility for termination and reaping after task
cancellation. Subprocess capture currently requires the Linux native backend.

The bundled formatter now recognizes async declarations, generators,
`await`, `yield`, `defer`, roles, `implements` and multi patterns. It includes
regressions which compile source before and after formatting with XPerl.

Async I/O and default task cancellation use the ordinary exception
framework. Typed diagnostics retain OS and resolver codes, operation names
and write progress. TLS can add context for each affected operation without
changing the shared cause or another operation's progress.

Libraries can create a pending result and its separate resolver through
`XPerl::Task->deferred`. Settlement is one-shot. Losing the last producer
fails its unfinished task with a structured abandonment diagnostic.
Observers run on a later driver turn, and cancelling one observer leaves
its shared source and siblings alone.

`XPerl::Task::Channel` supplies FIFO communication with item and byte limits,
backpressure, close/drain and independent operation cancellation. Optional
pending-byte and pending-send budgets cover undriven sends too.
`XPerl::Async::IO::QueuedWriter` serializes bounded raw/TLS output and separates
queue admission from completed writes through `enqueue` and `finish`.
`XPerl::Async::IO::BufferedReader` adds exact, delimiter and length-prefixed byte
reads over raw or TLS streams, with bounded retention and frame retries.

Public-API fixtures demonstrate ordered stream sends, explicit
race ownership, and request lifetimes sharing a connection. Cleanup can
await child work after failure or disconnect, then escalate to explicit
termination when its grace deadline expires. The original exception
survives cleanup. Logical TLS observers can be cancelled without cancelling
their connection-owned read.

`XPerl::Task::Group` owns explicitly admitted child work and nested groups,
joins their lifetimes, and supports cooperative shutdown before forced
termination. `XPerl::Task::CleanupScope` joins body work before awaited
cleanup handlers, preserving primary exceptions and secondary failures.

## What just changed

Paired timer measurements isolate the main delay at 2,000 active pipes:
timers settle promptly, but their continuations wait behind runnable work.
A separate mixed-service probe verifies repeated TCP/TLS, disk, numeric DNS
and cancellation work, then checks native charges and descriptor retirement.
These finite Linux observations guide the remaining fairness and resource
work; they do not establish hard latency or memory guarantees. See
[timer measurements](libuv-backend.md#timer-settlement-and-continuation)
and [mixed resources](libuv-backend.md#repeated-mixed-service-resources).

The internal TLS completion transport now handles input too. It keeps
received ciphertext until the BIO accepts it, preserves data and terminal
outcomes across idle cancellation, and supports immediately ready zero-time
reads. The same TLS suite runs through native reads and writes, alongside
targeted ownership-race and Unix-domain tests. TLS now selects native input
and output at the handshake when the actual run uses libuv, the socket can
be identified exactly and native stream capacity is available. Otherwise
the connection uses readiness throughout its lifetime. Capacity fallback
does not hide allocation or socket failures. Descriptor checks after
PerlIO callbacks prevent adoption of a temporarily substituted socket.

TLS now has an exercised internal completion-output path. A backpressured
native write can coexist with decrypting reverse traffic, and its owner is
reused across runs. Cancellation, timeout and close retire the native work.
TLS cleanup preserves replacement descriptors and continues if descriptor
identification throws. The first XBench backpressure comparison showed
output-only completion taking about 12% longer. The later full-native
comparison favors native input and output on that bounded workload, with
precision limitations recorded in the report.
See [TLS completion output](libuv-backend.md#tls-completion-output).

The native completion experiment now has outgoing TCP and Unix-domain
shutdown. It drains admitted writes, preserves reverse traffic and retains
accepted native requests after logical cancellation. Repeating shutdown
reports the original callback outcome. FIFO output is rejected without
changing it. Raw public I/O uses the readiness transport.

The native completion path can adopt connected Unix-domain stream sockets,
including accepted pathname sockets. Owned reads/writes, peer half-close
and exact timeout progress under backpressure are exercised alongside TCP
and pipes. Raw public I/O keeps its borrowed-handle readiness semantics.

The driver now delivers I/O observations in slices, allowing a ready task
to run between them. Cancellation and deadlines remain active while an
observation waits. This bounds ordinary delivery's row examinations, but
the initial measurements show no timer-latency gain. Native polling and
other driver work need separate limits. See
[driver delivery slices](libuv-backend.md#driver-delivery-slices).

Idle handle validation now has a native path for ordinary filehandles.
With 10,000 parked TCP reads and a 200 ms timer, median process CPU time
fell from about 74 ms to 48–58 ms across two Linux benchmark rounds.
The driver performs the same
checks at the same points. Tied handles and custom PerlIO layers use the
Perl validator. Full scans remain a scaling cost. See the
[measurement and compatibility report](libuv-backend.md#idle-handle-validation).

Longer repeated-input measurements track read, timer and task progress in
100 ms windows through 2,000 pipes on Linux. They show progress during input,
along with larger timer delays at higher loads. These observations do not
establish a dispatch bound.
The report separates native readiness from read continuations and includes
instrumented and control runs. See [progress during repeated input](libuv-backend.md#progress-during-repeated-input).

Libuv 1.53.0 is bundled under `ext/XPerl-Async-IO-UV/libuv/`. Its extension builds
through the normal core build without requiring CMake or an installed
libuv. The implementation and tests live in the normal source directories.
Planning contains the reports.

Linux loop initialization now reports descriptor exhaustion without
aborting the interpreter. A local vendor fix removes the process-wide
signal lock's pipe allocation. Per-loop allocation errors follow normal
cleanup, and initialization can be retried when resources become available.

Public socket, pipe and TLS operations now wait through libuv. The disk
and DNS workers notify the same service. Raw socket and pipe operations
borrow the caller's handle and leave it and its aliases nonblocking.
Their reads run in the public task, so cancelling a pending read leaves
its input available to ordinary `sysread`. TLS takes ownership of its
socket when upgrade starts. Cancelling an active TLS operation closes the
transport. Cancelling an observer leaves its shared TLS read running.

Socket aliases share a native watch while retaining independent
subscriptions. Retiring the last subscription releases the watch's
duplicate immediately, so a pending close callback cannot delay peer EOF.

Native readiness bookkeeping now uses indexes for socket and subscription
lookup. Sparse notifications and cancellation no longer search every idle
native watch. The driver checks idle handle identities at most 64 task
dispatches apart, including when one task repeatedly yields, while polling
events and checking deadlines on every turn. Admission, event delivery and
I/O syscalls keep their own identity checks. Full handle and timer scans
remain scaling costs.

Socket callbacks now queue groups of subscribers without walking every
alias of that socket. Later subscribers join a fresh group. Snapshots
return the entire observed batch in its original order, preserving the
existing deadline behavior. This bounds per-socket callback work; total
batch delivery and task settlement remain proportional to the ready work.

XBench diagnostics now separate native loop time from event construction
and scheduler work under repeated pipe input. The profiles show why byte
throughput alone is misleading: when input accumulates, many reads need no
new readiness notification. Native loop time does not dominate the measured
512-reader workload. Total dispatch bounds and sustained-load validation
remain open.

Public stream regressions now cover successful short writes, zero-time
reads and writes under backpressure, and accepted sockets used across
separate runs. A mixed-workload test combines bidirectional TCP and TLS,
disk and DNS requests, timers, runnable tasks and repeated cancellation.
These bounded tests pass across the Linux build matrix. Sustained-load
measurements remain separate work.

Native waits return for Perl signal handlers and scheduler changes. A fresh
timer-only wait can load the native extension, but creates no libuv loop or
file descriptors. Its signal-aware sleep uses the original task deadline.
A forked child with inherited
native state uses Poll without touching its parent's loop. Unsafe Perl
signal mode uses Poll too.

The native service survives separate calls to `run()`. A cancelled task can
finish before its native request has physically retired. The service keeps
the request's storage until retirement, and later runs can make progress on
that cleanup. It does not provide background progress between runs.

Final native teardown no longer waits for the creator thread to exit.
An embedding host can stop an interpreter and destroy it from another
thread. Interpreter destruction and owner-thread exit claim each service
once under a lock, then drain its native close callbacks. Tests keep another
interpreter alive and check descriptors after each destruction, including
a race with owner-thread exit. This is validated for the pinned Linux
backend and does not permit moving live operations between threads.

We also fixed a deadline interaction: collecting one expired write's
progress could advance another write whose deadline had already expired.
The driver now withdraws the observed batch before collecting progress or
publishing timeout results.

Native service and watch setup failures returned to XS retain typed errno.
A write keeps its known byte progress alongside the native cause. A parent
task can catch a failed first registration without the driver attempting
another initialization before that handler runs.

Terminal failures in the completion-stream experiment now retain native
error information and bytes written before failure through the exception
framework. A timeout can occur before native completion, so ordinary timed
writes report unknown progress. Stream adoption now preserves OS and libuv
errors as diagnostics with known zero transfer. Failed adoption leaves the
caller's handle usable and releases its duplicate before delivering the
exception. Capacity failures now identify the resource, its limit, the amount
retained and the requested amount. Rejected requests and allocation failures
report zero transfer. Failed withdrawal and unavailable exact-progress
evidence now retain structured errors with unknown progress. They abort
the run instead of publishing a timeout with a guessed byte count. Invalid
arguments and busy directions use known-zero I/O failures. Constructors
share public byte and timeout validation. Large reads can complete short,
and long finite timeouts preserve their scheduler deadline. Production
raw completion-transport compatibility and broader platform ownership remain
open. TLS integration is implemented on supported Linux builds.

## What remains

1. **Scalability and fairness.** Native handle scans now span a bounded
   dispatch interval, including short ready queues. Event polling
   and deadline checks continue on every turn. Measure dense event storms
   and broaden connection-count, memory, latency and mixed-workload tests.
   A finite 5000-pipe burst now separates backend wait, scheduler settlement
   and timer dispatch costs. It exposes long batch latency without showing
   permanent starvation. Whole-handle and timer scans remain scaling costs.
   Fresh-process TCP measurements now reach 10,000 idle connections on the
   main Linux build: about 153 MiB RSS and 13.7 KiB additional private
   memory per connection. A single timer wait adds about 30 ms of latency
   at that size. Reuse measurements show private memory near 146 MiB from
   cycles 10 through 20, with descriptors returning to baseline every cycle.
   Longer runs, mixed-traffic memory bounds and sustained-load behavior
   remain open.
2. **Platform coverage.** The native backend currently supports Linux
   dynamic-extension builds. Other configurations load an unavailable stub.
   Windows socket fallback passes the current async regressions; native
   Windows services and static-link symbol isolation remain unfinished.
3. **Rollout.** Complete the supported-platform policy, broader CI, release
   validation and upstream maintenance procedures. The installed-base smoke
   check now passes on the main Linux build.

Replacing borrowed raw I/O with completion-driven transports remains an
investigation. Those transports need
compatible byte ownership and progress guarantees before replacing the
current operations. Socket writes retain `MSG_NOSIGNAL`; a replacement
must preserve its signal behavior. The separate XS TLS optimization is
unbuilt and unmeasured. The public service inventory is implemented, while
The initial experimental API review is complete; production gates remain open.

The saved stack contains Perl frames, not native C frames. An unresolved
await cannot cross an active XS or similar native callback. Tasks do not
move between interpreters. These are execution boundaries, independent of
the event backend.

## Capability target

PAGI is the baseline for the coordination and I/O facilities supplied by
XPerl base. Its author should be able to build a native implementation
without Future::AsyncAwait, IO::Async or another external async framework.
The Linux component fixtures now demonstrate the minimum coordination
facilities using base APIs, without private scheduler state. They do not
constitute a PAGI conformance run. Native production readiness, portability
and broader rollout validation remain open.

Implementing or bundling xPAGI is a separate decision. WebSocket and HTTP/2
protocol libraries are outside the current base-distribution scope.

## Validation and further reading

The complete async matrix at `35ab74b005` passes every Linux configuration,
including both sanitizer jobs, Windows fallback and macOS Intel fallback.
The initial public API checklist and documentation effort are complete.
Interfaces remain experimental; broader production qualification is separate.

The clean `d70a13c358` checkpoint completed on 2026-12-01: an ordinary
unthreaded GCC 13.3 `-O3` build passed the complete core and separate Porting
suites, then the expanded installed-library smoke, including UDP, directory
reads and subprocess capture. The Winsock follow-up at `582ca5b7ae` passes
the hosted Windows async suite and focused ordinary/sanitizer checks.
The final documentation pass at `46095ff31e` validated all standalone
programs, scheduling variants, POD rendering and cross-references.
See the production plan for exact revisions, scopes and log locations.

The async and generator regressions pass. The bundled backend passes on
the main Linux build, threaded and unthreaded RC/debug builds, threaded
and unthreaded sanitizer builds. A fresh distribution-only build at
`5d58626f65` passes the complete core suite on unthreaded ordinary-stack
Linux with GCC 13.3 `-O3`. Its installed-base smoke covers
deferred results, observer cancellation, abandonment, pipes, disk, DNS and
verified TLS. Its module search path is restricted to installed private and
architecture libraries, with no site/vendor modules. It checks every loaded
Perl module's origin. The source-tree suites cover queues, races and
shared-request coordination.
Native and non-TLS async sanitizer runs include full leak checking without
suppressions. TLS uses the existing suppression for OpenSSL DH parameters
retained by loading IO::Socket::SSL alone. The formatter suite passes, and
the porting failures found during integration
were corrected and rechecked. These results do not establish Windows
support or production scalability.

The complete Porting suite passes in the Git checkout too, including checks
unavailable in a distribution archive. This checkpoint completed on
2026-11-29. Subsequent changes need their own validation.

- [Production plan and capability target](async-production-plan.md)
- [Native libuv implementation and validation](libuv-backend.md)
- [Write deadlines and progress](libuv-write-progress.md)
- [Private event-backend contract](event-backends.md)
- [Task and driver API](../lib/XPerl/Task.pm)
