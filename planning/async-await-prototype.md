# Async tasks on the existing execution stacks

This prototype builds async tasks on the execution machinery used by
generators. It adds a task interface and a small default driver. It does
not copy native C stacks or introduce scheduling into ordinary opcode
dispatch.

## What a program does

```perl
use async;
no warnings 'experimental::builtin';

sub wait_for_result ($task) { return await $task }

async sub child ($value) {
    await XPerl::Task->delay(0);
    return $value + 1;
}

async sub main () {
    my $a = child(20);
    my $b = child(21);
    return wait_for_result($a) + wait_for_result($b);
}

print run(main()), "\n"; # 43
```

An async call creates an `XPerl::Task`. The driver starts its execution in
scalar context. An unfinished await parks the whole Perl call chain,
including ordinary helper calls. The dependency's eventual value or
exception is delivered at that await. Helpers need no async declaration.

`use xperl` enables the feature and imports the built-in `run` too. The
separate `async` pragma enables async syntax, signatures and the driver.
The syntax and classes are experimental.

## Shared execution machinery

Tasks and generators use the same private execution record, currently
named `PERL_GENERATOR`. Its stacks, activation pads, dynamic bindings and
cleanup machinery provide the ownership boundaries we need. Task creation
wraps a body in a private `XPerl::_Fiber`, rather than introducing another
stack representation.

The task object is separate. It holds results, dependencies and scheduling
state. The default driver is implemented in Perl behind a built-in entry
point. Stack preservation and exceptional resumption do not depend on that
driver.

| Private operation | Behavior |
| --- | --- |
| Create | Retain the body and capture its initial interpreter settings |
| Step | Start execution or resume with values |
| Exceptional step | Raise an exception at the suspended operation |
| Close | Reinstate bindings and unwind a suspended execution |
| Step result | Distinguish ordinary yield, dependency wait and completion |

Execution uses normal Perl frames and actual lexical storage. Arguments
retain their aliases. Signature parameters bind when the body starts.
Sharing a compiled sub does not share its live activation pad between
tasks. Closures and shared `state` variables retain normal Perl semantics.

Regex matches need an additional ownership boundary. The compiled regexp
holds captures and the matched subject, so saving `PL_curpm` alone lets a
second task overwrite the first task's `$1`. At a switch we move live match
results out of the shared regexp and retain its opcode binding. Resumption
puts the results back into the original regexp. This preserves ordinary
same-pattern behavior while an execution runs and avoids copying the subject.
Saved outer matches are included, even when an inner scope hides them.

A fresh task or generator starts without a previous match. Its captures
are undefined, and `//` cannot reuse its caller's pattern. This intentional
isolation avoids retaining an opcode owned by a caller that may have returned
before the new execution resumes. Completed core-engine matches with owned
subjects are supported across a park. Extension engines, borrowed subjects
and value-magic annotations are not supported there. The synchronous caller
guard preserves match metadata without claiming ownership of borrowed
subject bytes. Custom engines keep their ordinary nested-callback semantics
during cleanup.
Regex value-magic annotations are not isolated by this prototype.
Named capture values are isolated, but the iteration cursor of `each %+`
or `each %-` is shared. Collect the keys before awaiting if an iteration
must span suspension.

## Where suspension is safe

A private task dispatcher handles a suspending `OP_AWAIT` directly, passing
the actual execution owner. A nested native callback enters another
dispatcher and reaches the generic await entry. That entry may return an
available result, but cannot park an unfinished wait. Checking Perl stack
identity alone would not establish this boundary.

This preserves ordinary nested Perl calls without pretending that their
native callers can be retained. Sort, regex, tied and XS callbacks remain
suspension barriers. The ordinary dispatcher and ordinary generator
dispatcher do not gain an await check.

Every real park runs the localization preflight before detaching bindings.
The driver registers a waiter only after receiving a successful wait
packet. A caught preflight failure leaves no stale dependency or duplicate
wakeup. Available results require no park.

## Generators inside tasks

`XPerl::Task::next_value($generator)` drives a generator which may await.
The child returns to this ordinary Perl adapter with a distinct wait
result. The adapter awaits in its parent execution, then supplies the
value or exception to the child. It continues until an ordinary yield or
completion. Each native resume call returns before the outer execution
parks.

A token claims the generator throughout one adapter call. It owns a
reference to the wrapper. The execution borrows the token, and token
cleanup clears that pointer. There is no reference cycle. Exceptions and
cancellation release the claim. A replacement adapter first waits for any
dependency left by an abandoned adapter.

