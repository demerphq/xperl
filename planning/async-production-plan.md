# Production async event backend

Status: Gate A committed; public Linux I/O uses the bundled libuv backend.
Linux final-teardown ownership is validated; scaling and platform validation
remain in progress, 2026-12-01.
This document sets the intended direction and the evidence required to
proceed. Public socket and pipe operations use native readiness while
borrowing their callers' filehandles. TLS takes ownership of its socket
when upgrade starts and selects native stream input and output when its
run, socket and available capacity permit it. Raw owned streams remain
private. The private interface is not final.

## Current progress

Updated from the current `xperl/main` implementation, 2026-12-01.

The execution engine and [public library inventory](#public-library-completion)
are implemented on their documented supported configurations. Interfaces
remain experimental. The initial API review is complete; production-validation
gates remain outstanding. The [gap analysis](async-capability-gaps.md) records the
available services and their remaining deployment limits.

At `d70a13c358`, the ordinary Linux build passes the async, generator,
native-backend and focused Porting checks, including datagrams, directory
enumeration and subprocess capture. The threaded RC-stack DEBUGGING
AddressSanitizer runtime passes the non-TLS subsystem checks with
`PERL_DESTRUCT_LEVEL=2`, leak detection and no suppressions. Logs are under
`tmp/async-process-main*` and `tmp/async-process-asan*`.

The mixed-workload follow-up at `cedf7030e9` adds simultaneous UDP, directory
and subprocess operations to the existing bidirectional TCP/TLS, disk, DNS,
timer and cancellation workload. The ordinary and threaded RC-stack
AddressSanitizer runs pass with empty stderr. The latter uses only the
documented OpenSSL suppressions. Logs are under `tmp/async-services-mixed*`.
These are bounded integration checks, not sustained-load or platform gates.

The clean service checkpoint at `d70a13c358` completed on 2026-12-01 at
12:22:35 UTC. A fresh ordinary unthreaded GCC 13.3 build with `-O3` passed
the complete core suite and the separate Porting suite with empty stderr.
Installation into a workspace-local prefix passed the expanded smoke test
using only installed library paths, including directory enumeration, UDP,
subprocess capture and TLS. Logs are under `tmp/async-services-checkpoint-*`.
This checkpoint precedes the mixed-workload follow-up and Winsock socket-kind
fix. Their focused checks are separate from that complete-suite result.

A MANIFEST-only distribution from `13df529f2a` completed on 2026-12-01 at
12:45:34 UTC. A fresh threaded RC-stack DEBUGGING GCC 13.3 `-O1` build passed
the async, generator, native-extension and focused Porting checks, then
installation and the installed-library smoke. Only MANIFEST files supplied
the build, and the smoke excluded site/vendor modules. Logs are under
`tmp/async-services-dist-rc-*`.
This is a distribution/subsystem checkpoint, not a second complete-core run.

At `582ca5b7ae`, all hosted Linux ordinary, threaded, RC/debug and sanitizer
jobs and the Windows fallback job pass. The macOS job failed to acquire a
runner before any build step. GitHub reported hosted ARM64 capacity
constraints. `bad7471b68` selects the documented macOS Intel runner and
allows independent per-platform manual retries without cancelling the
other platform runs. macOS confirmation remains pending.

The complete hosted async matrix at `35ab74b005` now passes: ordinary,
threaded, RC/debug and sanitizer Linux configurations, Windows fallback
and macOS Intel fallback (run `46653590788`). The Intel run exposed an
invalid UTF-8 test filename and a real UDP SIGPIPE difference. The portable
byte fixture and shared send-protection fixes pass that matrix. The composed
installed-API smoke at `aec45e6152` also passes on both local installations
and the threaded RC-stack sanitizer runtime with the documented TLS
suppression. Logs are under `tmp/async-owned-*`.

The longer Linux mixed-service probe now includes UDP, directory reads,
subprocess input/capture and explicit `cede`. All providers progress and
retired native/worker charges and descriptor counts return to baseline.
The extended memory samples fluctuate rather than establishing a general
resource bound. See the [resource follow-up](libuv-backend.md#udp-directory-and-subprocess-resource-follow-up).
The new-provider/native checks also pass with the system libuv preloaded;
the extension exports only its bootstrap symbol. This does not complete
the broader static-link and embedding-host coexistence gate.

The clean library checkpoint at `502421db14` completed on 2026-11-30.
An ordinary unthreaded GCC 13.3 build with `-O3` passed the complete core
and Porting suites. A separate clean threaded DEBUGGING build with the
RC stack, `-O1` and AddressSanitizer passed the async, generator and native
backend suites with full destruction and leak detection. TLS checks passed
with the documented OpenSSL suppressions; other subsystem checks used no
leak suppressions. Logs are under `tmp/async-library-checkpoint-*` and
`tmp/async-library-asan-*`. This checkpoint precedes the task-group work.

Task-group integration passes the async/generator and focused Porting checks
on 2026-12-01. The isolated threaded RC-stack DEBUGGING AddressSanitizer
build passes the non-TLS async/generator suite with full destruction, leak
detection and no suppressions. Logs are under `tmp/task-group-*`; these are
subsystem checks after the complete-core checkpoint above.

Cleanup scopes pass the ordinary async/generator suite and focused Porting
checks on 2026-12-01. The threaded RC-stack DEBUGGING AddressSanitizer build
passes the non-TLS async/generator suite with full destruction, leak detection
and no suppressions. Coverage includes handler deadlines, private raw-read
retirement, forced cleanup unwind and interrupted group construction. Logs
are under `tmp/cleanup-scope-*`. The earlier changing-tree full-suite run's
diagnostic-churn and bootstrap failures pass after regeneration and rebuilding;
that run is not recorded as a clean complete-core checkpoint.

The `cede` and automatic-generator-call integration passes ordinary
async/generator, argument, magic, overload, builtin, deparser and focused
Porting checks on 2026-12-01, after migrating the remaining postfix scheduling
calls. The threaded RC-stack DEBUGGING AddressSanitizer build passes the
non-TLS async/generator and affected calling-convention suites with full
destruction, leak detection and no suppressions. Logs are under
`tmp/cede-*`. Zero-duration delays retain their timer behavior; generator
`yield`, including empty yields, has no scheduler-handoff meaning.

The clean GCC 13.3 ordinary unthreaded `-O3` checkpoint at `2f0a552979`
passes the complete core and Porting suites on 2026-12-01. The first core
run identified the missing `Opcode` category for `cede`; the correction
passes the failed checks, the complete Porting suite and a fresh complete
core rerun. Logs are under `tmp/async-cede-checkpoint-*` and
`tmp/async-cede-core-final*`. This precedes async iteration and later work.

Task-owned async iteration passes the ordinary async/generator and affected
loop suites on 2026-12-01, followed by the same runtime coverage on a
threaded RC-stack DEBUGGING AddressSanitizer build with full destruction,
leak detection and no suppressions. The checks include partial-row unwind,
producer exceptions, retained adapter queues and canonical exception
identity. Logs are under `tmp/async-iteration-*`.

The `cede` builtin requeues the current execution directly, without a timer.
`yield` is reserved for generator values, including an empty value list.
The ordinary async/generator
suite and B::Deparse regressions pass, as do the task-yield and generator
checks on the unthreaded RC/debug build with full destruction. The new
`perlasync` reference and `perlasynctut` walkthrough cover the public API;
the tutorial programs execute successfully. Logs are under
`tmp/task-yield-*` and `tmp/async-tutorial-examples*`.

Hosted revision `b3c885ce2c` passes all Linux configurations and macOS
fallback. Windows now compiles XS::APItest with big-object support, but
linking the `re` extension fails because its DLL cannot resolve
`Perl_diag_append_alien_digit_warning`. The Windows fallback gate and the
platform and resource gates below remain open.

The guarded-export fix is now integrated and the hosted Windows build
links successfully in run `46434124441`. Its tests expose separate binary
layer and declaration-cloning failures, tracked below. The signature-deparsing separator
fix passes executable round trips on both XPerl and blead. Main integration
checks pass with empty stderr after capturing the export generator's
configuration summary. Logs are under `tmp/async-checklist-fixes*` and
`tmp/deparse-signature-*`.

Astra High has revised both public async manuals: `perlasync` uses a
reference tone and `perlasynctut` teaches through a local client/server
conversation. POD and executable examples pass. Raw task rejections now
enter normal exception construction when awaited. The focused async,
generator and exception suites pass on ordinary Linux; focused rejection,
generator-context and exception checks also pass on an unthreaded RC-stack
debugging build at `7876897a90` on 2026-11-30. Logs are
`tmp/async-rejection-main-*` and `tmp/async-rejection-rc-*`. Astra's further
review found warning-envelope and uncaught-propagation problems. The fix
at `1d31b6778e` preserves an existing
fatal delivery, promotes previously delivered warnings when rejected, and
prints uncaught failures without replaying hooks. Rejection and exception
checks pass after main integration. The first combined run found separate
notification regressions, now fixed by `e67857c13a`.

Integration at `e3718b8b3d` passes the async, generator, exception, catch,
deparser, manifest and version checks on ordinary Linux. A fresh threaded
RC-stack debugging build at `4ee6813a4c`, with the task module and its
notification regressions from `e67857c13a`, passes the execution suites and
the new clone regression. Its separate thread suite passes too. These
checks finished on 2026-11-30 with empty stderr. Logs are
`tmp/async-main-current-*` and `tmp/clone-temp-audit/{tests,integration}.*`.

The hosted ordinary test suite passes at `0055626803`. All Linux async
configurations pass, including RC-stack and sanitizer builds. Windows
reaches the tests but fails binary-handle validation and thread cloning
during async declaration. The binary-layer fix at `6ded504c1e` passes local
I/O checks with empty stderr. A separate Windows-only probe captures the
native cloning assertion stack in run `46442463728`; it is not an
integration branch. The underlying clone bug is fixed by `e3718b8b3d`:
ordinary clones must not inherit ownership of the parent's temporary
stack. The new thread and stack-copy tests pass locally, including the
declaration examples. Hosted Windows and macOS results remain pending.

The complete Porting suite passes at `61718e6d2d` on ordinary/unthreaded
Linux, finishing on 2026-11-30 at 17:21 CET with empty stderr. The latest
manifest and version checks also pass after the clone regression was
added. Logs are `tmp/async-current-porting.*`. An interrupted full-core
run does not establish another complete-core checkpoint.

The user's complete ordinary/unthreaded Linux run passed on 2026-11-30 at
14:08:42 CET. The subsequent logged warning audit passed at 14:17:45 CET,
with GCC 13.3 and `-O3`, after capturing expected undef-conversion warnings
in the Tensor sparse-data regression. No additional warnings appeared;
stderr contains DBI's profiling-test reports. Logs are
`tmp/test-warning-audit-20261130.log` and its `.stderr` companion. These
complete-core runs precede the internal I/O yield replacement below.

The post-fix complete ordinary/unthreaded Linux suite passes at
`f815f0accf`, finishing on 2026-11-30 at 18:46 CET with empty stderr.
This includes the task propagation, notification, catch-pad, deparser and
scalar-cloning fixes, with GCC 13.3 and `-O3`. Logs are
`tmp/async-post-fixes-full.*`.

Hosted run `46475762992` confirms the clone and byte-layer fixes on
Windows. Its only failing async file is the loopback coordination test:
the Windows `accept` wrapper overwrites the original Winsock error while
converting a failed socket. The inherited fix at `cccca7b423` returns
failure before conversion. Its portable socket regression passes locally;
Windows confirmation is pending. macOS and the ordinary/RC Linux jobs
pass in that run. The sanitizer jobs were still running when inspected.

A subsequent DBI test-only fix retains those reports in the test log and
checks their contents. The profiling test family now passes with empty
stderr on XPerl; the upstream-checkout test passes on Perl 5.36.3 too.
The async manuals use `try`/`catch`, enabled by `use xperl`, with executable
coverage of catching an awaited failure. These are focused checks after
the complete-core run, not another complete-core checkpoint.

Raw-write and TLS fairness checkpoints now use `cede;` directly.
The change passes focused I/O, TLS, mixed-workload, waiter and yield checks
on the main ordinary build and the separate RC/debug runtime. Deadline
checks, zero-time probes, write quotas and cancellation behavior are retained.
The main integration log is `tmp/luna-yield-main-integration.log`.

| Area | Demonstrated | Still required |
| --- | --- | --- |
| Execution and coordination | Stack suspension, tasks, collections, races, observer deadlines, bounded channels, owned groups, cancellation requests and awaited cleanup | Broader application workloads and production qualification; see the library checklist |
| Private backend contract | Independent readiness/completion sources, deterministic clocks, event ordering, deadlines and retirement | Exercise new providers against the same contract |
| Public Linux I/O | Raw socket/pipe readiness, TLS, UDP, separate disk/DNS workers, bounded directory enumeration and owned subprocess capture | Broader platform and sustained-load validation |
| Native lifetime | Repeated runs and interpreters, owner-thread exit, foreign final teardown while the creator stays alive, concurrent final cleanup and late retirement | Broader stress and equivalent ownership validation on other platforms |
| Scale and fairness | Indexed native watches, batched driver scans, sparse wakes, finite dense bursts, idle and repeated-use TCP process measurements through 10,000 connections and a bounded mixed workload | Remaining handle/timer scan costs, sustained mixed-load resource bounds, event storms and larger connection counts |
| Build and rollout | Fresh Linux distribution builds and installed smoke on ordinary/threaded and ordinary/RC-debug configurations, hosted Linux sanitizer and macOS fallback coverage | Windows, static libuv linking, cross-compilation and broader platform validation |

The long-lived owner-thread retention bug is fixed on the pinned Linux
backend. Final interpreter destruction and owner-thread exit claim each
service once under a lock, then close its native resources outside that
lock. The embedding host must stop executing that interpreter before
destroying it. This does not allow live operations to move between threads.

The Linux initialization and stream-case gaps now have regression coverage.
Current follow-ups finish completion-stream failure contracts, driver
scalability and sustained-load validation.
The library component tests below are complete on the tested
Linux configurations. They are not a PAGI conformance run or a claim that
the production gates have passed.

### Gate status

Linux TLS now uses the completion transport when eligible, with readiness
fallback selected once per connection. Raw streams keep borrowed-handle
semantics. The next priorities are sustained-load and release validation,
then platform expansion. Further fairness work remains open:
the delivery row limit is a first bound, not a timer-latency improvement.

Adaptive TLS selection passes the async, generator and native-extension
suites on the Linux ordinary, unthreaded RC/debug, threaded RC/debug,
unthreaded ASan and threaded ASan builds. Native and forced-readiness TLS
fixtures pass alongside mixed selection and native adoption fault injection.
Leak checks use full destruction, with the existing OpenSSL DH-fixture
suppression limited to TLS/mixed tests. The native extension builds without
warnings. Regeneration and focused manifest/POD checks pass. Logs are under
`tmp/async-tls-selection-20261130/`. This is a subsystem checkpoint, not a
new complete-core run.

The subsequent ordinary/unthreaded Linux core checkpoint at `39050f0687`
with the measurement tools completed on 2026-11-30. Its only failure was
the new tool's missing Porting README entry. That entry is fixed, and the
complete Porting suite then passed. The core build had no compiler warnings.
Logs are under `tmp/async-timer-pairs-20261130/checkpoint-*`. This records
the full run and its documentation follow-up accurately; it is not a claim
that the original full harness invocation passed unchanged.

The user's subsequent rebuild and complete core harness passed on
2026-11-30 at 12:15:17 CET, on the ordinary/unthreaded Linux checkout
with GCC 13.3 and `-O3`. The worktree included the flat YAML distribution,
dispatch context fix, async/defer import and raw-write quota. The complete
run includes Porting. Later timeout-normalization edge fixes receive
focused matrix validation separately. The captured completion summary is
`tmp/async-write-fairness-20261130/user-full-suite.log`.

The outgoing-shutdown slice passes the async, generator and native-extension
suites on the main ordinary Linux build, threaded and unthreaded RC/debug
builds, and threaded and unthreaded ASan builds. The extension builds emit
no compiler warnings. Leak checking uses full destruction, without
suppression outside the TLS/mixed fixtures. A final focused run covers
overlapping shutdown requests on the same matrix. Logs are under
`tmp/async-shutdown-20261130/`. This is subsystem validation. The complete Porting suite passed on
2026-11-30 at 01:36:18 CET.

The deadline-error and admission follow-ups pass the same subsystem matrix.
Final focused runs cover native withdrawal failure, retained exception
identity, overloaded read-length conversion and very large finite timeouts.
Native extension builds emit no compiler warnings. The manifest and POD
Porting checks pass. Logs are under `tmp/async-progress-errors-20261130/`
and `tmp/async-contract-20261130/`. These subsystem runs preceded the
latest complete-core checkpoint below.

The TLS completion-output follow-up passes the async, generator and
native-service suites on the same Linux matrix. TLS and mixed-workload
checks use the existing OpenSSL DH-fixture suppression. The full TLS
fixture also passes with completion output selected, including ASan/LSan
with full destruction. Its first wrapper run changed directory after
loading Net::SSLeay, which prevented symbol lookup from matching that
suppression. Correcting the wrapper's startup directory fixed the leak
check without changing the suppression. The focused manifest and POD
Porting checks pass. Logs and XBench comparisons are under
`tmp/async-tls-completion-20261130/`. This subsystem validation preceded
the latest complete-core checkpoint.

An earlier complete core checkpoint finished on 2026-11-30 at 02:16:49 CET,
against `075d67c8bd`. The main unthreaded ordinary-stack Linux build uses
GCC 13.3 with `-O3`. A full incremental build completed without compiler
warnings, and the complete core harness, including Porting, passed. This
refreshes the built interpreter and extensions; it is not another clean
Configure or distribution-only build.

The first run found missing producer metadata for the native extension's
reuse of the generic I/O diagnostic. `make regen` updated the catalog and
dependent source digests. The fix is committed as an admission fixup, and
the subsequent complete build and core/Porting run passed. The full run
prints pre-existing Tensor::XS uninitialized-value warnings, also present
in earlier checkpoints. Logs are under `tmp/async-checkpoint-20261130/`,
with the final run in `retry/`.

The native-input follow-up passes the async, generator and native-service
matrix, followed by focused TLS runs on the ordinary, RC/debug and sanitizer
builds. Those runs cover default transport, native input/output, ownership
races and mixed I/O. Leak checks use full destruction and the unchanged
OpenSSL DH-fixture suppression for TLS. Manifest and POD Porting checks
pass. Logs and XBench samples are under `tmp/async-tls-input-20261130/`.
This is subsystem validation after the complete-core checkpoint above.

The native-error change passes the async, generator, native-extension and
exception-framework suites on the main build, unthreaded and threaded
RC/debug builds, and unthreaded and threaded ASan/debug builds. The pack
follow-up passes I/O-diagnostic and language-pack checks on the same matrix.
Leak checking uses full interpreter destruction. Non-TLS checks are
unsuppressed. TLS uses only the previously documented OpenSSL DH-fixture
suppression, with its reporting disabled for subprocess-output comparisons.

The adoption follow-up passes the async, generator and native-extension
suites on the same Linux matrix. Separate runs with a descriptor limit of
256 exercise exhaustion and retry. Fault injection covers native allocation,
initialization and open failures for pipes and TCP sockets. Exception hooks
reuse the released descriptor and reset the service before returning.
Conversion tests close and reuse handles, introduce ties and reset the
service through PerlIO callbacks. The incremental builds emit no compiler
warnings. Sanitizer runs use the leak-checking policy above. Logs are under
`tmp/async-adoption-20261129/`. This is subsystem validation after the full
checkpoint, not another full-core run. The complete Porting suite also
passes, finishing at 18:05:17 CET on 2026-11-29.

The capacity follow-up passes the async, generator, native-extension,
exception and language-pack suites on the same Linux matrix. Full
incremental builds emit no compiler warnings. Native allocation and
exception-hook recovery checks use the leak-checking policy above. The
capacity regression also passes with a descriptor limit of 64 on the main
build. Logs are under `tmp/async-limits-20261129/`. This is subsystem
validation, not a new full-core checkpoint. The complete Porting suite
passes too, finishing at 18:52:53 CET on 2026-11-29.

The idle-validation follow-up passes the async, generator and native-service
suites on the same Linux matrix, with the leak-checking policy above.
Extension builds emit no warnings. The complete Porting suite passes,
finishing at 20:27:55 CET on 2026-11-29. Logs and before/after measurements
are under `tmp/async-wake-20261129/`. This is subsystem and Porting coverage
after the full checkpoint. See [idle handle validation](libuv-backend.md#idle-handle-validation).

The earlier fix `76c1c8dc22` marks completion-read input tainted
under `-T`, including empty reads and EOF. Its stronger regression fails on
the previous native implementation and passes in the complete checkpoint
and Linux matrix above.

Checked items describe demonstrated work in the scope stated on that item.
A completed Linux item does not establish Windows support. An unchecked
item may have a working Linux foundation while its remaining requirement
is still open.

| Gate | Current state |
| --- | --- |
| A: Private contract | Complete on the tested Linux build matrix |
| B: Native provider | Linux ownership and native TLS completion paths validated; bounded dispatch, broader stress and platform proofs remain open |
| C: Build and library policy | Linux fresh-build matrix and CI, installed smoke, macOS fallback CI and maintenance policy validated; Windows, static libuv linking and cross builds remain open |
| D: Public integration | Linux raw streams, workers and adaptive native TLS integrated; platform expansion and sustained-load validation remain open |
| Optional TLS optimization | The existing memory-BIO transport works; the separate native codec helper is unbuilt and unmeasured |

### Driver scan measurements

The native driver checks idle handle identity at most 64 task dispatches
apart while work stays runnable. A short ready queue or a new admission
does not restart the interval. Every turn polls native events and checks
deadlines. Explicit readiness probes and the idle path scan all handles.
Event delivery and public I/O syscalls validate their own handles. Poll and
custom backends keep their
existing scans.

An earlier admission benchmark, run on 2026-11-29 with the main threaded
ordinary-stack Linux build, gave these median wall times in milliseconds.
Each measurement used three samples and 25 sparse wakes. The compiler was
GCC 13.3 with
`-O3`, the bundled libuv was unchanged, and the descriptor limit was 32768.
Run `./perl -Ilib Porting/async-readiness-bench.pl 100,500,1000 25 3 public`
with that limit to repeat the workload. These are relative measurements on
one host, not portable latency targets.

| Idle socket reads | Admission before | Admission after | Sparse wakes before | Sparse wakes after |
| --- | --- | --- | --- | --- |
| 100 | 9.44 | 5.91 | 13.51 | 14.23 |
| 500 | 150.42 | 33.75 | 69.11 | 65.28 |
| 1000 | 589.83 | 59.27 | 134.02 | 109.16 |

The change reduces repeated work during admission. It does not remove the
full scans or establish linear scaling. Sparse wakes often have a short
ready queue and gained less from that change. A quiet handle replaced
outside the public close API may take 64 dispatches to be detected. Timeout
or cancellation can win before the next sweep. This is a dispatch bound,
not a time bound. Dense event storms, timer scans and larger mixed workloads
remain to be measured.

The scan change passes the full async suite on the main build. Focused
driver and I/O regressions pass on threaded and unthreaded RC/debug and
sanitizer builds. The new regression checks admission work, readiness before
a deadline, descriptor replacement during a busy round, and validation
before an idle wait. Negative controls confirm that omitting event checks,
the round bound or the idle scan makes those cases fail.

A follow-up fixes the short-queue case. With 512 quiet pipe reads and one
task yielding 100 times, the old driver validated every handle on every
turn. Using the full dispatch interval reduces the median validation count
from 51,200 to 1,024, with individual phases between 512 and 1,024. Every
turn continues polling events.

On 2026-11-29, instrumented median wall time fell from 52.91 ms to 2.25 ms
on the unthreaded ordinary-stack Linux build, GCC 13.3 `-O3`, libuv 1.53.0,
and a descriptor limit of 32768. These are relative measurements on one
host. Timings include the validation counter. Each version ran in three
processes, with three phases each, in balanced before/after order. Repeat
the workload with
`./perl -Ilib Porting/async-fairness-bench.pl 512 3 1 quiet`.

The follow-up passes the complete async, generator and native-extension
suite on the main unthreaded build. Focused I/O and driver tests pass on
threaded/unthreaded RC/debug and ASan builds with unsuppressed leak checking.
The added regression covers a sole yielding task, every-turn event polling,
and detection of quiet descriptor replacement within the dispatch bound.

### Timer scans

Many idle reads with timeouts used to make each yielding task scan every
pending timer. The driver now remembers the earliest deadline in an
examined prefix and a weak reference to its last future timer. Until that
deadline arrives, a native helper can inspect a single later registration
without scanning the prefix again. It refetches the anchor by key and
checks its identity, so hash compaction and reused task addresses are safe.

When that shortcut is unavailable, the driver scans in registration order.
This preserves the complete observed timeout batch even when its deadlines
differ. Small registries use the original scan. Cancellation, interrupted
settlement and signal-driven changes cannot publish a partly settled hint.
The weak reference does not keep a timer alive. Exact blocking-wait
calculation is unchanged, and full scans remain a possible cost.

`Porting/async-timer-bench.pl` uses XBench and XStats for separate admission
and quiet-yield measurements. It retains raw observations, confidence
intervals, precision stopping reasons and source identities. Pipe creation
and run teardown are outside the reported durations. Use `--counts 0` for
the yielding control without idle reads and `--counts 512,5000` for timed
read workloads. Comparative measurements use the same interpreter with
the original or new task module first in its library path.

The 2026-11-29 comparison uses the unthreaded ordinary-stack Linux build,
GCC 13.3 `-O3`, libuv 1.53.0 and a descriptor limit of 32768. The baseline
task module comes from `9f47094ea7`. Process order is original/new, then
new/original. XBench measures admission per read and quiet execution per
completed `delay(0)` yield. Loaded native libraries are shared by both
versions. The new core helper is present in the common interpreter but is
unused by the original task module.
Reproduce this comparison at `85da57c533`, before the backend class renames.

The first process order gives these means and 95% bootstrap intervals,
in microseconds per operation:

| Workload | Original | New |
| --- | --- | --- |
| Admit 512 timed reads, per read | 181.47 [172.82, 193.43] | 65.31 [64.85, 65.74] |
| Yield with 512 idle reads, per yield | 220.18 [215.31, 224.95] | 31.01 [29.35, 32.91] |
| Admit 5000 timed reads, per read | 1828.99 [1751.56, 1907.12] | 159.05 [152.27, 165.91] |
| Yield with 5000 idle reads, per yield | 5336.55 [5199.33, 5493.61] | 154.85 [151.09, 159.29] |

Quiet batches contain 100 yields. Loaded cases request a 3% relative
precision target, between six and twelve samples, and a 90-second case
budget. Several cases hit a sample or time limit without reaching that
target. Intervals describe individual process cases, not paired speedup
intervals. No filtering or baseline subtraction is used. Raw XBench
results and the comparison script are in `tmp/async-timers-20261129/`.

The reverse process order confirms the loaded-workload improvement. At
5000 reads, admission means are 1844.24 versus 159.70 microseconds per read,
and quiet means are 5429.23 versus 152.21 microseconds per yield. The
zero-read control has 8000 yields per batch. Its original/new means are
11.76/10.95 in the first order and 10.65/10.74 in the reverse order. Those
controls do not establish a consistent improvement or regression.

The focused driver and I/O regressions pass on threaded and unthreaded
RC/debug and ASan builds. ASan includes stack-use-after-return checking and
unsuppressed leak checking. The main async/generator suite passes too.
New regressions cover batch order, interrupted cancellation, timers created
during cleanup, weak ownership, hash compaction and iterator preservation.

### Dense readiness measurements

`Porting/async-fairness-bench.pl` parks public pipe reads, makes every pipe
ready, then awaits a 1 ms timer in the task that wrote the burst. A sibling
task repeatedly yields while the reads drain. The probe records timer
settlement separately from the timer waiter's next dispatch. Backend wait
time includes native polling and event conversion. The outer scheduler
poll also includes handle validation and settlement of the observed batch.

On the same main Linux build, medians across three samples of three rounds
were as follows, in milliseconds. Run
`./perl -Ilib Porting/async-fairness-bench.pl 100,1000,5000 3 3` with a
descriptor limit of 32768. Pipe creation, read admission and writing the
burst are outside the drain interval. The tool reports producer time
separately. Its timing wrappers add overhead, so these measurements locate
costs rather than establish an uninstrumented throughput baseline.

| Ready pipe reads | Longest backend wait | Longest scheduler poll | Drain | Timer continuation lateness |
| --- | --- | --- | --- | --- |
| 100 | 0.10 | 1.00 | 2.17 | 1.13 |
| 1000 | 1.84 | 14.71 | 31.23 | 14.43 |
| 5000 | 11.01 | 112.75 | 208.41 | 114.50 |

At 5000 pipes the timer settled about 21 ms late and then waited about
91 ms for dispatch. These are separate medians, not an exact decomposition
of a single round. A large batch delays runnable tasks even when native
waiting is nonblocking. The finite workload completes, but it does not
establish fairness under sustained traffic or a hard dispatch-time bound.

Do not truncate an observed readiness batch to improve these numbers. A
regression with two timed reads shows why: both bytes arrive before a
runnable task advances the clock past their deadline. Delivering just part
of that batch changes the other read into a timeout. Preserve the observed
batch while investigating event conversion and retirement costs.

The next measurement must separate native loop time, native-to-Perl row
creation, backend conversion and task settlement. A readiness-only snapshot
could retain ordered IDs in compact storage and decode a bounded number of
Perl rows at a time. Every chunk would still be settled within the same
driver call, after one deadline decision and before another task runs.
This could bound temporary row allocation, not total snapshot storage or
settlement time. Completion reads, writes and arm errors need separate
review before using that path. A per-turn settlement limit would require
an explicit change to what tasks can observe and cancel between chunks.

Watch retirement now lets `uv_close` stop the poll handle, rather than
calling `uv_poll_stop` immediately before it. With the same driver and
100 ready pipes, syscall tracing showed 600 `epoll_ctl` calls before and
500 after: one redundant removal per retired watch. A repeated untraced
5000-pipe run gave about 111 ms for the longest scheduler poll and 207 ms
to drain, close to the earlier 113 ms and 208 ms. This removes unnecessary
kernel calls without establishing a clear improvement in burst latency.
The long settlement interval remains open work.

Untimed readiness waits now omit the timeout diagnostic they cannot use.
A paired 5000-pipe comparison on the same build used six process samples
per version, each with three rounds, with balanced before/after order.
The median longest scheduler poll fell from 92.52 ms to 81.28 ms; drain time
fell from 190.64 ms to 175.30 ms. Timer continuation lateness fell from
93.20 ms to 81.15 ms. These paired runs are separate from the earlier
measurements above. Timed waits retain their original diagnostic construction
and progress snapshots. Long batch latency remains unresolved.

## Direction

Use the bundled libuv as XPerl's intended production event and I/O backend.
XPerl supplies its own
execution model and a batteries-included async environment. It does not
depend on an external Perl async framework.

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

Initially keep the existing native disk and DNS workers. Their independent
queues and bounds are valuable. Libuv's shared worker pool is not an
equivalent replacement. Keep the TLS codec independent of socket scheduling.
Do not build independent epoll, kqueue or IOCP backends before evaluating
libuv.

## Base-distribution capability target

PAGI is a capability baseline for XPerl. We are not undertaking a gateway
implementation or prescribing a new application interface here. PAGI's
author should be able to implement a native gateway and server using the
async and I/O facilities shipped in XPerl base, without Future::AsyncAwait,
IO::Async, Future or another separately installed async framework. Protocol
libraries may come from CPAN. Bundling a native xPAGI implementation later
is a separate decision.

Use PAGI's actual contracts and conformance cases to identify required
capabilities. Do not make its existing module dependencies requirements of
the native implementation. The base must supply:

- Native async execution, tasks, dependencies, timers and a supported way for
  a library to create and settle an awaitable result. Library authors must
  not depend on private driver hashes or backend registration methods.
- Ownership of child work within an application lifetime, end notification,
  races/timeouts with explicit loser-cancellation policy, and graceful
  asynchronous cleanup before destructive termination.
- Bounded event queues and backpressure. Cancelling a receive waiter must
  not consume its event, cancel another waiter or close the shared transport.
  Independent observation of scope end must not consume incoming data.
- Ordered asynchronous output, safe buffer/resource retention, and distinct
  meanings for event acceptance, native completion and peer delivery.
- The socket, pipe, TLS, file and resolver services needed for the supported
  protocols, including shutdown and worker/interpreter lifecycle control.

Identify the smallest supported base primitive set that provides these
capabilities. Test it with gateway-shaped workloads without building xPAGI
or making PAGI-specific behavior part of the general task scheduler. The
supported result-producer API and the ownership examples below supply the
minimum coordination facilities. Library authors do not need private
scheduler state to implement these policies.

Encoding, JSON and TLS support already have bundled implementations.
Protocol::WebSocket and Net::HTTP2::nghttp2 remain optional CPAN dependencies.
This work does not bundle WebSocket or HTTP/2 implementations. Neither
protocol requires a new interpreter facility. URI handling and other
protocol helpers can also be supplied by the gateway's dependencies.

The main Linux build passes the installed-base smoke test with only its
installed private and architecture library directories in `@INC`.
`Porting/async-installed-smoke.pl` exercises result production, cancellation,
abandonment, pipes, disk, local name resolution and verified TLS, then checks
the origins of all loaded Perl modules. The test uses bundled certificate
fixtures as application data, not source-tree modules. It does not replace
the configuration matrix or a fresh distribution build.

Run it with the installed interpreter, clearing `PERL5OPT`, `PERL5LIB` and
`PERLLIB`. Supply its private and architecture library directories as the
first arguments, followed by the bundled SSL certificate directory and a
writable scratch directory. Use those same library directories with `-I`
for modules loaded during interpreter startup.

Separately exercise optional protocol adapters
with their declared dependencies. Do not advertise those protocols as
available from base unless we later decide to bundle their implementations.

The minimum ownership, event and cleanup facilities needed for this baseline
are required enabling work, not an unspecified later enhancement. A complete
public structured-concurrency framework can follow independently. Gateway
authors retain control of their application interface and protocol policy.

### Primitive semantics and acceptance examples

Make the minimum library-facing facilities a separate, reviewable part of
the implementation. Exercise the existing private operations before choosing
supported interfaces. Keep native backend registration private. Establish
these semantics alongside Gate A, then validate them with real I/O during
Gate D before declaring the capability target complete.

- [x] Provide a supported way to create an awaitable result and settle it
  exactly once, including failure, cancellation and producer abandonment.
- [x] Give a library a way to own child work for one application lifetime,
  observe its end, and await cleanup before forced termination. Cleanup
  must work after peer disconnect and when the application throws.
- [x] Specify races and timeouts, including what happens to losing waiters
  and the resources they were waiting for. Cancelling a queue waiter must
  leave its event available to the next receiver.
- [x] Demonstrate bounded queues, independent end notification and ordered
  output. Distinguish accepting an event from finishing with its buffers
  and from delivery to the peer.
- [x] Test multiple logical request lifetimes sharing a connection. Ending
  one request must not cancel another request or close their transport.
- [x] Exercise slow consumers, disconnect during send, cancellation during
  receive and application failure with child work still active. Verify
  resource bounds and cleanup using real transports as well as fake events.

These tests model gateway needs without implementing an HTTP server or
making PAGI's application contract part of the scheduler. A complete public
task-group framework and a general stream library are not prerequisites if
smaller supported facilities satisfy these cases.

These component checks are demonstrated on the tested Linux build matrix.
They do not claim a gateway implementation, a PAGI conformance run, or
completion of the native lifetime and portability gates below.

`XPerl::Task->deferred` supplies a result and a separate resolver. The
producer can complete or reject the result once. Losing its last resolver
fails a pending result with a structured abandonment diagnostic. A spent
resolver releases its task. Cancelling an observer leaves the shared
result and its other observers alone. The focused tests in
`t/op/async_deferred.t` cover ownership, cancellation, notification without
consuming a queue item, and settlement before or after a scheduler run.

`t/op/async_coordination.t` uses public facilities over a real TCP
connection. Independent request results share a reader. One request fails
and awaits its child cleanup while another continues on the same transport.
Separate end observers see cleanup finish. The test then exercises a caller
half-close, reverse traffic and final EOF. This establishes those component
semantics, not a complete application-lifetime or task-group API. The child
is deliberately suspended when its request fails. A pipe-disconnect case
also awaits child cleanup before publishing the request's end. Both preserve
the original exception envelope across that asynchronous cleanup.

`t/op/async_queues.t` demonstrates bounded admission and ordered output using
only the public task and I/O facilities. It fills a pipe before starting a
connection writer, then holds its reader back. Cancelling a queued send
discards it when dequeued. Cancelling a producer waiting for space prevents
admission. Cancelling an active sender revokes its receipt while the
connection-owned writer finishes its buffer before starting a successor.
The peer receives the surviving buffers in order, including the original
contents of an admitted buffer changed later by its caller. A small final
write completes before the peer consumes it, distinguishing completion from
receipt. The bound covers admitted queue entries, with a separate active
write. Waiting producers retain their own input. This is an example policy,
not a new public queue API or a fairness guarantee for competing producers.
The receive case parks sibling receivers on one empty queue and cancels one
after notification. Its sibling claims the item exactly once.

`t/op/async_races.t` demonstrates an explicit ownership policy. The first
observer to publish wins. The race owns its observer tasks and any timer
listed as private work. It cancels those on return or when the calling task
unwinds. Borrowed sources and their other observers remain active. An input
failure retains its canonical exception. Already-available inputs follow
the current FIFO driver's registration order, not an ordering of physical
events. An escalation case starts child cleanup, lets its grace deadline
expire, and explicitly cancels the unfinished child. End notification follows
that scope unwind. The original application failure is propagated unchanged.
This is a fixture, not a new public race API.

The TLS observer case in `t/op/async_tls.t` starts a connection-owned read
before cancelling one of its logical observers. Its sibling receives the
plaintext, a later read succeeds, and both peers shut down normally. This
differs deliberately from cancelling the active TLS I/O task itself, which
closes its transport. Existing `t/op/async_uv_public.t` coverage closes a
peer during a blocked write and checks the resulting error and partial
progress.

### Documentation revision

- [x] Revise `perlasync` and `perlasynctut` using the
  [editorial brief](async-docs-editorial-brief.md). The reference establishes
  the programming model and whole-stack suspension; the tutorial progresses
  from timers to a complete TCP example and explains common mistakes.
  Source-checked semantics, standalone examples and their suggested variants,
  pedantic POD checks, links and rendered text pass review. The rewrite at
  `2a7a59f2d5` changes no implementation or public APIs. Main integration
  logs and rendered copies are in `tmp/async-doc-main-validation/`.
  The final targeted editorial pass at `46095ff31e` clarifies conditional
  suspension, ownership and lazy generator consumption without restructuring
  the manuals. All standalone programs and scheduling variants, rendered POD,
  syntax and cross-references pass. Artifacts are in
  `tmp/astra-async-editorial/final-review/`. The initial documentation effort
  is complete; further work requires a concrete reader or technical problem.

### Public library completion

The public facilities below have documented APIs, examples and lifecycle
tests on their supported configurations. Their initial API review is complete.
This checklist is separate from the native platform, linking,
fairness and sustained-load gates below.

- [x] Result collection: `XPerl::Task->all` collects ordered values with
  early failure; `all_settled` returns original terminal tasks. Both borrow
  their inputs. Their API and driver-lifetime interaction are documented.
  `collect` provides the same value collection for lists and arrays, and
  preserves keys when collecting a hash of tasks. Its prototype accepts
  array/hash shorthand as well as explicit references.
- [x] Races: `XPerl::Task->race` supplies one observed terminal outcome
  without cancelling borrowed inputs. The API, winner claim and mixed
  collection dependency checks are documented and regression-tested.
- [x] Observer timeouts: `with_timeout` observes a private deadline without
  cancelling the borrowed source or another observer. Private operations
  retire on success, failure and cancellation, including interrupted cleanup.
- [x] Item-bounded channels: `XPerl::Task::Channel` supplies FIFO sends and
  receives, close/drain behavior and cancellation without consuming another
  receiver's message. Send publication and item admission happen together.
- [x] Byte-bounded channels: separate buffer and pending-send byte budgets,
  with pending-send count limits and reservations for undriven sends.
  Byte-budget channels snapshot byte strings and reject over-budget sends
  before retaining them. Admission, cancellation and abandonment release
  pending reservations.
- [x] Queued stream writers: `XPerl::Async::IO::QueuedWriter` serializes raw or TLS
  writes with byte and pending-producer limits. `enqueue` acknowledges
  admission; `finish` closes admission and observes actual transport
  completion. Cancellation owns the current I/O task and finish observers
  remain independent.
- [x] Nested task groups: `XPerl::Task::Group` owns its body, children and
  subgroups. Body completion closes admission; joining waits for all owned
  members. The first failure cancels siblings while preserving borrowed
  sources and unrelated work. Secondary cancellation cleanup failures are
  retained, and join observers can withdraw independently.
- [x] Cooperative cancellation requests: a source publishes a reason and
  read-only tokens support explicit checkpoints and independent observers.
  Workers choose cleanup and acknowledgement through their execution task.
- [x] Group cancellation policy: group tokens publish requests to owned
  members and nested groups. `shutdown` observes a grace period from its
  call, escalates to forced termination and joins owned unwind. Withdrawing
  one shutdown observer leaves the group and its cooperative request alive.
- [x] Asynchronous cleanup scopes: `XPerl::Task::CleanupScope` joins body
  work before running awaited handlers in reverse order. Optional per-handler
  deadlines terminate and join unfinished cleanup groups before proceeding.
  Body failures stay primary, secondary cleanup failures remain inspectable,
  and forced scope termination releases pending handlers and active ownership.
- [x] Framed stream helpers: `XPerl::Async::IO::BufferedReader` supplies exact-length,
  delimiter and four-byte network-order length-prefixed reads, retaining
  surplus input with buffer/frame limits. Operations are byte-oriented and
  preserve unfinished frame state across pending raw-read cancellation or
  timeout; TLS follows its connection-close policy.
- [x] Automatic generator adaptation: ordinary generator calls from tasks
  relay waits and `cede` without requiring `next_value`. Calls preserve
  scalar/list/void context, resume arguments, exclusive ownership,
  cancellation and native callback boundaries. Tied and overloaded callables
  resolve before entering the Perl relay.
- [x] Generator-aware async iteration: task-owned `for` loops over `iter`
  relay producer awaits and `cede` on the task's Perl stack. Preserve
  multi-variable binding order, partial-row padding, early loop control,
  cancellation and saved-adapter resumption. `map` and `grep` producer pulls
  keep their existing synchronous boundary.
- [x] Async subprocesses: `XPerl::Async::IO::Process->capture` owns lazy native
  spawn, concurrent input/output, bounded capture and exit observation on
  Linux native-backend builds. Cancellation closes streams and kills the
  direct child; the native service retains reaping and callback ownership.
  The libuv spawn handshake runs on the driver thread. Descendant process
  groups and interactive streams are outside this capture interface.
- [x] Async UDP: `XPerl::Async::IO::UDP` preserves datagram boundaries, including
  empty messages, with bounded receives and whole-message sends. Operations
  borrow byte-oriented sockets, use absolute deadlines and release readiness
  claims on cancellation; oversized receives consume and reject the message.
- [x] Async directory enumeration: `XPerl::Async::IO::Disk->read_dir` uses the
  native worker, limits entries and filename bytes, and closes its directory
  before publication. Oversized listings fail without partial results.
  Deadlines, cancellation and abandoned completions share disk ownership.
- [x] Initial public API stabilization: the documented experimental contracts
  have been reviewed against the implementation, composed application-shaped
  workloads and the declared build/platform matrix. The review covers lazy
  invocation, conditional suspension, dependency versus ownership,
  cancellation and timeout distinctions, exception precedence, generator
  contexts and byte/progress contracts. Installed compositions cover owned
  channel operations and awaited queued-output cleanup into buffered input.
  This establishes the initial experimental API baseline. It does not
  promise release compatibility or close the production gates below.

`await LIST` remains deferred. Collection helpers do not require that
language change. Optional protocol libraries and external-loop adapters
are separate decisions, not substitutes for these base capabilities.

After the current checklist is finished, investigate DBI/DBD integration,
including PostgreSQL, MySQL and related drivers. Review prior art in Perl
async DBI adapters and driver-native integrations, covering readiness,
pooling, transactions, cancellation and blocking-driver workers. This
follow-up was requested on 2026-12-01. The initial investigation and local
driver probes are recorded in [Database driver integration](async-database-drivers.md).
They do not add a database service to the current implementation or its
validation checkpoint.

### Implementation order

Correctness fixes take precedence over new capabilities. Among additions,
prefer work that reuses existing machinery and unlocks other applications.
Effort is a secondary consideration, not a reason to postpone a foundation
which later features need. These checkboxes are a capability inventory,
rather than a strict serial schedule.

Races, observer timeouts and channels are integrated. Channel item acceptance
and task publication share the native publication transaction, including
durable enrollment, close and cancellation notifications. Byte limits and
pending-send reservations extend that channel foundation. Queued stream
writers need explicit completion and failure semantics on top of it.

Task groups and group cancellation/cleanup policies follow those coordination
primitives. The [task-group design sketch](async-task-groups-proposal.md)
records proposed ownership rules and the admission primitive to review;
its API names are examples. Framing, generator integration and additional I/O services then
consume the foundation. Platform, sanitizer and sustained-load validation
continue alongside implementation. Independent work may proceed in parallel
when it does not duplicate changes to shared scheduler or ownership code.

## What the review changes

The proposed ten-phase plan is the basis for this work. We retain its scope
and working principles, with these changes to the execution order:

1. Review the private contract and native lifetimes together. Do not freeze
   the current run-owned facade as a native resource lifetime.
2. Prove a small real libuv network path, including teardown and observable
   byte semantics alongside vendoring and normal build integration.
3. Bring handle adoption, Windows behavior, queued-write SIGPIPE and worker
   publication into that early proof. They are design inputs, not final
   portability cleanup.
4. Apply adversarial tests and collect performance baselines at each stage.
   They are not work deferred until the implementation is nearly complete.
5. Keep TLS optimization independent and conditional on a measured benefit.
6. State the cooperative fairness boundary. The scheduler cannot prevent a
   CPU-only Perl activation from monopolizing its thread without additional
   suspension points or preemption, which this plan does not introduce.

## Starting point

The committed baseline is `d55dd9b79f`. It contains the shared execution
machinery, tasks and driver, socket/pipe operations, native disk and DNS
services, and optimized duplex TLS. No new suspension mechanism is needed.

The backend separation and deterministic tests are committed in
`7cbd64b546`. The [native backend](libuv-backend.md) exercises
libuv 1.53.0 against real TCP, pipes and the existing worker service. It has
Linux runtime and sanitizer results. Libuv is bundled and built as the
normal `XPerl::Async::IO::UV` extension on supported Linux configurations. The
public I/O adapter uses its readiness service on supported Linux builds,
including disk/DNS notifications. Raw byte consumption stays in Perl tasks;
TLS can use native stream input and output. Windows integration remains
unfinished. Poll supplies the fallback for unsupported configurations,
inherited post-fork services and unsafe Perl signal mode.
The separate TLS XS optimization has not been built or measured.

## Ownership rules to establish first

| Owner | Lifetime and responsibility |
| --- | --- |
| Interpreter | Owns its native service association, submission authority and route back into Perl |
| Native service | Owns the loop, native handles, request registry, event queue and resource charges |
| Native owner thread | Holds a cleanup reference until thread exit or final interpreter teardown claims the service |
| Scheduler run | Owns logical registrations and runnable tasks for one run generation |
| Task | Owns one logical result, dependencies and its Perl execution if it has one |
| Native request | Owns its submitted work and buffers until physical completion and retirement |
| Connection/provider | Owns stream ordering, buffered input, direction admission and handle-close policy |

Prefer a lazily initialized, interpreter-owned native service and a run-owned
facade. A run ending invalidates logical delivery for that generation. It
does not destroy a live native loop or authorize freeing request storage.
Native identities must remain distinct across runs and interpreter lifetimes.
Use a service identity plus generation/request identity, or an equally safe
scheme, with explicit counter-wrap handling.

Interpreter destruction can run on a joining or detaching thread after the
host has stopped executing that interpreter. On the pinned Linux backend,
final destruction and owner-thread exit claim and unlink a service under
the same lock. Only the successful claimant drains its native close callbacks.
The interpreter and cleanup references keep the service alive until both
have finished. A small thread-owned record survives while its thread or any
of its services still needs it. This avoids retaining a whole loop until an
otherwise idle creator exits. Live loop operations retain their thread
affinity. Equivalent Windows ownership remains unvalidated.

Separate successful delivery, logical cancellation and physical retirement.
The private backend draft uses `release(token, reason)` to distinguish
delivery from abandonment and submission rejection. Releasing a delivered
result must not become a call to `uv_cancel`.

A readiness notification consumes a one-shot logical registration. A native
watcher may remain installed internally to serve other registrations.
Successful or failed native completion consumes logical delivery without
trying to cancel completed work. Timeout, explicit cancellation and run
teardown remove logical interest first, then request best-effort native
cancellation where supported.
Synchronous submission rejection cleans up its partial initialization.
Accepted work retains its buffers, executable code and resource charges until
the required completion or close callback has run.

Cancelled native work and undelivered results remain charged against bounds.
A settled task cannot be resolved again. Late events cannot resolve another
run's task or retroactively change a published result. Preserve the existing
error precedence when logical cleanup fails. Native retirement errors after
settlement need a separate reporting policy rather than mutation of an old
task result.

## Gate A: Contract, semantics and deterministic tests

Finish the private backend change as an independently reviewable commit.
Use the ownership model above to review its contract before treating its
method names or event representation as fixed.

- [x] Specify readiness registration, operation submission, event batches,
  logical disarm, best-effort cancellation and physical retirement.
- [x] Keep readiness and completion capabilities independently optional.
- [x] Specify one-shot logical delivery, immediate completion during submit,
  synchronous rejection, partial initialization failure and duplicate events.
- [x] Publish immediate results to the queue rather than invoking continuations
  inline. Process collected events only after the native backend returns.
- [x] Preserve unrelated events collected by a zero-time readiness probe.
- [x] Specify error translation and exception identity outside native callbacks.
- [x] Specify native service progress independently of live logical watchers.
  A later timer-only run must be able to retire work from an earlier run.
- [x] Inject a scheduler clock and the waiting mechanism in tests. A fake
  backend alone cannot simulate the scheduler's timer-only `_sleep` path.
  Test timers without real sleeps or libuv. `Time::HiRes::sleep` is now the
  fallback implementation of that path.
- [x] Validate readiness-only, completion-only and mixed fake producers,
  registration/retirement errors, stale/duplicate events and cleanup failures.
- [x] Run the existing async suite and threaded/unthreaded, ordinary/RC/debug
  and sanitizer matrix. Update docs and commit the seam independently.

The contract is documented in [event-backends.md](event-backends.md) and
exercised by `t/op/async_backend.t`. These checks establish the scheduler
boundary. The native provider has separate lifetime and platform obligations.

Queued observations are not terminal results. On 2026-11-30 we deliberately
replace whole-batch settlement with ordinary delivery slices. The driver
checks timers before each slice, allowing cancellation or expiry between
slices to win over a queued observation. A physically earlier completion
does not freeze its deadline. Explicit zero-time probes drain outstanding
observations and collect a fresh snapshot synchronously. See
[event-backends.md](event-backends.md) for the current contract.

Do not make zero-time stream operations accidental exceptions to this rule.
The current stream API permits an immediate attempt without waiting. Queued
native requests already have a pre-submission expiry check. Specify the
immediate-attempt policy separately and test each supported transport.

**Pass condition:** task and scheduling semantics are independent of Poll
and readiness, with explicit interfaces for native ownership. Fake backends
prove scheduler behavior, not native resource safety.

## Gate B: A small real libuv proof

The [first POSIX results](libuv-backend.md) cover byte preservation,
successor writes, retirement during a later timer-only run, worker
notification, repeated interpreters and forced detach cleanup in both
release orders. Exact raw-write timeout progress is demonstrated on Linux
TCP and pipes, both through public readiness I/O and the private completion
proof. Production completion-transport compatibility, Windows execution and
the remaining lifetime and dispatch cases below keep this gate open.

The [timeout-progress proof](libuv-write-progress.md) now demonstrates
exact counts before publication on the tested POSIX paths. It requires
withdrawing the whole observed due batch before pumping the shared loop.
Windows compatibility and a production failure policy remain open.

Develop the native backend in its normal extension and library locations,
against the pinned bundled release. Extend build and runtime coverage as
transport integration proceeds. Do not substitute source review for Windows
execution evidence.

The first slice should include an actual stream read/write path, cancellation,
an existing native-worker notification, repeated runs, and interpreter teardown.
It must use libuv stream operations where appropriate, not implement every
operation with `uv_poll_t`.

### Service and loop lifetime

- [x] Give the native service an explicitly owned loop and OS-thread affinity.
  Do not use the global default loop as interpreter state.
- [x] Define quiescence between runs. Interpreter ownership alone does not
  imply background progress when no run is active.
- [x] Prove request retirement on a later run even when that run has no new
  I/O registrations. Do not condition native pumping solely on live tasks.
- [x] Keep the Linux disk/DNS bridge safe through shutdown. Workers publish
  under their pool mutex and signal a pool-owned pipe. Libuv watches a
  duplicate. Workers retain neither a libuv handle nor a Perl queue pointer.
- [ ] Establish a separate shutdown handshake if a future bridge replaces
  those pipes with `uv_async_t` or another shared notification object.
- [x] At Linux interpreter destruction stop submissions and give final native
  cleanup to exactly one thread. Close handles and drain request/close
  callbacks before releasing loop memory. Exercise both teardown orders and
  foreign destruction while the creator keeps another interpreter alive.
- [x] Destroy an interpreter and its loop while its disk worker is blocked,
  then let the worker finish after interpreter destruction.
- [x] Create and exercise a new interpreter before releasing the blocked
  filesystem worker. Use the controlled native read barrier, with a libuv
  watch on its notification pipe, to avoid relying on storage latency.
- [x] Destroy an interpreter with a DNS call still holding a real resolver
  answer. Create and use its replacement before releasing the old call,
  then verify native retirement and another replacement-interpreter lookup
  (`ext/XPerl-Async-IO-Worker/t/worker_teardown.t`).
- [x] Avoid the Linux first-loop abort under descriptor exhaustion. A local
  vendor patch replaces the process-wide signal lock pipe with a
  descriptor-free lock. Per-loop allocation can return `UV_EMFILE` and unwind
  its partial setup. Exercise retry, contended signal registration and fork
  lock ordering (`ext/XPerl-Async-IO-UV/t/loop_init.t`).
- [x] Keep blocked work in its native-only ownership domain. Interpreter
  destruction detaches the pools without joining a filesystem/resolver call.
  Workers retire their resources after the active syscall returns.
- [x] Retain executable code as well as allocations while detached native work
  can run on the Linux dynamic build. The extension remains loaded for its
  native thread-exit callbacks. Other platform/linking cases remain in Gate C.
- [x] Demonstrate final Linux cleanup with a pending read, blocked write and
  readiness watch, without waiting for the peer to consume output. This is
  exclusive final teardown, not migration of a live loop to a reaper thread.

Linux evidence is in `t/op/async_uv.t`, `t/op/async_disk.t` and
`ext/XPerl-Async-IO-UV/t/reinit.t`. The worker teardown test passes on the Linux
unthreaded ordinary-stack, threaded/unthreaded RC/debug and
threaded/unthreaded ASan builds against `313c7210b3`, with unsuppressed leak
checking. It controls when
a real resolver answer returns, so completion can occur after interpreter
destruction without relying on DNS server latency. The separate blocked
resolver test in `t/op/async_dns.t` covers timeout and queue independence.

Loop shutdown is a proof obligation, not an unbounded retry loop. Returning on
`UV_EBUSY`, dropping callback references or calling `uv_stop` is insufficient.
Handles close asynchronously and requests must finish before loop release.
See the [loop API](https://docs.libuv.org/en/v1.x/loop.html) and
[handle lifetime rules](https://docs.libuv.org/en/v1.x/handle.html).

### Observable stream behavior

- [x] Establish Linux raw-handle borrowing and explicit duplicate ownership
  in the private completion proof. Exercise socket aliases, last-subscription
  close, EOF, descriptor reuse and public accept.
- [x] Exercise an accepted public handle in a later run, including a parked
  read and peer EOF after explicit close.
- [x] Give private stream wrappers automatic ownership. Pending operations
  retain them before submission and through settlement. Final release
  schedules close without pumping or recreating a service. Exercise weak
  references, abandonment, interrupted adoption and service replacement.
  The public ownership and read-publication contracts remain open below.
- [x] Exercise Linux public TCP, Unix-domain stream sockets and pipes. The
  native completion path accepts connected TCP and Unix-domain stream
  sockets and FIFOs.
- [x] Exercise Unix-domain completion adoption for socketpairs and accepted
  pathname sockets, duplicate ownership, cross-run suffixes, duplex I/O and
  peer half-close. Compare exact write-timeout progress against the peer's
  received prefix through EOF under backpressure. Inject adoption failures
  and retry after reentrant descriptor reuse.
- [ ] Establish Windows socket, CRT descriptor and pipe-handle behavior.
- [x] Exercise Linux backpressure, duplex traffic, partial `write_all`
  progress, timeout, cancellation and immediate direction reuse.
- [x] Exercise successful short public `write` calls on Linux TCP and pipes.
  Compare the reported count with the exact prefix received by the peer.
- [x] In the Linux completion proof, keep cancelled output charged until its
  callback, hold a successor behind it, and expire queued successors without
  submitting more bytes. Bound native streams, requests and copied output.
  Those proof limits do not bound public caller payloads.
- [x] Retain native input after a logical timeout, including prefix/suffix
  reads in later runs. Public cancellation after notification leaves raw
  bytes available to `sysread`.
- [x] Compare Linux TCP/pipe write progress with bytes observed through peer
  EOF, including exact counts before publication and unknown versus zero.
- [ ] Establish that progress contract and failure policy for production
  completion transports on the remaining platforms.
- [x] Exercise nonempty public zero-time reads/writes when immediately ready
  and when blocked on Linux TCP and pipes.
- [ ] Complete Windows zero-time validation.
- [x] Protect Linux native queued-write submission and write-capable pumps
  with the thread-local SIGPIPE guard. End the guard before idle waiting.
  Public sockets retain `MSG_NOSIGNAL`. The documented pipe-guard limitation
  remains: it can consume a new thread-directed signal during the syscall.
- [ ] Establish equivalent signal and write behavior on the remaining
  supported platforms before adopting a production completion path.

The stream evidence is in `t/op/async_io.t`, `t/op/async_io_edges.t`, `t/op/async_uv.t`,
`t/op/async_uv_public.t` and `t/op/async_uv_progress.t`. The progress proof's
fatal preparation policy remains private.

The upstream v1.53.0 release adds write cancellation and a callback-time
progress query. Those do not establish exact progress at an earlier logical
timeout. Its Windows named-pipe immediate-write path returns `UV_EAGAIN`.
These are concrete compatibility questions for the proof, not a reason to
assume all completion providers can reproduce a syscall-based adapter.
[Release](https://github.com/libuv/libuv/releases/tag/v1.53.0),
[Windows implementation](https://github.com/libuv/libuv/blob/v1.53.0/src/win/stream.c#L186-L208).

The pinned Unix implementation can issue `write`/`writev` while processing
queued work. A guard around submission alone is therefore not a sufficient
SIGPIPE design. [Unix implementation](https://github.com/libuv/libuv/blob/v1.53.0/src/unix/stream.c#L620-L625).

### Event processing and first measurements

- [x] Keep callbacks C-only, publishing fixed-size readiness records without
  constructing Perl exceptions or resuming continuations. Private completion
  buffers have explicit bounds. Public subscription count and the complete
  observed batch have no fixed cap.
- [x] Retain readiness snapshots until delivery or cancellation. Recheck
  deadlines between slices and preserve unrelated synchronous probe results.
- [x] Bound per-socket callback work independently of subscriber count.
  Group pending subscriptions by readiness mask, freeze each observation,
  and expand the whole observed batch at snapshot time. Cover late
  admission, cancellation, mixed masks, allocation failure and rearm errors.
  See the [callback measurements](libuv-backend.md#readiness-callback-groups).
- [x] Limit ordinary delivery to 64 examined rows per turn, including stale
  and duplicate rows. Keep one finite snapshot until it drains, and treat
  queued rows as work even when all their tokens have retired.
- [ ] Bound remaining native pumping, snapshot construction, timer expiry,
  waiter fanout and byte processing. Explicit synchronous probes drain their
  observations outside the ordinary-turn row limit.
- [x] Bound each public raw read/write syscall to 64 KiB. Large read requests
  no longer reserve their entire requested size before discovering a short
  result or would-block condition. Preserve exact prefixes and unread
  suffixes, zero-time behavior and EOF.
- [x] Let other tasks run after a burst of raw-write attempts even while
  the peer stays writable. Count interrupted attempts, retain the writer
  claim, and check the original deadline before and after suspension.
  Explicit zero-time probes preserve immediate-progress behavior. See
  [cooperative raw writes](libuv-backend.md#cooperative-raw-writes) for
  the measured fairness/throughput trade-off and focused matrix results.
- [x] Pump native events on runnable turns without a queued snapshot. Measure a finite dense burst
  with a timer and yielding sibling, and batch defensive handle scans across
  bounded intervals, including a sole yielding task.
- [x] Separate native loop, event construction, backend and poll settlement
  costs in repeated-input workloads. Compare instrumented and ordinary
  runs and report observed notifications alongside verified bytes. See
  [dispatch-stage measurements](libuv-backend.md#dispatch-stage-measurements).
- [x] Observe progress during multi-second repeated input alongside timers
  and a runnable task. Record per-window readiness separately from verified
  reads, measure `uv_run` directly, and compare instrumented and control
  orders. See [progress during repeated input](libuv-backend.md#progress-during-repeated-input).
- [ ] Extend sustained-load validation beyond the measured pipe workloads
  and establish a total dispatch bound. Observed maxima are not guarantees.
- [x] Pair ticker timer settlement and continuation measurements, including
  settlement outside polling. At 2,000 pipes the median settlement is about
  26–27 microseconds late, while dispatch adds about 44–45 ms. The measured
  backlog directs the next investigation toward runnable admission/fanout.
  Record paired control orders and the measurement limits in the
  [timer report](libuv-backend.md#timer-settlement-and-continuation).
- [x] Evaluate I/O delivery throttling against runnable backlog with stale-row
  and deadline regressions and paired instrumented/control workloads.
  Reject the tested policy: it moves some timer delay into I/O admission,
  slows the 2,000-pipe drain about 11–13%, and does not prevent a sustained
  runnable backlog. Production scheduling is unchanged. See
  [the rejected experiment](libuv-backend.md#rejected-io-admission-throttle).
- [x] Record single-connection throughput, sparse registration/wake/retirement,
  finite dense bursts and native record/index storage estimates. The storage
  estimates exclude Perl objects, allocator overhead and kernel state.
- [x] Measure idle TCP process CPU, RSS, PSS, private resident memory and
  descriptor use through 10,000 connections on the main Linux build. Use
  fresh measured interpreters, separate peers, a zero-connection control
  and different idle durations. See [idle TCP process measurements](libuv-backend.md#idle-tcp-process-measurements).
- [x] Profile idle timer wakes and reduce ordinary handle-validation cost
  without changing scan frequency or descriptor-replacement detection.
  A guarded native check avoids building unused stat results. Callback
  handles retain Perl validation. See [idle handle validation](libuv-backend.md#idle-handle-validation).
- [x] Observe repeated quiet TCP connection cycles in the same interpreter
  and native service. Compare paired early and late memory snapshots across
  independent workers, and require descriptor retirement after driver,
  peer and listener teardown. The main Linux build shows a private-memory
  plateau from cycles 10 through 20 at 10,000 connections. See
  [repeated TCP connection cycles](libuv-backend.md#repeated-tcp-connection-cycles).
- [ ] Establish longer and sustained mixed-load resource bounds and extend
  connection counts and configurations. Full handle and timer scans remain
  scaling costs.

**Pass condition:** the real provider demonstrates safe ownership, shutdown
and compatible byte semantics on the initial platform set. Any required
public contract change must be explicitly approved and the changed behavior
demonstrated before this gate passes. Discovering a mismatch is useful
experimental evidence, not a passing result. A failed gate leads to a
documented design adjustment, not a silent reduction in guarantees.

## Gate C: Production build and library policy

- [x] Select a supported, pinned libuv release and source revision. Check
  required APIs against that release rather than rolling documentation.
- [x] Document the bundled source, license/attribution and reproducible import
  procedure. `README.vendor` records the pinned-only library policy, local
  patches and upstream checks needed for an update.
- [x] Assign bundled libuv maintenance to XPerl core maintainers and the
  per-release upstream review to the release maintainer. `README.vendor`
  defines the review record, deferred-update rationale and update checks.
- [x] Hide vendored symbols in the Linux dynamic extension and check operation
  with a system libuv preloaded. The shared object has no dynamic libuv
  dependency. See [native build results](libuv-backend.md#results).
- [ ] Validate static linking and broader symbol coexistence with embedding
  hosts and other extensions. Keep process-global shutdown and allocator
  changes outside per-interpreter cleanup.
- [x] Integrate the Linux dynamic extension with the existing core build,
  without requiring CMake, a system libuv or network access.
- [x] Validate the main threaded ordinary-stack build, threaded/unthreaded
  RC/debug builds, and threaded/unthreaded sanitizer builds on Linux.
- [x] At `5d58626f65`, configure and build from only `MANIFEST` files on
  unthreaded ordinary-stack Linux, then pass the complete core harness.
  Pass the complete Git-checkout Porting suite separately, including checks
  unavailable in a distribution archive.
- [x] Install that fresh build and pass the installed-base smoke with only
  installed private and architecture libraries. Cover task results,
  cancellation, abandonment, pipes, disk, DNS and verified TLS, and verify
  loaded module origins.
- [ ] Complete repeatable fresh-distribution and installed-build validation
  across the declared release configuration matrix.
- [x] Repeat the fresh-distribution build, complete core harness and
  installed-only smoke on Linux with and without ithreads, using ordinary
  and RC/debug stacks. The clean snapshot is `19e84713c6`; platform-wide
  validation above remains open.
- [ ] Validate Windows toolchains, static linking and cross-compilation
  without executing target binaries.
- [x] Define unavailable-backend behavior. Unsupported configurations build
  a loadable stub and use Poll. The forced stub builds and loads on Linux.
  Poll also supplies the tested post-fork and unsafe-signal-mode fallback.
- [x] Validate fallback on actual unsupported-platform toolchains. macOS
  and MSVC Windows fallback builds pass the async/generator regressions.
  Keep Poll for these configurations and the tested post-fork fallback.
- [x] Establish CI for the Linux matrix and Windows/MSVC fallback, with
  macOS fallback coverage too. This validates the tested configurations;
  native Windows I/O and worker support remain separate open gates.
- [x] Add dedicated async CI for Linux ordinary, threaded, RC/debug and
  ASan/debug configurations, including installed-library smoke checks.
  Separate unsuppressed sanitizer tests from TLS's known DH-fixture
  retention. Add macOS and Windows unavailable-backend build/regression
  jobs. The fallback regressions pass; these jobs do not establish native
  Windows I/O support.
- [x] Keep CI independent of Perl5 reporting and repository-maintenance
  services. Remove inherited IRC, labeling and author-report jobs. The
  remaining workflows use read-only tokens and keep results in GitHub
  checks and logs. Repository webhooks are empty, and the default Actions
  token is read-only without pull-request approval permission.

The fresh Linux matrix completed on 2026-11-30 at `19e84713c6`, using
GCC 13.3 with `-O3`. Each source tree contained only `MANIFEST` files.
Ordinary and threaded builds, plus unthreaded and threaded RC/debug builds,
passed the complete core harness and installed-only smoke. The builds
produced no compiler warnings. Logs and per-step status files are under
`tmp/async-release-20261130/19e84713c6/`. Later raw-I/O bounds and YAML layout
changes have their own focused validation rather than another full matrix.

[Hosted CI at `3fdafc74fb`](https://github.com/demerphq/xperl/actions/runs/46396532785)
passed the Linux ordinary, threaded, RC/debug and ASan/debug jobs, including
threaded sanitizer coverage and installed smoke. The macOS unavailable-UV
fallback job passed. Windows reached the bundled YAML build, where the
nested layout caused XS linking before the Perl import library existed.
The follow-up combines the wrapper and native sources in one ordinary XS
distribution. The Windows retry must pass before closing that build gate.
The flat YAML distribution passes dynamic and clean static Linux builds,
YAML regression tests, and the complete Git-checkout Porting suite. Its
static round trip loads and dumps YAML without a YAML shared library.
Build output has no warnings. The import check compares unchanged files
with the pinned CPAN archive and checks for path collisions. Logs are under
`tmp/yaml-flat-20261130/`.

[Hosted CI at `e165f7c549`](https://github.com/demerphq/xperl/actions/runs/46407310724)
passed every Linux job and the macOS fallback job. Windows passed the YAML
and dispatch build stages, then rejected a generated `void` diagnostic
helper in its C++ embedding build. Its noreturn fallback expanded to
`return 0`. The follow-up generator emits the unreachable marker directly,
and the C++ header test now forces that fallback on the local compiler.
Hosted MSVC must pass before closing the Windows build gate.

The fallback fix passes the local forced-fallback C++ probe, diagnostic
tests and regeneration checks. The same probe fails against the old
generated helper at the invalid value-return. A subsequent rebuild is
warning-free, and the complete Porting suite passes on 2026-11-30 at
12:32:31 CET. Exception, language-pack and raw-write regressions also pass
on the rebuilt ordinary Linux interpreter. This is build, subsystem and
Porting validation after the user's full-core run, not another complete
core harness. Logs are under `tmp/async-write-fairness-20261130/noreturn-*`.

The next Windows run at `68929d5a08` passed the core and C++ build, then
stopped because Net::SSLeay could not locate the runner's OpenSSL SDK.
The MSVC jobs now set its explicit prefix. A separate hash-header fix
removes a core-only `MAX` dependency from an inline function seen by
ordinary extensions. Its public-header probe fails on the old source
and compiles cleanly after the correction, without exporting new macros.
These changes still need the hosted MSVC link and runtime checks.

Per-interpreter cleanup is not process-global libuv cleanup. See
[libuv global lifetime and allocator rules](https://docs.libuv.org/en/v1.x/misc.html).

**Pass condition:** reproducible, maintainable builds on the declared initial
platform set, with a tested ownership design from Gate B.

The clean checkpoint completed on 2026-11-29 at `5d58626f65`, using GCC 13.3
`-O3` without ithreads or RC-stack. It passed the complete core harness
(3,711 files, 1,548,798 tests). The same checkout's complete Porting run
passed before the distribution-only build. The installed smoke passed with
source, site and vendor module directories excluded. Build output contained
no compiler warnings. Workspace logs and the reproduction script are in
`tmp/async-release-20261129/5d58626f65/`.

## Gate D: Complete stream and worker integration

The Linux stream slice is integrated. Raw operations preserve caller-owned
handles and per-operation syscalls. TLS owns its upgraded transport and
selects native stream input and output when eligible. Its readiness fallback
uses the same public API. Native raw stream constructors remain private.

- [x] Exercise Linux TCP connect and accept on a caller-supplied listener,
  including I/O on accepted handles (`t/op/async_io.t`).
- [x] Exercise public pipe and Unix-domain stream I/O, direction claims,
  immutable write input, backpressure, timeout, cancellation and byte
  progress (`t/op/async_io.t`, `t/op/async_uv_public.t`).
- [x] Exercise EOF, explicit close, half-close and reverse traffic on Linux
  (`t/op/async_coordination.t`).
- [x] Bridge disk and DNS notifications into the native event service while
  preserving separate worker queues, request/byte limits, resolver behavior,
  queued expiry and native-only retirement (`t/op/async_disk.t`,
  `t/op/async_dns.t`, `t/op/async_uv.t`). Filesystem callers supply absolute
  paths; the service does not capture relative paths automatically.
- [x] Exercise client/server TLS, duplex traffic, client verification of the
  server certificate and hostname, authenticated shutdown and cancellation
  through the same event service
  (`t/op/async_tls.t`).
- [x] Report public syscall, resolver and poll-rearm failures through
  structured diagnostics. TLS wire failures preserve their cause and add
  per-operation plaintext progress (`t/op/async_io_diagnostics.t`,
  `t/op/async_uv_public.t`, `t/op/async_tls.t`).
- [x] Return typed errno for public native service and watch setup failures
  reported to XS, including descriptor duplication and `uv_poll_init`.
  Preserve the public write offset separately from the native cause. A failed
  first registration can be caught without triggering another initialization
  attempt in the pending-work check (`t/op/async_uv_errors.t`).
- [x] Define structured admission, terminal and deadline-preparation failures
  for the private completion constructors. This does not make the transport
  public. Invalid arguments and busy directions report known-zero failures.
  OS, libuv and capacity errors retain their typed context. Failed exact
  progress preparation aborts the run with unknown progress.
- [x] Retain terminal completion failures as canonical I/O diagnostics with
  signed libuv status, native name, operation and final progress. Scheduler
  expiry remains separate. Compare failed write progress with the prefix
  read by the peer, and reject incompatible older completion rows.
  Ordinary timed writes conservatively report unknown progress. The exact
  progress constructor requires final callback evidence.
- [x] Preserve failed withdrawal as a canonical libuv diagnostic with unknown
  write progress. Treat unavailable final callback evidence as a structured
  I/O failure with unknown progress. Abort deadline preparation and retain
  its original exception instead of publishing an exact-count timeout.
  Exercise native cancellation failure and physical retirement before reset.
- [x] Preserve completion-stream adoption errors as canonical I/O diagnostics.
  OS failures retain errno, native failures retain signed libuv status and
  name, and both report known zero transfer. Release failed native resources
  before delivering an exception, including when its handler resets the
  service. Resolve the live filehandle after Perl callbacks so descriptor
  reuse cannot redirect adoption. Reject tied handles before calling them.
- [x] Give completion-stream capacity rejections a diagnostic identifying the
  resource, limit, retained amount and requested amount. Include streams,
  outstanding requests and retained write storage. Reject before changing
  admission accounting or transferring bytes. Keep request and write-buffer
  allocation failures as typed `ENOMEM` errors with known zero progress.
  Exercise exact-fit admission, physical retirement, exception-hook reset
  and retry (`t/op/async_uv_limits.t`, native fault-injection fixture).
- [x] Establish TLS completion-stream ownership and error contracts before
  adoption. Select using the actual run backend, socket eligibility and
  native admission after callbacks. Fall back only for unavailable support
  or capacity, preserve genuine errors, and keep that choice for the
  connection. Check descriptor/device/inode before duplication. Exercise
  mixed transports, callback-driven capacity exhaustion, delayed retirement,
  narrow identity support, Poll and descriptor replacement at empty/full
  capacity. Raw borrowed-handle operations keep readiness semantics.
- [x] Exercise an internal TLS completion-output path through the public TLS
  operations. Retain one immutable output prefix until acknowledgment,
  decrypt peer traffic while the same native write is physically pending,
  and reuse the native owner in a later run. Cover cancellation, timeout,
  native write failure, descriptor replacement and throwing identification
  callbacks. The output-only backpressure benchmark shows a cost; the later
  input/output comparison is recorded with its precision limitations.
- [x] Exercise native TLS input through the same owner. Keep each result
  until BIO acceptance, retain publication which wins idle cancellation,
  and preserve EOF and genuine failures for a later run. Select input once
  per connection. Cover zero-time probes of pending and already-published
  reads, malformed results, interrupted handoff and Unix-domain TLS. Run the
  existing TLS suite through native, readiness and adaptive selection.
- [x] Add private native outgoing shutdown for TCP and Unix-domain streams.
  Drain admitted output, preserve input, distinguish withdrawal before
  native acceptance from logical cancellation afterward, and retain the
  callback outcome for repeated shutdown. Reject FIFO half-close before
  disabling writes. Exercise deferred successors, descriptor aliases,
  cancellation, expiry, close and native failure injection.
- [x] Make private native input acceptance and successful task publication
  atomic. Share the deferred-result publisher with native completion reads.
  Prepare storage and validate ownership before one nonthrowing commit.
  Exercise throwing signals before and after commitment, shared observers,
  cancellation during conversion and stale IDs across separate runs.
- [ ] Validate Windows network, pipe, disk and DNS support separately.
  Porting event notification alone does not port the POSIX workers.
- [x] Exercise a bounded mixed workload on Linux: bidirectional TCP and TLS,
  disk and DNS workers, timers, runnable tasks and repeated read cancellation.
  Repeat the workload in a later run (`t/op/async_mixed.t`).
- [ ] Validate sustained mixed network, disk, DNS and TLS workloads and
  resource bounds on the declared production platforms.
- [x] Repeat verified duplex TCP/TLS, disk, numeric DNS, cancellation,
  timers and yielding work in fresh Linux workers. Record per-service
  progress, timer lateness, paired process memory and post-retirement native
  and worker accounting. This finite workload returns native charges and
  descriptor counts to the warmed baseline; it is not a hard total-memory
  bound. See [mixed resources](libuv-backend.md#repeated-mixed-service-resources).
  The 2026-12-01 follow-up adds UDP, directory enumeration, subprocesses and
  explicit `cede`, and extends warm/measurement intervals. Retired work and
  descriptor accounting return to baseline, including after the longer
  memory-component probe. See the [resource follow-up](libuv-backend.md#udp-directory-and-subprocess-resource-follow-up).

On 2026-11-29, against the native fix in `cc62fcdcfd`, the stream edge and
mixed-workload regressions pass on the
unthreaded ordinary-stack build, threaded and unthreaded RC/debug builds,
and threaded and unthreaded ASan builds. The edge cases pass with Poll too.
Non-TLS sanitizer checks use unsuppressed leak detection. The mixed workload
uses the existing narrow OpenSSL DH-parameter suppression. These bounded
regressions establish integration coverage, not sustained-load fairness or
production resource limits.

The same checkpoint passes the complete async, generator and native-backend
suite on the unthreaded ordinary-stack build, followed by the complete
Porting suite. This is subsystem and Porting validation after `cc62fcdcfd`,
not a new full-core run.

Keep per-interpreter limits and fair admission even if a later proposal uses
libuv filesystem/resolver services. Evaluate that replacement separately.
Do not assume the shared native pool preserves independent-service isolation.
[Libuv thread pool](https://docs.libuv.org/en/v1.x/threadpool.html).

Evaluate libuv timers, cross-thread notification and subprocess facilities as
consumers of the boundary. Do not move ownership of XPerl deadlines, task
resolution or cleanup policy into libuv.

**Pass condition:** the existing stream and worker operations work together
on validated platforms with their documented semantics and resource bounds.

## Independent TLS track

Keep committed `d55dd9b79f` as the correctness and duplex performance baseline.
The older socket-backed implementation has fewer concurrency capabilities
and is a reference, not a fully equivalent throughput target.

The existing memory-BIO transport works and passes the Linux duplex
regressions. The following checklist tracks the proposed native codec helper.

- [x] Exercise the ciphertext input/output boundary with readiness and native
  completion transports. Keep native submission and nonblocking scheduler
  probes outside the SSL engine guard, and enter the BIO only while guarded.
  Retain received bytes until a complete handoff. Keep codec optimization
  separate from transport selection and task scheduling.
- [ ] Measure SSL/BIO/Perl calls, SV allocations, copied bytes, syscalls and
  suspensions per MiB, plus latency and memory in actual duplex workloads.
- [ ] Prototype bounded native SSL and encrypted-buffer processing. Keep
  socket scheduling and event delivery outside the codec.
- [ ] Establish a supported binding to the exact OpenSSL instance owning
  Net::SSLeay's session. Matching version strings do not prove compatibility.
- [ ] Preserve the engine-borrow/deferred-close guard and validate ownership
  after callback-capable operations. Preserve authenticated EOF and certificate
  and hostname verification.
- [ ] Own immutable retry bytes and valid storage through WANT states. An SV
  reference count alone does not pin a mutable PV address through COW or
  reallocation. Do not retain a raw PV pointer across a suspension.
- [ ] Capture errno and classify SSL failure on the originating thread before
  other OpenSSL operations. Keep exception identity and diagnostic context.
- [ ] Retain buffer caps, backpressure, deadlines, cancellation, partial
  progress and cooperative fairness. Bound work per native entry.
- [ ] Run callback-close, reentrancy, malformed-record, missing-owner, queued
  timeout and teardown tests on regular, threaded, RC/debug and ASan/LSan
  builds. Compare with the same interpreter and equivalent functionality.

**Pass condition:** retain a native helper only when its measured benefit
justifies its complexity without weakening the transport contract. The
production backend does not depend on proving this optimization worthwhile.

## Validation throughout the work

Each gate adds its relevant adversarial tests before moving on. Include
immediate and partial submission, duplicate/stale events, event ordering,
timeout/cancellation/completion races, descriptor reuse, completion after a
run and during a later run, repeated interpreters, cloned interpreters and
supported/rejected fork cases.

Exercise blocked workers at teardown, queued publication during close,
thousands of cancellations, slow peers, allocation failure, exhausted
budgets, throwing destructors and backend initialization/retirement/close
failures. Assert one terminal task result and one physical retirement. Inspect
bytes at the peer, not just task states. Distinguish live owned retention for
blocked work from an allocation with no remaining responsible owner.

Run targeted checks first, then the complete async regression suite and broad
checks at integration points. Cover threaded/unthreaded ordinary and RC/debug
builds, ASan/LSan, repeated interpreter creation/destruction, multiple
interpreters and the declared POSIX/Windows platforms. Native workers must
never touch destroyed interpreter data or unloaded code. Leak checks use full
interpreter destruction, and any dependency suppression must be independently
reproduced and narrowly scoped.

Fairness tests use activations that return control by awaiting, yielding or
finishing. CPU-only non-yielding Perl is explicitly outside any bounded
scheduler-latency guarantee. This plan does not add preemption.

## Performance and rollout gates

Record compiler/interpreter configuration, OS, library revisions, limits,
sample sizes and methodology. Compare equivalent operations and report
unsuccessful experiments. Keep comparable baselines from before the backend
change and from pre-async XPerl. Use the latter for ordinary synchronous
workloads, and `d55dd9b79f` for incremental backend/TLS comparisons.

Measure idle connection counts from hundreds toward 100,000 as OS limits
allow, sparse and dense activity, per-connection/request memory, idle CPU,
connect/accept rates, TCP/TLS throughput, small-message latency, timer jitter,
fairness and cancellation/cleanup complexity. Include disk/DNS/network load
and concurrent interpreters. Measure task creation/destruction, resolved
awaits, suspension at different call depths, active locals/captures and
suspended-task memory. Verify ordinary synchronous hot paths remain free of
async checks and assess measured execution costs.

Libuv is already the development default on supported Linux builds. Declare
production support only after the declared platforms pass the ownership,
functional, resource and performance gates. Document known gaps, native
callback rules, application cancellation/progress guarantees and upstream
maintenance ownership. Reassess Poll's remaining value at that point.

Do not set a throughput or connection-count promise from one machine or
declare completion from fake-backend tests. Production readiness means no
known lifecycle corruption, double result publication, use-after-free,
unowned native retention or starvation within the supported cooperative model.

## Correctness follow-ups

- [x] Refresh the current context pointer after scope cleanup. A `defer`
  block can relocate the context stack before its caller finishes leaving
  scope. The fix is committed at `30bf422496`, with regressions for return,
  unwinding, loop control, tail calls and eval exit.
- [x] Integrate the item-bounded channel implementation. Its producer/consumer
  example and async/generator integration pass on ordinary unthreaded Linux
  with GCC 13.3 and `-O3`, on 2026-11-30. The channel regression also passes
  on the threaded RC-stack/debug build with full destruction. Logs are
  `tmp/channel-main-integration-*` and `tmp/channel-main-rc-tests.*`.
  Byte limits and bounded waiting-writer retention remain separate work.
- [x] Add channel payload and producer budgets. On 2026-11-30, the ordinary
  unthreaded GCC 13.3 `-O3` build passes async/generator integration and
  diagnostic/regeneration checks with full destruction and empty stderr.
  Logs are `tmp/channel-limits-{build,tests}.*`.
- [x] Add queued raw/TLS output. On 2026-11-30, the ordinary unthreaded
  GCC 13.3 `-O3` build passes async/generator integration and focused Porting
  checks with full destruction and empty stderr. Actual TLS output, finish
  observers, stream reuse, transport failure, cancellation and interrupted
  task factories are covered. Logs are `tmp/queued-writer-final.*`.
- [x] Integrate framed input over raw and TLS streams. On 2026-11-30, the
  ordinary unthreaded GCC 13.3 `-O3` build passes async/generator integration
  and focused Porting checks, including diagnostic class and regeneration
  checks, with full destruction and empty stderr. Coverage includes partial
  frames, EOF, limits, retries, retained surplus and interrupted factories.
  Logs are `tmp/framed-reader-integration.*`.
- [x] Ensure raw rejected-task failures enter normal exception handling.
  A two-variable catch must receive the original value and a structured
  exception for both immediately rejected and later-rejected tasks. The
  completed fix covers previously warned envelopes, uncaught output and
  implicit forwarding without repeating hooks. Immediate and genuinely
  suspended delivery are tested separately.
- [x] Preserve failures during notification of a finished task's waiters.
  Catching the immediate exception in application code must not allow
  `run` to return success with those waiters stranded. A fault-injection
  regression covers cancellation and normal completion. The completed fix
  distinguishes an unfinished handoff from a physically queued observer.
  Interruptions remain recoverable when no observer loses its result, and
  terminal registrations are released. Independent review probes cover
  interrupted fetches, queue insertion, detached lists and cleanup.

  XBench fan-out probes compare the task module before the guards
  (`1d31b6778e`) with `e67857c13a` on the same ordinary Linux interpreter,
  using GCC 13.3 and `-O3`. Timing starts when a deferred source resolves
  and includes observer resumption and completion. Task creation is outside
  the measured interval. Two runs of each module used before/after/after/
  before process order on 2026-11-30:

  | Observers | Before, microseconds per observer | After, microseconds per observer |
  | --- | --- | --- |
  | 100 | 5.66–5.87 | 6.26–7.79 |
  | 1000 | 6.28–6.41 | 6.82–7.98 |

  These are ranges across runs, not confidence intervals. Some cases did
  not reach the requested 3% precision. The guards add measurable task
  settlement work; this does not measure ordinary subroutine or opcode
  execution. Raw samples and configuration are in
  `tmp/notification-bench-idle-*.json`; the probe is
  `tmp/notification-bench.pl`.
- [x] Preserve the second catch variable as a pad op. A pad number stored
  in a null op could be interpreted as a former opcode during cleanup.
  The fix at `4abc98edd3` passes ordinary and RC-stack debugging checks,
  including the original compile-only crash. Logs are
  `tmp/catch-pad-main-*` and `tmp/catch-pad-rc-*`.
- [x] Preserve both catch variables when deparsing. Review of the pad fix
  found that B::Deparse drops the second declaration, leaving captured
  references to it unbound when the output is compiled again. The fix at
  `61718e6d2d` passes executable round trips, including captured bindings.
- [x] Finish the Windows fallback regression run. Binary CRLF buffering
  is now accepted when translation is disabled. The scalar clone fix
  passes the declaration-time examples on Windows too. The
  `accept` error-preservation fix is confirmed by the Windows
  job in hosted run `46478846243`.
- [x] Replace the result-collection prototype's private observer generators
  with direct task subscriptions. Review found that observer failure could
  strand a collection or make `all_settled` report an unfinished input.
  Activation, cancellation, cycles and retained-input ownership are now
  covered by regression tests and independent review.

  The replacement is committed at `8d0ad5ea7f`.
  It provides `all` for ordered values and early failure, and `all_settled`
  for the original terminal input tasks. Inputs are borrowed. Native
  transitions publish activation, admit subscriptions and retire terminal
  collection state without an intervening Perl opcode. Review found and
  corrected interruption cases in enrollment and shutdown, plus a false
  dependency cycle after a failure was already observed. Astra's revised
  lifecycle review found no remaining blocker. On 2026-11-30 the ordinary
  unthreaded GCC 13.3 `-O3` build passes the async/generator suites and
  focused Porting checks. The threaded RC-stack/debug `-O2 -g` build passes
  the async/generator suites with `PERL_DESTRUCT_LEVEL=2`. Both test runs
  have empty stderr, and the changed code builds without warnings. Logs:
  `tmp/task-collection-broad.*` and `tmp/task-collection-rc-final-*`.
  POD checks pass for the API, reference and release notes. Hosted platform
  and sanitizer confirmation remain separate from these local results.

  XBench measured creation and driving over pre-resolved inputs on the
  ordinary build, after warmup, using its adaptive sampling and a 5%
  relative-precision target. Mean costs were 1.70, 1.67 and 1.72 microseconds
  per input for 100, 1,000 and 5,000 inputs respectively. Each case met its
  requested precision. This measures collection bookkeeping, not I/O or
  suspended-input throughput, and is not a comparison with another API.
  The original samples and configuration are preserved in
  [async-collections-bench.json](async-collections-bench.json), with the
  [XBench script](async-collections-bench.pl). These are the measurements
  from the initial collection implementation, before races and timeouts.

  Hosted run `46486250822` confirms all Linux configurations, including
  both sanitizer jobs, and Windows fallback. Its macOS job was cancelled
  before executing steps, so the workflow conclusion is failure despite
  successful completed jobs. macOS confirmation remains outstanding.

  Races are integrated at `fe8cf3da4e`. Astra's review and fault probes
  found and corrected reentrant winner replacement and false dependency
  cycles through nested collections. The candidate module passes the
  async/generator suites with ordinary main and the threaded RC-stack/debug
  interpreter (`PERL_DESTRUCT_LEVEL=2`), on 2026-11-30. Logs are
  `tmp/task-race-ordinary.*` and `tmp/task-race-rc.*`, with empty stderr.
  POD validation passes for the API, reference and release notes. The
  observer-timeout API is integrated at `9cd9cfdab9`. Hosted run
  `46499843459` confirms races on Windows and every Linux configuration,
  including both sanitizer jobs. Its macOS job was not acquired by a runner;
  GitHub's annotation identifies ARM64 capacity constraints. Hosted timeout
  confirmation and macOS execution remain outstanding.

  The timeout wrapper captures its deadline at construction and owns both
  private operations before enrollment. An owner-record finalizer revisits
  pending resources if a primary cleanup callback is interrupted before
  entry. Astra verified ordinary exit and destructive cancellation at those
  boundaries, with no private timer left active. The wrapper follows ordinary
  `await` failure propagation and cooperative expiry rather than measuring
  the source's physical completion timestamp. Its timeout diagnostic has an
  `Async::Timeout` class and a typed duration parameter.

  On 2026-11-30, the ordinary `-O3` build and threaded RC-stack/debug
  `-O2 -g` build pass async/generator regressions with
  `PERL_DESTRUCT_LEVEL=2`. The ordinary run includes manifest, module-version
  and regeneration checks. Test stderr is empty; both builds are warning
  free for these changes. Pedantic POD checks pass. Logs are
  `tmp/task-timeout-broad.*` and `tmp/task-timeout-rc-final.*`.

  Cooperative request sources and tokens are integrated at `bbd9dd0a63`.
  They reuse deferred publication, preserve producer authority and propagate
  abandonment or run cancellation through the token. Each wait view is owned
  by its caller. Review found and corrected a false-success return during
  driver failure and an example which retained losing wait views. The
  ordinary and threaded RC-stack/debug focused tests pass with empty stderr;
  Astra independently checked publication, clone policy and ownership.
  Logs are `tmp/cancellation-request-ordinary.*` and
  `tmp/cancellation-request-rc.*`. Group policies remain a separate milestone.

- [x] Fix the existing B::Deparse separator problem when a signature's
  generated argument check is followed by feature pragmas. A deparsed
  async-enabled ordinary sub with a signature can fail to compile. Keep
  this separate from the task-yield expression round-trip regression.
- [x] Replace internal zero-delay scheduling timers in raw I/O and TLS
  with `cede;`, preserving deadline, cancellation and fairness checks.

The public library additions above consume the existing execution and event
infrastructure. Embedding ownership constraints apply now even though a
convenient external event-loop API can come later.

Use small, independently testable commits. Do not replace working execution
or worker machinery merely to fit libuv. Keep the private boundary revisable
until it has been exercised by the real readiness and completion paths.
