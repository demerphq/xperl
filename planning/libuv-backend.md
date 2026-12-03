# Native libuv backend

The native extension lives in `ext/XPerl-Async-IO-UV`, its scheduler adapter in
`lib/XPerl/Task/Backend/Libuv.pm`, and its stream regressions in `t/op/async_uv*.t`.
The normal core build compiles the bundled library directly. Planning
contains reports rather than an alternative build or implementation.

We bundle libuv **1.53.0**, commit
`840404ce8ba7cc0204be52389a6cfff9f2c90fb6`. Its headers
and loaded library must both report that version. The system libuv is
not used. The upstream sources, licenses and import digests are under the
extension's `libuv/` directory. `README.vendor` explains how to update them.

The native backend currently builds on Linux with dynamic extensions.
Other configurations build an unavailable stub. Supported Linux builds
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

Unix-domain regressions cover socketpairs and accepted pathname sockets,
cross-run read suffixes, simultaneous reading and writing, and input EOF
with reverse traffic after peer half-close. The existing write-progress
fixture includes Unix-domain backpressure and compares the exact payload
prefix and reported count through peer EOF. Adoption fault injection covers
allocation, initialization and open failures, reentrant descriptor reuse,
and retry. This extends native transport parity on Linux. It does not
establish TLS integration or Windows behavior.

Native outgoing shutdown now drains accepted TCP and Unix-domain writes,
including a successor waiting for a cancelled write's callback. Input stays
usable after output closes. Cancellation before native submission removes
the reservation. After acceptance it ends logical interest while the native
request lives through its callback. Repeated shutdown returns that callback's
outcome, including failure. Immediate rejection permits writes and retry.
FIFOs reject shutdown before libuv can disable output. Half-close affects
all descriptor aliases, including the original Perl filehandle.

The shutdown regressions compare the complete peer input through EOF after
backpressured writes, and check cancellation, expiry, close, reverse traffic
and request retirement. Native fault injection exercises immediate rejection
before error delivery and callback failure retained across repeated shutdown.
It substitutes the callback error after a real shutdown. Its peer EOF check
does not establish that every failed native shutdown closes output.

The extension rebuilds without warnings on the main ordinary Linux build,
threaded and unthreaded RC/debug builds, and threaded and unthreaded ASan
builds. The async, generator and native-service suites pass on that matrix.
Leak checks use full destruction and no suppression outside the TLS/mixed
fixtures, which retain the existing OpenSSL baseline suppression. The
manifest and POD Porting checks pass. A simulated unavailable backend skips
the local-stream fixture before loading the Unix-only socket module.
Logs are under `tmp/async-completion-local-20261130/`. This is subsystem
and extension-build validation, not a new complete-core checkpoint.

Poll is the fallback for unsupported builds, unsafe Perl signal mode,
and forked children with inherited native state. The child does not enter
or close the parent's libuv loop. Forking with active native operations
remains unsupported. A fresh timer-only wait can load the extension but uses
an FD-free native sleep, without creating a libuv service or loop.

## Public readiness

### TLS completion output

The TLS transport has a privately selected completion writer for output
which encounters backpressure. It keeps an immutable ciphertext prefix
until the native write finishes. The pump can receive and decrypt peer
input while that write is pending. Completion only wakes the pump; it does
not call OpenSSL or resume a Perl body from a native callback. Submission
runs outside the SSL engine guard.

The prefix stays in the TLS output queue until acknowledgment, so its flush
target and queue limit include pending output. The native request owns an
additional copy until physical retirement. Successful admission drops the
Perl submission's payload reference, since C owns its bytes even when the
write is queued. Ordinary Perl temporaries may retain storage, so this is
earlier reference release rather than a measured process-memory saving.
Cancellation and timeout close
both the native owner and the original transport. Cleanup checks descriptor
identity so it cannot close an unrelated replacement. If a PerlIO callback
throws during identification, independent SSL and task cleanup continues.

The regression observes the same physically pending write before and after
decrypting reverse traffic. It compares the final plaintext exactly, forces
a new native write on the same owner in a later run, and exercises timeout,
cancellation, replacement, native write failure and throwing descriptor
callbacks. The existing TLS suite is exercised with this selection too.

In the initial output-only prototype, readiness was the default.
On 2026-11-30, unthreaded Linux, GCC 13.3
`-O3`, an 8 MiB one-way loopback workload with a requested 4 KiB send buffer
took 3.166/3.116 seconds on the preceding TLS code and 3.148/3.169 seconds
on the revised readiness path, across opposite process orders. Completion
output took 3.540/3.530 seconds. XBench used a 5% precision target and
5–12 samples with a 20-second sample budget. All reached the target except
the first revised-readiness round. Native-owner admission was recorded in
both completion rounds. These are transfer means, excluding handshake,
from one machine. They show a cost under this backpressure workload, not
a throughput improvement. Source hashes, settings and samples are under
`tmp/async-tls-completion-20261130/`.

Native ciphertext input now uses the same owner. Submission happens after
leaving the SSL engine guard. A completed read stays on the connection until
its bytes have entered the BIO. Idle cleanup cancels speculative reads, then
checks whether publication won that cancellation. It keeps successful bytes,
EOF and genuine failures for the next run. Only its own cancellation is
discarded. Once selected, native input never falls back to raw reads, which
could skip a prefix retained by native read-ahead.

Zero-time reads use a nonblocking scheduler probe before deciding that input
is unavailable. Both an existing pending request and a result published
before its observer runs must get a chance to reach the BIO. A progress
wakeup is only a hint: if the pump fails before the reader resumes, the
reader preserves that failure instead of replacing it with a generic closed
handle error.

The native stream's 64 KiB read buffer and a terminal task's maximum 32 KiB
result are separate from the BIO's 64 KiB input limit. OpenSSL allocations
and Perl temporaries need their own accounting. The ownership regressions
cover both publication orders around idle cancellation, retained bytes,
EOF and failures across runs, malformed native results and an interrupted
BIO handoff. They include Unix-domain TLS and the existing TLS suite with
the native transport selected.

TLS now selects this transport during the handshake when the actual run
uses libuv and a native owner can be admitted. Capacity is checked after
PerlIO callbacks, before descriptor duplication. A full service selects
readiness without raising a capacity exception. Real allocation and socket
failures retain their diagnostics. The choice is fixed for the connection,
so later capacity changes cannot skip input retained by either transport.

Native adoption compares the descriptor, device and inode with the socket
identified before the handshake. This catches callbacks which temporarily
return another socket, including replacement at the same descriptor number.
Builds unable to represent that identity exactly select readiness instead.
Tests exercise mixed native/readiness peers, capacity consumed by a callback,
deferred owner retirement, forced Poll, expired handshakes and descriptor
replacement with and without a full service.

This integration does not enable the optional native SSL codec helper.

On the same Linux/GCC configuration, a subsequent XBench comparison uses
2 MiB transfers and the same requested 4 KiB send buffer. Each sample
creates a TLS pair, then times the verified transfer without handshake.
The table gives transfer means in milliseconds across opposite process
orders:

| Transport | First order | Reverse order |
| --- | ---: | ---: |
| Pre-integration readiness | 595 | 680 |
| Current readiness | 643 | 686 |
| Native output only | 760 | 741 |
| Native input and output | 364 | 488 |

The 5% precision target was missed by the first baseline/readiness rounds
and the reverse full-native round. Other rows reached it. Native owner
admission was recorded, and all transfers verified their byte count and
contents. These bounded measurements favor investigating full native
transport selection. Sustained-load fairness and connection scale need
separate measurements. Source hashes, settings and samples are under
`tmp/async-tls-input-20261130/`.

### Socket watches

Socket aliases share one poll handle and duplicate descriptor. Each task
keeps its own one-shot read or write subscription. A ready subscription
does not finish subscriptions for the other direction, and cancellation
does not remove another task's interest. Pipes use independent watches
because different opens of a named FIFO can have different hangup state.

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

## Ownership and byte handling

The native service belongs to an interpreter and survives separate `run()`
calls. Each run has a facade mapping its tokens to native request identities.
Libuv callbacks record C results. After `uv_run` returns, the driver accepts
those results and decides which Perl tasks to resume.