Raw generator calls and `iter` do not relay waits automatically.
Transparent iteration needs a resumable Perl wrapper or an interpreter
continuation for the original call. That is separate from proving the
stack machinery.

## Default driver policy

The driver manages a ready queue, dependencies and timers. A task created
inside a run joins its queue. An outside task stays unstarted until passed
to `run` or awaited. Running one outside task leaves unrelated tasks alone.

When the root finishes, unfinished work belonging to its run is cancelled
and unwound. Cleanup-created tasks stay unstarted for a later run.
Completed tasks leave the driver's strong registry immediately, so a long
root does not retain every child's result. Waiter references are weak.
Dependency cycles raise an exception instead of leaving an idle driver.

Cancellation closes an unstarted or suspended execution. It is terminal,
including when cleanup reports an error. Raising a dependency failure at
await is different: user code may catch it and continue. The default
cancellation exception has a distinct type. A running task cannot close
itself. Cleanup follows generator warning rules. An escaping exception does
not stop other tasks from unwinding. A root or driver failure takes
precedence over cleanup failures.

New interpreters start with an empty driver. Tasks and fibers skip cloning
because saved executions belong to their original interpreter. Async
factories retain their bodies with the existing refcounted XSUB payload,
which the interpreter knows how to clone.

## Review findings incorporated

Astra reviewed the native suspension boundaries, execution ownership and
cleanup paths. The review caught ways to orphan work during teardown,
retain completed results, lose an exception during driver loading, and
confuse two consumers of one generator. Independent probes confirmed the
capture fix, including hidden outer matches and abandonment inside regex
callbacks. The runtime retains canonical exception objects across awaits,
so catching a failure does not depend on reconstructing it from text.

## Current limits

The initial I/O adapter supports byte-oriented sockets and pipes through
`XPerl::Async::IO`, using IO::Poll alongside the existing timer queue. Disk requests
use a native worker through `XPerl::Async::IO::Disk`. `XPerl::Async::IO::DNS` adds system
name resolution through an independent worker. `XPerl::Async::IO::TLS` drives
nonblocking SSL connections through the same readiness waits.
Timers require Time::HiRes and
use a monotonic clock when available. The fallback clock is wall time.
The default driver cannot be nested in the same interpreter.

`eval BLOCK` can span a wait. An unfinished await in `eval STRING` fails
the localization guard because its compiler saves are not isolated.
Other unsupported active localizations have the existing generator limits.

`__SUB__` refers to the raw body and bypasses task creation. Recursive async
code must use its declared name. Traditional named prototypes and
signatured anonymous async subs are supported. Transparent generator
iteration is not implemented.

The lexical follow-up adds `my async sub` and `state async sub`. These use
the normal lexical-sub closure machinery and return tasks when called.
An escaped function retains its captured variables, and state belongs to
that function instance. Named lexical recursion uses an ordinary
`my sub name;` forward declaration before the async definition. Async
forward declarations without a body are not supported.

The deparser supports basic lexical async declarations. Its existing
limitations with ordinary lexical subs also apply: some enclosing
signatures and declaration ordering around captured variables do not
round-trip correctly.

The multisub follow-up adds `async multi sub`. Calls create tasks, and
dispatch runs inside those tasks. Every clause must be async. Guards can
await before selecting a clause, and a no-match failure reports the original
call file, line and lexical diagnostic language. The saved call metadata
does not retain the creator's code or package.

The method follow-up adds named, anonymous and private lexical async
methods, including async multi methods. Role composition binds the retained
Perl body to its consumer before publishing its task factory. Each call
captures one receiver for both `$self` and field access and keeps that
object alive. Automatic `DESTROY` and `TEARDOWN` hooks remain synchronous.

The named-declaration follow-up completes forward reservations in place.
References to those reservations and callback references therefore call
the task factory. The Perl body keeps its original lexical storage.
Publication is reversible while callbacks run. Interpreter cloning owns
an independent copy of that rollback state. Explicit callback changes to
the binding are preserved when a declaration fails.

The library avoids cycles in its own waiter and relay machinery. It does
not collect arbitrary cycles created by application closures and task
references. Explicit cancellation can break execution ownership.

A stable public fiber interface should follow after reviewing these
semantics with working consumers.

## Next consumers

The I/O follow-up supplies readiness tasks without creating a suspended
execution for each watch. Byte operations await those tasks from ordinary
Perl helpers. Cancellation unwinds the operation and unregisters its private
wait. The driver polls without blocking while runnable tasks exist and waits
until readiness or the nearest timer when idle.

