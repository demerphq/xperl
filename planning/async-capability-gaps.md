# Async capability gaps

XPerl has an async execution engine and public task and I/O services.
The original missing-service inventory is implemented on supported builds,
including bounded subprocess capture. The initial experimental API review
is complete. Platform, linking and sustained-load qualification remain
unfinished. A working test
example does not establish support beyond its tested configuration.

This assessment includes subprocess capture, UDP and bounded directory
enumeration, on 2026-12-01. Public interfaces are experimental. The CPAN
comparisons below use the authors' documentation consulted on 2026-11-30;
they are not performance comparisons.

## What ships, and what is missing

**Ships** means an application can use the public API in base.
**Example only** means tests demonstrate the policy or helper, but base
does not provide a reusable API. **Missing** means the service or automatic
behavior has not been implemented. Platform limits are discussed separately.

| Capability | Status | What an application has today | What remains |
| --- | --- | --- | --- |
| Async functions, methods and ordinary nested helpers | Ships | Tasks, single-task `await`, `run`, scheduling `cede`, result and exception propagation | Production qualification |
| Timers and results supplied by libraries | Ships | `delay`, `resolved`, `rejected`, `deferred` and a separate resolver | Higher-level combinations of these results |
| TCP, pipes, TLS, disk and system DNS | Ships on supported configurations | Byte reads/writes, connect/accept, TLS upgrade, selected file operations and name resolution | Broader platform support and validation |
| Collect several task results | Ships | `all` collects ordered values with early failure; `all_settled` returns original terminal tasks; both borrow inputs | Production qualification |
| Wait for the first result | Ships | `race` supplies an observed terminal outcome and borrows losing inputs | Production qualification |
| Give one observer a timeout | Ships | `with_timeout` owns a private deadline and leaves the source available to other observers | Production qualification |
| Own a group of child tasks | Public API | `XPerl::Task::Group` owns nested work, seals admission, joins members and retains primary and cleanup failures; shutdown requests allow a grace period before forced termination | Production qualification |
| Bounded message passing | Ships | `XPerl::Task::Channel` provides FIFO messages, item/byte limits, pending-send budgets, close/drain and independent cancellation | Production qualification |
| Queued stream writers | Ships | `XPerl::Async::IO::QueuedWriter` supplies bounded queue admission, ordered raw/TLS output, finish observers and explicit cancellation | Production qualification |
| Read a complete application message | Ships | `XPerl::Async::IO::BufferedReader` supplies exact-length, delimiter and four-byte length-prefixed reads with retained surplus and size limits | Other protocol formats are applications of these byte-oriented helpers |
| Request cooperative cancellation | Ships | Sources publish a reason; tokens support checkpoints and independently cancellable wait views; groups propagate requests and join acknowledgement with optional grace periods | Production qualification |
| Await cleanup automatically | Public API | `XPerl::Task::CleanupScope` joins body work and runs awaited handlers with optional per-handler deadlines, preserving body and cleanup exceptions | Production qualification; forced termination cannot await cleanup |
| Call a generator naturally from a task when it needs to wait | Public API | Ordinary calls and task-owned `for` loops over `iter` relay waits and `cede`, preserve arguments and loop bindings, and hold exclusive claims through suspension | Production validation; `map`/`grep` producer pulls remain synchronous |
| Run a child process and await its exit/output | Public API on Linux native builds | `XPerl::Async::IO::Process->capture` feeds input, drains bounded stdout/stderr, observes exit and owns termination/reaping | Broader platform coverage and production qualification; native spawn handshake runs on the driver thread; no interactive or descendant-group interface |
| Send and receive UDP datagrams asynchronously | Public API | `XPerl::Async::IO::UDP` preserves datagrams and empty messages on borrowed sockets, with receive limits, deadlines and cancellation | Production validation and supported-platform coverage |
| Read directory entries asynchronously | Public API | `XPerl::Async::IO::Disk->read_dir` bounds entries and filename bytes, closes worker-owned directories and returns complete listings | Production validation and supported-platform coverage; persistent batched cursors are not provided |

