# Core heap

Design draft, 2026-12-05. Decided: an object interface implemented in C,
with Algorithm::Heapify::XS bundled alongside for heaps kept in ordinary
arrays. The scheduler's timers are the first user; see [TODO.md](TODO.md),
Core data structures.

## Layers

- The heap itself is C in the interpreter (`heap.c`, declared through
  `embed.fnc`), because the scheduler core in `xperl_task_core.h` is part
  of the interpreter and must call it without loading an extension.
- A Perl class wraps it. Proposed name `XPerl::Heap`, beside
  `XPerl::Task`.
- Algorithm::Heapify::XS goes into `cpan/` unchanged: 0.08 builds and
  passes its tests on XPerl at dd68fa4294. Sharing its sift code with the
  core heap is not practical while it must also build on ordinary Perl, so
  the two stay separate unless that changes.

## Interface

```perl
my $heap = XPerl::Heap->new;                     # numeric keys, smallest first
my $heap = XPerl::Heap->new(order => 'max', keys => 'str');
my $heap = XPerl::Heap->new(cmp => sub ($a, $b) { ... });

my $handle = $heap->insert($key, $value);
my ($key, $value) = $heap->peek;                 # empty list when empty
my ($key, $value) = $heap->pop;
my $count = $heap->size;
$heap->remove($handle);                          # returns ($key, $value)
$heap->rekey($handle, $new_key);
$handle->key; $handle->value; $handle->active;   # false once popped or removed
```

- Equal keys come out in insertion order. Each entry carries a sequence
  number as the tie-break, which timers need so that same-deadline timers
  fire in the order they were set.
- Numeric keys are stored as NVs and compared without touching SVs. NaN
  keys are rejected. String keys use `sv_cmp`, honouring overloading.
- A custom comparator is called like a `sort` block. The heap compares
  before it moves anything, so an exception from the comparator leaves the
  heap valid.
- Handles are small objects holding the entry's current index. Popping or
  removing an entry deactivates its handle; using an inactive handle is an
  error. The heap does not keep handles alive, so dropping a handle costs
  nothing.
- Threads: a heap is cloned with its interpreter like other data, handles
  included.

## Scheduler use

The scheduler keeps one heap of pending timers keyed by deadline and
stores the handle in the task's data. Cancelling or finishing a task
removes its entry through the handle. A poll pops only due entries, and
the idle wait reads the earliest deadline with peek. That replaces the
scan of the `timers` hash and the scan hint, and makes each poll cost
O(log n) per due timer instead of O(n). Per-turn budgets for timer expiry
and waiter fanout follow as a separate change.

## Open questions

- Name: `XPerl::Heap`, or something outside the XPerl namespace for a
  later Perl5 proposal.
- Whether `pop` and `peek` in scalar context should return the value or
  the key.