A read result is itself the submitted task. Bytes remain in the native
stream until native acknowledgment. If a deadline wins before that point,
the next reader can receive them. A shorter read leaves the suffix.

Native reads accept input while publishing the terminal task result and
queuing observer notification in one nonthrowing C commit. Deferred
resolvers and native completion reads share the private publication helper.
It prepares storage first, then checks the task, run token, native request
and reserved prefix before committing. Cleanup holds the stream owner until
publication and logical retirement finish.

Preparation includes small hashes which would otherwise allocate while
deleting an entry. Removed values stay alive until after publication, so
their cleanup cannot run Perl halfway through accepting input. Internal
integer stores avoid taint and annotation hooks. The result retains its own
taint and annotations.

This fixes a private proof bug where acknowledgment consumed the prefix
before the task published success. With `abcdef` buffered, a throwing
signal could fail the first read and leave only `def` for its successor.
The regression now checks both sides of the commit. Interruption before
commit leaves `abc` for a later read. After commit, both parked observers
receive `abc` and the successor begins at `def`. Cancellation during input
conversion and stale IDs cannot consume the reservation. The public
readiness API uses a separate path.

The native, scheduler and deferred-result checks pass on the main Linux
build and threaded/unthreaded RC/debug and ASan builds. Leak checks are
unsuppressed. Taint-mode regressions cover both native reads and deferred
results. The annotation-hook restrictions were reviewed in source, without
claiming a separate value-magic build result. The embedding survivor test
uses distinct bytes and checks that each next read is physically parked,
so retained old input cannot make the lifetime test pass accidentally.

A focused XBench comparison measures creating, resolving and fetching a
deferred result before and after the extra preparation and lifetime holds.
On 2026-11-29, unthreaded Linux, GCC 13.3 `-O3`, with hash seed zero and
50 ms target batches, the original/new means were 5.135/5.238 microseconds
in one process order and 4.633/4.867 in the reverse order. That is about
2–5% more time for this workload. One case reached its sample limit without
meeting the 2% precision target. The comparison uses the earlier prototype,
not a complete native-stream throughput baseline. Initial shorter batches
showed larger process variability. Both sets of raw samples, intervals and
scripts are retained in `tmp/async-read-integration-20261129/`.

A write owns a C copy until its callback runs. Cancellation removes logical
interest without freeing that copy. A successor can be accepted while the
old write retires, but native submission waits behind it. Requests and
bytes stay charged until retirement. Readiness watches connect the existing
disk worker's notification pipe. The worker remains the sole drainer and
holds no pointer to a libuv handle through this bridge.

The scheduler can attach to an existing service and retire old work during
a later timer-only run. The proof does not provide background progress
between runs.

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

This fixes retention when a foreign thread destroys an interpreter while its
creator stays alive. The embedding host must stop executing the interpreter
first. Ordinary loop operations keep their original thread affinity. This
exclusive final-close path is validated against the pinned Linux backend,
not a portable live-loop migration API. Native close callbacks use no Perl
state. Record identity avoids depending on a possibly reused pthread id.

A native barrier forces finished-thread detach in both orders: interpreter
destruction before owner cleanup and owner cleanup before interpreter
destruction. A mutex protects the references. The embedding probe keeps two
interpreters and loops alive on one OS thread, destroys either first, and
checks the survivor across repeated full destruction.

The foreign-destruction regression keeps the creator alive with a separate
interpreter and pending read. After each foreign destruction, the process
descriptor count returns to the warmed baseline while the survivor keeps
using its loop. The destroyed context has a pending read, blocked TCP write and
readiness watch. Another case pauses thread exit after it claims one of
several services, removes a middle service from another thread, and verifies
both cleanup references and the final descriptor baseline. Checking only
after thread exit would miss the original retention bug.

## Adoption and bounds

Adoption explicitly owns a close-on-exec duplicate above descriptors 0–2.
It accepts connected Internet stream sockets and POSIX pipes. Duplicate
wrappers for an endpoint and access mode are rejected. Closing the original
Perl handle leaves the duplicate alive. Nonblocking flags affect aliases;
callers must not consume the endpoint through another API while the proof
owns its input.

The private wrapper owns the duplicate. Pending operations retain that
wrapper from construction through logical settlement, including before the
first `run`. Dropping its final reference schedules native close. Explicit
`close_stream` and service teardown can close it earlier. Constructing the
wrapper before native adoption also protects against a signal throwing
just after the duplicate was installed.

Adoption errors retain OS errno or the signed libuv status and name through
the ordinary exception framework. Adoption has not transferred application
data, so these failures report known zero progress. Shared service setup
cannot know a public operation's progress and keeps that distinction.

Failed adoption closes its duplicate before delivering an exception. An
initialized libuv handle finishes closing through its callback. This lets
an exception handler reset the service or reuse the descriptor safely.
The wrapper passes the live Perl handle into XS. Perl callbacks during
conversion can close a handle or reset the service, so native adoption
resolves the descriptor before looking up the service. Tied handles are
rejected. Raw-descriptor callers of the private XS entry point retain
responsibility for their descriptor's lifetime.

Adoption regressions pass on the main Linux build and threaded/unthreaded
RC/debug and ASan builds. Descriptor-exhaustion runs use a limit of 256.
Test-only linker wrappers inject allocation, initialization and open
failures for pipes and TCP sockets. The exception hook immediately reuses
the released descriptor and resets the service, then the test checks input
and retries adoption. Non-TLS leak checks are unsuppressed. Results are in
`tmp/async-adoption-20261129/`.

Destruction only visits an existing service on its owning thread. It does
not create a loop, pump events or throw on a stale ID. Interpreter shutdown
handles global cleanup. A cancelled write can outlive its logical task, and
closing the last owner can stop its remaining output. Native buffers survive
until their callbacks retire them. The public stream API remains unsettled.

Experimental completion limits are sixteen live streams, a 64 KiB input
buffer per stream, bounded request counts and sixteen MiB of write storage.
Public readiness subscriptions and callback fan-out have no fixed cap.
Closed streams release their slots after the close callback and final
request retirement. These are proof limits, not proposed defaults.
The wrapper destructor does not pump the loop to make room for another
stream.

Capacity rejections identify the resource, its limit, the amount retained
and the requested amount through `ERROR_ASYNC_IO_LIMIT`. A rejected operation
has transferred no bytes. Counts include native resources awaiting retirement,
so cancelling an older task does not automatically make room for another.
Request and write-buffer allocation failures retain `ENOMEM` with known zero
transfer. Invalid arguments and competing readers or writers are separate
private API errors.

Ownership regressions pass on the main Linux build and the threaded and
unthreaded RC/debug and ASan builds. Native sanitizer tests use unsuppressed
leak checking. TLS and mixed-workload sanitizer runs use the existing narrow
OpenSSL DH-parameter suppression. Its summary output must be disabled for
subprocess tests that compare exact output. The initial run exposed that
runner issue, and the same checks pass with summary printing disabled.
Logs and negative controls are in `tmp/async-stream-owner-20261129/`.

The native SIGPIPE guard covers write submission and harvesting which can
execute native writes. The private `_pump` helper retains its ten
millisecond bound for direct probes. The public wait does not wake at that
interval. It waits for events, deadlines or signals.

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
Logs, the original abort's debugger trace and benchmark samples are in
`tmp/libuv-proof-20261128/` in the workspace.

## Results

The bundled extension passes its stream, deadline, module-load and embedding
regressions on Linux x86-64 with GCC. This includes the main threaded
ordinary-stack build, threaded and unthreaded RC/debug builds, and threaded
and unthreaded ASan/debug builds. Sanitizer runs use full interpreter
destruction and leak checking without suppressions. The unthreaded builds
skip the simultaneous-interpreter test because they lack multiplicity.

A fresh tree copied only from `MANIFEST` discovers both native I/O extensions
with an ordinary Configure run, builds them without requiring CMake or an
installed libuv, and passes the native regressions. The unavailable stub compiles and loads
without libuv. The Linux shared object exports only its Perl bootstrap,
has no dynamic libuv dependency, and keeps using 1.53.0 when the system
libuv is preloaded. These checks validate the current Linux build path,
not Windows or static native-backend support.

