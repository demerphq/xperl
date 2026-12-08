# Async task overhead

Where the per-operation cost of the async runtime stands, and what is
left. [TODO.md](TODO.md) item 1 points here.

## Measurements, 2026-12-08

Unthreaded `-O3` builds (`ccfg_nd_nt`), each case run inside one
`run()`, pinned to one CPU, median of four alternating passes of five
rounds of 20,000 operations. The benchmark is a short XPerl script kept
in the workspace as `tmp/async-overhead/bench.pl`; the baseline build
reproduces the 2026-12-03 figures recorded in TODO.md to within a few
percent, apart from `await` (8.2 µs against 11.5).

| operation | `dba1d5f860` (12-03) | `e137ec310c` (12-08) |
|---|---:|---:|
| await an async sub that returns at once | 8.2 µs | 3.8 µs |
| `delay(0)` | 5.7 µs | 3.0 µs |
| pipe read, data already waiting | 13.8 µs | 2.9 µs |
| pipe write, room in the buffer | 17.5 µs | 4.0 µs |
| one-byte round trip between two tasks | 175 µs | 35 µs |

The gains come from the series since 12-03 that moved task, scheduler and
I/O-state fields and the driver's calls into C, and from the call-overhead
work. Per read, the 12-03 build also made an `fstat` and four signal-mask
system calls that are gone.

Under load the figures for the current build spread widely (an unpinned
run on a busy machine gave 8 to 11 µs for the first two cases), so compare
only pinned, alternating runs.

## Where a read goes now

Callgrind, 1,000 against 3,000 reads of one byte with data waiting:
about 26,700 instructions per read. Perl ops are only about 780 of them;
the rest is C:

| share | what |
|---:|---|
| 9,000 | allocation: malloc/free and creating, copying and freeing SVs |
| 3,600 | the C task scheduler |
| 3,000 | hash and array access |
| 2,500 | generator suspend and resume |
| 2,000 | the IO worker and PerlIO |
| 1,900 | scopes and the save stack |

DHAT counts 15 heap allocations per read:

- five arrays created and grown per operation: two in `async_step`, one
  each in `async_await`, `tc_wait` and `tc_drive_body`, mostly lists that
  hold one entry;
- two for the scheduler's `tasks` registry: `tc_enqueue` stores every
  task under its ID and the finish path deletes it, so each operation
  allocates a shared key and a hash entry;
- the task and the worker op, each with its own magic (four);
- two value copies (`tc_resume_waiter`, `tc_drive_body`) and two read
  buffers (`request_read`, `read_step`).

Each read also calls `fcntl(F_GETFL)` twice, once when the request is
accepted and once when the read step starts, to check the descriptor is
still nonblocking. That check cannot be cached across calls, because
another process sharing the open file description can change the flag,
but one of the two could reuse the other if nothing can run between them.
It is worth about 5% of a read.

## Candidates

1. Done on `xperl/async-overhead`: the `tasks` registry hash is now an
   integer hash table in the scheduler's C data, keyed by task address,
   from the new core header `inthash.h`. A read went from 26,696 to
   25,401 instructions, about 5%. The same header is meant to replace
   core's `ptr_table` and Sereal's `ptable.h`, so its design is being
   tuned against Sereal's workloads. The tuning commits are tagged
   `inthash-candidate-1` to `-4` and get folded into the commit that adds
   the header once quiet-host timings settle. Re-measure the read after
   that, since the registry now uses find-or-insert.
2. Give the single-waiter and single-result cases a slot in the task data
   and create the arrays only for a second entry.
3. Allocate the worker op inside the task, or pool both, to drop two
   allocations and one magic each.
4. Reuse the nonblocking check between request and step.

Re-measure each against this table on the same pinned setup.
