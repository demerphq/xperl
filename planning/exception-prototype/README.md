# Selecting and forwarding failures

Run this experiment from the root of a built XPerl checkout with the
private catalog relations and exception copy helper.

```sh
./perl -Ilib planning/exception-prototype/model.t
```

The experiment uses real exceptions and diagnostics. Only the group,
selectors and handler loop live here. Nothing in core loads the model.

## What the two handlers see

Suppose a batch contains two tasks, A and B. Each reports a timeout
followed by an independent failure. The first selector tests for a
timeout. An ordinary handler sees one object, the batch, and misses.
A group handler sees the matching projection, with one failure from A
and one from B. Each binding is the first matching diagnostic of its
failure. Following the corresponding path to its last element gives
the complete exception and its stack.

The next handler claims A's other failure. The result depends on what
the first handler did.

| First handler | Outgoing failure |
| --- | --- |
| Handled its portion | `batch(B(b2))` |
| Forwarded its portion | `batch(A(a1),B(b1,b2))` |
| Raised X | `(X,batch(B(b2)))` |

Forwarding combines positions in the original input. Matching by object
identity alone would lose the distinction between two tasks that share
an exception. Newly raised failures wait outside the selection loop.
The tests also cover the opposite identity rule inside a failure, where
one diagnostic can be both a payload and a root and binds only once.

## What a timeout establishes

A reporting boundary reached its deadline. The diagnostic can exist
before that happens. These are the paths through the core producers
at `15e2d47758`.

| Producer | When a timeout reaches a caller |
| --- | --- |
| `Task.pm` and `Task/Group.pm` | `with_timeout` and `shutdown` prepare a task timeout. The observer checks completion first, then the clock, then races a timer against the source. Shutdown can consume expiry, stop the group and await its result. |
| `Task.pm` scheduler | A request can expire before enrollment. Both the timer scan and `_timer_candidates` collect due tasks. After backend preparation the driver skips tasks that have already finished and publishes the remaining timeout records. |
| `Async/IO.pm`, buffered reads, UDP and TLS | The operation checks its clock between attempts or gives a prepared timeout to a readiness wait. A zero deadline can still allow an immediate probe. |
| `Async/IO/Process.pm` | Capture checks its deadline before starting. Waiting checks for an available child result first. A timed-out wait can leave the child running. |
| `Async/IO/WorkerService.pm` and `ext/XPerl-Async-IO-Worker/Worker.xs` | A request can expire in the scheduler. The native step also checks its clock before yielding or resuming and reports its own progress. |
| `Task/Backend/Libuv.pm` | Ordinary writes can have unknown progress. For exact progress, `prepare_expiry` withdraws requests and `_with_progress` replaces the template with the final count. Preparation errors can abort the run. |

Module paths in the table are relative to `lib/XPerl`. A timeout does
not tell a handler whether work stopped or whether retrying is safe.
Check progress before using a byte count. Invalid durations, missing
timeout arguments, invalid templates and cancellation fall outside
this selector.

## Limits

The model recognises the two proposed timeout classes directly.
The protected walk takes a test classifier until the proposed Panic
and Interrupt classes exist. Construction uses `has_errors` as a proxy
for an unwinding delivery. A detached fatalized warning retains
its fatal flag, so its new container passes that check even though the
warning no longer has a wrapper and supplies no ordinary candidate.
A public constructor needs a decision about such inputs. Keep delivery
state separate from the list of candidates. Group headings stand in for
shared metadata. There is no group stack capture or serialization.

The callback protocol uses undef for handled, the string `forward`
for neutral forwarding and an exception or group for new failures.
An exception thrown by a callback is caught as a new failure. Throwing
an existing exception still has today's rethrow semantics. The model
does not install syntax, change hooks or implement control transfers.
