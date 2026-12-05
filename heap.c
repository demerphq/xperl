/*    heap.c
 *
 *    Copyright (C) 2026 by Larry Wall and others
 *
 *    You may distribute under the terms of either the GNU General Public
 *    License or the Artistic License, as specified in the README file.
 *
 */

/*
 *      So the last shall be first, and the first last.
 *
 *     [Matthew 20:16]
 */

/* This file implements a binary heap over a caller-owned array of
 * pointers. The same code serves XPerl::Heapify, which works on an AV's
 * SV array, XPerl::Heap, which works on its own entry records, and the
 * async scheduler's timers.
 *
 * The caller owns the array, its allocation and the elements. These
 * functions only reorder the slots. A heap_ops descriptor supplies the
 * ordering and an optional callback that is told where an element has
 * moved to, so a caller can keep handles pointing at the right slot.
 *
 * The comparator may croak. An overloaded operator or a Perl comparison
 * sub can die at any point during a sift. Every reordering is therefore a
 * swap of two slots, and no element is ever held in a local variable
 * while the comparator runs. A croak can leave the heap order violated,
 * but the array still holds every element exactly once and the moved
 * callback has seen every swap. The caller can restore the order with
 * heap_heapify().
 */

#include "EXTERN.h"
#define PERL_IN_HEAP_C
#include "perl.h"

/* Referenced from intrpvar.h, so a static link of perl includes this file
 * while only extensions call it. */
void
Perl_load_heap(void)
{
    PERL_ARGS_ASSERT_LOAD_HEAP;
}

#define HEAP_PARENT(i)  (((i) - 1) / 2)
#define HEAP_LEFT(i)    (2 * (i) + 1)

/* True when the element in slot i must come out before the one in j. */
#define HEAP_BEFORE(base, i, j, ops) \
    ((ops)->cmp(aTHX_ (base)[i], (base)[j], (ops)->ctx) < 0)

static void
S_heap_swap(pTHX_ void **base, SSize_t i, SSize_t j, const heap_ops *ops)
{
    void *tmp = base[i];

    base[i] = base[j];
    base[j] = tmp;

    if (ops->moved) {
        ops->moved(aTHX_ base[i], i, ops->ctx);
        ops->moved(aTHX_ base[j], j, ops->ctx);
    }
}

/* These return the slot the element ended up in. heap_adjust_at() uses
 * it to decide whether a sift up was needed. */

static SSize_t
S_heap_up(pTHX_ void **base, SSize_t index, const heap_ops *ops)
{
    while (index > 0) {
        const SSize_t parent = HEAP_PARENT(index);

        if (!HEAP_BEFORE(base, index, parent, ops))
            break;

        S_heap_swap(aTHX_ base, index, parent, ops);
        index = parent;
    }

    return index;
}

static SSize_t
S_heap_down(pTHX_ void **base, SSize_t count, SSize_t index,
            const heap_ops *ops)
{
    for (;;) {
        const SSize_t left = HEAP_LEFT(index);
        SSize_t best = index;

        if (left >= count)
            break;

        if (HEAP_BEFORE(base, left, best, ops))
            best = left;
        if (left + 1 < count && HEAP_BEFORE(base, left + 1, best, ops))
            best = left + 1;

        if (best == index)
            break;

        S_heap_swap(aTHX_ base, index, best, ops);
        index = best;
    }

    return index;
}

static void
S_heap_adjust(pTHX_ void **base, SSize_t count, SSize_t index,
              const heap_ops *ops)
{
    if (index > 0 && HEAP_BEFORE(base, index, HEAP_PARENT(index), ops))
        (void)S_heap_up(aTHX_ base, index, ops);
    else
        (void)S_heap_down(aTHX_ base, count, index, ops);
}

/*
=for apidoc_section $utility
=for apidoc heap_heapify

Put the first C<count> elements of C<base> into heap order, so that
C<base[0]> is the element that C<< ops->cmp >> places first. This takes
O(n) comparisons.

The heap functions operate on a caller-owned array of pointers. They move
elements only by swapping two slots, and call C<< ops->moved >>, when it is
not NULL, with each element's new index after every swap. The comparator may
croak. The array then still holds every element, although the heap order
may be broken. Call C<heap_heapify> again to repair it.

    typedef struct {
        int  (*cmp)(pTHX_ void *a, void *b, void *ctx);
        void (*moved)(pTHX_ void *elem, SSize_t index, void *ctx);
        void *ctx;
    } heap_ops;

C<cmp> returns a negative value when C<a> must come out before C<b>. The
heap is not stable, so a caller that needs equal elements to come out in
insertion order must break ties in the comparator, for example with a
sequence number.

=cut
*/

