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

## Stage 1 findings

Checked against the bundled libuv 1.53.0 on 2026-12-06. The pool starts
lazily in the thread that submits the first job and reads UV_THREADPOOL_SIZE
then, defaulting to four threads with 8 MiB stacks. Its threads do not block
signals, so they inherit the mask of whichever thread started the pool. A
Perl signal handler must never run on one, so every submission blocks all
signals around uv_queue_work, as the worker does around pthread_create. Only
XPerl starts the pool, since UV.xs uses no other pool request.

In a forked child, reset_once makes the next submission start new threads
and forget the inherited queue. A job queued in the parent then stays active
on its loop, so the child must refuse an inherited service as it does today.
uv_cancel removes a job that has not started, and uv_loop_close returns
UV_EBUSY while any job is active.

libuv is linked statically into the UV extension. The Worker extension
cannot link a second copy, which would start a second pool, so it must reach
the UV copy through a function table or move its disk service into the UV
extension. The pure-Perl Poll backend never runs a libuv loop, but Disk
works under it today.

Yves accepted these recommendations on 2026-12-06:

1. Which loop owns the work. A private loop per interpreter, run with
   UV_RUN_NOWAIT when results are collected, keeps the notification pipe and
   the Poll backend working, and can be abandoned on its own. The driver
   loop saves one epoll and one eventfd per interpreter, but ties Disk to
   the libuv backend and makes its quiesce wait for running jobs.
   Recommended: a private loop.
2. How admission works. One job per pool submission, with a per-interpreter
   cap on submitted jobs and the rest held in the existing XPerl queue,
   keeps libuv FIFO order across interpreters. The queue then advances only
   when the interpreter collects results. Alternatively up to N runners per
   interpreter drain its queue on pool threads, which needs no interpreter
   thread but lets a busy interpreter hold its threads indefinitely.
   Recommended: one job per submission, refilled at collection and
   submission.
3. The cap and the pool size. A started job, including a cancelled one,
   holds a pool thread and should count until it finishes. With four
   threads, two interpreters with two hung calls each stop all pool work in
   the process, where today a hung call stops only its own interpreter.
   Recommended: a disk cap of half the pool, computed as libuv does, and no
   XPerl default for UV_THREADPOOL_SIZE in this stage, since setting it
   would leak into child processes.
4. Platforms without the libuv backend. Recommended: keep the worker thread
   there, sharing the job functions, until the backend is wider.

Stage 1 is implemented on xperl/libuv-threadpool. The UV extension publishes
the pool through a function table in PL_modglobal (xperl_uv_pool.h), and the
disk service uses it when the UV extension was loaded before the service
started; WorkerService loads it for Disk. Async opens share that service, so
they also start on the pool, while the files they open keep their threads
until stage 3.

Two findings changed the plan. libuv's automatic library destructor joins
every pool thread at process exit, so a hung syscall held the process open.
patches/03-pool-exit.patch adds an embedder opt-out,
UV_NO_LIBRARY_DESTRUCTOR, which our Unix build defines; the explicit
uv_library_shutdown() is unchanged. And the existing tests use a private
barrier operation to keep later jobs queued behind it. That barrier still
holds back its whole queue on the pool, and a new hold operation blocks one
pool thread without doing so.

## Stage 2

Lookups run on the pool through the same service code as Disk, with the
existing job function, so the address limit, deadlines and copied answers
are unchanged. Their share is a quarter of the pool, and at least one
thread, recorded 2026-12-15. With the default four threads that is the one
lookup at a time the resolver thread allowed, and together with the disk
share an interpreter still leaves part of the pool to the others. Each
service keeps its own private loop.

## Stages

1. Admission and abandonment over uv_queue_work, with Disk requests moved
   first.
2. DNS, with its own concurrency cap.
3. The async file transport.
4. Remove the worker threads where the backend exists; Windows follows the
   backend port.