Coverage includes retained bytes after timeout and conversion failure,
sticky EOF, successor operations, cancellation during admission, failure
after accepted submission, expired queued output, alias rejection, reclaimed
stream slots, queued-retry SIGPIPE, retirement during a later timer-only
run, worker notification, and joined/detached interpreter cleanup with a
native worker still blocked.

The initial throughput comparison used one loopback TCP connection, 256 MiB
per sample and 64 KiB write chunks on the same threaded XPerl 5.45.5.
It excluded connection setup and teardown, warmed each adapter once,
alternated adapter order and collected five samples. The build used GCC
through ccache with `-O3` for XPerl and the XS proof, and libuv's
RelWithDebInfo `-O2 -g -DNDEBUG`, on Linux x86-64, measured on 2026-11-28.

| Adapter | Median seconds | MiB/second | Individual seconds |
| --- | ---: | ---: | --- |
| Existing Poll transport | 0.290107 | 882.4 | 0.285236, 0.290107, 0.316510, 0.313291, 0.282904 |
| Native proof | 0.278860 | 918.0 | 0.266998, 0.283638, 0.286014, 0.278860, 0.270231 |

This is a small local baseline comparing complete adapters, including
different task and copying costs. It does not isolate libuv or measure
high connection counts. The proof also lacks some public error semantics,
so these numbers do not establish production performance.

## Public readiness comparison

On 2026-11-28, `Porting/async-io-bench.pl 256 5` compared the same public
I/O operations under forced Poll and libuv readiness, plus the native
completion-stream experiment. Each sample transferred 256 MiB over one
loopback TCP connection in 64 KiB chunks. Setup was excluded, each adapter
was warmed once, and adapter order was reversed between samples. The
threaded ordinary-stack XPerl 5.45.5 build used GCC `-O3` on Linux x86-64.
Other validation jobs had finished for the recorded run.

| Adapter | Median seconds | MiB/second | Individual seconds |
| --- | ---: | ---: | --- |
| Public I/O, Poll | 0.431571 | 593.2 | 0.431874, 0.432055, 0.426318, 0.423699, 0.431571 |
| Public I/O, libuv readiness | 0.430162 | 595.1 | 0.445338, 0.430162, 0.425518, 0.428956, 0.434138 |
| Native completion experiment | 0.425107 | 602.2 | 0.425107, 0.432397, 0.423231, 0.422562, 0.441105 |

The public adapters have similar throughput in this workload. This does
not measure sparse activity across many connections. The native completion
experiment has different semantics and is included for context, not as a
direct regression comparison. Earlier runs overlapped compilation or test
jobs and had visibly wider timing variation. Their raw results and this
run's configuration are in `tmp/async-public-uv-20261128/` in the workspace.

## Native readiness bookkeeping

The service indexes socket identities and subscription IDs, so registering
or cancelling one socket does not search every native watch. It collects
notifications in a ready list which remains intact until the corresponding
subscription is acknowledged or cancelled. Repeated event snapshots do not
consume bytes or discard notifications.

Each watch counts its read and write subscriptions which are awaiting
notification. Updating an alias does not recount the other subscriptions.
A callback still visits the subscribers of its own endpoint. Waking a
socket with many subscribers necessarily has a different cost from sparse
activity across independent sockets.

The indexes use C allocations because native owner-thread cleanup can
outlive the interpreter. Bucket arrays retain their peak capacity until
service reset or teardown. Subscription storage is freed on release, and
watch storage is freed by its native close callback.

The public driver has a separate cost: `_poll_io` validates every active
Perl handle to detect `CORE::close` and descriptor replacement. This remains
a scan of active operations, but since 2026-12-03 it runs only after the
interpreter has closed or replaced a descriptor (`PL_fd_generation`), or
once a second as a fallback. In a threaded DEBUGGING build, a yielding task
beside 10,000 parked socket reads went from about 505 to 28 microseconds
per turn (15 with none parked). A server that closes connections
constantly still sweeps at most every 64 dispatches, as before.

Pending timers are not a comparable cost. A pipe ping-pong between two
tasks took about 1.07 ms per round trip with no timers and 1.23 ms with
10,000 pending 60-second timers in the same build. Every wait in that
loop was a zero-timeout `epoll_pwait`, so the round-trip cost is
interpreter work, not sleeping.

On 2026-11-29, `Porting/async-readiness-bench.pl` compared the native backend
before and after indexing, using independent Unix stream socketpairs.
The baseline extension was built from `37e8c90dc5`, with the same bundled
libuv objects and interpreter as the candidate. Separate processes verified
which extension was loaded before timing. The build was threaded,
ordinary-stack XPerl 5.45.5, GCC 13.3.0 `-O3`, Linux 7.0.0-43-generic x86-64.
The descriptor limit was raised to 32,768 for both versions.

Each figure is the median wall time of three samples, in milliseconds.
Socket creation and service teardown are excluded. Registration includes
an initial zero-time wait to arm the kernel watches. The sparse phase
performs 25 wake, consume, release and re-register cycles, with one ready
socket per cycle. Cancellation uses the same seeded permutation before
and after. Native close callbacks are drained in a separate phase.

| Sockets | Register, before → after | Sparse cycles, before → after | Cancel, before → after | Retire, before → after |
| --- | ---: | ---: | ---: | ---: |
| 100 | 0.557 → 0.584 | 0.396 → 0.351 | 0.226 → 0.214 | 0.015 → 0.008 |
| 1,000 | 8.800 → 6.255 | 1.042 → 0.467 | 5.014 → 2.378 | 0.808 → 0.041 |
| 5,000 | 116.059 → 36.544 | 4.843 → 0.556 | 98.134 → 15.406 | 28.708 → 0.298 |

At 5,000 sockets, the registration samples were
116.059/113.309/117.372 ms before and 37.789/35.727/36.544 ms after.
Process CPU was also recorded through `times`. Its 10 ms tick resolution
rounds short phases to zero. Registration CPU at 5,000 sockets fell from
120 to 30 ms, and cancellation CPU from 100 to 10 ms.

The public-driver workload was measured separately. At 1,000 sockets,
registration changed from 909.457 to 860.055 ms and the sparse phase from
206.161 to 203.432 ms. Cancellation changed from 52.077 to 42.700 ms, and
callback retirement from 1.423 to 0.166 ms. The remaining handle-validation
scan dominates these end-to-end costs.

On this 64-bit build, each interest gains 48 bytes and each watch gains
40 bytes. At 5,000 independent watches, records and bucket arrays occupy
1,811,072 bytes, compared with 1,240,000 bytes for the earlier records.
After retirement, the 131,072 bytes of bucket capacity remain available
for reuse. These figures exclude allocator overhead, the service record,
Perl task storage and kernel resources. The service record gains 40 bytes.

Reproduce the native comparison with a descriptor limit high enough for
three descriptors per socketpair:

```sh
ulimit -n 32768
./perl -Ilib Porting/async-readiness-bench.pl 100,1000,5000 25 3 facade
./perl -Ilib Porting/async-readiness-bench.pl 100,1000 25 3 public
```

Configuration, all sample values and the isolated baseline build helper
are in `tmp/async-readiness-20261129/` in the workspace. The initial
5,000-socket public-driver run was stopped after several minutes and is
not included in the comparison. Earlier facade measurements charged
initial kernel arming to the sparse phase. The table uses the corrected
phase boundaries for both versions.

The poll allocation bug found during review is fixed. The regression
forces watcher-table allocation to fail, verifies that existing watches
survive, retries with a different event mask, and closes a failed watch
without retry. Registration errors propagate as structured failures rather
than readiness notifications. The importer reapplies the local libuv fix
and records both original and shipped source digests.

## Dispatch-stage measurements

`Porting/async-dispatch-bench.pl` separates native loop time, event-row
construction, backend work and settlement inside the scheduler poll. It
uses XBench to sample drain time per verified byte and XStats to summarize
the stages from the same workloads. The optional native clock wrapper is
linked into a separate extension by `Porting/build-async-dispatch-probe.pl`.
It adds no instrumentation to the normal native library.

