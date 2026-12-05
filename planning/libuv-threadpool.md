# Disk, DNS and file I/O on the libuv thread pool

Decided 2026-12-05: move the native disk, DNS and async file work from
XPerl's own worker threads onto libuv's thread pool. The
[production plan](async-production-plan.md) kept the workers and said a
later proposal to use libuv's services must keep per-interpreter limits and
fair admission and be evaluated separately. This is that proposal.

## Why

Each interpreter now has one thread for Disk requests and async opens, one
for DNS, and one for every open async file. One slow call, such as a stat on
a hung NFS mount, holds up every request queued behind it on the same
thread. A thousand open async files mean a thousand threads. The worker is
POSIX only, so Windows would need a second implementation.

The libuv pool runs several jobs at once, is used by Node.js and Julia for
the same purpose, and runs on Windows. libuv is already bundled.

## Conditions

- Admission stays in XPerl. Each interpreter keeps its queue and byte limits
  and gets a cap on running jobs per class (disk, DNS, file), so one
  interpreter, or a burst of lookups, cannot fill the pool. libuv limits
  slow work to half the pool only for its own name lookups, not for
  filesystem requests or uv_queue_work.
- Destruction never waits for a syscall. libuv cannot cancel a job that has
  started, and uv_loop_close fails while one is outstanding. A job therefore
  owns its allocations and descriptors, and when it finishes after its
  service was abandoned it frees them itself. A loop with work still running
  is abandoned rather than closed.
- Jobs keep their current semantics: paths opened relative to the retained
  directory descriptor, copied buffers, the address limit for lookups, and
  cancellation that drops a queued job. Running them through uv_queue_work
  with the existing job functions keeps these, where uv_fs_* and
  uv_getaddrinfo would not.
- Async files need a new transport. Their bottom layer reports readiness on
  the worker's notification pipe, as the nonblocking PerlIO contract
  requires one descriptor. Without a thread per file, files need a shared
  completion descriptor and a per-file queue, or an extended contract.

## Open questions

- Pool size. libuv reads UV_THREADPOOL_SIZE once, at first use, for the
  whole process. Whether XPerl sets a default when the variable is unset.
- Platforms without the libuv backend. Today the backend builds only on
  Linux, and the worker runs on any POSIX system with threads. Keep the
  worker as the fallback there until the backend is wider, or drop async
  disk I/O on those systems.
- Fork. libuv reinitializes its pool in the child. The worker refuses use
  from another process by recording its owner PID, and the replacement needs
  the same check.

## Stages

1. Admission and abandonment over uv_queue_work, with Disk requests moved
   first.
2. DNS, with its own concurrency cap.
3. The async file transport.
4. Remove the worker threads where the backend exists; Windows follows the
   backend port.