Operations retain the requested handle and bytes before returning a task.
One reader and one writer can consume a handle concurrently. Explicit close
fails its waits, and each operation checks the descriptor and file identity
before another syscall. Those checks do not replace handle generations on
every platform, so outside code must not close and reopen an active handle.
Nonblocking mode is left enabled because descriptor aliases share it.

The first adapter uses IO::Poll on POSIX stream sockets and pipes.
Its public API is experimental. Windows validation and
subprocess support remain follow-ups. Partial writes are not reversible, including on timeout
or cancellation. A cancelled connect may leave the kernel attempt running
until the caller closes that socket.

Socket writes use MSG_NOSIGNAL when available. Other writes use the native
thread-local SIGPIPE guard where supported, so pipe writes work in ithreads
without changing the process signal handler. The mask is restored before
the write loop can await. This does not start a native worker thread.
Without that guard the parent temporarily ignores SIGPIPE around a write,
and child ithreads reject writes which cannot use MSG_NOSIGNAL.

The disk adapter uses a small native service owned by each interpreter.
It never passes Perl values to a worker. Each job owns copied bytes and
pathnames, opens and closes its file on the worker, and publishes C results
through a notification pipe. A Perl task collects those results on the
owning interpreter. This works without Perl ithreads and gives cloned
interpreters independent queues.

Disk operations take absolute paths, so a later chdir cannot redirect a
queued request. Cancellation ends the waiting task while the native job
keeps responsibility for resources until physical completion. Both the
task driver and the worker check timeouts. Queued expiry therefore prevents
late creation or truncation even when Perl has not delivered its timer yet.
Started writes can leave partial changes. Interpreter destruction requests
shutdown without joining a filesystem syscall that might not return.

Requests and retained native bytes stay bounded through completion, not
only while waiting to execute. Waiting producers are woken in queue order.
Native workers block signals so Perl handlers never execute on a thread
without an interpreter. Fork must precede service startup. Builds which
unload extensions at interpreter destruction cannot use this backend.

IO::AIO was considered before adding the service. Its process-wide queue
retains Perl callbacks and buffers, which would let one interpreter process
another's results. A per-interpreter service avoids that ownership problem.

DNS shares that service implementation and its task adapter, with a
separate queue so a blocked lookup cannot occupy the disk worker.
The system resolver supplies hosts-file, NSS and DNS behavior. The worker
copies bounded address records and releases the resolver's temporary list
before publication. Perl receives Socket-compatible records and signed
resolver error codes. Cancelling a lookup stops waiting, without promising
to interrupt the resolver. No event loop or Perl callbacks run on a worker.

The TLS adapter uses IO::Socket::SSL for verified handshakes and encrypted
I/O. It owns the transport once upgrade starts, rejects raw operations on
that connection and closes on cancellation or failure. Close notifications
distinguish clean EOF from an abrupt transport close. Configuration and
certificate loading are synchronous. The network waits are cooperative.

Each TLS connection permits one reader and one writer concurrently.
OpenSSL encrypts and decrypts through memory BIOs. A cooperative transport
task moves ciphertext over the socket in both directions. This lets a
reader keep processing input while the writer waits for socket space,
including when both peers fill their send buffers. Native SSL retries
retain their owner and plaintext until the retry completes.

The transport bounds retained input and output between SSL calls. These
limits do not bound temporary allocations inside OpenSSL, such as a large
certificate flight. Public operations check deadlines even while making
progress and yield periodically. Successful operations drain their output
before returning, including control traffic generated by a read. A reader
can leave that draining to an active writer so it can keep consuming input.

Raw ciphertext writes use XPerl::Async::IO's SIGPIPE protection. The native
extension guards library setup, handshakes and shutdown on the current OS
thread too, including in ithreads. Data calls use memory BIOs without a
second signal guard. The guard preserves a signal already pending when it
starts and restores the mask before awaiting.
Peer EOF and explicit shutdown avoid the dependency's process-wide SIGPIPE
ignore, which could discard an unrelated pending signal.

LeakSanitizer reports a pre-existing allocation from the dependency's
default DH parameters: loading IO::Socket::SSL alone with
PERL_DESTRUCT_LEVEL=2 retains 576 bytes on the local OpenSSL 3 build.
The async TLS test initially reported the same allocation. Focused leak
checks suppress only XS_Net__SSLeay_PEM_read_bio_DHparams after confirming
that control. No change to that CPAN dependency is included here.