The 2026-11-29 measurements use runtime code at `84eb0eaf9f` and the
benchmark in `a9d33e675a`, on unthreaded ordinary-stack Linux, GCC 13.3
`-O3`, libuv 1.53.0 and a descriptor limit of 32768. Each workload ran in
instrumented/control order, then control/instrumented order. XBench used
at least eight sample workloads, a five-percent drain-time precision
target and a 30-second budget per case. Every case met that target. Stage
precision was not an independent stopping condition. Raw observations,
bootstrap intervals, source/library digests and build commands are retained
under `tmp/async-dispatch-20261129` in this workspace. The accepted results
are in `validated/` for 2 ms input and `paced/` for 100 ms input.

An initial pilot checked wrapper task state without proving that the child
reads had installed their watches. It could include read admission in the
measurement and is excluded. The final benchmark checks the actual I/O
registrations and starts the competing tasks before releasing the producer.

A producer sends eight waves at a requested 100 ms interval while readers,
a timer and a yielding task compete. Each read requests one byte, making
task creation and resumption a substantial part of the workload.
At 512 pipes, every byte required a
readiness observation: 4096 observations for 4096 verified bytes. These
are cumulative milliseconds over a workload, not time for one event:

| Stage | First instrumented process | Reverse-order instrumented process |
| --- | --- | --- |
| Scheduler poll, total | 275.80 | 225.98 |
| Native loop | 10.96 | 14.27 |
| Native event-row construction | 10.36 | 9.24 |
| Other backend work | 34.36 | 28.05 |
| Settlement inside the poll | 21.68 | 35.21 |
| Other poll work | 198.45 | 139.21 |

The total includes the five component rows below it. Other backend work is
a residual, including guards, conversion and measurement overhead. Other
poll work includes identity checks, timer handling and loop bookkeeping.
Neither residual identifies one function as the cause. The mean of each
workload's longest poll was 6.27 ms in the first process and 11.36 ms in the
reverse-order process. These are means of maxima, not latency percentiles.

Instrumented drain times were 722.08 ms and 735.15 ms. Corresponding control
means were 724.83 ms and 735.83 ms. Producer pacing constrains those times;
their similarity does not make instrumentation free. Profiling changes how
many yielding turns fit between arrivals, and the stage totals vary between
processes. The results identify work to investigate, not a throughput gain
or a stable tail-latency bound.

The faster-input case sends 32 waves at a requested 2 ms interval. At 2000
pipes, it verifies 64000 bytes but records only 2000 readiness observations:
the producer gets ahead, and later reads find bytes already buffered. The
instrumented process means drain in 2375.54 ms and 2424.79 ms, with only
35.81 ms and 36.69 ms inside scheduler polls. That workload chiefly measures
reader execution outside event dispatch. Even the slower 2000-pipe case
does not rearm before every arrival. Do not treat its verified-byte count
as a count of native notifications.

Repeat the two loads with `--waves 8 --interval 0.1` and
`--waves 32 --interval 0.002`, using `--counts 128,512,2000`. Use the probe
for stage accounting and the ordinary library with `--no-instrument` for
the control. Preserve whole observed batches. Native-loop and row-creation
time do not dominate the 512-pipe workload, so these measurements do not
justify a conversion rewrite as the main throughput optimization. They
also do not establish fairness under an indefinite event storm, total
resource bounds or a per-turn settlement limit.

## Progress during repeated input

Completing every read does not show whether other tasks waited too long
along the way. The dispatch benchmark's `--fairness` mode records reads,
timer continuations and a yielding task in 100 ms windows. Empty windows
stay in the report. Instrumented windows record readiness rows when the
backend returns them. This distinguishes when the application consumes
read results from when the backend reports readiness.

The producer reports its actual elapsed time and worst wave-start delay.
The contender's longest gap includes both endpoints of the measurement.
Timer lateness is measured at continuation, including any wait in the
runnable queue. A timer still pending at drain completion has no observed
continuation latency. Its overdue time is reported separately. Missed ticks
are not replaced with synthetic samples.

The 2026-11-29 measurements use runtime `659a7863f0`, unthreaded
ordinary-stack Linux, GCC 13.3 `-O3`, libuv 1.53.0 and a descriptor limit
of 32768. A separate process sends 256 waves at requested 20 ms intervals.
Each observation lasts about 5.1 seconds. Each case has a warmup and three
measured observations controlled by XBench. The five-percent drain-time
precision target is met in all cases. This is mostly producer-paced elapsed
time. Precision stopping does not independently cover the latency maxima.

The workload ran in instrumented/control order, then control/instrumented
order. The instrumented library wraps `uv_run` in a separate extension.
The control uses the ordinary library, with the progress clocks enabled
but no stage wrappers. No builds or test suites ran alongside these
measurements. All bytes were verified, and window totals reconcile with
the workload totals.

The table gives the largest observed value across the measured samples in
both orders, in milliseconds. Native calls and driver polls are nested
stages. Their maxima may come from different calls and must not be added
or subtracted. Contender gaps and timer lateness measure different tasks.

| Pipes | Native call, instrumented | Driver poll, instrumented | Contender gap, instrumented | Timer lateness, instrumented | Contender gap, control | Timer lateness, control |
| --- | --- | --- | --- | --- | --- | --- |
| 32 | 0.150 | 1.143 | 3.153 | 2.881 | 2.980 | 2.601 |
| 128 | 0.214 | 3.555 | 12.198 | 9.957 | 12.013 | 10.560 |
| 512 | 0.580 | 11.567 | 21.009 | 19.619 | 25.320 | 24.066 |

Reads, timers and the contender progress in every complete 100 ms window
inside the producer's active period. At 32 and 128 pipes, readiness rows
appear in every such instrumented window too. At 512 pipes, 41 of the 300
instrumented windows have no readiness rows. Verified read continuations
run in those windows, but the counters cannot tell which reads found
buffered input and which followed an earlier notification. That case
demonstrates application progress under load without establishing
continuous native readiness. Similar drain times
in both modes do not make the clock wrappers free.

A supplementary run sends 32 waves at 100 ms intervals, with 512 and 2,000
pipes. It runs control then instrumented, with a warmup and three measured
observations per case. All drain-time precision targets are met. The
producer takes about 3.1 seconds. The same largest-observed convention gives:

| Pipes | Native call, instrumented (ms) | Driver poll, instrumented (ms) | Contender gap, instrumented (ms) | Timer lateness, instrumented (ms) | Contender gap, control (ms) | Timer lateness, control (ms) |
| --- | --- | --- | --- | --- | --- | --- |
| 512 | 0.635 | 8.677 | 46.801 | 41.640 | 27.925 | 25.162 |
| 2,000 | 2.252 | 32.162 | 83.486 | 79.856 | 62.352 | 59.594 |

Read continuations, timers and the contender advance in every full window
inside the producer period here too. At 512 pipes, readiness rows appear
in every instrumented window. At 2,000 pipes, 13 of 90 windows have none.
This extends the observed progress workload without turning the larger
case into proof of continuous native readiness. It also shows substantial
timer delay and visible variation between instrumented and control runs.
The worst pending timer at drain completion is about 4.5 ms overdue across
these measurements. That is a lower bound on its unobserved continuation
latency, rather than another completed timer sample.

Reproduce from the built tree with:

```
./perl -Ilib Porting/build-async-dispatch-probe.pl ../tmp/progress-probe
./perl -Ilib Porting/async-dispatch-bench.pl --counts 32,128,512 \
    --waves 256 --interval 0.02 --min-samples 3 --max-samples 3 \
    --max-seconds 90 --fairness --probe-lib ../tmp/progress-probe/lib
./perl -Ilib Porting/async-dispatch-bench.pl --counts 32,128,512 \
    --waves 256 --interval 0.02 --min-samples 3 --max-samples 3 \
    --max-seconds 90 --fairness --no-instrument
```

Raw observations, source and library fingerprints, probe build commands
and counter checks are under `tmp/async-sustained-20261129/`. These are
finite Linux pipe workloads. They do not establish an event-storm bound,
indefinite stability, network or worker fairness, resource bounds, or
equivalent behavior on other platforms. Whole-batch publication and
deadline behavior are unchanged. Total dispatch bounding remains open.

Small fairness pilots pass on the main build, unthreaded and threaded
RC/debug builds, and unthreaded and threaded ASan builds. The sanitizer
pilots use full destruction and unsuppressed leak checks. The original
mode without progress windows passes a main-build pilot. The readme,
utility and POD Porting checks pass. These validate the measurement tool;
they are not new runtime-matrix or full-core checkpoints.

