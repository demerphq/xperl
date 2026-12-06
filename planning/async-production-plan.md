# Production async event backend

Direction and open production gates for XPerl's async backend. Completed
items and validation logs were removed on 2026-12-04; git history has them.

## Current state

The public task and I/O library is implemented and documented, and its
interfaces remain experimental. Since 2026-12-03 the scheduler's hot path,
task and scheduler fields, and the pipe and socket read and write steps run
in C (`475dd13abc`, `6caf34f794`, `142f967410`, `b26d45533b`, `dba1d5f860`,
`d8ca0dc10c`). The remaining Perl-level overhead is tracked in
[TODO.md](TODO.md) item 1.

The bundled libuv 1.53.0 backend serves public socket, pipe, TLS and
disk/DNS worker notifications on Linux builds with dynamic extensions. Since
2026-12-06 (`db7fcaf134`) it also serves sockets and pipes on 64-bit Windows
with MSVC 2022 or later. Windows has no native disk or DNS workers yet; they
come with the libuv thread pool ([TODO.md](TODO.md) item 9). Other
configurations, including MinGW and macOS, build an unavailable stub and use
Poll. A run started in a forked child also uses Poll, while a run inherited
across a fork fails in the child, as XPerl::Task documents. Libuv is the
development default, not a declared production backend. The backend design
and its own remaining work are in [libuv-backend.md](libuv-backend.md).

## Direction

Use the bundled libuv as XPerl's intended production event and I/O backend.
XPerl supplies its own execution model and a batteries-included async
environment. It does not depend on an external Perl async framework.

IO::Poll remains useful for developing and testing semantics. We will not
turn it into a competing production backend. Retain it later only if it
provides demonstrated testing or portability value. A permanent collection
of interchangeable production backends is not an objective.

Keep XPerl responsible for execution suspension, tasks, dependencies,
scheduling, deadlines, cancellation, exceptions and scope unwind. Native
backends publish events. They do not resume Perl execution or run Perl
exception and cleanup code from their native callbacks. The execution
substrate must not depend on libuv. Ordinary opcode dispatch, synchronous
subroutine entry and exit gain no async checks.

Readiness and completed operations are independent event sources. Public
async APIs expose neither backend objects and constants nor a requirement
that every operation have a readiness representation. The private boundary
exists to preserve this separation, not to make every conceivable backend
work through one permanent API.

Disk, DNS and async file work move from the native workers to libuv's thread
pool, decided 2026-12-05 in [libuv-threadpool.md](libuv-threadpool.md).
Admission and limits stay per interpreter and fair, as this plan required of
such a move. Libuv timers, cross-thread notification and subprocess
facilities may serve the boundary, but XPerl deadlines, task resolution and
cleanup policy stay in XPerl. Keep the TLS codec independent of socket
scheduling. Do not build independent epoll, kqueue or IOCP backends.

## Cooperative fairness boundary

The scheduler cannot stop a CPU-only Perl activation from monopolizing its
thread. That would need more suspension points or preemption, and this plan
adds neither. Fairness tests use activations that return control by
awaiting, yielding or finishing. CPU-only non-yielding Perl is outside any
bounded scheduler-latency guarantee.

## Capability baseline

PAGI is the capability baseline: its author should be able to write a
native gateway and server on XPerl base alone, without Future::AsyncAwait,
IO::Async or Future. Protocol libraries such as Protocol::WebSocket and
Net::HTTP2::nghttp2 come from CPAN; XPerl does not bundle them. The
coordination facilities this needs now ship as experimental public APIs.
PAGI conformance has not been run.

These CPAN libraries show facilities users may expect. Their existence
does not establish identical semantics or performance in XPerl.