The API draws on [Future::IO](https://metacpan.org/pod/Future::IO)'s
awaitable operations and explicit treatment of cancellation after partial
progress. [IO::Async::Stream](https://metacpan.org/pod/IO::Async::Stream)
provides the broader checklist for buffering and backpressure. The first
XPerl layer uses explicit byte operations, leaving framing and encoding
to its consumers.

Define the producer interface before making task fields or private fiber
methods public. Other libraries can provide their own `run` policy over
the same execution operations. The built-in driver can keep its own policy
without a configurable dispatcher or per-opcode scheduling checks.

## Validation and measurements

Validation completed on 2026-11-27:

| Build | Coverage | Result |
| --- | --- | --- |
| Threaded, ordinary stack, GCC 13.3.0, `-O3` | Full test suite | Pass |
| Threaded, reference-counted stack, debugging, `-O3 -g` | Generator and async tests, deparser, xperl pragma, stack cloning | Pass |
| Unthreaded, ordinary stack, debugging, ASan, `-O1 -g` | Generator and async tests, deparser, xperl pragma | Pass |

The sanitizer run used `PERL_DESTRUCT_LEVEL=2` and
`ASAN_OPTIONS=detect_leaks=1:abort_on_error=1` in an untraced tmux process.
It reported no address or leak errors. The compiler logs contained no
warnings. Astra independently checked hidden caller captures, native regex
cleanup and interpreter threads.

The method follow-up passed the full normal suite and the RC/debug class,
role, generator and async checks. Its async-method and role-suspension
regressions passed ASan and leak checking too. The builds had no compiler
warnings.

The native I/O follow-up passed focused checks on 2026-11-28 in every
threaded/unthreaded and ordinary/reference-counted stack combination.
Threaded and unthreaded ASan/LSan runs passed too, with the confirmed
IO::Socket::SSL default-DH allocation suppressed as described above.
Pipe coverage includes ithread backpressure, cancellation and broken peers
with default SIGPIPE handling, plus preservation of existing pending signals.

The full-duplex TLS follow-up passed the full normal suite and focused
async, generator and iterator checks on 2026-11-28. The focused checks
covered threaded and unthreaded builds, ordinary and reference-counted
stacks, and both sanitizer builds. They exercise simultaneous traffic
under socket backpressure, fragmented records, cancellation, callback
cleanup, buffer limits, deadlines and cooperative progress. Astra reviewed
the native ownership and retry rules. The same dependency leak suppression
described above was used for TLS leak checks.

Expanded ASan coverage found an existing 136-byte leak after a role
composition conflict in `t/role/role_conflict_resolution.t`. A control
using the original compiler and class sources from `eb29697055` reported
the same allocations. This is a separate role cleanup issue, not a failure
of async-method execution.

The benchmark compares the preserved interpreter from `689a901f46` with
`c63b0c2f5b`, on the same x86-64 Linux host with GCC 13.3.0, threads and
`-O3`. Runs were pinned to CPU 0 after validation builds finished, with
`PERL_HASH_SEED=0`, `PERL_PERTURB_KEYS=0` and `PERL_JSON_PP_USE_B=0`.
Each case had a warmup followed by repeated process-CPU measurements.
The table shows the median nanoseconds per loop iteration, not the cost
of an individual opcode. Ratios are after divided by before; larger means
more CPU time. CPU-tick resolution and code layout can affect small changes.

| Operation | Before (ns) | After (ns) | After / before |
| --- | ---: | ---: | ---: |
| Arithmetic loop | 45 | 45 | 1.000 |
| Ordinary sub call in a loop | 68 | 66 | 0.971 |
| Create and destroy a closure | 300 | 300 | 1.000 |
| Create and destroy an unstarted generator | 760 | 800 | 1.053 |
| Create, yield twice, destroy | 2,000 | 2,200 | 1.100 |
| Same operation retaining a capture | 2,600 | 3,600 | 1.385 |
| Create and destroy an unstarted task | — | 1,600 | — |
| Create and run an immediate task | — | 7,000 | — |
| Pending await and child task completion | — | 8,500 | — |
| Same await through ordinary helpers, depth 8 | — | 10,000 | — |
| Same await through ordinary helpers, depth 32 | — | 14,000 | — |

Ordinary execution showed no slowdown in these cases. Preserving matches
costs more at execution switches, particularly when a live capture needs
its result retained. The deeper-await cases include helper entry and exit,
child creation, driver work and completion, rather than measuring only the
stack exchange. These are relative measurements from one machine.
The immediate-task case starts a driver each iteration. The pending-await
cases use one driver for the whole sample and report CPU time per child
awaited. Subtracting those rows does not give the cost of suspension.

The script and raw samples are
[`async-await-bench.pl`](async-await-bench.pl) and
[`async-await-results.json`](async-await-results.json). The preserved
baseline executable used its original `feature.pm` because feature-bit
assignments differ between revisions. A separate baseline build can use
its own library directory instead.

### TLS transport cost

The initial memory transport in `7ec46b0f5d` adds ciphertext copying and
Perl bookkeeping. On 2026-11-28, a one-way 8 MiB loopback transfer took
about twice as long as the earlier socket-backed adapter. That earlier
adapter cannot support concurrent reads and writes on the same connection.
No ordinary opcode or synchronous I/O path changes with this adapter.

These are elapsed seconds on the same x86-64 Linux host, using the main
threaded ordinary-stack build with GCC, `-O3` and OpenSSL 3.0.13. The
baseline loads TLS.pm from `8554c08805` with the same interpreter and other
modules. Sender and receiver run concurrently at opposite ends of one
connection, with 16 KiB plaintext reads. Timings exclude setup and handshake.
The variants alternate after validation jobs finish. These local loopback
measurements do not predict throughput over a real network.

| Sample | Socket-backed (s) | Memory transport (s) |
| --- | ---: | ---: |
| 1 | 0.051206 | 0.106094 |
| 2 | 0.051938 | 0.101979 |
| 3 | 0.050960 | 0.101794 |
| 4 | 0.053417 | 0.101880 |
| 5 | 0.050464 | 0.103018 |
| Median | 0.051206 | 0.101979 |

The median after/before ratio is 1.992, where larger means more elapsed
time. Median handshake times were 0.025953 and 0.026338 seconds.

### TLS optimization follow-up

The follow-up uses native SSL data calls on the established memory BIOs.
We already move ciphertext ourselves, so the socket library's data wrappers
duplicate transport work. Certificate setup and verification continue to
use IO::Socket::SSL. The transport reuses its input count instead of querying
OpenSSL again, and skips speculative input probes after a successful write
when no application reader is active.

`write_all` groups records before flushing. This uses more of the existing
output allowance to reduce socket work. The hard buffer limit and the
flush before public completion apply as before. Deadlines are checked
between records, and long transfers yield to other tasks. A timeout may
find that OpenSSL accepted all the plaintext while ciphertext remains
unsent. The reported accepted-byte count is not a delivery guarantee.

With the data wrappers removed, the adapter classifies native SSL errors
and clean EOF itself. It captures errno before formatting diagnostics and
requires the TLS shutdown flag for EOF. An unexpectedly missing SSL owner
fails the operation. Astra reviewed these changes and the regressions.
The final TLS checks passed across the build matrix, including ASan/LSan.
The full suite's functional tests passed with `NO_COLOR` unset. Its final
MANIFEST check passed after removing the benchmark from MANIFEST, since
planning files are excluded from the distribution.

The following medians come from alternating runs on 2026-11-28, using
the same interpreter and other modules for every variant. The setup is
x86-64 Linux, GCC 13.3.0, threads, ordinary stacks, `-O3`, OpenSSL 3.0.13
and TLS 1.3. Processes are pinned to CPU 0. Each case uses five samples,
16 KiB plaintext reads and default socket buffers. Timings exclude setup
and handshake. Duplex sizes are per direction. These are local relative
measurements, taken separately from the earlier table.

| Transfer | Socket-backed (s) | Initial duplex (s) | Optimized duplex (s) |
| --- | ---: | ---: | ---: |
| 8 MiB, one way | 0.036639 | 0.071348 | 0.056700 |
| 64 MiB, one way | 0.308043 | 0.601012 | 0.480773 |
| 64 MiB each way, simultaneous | Unsupported | 1.687636 | 1.567718 |

The optimized adapter takes about 20% less time for one-way transfers and
7% less time for simultaneous traffic than the initial duplex adapter.
One-way transfers take about 1.55 to 1.56 times as long as the socket-backed
baseline. This reduces the regression without eliminating it. The native
ownership checks, bounded buffering and cooperative driver have a remaining
cost. More complicated cached-owner and raw-write fast paths did not show
a reliable additional gain, so they were left out.

The [benchmark](async-tls-bench.pl) accepts a byte count and either `oneway`
or `duplex`. To compare older TLS adapters, put the saved module directory
ahead of `lib`, using the same interpreter. For example:

```sh
taskset -c 0 ./perl -I/path/to/saved/modules -Ilib planning/async-tls-bench.pl 67108864 oneway
taskset -c 0 ./perl -Ilib planning/async-tls-bench.pl 67108864 duplex
```

The [raw results](async-tls-results.json) include elapsed time, process CPU
time, handshake time and protocol details. They identify the source
revisions used for the earlier adapters.