## Driver delivery slices

On 2026-11-30, ordinary I/O delivery changes from whole-batch settlement
to slices of at most 64 examined rows. A ready task can run between slices.
Queued observations remain cancellable, and the driver checks deadlines
before each slice. An earlier physical completion does not freeze its
deadline. This is a deliberate change to the unreleased scheduling policy.

The driver owns one finite backend snapshot at a time. It drains that
snapshot before polling again, because native rows can be reported again
until acknowledged. Stale rows count against the limit and remain driver
work, so cancelling every token cannot strand the snapshot. Handled slots
are cleared progressively. Explicit zero-time probes are synchronous: they
drain outstanding rows, collect a fresh snapshot for their handle, and
process it before returning.

A delivery exception cannot silently lose a one-shot completion. The
driver retains the task across ordinary settlement, including after its
token has been removed. An interrupted settlement fails the run with the
original exception, and cleanup retries native retirement idempotently.
Libuv keeps its native identity until that retirement is safe. Native read
publication retains its atomic commit: an exception after a committed
result does not undo its bytes or durable observer notification.

The initial comparison uses the same ordinary-stack Linux build, GCC 13.3
`-O3`, libuv 1.53.0 and a descriptor limit of 32768. The baseline loads Task
and the libuv adapter from `371685217c`; the candidate uses delivery slices
and the retirement fixes. Both use the same interpreter, native extension
and benchmark. Each case sends 32 waves at requested 100 ms intervals,
with a warmup and three measured observations. XBench's five-percent
drain-time precision target is met in all cases. It does not independently
cover timer latency. All bytes and progress-window totals are verified.

The workload runs old/new, then new/old, without stage timing wrappers.
Both versions collect progress clocks. The table gives median drain time
and the worst observed timer continuation lateness, in milliseconds.

| Pipes | Round | Drain before | Drain after | Worst timer before | Worst timer after |
| --- | --- | --- | --- | --- | --- |
| 512 | 1 | 3122.940 | 3123.410 | 23.257 | 36.578 |
| 512 | 2 | 3121.895 | 3123.034 | 28.506 | 24.976 |
| 2,000 | 1 | 3172.769 | 3181.710 | 55.913 | 62.749 |
| 2,000 | 2 | 3174.899 | 3172.989 | 64.286 | 75.433 |

This establishes a row-work limit, not a measured timer-latency improvement.
Median timer lateness at 2,000 pipes remains about 45 ms in both versions.
The candidate's worst observations are higher in both 2,000-pipe rounds.
Those small samples do not establish a stable tail-latency distribution.
The next fairness investigation must separate timer settlement from the
waiter's dispatch before changing queue policy. A large runnable FIFO can
delay a waiter even after its timer has settled, but these measurements do
not isolate that cause.

Native pumping, full snapshot construction, defensive sweeps, timer expiry,
waiter fanout and byte processing remain separate costs. Synchronous probes
are outside the ordinary delivery limit. Neither a wall-clock bound nor a
bound on total driver work follows from this change. Completion-transport
integration follows this slice. The paired timer measurements below then
isolate the remaining continuation delay.

Reproduce the workload with `Porting/async-dispatch-bench.pl --counts
512,2000 --waves 32 --interval 0.1 --min-samples 3 --max-samples 3
--fairness --no-instrument`. The baseline uses a library overlay for Task
and its libuv adapter. Raw observations and source fingerprints are under
`tmp/async-batch-20261130/`.

### Timer settlement and continuation

The follow-up pairs each ticker timer's deadline, settlement and continuation
in instrumented fairness runs. It records settlement after that timer's
`_finish` returns, including settlement outside I/O polling. Queue depth is
captured at the same point. Missing timestamps remain unmeasured rather than
being replaced with zero. The timer's state at drain distinguishes unfinished
timers from completed timers whose continuation has not run.

On 2026-11-30, revision `39050f0687` with the benchmark instrumentation,
the ordinary unthreaded Linux/GCC 13.3 `-O3` build ran 32 waves at requested
100 ms intervals. Each case had a warmup and three measured observations.
The descriptor limit was 65,536. Instrumented/control and control/instrumented
orders use the same production driver. XBench's five-percent drain-time
precision target was met in each case. It does not establish precision for
the timer measurements. The table gives medians across completed timer
pairs, with settlement and dispatch measured in microseconds.

| Pipes | Order | Settlement lateness | Dispatch delay | Ready-queue depth |
| --- | --- | ---: | ---: | ---: |
| 512 | Instrumented first | 16 | 29 | 2 |
| 512 | Control first | 38 | 31 | 2 |
| 2,000 | Instrumented first | 27 | 44,952 | 2,002 |
| 2,000 | Control first | 26 | 44,326 | 2,002 |

At 2,000 pipes, the worst observed settlement lateness is 4.520/2.808 ms,
while the worst dispatch delay is 66.099/60.843 ms. Uninstrumented control
rounds have median continuation lateness of 44.559/45.028 ms and median
drain times of 3.173 seconds. Instrumented drain medians are 3.179/3.176
seconds. All bytes are verified.

Most measured delay at this load occurs after settlement. A deep runnable
queue supports a backlog explanation. Its depth includes the ticker itself
and can include stale entries. Dispatch delay includes driver work between
tasks, so this does not assign all elapsed time to preceding task bodies.
The next scheduler investigation should target runnable admission and
fanout before changing native timer detection. Native pumping and snapshot
construction still need their own work bounds.

Raw pairs, control observations, source fingerprints and the measured
benchmark copy are under `tmp/async-timer-pairs-20261130/`. The first attempt
failed at the host's lower descriptor limit before measurement; its error is
retained separately. The control path was subsequently simplified to avoid
allocating unused timer-pair records. These results precede that benchmark
cleanup; the production scheduler is unchanged.

### Rejected I/O admission throttle

A private scheduler experiment reduced each ordinary delivery slice to
unused space below 64 runnable entries. Above that target it delivered at
least one row every eight turns. Explicit probes continued to drain their
snapshots, and even zero-row turns checked timers and snapshot identity.
Deterministic cases exercised stale-row progress and a deadline passing
during backend collection while the queue was deep.

The same Linux build and 32-wave workload compared baseline/candidate,
then candidate/baseline, with instrumented and ordinary-library control
runs. Each case used a warmup and three XBench samples. The control table
gives median drain time in seconds and median timer continuation lateness
in milliseconds. Source fingerprints and raw observations are under
`tmp/async-admission-20261130/`.

| Pipes | Order | Baseline drain | Candidate drain | Baseline timer | Candidate timer |
| --- | --- | ---: | ---: | ---: | ---: |
| 512 | Baseline first | 3.130 | 3.131 | 0.242 | 2.137 |
| 512 | Candidate first | 3.123 | 3.130 | 0.034 | 1.280 |
| 2,000 | Baseline first | 3.180 | 3.582 | 48.628 | 28.427 |
| 2,000 | Candidate first | 3.174 | 3.528 | 45.463 | 26.849 |

This candidate is rejected as the default. The 2,000-pipe workload drains
about 11–13% slower. At 512 pipes, median timer lateness gets worse despite
a smaller observed upper tail. At 2,000 pipes, the apparent timer benefit
is concentrated early: instrumented dispatch medians in the first half
second are 5.3/5.9 ms, but reach 43.0/45.3 ms for deadlines from 1.5 to
3.1 seconds. The median queue depth in that later interval is 2,002 in both
orders. Pooling timer samples overstates the steady-state benefit because
the ticker creates its next timer only after resumption.

One observer per read is enough to produce this backlog. A reader can
consume buffered input, wake its wrapper, then create another immediately
runnable read. That chain keeps replacing its runnable entry until it parks
or finishes. A minimum I/O admission rate adds more chains even when the
queue is already deep. This experiment controls one source of admission
pressure, not the amount of runnable work. It leaves the production driver
unchanged. Further queue-policy work must measure both task latency and
I/O drain time, rather than treating a smaller pooled timer median as a
sufficient improvement.

### Repeated mixed-service resources