void
Perl_heap_heapify(pTHX_ void **base, SSize_t count, const heap_ops *ops)
{
    PERL_ARGS_ASSERT_HEAP_HEAPIFY;

    if (count < 2)
        return;

    for (SSize_t i = HEAP_PARENT(count - 1); i >= 0; i--)
        (void)S_heap_down(aTHX_ base, count, i, ops);
}

/*
=for apidoc heap_sift_up

Move the element at C<index> towards the root until its parent comes out
before it. Use this after the element's key has moved it earlier in the
order, or after appending it to the array. The elements above C<index>
must already be in heap order.

=cut
*/

void
Perl_heap_sift_up(pTHX_ void **base, SSize_t index, const heap_ops *ops)
{
    PERL_ARGS_ASSERT_HEAP_SIFT_UP;
    assert(index >= 0);

    (void)S_heap_up(aTHX_ base, index, ops);
}

/*
=for apidoc heap_sift_down

Move the element at C<index> away from the root until neither child comes
out before it. Only the first C<count> elements take part. The subtrees
below C<index> must already be in heap order.

=cut
*/

void
Perl_heap_sift_down(pTHX_ void **base, SSize_t count, SSize_t index,
                    const heap_ops *ops)
{
    PERL_ARGS_ASSERT_HEAP_SIFT_DOWN;
    assert(index >= 0);
    assert(index < count);

    (void)S_heap_down(aTHX_ base, count, index, ops);
}

/*
=for apidoc heap_pop

Remove the first element from a non-empty heap of C<*count> elements and
return it. The element is left in C<base[*count]> after C<*count> has been
decremented, so an AV-based caller can take it with C<av_pop>.

C<*count> is decremented only after the remaining elements are back in heap
order. If the comparator croaks, C<*count> is unchanged and the element is
still in the array.

=cut
*/

void *
Perl_heap_pop(pTHX_ void **base, SSize_t *count, const heap_ops *ops)
{
    PERL_ARGS_ASSERT_HEAP_POP;
    assert(*count > 0);

    return heap_remove_at(base, count, 0, ops);
}

/*
=for apidoc heap_push

Add C<elem> to a heap of C<*count> elements by storing it in
C<base[*count]>, incrementing C<*count> and sifting it up. The caller must
make sure the array has room for it.

C<*count> is incremented before the first comparison. If the comparator
croaks, the element is in the heap, although perhaps not yet in its
ordered position.

=cut
*/

void
Perl_heap_push(pTHX_ void **base, SSize_t *count, void *elem,
               const heap_ops *ops)
{
    const SSize_t index = *count;

    PERL_ARGS_ASSERT_HEAP_PUSH;
    assert(index >= 0);

    base[index] = elem;
    *count = index + 1;

    if (ops->moved)
        ops->moved(aTHX_ elem, index, ops->ctx);

    (void)S_heap_up(aTHX_ base, index, ops);
}

/*
=for apidoc heap_remove_at

Remove the element at C<index> from a heap of C<*count> elements and
return it. As with C<heap_pop>, the element is left in C<base[*count]>
after C<*count> has been decremented, and a croaking comparator leaves
C<*count> unchanged.

=cut
*/

void *
Perl_heap_remove_at(pTHX_ void **base, SSize_t *count, SSize_t index,
                    const heap_ops *ops)
{
    const SSize_t last = *count - 1;

    PERL_ARGS_ASSERT_HEAP_REMOVE_AT;
    assert(index >= 0);
    assert(index <= last);

    /* Swap the element out to the end first, then restore the order of the
     * elements before it. The count shrinks last, so the element is still
     * counted if the comparator croaks during the sift. */
    if (index != last) {
        S_heap_swap(aTHX_ base, index, last, ops);
        S_heap_adjust(aTHX_ base, last, index, ops);
    }

    *count = last;
    return base[last];
}

/*
=for apidoc heap_adjust_at

Restore the heap order after the key of the element at C<index> has
changed. The element moves up or down as needed.

=cut
*/

