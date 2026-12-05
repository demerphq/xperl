/* XPerl::Heapify - heap primitives for Perl arrays.
 *
 * This is Algorithm::Heapify::XS taken into core. The heap algorithms
 * live in the interpreter (heap.c) and operate directly on the array's
 * SV pointers. This file maps each exported function onto them.
 */

#define PERL_NO_GET_CONTEXT
#define PERL_EXT
#include "EXTERN.h"
#include "perl.h"
#include "XSUB.h"

/* Indexed by the ALIAS value of each XSUB: bit 0 selects the min forms
 * and bit 1 the string forms. */
static const heap_ops heapify_ops[4] = {
    { Perl_heap_cmp_sv_num_max, NULL, NULL },   /* max_    */
    { Perl_heap_cmp_sv_num_min, NULL, NULL },   /* min_    */
    { Perl_heap_cmp_sv_str_max, NULL, NULL },   /* maxstr_ */
    { Perl_heap_cmp_sv_str_min, NULL, NULL },   /* minstr_ */
};

static void
S_heapify_unlock(pTHX_ void *av)
{
    SvREADONLY_off((SV *)av);
}

/* The heap code works on AvARRAY() directly, which is meaningless for a
 * tied array. A comparator can run Perl code through overloading, and if
 * that code changed the array's length it could reallocate AvARRAY() under
 * the sift. We make the array read-only for the duration of the operation
 * so such a change croaks instead. The elements themselves stay writable.
 */
static SSize_t
S_heapify_lock(pTHX_ AV *av)
{
    if (SvTIED_mg((SV *)av, PERL_MAGIC_tied))
        PERL_THROW_ERROR_HEAP_ARRAY_TIED();
    if (SvREADONLY(av))
        croak_no_modify();

    SvREADONLY_on(av);
    SAVEDESTRUCTOR_X(S_heapify_unlock, av);

    return AvFILLp(av) + 1;
}

#define HEAPIFY_TOP(av) \
    (AvARRAY(av)[0] ? AvARRAY(av)[0] : &PL_sv_undef)

static IV
S_heapify_index(pTHX_ SV *sv)
{
    const IV index = SvIV(sv);

    if (index < 0)
        PERL_THROW_ERROR_HEAP_INDEX_NEGATIVE(index);

    return index;
}

MODULE = XPerl::Heapify		PACKAGE = XPerl::Heapify

PROTOTYPES: ENABLE

void
max_heapify(av)
    AV *av
PROTOTYPE: \@
ALIAS:
    max_heapify = 0
    min_heapify = 1
    maxstr_heapify = 2
    minstr_heapify = 3
PREINIT:
    SSize_t count;
PPCODE:
    ENTER;
    count = S_heapify_lock(aTHX_ av);
    if (count)
        heap_heapify((void **)AvARRAY(av), count, &heapify_ops[ix]);
    LEAVE;

    if (!count)
        XSRETURN_EMPTY;
    ST(0) = HEAPIFY_TOP(av);
    XSRETURN(1);

void
max_heap_shift(av)
    AV *av
PROTOTYPE: \@
ALIAS:
    max_heap_shift = 0
    min_heap_shift = 1
    maxstr_heap_shift = 2
    minstr_heap_shift = 3
PREINIT:
    SSize_t count;
PPCODE:
    ENTER;
    count = S_heapify_lock(aTHX_ av);
    if (count) {
        SSize_t remaining = count;

        /* heap_pop() leaves the old top in the last slot, ready for
         * av_pop(). */
        (void)heap_pop((void **)AvARRAY(av), &remaining, &heapify_ops[ix]);
    }
    LEAVE;

    if (!count)
        XSRETURN_EMPTY;
    ST(0) = sv_2mortal(av_pop(av));
    XSRETURN(1);

void
max_heap_push(av, sv)
    AV *av
    SV *sv
PROTOTYPE: \@$
ALIAS:
    max_heap_push = 0
    min_heap_push = 1
    maxstr_heap_push = 2
    minstr_heap_push = 3
PREINIT:
    SSize_t count;
PPCODE:
    if (SvTIED_mg((SV *)av, PERL_MAGIC_tied))
        PERL_THROW_ERROR_HEAP_ARRAY_TIED();
    av_push(av, newSVsv(sv));

    ENTER;
    count = S_heapify_lock(aTHX_ av);
    heap_sift_up((void **)AvARRAY(av), count - 1, &heapify_ops[ix]);
    LEAVE;

    ST(0) = HEAPIFY_TOP(av);
    XSRETURN(1);

void
max_heap_adjust_top(av)
    AV *av
PROTOTYPE: \@
ALIAS:
    max_heap_adjust_top = 0
    min_heap_adjust_top = 1
    maxstr_heap_adjust_top = 2
    minstr_heap_adjust_top = 3
PREINIT:
    SSize_t count;
PPCODE:
    ENTER;
    count = S_heapify_lock(aTHX_ av);
    if (count)
        heap_sift_down((void **)AvARRAY(av), count, 0, &heapify_ops[ix]);
    LEAVE;

    if (!count)
        XSRETURN_EMPTY;
    ST(0) = HEAPIFY_TOP(av);
    XSRETURN(1);

void
max_heap_adjust_item(av, index = 0)
    AV *av
    IV index
PROTOTYPE: \@;$
ALIAS:
    max_heap_adjust_item = 0
    min_heap_adjust_item = 1
    maxstr_heap_adjust_item = 2
    minstr_heap_adjust_item = 3
PREINIT:
    SSize_t count;
    bool in_range;
PPCODE:
    ENTER;
    count = S_heapify_lock(aTHX_ av);
    in_range = index >= 0 && index < count;
    if (in_range)
        heap_adjust_at((void **)AvARRAY(av), count, (SSize_t)index,
                       &heapify_ops[ix]);
    LEAVE;

    if (!in_range)
        XSRETURN_EMPTY;
    ST(0) = HEAPIFY_TOP(av);
    XSRETURN(1);

void
heap_parent_idx(sv)
    SV *sv
PROTOTYPE: $
PREINIT:
    IV index;
PPCODE:
    index = S_heapify_index(aTHX_ sv);
    if (!index)
        XSRETURN_UNDEF;
    mPUSHi((index - 1) / 2);
    XSRETURN(1);

void
heap_left_child_idx(sv)
    SV *sv
PROTOTYPE: $
ALIAS:
    heap_left_child_idx = 1
    heap_right_child_idx = 2
PREINIT:
    IV index;
PPCODE:
    index = S_heapify_index(aTHX_ sv);
    mPUSHi(2 * index + ix);
    XSRETURN(1);