`Porting/async-mixed-stress.pl` runs verified bidirectional TCP and TLS,
disk read/write pairs, numeric DNS, repeated read cancellation, timers and
an explicitly yielding task in fresh workers. Each worker warms the same
services, records its own process baseline, then runs independent rounds
without resetting the native service. TLS connections close and native
callbacks are pumped before recording retired resources.

On the same ordinary Linux/GCC `-O3` build at `39050f0687`, three workers
each completed five measured three-second rounds after warmup. Both TLS
endpoints selected native input and output. Every service made progress in
every round, and all stream/disk bytes were verified. After each round,
native requests and stream owners were zero, disk/DNS queued, active and
outstanding requests and retained bytes were zero, and the process retained
15 descriptors, matching its warm baseline.

Final private-memory increases against each worker's warm baseline were
168, 104 and 120 KiB. Median timer continuation lateness was
0.372/0.375/0.369 ms, with maxima 1.177/2.304/1.209 ms. This workload has
few simultaneous connections and does not reproduce the large runnable
queue above. Workers retain raw timer samples and round records, and
allocator/OpenSSL retention is included in private memory. These observations
do not establish a leak, a hard memory bound or a scheduling guarantee.

The JSON contains source/library hashes, compiler settings and OS details.
Observations are in `tmp/async-timer-pairs-20261130/mixed.json`. This is a
finite resource probe, not an indefinite stability run or a replacement for
sanitizer checks. The probe's timeout was subsequently scaled to the requested
run length so longer series are not cut off by a fixed alarm.
After review, workers stream each round to the controller rather than
retaining their history, and the warmup baseline uses the same retirement
measurement point as later rounds. The probe now asserts watch/interest
retirement and the baseline descriptor count too. The figures above precede
those measurement improvements and are retained as the initial observation.

The revised streaming probe then ran three fresh workers, each with a
five-second warmup and twelve five-second measured rounds. Source and
library fingerprints are in `tmp/async-mixed-streaming-20261130/` alongside
the raw results and the measured script. Each round asserted zero native
request, stream, watch and interest charges, zero queued/active/outstanding
worker work and retained worker bytes, and the same 15 descriptors as its
warmup snapshot. All assertions and byte checks passed.

Final private-memory differences were 232, 188 and 220 KiB. Each series
levelled off in its final rounds. The measured process retains only its
current round's telemetry, and the warmup uses the same measurement point.
Allocator and OpenSSL retention remain included, so a stable finite sample
does not establish a general leak or resource bound. These runs overlapped
the release-matrix builds. Their median timer lateness of 1.35–1.50 ms and
observed maxima of 22.86–25.27 ms describe that loaded host and must not be
compared directly with the quieter initial run.

### UDP, directory and subprocess resource follow-up

On 2026-12-01 the mixed-service probe adds datagrams, directory enumeration,
subprocess input/capture and explicit `cede` to the verified TCP/TLS, disk,
DNS, cancellation and timer workload. The main ordinary unthreaded
Linux/GCC 13.3 `-O3` build ran three fresh workers, each with a ten-second
warmup and twelve measured ten-second rounds. Both TLS endpoints selected
native transport. Every service progressed in every round and all payloads
were verified. After retirement, native requests, buffers, watches,
subscriptions, stream owners and process owners were zero. Disk and DNS
returned their request and byte charges, and descriptors matched each
worker's warm baseline of 15 after every round.

Final private-memory changes were 336, 744 and 188 KiB. One series rose
gradually after warmup while the others fluctuated. A follow-up with the
memory-component fields in `13df529f2a` ran thirty measured ten-second
rounds in one fresh worker. Private dirty and anonymous memory fluctuated
between -268 and +768 KiB against the warm baseline and finished +92 KiB.
Private clean memory finished +72 KiB, giving a final private total change
of +164 KiB. The longer sample did not continue the earlier monotonic trend.
All resource-retirement and descriptor checks passed again.

XStats summaries of timer continuation lateness gave medians of
0.639/0.774/0.708 ms and maxima of 4.070/5.156/5.522 ms in the initial
workers. The longer follow-up observed a 0.759 ms median and 12.992 ms
maximum. The host was not isolated from other workspace activity. These
finite measurements establish progress and retirement for this workload,
not a hard memory or scheduling bound, and do not identify the cause of
private-memory fluctuations.

Raw source/library hashes, configuration, per-round counters, memory
components and timer samples are in `tmp/async-services-stress.json` and
`tmp/async-services-residency.json`. XStats summaries are in their adjacent
`*-summary.json` files. The initial extended probe predates the separate
memory-component fields; its recorded script hash identifies that version.

### Bounded raw I/O calls

Public raw reads and writes now pass at most 64 KiB to each syscall.
Socket `send` already used that chunk size; both `syswrite` paths now do
the same. A large read request otherwise asks `sysread` to reserve a large
destination buffer before finding out that only a short result, EOF or
`EAGAIN` is available. The cap preserves the documented short-read contract.

The regression preloads a Unix-domain socket, checks the returned prefix
and retained suffix with different contents, and exercises guarded writes,
one-byte results, zero-time would-block and EOF. The original implementation
fails the read and guarded-write chunk checks. The raw I/O, coordination,
TLS and mixed regressions pass on the Linux ordinary, RC/debug, threaded
RC/debug and threaded/unthreaded sanitizer configurations. Leak checks use
full destruction and the established narrow TLS suppression only for TLS
and mixed tests. Logs are under `tmp/async-io-bounds-20261130/`.

This bounds individual calls and read-buffer allocation. The burst limit
below bounds repeated raw-write attempts. Payload snapshot creation,
callbacks and complete driver dispatch time need separate work bounds.

A separate XBench control transfers 32 MiB over one loopback TCP connection
in 64 KiB operations and verifies the received contents. It uses the same
build, old/new and new/old process orders, a five-percent precision target,
and eight to sixteen permitted observations. Every case meets that target.
Mean transfer times are 38.709/38.970 ms before and 39.252/38.989 ms after,
in the corresponding rounds. No throughput improvement is claimed. The
accepted `single-*.json` files include source fingerprints. Initial scratch
setup failures are excluded from the measurements.

The final async, generator and native-service suites pass on the main
ordinary build, unthreaded and threaded RC/debug builds, and unthreaded
and threaded ASan builds. Leak checks use full destruction and no
suppression outside TLS. TLS and mixed-I/O checks use the existing OpenSSL
baseline suppression. The complete Porting suite passes on 2026-11-30 at
00:33:23 CET. No C implementation changes require rebuilding this slice.
This is subsystem and Porting validation after the full-core checkpoint
already recorded in the plan, not another complete-core run.

The new deterministic regression fails against the prior Task and adapter
when those modules are preloaded explicitly. A harness-only library overlay
is insufficient because the child interpreter rebuilds its include path.
The accepted negative control is `baseline-regression-direct.log`.

### Cooperative raw writes

Raw writes now let other tasks run after eight attempts without a readiness
wait. Each attempt transfers at most 64 KiB, so a turn transfers at most
512 KiB. Short writes and `EINTR` count too. A final successful write returns
without an extra checkpoint. The writer retains its exclusive claim and
checks the original deadline before and after a voluntary suspension.
Explicit zero-time calls continue making immediate progress until
completion or would-block. They skip voluntary suspension.

The checkpoint owns its delay task and cancels it on unwind. The low-level
write helper remains synchronous for TLS. Raw writes and TLS obtain the
zero-time flag from the same timeout value used to calculate the deadline.
Overloaded values are converted once, while ordinary numeric scalars keep
their numeric precision and finite range.

The final focused run passes raw I/O, async execution and pragma checks,
then TLS and mixed I/O, on the ordinary Linux build and existing threaded
and unthreaded RC/debug and ASan interpreters. These are module checks on
existing VMs, not fresh core builds. Leak checks use full destruction and
the established narrow TLS suppression only for TLS and mixed tests.
The regressions cover partial progress, deadlines on both sides of a
checkpoint, pending-delay cleanup, competing writers, interrupted writes,
zero-time overloads and a maximum-finite numeric timeout. Astra's source
review found no remaining blocker. Logs and scripts are under
`tmp/async-write-fairness-20261130/`.

The quiet XBench comparison transfers 64 MiB to an independently draining
Unix-domain socket peer and verifies every byte. The ordinary/unthreaded
Linux build uses GCC 13.3 with `-O3`. Each case has warmup followed by twelve
observations, in baseline/candidate and candidate/baseline process orders.
The JSON records source and interpreter hashes, compiler configuration,
kernel information, raw observations and precision results.

