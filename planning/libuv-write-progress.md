# Exact write progress at timeout

The current `XPerl::Async::IO` timeout error reports how many bytes were
successfully written. Code can use that count to identify the remaining
suffix. Explicit task cancellation has a different contract: it says only
that a prefix may have reached the peer. Replacing the transport must
preserve the timeout guarantee rather than silently turning its count into
a lower bound.

This experiment keeps the public transport unchanged. Its private
`timeout_write_task` constructs an ordinary `XPerl::Exception` with an async
I/O timeout diagnostic. It checks that a native adapter can determine the
count before publishing the timeout.

## Confirmed on the pinned POSIX implementation

Libuv 1.53.0 removes a queued Unix write when `uv_cancel` accepts its
cancellation, but its final count is available through
`uv_write_nwritten` only inside the write callback. The prototype copies
that count during the callback. It never reads it from an active request.

The progress tests exercise TCP sockets, Unix-domain streams and pipes
under backpressure.
Before the callback, the count is marked unknown. A single nonblocking pump
dispatched the cancellation callback in the tested cases. A write which
had already completed before its deadline won reported the full count.
A full pipe established a genuine zero-byte result.

The peer is an independent oracle: close every writer alias and read
through EOF, then compare both the length and the exact payload prefix.
Reading once to `EAGAIN` would not account for TCP bytes still in transit.
An unrelated read remains deliverable exactly once after a native-only
pump. No Perl task runs inside that pump.

The prototype keeps final evidence on live requests until preparation
finishes. A bounded diagnostic history permits inspection after retirement.
An evicted record is unavailable, never a fabricated zero.

These results do not establish a general one-pump or elapsed-time guarantee.
Windows uses asynchronous cancellation and has not been exercised here.
The upstream [request contract](https://docs.libuv.org/en/v1.x/request.html)
requires keeping request storage until its callback.

## Why individual timeout cleanup is insufficient

The loop serves many requests. Pumping it while cancelling one expired
write can advance another write which the scheduler has also observed to
be expired, but has not yet cancelled.

The two-pipe experiment makes the second writer writable during withdrawal
of the first. With a per-task pump, that sibling wrote another 65,536 bytes
after both deadlines had been observed. Deferring the pump until both
withdrawals prevented the extra write. This is a reason to prepare the
whole due batch, not a reason to weaken timeout semantics.

The driver now samples its clock once, collects the due registrations and
calls the optional private `prepare_expiry` hook before settling any of
them. The native proof performs these steps:

1. Withdraw every due native operation, including an unsubmitted successor.
2. If an exact count is still needed, perform one guarded nonblocking pump.
3. Validate all required counts, then construct final timeout exceptions.
4. Return the replacement map to the driver, which installs the full batch
   before publishing terminal results. Previously created exceptions retain
   their original diagnostic parameters.

Future-deadline operations remain eligible to progress. Nested driver I/O
pumping is rejected while preparation is incomplete. The Poll adapter needs
no preparation hook and keeps its existing behavior.

## Failure and publication

Failure to obtain a count is a preparation failure in this proof. It must
not become a timeout reporting zero. The error is recorded on the scheduler
before it is raised, because a readiness probe can run inside a user's
`eval`. Catching that exception cannot make the partly withdrawn run safe.
The run rejects further native admission, cleans up its registrations and
reports the original failure even if cleanup fails too.

Tests cover partial preparation, a caught probe failure, nested polling,
destructor cancellation of a sibling, and an unavailable count. The typed
timeout checks inspect the count before terminal publication and confirm
that it stays unchanged afterward. A request which expires before native
admission has a definite zero count.

The proof's unavailable-count failure is not a proposed public fallback.
Before production adoption, Windows must demonstrate compatible behavior or
we must retain a transport which provides the existing guarantee. Neither
an unbounded wait for cancellation nor a guessed progress value is an
acceptable silent replacement.

## Reproduce

Build the bundled extension as described in [libuv-backend.md](libuv-backend.md), then run:

```sh
./perl -Ilib t/op/async_uv_progress.t \
    /home/demerphq/git_tree/perldev/tmp/libuv-proof-20261128/progress.json
```

The optional second argument changes the repetition count for pending
writes. TAP and JSON results are kept in the workspace's
`tmp/libuv-proof-20261128/` directory. Sanitizer builds must instrument
libuv and XS, use full interpreter destruction and run outside tracing.