Sources: [Task](../lib/XPerl/Task.pm), [raw I/O](../lib/XPerl/Async/IO.pm),
[Disk](../lib/XPerl/Async/IO/Disk.pm), [DNS](../lib/XPerl/Async/IO/DNS.pm),
[TLS](../lib/XPerl/Async/IO/TLS.pm), [race example](../t/op/async_races.t),
[coordination example](../t/op/async_coordination.t),
[queue and writer examples](../t/op/async_queues.t).

For example, creating two tasks and awaiting them in turn already allows
their work to overlap. The collection APIs define whether an early failure
ends the wait, whether all outcomes are retained, and who owns unfinished
inputs. The race API supplies one terminal outcome without owning its inputs.
A timeout around a shared lookup must not cancel another request's lookup.
The queue examples exercise their policies, but applications cannot import
those examples as supported XPerl library facilities.

## Production work is a separate gap

Having a public operation does not establish production support on every
platform or under every load. The open gates are:

- Windows builds and runtime behavior, including sockets, CRT descriptors,
  pipes, disk/DNS workers and zero-time operations. A fallback loop does
  not supply missing native providers.
- Static libuv linking, coexistence with an embedding application's libuv,
  cross-compilation and broader platform/build coverage.
- Remaining long event batches, native pumping, timer scans and settlement
  costs. Existing burst measurements show runnable tasks can be delayed;
  bounded work and sustained fairness are not established by completing
  a finite workload.
- Sustained mixed network, TLS, disk and DNS workloads, resource retention,
  cancellation storms and larger connection counts. Existing Linux
  regressions and finite benchmarks do not complete the stress-validation
  gate.

The detailed evidence and unchecked gates are in the
[production plan](async-production-plan.md). The optional native TLS codec
experiment is a performance investigation, not a missing TLS service or a
prerequisite for the current transport API.

## What the CPAN comparison tells us

These libraries demonstrate concrete facilities users may expect. Their
existence does not establish identical semantics or performance in XPerl.

| Reference | Facility relevant to a gap above |
| --- | --- |
| [Future 0.54](https://metacpan.org/pod/Future) | Result combinations such as `wait_all`, `needs_all` and `wait_any` |
| [Mojo::Promise, Mojolicious 9.55](https://docs.mojolicious.org/Mojo/Promise) | `all_settled`, `race` and concurrency-limited `map` |
| [Coro 6.57 channels](https://metacpan.org/release/MLEHMANN/Coro-6.57/view/Coro/Intro.pod#Channels) | A reusable channel that suspends producers when item capacity is reached |
| [IO::Async::Stream 0.805](https://metacpan.org/pod/IO::Async::Stream) | `read_exactly` and `read_until` |
| [IO::Async::Loop 0.805](https://metacpan.org/pod/IO::Async::Loop) | Running children and capturing output |
| [IO::AIO 4.81](https://metacpan.org/pod/IO::AIO) | Async directory reads |

Cancellation policy needs its own review when borrowing an API shape.
For example, Future's `wait_any` cancels unfinished inputs when a winner
completes, and Future::AsyncAwait documents backward cancellation of an
awaited future on supported Perl versions. XPerl leaves a borrowed source
alive when one observer is cancelled. A helper must preserve that sharing
unless the caller explicitly gives it ownership of the input.
[Future, wait_any](https://metacpan.org/pod/Future#wait_any) ·
[Future::AsyncAwait, Cancellation](https://metacpan.org/pod/Future::AsyncAwait#Cancellation).

## What this means for the gateway target

A gateway author can build coordination policies on XPerl's public tasks,
resolvers and existing I/O services without another async framework. That
is the foundation demonstrated by the gateway-shaped tests. It does not
mean base already supplies task groups or a
complete gateway implementation. The author currently writes those pieces.
PAGI conformance has not been established.

HTTP, WebSocket and HTTP/2 libraries are separate protocol consumers of
this foundation. Bundling them is a separate decision. Integration with
other Perl event loops is lower priority than making the built-in model
complete and convenient.

## Next work

1. Finish the platform, linking, fairness and sustained-load gates for the
   existing foundation.
2. Extend application workloads for the experimental interfaces beyond
   the initial integration and build/platform matrix.
3. Validate process capture's native lifetime and deployment limits before
   deciding whether interactive streams or descendant-group ownership are
   required as separate interfaces.

`await LIST` was discussed and deferred. It is not implemented or required
to build collection helpers.