| Reference | Facility | XPerl counterpart |
| --- | --- | --- |
| [Future 0.54](https://metacpan.org/pod/Future) | `wait_all`, `needs_all`, `wait_any` | `XPerl::Task->all_settled`, `all`, `race` |
| [Mojo::Promise, Mojolicious 9.55](https://docs.mojolicious.org/Mojo/Promise) | `all_settled`, `race`, concurrency-limited `map` | `all_settled` and `race`; no concurrency-limited map |
| [Coro 6.57 channels](https://metacpan.org/release/MLEHMANN/Coro-6.57/view/Coro/Intro.pod#Channels) | Channel that suspends producers at item capacity | `XPerl::Task::Channel` |
| [IO::Async::Stream 0.805](https://metacpan.org/pod/IO::Async::Stream) | `read_exactly`, `read_until` | `XPerl::Async::IO::BufferedReader` |
| [IO::Async::Loop 0.805](https://metacpan.org/pod/IO::Async::Loop) | Running children and capturing output | `XPerl::Async::IO::Process->capture` (Linux native builds only) |
| [IO::AIO 4.81](https://metacpan.org/pod/IO::AIO) | Async directory reads | `XPerl::Async::IO::Disk->read_dir` |

Review cancellation policy when borrowing an API shape. Future's
`wait_any` cancels unfinished inputs, while XPerl leaves a borrowed source
alive when one observer is cancelled unless the caller hands over ownership.

`await LIST` is deferred. Async database access is a separate decision,
recorded in [async-database-drivers.md](async-database-drivers.md).

## Open gates

Gates A to D come from the original ten-phase plan. Gate A, the private
backend contract and deterministic tests, is complete. The items below are
what keeps B, C and D open. Linux evidence does not stand in for another
platform, and source review does not stand in for Windows execution.

### Gate B: native lifetime and stream behavior

- [ ] The Linux disk/DNS bridge is safe because workers signal a pool-owned
  pipe that libuv watches as a duplicate. If a future bridge replaces those
  pipes with `uv_async_t` or another shared notification object, it needs
  its own shutdown handshake.
- [ ] Establish Windows socket, CRT descriptor and pipe-handle behavior.
  The adoption and handle rules are in
  [libuv-backend.md](libuv-backend.md#windows). Since `db7fcaf134` adopted
  sockets use readiness and nonblocking `recv` and `send`, because Perl's
  sockets are not overlapped, and the async tests pass on Windows MSVC in
  CI. What remains is review of the gate's adversarial cases on Windows, not
  a known failure.
- [ ] Establish the exact write-progress contract and failure policy for
  completion transports on platforms other than Linux. Libuv 1.53.0's
  Windows named-pipe immediate-write path returns `UV_EAGAIN`
  ([stream.c](https://github.com/libuv/libuv/blob/v1.53.0/src/win/stream.c#L186-L208)).
  The extension uses `uv_write` for pipes and its own readiness-driven
  sends for sockets. Windows pipes and TCP pass the exact-progress tests,
  as [libuv-backend.md](libuv-backend.md#exact-write-progress-at-timeout)
  describes.
- [ ] Complete Windows zero-time read and write validation. Zero-time
  writes give a definite zero count there.
- [ ] Establish equivalent signal and write behavior on the remaining
  platforms before adopting a production completion path. The Unix
  implementation can call `write` while processing queued work, so a
  SIGPIPE guard around submission alone is not enough
  ([stream.c](https://github.com/libuv/libuv/blob/v1.53.0/src/unix/stream.c#L620-L625)).

### Gate B: event processing bounds

Ordinary delivery examines at most 64 rows per turn (`_IO_DELIVERY_ROWS` in
`lib/XPerl/Task.pm`), and each raw read or write syscall is limited to 64
KiB. Those are first bounds, not a total one. Plain timer deadlines are
ordered in a heap beside the timers hash (`86150fdc2b`), so a poll touches
only due timers; a deadline object makes the scheduler scan the hash until
no timers are pending. Expiry and waiter fanout per turn are still
unbounded, and observed maxima from finite workloads are not guarantees.

- [ ] Bound remaining native pumping, snapshot construction, timer expiry,
  waiter fanout and byte processing. Explicit synchronous probes drain
  their observations outside the ordinary row limit.
- [ ] Extend sustained-load validation beyond the measured pipe workloads
  and establish a total dispatch bound.
- [ ] Establish longer, sustained mixed-load resource bounds and extend
  connection counts and configurations. Full handle and timer scans remain
  scaling costs.

### Gate C: production build and library policy

The native extension builds on Linux and on 64-bit Windows with MSVC 2022 or
later, both with dynamic linking. It hides its vendored symbols and cannot
be unloaded while detached native work may still run: Linux links it
`-z nodelete`, and the Windows DLL pins itself on load
(`ext/XPerl-Async-IO-UV/Makefile.PL`).

- [ ] Validate static linking and broader symbol coexistence with
  embedding hosts and other extensions. Keep process-global libuv shutdown
  and allocator changes outside per-interpreter cleanup
  ([misc.html](https://docs.libuv.org/en/v1.x/misc.html)).
- [ ] Complete repeatable fresh-distribution and installed-build
  validation across the declared release configuration matrix. Linux with
  and without ithreads, on ordinary and RC/debug stacks, passed at
  `19e84713c6`. `Porting/async-installed-smoke.pl` is the installed check.
- [ ] Validate Windows toolchains, static linking and cross-compilation
  without executing target binaries. MSVC builds the native backend and
  MinGW the stub, and both pass the async CI jobs.

### Gate D: platform and sustained workloads

- [ ] Validate Windows network, pipe, disk and DNS support separately.
  Network and pipe I/O run natively on Windows MSVC; disk and DNS have no
  native workers there until the thread-pool move.
- [ ] Validate sustained mixed network, disk, DNS and TLS workloads and
  their resource bounds on the declared production platforms.
  `t/op/async_mixed.t` is a bounded integration check, not this gate.
  [async-soak.pl](async-soak.pl) is the soak: on 2026-12-06 `558ceb761f` ran
  it for eight hours on Linux, threaded DEBUGGING, 8 TCP and 4 TLS
  connections with churn, and passed with no errors, no descriptor growth
  and flat memory. An optimized run and larger connection counts are still
  to do, and other platforms have not been soaked.

## Independent TLS track

TLS runs as Perl over Net::SSLeay with a memory BIO, selecting native
stream input and output when the run uses libuv. The proposed native codec
helper is an optimization, measured with
[async-tls-bench.pl](async-tls-bench.pl). Keep `d55dd9b79f` as the
correctness and duplex-performance baseline. The production backend does
not depend on this helper.

Measured 2026-12-05 at 632f92f0c1, unthreaded `-O3`, OpenSSL 3.0.13, TLS
1.3, loopback, one 64 MiB `write_all` read back in 16 KiB reads. On an
idle machine one-way ran at 35 to 40 MB/s, and duplex at 11 to 13 MB/s per
direction. OpenSSL took under 5% of CPU and the interpreter about 73%, led
by generator resume and suspend, sub calls and hash lookups. Per MiB
moved, the Perl layer made about 4,000 helper calls, 112 `SSL_read`, 64
`SSL_write`, 128 `BIO_read`, 32 `BIO_write`, 481 `BIO_pending` and about
50 suspensions: roughly 60 helper calls per 16 KiB record. The cost is in
the Perl layer, not cryptography. The call counts alone do not explain
about 27 ms of CPU per MiB, so profile the Perl side before choosing
between trimming it and a bounded native codec that processes several
records per entry. Repeat the timings on an idle machine before deciding.

Retry ownership was audited the same day: sessions run with
`SSL_MODE_ACCEPT_MOVING_WRITE_BUFFER` and `SSL_MODE_ENABLE_PARTIAL_WRITE`,
`_write` retries from a private copy of the plaintext with the same offset
and length, and no raw PV pointer outlives a call because Net::SSLeay
takes the SV each time. Error capture reads errno before `SSL_get_error`,
which runs before any other OpenSSL call. These items hold for the Perl
codec; they become requirements again for a native one.

- [ ] Measure SSL/BIO/Perl calls, SV allocations, copied bytes, syscalls
  and suspensions per MiB, plus latency and memory in duplex workloads.
- [ ] Prototype bounded native SSL and encrypted-buffer processing. Keep
  socket scheduling and event delivery outside the codec.
- [ ] Establish a supported binding to the exact OpenSSL instance that owns
  Net::SSLeay's session. Matching version strings do not prove
  compatibility.
- [ ] Keep the engine-borrow and deferred-close guard, and validate
  ownership after callback-capable operations. Keep authenticated EOF and
  certificate and hostname verification.
- [ ] Own immutable retry bytes and valid storage through WANT states. An
  SV reference count does not pin a mutable PV address through COW or
  reallocation. Do not keep a raw PV pointer across a suspension.
- [ ] Capture errno and classify SSL failure on the originating thread
  before other OpenSSL calls. Keep exception identity and context.
- [ ] Keep buffer caps, backpressure, deadlines, cancellation, partial
  progress and cooperative fairness. Bound work per native entry.
- [ ] Run callback-close, reentrancy, malformed-record, missing-owner,
  queued-timeout and teardown tests on regular, threaded, RC/debug and
  ASan/LSan builds.

Keep the helper only if its measured benefit justifies the complexity
without weakening the transport contract.

## Performance and rollout gates

Record compiler and interpreter configuration, OS, library revisions,
limits, sample sizes and method. Compare equivalent operations and report
unsuccessful experiments. Use pre-async XPerl as the baseline for ordinary
synchronous workloads, and `d55dd9b79f` for backend and TLS comparisons.
Judge task overhead on an unthreaded `-O3` build.

Before declaring production support, measure idle connections from
hundreds toward 100,000 as OS limits allow, memory per connection, idle
CPU, TCP and TLS throughput, latency, timer jitter and fairness, under mixed
disk, DNS and network load. Check that synchronous hot paths stay free of
async checks.

Each gate needs adversarial tests that assert one terminal result and one
physical retirement and inspect bytes at the peer. Leak checks use
`PERL_DESTRUCT_LEVEL=2`, with any suppression reproduced and scoped narrowly.

Declare production support only after the declared platforms pass the
ownership, functional, resource and performance gates. Document the known
gaps, native callback rules, cancellation and progress guarantees, and
upstream maintenance ownership (`ext/XPerl-Async-IO-UV/README.vendor`).
Reassess Poll's value at that point. Do not promise throughput or
connection counts from one machine, or declare completion from fake-backend
tests. Production readiness means no known lifecycle corruption, double
result publication, use-after-free, unowned native retention or starvation
within the cooperative model.