| Quiet workload, median milliseconds | Baseline, forward/reverse | Candidate, forward/reverse |
| --- | --- | --- |
| One `write_all`, no contender | 12.411 / 13.722 | 14.678 / 15.867 |
| One `write_all`, yielding contender | 13.712 / 12.473 | 17.164 / 17.506 |
| Contender's longest gap per run | 13.429 / 12.108 | 0.330 / 0.330 |
| 64 KiB operations, no contender | 36.094 / 39.429 | 35.985 / 36.630 |

The gap row is the median of each run's longest observed delay. It is not
a latency bound. Cooperation costs throughput in the single-call workload
and gives another task earlier execution. The smaller-operation control
already returns to the scheduler between calls. Some series exhaust the
sample limit without meeting the five-percent precision target, so these
observations do not establish a precise effect size.

A separate instrumented 8 MiB transfer records fifteen voluntary
checkpoints and no readiness waits. The 64 KiB-operation control records
neither, confirming that the new quota acts on continuous progress.
These smaller instrumented workloads have their own timing and precision
results. Accepted artifacts are in `quiet/`.

The initial instrumented wrapper collected its arguments in a signature
array and had enough overhead to dominate large-payload timings. It is
preserved as `bench-v1.pl` with the original JSON. That run was stopped
during the user's rebuild, and its reverse-order measurements overlap
that load. The replacement forwards `@_` directly. Those initial timings
are excluded from the quiet comparison. This finite workload establishes neither a general
wall-clock bound nor scheduler fairness under arbitrary callbacks.

## Idle TCP process measurements

`Porting/async-idle-bench.pl` measures the whole interpreter with accepted
loopback TCP connections and a parked public read on each. Every observation
executes a fresh interpreter. A separate peer process owns the other socket
ends and loads its modules before the baseline snapshot. The measured
process records memory before connections, after connection setup, after
read admission and after cancellation and driver return. Descriptor checks
require every connection and native duplicate to retire.

On 2026-11-29, with runtime sources at `d47d3bafac`, the unthreaded ordinary
stack build uses GCC 13.3 `-O3`, Linux 7.0.0 x86-64 and bundled libuv 1.53.0.
The descriptor limit is 32768. The following are medians from separate
one- and five-second idle runs on the same host. Memory and admission
columns use the one-second run.

| Idle TCP connections | Parked RSS, MiB | Added private memory, KiB/connection | Admission, ms | CPU over one-second wait, ms | CPU over five-second wait, ms |
| --- | --- | --- | --- | --- | --- |
| 0 | 19.40 | — | 0.048 | 0.227 | 0.254 |
| 100 | 20.74 | 13.08 | 4.76 | 0.936 | 0.873 |
| 1,000 | 32.55 | 13.52 | 54.5 | 5.87 | 6.53 |
| 10,000 | 153.01 | 13.70 | 1,707 | 44.9 | 42.9 |

Added private memory is the parked-minus-baseline delta divided by the
connection count. It includes sockets' Perl objects, suspended reads,
native records, allocator effects and fixed driver costs. At 10,000
connections, parked-minus-connected private memory is 12.71 KiB per
connection. The native record estimate alone is 0.41 KiB per connection.
Peer-process and kernel socket memory are excluded from these figures.

CPU time stays roughly constant when the idle wait grows from one to five
seconds. This is consistent with work entering and leaving the wait. Each
observation has a single timer wake. At 10,000 connections the measured
waits last 1.030 and 5.032 seconds, leaving about 30 ms of timer latency to
investigate. These runs do not measure sustained timer traffic or establish
a dispatch bound. Admission also remains a scaling cost.

Descriptors return to their baseline count after cleanup. Private resident
memory remains near 144 MiB at 10,000 connections, even after the driver
releases its ready queue. The repeated-cycle measurements below examine
whether that retained memory levels off.

XBench controls CPU sampling and precision stopping. The one-second run
uses three observations per size, extending to five at 10,000 connections.
The five-second run uses three per size. Its zero-connection control reaches
the sample cap without meeting the CPU precision target. All other cases
meet the requested ten-percent precision target. Memory summaries use
XStats on the same observations and do not have independent precision
stopping. Warmup observations are retained in JSON and excluded from the
summaries.

Reproduce from the built source tree with the descriptor limit above:

```
./perl -Ilib Porting/async-idle-bench.pl --counts 0,100,1000,10000 \
    --idle-seconds 1 --min-samples 3 --max-samples 5
./perl -Ilib Porting/async-idle-bench.pl --counts 0,100,1000,10000 \
    --idle-seconds 5 --min-samples 3 --max-samples 3
```

Raw observations, code fingerprints, build configuration and stopping
results are in `tmp/async-idle-20261129/validated/`. Worker fingerprints
identify the measured modules and DSO separately from the controller.
The earlier pilot and interrupted run outside that directory are excluded.
The benchmark passes the relevant Porting checks and a small pilot.
Descriptor exhaustion fails promptly through the worker's cleanup path.
This is Linux tooling and measurement validation, not a new full-core run
or another runtime matrix checkpoint.

## Repeated TCP connection cycles

The idle benchmark's `--cycles` option repeats connection admission,
cancellation and driver return in the same measured interpreter. The native
service stays alive. Each cycle uses a fresh listener and peer process, and
checks that descriptors return to the pre-series baseline after those
resources close. Results are streamed to the controller so history cannot
accumulate in the measured heap.

On 2026-11-29, using the same unthreaded Linux runtime and configuration as
the idle measurements above, each independent worker ran 20 cycles. Each
cycle parked quiet TCP reads for 50 ms, then cancelled them and closed the
connections. Each connection count has three independent sampled workers
and a separate warmup worker. XBench met its precision target for mean idle
CPU time per cycle in every case. Memory summaries compare matching cycle
positions across workers. Paired differences are calculated within each
worker before summarizing them.

The table shows private resident memory after driver return and peer and
listener teardown. The cycle-1 and cycle-20 values are medians across
workers. Each list gives the raw paired differences for those same workers.

| Connections | Cycle 1, MiB | Cycle 20, MiB | Cycle 2 to 20 change, KiB | Cycle 10 to 20 change, KiB |
| --- | --- | --- | --- | --- |
| 0 | 10.980 | 11.031 | +12, +24, +24 | +4, +8, +8 |
| 1,000 | 24.281 | 24.441 | +44, +32, +40 | +12, +8, +16 |
| 10,000 | 144.523 | 145.988 | +192, +376, +376 | -24, -28, -28 |

At 10,000 connections, each worker's private resident memory stays within
a 64 to 68 KiB range across cycles 10 through 20. The observed plateau
follows earlier growth: cycle 20 remains above cycle 2 in every worker.
The zero-connection series records small changes without socket work.
No swap is reported at the between-cycle snapshots.

Every cycle returns to eight descriptors in this runner, including after
peer and listener teardown. This is an enforced invariant. The memory
trajectory supports a plateau over the measured quiet workload. Longer
runs, traffic, TLS, disk/DNS work and other builds need their own resource
measurements before the broader production bound is established.

Reproduce with a descriptor limit of 32768:

```
./perl -Ilib Porting/async-idle-bench.pl --counts 0,1000,10000 \
    --cycles 20 --idle-seconds 0.05 --min-samples 3 --max-samples 3 \
    --max-seconds 600
```

Raw cycle histories, worker identities, paired differences and stopping
results are under `tmp/async-reuse-20261129/`. The default single-cycle mode
and a small repeated-cycle pilot pass. Smaller reuse runs with 100
connections across five cycles pass on the threaded and unthreaded ASan
builds with full destruction and unsuppressed leak checking. Descriptor
exhaustion returns an error through worker cleanup. Relevant Porting checks
pass. This validates the measurement tool and the stated reuse workloads;
the latest complete core checkpoint remains the one recorded in the plan.

## Idle handle validation

The driver checks parked handles before and after an idle wait. This
detects a handle that was closed or replaced without going through the
async API. With many parked reads, those scans delay a timer even when
the native event loop has no work to deliver.