void
Perl_heap_adjust_at(pTHX_ void **base, SSize_t count, SSize_t index,
                    const heap_ops *ops)
{
    PERL_ARGS_ASSERT_HEAP_ADJUST_AT;
    assert(index >= 0);
    assert(index < count);

    S_heap_adjust(aTHX_ base, count, index, ops);
}

/*
=for apidoc heap_sv_numcmp

Compare two SVs numerically, as C<< <=> >> does, and return -1, 0 or 1.
Get magic is called and overloading is honoured, including a C<0+>
overload when there is no C<< <=> >> overload. Large integers keep their
precision. A NULL SV is treated as undef, and a NaN compares equal to
everything.

=cut
*/

/*
=for apidoc heap_sv_strcmp

Compare two SVs as strings, as C<cmp> does, and return -1, 0 or 1. Get
magic is called and a C<cmp> or string overload is honoured. A NULL SV is
treated as undef. The comparison ignores C<use locale>.

=cut
*/

I32
Perl_heap_sv_numcmp(pTHX_ SV *a, SV *b)
{
    PERL_ARGS_ASSERT_HEAP_SV_NUMCMP;

    const I32 cmp = sv_numcmp_flags(a, b, SV_GMAGIC);

    /* sv_numcmp_flags() returns 2 when either side is a NaN. A heap needs a
     * consistent answer more than a meaningful one, so treat it as equal,
     * as sort does. */
    return cmp == 2 ? 0 : cmp;
}

I32
Perl_heap_sv_strcmp(pTHX_ SV *a, SV *b)
{
    PERL_ARGS_ASSERT_HEAP_SV_STRCMP;

    if (!a)
        a = &PL_sv_undef;
    if (!b)
        b = &PL_sv_undef;

    SvGETMAGIC(a);
    if (b != a)
        SvGETMAGIC(b);

    if (SvAMAGIC(a) || SvAMAGIC(b)) {
        SV * const result = amagic_call(a, b, scmp_amg, AMGf_force_scalar);

        if (result) {
            if (SvIOK(result) && !SvIsUV(result)) {
                const IV iv = SvIVX(result);
                return (iv > 0) - (iv < 0);
            }
            else if (!SvOK(result)) {
                return 0;
            }
            else {
                const NV nv = SvNV(result);
                return (nv > 0) - (nv < 0);
            }
        }
    }

    return sv_cmp_flags(a, b, 0);
}

/*
=for apidoc      heap_cmp_sv_num_min
=for apidoc_item heap_cmp_sv_num_max
=for apidoc_item heap_cmp_sv_str_min
=for apidoc_item heap_cmp_sv_str_max

Ready-made C<heap_ops> comparators for heaps whose elements are SVs. The
C<num> forms compare with C<heap_sv_numcmp> and the C<str> forms with
C<heap_sv_strcmp>. The C<min> forms put the smallest element first and
the C<max> forms the largest. C<ctx> is ignored.

=cut
*/

int
Perl_heap_cmp_sv_num_min(pTHX_ void *a, void *b, void *ctx)
{
    PERL_ARGS_ASSERT_HEAP_CMP_SV_NUM_MIN;
    PERL_UNUSED_ARG(ctx);
    return heap_sv_numcmp((SV *)a, (SV *)b);
}

int
Perl_heap_cmp_sv_num_max(pTHX_ void *a, void *b, void *ctx)
{
    PERL_ARGS_ASSERT_HEAP_CMP_SV_NUM_MAX;
    PERL_UNUSED_ARG(ctx);
    return heap_sv_numcmp((SV *)b, (SV *)a);
}

int
Perl_heap_cmp_sv_str_min(pTHX_ void *a, void *b, void *ctx)
{
    PERL_ARGS_ASSERT_HEAP_CMP_SV_STR_MIN;
    PERL_UNUSED_ARG(ctx);
    return heap_sv_strcmp((SV *)a, (SV *)b);
}

int
Perl_heap_cmp_sv_str_max(pTHX_ void *a, void *b, void *ctx)
{
    PERL_ARGS_ASSERT_HEAP_CMP_SV_STR_MAX;
    PERL_UNUSED_ARG(ctx);
    return heap_sv_strcmp((SV *)b, (SV *)a);
}

/*
 * ex: set ts=8 sts=4 sw=4 et:
 */
