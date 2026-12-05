# Core heap

Design draft, revised 2026-12-05. A core set of C functions implements one
heap model. XPerl::Heap and an XPerl version of Algorithm::Heapify::XS are
built on it, and the async scheduler uses whichever level suits it. The
scheduler's timers are the first user; see [TODO.md](TODO.md), Core data
structures.

## Layer 1: core C functions

Part of the interpreter (`heap.c`, declared in `embed.fnc`), so the
scheduler core can call them without loading an extension. They operate on
a caller-owned array of pointers, so one implementation serves an AV's `SV
**`, the object heap's entries and the scheduler's timer records alike.
The caller supplies a small descriptor:

```c
typedef struct {
    /* < 0 when a must come out before b. May croak. */
    int  (*cmp)(pTHX_ void *a, void *b, void *ctx);
    /* Optional: told each element's new index, for handle tracking. */
    void (*moved)(pTHX_ void *elem, SSize_t index, void *ctx);
    void *ctx;
} heap_ops;

void    heap_heapify  (pTHX_ void **base, SSize_t count, const heap_ops *ops);
void    heap_sift_up  (pTHX_ void **base, SSize_t index, const heap_ops *ops);
void    heap_sift_down(pTHX_ void **base, SSize_t count, SSize_t index,
                       const heap_ops *ops);
void   *heap_pop      (pTHX_ void **base, SSize_t *count, const heap_ops *ops);
void    heap_push     (pTHX_ void **base, SSize_t *count, void *elem,
                       const heap_ops *ops);   /* caller ensures room */
void   *heap_remove_at(pTHX_ void **base, SSize_t *count, SSize_t index,
                       const heap_ops *ops);
void    heap_adjust_at(pTHX_ void **base, SSize_t count, SSize_t index,
                       const heap_ops *ops);   /* after a key change */
```

- Sifting swaps elements rather than holding one out of the array, so a
  comparator that croaks part-way leaves every element in the array. The
  order may then be violated; callers that allow croaking comparators
  repair it with `heap_heapify` or report the heap as needing it.
- Stable ordering for equal keys is the caller's job, through the
  comparator: the object heap and the scheduler add a sequence number as
  the tie-break.
- Ready-made comparators for the common cases: numeric and string SVs in
  either order, honouring overloading, as Algorithm::Heapify::XS does
  today.

## Layer 2: Perl interfaces

- Algorithm::Heapify::XS becomes an XPerl-maintained copy in `dist/` with
  the same functions as the CPAN release, reimplemented on layer 1 over
  the array's `SV **`. Its tests come along; its CPAN-compatibility code
  (ppport.h, its own ncmp) goes.
- XPerl::Heap is the object interface, with numeric keys stored as NVs in
  its entries so the common case compares without touching SVs:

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

Equal keys come out in insertion order. Handles hold the entry's current
index, kept up to date through `moved`; the heap does not keep handles
alive. A heap is cloned with its interpreter like other data.

## Layer 3: the scheduler

The scheduler uses layer 1 directly, with a C array of timer records
holding the deadline, a sequence number and the task, and the record's
index kept in the task data so cancelling removes it in O(log n). A poll
pops only due records and the idle wait peeks at the earliest deadline,
replacing the scan of the `timers` hash and its scan hint. The Perl
fallback paths call the same C through a small internal XS interface
rather than keeping a Perl copy. Per-turn budgets for timer expiry and
waiter fanout follow as a separate change.

## Open questions

- Name: `XPerl::Heap`, or something outside the XPerl namespace for a
  later Perl5 proposal.
- Whether `pop` and `peek` in scalar context should return the value or
  the key.
- Whether layer 1 should be public API (documented in perlapi) or
  core-internal with only the two Perl interfaces public.