Diagnostic runs with 10,000 quiet TCP reads and a 200 ms timer recorded
10,000 validations before blocking and another 10,000 on the first runnable
turn afterward. Backend waits used roughly 0.1–0.2 ms of CPU in total.
The surrounding validation dominated the residual cost. These were
instrumented runs, compared with ordinary runs to expose observer cost.
They do not isolate individual system calls or establish a dispatch bound.

The native helper checks descriptor, device and inode without constructing
the complete Perl stat result list. We keep the scan points and frequency.
Carrying validation credit across the wait could miss a handle changed by
a signal handler before the timer continuation runs. Assigning just the
first stat fields in Perl was tried first, but gave no clear improvement.

The helper accepts ordinary unix/perlio handle stacks and integer identity
fields. Ties, overload, callback layers and magical records use the existing
Perl validator. It declines before invoking any of those callbacks. Unsafe
signal mode, identities wider than Perl integers and builds without exact
integer preservation use Perl too. A descriptor mismatch leaves the stat
cache alone. An attempted stat updates it, including on identity mismatch
or failure, so subsequent `stat(_)` and file tests keep their meaning.
The special `_` glob always uses Perl's cached-stat behavior.

Measurements on 2026-11-29 used the unthreaded ordinary-stack Linux build,
GCC 13.3 `-O3`, libuv 1.53.0 and a descriptor limit of 32768. Both versions
used the same interpreter and benchmark at `d6cbf25836`. The baseline used
that revision's Task module and native extension. The other version added
the validation helper. Each round ran the baseline followed by the helper,
with fresh workers, a warmup and three measured observations per size.
The table gives medians. The requested idle duration was 200 ms.

| Connections | Round | CPU before (ms) | CPU after (ms) | Timer lateness before (ms) | Timer lateness after (ms) |
| --- | --- | --- | --- | --- | --- |
| 0 | 1 | 0.327 | 0.344 | 0.477 | 0.489 |
| 0 | 2 | 0.310 | 0.306 | 0.435 | 0.504 |
| 1,000 | 1 | 7.100 | 5.691 | 5.377 | 4.718 |
| 1,000 | 2 | 7.614 | 6.969 | 5.874 | 6.159 |
| 10,000 | 1 | 74.037 | 57.789 | 49.603 | 40.119 |
| 10,000 | 2 | 73.894 | 48.453 | 49.094 | 28.685 |

At 10,000 connections, admission fell from 2.721/2.771 seconds to
2.304/2.306 seconds in the same rounds. The variation between rounds is
visible, especially for timer lateness. These small samples show a useful
reduction for this workload, not a general latency guarantee. The scans
remain linear in parked handles, and other timer and admission costs remain.
XBench's CPU precision target was met at 10,000 connections in both baseline
rounds and the first native round. The second native round reached the
sample cap without meeting it. Several smaller cases reached that cap too.

Reproduce with `Porting/async-idle-bench.pl --counts 0,1000,10000
--idle-seconds 0.2 --min-samples 3 --max-samples 3`. Raw results and measured
worker fingerprints are under `tmp/async-wake-20261129/validated/`.
The baseline's complete library overlay is needed because each measured
worker starts a fresh interpreter with `-Ilib`. The recorded worker hashes
confirm that only Task and the native extension differ between versions.

The helper, based on `d6cbf25836`, builds without warnings and passes the
async, generator and native-service suites on the ordinary main build,
unthreaded and threaded RC/debug builds, and unthreaded and threaded ASan
builds. Leak checks use full destruction and no suppression for those
suites. TLS and mixed-I/O runs pass with the existing OpenSSL baseline
suppression on sanitizer builds. The identity fixture compares native and
Perl results and stat caches, including replaced descriptors, ties,
overload, lower callback layers and failed stat calls. It passes with
unsafe signals and stdio layers. Taint-mode comparisons pass too, with
the unsafe-signal child probe left to its separate untainted run. A public
pipe/socket fixture passes with Poll forced and the native helper removed.
The complete Porting suite passes on the main build.

These are subsystem and Porting checks on Linux, not a new full-core run
or a result for Windows or a 32-bit configuration. The complete-core checkpoint in
the production plan remains the reference for broader interpreter coverage.

## Readiness callback groups

A program can duplicate a socket handle and start a read on each copy.
When that socket became writable, the native callback walked all those
quiet readers as well as its writers. A single write notification therefore
became more expensive as unrelated read subscriptions accumulated.

Pending subscriptions now share groups according to their readiness mask.
A callback queues at most four groups without allocating a record for each
subscriber. Later subscriptions join fresh groups. The snapshot merges
each observation in admission order. It returns the whole ready batch,
preserving the existing deadline behavior. Observations remain until
acknowledgment or cancellation.

On 2026-11-29, an external linker wrapper measured only
`uv_run(UV_RUN_NOWAIT)` on the unthreaded ordinary-stack Linux build,
GCC 13.3 `-O3`, libuv 1.53.0 and a descriptor limit of 32768. Each process
observed 200 write notifications on one socket. The table gives medians
of per-process medians, in microseconds, from four processes per version
in alternating order. The initial setup pump is excluded.

| Quiet read subscriptions | Before | Grouped callback |
| --- | --- | --- |
| 0 | 0.85 | 0.84 |
| 1,000 | 4.00 | 0.85 |
| 10,000 | 33.06 | 0.81 |
| 30,000 | 102.43 | 0.83 |

A separate 5,000-pipe public burst gave no clear end-to-end improvement.
Median drain time was 150.22 ms before and 148.13 ms afterward. Both
versions used the Task implementation from `313c7210b3`, so that comparison
isolates this callback change from the later quiet-queue optimization.
Snapshot construction and task settlement still process the whole batch.

Embedded group storage avoids an additional allocation for an ordinary
one-subscriber watch. It costs 56 extra registry bytes per socket in this
64-bit build. For 1,000 separate single-subscriber sockets, the registry
estimate rises from 368,768 to 424,768 bytes. For 1,000 same-mask subscribers
on one socket, it falls from 113,024 to 89,104 bytes. These estimates cover
registry records and index vectors, including their high-water capacity.
They exclude allocator overhead, fixed service state, other libuv
allocations, Perl objects and kernel state.

The index regression covers observation order, late admission, mixed masks,
cancellation and reset. The fault harness relinks an isolated copy of the
extension with test-only allocation and rearm failures. The public fixture
parks reads on duplicated handles alongside a writer. It verifies that
write readiness wakes the writer while those reads remain parked.

This bounds subscriber work in one socket callback. Total native polling,
event materialization and task dispatch remain dependent on the ready load.

## Immediate native writes

Public socket writes retain `MSG_NOSIGNAL`. Libuv's immediate write path
uses `write` or `writev`, so replacing that send with a thread signal guard
would change how an independently delivered SIGPIPE is handled. A FIFO
wrapper would add handle and descriptor ownership around the same guarded
write, without supplying an asynchronous operation. We defer both changes
while improving the readiness service used by the existing public API.

## Before Gate B passes

The [write-progress experiment](libuv-write-progress.md) demonstrates exact
POSIX timeout counts with batch withdrawal before publication. It also
reproduces additional expired-sibling output if a shared loop is pumped
too early. This is a private compatibility proof, not a replacement for
the public transport or a Windows result.

- Run on Windows and establish native handle adoption rules.
- Complete cross-platform exact write progress at an earlier logical timeout.
  `uv_write_nwritten` is read inside the callback. The service-wide statistic
  checks one cancellation's peer count, not a per-request error contract.
  String errors in the proof are not a proposed API.
- Establish TLS, half-close, shutdown, accepted-handle and local-stream
  behavior against the current public transport contract.
- Broaden resource-exhaustion and embedding stress beyond the validated
  foreign final-teardown and owner-exit races. Live service migration and
  fork reuse remain unsupported.
- The Linux shared object is pinned in memory so native thread-exit cleanup
  cannot call code unloaded during interpreter destruction.
- Test self-detach, dying-thread cleanup and allocation failures, then
  broaden fairness, resource and scalability measurements.
- Complete the remaining platform build support and CI coverage.

Public readiness uses this service, while the byte-transfer contract stays
with the existing public operations. These results do not declare Gate B
passed for completion-driven streams. The driver's handle validation and
broader concurrency measurements remain before claiming scalability.
