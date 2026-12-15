/*    run.c
 *
 *    Copyright (C) 1991, 1992, 1993, 1994, 1995, 1996, 1997, 1998, 1999,
 *    2000, 2001, 2004, 2005, 2006, by Larry Wall and others
 *
 *    You may distribute under the terms of either the GNU General Public
 *    License or the Artistic License, as specified in the README file.
 *
 */

/* This file contains the main Perl opcode execution loop. It just
 * calls the pp_foo() function associated with each op, and expects that
 * function to return a pointer to the next op to be executed, or null if
 * it's the end of the sub or program or whatever.
 *
 * There is a similar loop in dump.c, Perl_runops_debug(), which does
 * the same, but also checks for various debug flags each time round the
 * loop.
 *
 * Why this function requires a file all of its own is anybody's guess.
 * DAPM.
 */

#include "EXTERN.h"
#define PERL_IN_RUN_C
#include "perl.h"
#include "XSUB.h"
#include "regcomp.h"
#include "diagpack.h"

/*
 * 'Away now, Shadowfax!  Run, greatheart, run as you have never run before!
 *  Now we are come to the lands where you were foaled, and every stone you
 *  know.  Run now!  Hope is in speed!'                    --Gandalf
 *
 *     [p.600 of _The Lord of the Rings_, III/xi: "The Palantír"]
 */

static XS(XS_generator_exhausted);
static XS(XS_generator_completed);
static XS(XS_generator_failed);
static XS(XS_generator_running);
static XS(XS_generator_clone_skip);
static XS(XS_iterator_new);
static XS(XS_iterator_state);
static XS(XS_iterator_set_state);
static XS(XS_iterator_ITER);
static XS(XS_iterator_result);
static XS(XS_iterator_step);
static XS(XS_iterator_items);
static XS(XS_iterator_exhausted);
static XS(XS_iterator_completed);
static XS(XS_iterator_failed);
static XS(XS_iterator_running);
static int S_runops_with_boundary(pTHX);
static int S_runops_with_hook(pTHX_ runops_boundary_proc_t hook, void *data);
static XS(S_generator_xsub);
static XS(S_async_factory);
static XS(S_async_step);
static XS(S_async_close);
static bool S_generator_free(pTHX_ PERL_GENERATOR *generator, AV *errors);
static void S_chain_unlink(pTHX_ PERL_GENERATOR *generator);
static int S_generator_resume(pTHX_ PERL_GENERATOR *generator, AV *args,
                              SV *exception, U8 context);
static bool S_chain_call(pTHX_ PERL_GENERATOR *generator, AV *args);
static bool S_chain_holds(pTHX_ const PERL_GENERATOR *generator);
static XS(S_task_timer_after);
static XS(S_task_resolver_publish);
static XS(S_task_resolver_destroy);
static XS(S_task_cancel_deferred);
static XS(S_task_channel_enroll);
static XS(S_task_channel_close);
static XS(S_task_channel_pump_one);
static XS(S_task_channel_pump_finish);
static XS(S_task_channel_cancel);
static XS(S_task_fiber_owner);
static XS(S_task_fd_generation);
static XS(S_task_owner_settle);
static CV *S_generator_private_closure(pTHX_ SV *sv, U32 holders);
static SSize_t S_generator_closure_captures(pTHX_ AV *closures, SV *sv);
static XS(S_task_dispatch_signals);
static XS(S_task_owner_track);

static MGVTBL S_iter_adapter_magic = { 0, 0, 0, 0, 0, 0, 0, 0 };

/* Holds the items an iterator has returned which are still to be taken. */
static MGVTBL S_iterator_items_magic = { 0, 0, 0, 0, 0, 0, 0, 0 };
static MGVTBL S_iterator_result_magic = { 0, 0, 0, 0, 0, 0, 0, 0 };
static MGVTBL S_iterator_step_magic = { 0, 0, 0, 0, 0, 0, 0, 0 };

/* Marks the temporary that an iter() call hands to a foreach, map or grep
 * directly above it. The magic is on the reference itself, not the
 * adapter, so a copy of the value is an ordinary reference. */
static MGVTBL S_iter_marker_magic = { 0, 0, 0, 0, 0, 0, 0, 0 };

/* $1 and friends belong to a regexp, not just to PL_curpm. Two suspended
 * calls can use the same match opcode and overwrite each other's results.
 * We move each live result into its execution's saved state at a switch,
 * then put it back before that execution runs again. The compiled pattern
 * stays shared. Ordinary matches and subroutine calls need no new checks.
 *
 * Keep the actual regexp and its complete offsets. Replacing it with a
 * frozen copy would change how repeated matches through the same opcode
 * affect captures within one execution. Dynamic patterns need their opcode
 * binding restored too. Several opcodes can share one regexp, so the result
 * has one owner even when several saved bindings refer to it.
 */
typedef struct execution_match {
    PMOP *pm;
    REGEXP *rx;
    regexp_paren_pair *offsets;
    char *subject;
#ifdef PERL_ANY_COW
    SV *saved_copy;
#endif
    SSize_t length, byte_offset, char_offset;
    U32 flags, lastparen, lastcloseparen;
    bool owns_result;
    struct execution_match *next;
} EXECUTION_MATCH;

typedef struct execution_matches {
    EXECUTION_MATCH *head;
    bool parked;
    bool restore_on_free;
} EXECUTION_MATCHES;

#define EXECUTION_MATCH_FLAGS (RXf_COPY_DONE | RXf_MATCH_UTF8 | RXf_TAINTED_SEEN)

static void S_execution_matches_restore(pTHX_ SV *holder);

static int
S_execution_matches_free(pTHX_ SV *sv, MAGIC *mg)
{
    EXECUTION_MATCHES * const matches = (EXECUTION_MATCHES *)mg->mg_ptr;
    EXECUTION_MATCH *entry;
    if (!matches)
        return 0;
    if (matches->restore_on_free && matches->parked)
        S_execution_matches_restore(aTHX_ sv);
    mg->mg_ptr = NULL;
    entry = matches->head;
    while (entry) {
        EXECUTION_MATCH * const next = entry->next;
        if (matches->parked && entry->owns_result) {
            if (entry->flags & RXf_COPY_DONE)
                Safefree(entry->subject);
#ifdef PERL_ANY_COW
            SvREFCNT_dec(entry->saved_copy);
#endif
        }
        Safefree(entry->offsets);
        SvREFCNT_dec(MUTABLE_SV(entry->rx));
        Safefree(entry);
        entry = next;
    }
    Safefree(matches);
    return 0;
}

#ifdef USE_ITHREADS
static int
S_execution_matches_dup(pTHX_ MAGIC *mg, CLONE_PARAMS *param)
{
    PERL_UNUSED_CONTEXT;
    PERL_UNUSED_ARG(param);
    /* The child has its own regexps and cannot own this native guard. */
    mg->mg_ptr = NULL;
    return 0;
}
#endif

static MGVTBL S_execution_matches_magic = {
    0, 0, 0, 0, S_execution_matches_free, 0,
#ifdef USE_ITHREADS
    S_execution_matches_dup,
#else
    0,
#endif
    0
};

/* Preparation can fail without changing any match. Moving and restoring
 * results happen only after every allocation and eligibility check. */
static void
S_execution_match_root(pTHX_ AV **roots, void *pointer)
{
    if (!pointer)
        return;
    if (!*roots)
        *roots = (AV *)sv_2mortal(MUTABLE_SV(newAV()));
    av_push(*roots, newSVuv(PTR2UV(pointer)));
}

static SV *
S_execution_matches_prepare(pTHX_ bool caller)
{
    SV *holder;
    AV *roots = NULL, *rx_roots = NULL;
    HV *seen_pm, *seen_rx;
    EXECUTION_MATCHES *matches;
    MAGIC *mg;
    SSize_t i;
    PERL_SI *si;
    if (!caller && PL_curpm && PL_curpm == PL_reg_curpm)
        PERL_THROW_ERROR_ITERATOR_GENERATOR_MATCH_UNSUPPORTED();
    S_execution_match_root(aTHX_ &roots, PL_curpm);
    for (si = PL_curstackinfo; si; si = si->si_prev) {
        for (i = 0; i <= si->si_cxix; ++i) {
            PERL_CONTEXT * const cx = &si->si_cxstack[i];
            if (CxTYPE(cx) == CXt_SUBST) {
                if (!caller)
                    PERL_THROW_ERROR_ITERATOR_GENERATOR_MATCH_UNSUPPORTED();
                S_execution_match_root(aTHX_ &rx_roots, cx->sb_rx);
                continue;
            }
            S_execution_match_root(aTHX_ &roots, cx->blk_oldpm);
        }
        if (si->si_type == PERLSI_GENERATOR)
            break;
    }
    roots = execution_match_roots(roots);
    /* curpm_under may be stale after (?{}) finishes. Read it only when the
     * saved roots include the engine's active match. */
    if (caller && roots) {
        for (i = 0; i <= AvFILLp(roots); ++i) {
            if (INT2PTR(PMOP *, SvUV(AvARRAY(roots)[i])) == PL_reg_curpm) {
                S_execution_match_root(aTHX_ &roots, PL_curpm_under);
                break;
            }
        }
    }
    if (!roots && !rx_roots)
        return NULL;
    holder = sv_newmortal();
    seen_pm = (HV *)sv_2mortal(MUTABLE_SV(newHV()));
    seen_rx = (HV *)sv_2mortal(MUTABLE_SV(newHV()));
    Newxz(matches, 1, EXECUTION_MATCHES);
    matches->restore_on_free = caller;
    mg = sv_magicext(holder, NULL, PERL_MAGIC_ext, &S_execution_matches_magic,
                     (char *)matches, 0);
    mg->mg_flags |= MGf_DUP;
    const SSize_t pm_count = roots ? AvFILLp(roots) + 1 : 0;
    const SSize_t rx_count = rx_roots ? AvFILLp(rx_roots) + 1 : 0;
    for (i = 0; i < pm_count + rx_count; ++i) {
        PMOP * const pm = i < pm_count
            ? INT2PTR(PMOP *, SvUV(AvARRAY(roots)[i])) : NULL;
        REGEXP *rx;
        EXECUTION_MATCH *entry;
        if (i < pm_count) {
            if (!pm || hv_exists(seen_pm, (char *)&pm, sizeof(pm)))
                continue;
            (void)hv_store(seen_pm, (char *)&pm, sizeof(pm), newSViv(1), 0);
            rx = PM_GETRE(pm);
        }
        else
            rx = INT2PTR(REGEXP *, SvUV(AvARRAY(rx_roots)[i - pm_count]));
        if (!rx)
            continue;
        if (!caller && (pm == PL_reg_curpm
            || RX_ENGINE(rx) != &PL_core_reg_engine
            || sv_has_valuemagic(MUTABLE_SV(rx))
            || (RX_SUBBEG(rx) && !RX_MATCH_COPIED(rx)
#ifdef PERL_ANY_COW
                && !RX_SAVED_COPY(rx)
#endif
                )))
            PERL_THROW_ERROR_ITERATOR_GENERATOR_MATCH_UNSUPPORTED();
        Newxz(entry, 1, EXECUTION_MATCH);
        entry->pm = pm;
        entry->rx = (REGEXP *)SvREFCNT_inc_simple_NN(rx);
        entry->next = matches->head;
        matches->head = entry;
        /* Save a native caller's borrowed pointer without reading its bytes.
         * The caller resumes before its native frame returns. Cleanup must
         * not reject this caller. Custom engines retain ordinary callback
         * semantics: we protect their binding, not private engine state. */
        if (RX_ENGINE(rx) == &PL_core_reg_engine
            && !hv_exists(seen_rx, (char *)&rx, sizeof(rx))) {
            (void)hv_store(seen_rx, (char *)&rx, sizeof(rx), newSViv(1), 0);
            entry->owns_result = TRUE;
            if (RX_OFFSp(rx))
                NewCopy(RX_OFFSp(rx), entry->offsets, RX_NPARENS(rx) + 1,
                        regexp_paren_pair);
        }
    }
    return holder;
}

static void
S_execution_matches_park(pTHX_ SV *holder)
{
    if (!holder)
        return;
    EXECUTION_MATCHES * const matches = (EXECUTION_MATCHES *)
        mg_findext(holder, PERL_MAGIC_ext, &S_execution_matches_magic)->mg_ptr;
    EXECUTION_MATCH *entry;
    PERL_UNUSED_CONTEXT;
    assert(!matches->parked);
    for (entry = matches->head; entry; entry = entry->next) {
        REGEXP * const rx = entry->rx;
        if (!entry->owns_result)
            continue;
        entry->subject = RX_SUBBEG(rx);
#ifdef PERL_ANY_COW
        entry->saved_copy = RX_SAVED_COPY(rx);
        RX_SAVED_COPY(rx) = NULL;
#endif
        entry->length = RX_SUBLEN(rx);
        entry->byte_offset = RX_SUBOFFSET(rx);
        entry->char_offset = RX_SUBCOFFSET(rx);
        entry->lastparen = RX_LASTPAREN(rx);
        entry->lastcloseparen = RX_LASTCLOSEPAREN(rx);
        entry->flags = RX_EXTFLAGS(rx) & EXECUTION_MATCH_FLAGS;
        RX_EXTFLAGS(rx) &= ~EXECUTION_MATCH_FLAGS;
        RX_SUBBEG(rx) = NULL;
        RX_SUBLEN(rx) = RX_SUBOFFSET(rx) = RX_SUBCOFFSET(rx) = 0;
        RX_LASTPAREN(rx) = RX_LASTCLOSEPAREN(rx) = 0;
        if (RX_OFFSp(rx)) {
            U32 i;
            for (i = 0; i <= RX_NPARENS(rx); ++i)
                RX_OFFSp(rx)[i].start = RX_OFFSp(rx)[i].end
                    = RX_OFFSp(rx)[i].start_tmp = -1;
        }
    }
    matches->parked = TRUE;
}

static void
S_execution_matches_restore(pTHX_ SV *holder)
{
    if (!holder)
        return;
    EXECUTION_MATCHES * const matches = (EXECUTION_MATCHES *)
        mg_findext(holder, PERL_MAGIC_ext, &S_execution_matches_magic)->mg_ptr;
    EXECUTION_MATCH *entry;
    SSize_t count = 0;
    if (!matches || !matches->parked)
        return;
    for (entry = matches->head; entry; entry = entry->next)
        ++count;
    EXTEND_MORTAL(count);
    /* Defer releasing displaced regexps. Their embedded code can have
     * destructors, and those must see a fully restored execution. */
    for (entry = matches->head; entry; entry = entry->next) {
        if (!entry->pm)
            continue;
        REGEXP * const old = PM_GETRE(entry->pm);
        if (old != entry->rx) {
            PM_SETRE(entry->pm, (REGEXP *)SvREFCNT_inc_simple_NN(entry->rx));
            if (old)
                sv_2mortal(MUTABLE_SV(old));
        }
    }
    for (entry = matches->head; entry; entry = entry->next) {
        REGEXP * const rx = entry->rx;
        if (!entry->owns_result)
            continue;
        RX_MATCH_COPY_FREE(rx);
#ifdef PERL_ANY_COW
        SvREFCNT_dec(RX_SAVED_COPY(rx));
        RX_SAVED_COPY(rx) = entry->saved_copy;
        entry->saved_copy = NULL;
#endif
        RX_SUBBEG(rx) = entry->subject;
        entry->subject = NULL;
        RX_SUBLEN(rx) = entry->length;
        RX_SUBOFFSET(rx) = entry->byte_offset;
        RX_SUBCOFFSET(rx) = entry->char_offset;
        RX_LASTPAREN(rx) = entry->lastparen;
        RX_LASTCLOSEPAREN(rx) = entry->lastcloseparen;
        RX_EXTFLAGS(rx) = (RX_EXTFLAGS(rx) & ~EXECUTION_MATCH_FLAGS) | entry->flags;
        if (entry->offsets)
            Copy(entry->offsets, RX_OFFSp(rx), RX_NPARENS(rx) + 1,
                 regexp_paren_pair);
    }
    matches->parked = FALSE;
}

/* A suspended Perl call keeps its live pad AVs, not copies of their values.
 * Otherwise returning from one generator can lower the shared CvDEPTH and
 * let a new call overwrite another generator's lexicals and arguments.
 *
 * On the first suspension we move each live activation's pad into a private
 * padlist and give the CV spare frames made by the normal recursion rules.
 * Caller frames below this execution boundary stay in the outside padlist.
 * Resuming installs the private padlist and depth. Suspending restores the
 * padlist and depth displaced by that particular resume, since the current
 * caller may differ from the caller which first started the generator.
 *
 * Normal subroutine calls use the installed padlist without extra checks.
 * The bookkeeping belongs here at execution boundaries. The CV's magic lets
 * string eval find a parked activation and prevents undefining its body.
 */
typedef struct perl_suspended_pad {
    CV *cv;
    PADLIST *private_padlist;
    PADLIST *outside_padlist;
    I32 private_depth;
    I32 outside_depth;
    bool installed;
    bool live;
    struct perl_suspended_pad *next;
    struct perl_suspended_pad *cv_next;
    struct perl_suspended_pad **cv_prev;
} SUSPENDED_PAD;

static int
S_suspended_cv_free(pTHX_ SV *sv, MAGIC *mg)
{
    PERL_UNUSED_CONTEXT;
    PERL_UNUSED_ARG(sv);
    Safefree(mg->mg_ptr);
    mg->mg_ptr = NULL;
    return 0;
}

#ifdef USE_ITHREADS
static int
S_suspended_cv_dup(pTHX_ MAGIC *mg, CLONE_PARAMS *param)
{
    SUSPENDED_PAD **head;
    PERL_UNUSED_CONTEXT;
    PERL_UNUSED_ARG(param);
    Newxz(head, 1, SUSPENDED_PAD *);
    /* Generator continuations are not cloned into the child interpreter. */
    mg->mg_ptr = (char *)head;
    return 0;
}
#endif

static MGVTBL S_suspended_cv_magic = {
    0, 0, 0, 0, S_suspended_cv_free, 0,
#ifdef USE_ITHREADS
    S_suspended_cv_dup,
#else
    0,
#endif
    0
};

static SUSPENDED_PAD **
S_suspended_cv_pads(pTHX_ CV *cv, bool create)
{
    MAGIC *mg = mg_findext(MUTABLE_SV(cv), PERL_MAGIC_ext, &S_suspended_cv_magic);
    if (!mg && create) {
        SUSPENDED_PAD **head;
        Newxz(head, 1, SUSPENDED_PAD *);
        mg = sv_magicext(MUTABLE_SV(cv), NULL, PERL_MAGIC_ext,
                         &S_suspended_cv_magic, (char *)head, 0);
        mg->mg_flags |= MGf_DUP;
    }
    return mg ? (SUSPENDED_PAD **)mg->mg_ptr : NULL;
}

bool
Perl_pad_in_suspended_execution(pTHX_ CV *cv)
{
    SUSPENDED_PAD **head;
    PERL_ARGS_ASSERT_PAD_IN_SUSPENDED_EXECUTION;
    head = S_suspended_cv_pads(aTHX_ cv, FALSE);
    return head && *head;
}

/* String eval follows CvOUTSIDE dynamically. With no running activation,
 * it must find the most recently parked activation rather than a spare pad.
 * Ordinary active calls retain their usual depth-based lookup. */
PAD *
Perl_pad_find_suspended_frame(pTHX_ const CV *cv)
{
    SUSPENDED_PAD **head;
    SUSPENDED_PAD *pad;
    PERL_ARGS_ASSERT_PAD_FIND_SUSPENDED_FRAME;
    head = S_suspended_cv_pads(aTHX_ (CV *)cv, FALSE);
    for (pad = head ? *head : NULL; pad; pad = pad->cv_next) {
        if (pad->live && !pad->installed)
            return PadlistARRAY(pad->private_padlist)[pad->private_depth];
    }
    return NULL;
}

static void
S_suspended_pad_unlink(pTHX_ SUSPENDED_PAD *pad)
{
    PERL_UNUSED_CONTEXT;
    assert(pad->cv_prev && *pad->cv_prev == pad);
    *pad->cv_prev = pad->cv_next;
    if (pad->cv_next)
        pad->cv_next->cv_prev = pad->cv_prev;
    pad->cv_next = NULL;
    pad->cv_prev = NULL;
}

static void
S_suspended_pad_link(pTHX_ SUSPENDED_PAD *pad)
{
    SUSPENDED_PAD **head = S_suspended_cv_pads(aTHX_ pad->cv, TRUE);
    assert(!pad->cv_prev);
    pad->cv_next = *head;
    pad->cv_prev = head;
    if (*head)
        (*head)->cv_prev = &pad->cv_next;
    *head = pad;
}

static void
S_suspended_pad_restore(pTHX_ SUSPENDED_PAD *pad)
{
    PERL_UNUSED_CONTEXT;
    if (!pad->installed)
        return;
    pad->private_padlist = CvPADLIST(pad->cv);
    pad->private_depth = CvDEPTH(pad->cv);
    CvPADLIST_set(pad->cv, pad->outside_padlist);
    CvDEPTH(pad->cv) = pad->outside_depth;
    pad->outside_padlist = NULL;
    pad->installed = FALSE;
}

static void
S_generator_restore_pads(pTHX_ PERL_GENERATOR *generator)
{
    SUSPENDED_PAD *pad;
    for (pad = generator->pads; pad; pad = pad->next)
        S_suspended_pad_restore(aTHX_ pad);
}

static void
S_generator_install_pads(pTHX_ PERL_GENERATOR *generator)
{
    SUSPENDED_PAD *pad;
    for (pad = generator->pads; pad; pad = pad->next) {
        assert(!pad->installed);
        pad->outside_padlist = CvPADLIST(pad->cv);
        pad->outside_depth = CvDEPTH(pad->cv);
        CvPADLIST_set(pad->cv, pad->private_padlist);
        CvDEPTH(pad->cv) = pad->private_depth;
        pad->installed = TRUE;
    }
}

static void
S_suspended_pad_free(pTHX_ SUSPENDED_PAD *pad)
{
    PADLIST *list = pad->private_padlist;
    PADNAMELIST *names = PadlistNAMES(list);
    AV *garbage = newAV();
    const bool destroying = PL_phase == PERL_PHASE_DESTRUCT;
    const I32 oldsave = PL_savestack_ix;
    SSize_t i;
    assert(!pad->installed);
    S_suspended_pad_unlink(aTHX_ pad);

    /* Release the temporary owner here, even if this is the last boundary
     * before global destruction. Its exception guard belongs to this scope,
     * rather than a private mortal stack which may never run again. */
    if (!destroying) {
        SAVEFREESV(garbage);
    }

    /* The AV owns everything before any destructor runs. Its reverse
     * cleanup order releases the pads before the CV itself. */
    av_push(garbage, MUTABLE_SV(pad->cv));
    for (i = 1; i <= PadlistMAX(list); ++i) {
        PAD *frame = PadlistARRAY(list)[i];
        SSize_t j;
        if (!frame)
            continue;
        /* Escaped lexical subs need their outside CV after this private
         * pad disappears. The CV's ordinary padlist cannot find them when
         * it later clears its weak outside links. */
        for (j = 1; j <= AvFILLp(frame) && j <= PadnamelistMAX(names); ++j) {
            PADNAME *name = PadnamelistARRAY(names)[j];
            SV *sv = AvARRAY(frame)[j];
            if (name && PadnameLEN(name) && PadnamePV(name)[0] == '&'
                && !PadnameOUTER(name) && !PadnameIsSTATE(name)
                && sv && SvTYPE(sv) == SVt_PVCV && SvREFCNT(sv) > 1
                && CvLEXICAL((CV *)sv) && CvCLONED((CV *)sv)
                && CvWEAKOUTSIDE((CV *)sv) && CvOUTSIDE((CV *)sv) == pad->cv) {
                CvWEAKOUTSIDE_off((CV *)sv);
                SvREFCNT_inc_simple_void_NN(pad->cv);
            }
        }
        av_push(garbage, MUTABLE_SV(frame));
    }
    PadnamelistREFCNT_dec(names);
    Safefree(PadlistARRAY(list));
    Safefree(list);
    Safefree(pad);
    if (destroying)
        SvREFCNT_dec_NN(garbage);
    else {
        av_clear(garbage);
        LEAVE_SCOPE(oldsave);
    }
}

static void
S_generator_free_pads(pTHX_ PERL_GENERATOR *generator)
{
    while (generator->pads) {
        SUSPENDED_PAD *pad = generator->pads;
        generator->pads = pad->next;
        S_suspended_pad_restore(aTHX_ pad);
        S_suspended_pad_free(aTHX_ pad);
    }
}

static SUSPENDED_PAD *
S_generator_own_pad(pTHX_ PERL_GENERATOR *generator, CV *cv, I32 base)
{
    PADLIST *outside = CvPADLIST(cv);
    PADLIST *owned;
    SUSPENDED_PAD *pad;
    const I32 depth = CvDEPTH(cv);
    SSize_t i;
    assert(base >= 0 && base < depth);
    Newxz(pad, 1, SUSPENDED_PAD);
    Newx(owned, 1, PADLIST);
    *owned = *outside;
    PadlistMAX(owned) = depth;
    Newxz(PadlistARRAY(owned), depth + 1, PAD *);
    PadlistNAMES(owned) = PadnamelistREFCNT_inc(PadlistNAMES(outside));

    /* Keep live pad AVs intact. Only the spare recursion frames are new.
     * The outside padlist keeps its identity for callers below this owner. */
    for (i = 1; i <= depth; ++i) {
        PAD *frame = PadlistARRAY(outside)[i];
        if (i > base) {
            PadlistARRAY(owned)[i] = frame;
            PadlistARRAY(outside)[i] = pad_clone_frame(outside, frame, TRUE);
        }
        else
            PadlistARRAY(owned)[i] = pad_clone_frame(outside, frame, TRUE);
    }
    pad->cv = (CV *)SvREFCNT_inc_simple_NN(cv);
    pad->private_padlist = owned;
    pad->outside_padlist = outside;
    pad->private_depth = depth;
    pad->outside_depth = base;
    pad->installed = TRUE;
    pad->live = TRUE;
    pad->next = generator->pads;
    generator->pads = pad;
    S_suspended_pad_link(aTHX_ pad);
    CvPADLIST_set(cv, owned);
    return pad;
}

static void
S_generator_park_pads(pTHX_ PERL_GENERATOR *generator)
{
    SUSPENDED_PAD *pad;
    SUSPENDED_PAD **link;
    I32 i;
    const I32 oldsave = PL_savestack_ix;
    SAVEBOOL(generator->pads_switching);
    generator->pads_switching = TRUE;
    for (pad = generator->pads; pad; pad = pad->next)
        pad->live = FALSE;
    for (i = 0; i <= cxstack_ix; ++i) {
        PERL_CONTEXT *cx = &cxstack[i];
        CV *cv;
        if (CxTYPE(cx) != CXt_SUB)
            continue;
        cv = cx->blk_sub.cv;
        if (CvISXSUB(cv) || !CvPADLIST(cv))
            continue;
        for (pad = generator->pads; pad && pad->cv != cv; pad = pad->next)
            NOOP;
        if (!pad)
            pad = S_generator_own_pad(aTHX_ generator, cv, cx->blk_sub.olddepth);
        pad->live = TRUE;
    }
    /* Release completed activations while the private context and its
     * exception guard are still active. No callbacks run after detaching. */
    link = &generator->pads;
    while (*link) {
        pad = *link;
        if (pad->live) {
            link = &pad->next;
            continue;
        }
        *link = pad->next;
        S_suspended_pad_restore(aTHX_ pad);
        S_suspended_pad_free(aTHX_ pad);
    }
    for (pad = generator->pads; pad; pad = pad->next) {
        S_suspended_pad_unlink(aTHX_ pad);
        S_suspended_pad_link(aTHX_ pad);
    }
    if (generator->yield_pending)
        local_bindings_check(oldsave, generator->environment.rsgv);
    SV * const match_state = generator->yield_pending
        ? S_execution_matches_prepare(aTHX_ FALSE) : NULL;
    if (!local_bindings_park(&generator->local_bindings,
                             generator->environment.rsgv)) {
        if (generator->yield_pending)
            PERL_THROW_ERROR_ITERATOR_GENERATOR_LOCALIZATION_UNSUPPORTED();
        PERL_THROW_ERROR_ITERATOR_GENERATOR_CONTINUATION_UNAVAILABLE();
    }
    if (generator->yield_pending) {
        S_execution_matches_park(aTHX_ match_state);
        if (generator->match_state)
            sv_2mortal(generator->match_state);
        generator->match_state = SvREFCNT_inc(match_state);
    }
    S_generator_restore_pads(aTHX_ generator);
    LEAVE_SCOPE(oldsave);
}

static int
S_iterator_magic_free(pTHX_ SV *sv, MAGIC *mg)
{
    PERL_ITERATOR * const iterator = (PERL_ITERATOR *)mg->mg_ptr;
    PERL_UNUSED_ARG(sv);
    if (iterator) {
        Safefree(iterator);
        mg->mg_ptr = NULL;
    }
    return 0;
}

#ifdef USE_ITHREADS
static int
S_iterator_magic_dup(pTHX_ MAGIC *mg, CLONE_PARAMS *param)
{
    PERL_ITERATOR *copy;
    PERL_UNUSED_CONTEXT;
    PERL_UNUSED_ARG(param);
    Newx(copy, 1, PERL_ITERATOR);
    Copy(mg->mg_ptr, copy, 1, PERL_ITERATOR);
    mg->mg_ptr = (char *)copy;
    return 0;
}
#endif

static MGVTBL S_iterator_magic = {
    0, 0, 0, 0, S_iterator_magic_free,
    0,
#ifdef USE_ITHREADS
    S_iterator_magic_dup,
#else
    0,
#endif
    0
};

static PERL_ITERATOR *
S_iterator_from_sv(pTHX_ SV *sv)
{
    MAGIC *mg;

    if (sv && SvROK(sv))
        sv = SvRV(sv);
    if (!sv || SvTYPE(sv) != SVt_PVCV)
        return NULL;
    mg = mg_findext(sv, PERL_MAGIC_ext, &S_iterator_magic);
    return mg ? (PERL_ITERATOR *)mg->mg_ptr : NULL;
}

static bool
S_iterator_is_generator(pTHX_ SV *sv)
{
    if (sv && SvROK(sv))
        sv = SvRV(sv);
    return sv && SvTYPE(sv) == SVt_PVCV && CvISXSUB((CV *)sv)
        && CvXSUB((CV *)sv) == S_generator_xsub
        && (PERL_GENERATOR *)CvXSUBANY((CV *)sv).any_ptr
        && ((PERL_GENERATOR *)CvXSUBANY((CV *)sv).any_ptr)->magic
                                                        == PERL_GENERATOR_MAGIC;
}

static PERL_ITERATOR_STATE
S_iterator_state(pTHX_ SV *sv)
{
    PERL_ITERATOR * const iterator = S_iterator_from_sv(aTHX_ sv);
    if (iterator && iterator->magic == PERL_ITERATOR_MAGIC)
        return iterator->state;
    if (S_iterator_is_generator(aTHX_ sv)) {
        PERL_GENERATOR *generator;
        if (sv && SvROK(sv))
            sv = SvRV(sv);
        generator = (PERL_GENERATOR *)CvXSUBANY((CV *)sv).any_ptr;
        switch (generator->state) {
        case PERL_GENERATOR_EXHAUSTED:
            return PERL_ITERATOR_COMPLETED;
        case PERL_GENERATOR_FAILED:
            return PERL_ITERATOR_FAILED;
        default:
            return PERL_ITERATOR_RUNNING;
        }
    }
    return PERL_ITERATOR_INVALID;
}

bool
Perl_is_iter_adapter(pTHX_ SV *sv)
{
    PERL_ARGS_ASSERT_IS_ITER_ADAPTER;
    return sv && !SvGMAGICAL(sv) && SvROK(sv) && SvTYPE(SvRV(sv)) == SVt_PVCV
        && mg_findext(SvRV(sv), PERL_MAGIC_ext, &S_iter_adapter_magic);
}

/* A for loop over iter() does not call the adapter which iter() returned.
 * It draws on the adapter's source itself, which is most of what such a
 * loop used to cost. iter_create() leaves what that needs on the adapter's
 * magic: the source, references to the buffer of values not yet handed out
 * and to the flag for the source having ended, what kind of source it is,
 * and the stop value. */
#define ITER_STATE_SOURCE   0
#define ITER_STATE_PENDING  1
#define ITER_STATE_DONE     2
#define ITER_STATE_KIND     3
#define ITER_STATE_STOP     4

#define ITER_SOURCE_GENERATOR   1   /* a generator, resumed as one */
#define ITER_SOURCE_LIFECYCLE   2   /* says for itself when it has ended */
#define ITER_SOURCE_METHOD      4   /* stepped through its CALL method */
#define ITER_SOURCE_STOP        8   /* a stop value ends the sequence */

/* A plain callable with a stop value gives one item per call. Anything
 * else can return several. */
#define ITER_SOURCE_GIMME(kind) \
    (((kind) & (ITER_SOURCE_LIFECYCLE|ITER_SOURCE_STOP)) == ITER_SOURCE_STOP \
        ? G_SCALAR : G_LIST)

/* An iterator carries up to three lists of values in its magic: items
 * which no consumer has taken yet, its result, and what step() last
 * produced. Magic keeps them with the iterator when a thread copies it. */

/* The list kept under vtbl, or NULL. */
static AV *
S_iterator_list(pTHX_ CV *iterator, const MGVTBL *vtbl)
{
    MAGIC * const mg = mg_findext(MUTABLE_SV(iterator), PERL_MAGIC_ext, vtbl);

    return mg ? MUTABLE_AV(mg->mg_obj) : NULL;
}

/* Keep list in place of what was there. A NULL list just drops that. */
static void
S_iterator_list_set(pTHX_ CV *iterator, MGVTBL *vtbl, AV *list)
{
    MAGIC * const mg = mg_findext(MUTABLE_SV(iterator), PERL_MAGIC_ext, vtbl);

    if (mg) {
        /* Freeing the old values can run code, so do that last. */
        SV * const old = mg->mg_obj;

        mg->mg_obj = MUTABLE_SV(list ? (AV *)SvREFCNT_inc_simple_NN(list)
                                     : newAV());
        SvREFCNT_dec(old);
    }
    else if (list)
        sv_magicext(MUTABLE_SV(iterator), MUTABLE_SV(list), PERL_MAGIC_ext,
                    vtbl, NULL, 0);
}

/* A mortal list of copies of count values on the argument stack, starting
 * at offset first. Copying one can run code, which can move the stack. */
static AV *
S_stack_list(pTHX_ SSize_t first, SSize_t count)
{
    AV * const list = MUTABLE_AV(sv_2mortal(MUTABLE_SV(newAV())));
    SSize_t i;

    for (i = 0; i < count; i++)
        av_push(list, newSVsv(PL_stack_base[first + i]));
    return list;
}

/* The items an iterator has returned which no consumer has taken yet. They
 * belong to the iterator, so every iter() of it continues the same stream.
 * An adapter holds its source, so holding the adapter here instead would
 * make a cycle. */
static AV *
S_iterator_items(pTHX_ CV *iterator)
{
    AV *items = S_iterator_list(aTHX_ iterator, &S_iterator_items_magic);

    if (!items) {
        items = newAV();
        S_iterator_list_set(aTHX_ iterator, &S_iterator_items_magic, items);
        SvREFCNT_dec_NN(items);
    }
    return items;
}

/* The state of an iterator and its result go together: there is none until
 * it has completed, and it is what the call which completed it returned.
 * Keep the result of one written by hand, from count values on the
 * argument stack starting at offset first. A generator keeps its own. */
static void
S_iterator_keep_result(pTHX_ SV *iterator, SSize_t first, SSize_t count)
{
    if (S_iterator_from_sv(aTHX_ iterator)
        && S_iterator_state(aTHX_ iterator) == PERL_ITERATOR_COMPLETED)
        S_iterator_list_set(aTHX_
            MUTABLE_CV(SvROK(iterator) ? SvRV(iterator) : iterator),
            &S_iterator_result_magic, S_stack_list(aTHX_ first, count));
}

SV *
Perl_iter_create(pTHX_ SV *source, SV *stop)
{
    const SSize_t base = PL_stack_sp - PL_stack_base;
    SV *adapter;
    AV *state = NULL;
    SV *items;
    I32 count;

    PERL_ARGS_ASSERT_ITER_CREATE;

    ENTER;
    SAVETMPS;
    SAVEVPTR(PL_curpm);

    /* An object which is not an iterator can say what iterating over it
     * means. Its ITER method returns the iterator to draw on, a new one
     * for each call of iter(), and everything below applies to that. */
    if (S_iterator_state(aTHX_ source) == PERL_ITERATOR_INVALID
        && sv_isobject(source)
        && gv_fetchmethod_autoload(SvSTASH(SvRV(source)), "ITER", FALSE))
    {
        PUSHMARK(PL_stack_sp);
        rpp_xpush_1(source);
        call_method("ITER", G_SCALAR);
        source = SvREFCNT_inc_simple_NN(*PL_stack_sp);
        SAVEFREESV(source);
        rpp_popfree_to(PL_stack_base + base);
    }

    /* Whether an object can be called is only known by calling it. */
    if (!stop && !(SvROK(source) && (SvTYPE(SvRV(source)) == SVt_PVCV
                                     || SvOBJECT(SvRV(source)))))
        PERL_THROW_ERROR_ITERATOR_SOURCE_NOT_CALLABLE();

    if (!get_cv("iterator::_iter", 0)) {
        save_scalar(PL_errgv);
        load_module(PERL_LOADMOD_NOIMPORT, newSVpvs("iterator"), NULL);
    }
    /* An iterator owns its buffer, so a loop which stops early leaves the
     * rest of a batch for the next iter() of it. */
    items = S_iterator_state(aTHX_ source) != PERL_ITERATOR_INVALID
        ? newRV_inc(MUTABLE_SV(S_iterator_items(aTHX_
                        MUTABLE_CV(SvROK(source) ? SvRV(source) : source))))
        : newRV_noinc(MUTABLE_SV(newAV()));
    SAVEFREESV(items);

    PUSHMARK(PL_stack_sp);
    rpp_xpush_1(source);
    count = call_pv("iterator::_iter", G_LIST);
    adapter = count ? PL_stack_base[base + 1] : &PL_sv_undef;

    /* The adapter comes with its flag for the source having ended,
     * for a loop which draws on the source itself. What the source is
     * called decides nothing here: a generator can be blessed into another
     * class, and something else into that one. See iter_direct_next(). */
    if (count == 2) {
        SV * const done = PL_stack_base[base + 2];

        /* A source which is neither a reference nor a glob is left to the
         * adapter, which refuses to call a sub by name. */
        if ((SvROK(source) || isGV_with_GP(source))
            && SvROK(done))
        {
            const bool lifecycle =
                S_iterator_state(aTHX_ source) != PERL_ITERATOR_INVALID;
            GV * const call = sv_isobject(source)
                ? gv_fetchmethod_autoload(SvSTASH(SvRV(source)), "CALL",
                                          FALSE)
                : NULL;
            const bool method = call && isGV(call);
            U32 kind = 0;

            if (lifecycle)
                kind |= ITER_SOURCE_LIFECYCLE;
            if (method)
                kind |= ITER_SOURCE_METHOD;
            else if (S_iterator_is_generator(aTHX_ source))
                kind |= ITER_SOURCE_GENERATOR;
            if (stop)
                kind |= ITER_SOURCE_STOP;

            state = newAV();
            av_push(state, newSVsv(source));
            av_push(state, newSVsv(items));
            av_push(state, newSVsv(done));
            av_push(state, newSVuv(kind));
            if (stop)
                av_push(state, newSVsv(stop));
            SAVEFREESV(MUTABLE_SV(state));
        }
    }
    if (!SvROK(adapter))
        PERL_THROW_ERROR_ITERATOR_GENERATOR_INVALID_WRAPPER();
    SAVEFREESV(SvREFCNT_inc_simple_NN(adapter));
    rpp_popfree_to(PL_stack_base + base);
    FREETMPS;
    adapter = sv_mortalcopy(adapter);
    sv_magicext(SvRV(adapter), MUTABLE_SV(state), PERL_MAGIC_ext,
                &S_iter_adapter_magic, NULL, 0);
    LEAVE;
    return adapter;
}

/* A producer which is called from C runs in a run loop of its own. If it
 * left with next, last or redo aimed at a loop outside the call, the rest
 * of that loop would run in the nested run loop, and the call here would
 * be returned to long after its frame had gone. A sort block has the same
 * problem and the same answer: a pseudo block which such an exit cannot
 * cross, so that it fails as an exit with no loop to go to.
 *
 * A producer which a task's loop calls could leave safely, but the same
 * program would then mean one thing in a task and another elsewhere. */
#define ITER_CALL_BARRIER_PUSH(gimme) \
    (void)cx_pushblock(CXt_NULL, (gimme), PL_stack_sp, PL_savestack_ix)

#define ITER_CALL_BARRIER_POP \
    STMT_START {                                    \
        PERL_CONTEXT *barrier = CX_CUR();          \
        assert(CxTYPE(barrier) == CXt_NULL);        \
        CX_LEAVE_SCOPE_AND_REFRESH(barrier);        \
        cx_popblock(barrier);                       \
        CX_POP(barrier);                            \
    } STMT_END

/* An exception is leaving the call of an iterator written by hand. The
 * iterator has failed, as a generator would have. */
static void
S_iter_call_unwound(pTHX_ void *unused)
{
    PERL_CONTEXT * const cx = CX_CUR();

    PERL_UNUSED_ARG(unused);
    assert(CxTYPE(cx) == CXt_NULL);
    if (cx->blk_iter_call.running) {
        PERL_ITERATOR * const iterator =
            S_iterator_from_sv(aTHX_ PL_stack_base[cx->blk_oldsp]);

        if (iterator)
            iterator->state = PERL_ITERATOR_FAILED;
    }
}

/* Begin a call of a source, which S_iter_call_end() ends. The source is
 * left on the argument stack beneath the barrier, where the call may be
 * suspended and the thread copied without losing track of it. */
static void
S_iter_call_begin(pTHX_ SV *source, U8 gimme, OP *retop)
{
    rpp_xpush_1(source);
    ITER_CALL_BARRIER_PUSH(gimme);
    CX_CUR()->blk_iter_call.retop = retop;
    CX_CUR()->blk_iter_call.running = TRUE;

    if (S_iterator_from_sv(aTHX_ source)) {
        SAVEDESTRUCTOR_X(S_iter_call_unwound, NULL);
        PL_savestack[PL_savestack_ix - 1].any_uv |= SAVE_DESTRUCTOR_SUSPEND_SAFE;
    }
}

/* The source has returned, and what it returned is all there is above it
 * on the argument stack. Gives the offset of the source. */
static SSize_t
S_iter_call_end(pTHX)
{
    const SSize_t base = CX_CUR()->blk_oldsp;

    CX_CUR()->blk_iter_call.running = FALSE;
    ITER_CALL_BARRIER_POP;
    return base;
}

bool
Perl_is_iter_marker(pTHX_ SV *sv)
{
    PERL_ARGS_ASSERT_IS_ITER_MARKER;
    return sv && SvTYPE(sv) >= SVt_PVMG && SvMAGIC(sv) && SvROK(sv)
        && mg_findext(sv, PERL_MAGIC_ext, &S_iter_marker_magic);
}

/* Pushes what iter() gives a list. A consumer that pulls lazily gets the
 * marker. A list assignment to a fixed set of scalars gets at most limit
 * items, so the rest stay with the iterator. Any other list gets every
 * item now. */
void
Perl_iter_push_list(pTHX_ SV *adapter, bool lazy, UV limit)
{
    PERL_ARGS_ASSERT_ITER_PUSH_LIST;

    if (lazy) {
        SV * const marker = sv_mortalcopy(adapter);
        sv_magicext(marker, NULL, PERL_MAGIC_ext, &S_iter_marker_magic,
                    NULL, 0);
        rpp_xpush_1(marker);
        return;
    }

    for (UV pulled = 0; !limit || pulled < limit; pulled++) {
        SV * const value = iter_next(adapter);
        if (!value)
            break;
        rpp_xpush_1(value);
    }
}

/* A NULL result means completion. A yielded undef is an ordinary SV.
 * Keep the producer's temporaries and regex captures inside this call. */
static SV *
S_iter_call_adapter(pTHX_ SV *adapter)
{
    const SSize_t base = PL_stack_sp - PL_stack_base;
    SV *value = NULL;
    I32 count;

    ENTER;
    SAVETMPS;
    ITER_CALL_BARRIER_PUSH(G_LIST);
    PUSHMARK(PL_stack_sp);
    count = call_sv(adapter, G_LIST);
    ITER_CALL_BARRIER_POP;
    if (count) {
        value = *PL_stack_sp;
        SAVEFREESV(SvREFCNT_inc_simple_NN(value));
    }
    rpp_popfree_to(PL_stack_base + base);
    FREETMPS;
    if (value)
        value = sv_mortalcopy(value);
    LEAVE;
    return value;
}

/* The next item for a consumer which cannot suspend, or NULL at the end. */
SV *
Perl_iter_next(pTHX_ SV *adapter)
{
    PERL_ARGS_ASSERT_ITER_NEXT;
    return iter_direct_pull(adapter, NULL);
}


void
Perl_process_state_save(pTHX_ PERL_PROCESS_STATE *state)
{
    PERL_ARGS_ASSERT_PROCESS_STATE_SAVE;
#define PERLVAR(prefix,var,type)
#define PERLVARA(prefix,var,n,type)
#define PERLVARI(prefix,var,type,init)
#define PERLVARIC(prefix,var,type,init)
#define PERLVARCTX(prefix,var,type) \
    state->context.prefix##var = PL_##var;
#define PERLVARCTXI(prefix,var,type,init) PERLVARCTX(prefix,var,type)
#include "intrpvar.h"
#undef PERLVAR
#undef PERLVARA
#undef PERLVARI
#undef PERLVARIC
#undef PERLVARCTX
#undef PERLVARCTXI
}

void
Perl_process_state_restore(pTHX_ const PERL_PROCESS_STATE *state)
{
    PERL_ARGS_ASSERT_PROCESS_STATE_RESTORE;
#define PERLVAR(prefix,var,type)
#define PERLVARA(prefix,var,n,type)
#define PERLVARI(prefix,var,type,init)
#define PERLVARIC(prefix,var,type,init)
#define PERLVARCTX(prefix,var,type) \
    PL_##var = state->context.prefix##var;
#define PERLVARCTXI(prefix,var,type,init) PERLVARCTX(prefix,var,type)
#include "intrpvar.h"
#undef PERLVAR
#undef PERLVARA
#undef PERLVARI
#undef PERLVARIC
#undef PERLVARCTX
#undef PERLVARCTXI
}

void
Perl_process_state_capture(pTHX_ PERL_PROCESS_STATE *state)
{
    PERL_ARGS_ASSERT_PROCESS_STATE_CAPTURE;
    process_state_save(state);
}

static int
S_process_scheduler_boundary(pTHX_ OP *nextop, void *data)
{
    PERL_PROCESS_SCHEDULER * const scheduler = (PERL_PROCESS_SCHEDULER *)data;

    if (!nextop) {
        scheduler->done[scheduler->current] = TRUE;
        return PERL_RUNOPS_BOUNDARY_YIELD;
    }

    scheduler->boundaries++;
    scheduler->total_boundaries++;
    return scheduler->boundaries >= scheduler->quantum
        ? PERL_RUNOPS_BOUNDARY_YIELD : 0;
}

int
Perl_process_scheduler_run(pTHX_ PERL_PROCESS_SCHEDULER *scheduler)
{
    PERL_PROCESS_STATE caller_state;
    runops_proc_t old_runops = PL_runops;
    runops_boundary_proc_t old_hook = PL_runops_boundary_hook;
    void * const old_data = PL_runops_boundary_data;
    U8 i;
    bool all_done;

    PERL_ARGS_ASSERT_PROCESS_SCHEDULER_RUN;
    if (!scheduler->states || !scheduler->done || !scheduler->count
        || !scheduler->max_boundaries || scheduler->quantum == 0)
        return -1;

    process_state_save(&caller_state);
    scheduler->failure = 0;
    scheduler->boundaries = 0;
    scheduler->total_boundaries = 0;
    PL_runops = S_runops_with_boundary;

    do {
        all_done = TRUE;
        for (i = 0; i < scheduler->count; i++) {
            if (scheduler->done[i])
                continue;

            all_done = FALSE;
            scheduler->current = i;
            scheduler->boundaries = 0;
            process_state_restore(&scheduler->states[i]);
            if (!PL_op) {
                scheduler->done[i] = TRUE;
                continue;
            }
            PL_runops_boundary_hook = S_process_scheduler_boundary;
            PL_runops_boundary_data = scheduler;
            PL_runops(aTHX);
            process_state_save(&scheduler->states[i]);

            if (scheduler->total_boundaries >= scheduler->max_boundaries
                && !scheduler->done[i]) {
                scheduler->failure = 1;
                break;
            }
        }
    } while (!all_done && !scheduler->failure);

    PL_runops_boundary_hook = old_hook;
    PL_runops_boundary_data = old_data;
    PL_runops = old_runops;
    process_state_restore(&caller_state);
    return scheduler->failure ? -1 : 0;
}

PERL_GENERATOR *
Perl_generator_new(pTHX_ CV *body)
{
    PERL_GENERATOR *generator;
    AV *snapshot;
    SSize_t next = 0;
    const I32 floor = PL_savestack_ix;

    PERL_ARGS_ASSERT_GENERATOR_NEW;
    /* Creator magic can call Perl, throw, or clone the interpreter. Keep
     * every fallible snapshot under typed save-stack ownership before
     * allocating an execution record which cannot be cloned. */
    snapshot = newAV();
    SAVEFREESV(snapshot);
    av_extend(snapshot, 9);
    av_push(snapshot, SvREFCNT_inc(MUTABLE_SV(body)));
    av_push(snapshot, newSVsv(GvSV(PL_defgv)
                              ? GvSV(PL_defgv) : &PL_sv_undef));
    av_push(snapshot, MUTABLE_SV(newAV()));
    av_push(snapshot, newSV(0));
    av_push(snapshot, newSV(0));
    {
        GV * const rsgv = gv_fetchpvs("/", GV_ADD | GV_NOTQUAL, SVt_PV);
        SV *irs;
        av_push(snapshot, SvREFCNT_inc(MUTABLE_SV(rsgv)));
        irs = newSVsv(GvSVn(rsgv));
        av_push(snapshot, irs);
        sv_magic(irs, MUTABLE_SV(rsgv), PERL_MAGIC_sv, "/", 0);
    }
    av_push(snapshot, newSVsv(PL_rs));
    av_push(snapshot, MUTABLE_SV(hv_copy_hints_hv(GvHV(PL_hintgv))));
    av_push(snapshot, SvREFCNT_inc(MUTABLE_SV(PL_defoutgv)));

    Newxz(generator, 1, PERL_GENERATOR);
    generator->magic = PERL_GENERATOR_MAGIC;
#define TAKE_SNAPSHOT(field, type) STMT_START {                 \
    generator->field = (type)AvARRAY(snapshot)[next];           \
    AvARRAY(snapshot)[next++] = NULL;                          \
} STMT_END
    TAKE_SNAPSHOT(body, CV *);
    TAKE_SNAPSHOT(defsv, SV *);
    TAKE_SNAPSHOT(defav, AV *);
    TAKE_SNAPSHOT(errsv, SV *);
    TAKE_SNAPSHOT(errorobj, SV *);
    TAKE_SNAPSHOT(environment.rsgv, GV *);
    TAKE_SNAPSHOT(environment.irs, SV *);
    TAKE_SNAPSHOT(environment.rs, SV *);
    TAKE_SNAPSHOT(environment.hinthv, HV *);
    TAKE_SNAPSHOT(environment.defoutgv, GV *);
#undef TAKE_SNAPSHOT
    {
        PERL_GENERATOR_ENVIRONMENT * const environment = &generator->environment;
        environment->hints = PL_hints;
        environment->hints_hash = cophh_copy(CopHINTHASH_get(&PL_compiling));
        environment->features = PL_compiling.cop_features;
        environment->prevailing_version = PL_prevailing_version;
        environment->runops = PL_runops;
        environment->sig_local_owner = TRUE;
    }
    generator->invoke.op_ppaddr = PL_ppaddr[OP_ENTERSUB];
    generator->invoke.op_type = OP_ENTERSUB;
    generator->invoke.op_flags = OPf_STACKED | OPf_WANT_SCALAR;
    generator->state = PERL_GENERATOR_NEW;
    LEAVE_SCOPE(floor);
    return generator;
}

/* Freeing a generator frees whatever its frames and closures held. When
 * that was the last reference to another generator, it is freed from inside
 * the first free, on the same C stack. A chain of generators which delegate
 * to each other can be many thousands long, so only so many frees nest. The
 * innermost one allowed puts those it reaches in a queue and frees them
 * itself, one after another, before it returns.
 *
 * The program sees no difference but the order in which some cleanup runs.
 * The wrapper is gone either way, and the queue is empty by the time the
 * outermost free returns. A destructor counts its own frees, so that a
 * generator it drops is gone when it expects. See S_curse() in sv.c. */
#define GENERATOR_FREE_MAX_DEPTH 32

static int
S_generator_magic_free(pTHX_ SV *sv, MAGIC *mg)
{
    struct perl_generator_frees * const frees = &PL_generator_frees;
    PERL_GENERATOR *generator = (PERL_GENERATOR *)mg->mg_ptr;
    const I32 depth = frees->depth;
    bool exiting;

    if (!generator)
        return 0;
    mg->mg_ptr = NULL;
    CvXSUBANY(MUTABLE_CV(sv)).any_ptr = NULL;

    if (depth >= GENERATOR_FREE_MAX_DEPTH) {
        /* Cleanup code which runs before this one's turn can reach the
         * generators it was linked to, which are free of it now. */
        S_chain_unlink(aTHX_ generator);
        assert(!generator->free_next);
        if (frees->first)
            frees->last->free_next = generator;
        else
            frees->first = generator;
        frees->last = generator;
        return 0;
    }

    frees->depth = depth + 1;
    exiting = S_generator_free(aTHX_ generator, NULL);
    if (depth + 1 == GENERATOR_FREE_MAX_DEPTH) {
        while ((generator = frees->first)) {
            frees->first = generator->free_next;
            /* An exit waits for the whole queue. */
            if (S_generator_free(aTHX_ generator, NULL))
                exiting = TRUE;
        }
    }
    frees->depth = depth;
    if (exiting) {
        /* The wrapper is part-way through being freed, and so is whatever
         * held it, so leave the exit to the outermost free. A destructor
         * which exits is treated the same way. See S_curse() in sv.c. */
        if (PL_sv_free_depth)
            PL_destroy_exit_pending = TRUE;
        else
            my_exit_jump();
    }
    return 0;
}

static MGVTBL S_generator_magic = {
    0, 0, 0, 0, S_generator_magic_free,
    0, 0, 0
};

/* A generator's saved Perl stack belongs to the interpreter that created
 * it. We cannot copy that continuation into a new thread. */
static XS(XS_generator_clone_skip)
{
    dXSARGS;
    if (items != 1)
        croak_xs_usage(cv, "class");
    XSRETURN_YES;
}

static void
S_generator_xsub(pTHX_ CV *cv)
{
    dXSARGS;
    PERL_GENERATOR * const generator =
        (PERL_GENERATOR *)XSANY.any_ptr;
    AV *args;
    I32 i;

    if (!generator || generator->magic != PERL_GENERATOR_MAGIC)
        PERL_THROW_ERROR_ITERATOR_GENERATOR_INVALID_WRAPPER();
    if (S_chain_holds(aTHX_ generator))
        PERL_THROW_ERROR_ASYNC_RELAY_BUSY();
    /* Argument cleanup can drop the caller's last wrapper reference. */
    SAVEFREESV(SvREFCNT_inc_simple_NN(cv));
    if (generator->pads_switching)
        PERL_THROW_ERROR_ITERATOR_GENERATOR_NO_SUSPENDED_CONTINUATION();
    if (generator->state == PERL_GENERATOR_EXHAUSTED
        || generator->state == PERL_GENERATOR_FAILED
        || (generator->state != PERL_GENERATOR_NEW && !generator->captured)) {
        generator_resume(generator, NULL);
        XSRETURN_EMPTY;
    }
    args = newAV();
    for (i = 0; i < items; i++)
        av_push(args, SvREFCNT_inc_simple(ST(i)));
    /* The loop of the generator which made this call may be able to enter
     * this one itself. It then supplies the values, at the op after the
     * call, and nothing is returned from here. */
    if (S_chain_call(aTHX_ generator, args)) {
        /* Keep the wrapper for as long as the caller's statement lasts. */
        sv_2mortal(SvREFCNT_inc_simple_NN(MUTABLE_SV(cv)));
        XSRETURN_EMPTY;
    }
    /* It is waiting for a task, or has ceded. Only a task can wait with
     * it, and only from a call its own loop can enter. */
    if (generator->state == PERL_GENERATOR_YIELDED
        && (generator->awaiting || generator->ceding)) {
        SvREFCNT_dec_NN(MUTABLE_SV(args));
        PERL_THROW_ERROR_ASYNC_GENERATOR_ADAPTER_REQUIRED();
    }
    if (!generator_resume(generator, args)) {
        SSize_t i;
        AV * const result = generator->result;
        if (GIMME_V == G_SCALAR) {
            if (!result || AvFILLp(result) < 0)
                XSRETURN_EMPTY;
            ST(0) = sv_mortalcopy(*av_fetch(result, 0, 0));
            XSRETURN(1);
        }
        if (!result)
            XSRETURN_EMPTY;
        EXTEND(SP, AvFILLp(result) + 1);
        for (i = 0; i <= AvFILLp(result); i++)
            ST(i) = sv_mortalcopy(*av_fetch(result, i, 0));
        XSRETURN(AvFILLp(result) + 1);
    }
    {
        SSize_t i;
        AV * const values = generator->values;
        const SSize_t count = values ? AvFILLp(values) + 1 : 0;
        if (GIMME_V == G_SCALAR) {
            if (!count)
                XSRETURN_EMPTY;
            ST(0) = sv_mortalcopy(*av_fetch(values, 0, 0));
            XSRETURN(1);
        }
        if (GIMME_V == G_VOID)
            XSRETURN_EMPTY;
        EXTEND(SP, count);
        for (i = 0; i < count; i++)
            ST(i) = sv_mortalcopy(*av_fetch(values, i, 0));
        XSRETURN(count);
    }
}

SV *
Perl_generator_wrap(pTHX_ CV *body)
{
    CV *wrapper;
    PERL_GENERATOR *generator;
    SV *reference;

    PERL_ARGS_ASSERT_GENERATOR_WRAP;
    generator = generator_new(body);
    wrapper = newXS_flags(NULL, S_generator_xsub, __FILE__, NULL, 0);
    CvXSUBANY(wrapper).any_ptr = generator;
    sv_magicext(MUTABLE_SV(wrapper), NULL, PERL_MAGIC_ext,
                &S_generator_magic, (char *)generator, 0);
    reference = sv_2mortal(newRV_noinc(MUTABLE_SV(wrapper)));
    sv_bless(reference, gv_stashpvs("generator", GV_ADD));
    return reference;
}

SV *
Perl_async_wrap(pTHX_ CV *body)
{
    CV *wrapper;
    PERL_ARGS_ASSERT_ASYNC_WRAP;
    wrapper = newXS_flags(NULL, S_async_factory, CvFILE(body), NULL, XS_DYNAMIC_FILENAME);
    /* This existing CV ownership flag also makes interpreter cloning retain
     * the cloned body, rather than a pointer into the parent interpreter. */
    CvXSUBANY(wrapper).any_sv = SvREFCNT_inc(MUTABLE_SV(body));
    CvREFCOUNTED_ANYSV_on(wrapper);
    CvASYNC_on(wrapper);
    CvFLAGS(wrapper) |= CvFLAGS(body) & (CVf_IsMETHOD | PERL_CVf_MULTISUB);
    CvSTASH_set(wrapper, CvSTASH(body));
    if (SvPOK(body))
        sv_setpvn(MUTABLE_SV(wrapper), SvPVX(body), SvCUR(body));
    return sv_2mortal(newRV_noinc(MUTABLE_SV(wrapper)));
}

void
Perl_async_check_name(pTHX_ OP *nameop)
{
    STRLEN length;
    const char *name, *end, *part;
    PERL_ARGS_ASSERT_ASYNC_CHECK_NAME;
    if (nameop->op_type != OP_CONST)
        return;
    name = SvPV(cSVOPx(nameop)->op_sv, length);
    end = name + length;
    part = name;
    while (name < end) {
        if (*name == ':' || *name == '\'')
            part = name + 1;
        name++;
    }
    length = end - part;
    /* Phase subs can run during compilation. Automatic destruction ignores
     * returned tasks and needs synchronous cleanup. Reject both kinds before
     * newATTRSUB can register their hooks. */
    if (memEQs(part, length, "BEGIN") || memEQs(part, length, "UNITCHECK")
        || memEQs(part, length, "CHECK") || memEQs(part, length, "INIT")
        || memEQs(part, length, "END") || memEQs(part, length, "DESTROY")
        || memEQs(part, length, "TEARDOWN"))
        PERL_THROW_ERROR_ASYNC_DECLARATION_UNSUPPORTED();
}

CV *
Perl_async_lexical_factory(pTHX_ CV *target, CV *body)
{
    PERL_ARGS_ASSERT_ASYNC_LEXICAL_FACTORY;
    /* Keep the lexical name in its original pad slot. The factory owns a
     * separate Perl body, so normal closure cloning can bind its captures
     * without adding a Perl wrapper frame or recreating state variables. */
    cv_undef(target);
    if (CvOUTSIDE(target) && !CvWEAKOUTSIDE(target))
        SvREFCNT_dec(CvOUTSIDE(target));
    CvOUTSIDE(target) = NULL;
    CvWEAKOUTSIDE_off(target);
    CvISXSUB_on(target);
    CvXSUB(target) = S_async_factory;
    CvXSUBANY(target).any_sv = SvREFCNT_inc(MUTABLE_SV(body));
    CvREFCOUNTED_ANYSV_on(target);
#ifndef MULTIPLICITY
    CvHSCXT(target) = &PL_stack_sp;
#else
    PoisonPADLIST(target);
#endif
    CvASYNC_on(target);
    CvLEXICAL_on(target);
    CvFLAGS(target) |= CvFLAGS(body) & (CVf_CLONE | CVf_CLONED);
    CvFLAGS(target) |= CvFLAGS(body) & CVf_IsMETHOD;
    CvNAME_HEK_set(target, share_hek_hek(CvNAME_HEK(body)));
    CvFILE(target) = savepv(CvFILE(body));
    CvDYNFILE_on(target);
    CvSTASH_set(target, CvSTASH(body));
    CvOUTSIDE(target) = CvOUTSIDE(body);
    CvOUTSIDE_SEQ(target) = CvOUTSIDE_SEQ(body);
    if (CvWEAKOUTSIDE(body))
        CvWEAKOUTSIDE_on(target);
    else
        SvREFCNT_inc(CvOUTSIDE(target));
    if (SvPOK(body)) {
        sv_setpvn(MUTABLE_SV(target), SvPVX(body), SvCUR(body));
        if (SvUTF8(body))
            SvUTF8_on(target);
        else
            SvUTF8_off(target);
    }
    return target;
}

void
Perl_async_install(pTHX_ CV *target, CV *body, GV *gv)
{
    PERL_ARGS_ASSERT_ASYNC_INSTALL;
    /* The compiler has parked an undefined stub's pad and outside links.
     * Preserve its identity and magic, including an installed call checker. */
    assert(!CvISXSUB(target) && !CvROOT(target) && !CvPADLIST(target));
    assert(!CvSTART(target) && !CvOUTSIDE(target) && !CvFILE(target));
    CvFLAGS(target) &= CVf_CVGV_RC | CVf_HasNAME_HEK;
    CvFLAGS(target) |= CvFLAGS(body)
        & (CVf_IsMETHOD | CVf_NOWARN_AMBIGUOUS | CVf_NODEBUG | PERL_CVf_ASYNC);
    CvISXSUB_on(target);
    CvXSUB(target) = S_async_factory;
    CvXSUBANY(target).any_sv = SvREFCNT_inc(MUTABLE_SV(body));
    CvREFCOUNTED_ANYSV_on(target);
#ifndef MULTIPLICITY
    CvHSCXT(target) = &PL_stack_sp;
#else
    PoisonPADLIST(target);
#endif
    CvGV_set(target, gv);
    CvSTASH_set(target, CvSTASH(body));
    CvFILE(target) = savepv(CvFILE(body));
    CvDYNFILE_on(target);
    if (SvPOK(body)) {
        sv_setpvn(MUTABLE_SV(target), SvPVX(body), SvCUR(body));
        if (SvUTF8(body))
            SvUTF8_on(target);
        else
            SvUTF8_off(target);
    }
    else {
        SvPOK_off(target);
        SvUTF8_off(target);
    }
}

void
Perl_async_install_multi(pTHX_ CV *body, SV *name)
{
    STRLEN length;
    const char * const fullname = SvPV(name, length);
    GV * const gv = gv_fetchsv(name, GV_NOADD_NOINIT, SVt_PVCV);
    CV * const reserved = GvCV(gv);
    CV *wrapper;
    PERL_ARGS_ASSERT_ASYNC_INSTALL_MULTI;
    /* newXS reuses the group's empty reservation. Replacing the glob's CV
     * would leave early code references calling the raw dispatch body. */
    assert(CvMULTISUB(reserved) && !CvROOT(reserved) && !CvISXSUB(reserved));
    GvASSUMECV_off(gv);
    wrapper = newXS_len_flags(fullname, length, S_async_factory, CvFILE(body),
        NULL, NULL, XS_DYNAMIC_FILENAME | (SvUTF8(name) ? SVf_UTF8 : 0));
    assert(wrapper == reserved);
    PERL_UNUSED_VAR(reserved);
    CvXSUBANY(wrapper).any_sv = SvREFCNT_inc(MUTABLE_SV(body));
    CvREFCOUNTED_ANYSV_on(wrapper);
    CvASYNC_on(wrapper);
    CvMULTISUB_on(wrapper);
    CvFLAGS(wrapper) |= CvFLAGS(body) & CVf_IsMETHOD;
    CvSTASH_set(wrapper, CvSTASH(body));
    gv_method_changed(gv);
}

void
Perl_async_load(pTHX)
{
    I32 floor;
    PERL_ARGS_ASSERT_ASYNC_LOAD;
    if (get_cv("XPerl::Task::_run", 0))
        return;
    floor = PL_savestack_ix;
    /* Loading the driver is an implementation detail of task creation.
     * A successful load must not clear the caller's existing exception. */
    save_scalar(PL_errgv);
    save_scalar(PL_errorobjgv);
    load_module(PERL_LOADMOD_NOIMPORT, newSVpvs("XPerl::Task"), NULL, NULL);
    LEAVE_SCOPE(floor);
}

static AV *
S_async_callsite(pTHX)
{
    const COP *source;
    AV *site;
    SV *hint;
    if (!PL_curcop)
        return NULL;
    source = PL_op
        ? closest_cop(PL_curcop, OpSIBLING(PL_curcop), PL_op, FALSE) : PL_curcop;
    if (!source)
        source = PL_curcop;
    /* Keep diagnostic metadata, not the caller's optree or package. Either
     * can disappear before dispatch starts. An absent language hint must
     * keep using the mutable render default rather than the driver's hint. */
    site = MUTABLE_AV(sv_2mortal(MUTABLE_SV(newAV())));
    av_push(site, newSVpv(OutCopFILE(source), 0));
    av_push(site, newSVuv(CopLINE(source)));
    hint = cop_hints_fetch_pvs(source, PERL_DIAGPACK_HINT_KEY, 0);
    av_push(site, newSVuv(hint && SvIOK(hint) ? SvUV(hint) : 0));
    return site;
}

static SV *S_tc_new(pTHX_ SV *fiber, SV *args);
static void S_tc_detach(pTHX_ SV *task_ref);

static XS(S_async_factory)
{
    dXSARGS;
    CV * const body = MUTABLE_CV(CvXSUBANY(cv).any_sv);
    SV *fiber;
    AV *args;
    I32 i;
    AV * const callsite = CvMULTISUB(body) ? S_async_callsite(aTHX) : NULL;
    SV *task;
    PUTBACK;
    /* Free this call's temporaries before returning. A caller that awaits
     * the task suspends in the middle of its statement, and its pending
     * temporaries would otherwise keep a copy of every argument, including
     * the invocant, alive for as long as it waits. */
    ENTER;
    SAVETMPS;
    /* Snapshotting the creator's environment can run magic. Keep the
     * selected receiver before that code can reassign the caller's scalar. */
    SV * const invocant = items && CvIsMETHOD(body)
        ? sv_2mortal(newSVsv(ST(0))) : NULL;
    async_load();
    SAVEI32(PL_sig_hold);
    ++PL_sig_hold;
    fiber = generator_wrap(body);
    PERL_GENERATOR * const generator =
        (PERL_GENERATOR *)CvXSUBANY(MUTABLE_CV(SvRV(fiber))).any_ptr;
    OP * const consumer = PL_op->op_next;
    /* await and run each take one handle. For a direct async call the
     * surrounding expression supplies the context for the body. */
    generator->async_context = consumer
        && (consumer->op_type == OP_AWAIT || consumer->op_type == OP_ASYNC_RUN)
        && cUNOPx(consumer)->op_first == PL_op
        ? OP_GIMME(consumer, block_gimme()) : GIMME_V;
    generator->callsite
        = MUTABLE_AV(SvREFCNT_inc(MUTABLE_SV(callsite)));
    sv_bless(fiber, gv_stashpvs("XPerl::_Fiber", GV_ADD));
    args = newAV();
    sv_2mortal(MUTABLE_SV(args));
    for (i = 0; i < items; i++) {
        /* Dispatch has selected a method for this object. Reassigning the
         * caller's scalar must not change that pending call's invocant. */
        av_push(args, SvREFCNT_inc(i == 0 && invocant ? invocant : ST(i)));
    }
    task = S_tc_new(aTHX_ fiber, sv_2mortal(newRV_inc(MUTABLE_SV(args))));
    /* The call site decides whether this task's failures are reported. */
    if (!ckWARN_d(WARN_ASYNC))
        S_tc_detach(aTHX_ task);
    SvREFCNT_inc_simple_void_NN(task);
    FREETMPS;
    LEAVE;
    ST(0) = sv_2mortal(task);
    XSRETURN(1);
}

/* Most tasks return one value. A private marker on the saved AV lets a
 * race forward any other number of values through the same scheduler slot.
 * An ordinary array reference returned by user code stays a single value. */
static MGVTBL S_async_values_magic;

static AV *
S_async_values(pTHX_ SV *value)
{
    return SvROK(value) && SvTYPE(SvRV(value)) == SVt_PVAV
        && SvMAGICAL(SvRV(value))
        && mg_findext(SvRV(value), PERL_MAGIC_ext, &S_async_values_magic)
        ? MUTABLE_AV(SvRV(value)) : NULL;
}

static void
S_async_push_result(pTHX_ SV *value, U8 context)
{
    AV * const values = S_async_values(aTHX_ value);
    if (context == G_VOID)
        return;
    if (!values)
        rpp_xpush_1(value);
    else if (context == G_SCALAR)
        rpp_xpush_1(AvFILLp(values) < 0 ? &PL_sv_undef
                    : sv_mortalcopy(AvARRAY(values)[AvFILLp(values)]));
    else {
        for (SSize_t i = 0; i <= AvFILLp(values); i++)
            rpp_xpush_1(sv_mortalcopy(AvARRAY(values)[i]));
    }
}

static XS(S_task_result_values)
{
    dXSARGS;
    if (items != 1)
        croak_xs_usage(cv, "value");
    SV * const value = sv_mortalcopy(ST(0));
    rpp_popfree_1();
    S_async_push_result(aTHX_ value, GIMME_V);
}

/* Run a task's fiber until it next suspends or ends, and report how it
 * stopped: 0 with its result, 1 with a yielded value, 2 with the task it
 * awaits, or 3 for a cede. The arguments are what the suspended op is to
 * receive, and the exception, if defined, is raised there instead. */
static XS(S_async_step)
{
    dXSARGS;
    PERL_GENERATOR *generator;
    AV *args, *packet;
    SSize_t i;
    I32 floor;
    if (items != 3)
        croak_xs_usage(cv, "fiber, arguments, exception");
    if (!S_iterator_is_generator(aTHX_ ST(0)))
        PERL_THROW_ERROR_ASYNC_FIBER_REQUIRED();
    generator = (PERL_GENERATOR *)CvXSUBANY(MUTABLE_CV(SvRV(ST(0)))).any_ptr;
    if (S_chain_holds(aTHX_ generator))
        PERL_THROW_ERROR_ASYNC_RELAY_BUSY();
    if (generator->state == PERL_GENERATOR_RUNNING || generator->pads_switching)
        PERL_THROW_ERROR_ASYNC_FIBER_RUNNING();
    if (SvOK(ST(1)) && (!SvROK(ST(1)) || SvTYPE(SvRV(ST(1))) != SVt_PVAV))
        PERL_THROW_ERROR_ASYNC_FIBER_REQUIRED();
    if (SvOK(ST(2)) && generator->state != PERL_GENERATOR_YIELDED)
        PERL_THROW_ERROR_ASYNC_EXCEPTION_REQUIRES_SUSPENSION();
    const U8 context = generator->async_context ? generator->async_context : G_SCALAR;
    floor = PL_savestack_ix;
    SAVEFREESV(SvREFCNT_inc(SvRV(ST(0))));
    SAVEBOOL(generator->await_allowed);
    SAVEBOOL(generator->pads_switching);
    generator->pads_switching = TRUE;
    generator->await_allowed = TRUE;
    args = newAV();
    SAVEFREESV(args);
    if (SvOK(ST(1))) {
        AV * const source = MUTABLE_AV(SvRV(ST(1)));
        for (i = 0; i <= AvFILLp(source); i++) {
            SV **svp = av_fetch(source, i, 0);
            av_push(args, SvREFCNT_inc(svp ? *svp : &PL_sv_undef));
        }
    }
    generator->pads_switching = FALSE;
    if (generator->state == PERL_GENERATOR_EXHAUSTED
        || generator->state == PERL_GENERATOR_FAILED) {
        S_generator_resume(aTHX_ generator, NULL, NULL, context);
    }
    else {
        SV * const exception =
            SvOK(ST(2)) ? sv_2mortal(newSVsv(ST(2))) : NULL;

        if (generator->state != PERL_GENERATOR_NEW && !generator->captured)
            PERL_THROW_ERROR_ASYNC_EXCEPTION_REQUIRES_SUSPENSION();
        S_generator_resume(aTHX_ generator,
                           MUTABLE_AV(SvREFCNT_inc(MUTABLE_SV(args))),
                           exception, context);
    }
    generator->pads_switching = TRUE;
    packet = newAV();
    sv_2mortal(MUTABLE_SV(packet));
    av_push(packet, newSViv(generator->state == PERL_GENERATOR_EXHAUSTED ? 0
                           : generator->awaiting ? 2
                           : generator->ceding ? 3 : 1));
    if (generator->state == PERL_GENERATOR_EXHAUSTED && context != G_SCALAR
        && av_count(generator->result) != 1) {
        AV * const result = generator->result;
        sv_magicext(MUTABLE_SV(result), NULL, PERL_MAGIC_ext,
                    &S_async_values_magic, NULL, 0);
        av_push(packet, newRV_inc(MUTABLE_SV(result)));
    }
    else {
        SV **result = generator->result ? av_fetch(generator->result, 0, 0) : NULL;
        SV * const value = generator->state == PERL_GENERATOR_EXHAUSTED
            ? (result ? *result : &PL_sv_undef)
            : (generator->value ? generator->value : &PL_sv_undef);
        av_push(packet, newSVsv(value));
    }
    LEAVE_SCOPE(floor);
    ST(0) = sv_2mortal(newRV_inc(MUTABLE_SV(packet)));
    XSRETURN(1);
}

static XS(S_async_close)
{
    dXSARGS;
    CV *wrapper;
    PERL_GENERATOR *generator;
    MAGIC *magic;
    AV *errors;
    if (items != 1)
        croak_xs_usage(cv, "fiber");
    if (!S_iterator_is_generator(aTHX_ ST(0)))
        PERL_THROW_ERROR_ASYNC_FIBER_REQUIRED();
    wrapper = MUTABLE_CV(SvRV(ST(0)));
    generator = (PERL_GENERATOR *)CvXSUBANY(wrapper).any_ptr;
    if (generator->state == PERL_GENERATOR_RUNNING || generator->pads_switching)
        PERL_THROW_ERROR_ASYNC_FIBER_RUNNING();
    if (S_chain_holds(aTHX_ generator))
        PERL_THROW_ERROR_ASYNC_RELAY_BUSY();
    magic = mg_findext(MUTABLE_SV(wrapper), PERL_MAGIC_ext, &S_generator_magic);
    magic->mg_ptr = NULL;
    CvXSUBANY(wrapper).any_ptr = NULL;
    errors = newAV();
    SAVEFREESV(errors);
    if (S_generator_free(aTHX_ generator, errors))
        my_exit_jump();
    if (AvFILLp(errors) >= 0)
        Perl_diag_propagate_exception(aTHX_ sv_mortalcopy(*av_fetch(errors, 0, 0)));
    XSRETURN_EMPTY;
}

/* An anonymous sub which closes over nothing is one sub, however often
 * the expression which makes it is evaluated. Two iterators made from one
 * have to be told apart, so each is given a copy of it. A closure,
 * or a sub with state variables, is a new sub each time already.
 *
 * A sub with a lexical sub declared in it is left alone. The inner one
 * would go on seeing the variables of the original. */
static bool
S_iterator_sub_is_shared(pTHX_ CV *sub)
{
    PADNAMELIST *names;
    PADOFFSET i;

    if (!CvANON(sub) || CvCLONED(sub) || CvCLONE(sub) || CvISXSUB(sub)
        || CvUNIQUE(sub) || CvIsMETHOD(sub) || CvMULTISUB(sub)
        || !CvPADLIST(sub))
        return FALSE;

    names = PadlistNAMES(CvPADLIST(sub));
    for (i = 1; i <= (PADOFFSET)PadnamelistMAX(names); i++) {
        PADNAME * const name = PadnamelistARRAY(names)[i];

        if (name && PadnameLEN(name) && !PadnameIsOUR(name)
            && (PadnameOUTER(name)
                || (PadnamePV(name)[0] == '&' && PadnameLEN(name) > 1)))
            return FALSE;
    }
    return TRUE;
}

static XS(XS_iterator_new)
{
    dXSARGS;
    SV *iterator_sv;
    CV *iterator_cv;
    HV *stash;

    if (items == 2 && !SvROK(ST(0))) {
        iterator_sv = ST(1);
        stash = gv_stashsv(ST(0), GV_ADD);
    }
    else if (items == 1) {
        iterator_sv = ST(0);
        stash = gv_stashpvs("iterator", GV_ADD);
    }
    else
        croak_xs_usage(cv, "coderef");

    if (!SvROK(iterator_sv) || SvTYPE(SvRV(iterator_sv)) != SVt_PVCV)
        PERL_THROW_ERROR_ITERATOR_CONSTRUCTOR_CODE_REFERENCE_REQUIRED();

    /* The constructor works on the sub it is given: it gives that sub a
     * lifecycle and blesses it. A sub which has a lifecycle already has
     * an owner for it. Taking a generator would hide what it is behind a
     * state which nothing keeps up to date, and taking an iterator would
     * change the class of an object which someone else made. */
    if (S_iterator_state(aTHX_ iterator_sv) != PERL_ITERATOR_INVALID)
        PERL_THROW_ERROR_ITERATOR_CONSTRUCTOR_ALREADY_ITERATOR();

    iterator_cv = MUTABLE_CV(SvRV(iterator_sv));
    if (S_iterator_sub_is_shared(aTHX_ iterator_cv)) {
        iterator_cv = cv_clone(iterator_cv);
        iterator_sv = sv_2mortal(newRV_noinc(MUTABLE_SV(iterator_cv)));
    }
    {
        PERL_ITERATOR *iterator;
        MAGIC *mg;

        Newxz(iterator, 1, PERL_ITERATOR);
        iterator->magic = PERL_ITERATOR_MAGIC;
        iterator->state = PERL_ITERATOR_RUNNING;
        mg = sv_magicext(MUTABLE_SV(iterator_cv), NULL, PERL_MAGIC_ext,
                         &S_iterator_magic, (char *)iterator, 0);
        mg->mg_flags |= MGf_DUP;
    }
    sv_bless(iterator_sv, stash);
    ST(0) = iterator_sv;
    XSRETURN(1);
}

static XS(XS_iterator_state)
{
    dXSARGS;
    PERL_ITERATOR_STATE state;

    if (items != 1)
        croak_xs_usage(cv, "iterator");
    state = S_iterator_state(aTHX_ ST(0));
    if (state == PERL_ITERATOR_INVALID)
        XSRETURN_UNDEF;
    XSRETURN_UV((UV)state);
}

static XS(XS_iterator_set_state)
{
    dXSARGS;
    SV *iterator_sv;
    PERL_ITERATOR *iterator;
    const UV state = items == 2 ? SvUV(ST(1)) : 0;

    if (items != 2)
        croak_xs_usage(cv, "iterator, state");
    iterator_sv = ST(0);
    iterator = S_iterator_from_sv(aTHX_ iterator_sv);
    if (!iterator || iterator->magic != PERL_ITERATOR_MAGIC) {
        if (S_iterator_is_generator(aTHX_ iterator_sv))
            PERL_THROW_ERROR_ITERATOR_GENERATOR_STATE_MUTATION_FORBIDDEN();
        XSRETURN_UNDEF;
    }
    if (state == PERL_ITERATOR_INVALID || state > PERL_ITERATOR_FAILED)
        PERL_THROW_ERROR_ITERATOR_INVALID_STATE();
    iterator->state = (PERL_ITERATOR_STATE)state;
    if (state != PERL_ITERATOR_COMPLETED)
        S_iterator_list_set(aTHX_
            MUTABLE_CV(SvROK(iterator_sv) ? SvRV(iterator_sv) : iterator_sv),
            &S_iterator_result_magic, NULL);
    ST(0) = iterator_sv;
    XSRETURN(1);
}

/* Return a list from an XSUB whose ax is given: all of it in list context,
 * or its first value in scalar context, as a call to the iterator would
 * give. Returns how many values that was. */
static SSize_t
S_iterator_return_list(pTHX_ AV *list, SSize_t ax)
{
    const U8 gimme = GIMME_V;
    SSize_t count = list && gimme != G_VOID ? AvFILLp(list) + 1 : 0;
    SSize_t i;

    if (gimme == G_SCALAR && count > 1)
        count = 1;

    {
        SV **sp = PL_stack_base + ax - 1;
        EXTEND(sp, count);
    }
    for (i = 0; i < count; i++)
        PL_stack_base[ax + i] = sv_mortalcopy(AvARRAY(list)[i]);
    return count;
}

/* An iterator is what it is iterated over with. */
static XS(XS_iterator_ITER)
{
    dXSARGS;

    if (items != 1)
        croak_xs_usage(cv, "iterator");
    XSRETURN(1);
}

/* What the last step() of an iterator produced. */
static XS(XS_iterator_items)
{
    dXSARGS;
    AV *list = NULL;

    if (items != 1)
        croak_xs_usage(cv, "iterator");
    if (S_iterator_state(aTHX_ ST(0)) != PERL_ITERATOR_INVALID)
        list = S_iterator_list(aTHX_
            MUTABLE_CV(SvROK(ST(0)) ? SvRV(ST(0)) : ST(0)),
            &S_iterator_step_magic);
    XSRETURN(S_iterator_return_list(aTHX_ list, ax));
}

/* What an iterator returned from the call which completed it. */
static XS(XS_iterator_result)
{
    dXSARGS;
    SV *iterator;
    AV *list = NULL;

    if (items != 1)
        croak_xs_usage(cv, "iterator");

    iterator = ST(0);
    if (S_iterator_state(aTHX_ iterator) == PERL_ITERATOR_COMPLETED) {
        CV * const sub = MUTABLE_CV(SvROK(iterator) ? SvRV(iterator)
                                                    : iterator);

        list = S_iterator_from_sv(aTHX_ iterator)
            ? S_iterator_list(aTHX_ sub, &S_iterator_result_magic)
            : ((PERL_GENERATOR *)CvXSUBANY(sub).any_ptr)->result;
    }
    XSRETURN(S_iterator_return_list(aTHX_ list, ax));
}

static XS(XS_iterator_exhausted)
{
    dXSARGS;
    const PERL_ITERATOR_STATE state = items == 1
        ? S_iterator_state(aTHX_ ST(0)) : PERL_ITERATOR_INVALID;
    if (items != 1)
        croak_xs_usage(cv, "iterator");
    if (state == PERL_ITERATOR_INVALID)
        XSRETURN_UNDEF;
    ST(0) = boolSV(state == PERL_ITERATOR_COMPLETED
                || state == PERL_ITERATOR_FAILED);
    XSRETURN(1);
}

static XS(XS_iterator_completed)
{
    dXSARGS;
    const PERL_ITERATOR_STATE state = items == 1
        ? S_iterator_state(aTHX_ ST(0)) : PERL_ITERATOR_INVALID;
    if (items != 1)
        croak_xs_usage(cv, "iterator");
    if (state == PERL_ITERATOR_INVALID)
        XSRETURN_UNDEF;
    ST(0) = boolSV(state == PERL_ITERATOR_COMPLETED);
    XSRETURN(1);
}

static XS(XS_iterator_failed)
{
    dXSARGS;
    const PERL_ITERATOR_STATE state = items == 1
        ? S_iterator_state(aTHX_ ST(0)) : PERL_ITERATOR_INVALID;
    if (items != 1)
        croak_xs_usage(cv, "iterator");
    if (state == PERL_ITERATOR_INVALID)
        XSRETURN_UNDEF;
    ST(0) = boolSV(state == PERL_ITERATOR_FAILED);
    XSRETURN(1);
}

static XS(XS_iterator_running)
{
    dXSARGS;
    const PERL_ITERATOR_STATE state = items == 1
        ? S_iterator_state(aTHX_ ST(0)) : PERL_ITERATOR_INVALID;
    if (items != 1)
        croak_xs_usage(cv, "iterator");
    if (state == PERL_ITERATOR_INVALID)
        XSRETURN_UNDEF;
    ST(0) = boolSV(state == PERL_ITERATOR_RUNNING);
    XSRETURN(1);
}

static XS(XS_generator_exhausted)
{
    dXSARGS;
    if (items != 1)
        croak_xs_usage(cv, "generator");
    if (!generator_is_valid(ST(0)))
        XSRETURN_UNDEF;
    ST(0) = boolSV(generator_is_exhausted(ST(0)));
    XSRETURN(1);
}

static XS(XS_generator_completed)
{
    dXSARGS;
    if (items != 1)
        croak_xs_usage(cv, "generator");
    if (!generator_is_valid(ST(0)))
        XSRETURN_UNDEF;
    ST(0) = boolSV(generator_is_completed(ST(0)));
    XSRETURN(1);
}

static XS(XS_generator_failed)
{
    dXSARGS;
    if (items != 1)
        croak_xs_usage(cv, "generator");
    if (!generator_is_valid(ST(0)))
        XSRETURN_UNDEF;
    ST(0) = boolSV(generator_is_failed(ST(0)));
    XSRETURN(1);
}

static XS(XS_generator_running)
{
    dXSARGS;
    int i;
    int out = 0;

    if (items == 1 && GIMME_V == G_SCALAR) {
        if (!generator_is_valid(ST(0)))
            XSRETURN_UNDEF;
        ST(0) = boolSV(generator_is_running(ST(0)));
        XSRETURN(1);
    }

    for (i = 0; i < items; i++) {
        if (!generator_is_valid(ST(i)))
            PERL_THROW_ERROR_ITERATOR_GENERATOR_RUNNING_INVALID_ARGUMENT();
        if (generator_is_running(ST(i)))
            ST(out++) = ST(i);
    }
    XSRETURN(out);
}

#include "xperl_task_core.h"
#include "xperl_task_publish.h"

static void
S_tc_detach(pTHX_ SV *task_ref)
{
    TD_FLAG_SET(TD(MUTABLE_HV(SvRV(task_ref))), detached, 1);
}

/* For the core extensions that run or publish tasks in C: the structure
 * xperl_task_data.h describes, or NULL when hv is not a task. A caller
 * that replaces a value field owns the old value and gives the field a
 * reference to the new one. */
struct xperl_task_data *
Perl_task_data(pTHX_ HV *hv)
{
    PERL_ARGS_ASSERT_TASK_DATA;
    PERL_UNUSED_CONTEXT;
    return S_tc_data_find(hv);
}

/* The structure xperl_task_data.h describes for a running scheduler, or
 * NULL when hv is not one. */
struct xperl_sched_data *
Perl_task_scheduler_data(pTHX_ HV *hv)
{
    PERL_ARGS_ASSERT_TASK_SCHEDULER_DATA;
    PERL_UNUSED_CONTEXT;
    return S_sc_data_find(hv);
}

/* A running scheduler's field, as hv_fetchs would give a hash entry: its
 * slot, or NULL when the field is absent or hv is not a scheduler. */
static SV **
S_task_sched_slot(pTHX_ HV *scheduler, sc_slot_index index)
{
    sc_data * const data = S_sc_data_find(scheduler);
    PERL_UNUSED_CONTEXT;
    return data && data->slot[index] ? &data->slot[index] : NULL;
}

/* The checks S_task_group_number and S_task_collection_array make on a
 * hash entry, for a scheduler field. */
static SV *
S_task_sched_number(pTHX_ HV *scheduler, sc_slot_index index)
{
    SV ** const slot = S_task_sched_slot(aTHX_ scheduler, index);
    return slot && !SvMAGICAL(*slot) && SvIOK(*slot) && !SvREADONLY(*slot)
        && !SvROK(*slot) && !SvOOK(*slot) ? *slot : NULL;
}

static AV *
S_task_sched_array(pTHX_ HV *scheduler, sc_slot_index index)
{
    SV ** const slot = S_task_sched_slot(aTHX_ scheduler, index);
    if (!slot || SvMAGICAL(*slot) || !SvROK(*slot)
        || SvTYPE(SvRV(*slot)) != SVt_PVAV || SvMAGICAL(SvRV(*slot))
        || SvREADONLY(SvRV(*slot)))
        return NULL;
    return MUTABLE_AV(SvRV(*slot));
}

static HV *
S_async_task_fields(pTHX_ SV *task)
{
    if (!SvROK(task) || SvTYPE(SvRV(task)) != SVt_PVHV
        || !sv_derived_from(task, "XPerl::Task")
        || (SvMAGICAL(SvRV(task))
            && !S_task_identity_magic_only(aTHX_ SvRV(task))))
        PERL_THROW_ERROR_ASYNC_TASK_REQUIRED();
    return MUTABLE_HV(SvRV(task));
}

/* The fields of a task, as S_async_task_fields validates it. */
static tc_data *
S_async_task_data(pTHX_ SV *task)
{
    tc_data * const data = S_tc_data_find(S_async_task_fields(aTHX_ task));
    if (!data)
        PERL_THROW_ERROR_ASYNC_TASK_REQUIRED();
    return data;
}

typedef enum {
    TASK_CHANNEL_SEND,
    TASK_CHANNEL_SEND_CLOSED,
    TASK_CHANNEL_RECEIVE_ITEM,
    TASK_CHANNEL_RECEIVE_EOF,
    TASK_CHANNEL_CANCEL
} task_channel_action;

typedef struct {
    SV *task, *task_owner, *channel, *channel_owner;
    SV *operation, *operation_owner, *ticket, *ticket_owner;
    SV *queue_owner, *items_owner, *item, *notice;
    SV *scheduler_owner, *ready_owner;
    HV *task_fields, *channel_fields, *operation_fields, *scheduler;
    tc_data *task_data;
    AV *queue, *items, *ready, *result;
    SV **result_item;
    task_channel_action action;
    bool enrolled, arm_pump;
} task_channel_commit_data;

static HV *
S_task_channel_fields(pTHX_ SV *channel)
{
    if (!SvROK(channel) || SvTYPE(SvRV(channel)) != SVt_PVHV
        || !sv_derived_from(channel, "XPerl::Task::Channel")
        || (SvMAGICAL(SvRV(channel))
            && !S_task_identity_magic_only(aTHX_ SvRV(channel))))
        return NULL;
    return MUTABLE_HV(SvRV(channel));
}

static AV *
S_task_channel_array(pTHX_ HV *fields, const char *name, I32 length)
{
    SV **slot = hv_fetch(fields, name, length, 0);
    if (!slot || SvMAGICAL(*slot) || !SvROK(*slot)
        || SvTYPE(SvRV(*slot)) != SVt_PVAV || SvMAGICAL(SvRV(*slot))
        || SvREADONLY(SvRV(*slot)))
        return NULL;
    return MUTABLE_AV(SvRV(*slot));
}

static bool
S_task_channel_live_task(pTHX_ SV *task)
{
    const tc_data *data;
    if (!SvROK(task) || SvTYPE(SvRV(task)) != SVt_PVHV
        || (SvMAGICAL(SvRV(task))
            && !S_task_identity_magic_only(aTHX_ SvRV(task))))
        return FALSE;
    data = S_tc_data_find(MUTABLE_HV(SvRV(task)));
    return data && data->state < 2;
}

/* Queue entries are weak task references. Compact holes and dead tickets
 * before using the head, so cancelled operations release queue space. */
static void
S_task_channel_compact(pTHX_ AV *queue)
{
    SV **array = AvARRAY(queue);
    SSize_t fill = AvFILLp(queue);
    SSize_t read_index, write_index = 0;
    if (fill < 0)
        return;
    if (array[0] && SvOK(array[0]) && SvROK(array[0])
        && S_task_channel_live_task(aTHX_ array[0]))
        return;
    for (read_index = 0; read_index <= fill; ++read_index) {
        SV *entry = array[read_index];
        if (!entry || !SvOK(entry) || !SvROK(entry)
            || !S_task_channel_live_task(aTHX_ entry)) {
            if (entry && entry != &PL_sv_undef)
                SvREFCNT_dec(entry);
            continue;
        }
        if (write_index != read_index)
            array[write_index] = entry;
        ++write_index;
    }
    {
        SSize_t retained = write_index;
        while (write_index <= fill)
            array[write_index++] = NULL;
        AvFILLp(queue) = retained - 1;
    }
}

static SSize_t
S_task_channel_find_ticket(pTHX_ AV *queue, SV *task)
{
    SSize_t index;
    for (index = 0; index <= AvFILLp(queue); ++index) {
        SV **entry = av_fetch(queue, index, 0);
        if (entry && SvROK(*entry) && SvRV(*entry) == SvRV(task))
            return index;
    }
    return -1;
}

/* Remove a ticket without allocating or releasing the operation Task. */
static void
S_task_channel_remove_at(pTHX_ AV *queue, SSize_t index)
{
    if (index >= 0 && index <= AvFILLp(queue)) {
        SV **array = AvARRAY(queue);
        SSize_t fill = AvFILLp(queue);
        SSize_t cursor;
        SV *ticket = array[index];
        for (cursor = index; cursor < fill; ++cursor)
            array[cursor] = array[cursor + 1];
        array[fill] = NULL;
        AvFILLp(queue) = fill - 1;
        SvREFCNT_dec(ticket);
    }
}

static void
S_task_channel_remove_ticket(pTHX_ AV *queue, SV *task)
{
    S_task_channel_remove_at(aTHX_ queue,
        S_task_channel_find_ticket(aTHX_ queue, task));
}

static void
S_task_channel_remove_head(pTHX_ AV *queue)
{
    SV *ticket = av_shift(queue);
    if (ticket && ticket != &PL_sv_undef)
        SvREFCNT_dec(ticket);
}

static bool
S_task_channel_closed(pTHX_ HV *fields)
{
    SV **slot = hv_fetchs(fields, "closed", 0);
    return slot && !SvMAGICAL(*slot) && SvTRUE(*slot);
}

static UV
S_task_channel_size(AV *items)
{
    return AvFILLp(items) < 0 ? 0 : (UV)AvFILLp(items) + 1;
}

static bool
S_task_channel_scheduler_id(pTHX_ HV *scheduler, UV *id)
{
    SV **slot = hv_fetchs(scheduler, "id", 0);
    if (!slot || SvMAGICAL(*slot) || !SvIOK(*slot) || !SvUV(*slot))
        return FALSE;
    *id = SvUV(*slot);
    return TRUE;
}

static UV
S_task_channel_limit(pTHX_ HV *fields, const char *name, I32 length)
{
    SV **slot = hv_fetch(fields, name, length, 0);
    return slot && !SvMAGICAL(*slot) && SvIOK(*slot) ? SvUV(*slot) : 0;
}

/* Byte budgets count snapshots owned by the channel, not the sizes of
 * arbitrary reference graphs. Byte-limited channels only admit byte PVs. */
static bool
S_task_channel_send_fits(pTHX_ HV *fields, AV *buffer, SV *task)
{
    UV remaining = S_task_channel_limit(aTHX_ fields, STR_WITH_LEN("max_buffer_bytes"));
    HV *operation;
    tc_data *data;
    SV **value;
    SSize_t index;
    if (!remaining)
        return TRUE;
    if (!SvROK(task) || SvTYPE(SvRV(task)) != SVt_PVHV
        || !(data = S_tc_data_find(MUTABLE_HV(SvRV(task)))))
        return FALSE;
    operation = S_task_plain_ref_map(aTHX_ TD_GET(data, channel_op));
    value = operation ? hv_fetchs(operation, "value", 0) : NULL;
    if (!value || SvMAGICAL(*value) || !SvPOK(*value) || SvUTF8(*value)
        || SvROK(*value) || SvCUR(*value) > remaining)
        return FALSE;
    remaining -= SvCUR(*value);
    for (index = 0; index <= AvFILLp(buffer); ++index) {
        SV **item = av_fetch(buffer, index, 0);
        if (!item || SvMAGICAL(*item) || !SvPOK(*item) || SvUTF8(*item)
            || SvROK(*item) || SvCUR(*item) > remaining)
            return FALSE;
        remaining -= SvCUR(*item);
    }
    return TRUE;
}

static SV *
S_task_channel_prepare_notice(pTHX_ SV *channel, bool reserve_task_notice,
                              AV **ready_out, HV **scheduler_out)
{
    SV *active = get_sv("XPerl::Task::SCHEDULER", 0);
    HV *scheduler;
    SV **slot, *notice;
    AV *ready, *record;
    UV scheduler_id;
    if (!active || !SvROK(active) || SvTYPE(SvRV(active)) != SVt_PVHV
        || SvMAGICAL(SvRV(active)))
        return NULL;
    scheduler = MUTABLE_HV(SvRV(active));
    if (!S_task_channel_scheduler_id(aTHX_ scheduler, &scheduler_id))
        return NULL;
    slot = S_task_sched_slot(aTHX_ scheduler, SCS_closing);
    if (slot && SvTRUE(*slot))
        return NULL;
    slot = hv_fetchs(MUTABLE_HV(SvRV(channel)), "pump_queued", 0);
    if (!slot || SvMAGICAL(*slot) || !SvIOK(*slot) || SvREADONLY(*slot))
        return NULL;
    if (SvIOK(*slot) && SvUV(*slot) == scheduler_id)
        return NULL;
    slot = S_task_sched_slot(aTHX_ scheduler, SCS_epoch);
    if (!slot || SvMAGICAL(*slot) || !SvIOK(*slot) || SvREADONLY(*slot))
        return NULL;
    *scheduler_out = scheduler;
    slot = S_task_sched_slot(aTHX_ scheduler, SCS_ready);
    if (!slot || SvMAGICAL(*slot) || !SvROK(*slot)
        || SvTYPE(SvRV(*slot)) != SVt_PVAV || SvREADONLY(SvRV(*slot)))
        return NULL;
    ready = MUTABLE_AV(SvRV(*slot));
    record = newAV();
    av_push(record, newRV_inc(SvRV(channel)));
    av_push(record, newSVpvs("channel"));
    notice = sv_2mortal(newRV_noinc(MUTABLE_SV(record)));
    av_extend(ready, AvFILLp(ready) + (reserve_task_notice ? 2 : 1));
    *ready_out = ready;
    return notice;
}

static void
S_task_channel_queue_notice(pTHX_ HV *channel_fields, HV *scheduler,
                            AV *ready, SV *notice)
{
    SV *active = get_sv("XPerl::Task::SCHEDULER", 0);
    SV **queued = hv_fetchs(channel_fields, "pump_queued", 0);
    SV **epoch = S_task_sched_slot(aTHX_ scheduler, SCS_epoch);
    SV **closing = S_task_sched_slot(aTHX_ scheduler, SCS_closing);
    UV scheduler_id;
    UV next;
    if (!active || !SvROK(active) || SvRV(active) != (SV *)scheduler
        || !S_task_channel_scheduler_id(aTHX_ scheduler, &scheduler_id)
        || !queued || SvMAGICAL(*queued) || !SvIOK(*queued) || !epoch
        || (closing && SvTRUE(*closing)) || SvUV(*queued) == scheduler_id)
        return;
    next = (SvIsUV(*epoch) ? SvUVX(*epoch) : (UV)SvIVX(*epoch)) + 1;
    (void)SvIOK_only(*queued);
    SvUV_set(*queued, scheduler_id);
    SvIsUV_on(*queued);
    av_push(ready, SvREFCNT_inc(notice));
    (void)SvIOK_only(*epoch);
    SvUV_set(*epoch, next);
    SvIsUV_on(*epoch);
}

static bool
S_task_channel_ready(pTHX_ HV *fields)
{
    AV *items = S_task_channel_array(aTHX_ fields, STR_WITH_LEN("items"));
    AV *senders = S_task_channel_array(aTHX_ fields, STR_WITH_LEN("senders"));
    AV *receivers = S_task_channel_array(aTHX_ fields, STR_WITH_LEN("receivers"));
    SV **capacity = hv_fetchs(fields, "capacity", 0);
    SV **sender, **receiver;
    UV size;
    if (!items || !senders || !receivers || !capacity || !SvIOK(*capacity))
        return FALSE;
    S_task_channel_compact(aTHX_ senders);
    S_task_channel_compact(aTHX_ receivers);
    size = S_task_channel_size(items);
    receiver = AvFILLp(receivers) >= 0 ? av_fetch(receivers, 0, 0) : NULL;
    sender = AvFILLp(senders) >= 0 ? av_fetch(senders, 0, 0) : NULL;
    if (receiver && SvROK(*receiver)
        && (size || S_task_channel_closed(aTHX_ fields)))
        return TRUE;
    return sender && SvROK(*sender)
        && (S_task_channel_closed(aTHX_ fields)
            || (size < SvUV(*capacity)
                && S_task_channel_send_fits(aTHX_ fields, items, *sender)));
}

static bool
S_task_channel_publish_validate(pTHX_ void *data, SV *payload, bool success)
{
    task_channel_commit_data *commit = (task_channel_commit_data *)data;
    SV *operation, **channel, **direction, **capacity;
    SV **array_ref, **ticket_ref;
    SV **value_ref;
    const tc_data * const task_data = commit->task_data;
    UV size;
    const char *queue_name;
    I32 queue_name_length;
    PERL_UNUSED_ARG(payload);
    if (commit->arm_pump) {
        SV *active = get_sv("XPerl::Task::SCHEDULER", 0);
        SV **queued = hv_fetchs(commit->channel_fields, "pump_queued", 0);
        SV **ready_ref = commit->scheduler
            ? S_task_sched_slot(aTHX_ commit->scheduler, SCS_ready) : NULL;
        SV **closing = commit->scheduler
            ? S_task_sched_slot(aTHX_ commit->scheduler, SCS_closing) : NULL;
        UV scheduler_id = 0;
        if (!active || !SvROK(active) || SvRV(active) != (SV *)commit->scheduler
            || !S_task_channel_scheduler_id(aTHX_ commit->scheduler, &scheduler_id)
            || (closing && SvTRUE(*closing)) || !queued
            || (SvIOK(*queued) && SvUV(*queued) == scheduler_id)
            || !ready_ref || !SvROK(*ready_ref)
            || SvRV(*ready_ref) != (SV *)commit->ready
            || SvREADONLY(commit->ready))
            commit->arm_pump = FALSE;
        else
            av_extend(commit->ready, AvFILLp(commit->ready) + 1);
    }
    operation = TD_GET(task_data, channel_op);
    if (task_data->state >= 2
        || !operation || SvMAGICAL(operation) || !SvROK(operation)
        || SvRV(operation) != (SV *)commit->operation_fields)
        return FALSE;
    channel = hv_fetchs(commit->operation_fields, "channel", 0);
    direction = hv_fetchs(commit->operation_fields, "direction", 0);
    if (!channel || !SvROK(*channel)
        || SvRV(*channel) != SvRV(commit->channel)
        || !direction || SvMAGICAL(*direction) || !SvPOK(*direction))
        return FALSE;
    if ((commit->action == TASK_CHANNEL_SEND
            || commit->action == TASK_CHANNEL_SEND_CLOSED)
        ? !strEQ(SvPV_nolen(*direction), "send")
        : (commit->action != TASK_CHANNEL_CANCEL
            && !strEQ(SvPV_nolen(*direction), "receive")))
        return FALSE;
    array_ref = hv_fetchs(commit->channel_fields, "items", 0);
    if (!array_ref || !SvROK(*array_ref) || SvRV(*array_ref) != (SV *)commit->items)
        return FALSE;
    if (strEQ(SvPV_nolen(*direction), "send")) {
        queue_name = "senders";
        queue_name_length = sizeof("senders") - 1;
    } else {
        queue_name = "receivers";
        queue_name_length = sizeof("receivers") - 1;
    }
    array_ref = hv_fetch(commit->channel_fields, queue_name,
                         queue_name_length, 0);
    if (!array_ref || !SvROK(*array_ref) || SvRV(*array_ref) != (SV *)commit->queue)
        return FALSE;
    if (commit->enrolled) {
        if (commit->action == TASK_CHANNEL_CANCEL) {
            SSize_t index = S_task_channel_find_ticket(aTHX_ commit->queue,
                                                       commit->task);
            ticket_ref = index >= 0 ? av_fetch(commit->queue, index, 0) : NULL;
        } else {
            ticket_ref = av_fetch(commit->queue, 0, 0);
        }
        if (!ticket_ref || *ticket_ref != commit->ticket)
            return FALSE;
    }
    if (!success || commit->action == TASK_CHANNEL_CANCEL)
        return TRUE;
    size = S_task_channel_size(commit->items);
    if (commit->action == TASK_CHANNEL_SEND) {
        value_ref = hv_fetchs(commit->operation_fields, "value", 0);
        capacity = hv_fetchs(commit->channel_fields, "capacity", 0);
        return value_ref && *value_ref == commit->item
            && capacity && !SvMAGICAL(*capacity) && SvIOK(*capacity)
            && SvUV(*capacity) > 0
            && !S_task_channel_closed(aTHX_ commit->channel_fields)
            && size < SvUV(*capacity)
            && S_task_channel_send_fits(aTHX_ commit->channel_fields,
                                         commit->items, commit->task)
            && commit->enrolled;
    }
    if (commit->action == TASK_CHANNEL_SEND_CLOSED)
        return S_task_channel_closed(aTHX_ commit->channel_fields);
    if (commit->action == TASK_CHANNEL_RECEIVE_ITEM)
        return size && commit->enrolled
            && av_fetch(commit->items, 0, 0)
            && *av_fetch(commit->items, 0, 0) == commit->item;
    if (commit->action == TASK_CHANNEL_RECEIVE_EOF)
        return !size && S_task_channel_closed(aTHX_ commit->channel_fields)
            && commit->enrolled;
    return FALSE;
}

static void
S_task_channel_publish_commit(pTHX_ void *data, bool success)
{
    task_channel_commit_data *commit = (task_channel_commit_data *)data;
    if (success && commit->action == TASK_CHANNEL_SEND) {
        av_push(commit->items, SvREFCNT_inc(commit->item));
    }
    else if (success && commit->action == TASK_CHANNEL_RECEIVE_ITEM) {
        SV *item = av_shift(commit->items);
        SV *placeholder = *commit->result_item;
        *commit->result_item = item;
        if (placeholder)
            SvREFCNT_dec(placeholder);
    }
    if (commit->enrolled) {
        if (commit->action == TASK_CHANNEL_CANCEL)
            S_task_channel_remove_ticket(aTHX_ commit->queue, commit->task);
        else
            S_task_channel_remove_head(aTHX_ commit->queue);
    }
    if (commit->arm_pump && commit->notice)
        S_task_channel_queue_notice(aTHX_ commit->channel_fields,
                                    commit->scheduler, commit->ready,
                                    commit->notice);
    /* The publication holds the operation, so this cannot free it. */
    SvREFCNT_dec(TD_GET(commit->task_data, channel_op));
    TD_GET(commit->task_data, channel_op) = NULL;
}

static bool
S_task_channel_publication(pTHX_ CV *cv, SV *task, IV outcome, SV *input,
                           task_channel_commit_data *data)
{
    task_state_publication publication;
    Zero(&publication, 1, task_state_publication);
    publication.data = data;
    publication.validate = S_task_channel_publish_validate;
    publication.commit = S_task_channel_publish_commit;
    if (TD_GET(data->task_data, channel_op))
        sv_2mortal(SvREFCNT_inc_simple_NN(TD_GET(data->task_data, channel_op)));
    return S_task_publish(aTHX_ cv, task, outcome, input, NULL, NULL,
                          &publication, FALSE);
}

static bool
S_task_channel_init_commit(pTHX_ SV *task, task_channel_action action,
                           task_channel_commit_data *commit)
{
    SV **slot, **direction, **channel;
    const char *name;
    I32 length;
    Zero(commit, 1, task_channel_commit_data);
    if (!SvROK(task) || SvTYPE(SvRV(task)) != SVt_PVHV)
        return FALSE;
    commit->task_owner = sv_2mortal(newRV_inc(SvRV(task)));
    commit->task = commit->task_owner;
    commit->task_fields = S_async_task_fields(aTHX_ commit->task);
    commit->task_data = S_async_task_data(aTHX_ commit->task);
    slot = &TD_GET(commit->task_data, channel_op);
    if (!*slot || SvMAGICAL(*slot) || !SvROK(*slot)
        || SvTYPE(SvRV(*slot)) != SVt_PVHV || SvMAGICAL(SvRV(*slot)))
        return FALSE;
    commit->operation_owner = sv_2mortal(SvREFCNT_inc(*slot));
    commit->operation = commit->operation_owner;
    commit->operation_fields = MUTABLE_HV(SvRV(*slot));
    channel = hv_fetchs(commit->operation_fields, "channel", 0);
    direction = hv_fetchs(commit->operation_fields, "direction", 0);
    if (!channel || !SvROK(*channel) || !direction || SvMAGICAL(*direction)
        || !SvPOK(*direction))
        return FALSE;
    commit->channel_owner = sv_2mortal(newRV_inc(SvRV(*channel)));
    commit->channel = commit->channel_owner;
    commit->channel_fields = S_task_channel_fields(aTHX_ commit->channel);
    if (!commit->channel_fields)
        return FALSE;
    slot = hv_fetchs(commit->channel_fields, "items", 0);
    commit->items = S_task_channel_array(aTHX_ commit->channel_fields, STR_WITH_LEN("items"));
    if (!commit->items)
        return FALSE;
    commit->items_owner = sv_2mortal(SvREFCNT_inc(*slot));
    slot = hv_fetchs(commit->operation_fields, "enrolled", 0);
    if (!slot || SvMAGICAL(*slot))
        return FALSE;
    commit->enrolled = SvTRUE(*slot);
    if (strEQ(SvPV_nolen(*direction), "send")) {
        name = "senders";
        length = sizeof("senders") - 1;
        slot = hv_fetchs(commit->operation_fields, "value", 0);
        if (!slot)
            return FALSE;
        commit->item = sv_2mortal(SvREFCNT_inc(*slot));
    } else if (strEQ(SvPV_nolen(*direction), "receive")) {
        name = "receivers";
        length = sizeof("receivers") - 1;
    } else {
        return FALSE;
    }
    slot = hv_fetch(commit->channel_fields, name, length, 0);
    if (!slot || SvMAGICAL(*slot) || !SvROK(*slot)
        || SvTYPE(SvRV(*slot)) != SVt_PVAV || SvMAGICAL(SvRV(*slot))
        || SvREADONLY(SvRV(*slot)))
        return FALSE;
    commit->queue = MUTABLE_AV(SvRV(*slot));
    commit->queue_owner = sv_2mortal(SvREFCNT_inc(*slot));
    commit->action = action;
    if (commit->enrolled) {
        SSize_t index = action == TASK_CHANNEL_CANCEL
            ? S_task_channel_find_ticket(aTHX_ commit->queue, commit->task) : 0;
        SV **ticket = index >= 0 ? av_fetch(commit->queue, index, 0) : NULL;
        if (ticket && SvROK(*ticket) && SvRV(*ticket) == SvRV(commit->task)) {
            commit->ticket_owner = sv_2mortal(SvREFCNT_inc(*ticket));
            commit->ticket = commit->ticket_owner;
        }
    }
    return TRUE;
}

static void
S_task_channel_prepare_arm(pTHX_ task_channel_commit_data *commit,
                           bool reserve_task_notice)
{
    commit->notice = S_task_channel_prepare_notice(aTHX_ commit->channel,
        reserve_task_notice, &commit->ready, &commit->scheduler);
    commit->arm_pump = commit->notice != NULL;
    if (commit->arm_pump) {
        commit->scheduler_owner = sv_2mortal(
            newRV_inc(MUTABLE_SV(commit->scheduler)));
        commit->ready_owner = sv_2mortal(newRV_inc(MUTABLE_SV(commit->ready)));
    }
}

/* Reserve pending-send capacity before registering the task, including
 * tasks created outside a run. Weak reservations release their budget on
 * cancellation, publication or destruction without a separate counter. */
static XS(S_task_channel_reserve)
{
    dXSARGS;
    task_channel_commit_data commit;
    AV *reservations;
    UV max_sends, max_bytes, count = 0, remaining;
    SSize_t index, free_index = -1;
    SV *ticket;
    if (items != 1)
        croak_xs_usage(cv, "channel send task");
    if (!S_task_channel_init_commit(aTHX_ ST(0), TASK_CHANNEL_SEND, &commit))
        croak_xs_usage(cv, "channel send task");
    if (S_task_channel_closed(aTHX_ commit.channel_fields)) {
        commit.action = TASK_CHANNEL_SEND_CLOSED;
        (void)S_task_channel_publication(aTHX_ cv, ST(0), 2, &PL_sv_no, &commit);
        XSRETURN_EMPTY;
    }
    max_sends = S_task_channel_limit(aTHX_ commit.channel_fields,
                                    STR_WITH_LEN("max_pending_sends"));
    max_bytes = S_task_channel_limit(aTHX_ commit.channel_fields,
                                    STR_WITH_LEN("max_pending_bytes"));
    if (!max_sends && !max_bytes)
        XSRETURN_EMPTY;
    reservations = S_task_channel_array(aTHX_ commit.channel_fields,
                                        STR_WITH_LEN("reservations"));
    if (!reservations)
        croak_xs_usage(cv, "channel send task");
    remaining = max_bytes;
    for (index = 0; index <= AvFILLp(reservations); ++index) {
        SV **entry = av_fetch(reservations, index, 0);
        HV *operation;
        tc_data *entry_data;
        SV **value;
        if (!entry || !S_task_channel_live_task(aTHX_ *entry)) {
            if (free_index < 0)
                free_index = index;
            continue;
        }
        if (SvRV(*entry) == SvRV(commit.task))
            XSRETURN_EMPTY;
        ++count;
        if (!max_bytes)
            continue;
        entry_data = S_tc_data_find(MUTABLE_HV(SvRV(*entry)));
        operation = entry_data
            ? S_task_plain_ref_map(aTHX_ TD_GET(entry_data, channel_op)) : NULL;
        value = operation ? hv_fetchs(operation, "value", 0) : NULL;
        if (!value || SvMAGICAL(*value) || !SvPOK(*value) || SvUTF8(*value)
            || SvROK(*value) || SvCUR(*value) > remaining)
            PERL_THROW_ERROR_ASYNC_CHANNEL_LIMIT("max_pending_bytes", max_bytes);
        remaining -= SvCUR(*value);
    }
    if (max_sends && count >= max_sends)
        PERL_THROW_ERROR_ASYNC_CHANNEL_LIMIT("max_pending_sends", max_sends);
    if (max_bytes && (SvMAGICAL(commit.item) || !SvPOK(commit.item)
            || SvUTF8(commit.item) || SvROK(commit.item)
            || SvCUR(commit.item) > remaining))
        PERL_THROW_ERROR_ASYNC_CHANNEL_LIMIT("max_pending_bytes", max_bytes);
    ticket = sv_2mortal(newRV_inc(SvRV(commit.task)));
    sv_rvweaken(ticket);
    if (free_index >= 0)
        (void)av_store(reservations, free_index, SvREFCNT_inc(ticket));
    else
        av_push(reservations, SvREFCNT_inc(ticket));
    XSRETURN_EMPTY;
}

static XS(S_task_channel_enroll)
{
    dXSARGS;
    task_channel_commit_data commit;
    SV **slot, **direction, *ticket, *enrolled;
    AV *queue;
    if (items != 1)
        croak_xs_usage(cv, "task");
    if (!S_task_channel_init_commit(aTHX_ ST(0), TASK_CHANNEL_CANCEL, &commit))
        croak_xs_usage(cv, "channel operation task");
    if (commit.enrolled) {
        if (S_task_channel_ready(aTHX_ commit.channel_fields)) {
            S_task_channel_prepare_arm(aTHX_ &commit, FALSE);
            if (commit.arm_pump)
                S_task_channel_queue_notice(aTHX_ commit.channel_fields,
                    commit.scheduler, commit.ready, commit.notice);
        }
        XSRETURN_EMPTY;
    }
    queue = commit.queue;
    S_task_channel_compact(aTHX_ queue);
    av_extend(queue, AvFILLp(queue) + 1);
    ticket = sv_2mortal(newRV_inc(SvRV(ST(0))));
    sv_rvweaken(ticket);
    S_task_channel_prepare_arm(aTHX_ &commit, FALSE);

    if (commit.task_data->state >= 2)
        XSRETURN_EMPTY;
    slot = &TD_GET(commit.task_data, channel_op);
    if (!*slot || !SvROK(*slot) || SvRV(*slot) != SvRV(commit.operation))
        XSRETURN_EMPTY;
    slot = hv_fetchs(commit.operation_fields, "enrolled", 0);
    if (!slot || SvMAGICAL(*slot) || SvTRUE(*slot))
        XSRETURN_EMPTY;
    enrolled = *slot;
    if (SvREADONLY(enrolled) || SvROK(enrolled))
        croak_xs_usage(cv, "channel operation task");
    direction = hv_fetchs(commit.operation_fields, "direction", 0);
    if (!direction || SvMAGICAL(*direction) || !SvPOK(*direction))
        XSRETURN_EMPTY;
    slot = hv_fetch(commit.channel_fields,
        strEQ(SvPV_nolen(*direction), "send") ? "senders" : "receivers",
        strEQ(SvPV_nolen(*direction), "send")
            ? sizeof("senders") - 1 : sizeof("receivers") - 1, 0);
    if (!slot || !SvROK(*slot) || SvRV(*slot) != (SV *)commit.queue)
        XSRETURN_EMPTY;
    slot = hv_fetchs(commit.operation_fields, "channel", 0);
    if (!slot || !SvROK(*slot) || SvRV(*slot) != SvRV(commit.channel))
        XSRETURN_EMPTY;

    /* Publish the weak ticket, operation state and scheduler wake together. */
    av_push(queue, SvREFCNT_inc(ticket));
    (void)SvIOK_only(enrolled);
    SvIV_set(enrolled, 1);
    if (commit.arm_pump)
        S_task_channel_queue_notice(aTHX_ commit.channel_fields,
                                    commit.scheduler, commit.ready,
                                    commit.notice);
    XSRETURN_EMPTY;
}

static XS(S_task_channel_close)
{
    dXSARGS;
    HV *fields;
    AV *senders, *receivers;
    SV **closed;
    bool was_closed;
    task_channel_commit_data commit;
    if (items != 1)
        croak_xs_usage(cv, "channel");
    fields = S_task_channel_fields(aTHX_ ST(0));
    if (!fields)
        croak_xs_usage(cv, "channel");
    senders = S_task_channel_array(aTHX_ fields, STR_WITH_LEN("senders"));
    receivers = S_task_channel_array(aTHX_ fields, STR_WITH_LEN("receivers"));
    if (!S_task_channel_array(aTHX_ fields, STR_WITH_LEN("items")))
        croak_xs_usage(cv, "channel");
    closed = hv_fetchs(fields, "closed", 0);
    if (!senders || !receivers || !closed || SvMAGICAL(*closed)
        || SvREADONLY(*closed) || SvROK(*closed))
        croak_xs_usage(cv, "channel");
    was_closed = SvTRUE(*closed);
    Zero(&commit, 1, task_channel_commit_data);
    commit.channel = ST(0);
    commit.channel_fields = fields;
    S_task_channel_compact(aTHX_ senders);
    S_task_channel_compact(aTHX_ receivers);
    if (AvFILLp(senders) >= 0 || AvFILLp(receivers) >= 0)
        S_task_channel_prepare_arm(aTHX_ &commit, FALSE);
    if (!was_closed) {
        (void)SvIOK_only(*closed);
        SvIV_set(*closed, 1);
    }
    if (commit.arm_pump)
        S_task_channel_queue_notice(aTHX_ commit.channel_fields,
                                    commit.scheduler, commit.ready,
                                    commit.notice);
    ST(0) = boolSV(!was_closed);
    XSRETURN(1);
}

static XS(S_task_channel_pump_one)
{
    dXSARGS;
    HV *fields;
    AV *buffer, *senders, *receivers;
    SV **capacity, **head;
    UV size;
    SV *task, *input;
    task_channel_commit_data commit;
    bool published;
    if (items != 1)
        croak_xs_usage(cv, "channel");
    fields = S_task_channel_fields(aTHX_ ST(0));
    if (!fields)
        croak_xs_usage(cv, "channel");
    buffer = S_task_channel_array(aTHX_ fields, STR_WITH_LEN("items"));
    senders = S_task_channel_array(aTHX_ fields, STR_WITH_LEN("senders"));
    receivers = S_task_channel_array(aTHX_ fields, STR_WITH_LEN("receivers"));
    capacity = hv_fetchs(fields, "capacity", 0);
    if (!buffer || !senders || !receivers || !capacity || SvMAGICAL(*capacity)
        || !SvIOK(*capacity) || !SvUV(*capacity))
        croak_xs_usage(cv, "channel");
    S_task_channel_compact(aTHX_ senders);
    S_task_channel_compact(aTHX_ receivers);
    size = S_task_channel_size(buffer);

    if (AvFILLp(receivers) >= 0
        && (size || S_task_channel_closed(aTHX_ fields))) {
        head = av_fetch(receivers, 0, 0);
        task = head && SvROK(*head) ? *head : NULL;
        if (!task || !S_task_channel_init_commit(aTHX_ task,
                size ? TASK_CHANNEL_RECEIVE_ITEM : TASK_CHANNEL_RECEIVE_EOF, &commit))
            XSRETURN_IV(0);
        if (size) {
            AV *result = newAV();
            av_extend(result, 1);
            av_push(result, newSViv(1));
            av_push(result, newSV(0));
            commit.result = result;
            commit.result_item = av_fetch(result, 1, 0);
            head = av_fetch(buffer, 0, 0);
            if (!head)
                XSRETURN_IV(0);
            commit.item = sv_2mortal(SvREFCNT_inc(*head));
            input = sv_2mortal(newRV_noinc(MUTABLE_SV(result)));
        } else {
            AV *result = newAV();
            av_extend(result, 1);
            av_push(result, newSViv(0));
            av_push(result, newSV(0));
            input = sv_2mortal(newRV_noinc(MUTABLE_SV(result)));
        }
    }
    else if (AvFILLp(senders) >= 0
        && (S_task_channel_closed(aTHX_ fields)
            || (size < SvUV(*capacity)
                && S_task_channel_send_fits(aTHX_ fields, buffer, *av_fetch(senders, 0, 0))))) {
        head = av_fetch(senders, 0, 0);
        task = head && SvROK(*head) ? *head : NULL;
        if (!task || !S_task_channel_init_commit(aTHX_ task,
                S_task_channel_closed(aTHX_ fields) ? TASK_CHANNEL_SEND_CLOSED
                                              : TASK_CHANNEL_SEND, &commit))
            XSRETURN_IV(0);
        input = boolSV(commit.action == TASK_CHANNEL_SEND);
        input = sv_2mortal(newSVsv(input));
        if (commit.action == TASK_CHANNEL_SEND)
            av_extend(buffer, AvFILLp(buffer) + 1);
    }
    else {
        XSRETURN_IV(0);
    }

    published = S_task_channel_publication(aTHX_ cv, task, 2, input, &commit);
    ST(0) = boolSV(published);
    XSRETURN(1);
}

static XS(S_task_channel_pump_finish)
{
    dXSARGS;
    HV *fields;
    SV **queued;
    SV *active;
    UV scheduler_id;
    task_channel_commit_data commit;
    if (items != 1)
        croak_xs_usage(cv, "channel");
    fields = S_task_channel_fields(aTHX_ ST(0));
    if (!fields)
        croak_xs_usage(cv, "channel");
    queued = hv_fetchs(fields, "pump_queued", 0);
    if (!queued || SvMAGICAL(*queued) || SvREADONLY(*queued) || SvROK(*queued))
        croak_xs_usage(cv, "channel");
    active = get_sv("XPerl::Task::SCHEDULER", 0);
    if (active && SvROK(active) && SvTYPE(SvRV(active)) == SVt_PVHV
        && S_task_channel_scheduler_id(aTHX_ MUTABLE_HV(SvRV(active)),
                                       &scheduler_id)
        && SvIOK(*queued) && SvUV(*queued) == scheduler_id) {
        (void)SvIOK_only(*queued);
        SvIV_set(*queued, 0);
    }
    if (S_task_channel_ready(aTHX_ fields)) {
        Zero(&commit, 1, task_channel_commit_data);
        commit.channel = ST(0);
        commit.channel_fields = fields;
        S_task_channel_prepare_arm(aTHX_ &commit, FALSE);
        if (commit.arm_pump)
            S_task_channel_queue_notice(aTHX_ commit.channel_fields,
                                        commit.scheduler, commit.ready,
                                        commit.notice);
    }
    XSRETURN_EMPTY;
}

static XS(S_task_channel_cancel)
{
    dXSARGS;
    task_channel_commit_data commit;
    bool published;
    if (items != 2)
        croak_xs_usage(cv, "task, exception");
    if (!S_task_channel_init_commit(aTHX_ ST(0), TASK_CHANNEL_CANCEL, &commit))
        croak_xs_usage(cv, "task, exception");
    {
        /* Retiring a channel operation is a cancellation, not a failure
         * to report if nothing observes it. */
        HV * const fields = S_tc_task(aTHX_ ST(0));
        tc_data * const data = fields ? S_tc_data_find(fields) : NULL;
        if (data)
            TD_FLAG_SET(data, failure_observed, 1);
    }
    if (commit.enrolled)
        S_task_channel_prepare_arm(aTHX_ &commit, TRUE);
    published = S_task_channel_publication(aTHX_ cv, ST(0), 3, ST(1), &commit);
    ST(0) = boolSV(published);
    XSRETURN(1);
}

typedef struct {
    HV *scheduler;
    AV *ready;
    tc_data *group;
    SV *epoch, *notice;
} task_group_notice;

typedef struct {
    HV *fields, *parent_fields, *data, *members, *own_data;
    tc_data *task_data;
    SV *parent, *key, *remaining, *open, *body_done, *failed;
    SV *payload;
    bool body, retire_group, own_failed;
    task_group_notice notice;
} task_group_commit;

static SV *
S_task_group_number(pTHX_ HV *fields, const char *name, I32 length)
{
    SV **slot = hv_fetch(fields, name, length, 0);
    return slot && !SvMAGICAL(*slot) && SvIOK(*slot) && !SvREADONLY(*slot)
        && !SvROK(*slot) && !SvOOK(*slot) ? *slot : NULL;
}

static void
S_task_group_set_uv(SV *target, UV value)
{
    (void)SvIOK_only(target);
    SvUV_set(target, value);
    SvIsUV_on(target);
}

static bool
S_task_group_prepare_notice(pTHX_ HV *fields, task_group_notice *notice)
{
    SV *active = get_sv("XPerl::Task::SCHEDULER", 0);
    SV **slot;
    Zero(notice, 1, task_group_notice);
    if (!active || !SvROK(active) || SvTYPE(SvRV(active)) != SVt_PVHV)
        return FALSE;
    notice->scheduler = MUTABLE_HV(SvRV(active));
    slot = S_task_sched_slot(aTHX_ notice->scheduler, SCS_closing);
    if (slot && SvTRUE(*slot))
        return FALSE;
    notice->group = S_tc_data_find(fields);
    notice->epoch = S_task_sched_number(aTHX_ notice->scheduler, SCS_epoch);
    slot = S_task_sched_slot(aTHX_ notice->scheduler, SCS_ready);
    if (!notice->group || !notice->epoch || !slot || !SvROK(*slot)
        || SvTYPE(SvRV(*slot)) != SVt_PVAV || SvMAGICAL(SvRV(*slot))
        || SvREADONLY(SvRV(*slot)))
        return FALSE;
    notice->ready = MUTABLE_AV(SvRV(*slot));
    notice->notice = sv_2mortal(newRV_inc(MUTABLE_SV(fields)));
    av_extend(notice->ready, AvFILLp(notice->ready) + 2);
    return TRUE;
}

static void
S_task_group_queue_notice(pTHX_ task_group_notice *notice)
{
    if (notice->notice && !TD_FLAG(notice->group, queued)) {
        av_push(notice->ready, SvREFCNT_inc(notice->notice));
        TD_FLAG_SET(notice->group, queued, 1);
        S_task_group_set_uv(notice->epoch, SvUV(notice->epoch) + 1);
    }
    PERL_UNUSED_CONTEXT;
}

/* Install membership before the fresh execution joins the run. The group
 * owns the member; the reverse link is weak and only identifies its owner. */
static XS(S_task_group_admit)
{
    dXSARGS;
    HV *fields, *data, *members, *member;
    tc_data *member_data;
    SV *open, *remaining, *owner, *body, *key, *reference;
    SV **owner_slot, **body_slot;
    HE *entry;
    if (items != 3 || SvMAGICAL(ST(2)) || !SvIOK(ST(2)))
        croak_xs_usage(cv, "group task, fresh member task, body flag");
    fields = S_async_task_fields(aTHX_ ST(0));
    member = S_async_task_fields(aTHX_ ST(1));
    member_data = S_async_task_data(aTHX_ ST(1));
    data = S_task_plain_ref_map(aTHX_ TD_GET(S_async_task_data(aTHX_ ST(0)), group));
    open = data ? S_task_group_number(aTHX_ data, STR_WITH_LEN("open")) : NULL;
    remaining = data ? S_task_group_number(aTHX_ data, STR_WITH_LEN("remaining")) : NULL;
    if (!open || !remaining || !SvTRUE(open))
        PERL_THROW_ERROR_ASYNC_GROUP_CLOSED();
    {
        HV *request = S_task_plain_map(aTHX_ data, STR_WITH_LEN("cancel_task"));
        const tc_data *cancel = request ? S_tc_data_find(request) : NULL;
        if (!cancel || cancel->state >= 2)
            PERL_THROW_ERROR_ASYNC_GROUP_CLOSED();
    }
    members = S_task_plain_map(aTHX_ data, STR_WITH_LEN("members"));
    if (!members || member_data->state >= 2 || TD_HAS(member_data, group_owner)
        || SvUV(remaining) == UV_MAX)
        croak_xs_usage(cv, "group task, fresh member task, body flag");
    key = sv_2mortal(S_task_new_identity(aTHX_ PTR2UV(member)));
    entry = hv_fetch_ent(members, key, 1, 0);
    if (!entry || SvOK(HeVAL(entry)))
        croak_xs_usage(cv, "group task, fresh member task, body flag");
    owner = sv_2mortal(newRV_inc(MUTABLE_SV(fields)));
    sv_rvweaken(owner);
    body = sv_2mortal(newSViv(SvTRUE(ST(2))));
    reference = sv_2mortal(newRV_inc(MUTABLE_SV(member)));
    (void)hv_fetchs(member, "group_body", 1);
    owner_slot = &TD_GET(member_data, group_owner);
    body_slot = hv_fetchs(member, "group_body", 0);
    sv_2mortal(HeVAL(entry));
    if (*owner_slot)
        sv_2mortal(*owner_slot);
    sv_2mortal(*body_slot);
    *owner_slot = SvREFCNT_inc(owner);
    *body_slot = SvREFCNT_inc(body);
    HeVAL(entry) = SvREFCNT_inc(reference);
    S_task_group_set_uv(remaining, SvUV(remaining) + 1);
    XSRETURN_EMPTY;
}

static bool
S_task_group_publish_validate(pTHX_ void *opaque, SV *payload, bool success)
{
    task_group_commit *commit = (task_group_commit *)opaque;
    SV **slot;
    HE *entry;
    PERL_UNUSED_ARG(success);
    commit->payload = payload;
    if (commit->retire_group) {
        HV *data = S_task_plain_ref_map(aTHX_ TD_GET(commit->task_data, group));
        SV *failed = data ? S_task_group_number(aTHX_ data, STR_WITH_LEN("failed")) : NULL;
        if (data != commit->own_data || !failed || !!SvTRUE(failed) != commit->own_failed)
            return FALSE;
    }
    if (!commit->parent)
        return TRUE;
    slot = &TD_GET(commit->task_data, group_owner);
    if (!*slot || !SvROK(*slot) || SvRV(*slot) != SvRV(commit->parent))
        return FALSE;
    entry = hv_fetch_ent(commit->members, commit->key, 0, 0);
    slot = entry ? &HeVAL(entry) : NULL;
    if (!slot || !SvROK(*slot) || SvRV(*slot) != MUTABLE_SV(commit->fields)
        || !SvUV(commit->remaining))
        return FALSE;
    S_task_prepare_deletes(aTHX_ commit->members, 1);
    if (commit->notice.notice)
        av_extend(commit->notice.ready, AvFILLp(commit->notice.ready) + 2);
    return TRUE;
}

/* Member terminal state, body sealing, failure selection and outstanding
 * membership change together. No observer can see a half-finished member. */
static void
S_task_group_publish_commit(pTHX_ void *opaque, bool success)
{
    task_group_commit *commit = (task_group_commit *)opaque;
    if (commit->parent) {
        if (commit->body) {
            if (success) {
                SV **slot = hv_fetchs(commit->data, "body_value", 0);
                SV *old = *slot;
                *slot = SvREFCNT_inc(commit->payload);
                SvREFCNT_dec(old);
            }
            S_task_group_set_uv(commit->body_done, 1);
            S_task_group_set_uv(commit->open, 0);
        }
        /* The group reports its members' failures through its own result. */
        if (!success)
            TD_FLAG_SET(commit->task_data, failure_observed, 1);
        if (!success && !SvTRUE(commit->failed)) {
            SV **slot = hv_fetchs(commit->data, "failure", 0);
            SV *old = *slot;
            *slot = SvREFCNT_inc(commit->payload);
            SvREFCNT_dec(old);
            S_task_group_set_uv(commit->failed, 1);
            S_task_group_set_uv(commit->open, 0);
        }
        S_task_group_set_uv(commit->remaining, SvUV(commit->remaining) - 1);
        (void)hv_delete_ent(commit->members, commit->key, G_DISCARD, 0);
        /* The publication holds the old values, so these cannot free them. */
        SvREFCNT_dec(TD_GET(commit->task_data, group_owner));
        TD_GET(commit->task_data, group_owner) = NULL;
        (void)hv_deletes(commit->fields, "group_body", G_DISCARD);
        S_task_group_queue_notice(aTHX_ &commit->notice);
    }
    if (commit->retire_group) {
        SvREFCNT_dec(TD_GET(commit->task_data, group));
        TD_GET(commit->task_data, group) = NULL;
    }
}

static XS(S_task_group_publish)
{
    dXSARGS;
    task_group_commit commit;
    task_state_publication publication;
    bool published;
    IV outcome;
    SV *payload;
    SV **owner, **slot;
    HV *own_data;
    if (items != 3 || SvMAGICAL(ST(1)) || !SvIOK(ST(1))
        || (SvIV(ST(1)) != 2 && SvIV(ST(1)) != 3))
        croak_xs_usage(cv, "member task, terminal state, value");
    Zero(&commit, 1, task_group_commit);
    outcome = SvIV(ST(1));
    payload = ST(2);
    commit.fields = S_async_task_fields(aTHX_ ST(0));
    commit.task_data = S_async_task_data(aTHX_ ST(0));
    own_data = S_task_plain_ref_map(aTHX_ TD_GET(commit.task_data, group));
    if (own_data) {
        SV *remaining = S_task_group_number(aTHX_ own_data, STR_WITH_LEN("remaining"));
        SV *open = S_task_group_number(aTHX_ own_data, STR_WITH_LEN("open"));
        if (!remaining || !open || SvUV(remaining) || SvTRUE(open))
            XSRETURN_IV(0);
        commit.retire_group = TRUE;
        commit.own_data = own_data;
        {
            SV *failed = S_task_group_number(aTHX_ own_data, STR_WITH_LEN("failed"));
            if (!failed)
                croak_xs_usage(cv, "member task, terminal state, value");
            commit.own_failed = SvTRUE(failed);
            outcome = commit.own_failed ? 3 : 2;
            slot = commit.own_failed ? hv_fetchs(own_data, "failure", 0)
                                     : hv_fetchs(own_data, "body_value", 0);
            if (!slot)
                croak_xs_usage(cv, "member task, terminal state, value");
            payload = *slot;
        }
        sv_2mortal(SvREFCNT_inc_simple_NN(TD_GET(commit.task_data, group)));
    }
    owner = &TD_GET(commit.task_data, group_owner);
    if (*owner && SvROK(*owner)) {
        STRLEN key_length;
        const char *key_bytes;
        commit.parent = sv_2mortal(newRV_inc(SvRV(*owner)));
        commit.parent_fields = S_async_task_fields(aTHX_ commit.parent);
        commit.data = S_task_plain_ref_map(aTHX_
            TD_GET(S_async_task_data(aTHX_ commit.parent), group));
        commit.members = commit.data
            ? S_task_plain_map(aTHX_ commit.data, STR_WITH_LEN("members")) : NULL;
        if (!commit.members)
            croak_xs_usage(cv, "member task, terminal state, value");
        sv_2mortal(newRV_inc(MUTABLE_SV(commit.data)));
        sv_2mortal(newRV_inc(MUTABLE_SV(commit.members)));
        commit.remaining = S_task_group_number(aTHX_ commit.data, STR_WITH_LEN("remaining"));
        commit.open = S_task_group_number(aTHX_ commit.data, STR_WITH_LEN("open"));
        commit.body_done = S_task_group_number(aTHX_ commit.data, STR_WITH_LEN("body_done"));
        commit.failed = S_task_group_number(aTHX_ commit.data, STR_WITH_LEN("failed"));
        slot = hv_fetchs(commit.fields, "group_body", 0);
        if (!commit.remaining || !commit.open || !commit.body_done || !commit.failed
            || !slot || SvMAGICAL(*slot) || !SvIOK(*slot))
            croak_xs_usage(cv, "member task, terminal state, value");
        commit.body = SvTRUE(*slot);
        commit.key = sv_2mortal(S_task_new_identity(aTHX_ PTR2UV(commit.fields)));
        key_bytes = SvPV(commit.key, key_length);
        S_task_hold_delete_value(aTHX_ commit.members, key_bytes, key_length);
        S_task_hold_delete_value(aTHX_ commit.data, STR_WITH_LEN("body_value"));
        S_task_hold_delete_value(aTHX_ commit.data, STR_WITH_LEN("failure"));
        sv_2mortal(SvREFCNT_inc_simple_NN(*owner));
        S_task_hold_delete_value(aTHX_ commit.fields, STR_WITH_LEN("group_body"));
        (void)S_task_group_prepare_notice(aTHX_ commit.parent_fields, &commit.notice);
    }
    if (!commit.parent && !commit.retire_group)
        croak_xs_usage(cv, "member task, terminal state, value");
    S_task_prepare_deletes(aTHX_ commit.fields, 1);
    publication.data = &commit;
    publication.validate = S_task_group_publish_validate;
    publication.commit = S_task_group_publish_commit;
    published = S_task_publish(aTHX_ cv, ST(0), outcome, payload,
                               NULL, NULL, &publication, FALSE);
    ST(0) = boolSV(published);
    XSRETURN(1);
}

static XS(S_task_group_queue)
{
    dXSARGS;
    task_group_notice notice;
    HV *fields;
    if (items != 1)
        croak_xs_usage(cv, "group task");
    fields = S_async_task_fields(aTHX_ ST(0));
    if (S_task_group_prepare_notice(aTHX_ fields, &notice))
        S_task_group_queue_notice(aTHX_ &notice);
    XSRETURN_EMPTY;
}

static XS(S_task_group_stop)
{
    dXSARGS;
    HV *fields, *data;
    tc_data *task_data;
    SV *failed, *open, *error, *old;
    SV **slot;
    task_group_notice notice;
    if (items != 2)
        croak_xs_usage(cv, "group task, reason");
    fields = S_async_task_fields(aTHX_ ST(0));
    task_data = S_async_task_data(aTHX_ ST(0));
    data = S_task_plain_ref_map(aTHX_ TD_GET(task_data, group));
    if (!data)
        XSRETURN_IV(0);
    sv_2mortal(newRV_inc(MUTABLE_SV(data)));
    failed = S_task_group_number(aTHX_ data, STR_WITH_LEN("failed"));
    open = S_task_group_number(aTHX_ data, STR_WITH_LEN("open"));
    if (!failed || !open)
        croak_xs_usage(cv, "group task, reason");
    if (SvTRUE(failed))
        XSRETURN_IV(0);
    error = sv_mortalcopy(ST(1));
    (void)S_task_group_prepare_notice(aTHX_ fields, &notice);
    if (SvTRUE(failed) || S_task_plain_ref_map(aTHX_ TD_GET(task_data, group)) != data)
        XSRETURN_IV(0);
    slot = hv_fetchs(data, "failure", 0);
    if (!slot)
        croak_xs_usage(cv, "group task, reason");
    old = sv_2mortal(SvREFCNT_inc(*slot));
    *slot = SvREFCNT_inc(error);
    S_task_group_set_uv(failed, 1);
    S_task_group_set_uv(open, 0);
    S_task_group_queue_notice(aTHX_ &notice);
    SvREFCNT_dec(old);
    XSRETURN_IV(1);
}

static XS(S_task_validate_inputs)
{
    dXSARGS;
    for (Stack_off_t i = 0; i < items; ++i) {
        (void)S_async_task_data(aTHX_ sv_mortalcopy(ST(i)));
    }
    XSRETURN_EMPTY;
}

static XS(S_task_publish_collection)
{
    dXSARGS;
    bool published;
    if (items != 3 || SvMAGICAL(ST(1)) || !SvIOK(ST(1))
        || (SvIV(ST(1)) != 2 && SvIV(ST(1)) != 3))
        croak_xs_usage(cv, "task, terminal state, value");
    (void)S_async_task_fields(aTHX_ ST(0));
    published = S_task_publish(aTHX_ cv, ST(0), SvIV(ST(1)), ST(2),
                               NULL, NULL, NULL, TRUE);
    ST(0) = boolSV(published);
    XSRETURN(1);
}

static AV *
S_task_collection_array(pTHX_ HV *fields, const char *name, I32 length)
{
    SV **slot = hv_fetch(fields, name, length, 0);
    if (!slot || SvMAGICAL(*slot) || !SvROK(*slot)
        || SvTYPE(SvRV(*slot)) != SVt_PVAV || SvMAGICAL(SvRV(*slot))
        || SvREADONLY(SvRV(*slot)))
        return NULL;
    return MUTABLE_AV(SvRV(*slot));
}

/* Queue ownership and its activation marker must agree even if a signal
 * throws as soon as we return to Perl. Allocate first, then publish both
 * without running Perl or allocating memory. */
static XS(S_task_queue_collection)
{
    dXSARGS;
    HV *fields, *data, *scheduler;
    tc_data *task_data;
    AV *ready, *record;
    SV **slot, *activated, *notice;
    const char *usage = "task, collection";
    if (items != 2)
        croak_xs_usage(cv, usage);
    fields = S_async_task_fields(aTHX_ ST(0));
    task_data = S_async_task_data(aTHX_ ST(0));
    data = S_task_plain_ref_map(aTHX_ TD_GET(task_data, collection));
    if (!data || !SvROK(ST(1)) || SvRV(ST(1)) != MUTABLE_SV(data))
        XSRETURN_EMPTY;
    slot = hv_fetchs(data, "activated", 1);
    activated = *slot;
    if (SvMAGICAL(activated) || SvREADONLY(activated) || SvROK(activated))
        croak_xs_usage(cv, usage);
    if (task_data->state >= 2 || SvTRUE(activated))
        XSRETURN_EMPTY;
    SvUPGRADE(activated, SVt_IV);
    {
        SV *active = get_sv("XPerl::Task::SCHEDULER", 0);
        if (!active || !SvROK(active) || SvTYPE(SvRV(active)) != SVt_PVHV)
            croak_xs_usage(cv, usage);
        scheduler = MUTABLE_HV(SvRV(active));
    }
    ready = S_task_sched_array(aTHX_ scheduler, SCS_ready);
    if (!ready)
        croak_xs_usage(cv, usage);
    record = newAV();
    notice = sv_2mortal(newRV_noinc(MUTABLE_SV(record)));
    av_push(record, newRV_inc(MUTABLE_SV(fields)));
    av_push(record, newSVpvs("collection"));
    av_extend(ready, AvFILLp(ready) + 1);
    (void)SvIOK_only(activated);
    SvIV_set(activated, 1);
    TD_FLAG_SET(task_data, queued, 1);
    av_push(ready, SvREFCNT_inc(notice));
    XSRETURN_EMPTY;
}

/* Admission belongs to the live collection. Once admitted, an input is
 * borrowed work owned by the run, and cancelling the collection does not
 * revoke it. Neither weak queue can be left half-installed by a signal. */
static XS(S_task_subscribe_collection)
{
    dXSARGS;
    HV *fields, *data, *source, *node;
    tc_data *task_data, *source_data, *node_data;
    AV *nodes, *waiters = NULL;
    SV *subscription, *weak_notice = NULL;
    const char *usage = "task, collection, input, index";
    if (items != 4 || SvMAGICAL(ST(3)) || !SvIOK(ST(3)))
        croak_xs_usage(cv, usage);
    fields = S_async_task_fields(aTHX_ ST(0));
    task_data = S_async_task_data(aTHX_ ST(0));
    data = S_task_plain_ref_map(aTHX_ TD_GET(task_data, collection));
    if (!data || !SvROK(ST(1)) || SvRV(ST(1)) != MUTABLE_SV(data))
        XSRETURN_UNDEF;
    if (task_data->state >= 2)
        XSRETURN_UNDEF;
    source = S_async_task_fields(aTHX_ ST(2));
    source_data = S_async_task_data(aTHX_ ST(2));
    nodes = S_task_collection_array(aTHX_ data, STR_WITH_LEN("nodes"));
    if (!nodes)
        croak_xs_usage(cv, usage);
    if (source_data->state < 2) {
        SV * const queue = TD_GET(source_data, waiters);
        waiters = queue && !SvMAGICAL(queue) && SvROK(queue)
            && SvTYPE(SvRV(queue)) == SVt_PVAV && !SvMAGICAL(SvRV(queue))
            && !SvREADONLY(SvRV(queue)) ? MUTABLE_AV(SvRV(queue)) : NULL;
        if (!waiters)
            croak_xs_usage(cv, usage);
        /* Terminal owners can disappear before Perl compacts their queues.
         * Trim dead trailing weak slots here, so repeated abandoned
         * collections do not accumulate an unbounded empty suffix. */
        while (AvFILLp(waiters) >= 0) {
            SV **last = av_fetch(waiters, AvFILLp(waiters), 0);
            if (last && SvOK(*last))
                break;
            sv_2mortal(av_pop(waiters));
        }
    }
    node = newHV();
    subscription = sv_2mortal(newRV_noinc(MUTABLE_SV(node)));
    node_data = S_tc_data_attach(aTHX_ node);
    (void)hv_stores(node, "index", S_task_new_identity(aTHX_ SvUV(ST(3))));
    {
        SV *owner = newRV_inc(MUTABLE_SV(fields));
        SV *dependency = newRV_inc(MUTABLE_SV(source));
        sv_rvweaken(owner);
        sv_rvweaken(dependency);
        TD_GET(node_data, collection_owner) = owner;
        TD_GET(node_data, dependency) = dependency;
    }
    av_extend(nodes, AvFILLp(nodes) + 1);
    if (waiters) {
        weak_notice = sv_mortalcopy(subscription);
        sv_rvweaken(weak_notice);
        av_extend(waiters, AvFILLp(waiters) + 1);
    }
    av_push(nodes, SvREFCNT_inc(subscription));
    if (waiters)
        av_push(waiters, SvREFCNT_inc(weak_notice));
    ST(0) = subscription;
    XSRETURN(1);
}

static bool
S_task_publish_deferred(pTHX_ CV *cv, SV *resolver, IV outcome, SV *input)
{
    HV *owner;
    SV **slot, *task;
    const char *usage = "resolver, terminal state, value";

    if (!SvROK(resolver) || SvTYPE(SvRV(resolver)) != SVt_PVHV
        || (SvMAGICAL(SvRV(resolver))
            && !S_task_identity_magic_only(aTHX_ SvRV(resolver)))
        || (outcome != 2 && outcome != 3))
        croak_xs_usage(cv, usage);
    owner = MUTABLE_HV(SvRV(resolver));
    slot = hv_fetchs(owner, "task", 0);
    if (!slot)
        return FALSE;
    task = sv_mortalcopy(*slot);
    return S_task_publish(aTHX_ cv, task, outcome, input, owner, NULL, NULL, FALSE);
}

/* A weak anchor identifies the last future timer in a previous ordered
 * scan. Refetch the entry: compaction moves entries, and a different task
 * may reuse a cancelled task's address. Return undef for a full scan, zero
 * for an empty suffix, or the ID of the single later registration. */
static XS(S_task_timer_after)
{
    dXSARGS;
    HV *timers;
    SV **slot;
    HE *anchor;
    UV result = 0;
    U32 index, limit;

    if (items != 3)
        croak_xs_usage(cv, "timers, anchor, id");
    if ((PL_signals & PERL_SIGNALS_UNSAFE_FLAG) || !SvROK(ST(0))
        || SvTYPE(SvRV(ST(0))) != SVt_PVHV || !SvROK(ST(1))
        || !SvOK(ST(2)) || SvROK(ST(2)) || SvGMAGICAL(ST(2)))
        XSRETURN_UNDEF;
    timers = MUTABLE_HV(SvRV(ST(0)));
    if (SvMAGICAL(timers) || HvIS_LINEAR(timers))
        XSRETURN_UNDEF;
    anchor = hv_fetch_ent(timers, ST(2), 0, 0);
    if (!anchor)
        XSRETURN_UNDEF;
    slot = &HeVAL(anchor);
    if (SvGMAGICAL(*slot) || !SvROK(*slot) || SvRV(*slot) != SvRV(ST(1))
        || !HvENTRY_INDEX(timers, slot, index))
        XSRETURN_UNDEF;
    limit = HvENTRY_LIMIT(timers);
    /* A formerly large registry can have many vacant positions. Spend no
     * more suffix probes than there are live timers before falling back. */
    if (limit - index - 1 > HvUSEDKEYS(timers))
        XSRETURN_UNDEF;
    for (++index; index < limit; ++index) {
        HE *entry = HvENTRY_FIRST(timers, index);
        if (!entry || HeVAL(entry) == &PL_sv_placeholder)
            continue;
        if (result || SvGMAGICAL(HeVAL(entry)) || !SvROK(HeVAL(entry)))
            XSRETURN_UNDEF;
        result = PTR2UV(SvRV(HeVAL(entry)));
    }
    XSRETURN_UV(result);
}

static XS(S_task_resolver_publish)
{
    dXSARGS;
    bool published;
    if (items != 3 || SvMAGICAL(ST(1)) || !SvIOK(ST(1)))
        croak_xs_usage(cv, "resolver, terminal state, value");
    published = S_task_publish_deferred(aTHX_ cv, ST(0), SvIV(ST(1)), ST(2));
    ST(0) = boolSV(published);
    XSRETURN(1);
}

static XS(S_task_resolver_destroy)
{
    dXSARGS;
    SV **abandonment;
    dSAVE_ERRNO;
    if (items != 1 || PL_phase == PERL_PHASE_DESTRUCT
        || !SvROK(ST(0)) || SvTYPE(SvRV(ST(0))) != SVt_PVHV)
        XSRETURN_EMPTY;
    abandonment = hv_fetchs(MUTABLE_HV(SvRV(ST(0))), "abandonment", 0);
    if (abandonment) {
        /* Abandonment tells waiters that no result is coming. Like a
         * cancellation, it is not a failure to report when none listen. */
        SV ** const task = hv_fetchs(MUTABLE_HV(SvRV(ST(0))), "task", 0);
        HV * const fields = task ? S_tc_task(aTHX_ *task) : NULL;
        tc_data * const data = fields ? S_tc_data_find(fields) : NULL;
        if (data && data->state < 2)
            TD_FLAG_SET(data, failure_observed, 1);
        (void)S_task_publish_deferred(aTHX_ cv, ST(0), 3, *abandonment);
    }
    RESTORE_ERRNO;
    XSRETURN_EMPTY;
}

/* Signal handlers can run at any op boundary, including in the middle of
 * the scheduler's own bookkeeping. A handler that dies there has its
 * exception caught by whichever internal eval it lands in, and one that
 * calls back into the scheduler sees half-updated state. The scheduler
 * holds signals in its critical sections with
 *
 *     local $XPerl::Task::SIGNAL_HOLD = $XPerl::Task::SIGNAL_HOLD + 1;
 *
 * The variable reads and writes the current execution's count, and local
 * restores it when the scope ends, including by an exception. An XSUB
 * could not do this itself: its save entries end with the call. */
static int
S_task_signal_hold_get(pTHX_ SV *sv, MAGIC *mg)
{
    PERL_UNUSED_ARG(mg);
    sv_setuv(sv, PL_sig_hold);
    return 0;
}

static int
S_task_signal_hold_set(pTHX_ SV *sv, MAGIC *mg)
{
    PERL_UNUSED_ARG(mg);
    /* local sets the new, undefined value before its assignment. Ignore
     * that step, so an outer hold does not lapse in between. */
    if (PL_localizing == 1)
        return 0;
    PL_sig_hold = SvOK(sv) ? (U32)SvUV_nomg(sv) : 0;
    return 0;
}

static MGVTBL S_task_signal_hold_magic = {
    S_task_signal_hold_get, S_task_signal_hold_set, 0, 0, 0, 0, 0, 0
};

/* The count of descriptor closes and replacements made through the core.
 * Returns undef where PerlLIO calls go through a host table that does not
 * count them, so the driver knows it must keep checking every handle. */
static XS(S_task_fd_generation)
{
    dXSARGS;
    if (items)
        croak_xs_usage(cv, "");
#ifdef PERL_IMPLICIT_SYS
    XSRETURN_UNDEF;
#else
    XSRETURN_UV(PL_fd_generation);
#endif
}

/* At suspension, an execution leaves strong any reference to its owner that
 * other code also holds, such as a variable captured by a closure that was
 * handed to a caller. If the other code lets go while the task waits, the
 * reference becomes the execution's alone, and should be weak like the
 * rest. The driver calls this for owned tasks while it is idle. Returns the
 * number of references that other code still shares. */
static XS(S_task_owner_settle)
{
    dXSARGS;
    PERL_GENERATOR *generator;
    AV *shared;
    SV *target;
    AV *alone;
    SSize_t i, kept = 0;

    if (items != 1)
        croak_xs_usage(cv, "fiber");
    if (!S_iterator_is_generator(aTHX_ ST(0)))
        PERL_THROW_ERROR_ASYNC_FIBER_REQUIRED();
    generator = (PERL_GENERATOR *)CvXSUBANY(MUTABLE_CV(SvRV(ST(0)))).any_ptr;
    if (!generator || !generator->owner_shared || !generator->owner
        || !SvROK(generator->owner) || generator->state == PERL_GENERATOR_RUNNING
        || generator->pads_switching)
        XSRETURN_IV(0);

    /* Weakening the last reference frees the owner, and its destructor can
     * drop the task. Keep the execution and the list until we are done. */
    sv_2mortal(SvREFCNT_inc_simple_NN(SvRV(ST(0))));
    shared = MUTABLE_AV(sv_2mortal(SvREFCNT_inc_simple_NN(MUTABLE_SV(generator->owner_shared))));
    target = SvRV(generator->owner);

    /* Closures the frames now hold alone. Our lists hold one count of
     * each reference, as the frame does. */
    alone = MUTABLE_AV(sv_2mortal(MUTABLE_SV(newAV())));
    AvREAL_off(alone);
    if (generator->owner_closures) {
        AV * const held = generator->owner_closures;
        for (i = 0; i <= AvFILLp(held); i++) {
            CV * const closure = S_generator_private_closure(aTHX_ AvARRAY(held)[i], 2);
            if (closure)
                av_push(alone, MUTABLE_SV(closure));
        }
    }
    for (i = 0; i <= AvFILLp(shared); i++) {
        SV * const sv = AvARRAY(shared)[i];
        if (!SvROK(sv) || SvRV(sv) != target || SvWEAKREF(sv))
            continue;
        if (SvREFCNT(sv) != 2 + S_generator_closure_captures(aTHX_ alone, sv)) {
            ++kept;
            continue;
        }
        if (!generator->owner_refs)
            generator->owner_refs = newAV();
        av_push(generator->owner_refs, SvREFCNT_inc_simple_NN(sv));
        sv_rvweaken(sv);
    }
    XSRETURN_IV(kept);
}

/* The driver's delivery point: run pending handlers now, outside any of its
 * evals, so that an exception from one ends the run. */
static XS(S_task_dispatch_signals)
{
    dXSARGS;
    if (items)
        croak_xs_usage(cv, "");
    if (PL_sig_pending) {
        ENTER;
        SAVEI32(PL_sig_hold);
        PL_sig_hold = 0;
        PL_signalhook(aTHX);
        LEAVE;
    }
    XSRETURN_EMPTY;
}

/* Binds a task's execution to its owner. Only the first binding counts. */
static XS(S_task_fiber_owner)
{
    dXSARGS;
    PERL_GENERATOR *generator;
    if (items != 2)
        croak_xs_usage(cv, "fiber, owner");
    if (!S_iterator_is_generator(aTHX_ ST(0)))
        PERL_THROW_ERROR_ASYNC_FIBER_REQUIRED();
    if (!SvROK(ST(1)))
        croak_xs_usage(cv, "fiber, owner");
    generator = (PERL_GENERATOR *)CvXSUBANY(MUTABLE_CV(SvRV(ST(0)))).any_ptr;
    if (generator && !generator->owner) {
        generator->owner = newSVsv(ST(1));
        sv_rvweaken(generator->owner);
    }
    XSRETURN_EMPTY;
}

/* The owner carries weak references to its tasks. When it is freed, the
 * scheduler cancels the ones still pending. Cancelling here would unwind
 * their bodies while the owner's references were still being cleared, so
 * the tasks are only handed over. */
static int
S_task_owner_free(pTHX_ SV *sv, MAGIC *mg)
{
    AV * const tasks = MUTABLE_AV(mg->mg_obj);
    SSize_t i;
    bool live = FALSE;
    PERL_UNUSED_ARG(sv);

    if (!tasks || PL_phase == PERL_PHASE_DESTRUCT)
        return 0;
    for (i = 0; i <= AvFILLp(tasks); i++)
        if (AvARRAY(tasks)[i] && SvROK(AvARRAY(tasks)[i]))
            live = TRUE;
    if (!live || !get_cv("XPerl::Task::_owner_freed", 0))
        return 0;
    {
        dSP;
        ENTER;
        SAVETMPS;
        /* Freeing happens inside ordinary code. Leave its error state alone. */
        save_scalar(PL_errgv);
        save_scalar(PL_errorobjgv);
        /* The interrupted code may be using a reference-counted stack, so
         * call on a stack of our own, as magic_methcall does. */
        PUSHSTACKi(PERLSI_MAGIC);
        PUSHMARK(SP);
        for (i = 0; i <= AvFILLp(tasks); i++) {
            SV * const entry = AvARRAY(tasks)[i];
            if (entry && SvROK(entry))
                XPUSHs(sv_2mortal(newRV_inc(SvRV(entry))));
        }
        PUTBACK;
        call_pv("XPerl::Task::_owner_freed", G_DISCARD | G_EVAL);
        POPSTACK;
        FREETMPS;
        LEAVE;
    }
    return 0;
}

static MGVTBL S_task_owner_magic = { 0, 0, 0, 0, S_task_owner_free, 0, 0, 0 };

static XS(S_task_owner_track)
{
    dXSARGS;
    SV *owner, *entry;
    MAGIC *mg;
    AV *tasks;
    SSize_t i, kept;
    if (items != 2)
        croak_xs_usage(cv, "owner, task");
    if (!SvROK(ST(0)) || !SvROK(ST(1)))
        croak_xs_usage(cv, "owner, task");
    owner = SvRV(ST(0));
    mg = mg_findext(owner, PERL_MAGIC_ext, &S_task_owner_magic);
    if (!mg) {
        tasks = newAV();
        mg = sv_magicext(owner, MUTABLE_SV(tasks), PERL_MAGIC_ext,
                         &S_task_owner_magic, NULL, 0);
        SvREFCNT_dec_NN(tasks);
    }
    tasks = MUTABLE_AV(mg->mg_obj);

    /* Finished tasks leave cleared entries. Compact when the list doubles,
     * so a long-lived owner that starts many tasks stays bounded. */
    if (AvFILLp(tasks) >= 15 && ((AvFILLp(tasks) + 1) & AvFILLp(tasks)) == 0) {
        for (i = kept = 0; i <= AvFILLp(tasks); i++) {
            SV * const old = AvARRAY(tasks)[i];
            if (old && SvROK(old))
                AvARRAY(tasks)[kept++] = old;
            else
                SvREFCNT_dec(old);
        }
        AvFILLp(tasks) = kept - 1;
    }
    entry = newSVsv(ST(1));
    sv_rvweaken(entry);
    av_push(tasks, entry);
    XSRETURN_EMPTY;
}

static XS(S_task_cancel_deferred)
{
    dXSARGS;
    HV *owner;
    SV *resolver;
    if (items != 2)
        croak_xs_usage(cv, "task, exception");
    owner = newHV();
    resolver = sv_2mortal(newRV_noinc(MUTABLE_SV(owner)));
    (void)hv_stores(owner, "task", newSVsv(ST(0)));
    (void)S_task_publish_deferred(aTHX_ cv, resolver, 3, ST(1));
    XSRETURN_EMPTY;
}

static XS(S_task_propagate)
{
    dXSARGS;
    if (items != 1)
        croak_xs_usage(cv, "exception");
    Perl_diag_propagate_exception(aTHX_ sv_mortalcopy(ST(0)));
}

void
Perl_boot_core_generator(pTHX)
{
    PERL_ARGS_ASSERT_BOOT_CORE_GENERATOR;
    newXS_flags("XPerl::Task::_timer_after", S_task_timer_after, __FILE__, "$$$", 0);
    S_tc_boot(aTHX);
    CV * const result_values = newXS_flags("XPerl::Task::_result_values",
        S_task_result_values, __FILE__, "$", 0);
    CvXS_RCSTACK_on(result_values);
    newXS_flags("XPerl::Task::_step", S_async_step, __FILE__, "$$$", 0);
    newXS_flags("XPerl::Task::_close", S_async_close, __FILE__, "$", 0);
    newXS_flags("XPerl::Task::_fiber_owner", S_task_fiber_owner, __FILE__, "$$", 0);
    sv_magicext(get_sv("XPerl::Task::SIGNAL_HOLD", GV_ADD | GV_ADDMULTI), NULL,
                PERL_MAGIC_ext, &S_task_signal_hold_magic, NULL, 0);
    newXS_flags("XPerl::Task::_dispatch_signals", S_task_dispatch_signals, __FILE__, "", 0);
    newXS_flags("XPerl::Task::_fd_generation", S_task_fd_generation, __FILE__, "", 0);
    newXS_flags("XPerl::Task::_owner_track", S_task_owner_track, __FILE__, "$$", 0);
    newXS_flags("XPerl::Task::_owner_settle", S_task_owner_settle, __FILE__, "$", 0);
    newXS_flags("XPerl::Task::Resolver::_publish", S_task_resolver_publish,
                __FILE__, "$$$", 0);
    newXS_flags("XPerl::Task::Resolver::DESTROY", S_task_resolver_destroy,
                __FILE__, "$", 0);
    newXS_flags("XPerl::Task::_cancel_deferred", S_task_cancel_deferred,
                __FILE__, "$$", 0);
    newXS_flags("XPerl::Task::_channel_enroll", S_task_channel_enroll,
                __FILE__, "$", 0);
    newXS_flags("XPerl::Task::_channel_reserve", S_task_channel_reserve,
                __FILE__, "$", 0);
    newXS_flags("XPerl::Task::_channel_close", S_task_channel_close,
                __FILE__, "$", 0);
    newXS_flags("XPerl::Task::_channel_pump_one", S_task_channel_pump_one,
                __FILE__, "$", 0);
    newXS_flags("XPerl::Task::_channel_pump_finish", S_task_channel_pump_finish,
                __FILE__, "$", 0);
    newXS_flags("XPerl::Task::_channel_cancel", S_task_channel_cancel,
                __FILE__, "$$", 0);
    newXS_flags("XPerl::Task::_group_admit", S_task_group_admit,
                __FILE__, "$$$", 0);
    newXS_flags("XPerl::Task::_group_publish", S_task_group_publish,
                __FILE__, "$$$", 0);
    newXS_flags("XPerl::Task::_group_queue", S_task_group_queue,
                __FILE__, "$", 0);
    newXS_flags("XPerl::Task::_group_stop", S_task_group_stop,
                __FILE__, "$$", 0);
    newXS_flags("XPerl::Task::_propagate", S_task_propagate, __FILE__, "$", 0);
    newXS_flags("XPerl::Task::_validate_inputs", S_task_validate_inputs,
                __FILE__, NULL, 0);
    newXS_flags("XPerl::Task::_publish_collection", S_task_publish_collection,
                __FILE__, "$$$", 0);
    newXS_flags("XPerl::Task::_queue_collection", S_task_queue_collection,
                __FILE__, "$$", 0);
    newXS_flags("XPerl::Task::_subscribe_collection", S_task_subscribe_collection,
                __FILE__, "$$$$", 0);
    newXS_flags("XPerl::_Fiber::CLONE_SKIP", XS_generator_clone_skip, __FILE__, "$", 0);
    newXS_flags("iterator::new", &XS_iterator_new,
                __FILE__, "$", 0);
    newXS_flags("iterator::state", &XS_iterator_state,
                __FILE__, "$", 0);
    newXS_flags("iterator::set_state", &XS_iterator_set_state,
                __FILE__, "$$", 0);
    newXS_flags("iterator::exhausted", &XS_iterator_exhausted,
                __FILE__, "$", 0);
    /* Tasks call this terminal test finished, so iterators answer to both
     * names. */
    newXS_flags("iterator::finished", &XS_iterator_exhausted,
                __FILE__, "$", 0);
    newXS_flags("iterator::completed", &XS_iterator_completed,
                __FILE__, "$", 0);
    newXS_flags("iterator::failed", &XS_iterator_failed,
                __FILE__, "$", 0);
    newXS_flags("iterator::running", &XS_iterator_running,
                __FILE__, "$", 0);
    newXS_flags("iterator::ITER", &XS_iterator_ITER, __FILE__, "$", 0);
    newXS_flags("iterator::result", &XS_iterator_result, __FILE__, "$", 0);
    newXS_flags("generator::ITER", &XS_iterator_ITER, __FILE__, "$", 0);
    newXS_flags("generator::result", &XS_iterator_result, __FILE__, "$", 0);
    newXS_flags("iterator::items", &XS_iterator_items, __FILE__, "$", 0);
    newXS_flags("generator::items", &XS_iterator_items, __FILE__, "$", 0);
    {
        /* These use reference-counted stack operations. */
        CV *step = newXS_flags("iterator::step", &XS_iterator_step,
                               __FILE__, "$;@", 0);
        CvXS_RCSTACK_on(step);
        step = newXS_flags("generator::step", &XS_iterator_step,
                           __FILE__, "$;@", 0);
        CvXS_RCSTACK_on(step);
    }
    newXS_flags("generator::exhausted", &XS_generator_exhausted,
                __FILE__, "$", 0);
    newXS_flags("generator::finished", &XS_generator_exhausted,
                __FILE__, "$", 0);
    newXS_flags("generator::completed", &XS_generator_completed,
                __FILE__, "$", 0);
    newXS_flags("generator::failed", &XS_generator_failed,
                __FILE__, "$", 0);
    newXS_flags("generator::running", &XS_generator_running,
                __FILE__, "@", 0);
    newXS_flags("generator::CLONE_SKIP", &XS_generator_clone_skip,
                __FILE__, "$", 0);
    {
        /* A generator is an iterator whether or not generator.pm, which
         * only enables the syntax, is ever loaded. */
        AV *isa = get_av("generator::ISA", GV_ADD | GV_ADDMULTI);
        if (!av_count(isa))
            av_push(isa, newSVpvs("iterator"));
    }
}

static void S_generator_pop_stackinfo(pTHX_ PERL_GENERATOR *generator);
static void S_generator_detach_stackinfo(pTHX_ PERL_GENERATOR *generator);
static void S_generator_attach_stackinfo(pTHX_ PERL_GENERATOR *generator);

static void
S_generator_swap_environment(pTHX_ PERL_GENERATOR *generator, bool entering)
{
    /* Exchange the bindings and their interpreter backing state together.
     * For example, reading $/ uses its GV, while readline uses PL_rs.
     * Neither half of that setting may remain in the caller's environment.
     * These exchanges call no magic and run no Perl code. */
#define SWAP_ENV(field, slot, type) STMT_START { \
    type const saved = (slot);                 \
    (slot) = generator->environment.field;      \
    generator->environment.field = saved;       \
} STMT_END
    /* Two roots may share a glob slot. Reverse the exchanges on departure
     * so that this remains an inverse even when, for example, $/ aliases $_. */
    if (!entering)
        SWAP_ENV(irs, GvSV(generator->environment.rsgv), SV *);
#define SWAP_DEFAULT(field, slot, type) STMT_START { \
    type const saved = (slot);                     \
    (slot) = generator->field;                     \
    generator->field = saved;                      \
} STMT_END
    if (entering) {
        SWAP_DEFAULT(defsv, GvSV(PL_defgv), SV *);
        SWAP_DEFAULT(defav, GvAV(PL_defgv), AV *);
        SWAP_DEFAULT(errsv, GvSV(PL_errgv), SV *);
        SWAP_DEFAULT(errorobj, GvSV(PL_errorobjgv), SV *);
        SWAP_ENV(irs, GvSV(generator->environment.rsgv), SV *);
    }
    else {
        SWAP_DEFAULT(errorobj, GvSV(PL_errorobjgv), SV *);
        SWAP_DEFAULT(errsv, GvSV(PL_errgv), SV *);
        SWAP_DEFAULT(defav, GvAV(PL_defgv), AV *);
        SWAP_DEFAULT(defsv, GvSV(PL_defgv), SV *);
    }
#undef SWAP_DEFAULT
    SWAP_ENV(rs, PL_rs, SV *);
    SWAP_ENV(hinthv, GvHV(PL_hintgv), HV *);
    SWAP_ENV(sig_local_owner, PL_sig_local_owner, bool);
    SWAP_ENV(defoutgv, PL_defoutgv, GV *);
    SWAP_ENV(sortcop, PL_sortcop, OP *);
    SWAP_ENV(sortstash, PL_sortstash, HV *);
    SWAP_ENV(compcv, PL_compcv, CV *);
    SWAP_ENV(comppad_name, PL_comppad_name, PADNAMELIST *);
    SWAP_ENV(comppad_name_fill, PL_comppad_name_fill, PADOFFSET);
    SWAP_ENV(comppad_name_floor, PL_comppad_name_floor, PADOFFSET);
    SWAP_ENV(hints, PL_hints, U32);
    SWAP_ENV(hints_hash, PL_compiling.cop_hints_hash, COPHH *);
    SWAP_ENV(features, PL_compiling.cop_features, struct cop_feature_t);
    SWAP_ENV(prevailing_version, PL_prevailing_version, U16);
    SWAP_ENV(parser, PL_parser, yy_parser *);
    SWAP_ENV(runops, PL_runops, runops_proc_t);
#undef SWAP_ENV
}

/* What an execution displaces while it runs. It is put back when the
 * execution suspends, finishes or is unwound. */
typedef struct execution_resumer {
    PERL_PROCESS_STATE      state;
    SV *                    matches;
    runops_boundary_proc_t  hook;
    void *                  data;
    JMPENV *                restartjmpenv;
} EXECUTION_RESUMER;

/* Make a parked execution the current one again: its stacks, its pads,
 * its interpreter state and its regex match. The resumer's state must
 * already have been saved. The execution's bindings and locals are a
 * separate step, because they can run code and need a JMPENV in place. */
static void
S_execution_install(pTHX_ PERL_GENERATOR *generator)
{
    if (generator->stack_detached)
        S_generator_attach_stackinfo(aTHX_ generator);
    S_generator_install_pads(aTHX_ generator);
    process_state_restore(&generator->process);
    if (generator->match_state)
        S_execution_matches_restore(aTHX_ generator->match_state);
}

/* Put the resumer's bindings, interpreter state and regex match back.
 * None of this runs Perl code. The boundary hook and the restart JMPENV
 * are left to the caller, which restores them at different points on its
 * different ways out. */
static void
S_execution_restore_resumer(pTHX_ PERL_GENERATOR *generator,
                            EXECUTION_RESUMER *resumer, bool swapped)
{
    if (swapped)
        S_generator_swap_environment(aTHX_ generator, FALSE);
    process_state_restore(&resumer->state);
    S_execution_matches_restore(aTHX_ resumer->matches);
}

/* One generator can call another from inside its own run loop. Resuming
 * the callee in the usual way would start a nested loop for it, on a new
 * pair of C frames. Instead the caller's loop enters the callee and carries
 * on with its ops, and comes back to the caller when the callee yields,
 * ends or dies. The executions form a chain from the root, whose resume
 * owns the loop and the JMPENV, down to the one now running.
 *
 * This is what a resume keeps in C locals, held in the callee instead. It
 * is allocated the first time an execution is entered this way and kept.
 *
 * A chain whose root is a task can be suspended whole, by an await or a
 * cede in the execution it is running. Each execution is parked where it
 * stands, its call unfinished, and keeps its link to the one which called
 * it. While they are suspended each caller also records the one it called,
 * in chain_callee, so that resuming the root can find its way back down. */
struct perl_execution_chain {
    EXECUTION_RESUMER   resumer;    /* what the callee displaced */
    PERL_GENERATOR *    parent;     /* the caller, while the call lasts */
    AV *                args;       /* the call's arguments, until entry */
    OP *                return_op;  /* where the caller carries on */
    U8                  gimme;      /* the context of the call */
    bool                swapped;    /* the callee's bindings are installed */
    bool                delegated;  /* entered by the caller's "yield_from" */
};

/* True for an execution which is suspended in the middle of a call some
 * other execution made to it. That caller is waiting on its behalf, and
 * nothing else may call, drive or close it until the call is over or the
 * caller has gone. */
static bool
S_chain_holds(pTHX_ const PERL_GENERATOR *generator)
{
    PERL_UNUSED_CONTEXT;
    return generator->chain && generator->chain->parent
        && generator->chain->parent->chain_callee == generator;
}

/* An execution is being freed. A suspended one it had called stays as it
 * is, still waiting, and the next task to call it takes the wait over. One
 * which had called it is left with a call which can no longer return. */
static void
S_chain_unlink(pTHX_ PERL_GENERATOR *generator)
{
    PERL_UNUSED_CONTEXT;
    if (generator->chain_callee) {
        generator->chain_callee->chain->parent = NULL;
        generator->chain_callee = NULL;
    }
    if (S_chain_holds(aTHX_ generator)) {
        generator->chain->parent->chain_callee = NULL;
        generator->chain->parent = NULL;
    }
}

static void
S_generator_free_tmps(pTHX_ PERL_PROCESS_STATE *process)
{
    PERL_EXECUTION_CONTEXT * const context = &process->context;
    while (context->Itmps_ix >= 0) {
        SV * const sv = context->Itmps_stack[context->Itmps_ix--];
        if (sv) {
            SvTEMP_off(sv);
            SvREFCNT_dec_NN(sv);
        }
    }
}

static void
S_generator_free_process_stacks(pTHX_ PERL_PROCESS_STATE *process)
{
    PERL_EXECUTION_CONTEXT * const context = &process->context;
    S_generator_free_tmps(aTHX_ process);
    Safefree(context->Imarkstack);
    Safefree(context->Isavestack);
    Safefree(context->Iscopestack);
#ifdef DEBUGGING
    Safefree(context->Iscopestack_name);
    context->Iscopestack_name = NULL;
#endif
    Safefree(context->Itmps_stack);
    context->Imarkstack = NULL;
    context->Isavestack = NULL;
    context->Iscopestack = NULL;
    context->Itmps_stack = NULL;
}

static void
S_generator_warn_cleanup(pTHX_ void *data)
{
    const I32 index = PTR2IV(data);
    AV * const errors = MUTABLE_AV(PL_savestack[index].any_sv);
    SSize_t i;

    for (i = 0; i <= AvFILLp(errors); ++i)
        PERL_WARN_WARNING_MISC_EXCEPTION_DURING_CLEANUP(AvARRAY(errors)[i]);
}

static void
S_generator_defer_cleanup_errors(pTHX_ AV *errors)
{
    const I32 index = PL_savestack_ix;
    /* A warning hook can throw. Wait until the free-magic callback has
     * returned so reporting cannot interrupt the wrapper's destruction.
     * A typed save entry lets a cloned interpreter own its copy of the
     * diagnostics. Pass its index rather than a pointer to the AV. */
    SAVEFREESV(errors);
    SAVEDESTRUCTOR_X(S_generator_warn_cleanup, INT2PTR(void *, (IV)index));
}

static void
S_generator_unwind(pTHX_ PERL_GENERATOR *generator, JMPENV *env)
{
    I32 i;
    /* Cleanup must not jump into a handler in the abandoned body. */
    for (i = 0; i <= cxstack_ix; ++i) {
        if (CxTYPE(&cxstack[i]) == CXt_EVAL) {
            cxstack[i].blk_eval.cur_top_env = env;
            cxstack[i].blk_eval.retop = NULL;
        }
        /* An iterator it was calling has been abandoned and did not fail. */
        else if (CxTYPE(&cxstack[i]) == CXt_NULL)
            cxstack[i].blk_iter_call.running = FALSE;
    }
    dounwind(-1);
    generator->eval_active = FALSE;

    /* Destructors can grow the private stacks and create more temporaries.
     * Keep a live eval while draining them, including after process exit
     * has unwound the body's original eval frames. */
    PL_op = (OP *)&generator->invoke;
    create_eval_scope(NULL, PL_stack_base, G_FAKINGEVAL);
    rpp_obliterate_stack_to(0);
    PL_tmps_floor = -1;
    FREETMPS;
    dounwind(-1);
    process_state_save(&generator->process);
}

/* Unwind and release an execution. Returns true if its cleanup code called
 * exit. The caller must then continue the exit with my_exit_jump(). */
static bool
S_generator_free(pTHX_ PERL_GENERATOR *generator, AV *errors)
{
    EXECUTION_RESUMER resumer;
    AV * volatile cleanup_errors = NULL;
    volatile bool exiting = FALSE;

    PERL_ARGS_ASSERT_GENERATOR_FREE;
    /* Unwinding the frames below can free the execution this one called. */
    S_chain_unlink(aTHX_ generator);
    if (generator->stack_pushed) {
        if (PL_phase == PERL_PHASE_DESTRUCT) {
            /* The interpreter's normal context stack is already being torn
             * down.  Do not run scope cleanup against that stack here; the
             * generator's private stack is about to be purged with the rest
             * of the interpreter.  Relink it so S_nuke_stacks() can reclaim
             * its context stack, but do not switch the active PL_* pointers. */
            if (generator->stack_detached)
                S_generator_attach_stackinfo(aTHX_ generator);
            S_generator_free_process_stacks(aTHX_ &generator->process);
            CvDEPTH(generator->body) = 0;
            generator->eval_active = FALSE;
            generator->stack_pushed = FALSE;
        }
        else {
            int ret;
            dJMPENV;

            resumer.hook = PL_runops_boundary_hook;
            resumer.data = PL_runops_boundary_data;
            resumer.restartjmpenv = PL_restartjmpenv;
            resumer.matches = S_execution_matches_prepare(aTHX_ TRUE);
            S_execution_matches_park(aTHX_ resumer.matches);
            process_state_save(&resumer.state);
            S_execution_install(aTHX_ generator);
            const bool bindings_valid = local_bindings_validate(
                generator->local_bindings, &generator->process,
                generator->environment.rsgv);
            /* Locals can use the same slots as the owner's defaults.
             * Install the defaults first, then replay the inner bindings.
             * Parking removes those bindings in the opposite order. */
            S_generator_swap_environment(aTHX_ generator, TRUE);
            if (bindings_valid)
                local_bindings_resume(generator->local_bindings, PL_savestack);
            else
                local_bindings_discard(generator->local_bindings, PL_savestack);
            PL_runops_boundary_hook = NULL;
            PL_runops_boundary_data = NULL;
            JMPENV_PUSH(ret);
            if (ret == 2)
                exiting = TRUE;
            if (ret && ret != 2 && ret != 3) {
                process_state_save(&generator->process);
                JMPENV_POP;
                S_generator_restore_pads(aTHX_ generator);
                S_execution_restore_resumer(aTHX_ generator, &resumer, TRUE);
                PL_runops_boundary_hook = resumer.hook;
                PL_runops_boundary_data = resumer.data;
                PL_restartjmpenv = resumer.restartjmpenv;
                JMPENV_JUMP(ret);
            }
            if (ret == 3) {
                SV * const error = SvROK(PERL_ERROR_OBJ) ? PERL_ERROR_OBJ : ERRSV;
                if (!cleanup_errors)
                    cleanup_errors = errors ? errors : newAV();
                av_push(cleanup_errors, newSVsv(error));
            }
            S_generator_unwind(aTHX_ generator, &cur_env);
            JMPENV_POP;
            S_generator_pop_stackinfo(aTHX_ generator);
            S_generator_restore_pads(aTHX_ generator);
            S_execution_restore_resumer(aTHX_ generator, &resumer, TRUE);
            PL_runops_boundary_hook = resumer.hook;
            PL_runops_boundary_data = resumer.data;
            PL_restartjmpenv = resumer.restartjmpenv;
            S_generator_free_process_stacks(aTHX_ &generator->process);
        }
    }
    else if (generator->process.context.Itmps_stack) {
        S_generator_free_process_stacks(aTHX_ &generator->process);
    }
    S_generator_free_pads(aTHX_ generator);
    local_bindings_free(generator->local_bindings);
    if (generator->chain) {
        SvREFCNT_dec(MUTABLE_SV(generator->chain->args));
        Safefree(generator->chain);
    }
    SvREFCNT_dec(generator->value);
    SvREFCNT_dec((SV *)generator->values);
    SvREFCNT_dec(generator->defsv);
    SvREFCNT_dec((SV *)generator->defav);
    SvREFCNT_dec(generator->errsv);
    SvREFCNT_dec(generator->errorobj);
    SvREFCNT_dec(MUTABLE_SV(generator->environment.rsgv));
    SvREFCNT_dec(generator->environment.irs);
    SvREFCNT_dec(generator->environment.rs);
    SvREFCNT_dec(MUTABLE_SV(generator->environment.hinthv));
    SvREFCNT_dec(MUTABLE_SV(generator->environment.defoutgv));
    cophh_free(generator->environment.hints_hash);
    SvREFCNT_dec(generator->error);
    SvREFCNT_dec((SV *)generator->initial_args);
    SvREFCNT_dec(generator->resume_exception);
    SvREFCNT_dec(generator->owner);
    SvREFCNT_dec((SV *)generator->owner_refs);
    SvREFCNT_dec((SV *)generator->owner_shared);
    SvREFCNT_dec((SV *)generator->owner_closures);
    SvREFCNT_dec((SV *)generator->resume_args);
    SvREFCNT_dec((SV *)generator->result);
    SvREFCNT_dec(generator->match_state);
    SvREFCNT_dec(MUTABLE_SV(generator->callsite));
    SvREFCNT_dec((SV *)generator->body);
    Safefree(generator);
    if (cleanup_errors && !errors)
        S_generator_defer_cleanup_errors(aTHX_ cleanup_errors);
    return exiting;
}

void
Perl_generator_free(pTHX_ PERL_GENERATOR *generator)
{
    if (S_generator_free(aTHX_ generator, NULL))
        my_exit_jump();
}

static void
S_generator_pop_stackinfo(pTHX_ PERL_GENERATOR *generator)
{
    PERL_SI * const saved_si = generator->process.context.Icurstackinfo;

    if (!saved_si)
        return;
    PL_curstackinfo = saved_si;
    switch_argstack(saved_si->si_stack);
    /* Unwinding contexts does not release values left on the stack. */
    rpp_obliterate_stack_to(0);
    pop_stackinfo();
    generator->stack_pushed = FALSE;
}

static void
S_generator_detach_stackinfo(pTHX_ PERL_GENERATOR *generator)
{
    PERL_SI * const si = generator->process.context.Icurstackinfo;
    PERL_SI * const prev = si ? si->si_prev : NULL;
    PERL_SI * const next = si ? si->si_next : NULL;

    if (!si || generator->stack_detached)
        return;
    if (prev)
        prev->si_next = next;
    if (next)
        next->si_prev = prev;
    si->si_prev = NULL;
    si->si_next = NULL;
    generator->stack_detached = TRUE;
}

static void
S_generator_attach_stackinfo(pTHX_ PERL_GENERATOR *generator)
{
    PERL_SI * const si = generator->process.context.Icurstackinfo;
    PERL_SI * const prev = PL_curstackinfo;
    PERL_SI * const next = prev ? prev->si_next : NULL;

    if (!si || !generator->stack_detached)
        return;
    si->si_prev = prev;
    si->si_next = next;
    if (next)
        next->si_prev = si;
    if (prev)
        prev->si_next = si;
    generator->stack_detached = FALSE;
}

static void
S_generator_new_stacks(pTHX)
{
    Newx(PL_markstack, 32, Stack_off_t);
    PL_markstack_ptr = PL_markstack;
    PL_markstack_max = PL_markstack + 32;
    Newx(PL_savestack, 32, ANY);
    PL_savestack_ix = 0;
    PL_savestack_max = 32 - SS_MAXPUSH;
    Newx(PL_scopestack, 32, I32);
    PL_scopestack_ix = 0;
    PL_scopestack_max = 32;
#ifdef DEBUGGING
    Newxz(PL_scopestack_name, PL_scopestack_max, const char *);
#endif
    Newx(PL_tmps_stack, 32, SV *);
    PL_tmps_ix = -1;
    PL_tmps_floor = -1;
    PL_tmps_max = 32;
}

/* One resume, and the loop it owns. root is the execution that was
 * resumed. generator is the one whose ops the loop is running, which is
 * the root unless the root has entered another through a chain. */
typedef struct generator_run {
    PERL_GENERATOR *generator;
    JMPENV *env;
    PERL_SI *stackinfo;
    OP iter_invoke;             /* a call S_async_call() has it make */
    PERL_GENERATOR *root;
    PERL_GENERATOR *entering;   /* a callee the loop is about to enter */
    OP enter_redirect;          /* what the wrapper XSUB leaves in PL_op */
    OP enter_op;                /* the op which enters it */
} GENERATOR_RUN;

static OP *S_chain_return(pTHX_ GENERATOR_RUN *run);
static OP *S_chain_delegate(pTHX_ GENERATOR_RUN *run);

AV *
Perl_async_multisub_callsite(pTHX_ const PERL_CONTEXT *cx)
{
    GENERATOR_RUN * const run = (GENERATOR_RUN *)PL_runops_boundary_data;
    PERL_GENERATOR *generator;
    I32 i;
    PERL_ARGS_ASSERT_ASYNC_MULTISUB_CALLSITE;
    if (PL_runops_boundary_hook || !cx || CxTYPE(cx) != CXt_SUB
        || !cx->blk_sub.cv || !CvASYNC(cx->blk_sub.cv) || !CvMULTISUB(cx->blk_sub.cv))
        return NULL;
    if (!run || !(generator = run->generator)
        || generator->magic != PERL_GENERATOR_MAGIC || !generator->callsite
        || cx->blk_sub.cv != generator->body
        || !run->stackinfo)
        return NULL;
    /* A synchronous call inside the selected clause keeps its own caller
     * location, including a direct recursive call to the raw body. */
    for (i = 0; i <= run->stackinfo->si_cxix; ++i) {
        PERL_CONTEXT * const frame = &run->stackinfo->si_cxstack[i];
        if (CxTYPE(frame) == CXt_SUB)
            return frame == cx ? generator->callsite : NULL;
    }
    return NULL;
}

static int S_generator_boundary(pTHX_ OP *nextop, void *data);

/* Have the loop which owns the current execution make a call for an op, as
 * an ordinary sub call which comes back to return_op. callee is a code
 * reference or a CV, and is given count arguments. Returns the op which
 * enters the callee. */
static OP *
S_async_call(pTHX_ SV *callee, SV **arguments, SSize_t count, U8 gimme,
             OP *return_op)
{
    GENERATOR_RUN * const run = (GENERATOR_RUN *)PL_runops_boundary_data;
    SSize_t i;

    PUSHMARK(PL_stack_sp);
    for (i = 0; i < count; i++)
        rpp_xpush_1(arguments[i]);
    rpp_xpush_1(callee);

    /* Only the call itself reads this op. The callee's frame remembers
     * the op to return to, so nothing points here across a suspension. */
    Zero(&run->iter_invoke, 1, OP);
    run->iter_invoke.op_type = OP_ENTERSUB;
    run->iter_invoke.op_ppaddr = PL_ppaddr[OP_ENTERSUB];
    run->iter_invoke.op_flags = OPf_STACKED
        | (gimme == G_LIST ? OPf_WANT_LIST : OPf_WANT_SCALAR);
    run->iter_invoke.op_next = return_op;
    PL_op = &run->iter_invoke;
    return PL_op->op_ppaddr(aTHX);
}

/* The loop of a task. It acts on the suspension which an await or a cede
 * leaves pending. Those ops find out for themselves whether they may
 * suspend, through async_owner(), so nothing here grants that to a native
 * callback running in a loop of its own.
 *
 * The task's loop also runs the generators it calls, and the ones they
 * call, as a chain. A generator's yield hands back to its caller from
 * inside pp_yield, as it does in S_generator_runops(), and so does the end
 * of its body here. An await or a cede in any of them suspends them all. */
static void
S_async_runops(pTHX_ GENERATOR_RUN *run)
{
    OP *op = PL_op;

    PERL_DTRACE_PROBE_OP(op);
    for (;;) {
        while ((PL_op = op = op->op_ppaddr(aTHX))) {
            PERL_DTRACE_PROBE_OP(op);

            /* Only an await or a cede leaves the boundary something to do,
             * and it does not come back from suspending the task. A yield
             * hands back to its caller from inside pp_yield, so the
             * boundary is not expected to report one here. */
            if (run->generator->yield_pending
                && S_generator_boundary(aTHX_ op, run))
                PL_op = op = S_chain_return(aTHX_ run);
        }

        if (run->generator == run->root)
            break;

        S_generator_boundary(aTHX_ NULL, run);
        op = S_chain_return(aTHX_ run);
        PERL_DTRACE_PROBE_OP(op);
    }
    S_generator_boundary(aTHX_ NULL, run);
}

/* A generator suspends from inside pp_yield, which calls the boundary
 * itself, so this loop has nothing to check between ops. The boundary
 * hears from it when a body has run off its end. If that body belongs to
 * a generator the loop entered through a chain, the loop goes back to the
 * one which called it. Otherwise it is the root's, and the run is over. */
static void
S_generator_runops(pTHX_ GENERATOR_RUN *run)
{
    OP *op = PL_op;

    PERL_DTRACE_PROBE_OP(op);
    for (;;) {
        while ((PL_op = op = op->op_ppaddr(aTHX)))
            PERL_DTRACE_PROBE_OP(op);

        if (run->generator == run->root)
            break;

        S_generator_boundary(aTHX_ NULL, run);
        op = S_chain_return(aTHX_ run);
        PERL_DTRACE_PROBE_OP(op);
    }

    S_generator_boundary(aTHX_ NULL, run);

    /* Leave the loop as runops_standard does. */
    PERL_ASYNC_CHECK();
    TAINT_NOT;
}

/* An execution suspends by leaving the run loop which owns it, so that can
 * only happen while that loop is the innermost one. Any loop nested inside
 * it has a native frame beneath it which cannot be left suspended.
 *
 * Every nested loop is entered in one of two ways. Either its caller pushes
 * a JMPENV of its own, or it sets je_mustcatch on the current one. An eval
 * inside a nested loop relies on that to know it must catch its own
 * exceptions, so the core keeps it true everywhere, and a longjmp back to
 * the owner's JMPENV clears the flag again. The two tests below therefore
 * detect every nested loop, including one which runs on the execution's own
 * stackinfo, as a defer block or a plain call_sv() does. */
static bool
S_execution_owns_loop(pTHX_ const GENERATOR_RUN *run)
{
    return PL_curstackinfo == run->stackinfo
        && PL_top_env == run->env
        && !CATCH_GET;
}

/* Forget values handed to a suspension which is not going to happen. They
 * are left to the next FREETMPS, since releasing them here could run
 * destructors in the middle of an unwind. */
static void
S_generator_drop_packet(pTHX_ PERL_GENERATOR *generator)
{
    SV * const value = generator->value;
    AV * const values = generator->values;

    generator->yield_pending = FALSE;
    generator->value = NULL;
    generator->awaiting = FALSE;
    generator->ceding = FALSE;
    generator->values = NULL;
    if (value)
        sv_2mortal(value);
    if (values)
        sv_2mortal(MUTABLE_SV(values));
}

void
Perl_generator_mark_return(pTHX)
{
    PERL_ARGS_ASSERT_GENERATOR_MARK_RETURN;
    GENERATOR_RUN * const run =
        (GENERATOR_RUN *)PL_runops_boundary_data;
    PERL_GENERATOR * const generator = run ? run->generator : NULL;
    PERL_ARGS_ASSERT_GENERATOR_MARK_RETURN;
    if (!generator || generator->magic != PERL_GENERATOR_MAGIC
        || generator->state != PERL_GENERATOR_RUNNING)
        return;
    generator->explicit_return = TRUE;
}

void
Perl_generator_yield_values(pTHX_ SV **values, SSize_t count)
{
    GENERATOR_RUN * const run =
        (GENERATOR_RUN *)PL_runops_boundary_data;
    PERL_GENERATOR * const generator = run ? run->generator : NULL;

    PERL_ARGS_ASSERT_GENERATOR_YIELD_VALUES;
    if (!generator || generator->magic != PERL_GENERATOR_MAGIC
        || generator->state != PERL_GENERATOR_RUNNING)
        PERL_THROW_ERROR_ITERATOR_GENERATOR_YIELD_WITHOUT_RUNNING_CONTEXT();

    SvREFCNT_dec((SV *)generator->values);
    generator->values = newAV();
    {
        SSize_t i;
        for (i = 0; i < count; i++)
            av_push(generator->values, newSVsv(values[i]));
    }
    SvREFCNT_dec(generator->value);
    generator->value = count ? newSVsv(values[count - 1]) : NULL;
    generator->yield_context = (PL_op->op_flags & OPf_SPECIAL)
        ? G_VOID : GIMME_V;
    generator->yield_pending = TRUE;
}

OP *
Perl_generator_yield_suspend(pTHX)
{
    GENERATOR_RUN * const run =
        (GENERATOR_RUN *)PL_runops_boundary_data;
    PERL_GENERATOR * const generator = run ? run->generator : NULL;

    PERL_ARGS_ASSERT_GENERATOR_YIELD_SUSPEND;
    if (!generator || generator->magic != PERL_GENERATOR_MAGIC
        || generator->state != PERL_GENERATOR_RUNNING
        || !generator->yield_pending)
        PERL_THROW_ERROR_ITERATOR_GENERATOR_YIELD_WITHOUT_RUNNING_CONTEXT();

    /* A sort block, a regex code block and a defer block each run in a
     * nested loop. Waiting for that operation to finish would deliver only
     * the last of its yields, and would hand the resume value to whatever
     * statement followed it. Suspending from inside it would abandon its
     * native frame, and the body would then be taken to have ended when
     * the block did. Refuse instead, before any state changes hands. The
     * generator can catch this and yield once the operation is over. */
    if (!S_execution_owns_loop(aTHX_ run)) {
        S_generator_drop_packet(aTHX_ generator);
        PERL_THROW_ERROR_ITERATOR_GENERATOR_NATIVE_CALLBACK_UNSUPPORTED();
    }

    {
        OP * const nextop = PL_op->op_next;
        PL_op = nextop;
        /* For a root this does not return: the boundary jumps to its
         * resume. A chain callee is parked, and the loop carries on in the
         * generator which called it, or in that one's caller if it was
         * delegating. */
        if (S_generator_boundary(aTHX_ nextop, run))
            return generator->chain->delegated
                ? S_chain_delegate(aTHX_ run)
                : S_chain_return(aTHX_ run);
    }
    return PL_op;
}

bool
Perl_generator_is_valid(pTHX_ SV *generator_sv)
{
    PERL_GENERATOR *generator;

    PERL_ARGS_ASSERT_GENERATOR_IS_VALID;
    if (generator_sv && SvROK(generator_sv))
        generator_sv = SvRV(generator_sv);
    if (!generator_sv || SvTYPE(generator_sv) != SVt_PVCV)
        return FALSE;

    generator = (PERL_GENERATOR *)CvXSUBANY((CV *)generator_sv).any_ptr;

    return generator
        && generator->magic == PERL_GENERATOR_MAGIC;
}

bool
Perl_generator_is_exhausted(pTHX_ SV *generator_sv)
{
    PERL_GENERATOR *generator;

    PERL_ARGS_ASSERT_GENERATOR_IS_EXHAUSTED;
    if (!generator_is_valid(generator_sv))
        return FALSE;
    if (generator_sv && SvROK(generator_sv))
        generator_sv = SvRV(generator_sv);

    generator = (PERL_GENERATOR *)CvXSUBANY((CV *)generator_sv).any_ptr;

    return generator
        && (generator->state == PERL_GENERATOR_EXHAUSTED
            || generator->state == PERL_GENERATOR_FAILED);
}

bool
Perl_generator_is_completed(pTHX_ SV *generator_sv)
{
    PERL_GENERATOR *generator;

    PERL_ARGS_ASSERT_GENERATOR_IS_COMPLETED;
    if (!generator_is_valid(generator_sv))
        return FALSE;
    if (generator_sv && SvROK(generator_sv))
        generator_sv = SvRV(generator_sv);

    generator = (PERL_GENERATOR *)CvXSUBANY((CV *)generator_sv).any_ptr;

    return generator
        && generator->magic == PERL_GENERATOR_MAGIC
        && generator->state == PERL_GENERATOR_EXHAUSTED;
}

bool
Perl_generator_is_failed(pTHX_ SV *generator_sv)
{
    PERL_GENERATOR *generator;

    PERL_ARGS_ASSERT_GENERATOR_IS_FAILED;
    if (!generator_is_valid(generator_sv))
        return FALSE;
    if (generator_sv && SvROK(generator_sv))
        generator_sv = SvRV(generator_sv);

    generator = (PERL_GENERATOR *)CvXSUBANY((CV *)generator_sv).any_ptr;

    return generator
        && generator->magic == PERL_GENERATOR_MAGIC
        && generator->state == PERL_GENERATOR_FAILED;
}

bool
Perl_generator_is_running(pTHX_ SV *generator_sv)
{
    PERL_GENERATOR *generator;

    PERL_ARGS_ASSERT_GENERATOR_IS_RUNNING;
    if (!generator_is_valid(generator_sv))
        return FALSE;
    if (generator_sv && SvROK(generator_sv))
        generator_sv = SvRV(generator_sv);

    generator = (PERL_GENERATOR *)CvXSUBANY((CV *)generator_sv).any_ptr;

    return generator
        && generator->magic == PERL_GENERATOR_MAGIC
        && (generator->state == PERL_GENERATOR_NEW
            || generator->state == PERL_GENERATOR_YIELDED);
}

/* The initial arguments are read once, when the body starts, but they are
 * kept so that @_ does not alias freed values: without PERL_RC_STACK the
 * argument stack does not own them. Holding them for the life of a suspended
 * execution would also keep every argument alive, including an object
 * that owns the task, which then forms a cycle. At the first suspension, let
 * each frame's @_ own its elements and release the arguments. */
static void
S_generator_release_initial_args(pTHX_ PERL_GENERATOR *generator)
{
    AV * const args = generator->initial_args;
    I32 i;

    for (i = 0; i <= cxstack_ix; i++) {
        const PERL_CONTEXT * const cx = &cxstack[i];
        PAD *pad;
        AV *defav;

        if (CxTYPE(cx) != CXt_SUB || !CxHASARGS(cx))
            continue;
        pad = PadlistARRAY(CvPADLIST(cx->blk_sub.cv))[cx->blk_sub.olddepth + 1];
        defav = MUTABLE_AV(PadARRAY(pad)[0]);
        if (defav && AvREIFY(defav))
            av_reify(defav);
    }

    generator->initial_args = NULL;
    SvREFCNT_dec((SV *)args);
}

/* A closure that this execution alone holds, through a lexical of one of
 * its frames, cannot run while the execution is suspended. The variables
 * it captured are then as private as the frame's own, so they can be
 * weakened too. This covers a callback the body builds for its own use:
 *
 *     my $on_tick = sub () { $self->tick };
 *
 * A closure with any other holder, or one that is running, is left out. */
static CV *
S_generator_closure_of(pTHX_ SV *sv)
{
    CV *closure;

    if (!sv || !SvROK(sv) || SvWEAKREF(sv) || SvMAGICAL(sv))
        return NULL;
    closure = MUTABLE_CV(SvRV(sv));
    if (SvTYPE(closure) != SVt_PVCV || SvMAGICAL(closure) || !CvCLONED(closure)
        || CvISXSUB(closure) || !CvPADLIST(closure))
        return NULL;
    return closure;
}

/* The reference to the closure is expected to have the given number of
 * holders: the frame's lexical, and the generator's list when settling. */
static CV *
S_generator_private_closure(pTHX_ SV *sv, U32 holders)
{
    CV * const closure = S_generator_closure_of(aTHX_ sv);

    if (!closure || SvREFCNT(sv) != holders || SvREFCNT(closure) != 1
        || CvDEPTH(closure))
        return NULL;
    return closure;
}

/* Counts how many of the captured variables of the given closures are sv. */
static SSize_t
S_generator_closure_captures(pTHX_ AV *closures, SV *sv)
{
    SSize_t count = 0;
    SSize_t i;

    for (i = 0; i <= AvFILLp(closures); i++) {
        PADLIST * const padlist = CvPADLIST(MUTABLE_CV(AvARRAY(closures)[i]));
        PADNAMELIST * const names = PadlistNAMES(padlist);
        PAD * const pad = PadlistARRAY(padlist)[1];
        SSize_t ix;

        if (!pad)
            continue;
        for (ix = 1; ix <= AvFILLp(pad) && ix <= PadnamelistMAX(names); ix++) {
            PADNAME * const name = PadnamelistARRAY(names)[ix];
            if (name && PadnameOUTER(name) && PadARRAY(pad)[ix] == sv)
                ++count;
        }
    }
    return count;
}

/* A task bound to an owning object must not keep that object alive while
 * it waits, or the object and its background work would form a cycle that
 * reference counting never frees. At each suspension, weaken the references
 * to the owner that this execution alone holds: its pad entries, the
 * elements of its @_ and its temporaries. A value with another holder, such
 * as a variable captured by a closure, is left alone, because the other
 * holder would see the change, unless that holder is a closure
 * the execution keeps to itself. */
static void
S_generator_owner_weaken_sv(pTHX_ PERL_GENERATOR *generator, SV *target, SV *sv,
                            AV *closures)
{
    if (!sv || !SvROK(sv) || SvRV(sv) != target
        || SvWEAKREF(sv) || SvMAGICAL(sv) || SvREADONLY(sv))
        return;
    if (SvREFCNT(sv) != 1
        && (!closures || SvREFCNT(sv) != 1 + S_generator_closure_captures(aTHX_ closures, sv))) {
        /* Something else holds it now, but may let go while the task
         * waits. The driver weakens it then: see S_task_owner_settle. */
        if (!generator->owner_shared)
            generator->owner_shared = newAV();
        av_push(generator->owner_shared, SvREFCNT_inc_simple_NN(sv));
        return;
    }
    if (!generator->owner_refs)
        generator->owner_refs = newAV();
    av_push(generator->owner_refs, SvREFCNT_inc_simple_NN(sv));
    sv_rvweaken(sv);
}

static void
S_generator_owner_release(pTHX_ PERL_GENERATOR *generator)
{
    SV *target;
    AV *closures;
    AV *held;
    I32 i;

    if (!generator->owner || !SvROK(generator->owner))
        return;
    target = SvRV(generator->owner);

    /* The closures do not need a count of their own: the frames that hold
     * them stay alive throughout. */
    closures = newAV();
    AvREAL_off(closures);
    held = newAV();
    AvREAL_off(held);
    for (i = 0; i <= cxstack_ix; i++) {
        const PERL_CONTEXT * const cx = &cxstack[i];
        CV *cv;
        PAD *pad;
        SSize_t ix;

        if (CxTYPE(cx) != CXt_SUB)
            continue;
        cv = cx->blk_sub.cv;
        if (CvISXSUB(cv) || !CvPADLIST(cv))
            continue;
        pad = PadlistARRAY(CvPADLIST(cv))[cx->blk_sub.olddepth + 1];
        if (!pad)
            continue;
        for (ix = 1; ix <= AvFILLp(pad); ix++) {
            SV * const sv = PadARRAY(pad)[ix];
            CV * const closure = S_generator_private_closure(aTHX_ sv, 1);
            if (closure)
                av_push(closures, MUTABLE_SV(closure));
            if (S_generator_closure_of(aTHX_ sv))
                av_push(held, sv);
        }
    }

    for (i = 0; i <= cxstack_ix; i++) {
        const PERL_CONTEXT * const cx = &cxstack[i];
        CV *cv;
        PAD *pad;
        SSize_t ix;

        if (CxTYPE(cx) != CXt_SUB)
            continue;
        cv = cx->blk_sub.cv;
        if (CvISXSUB(cv) || !CvPADLIST(cv))
            continue;
        pad = PadlistARRAY(CvPADLIST(cv))[cx->blk_sub.olddepth + 1];
        if (!pad)
            continue;
        for (ix = 1; ix <= AvFILLp(pad); ix++)
            S_generator_owner_weaken_sv(aTHX_ generator, target, PadARRAY(pad)[ix], closures);

        /* An element of @_ can alias the caller's variable. Once the caller
         * has moved on, @_ may be the only thing keeping that variable, and
         * so the owner, alive. Give the frame its own copy of a reference to
         * the owner, so that it can be weakened. An @_ that has not been
         * reified owns none of its elements. */
        if (CxHASARGS(cx)) {
            AV * const defav = MUTABLE_AV(PadARRAY(pad)[0]);
            if (defav && AvREAL(defav) && !SvMAGICAL(defav)) {
                for (ix = 0; ix <= AvFILLp(defav); ix++) {
                    SV * const element = AvARRAY(defav)[ix];
                    if (element && SvREFCNT(element) > 1 && SvROK(element)
                        && SvRV(element) == target && !SvWEAKREF(element)) {
                        AvARRAY(defav)[ix] = newSVsv(element);
                        SvREFCNT_dec_NN(element);
                    }
                    S_generator_owner_weaken_sv(aTHX_ generator, target, AvARRAY(defav)[ix], NULL);
                }
            }
        }
    }

    /* A suspended statement keeps its temporaries, such as the copy of the
     * invocant made for a method call that the body is awaiting. */
    for (i = 0; i <= PL_tmps_ix; i++)
        S_generator_owner_weaken_sv(aTHX_ generator, target, PL_tmps_stack[i], NULL);

    /* The execution's $_ is still installed here. A task started inside
     * "for (@owners)" inherits the loop's alias to an element, and once the
     * loop and its array are gone that alias is all that holds the owner. */
    S_generator_owner_weaken_sv(aTHX_ generator, target, GvSV(PL_defgv), NULL);


    /* A shared reference becomes private if the other code lets go of its
     * closure, and the frames may hold that closure too. Remember the
     * frames' closures so that S_task_owner_settle can count them again. */
    if (generator->owner_shared && AvFILLp(held) >= 0) {
        SSize_t ix;
        generator->owner_closures = newAV();
        for (ix = 0; ix <= AvFILLp(held); ix++)
            av_push(generator->owner_closures, SvREFCNT_inc_simple_NN(AvARRAY(held)[ix]));
    }
    SvREFCNT_dec_NN(held);
    SvREFCNT_dec_NN(closures);
}

/* Before the body runs again, make the weakened references strong. If the
 * owner has gone, its weak references are already undefined, and the
 * scheduler cancels the task instead of resuming it. Unwinding a cancelled
 * execution leaves them weak: a strong reference made while the owner's
 * destructor runs would resurrect it. */
static void
S_generator_owner_hold(pTHX_ PERL_GENERATOR *generator)
{
    AV * const refs = generator->owner_refs;
    SSize_t i;

    if (generator->owner_shared) {
        AV * const shared = generator->owner_shared;
        generator->owner_shared = NULL;
        SvREFCNT_dec_NN(shared);
    }
    if (generator->owner_closures) {
        AV * const closures = generator->owner_closures;
        generator->owner_closures = NULL;
        SvREFCNT_dec_NN(closures);
    }
    if (!refs)
        return;
    generator->owner_refs = NULL;
    for (i = 0; i <= AvFILLp(refs); i++) {
        SV * const sv = AvARRAY(refs)[i];
        if (SvROK(sv) && SvWEAKREF(sv))
            sv_rvunweaken(sv);
    }
    SvREFCNT_dec_NN(refs);
}

/* Park the current execution, which has a suspension pending. This can
 * throw: the execution may hold a binding or a regex match which cannot be
 * set aside. Its stacks are still its own then, but the references to its
 * owning object have already been weakened. The resume's handler makes
 * them strong again if the execution carries on. */
static void
S_execution_park(pTHX_ PERL_GENERATOR *generator)
{
    if (generator->initial_args)
        S_generator_release_initial_args(aTHX_ generator);
    S_generator_owner_release(aTHX_ generator);
    S_generator_park_pads(aTHX_ generator);
    process_state_save(&generator->process);
    generator->captured = TRUE;
    generator->state = PERL_GENERATOR_YIELDED;
    generator->yield_pending = FALSE;
    S_generator_detach_stackinfo(aTHX_ generator);
}

static void S_chain_suspend(pTHX_ GENERATOR_RUN *run, PERL_GENERATOR *child);
static PERL_GENERATOR *S_chain_leave(pTHX_ GENERATOR_RUN *run);

static int
S_generator_boundary(pTHX_ OP *nextop, void *data)
{
    GENERATOR_RUN * const run = (GENERATOR_RUN *)data;
    PERL_GENERATOR * const generator = run->generator;

    /* A class constructor can use another Perl stack for its initializers.
     * Those frames do not belong to this continuation. */
    if (PL_curstackinfo != run->stackinfo)
        return 0;

    if (nextop && !generator->yield_pending)
        return 0;

    if (!nextop) {
        AV *result = newAV();
        SV **svp;
        bool have_defined = FALSE;
        for (svp = PL_stack_base + 1;
             svp <= PL_stack_sp; svp++)
            if (SvOK(*svp)) {
                have_defined = TRUE;
                break;
            }
        if (generator->async_context || generator->explicit_return || have_defined) {
            for (svp = PL_stack_base + 1;
                 svp <= PL_stack_sp; svp++)
                av_push(result, newSVsv(*svp));
        }
        SvREFCNT_dec((SV *)generator->result);
        generator->result = result;

        S_generator_park_pads(aTHX_ generator);
        process_state_save(&generator->process);
        generator->captured = TRUE;
        generator->state = PERL_GENERATOR_EXHAUSTED;
        generator->yield_pending = FALSE;
        S_generator_detach_stackinfo(aTHX_ generator);
    }
    else {
        S_execution_park(aTHX_ generator);
    }
    if (generator != run->root) {
        /* An execution entered through a chain hands a yield or the end
         * of its body back to its caller without leaving the loop. A wait
         * is for the task at the root, and takes every caller with it. */
        if (nextop && (generator->awaiting || generator->ceding))
            S_chain_suspend(aTHX_ run, S_chain_leave(aTHX_ run));
        return 1;
    }
    PerlProc_longjmp(run->env->je_buf, 3);
    NOT_REACHED;
}

void
Perl_generator_capture(pTHX_ PERL_GENERATOR *generator, SV *value)
{
    PERL_ARGS_ASSERT_GENERATOR_CAPTURE;
    if (generator->captured
        || (generator->state != PERL_GENERATOR_NEW
            && generator->state != PERL_GENERATOR_RUNNING))
        PERL_THROW_ERROR_ITERATOR_GENERATOR_CONTINUATION_UNAVAILABLE();

    SvREFCNT_dec(generator->value);
    generator->value = value ? newSVsv(value) : NULL;
    process_state_save(&generator->process);
    generator->captured = TRUE;
    generator->state = PERL_GENERATOR_YIELDED;
}

/* The execution which an await or a cede reached here may suspend: a task,
 * or a generator which the task's loop is running for it. It is NULL where
 * no task's loop is running the op: outside any execution, in a generator
 * which was not called from a task, and in a nested run loop, where a
 * native frame lies beneath the op. */
PERL_GENERATOR *
Perl_async_owner(pTHX)
{
    GENERATOR_RUN * const run = (GENERATOR_RUN *)PL_runops_boundary_data;
    PERL_GENERATOR * const generator = run ? run->generator : NULL;

    PERL_ARGS_ASSERT_ASYNC_OWNER;

    if (!generator || generator->magic != PERL_GENERATOR_MAGIC
        || generator->state != PERL_GENERATOR_RUNNING
        || !run->root->await_allowed
        || !S_execution_owns_loop(aTHX_ run))
        return NULL;

    return generator;
}

/* Ceding has no recipient for a value. It parks the Perl stack
 * just like await, but asks the driver to requeue this task directly. Only
 * a caller holding the owner can authorize it: a nested C caller cannot
 * park. */
OP *
Perl_async_cede(pTHX_ PERL_GENERATOR *owner)
{
    PERL_ARGS_ASSERT_ASYNC_CEDE;
    if (!owner)
        PERL_THROW_ERROR_ASYNC_CEDE_OUTSIDE_TASK();
    generator_yield_values(PL_stack_sp + 1, 0);
    owner->ceding = TRUE;
    return PL_op->op_next;
}

OP *
Perl_async_await(pTHX_ PERL_GENERATOR *owner)
{
    SV *task = sv_mortalcopy(*PL_stack_sp);
    tc_data *data;
    SV *value;
    PERL_ARGS_ASSERT_ASYNC_AWAIT;
    data = S_async_task_data(aTHX_ task);
    if (data->state == 2) {
        value = TD_GET(data, value);
        value = sv_mortalcopy(value ? value : &PL_sv_undef);
        rpp_popfree_1();
        S_async_push_result(aTHX_ value, GIMME_V);
        return PL_op->op_next;
    }
    if (data->state == 3) {
        value = TD_GET(data, error);
        if (!value)
            PERL_THROW_ERROR_ASYNC_TASK_REQUIRED();
        TD_FLAG_SET(data, failure_observed, 1);
        Perl_diag_propagate_exception(aTHX_ sv_mortalcopy(value));
    }
    /* pp_await finds the owner with async_owner(), which gives none in a
     * nested run loop entered by XS, sort or regex code. That code cannot
     * leave its native caller suspended, even on the same Perl stack. */
    if (!owner)
        PERL_THROW_ERROR_ASYNC_NATIVE_SUSPENSION_UNSUPPORTED();
    generator_yield_values(&task, 1);
    owner->awaiting = TRUE;
    rpp_popfree_1();
    return PL_op->op_next;
}

static void
S_generator_push_resume_result(pTHX_ PERL_GENERATOR *generator)
{
    AV * const args = generator->resume_args;
    const SSize_t count = args ? AvFILLp(args) + 1 : 0;
    SSize_t i;

    if (count == 1 && S_async_values(aTHX_ AvARRAY(args)[0])) {
        S_async_push_result(aTHX_ AvARRAY(args)[0], generator->yield_context);
        return;
    }
    if (generator->yield_context == G_SCALAR) {
        rpp_xpush_1(sv_mortalcopy(count ? *av_fetch(args, 0, 0)
                                      : &PL_sv_undef));
    }
    else if (generator->yield_context == G_LIST) {
        for (i = 0; i < count; i++)
            rpp_xpush_1(sv_mortalcopy(*av_fetch(args, i, 0)));
    }
}

/* The execution which will receive what a call to this one passes in.
 * That is the execution itself unless it was suspended in the middle of a
 * call it had made, by a wait further down or because it was delegating.
 * Then it is the last of the executions it is suspended on. */
static PERL_GENERATOR *
S_execution_waiting(pTHX_ PERL_GENERATOR *generator)
{
    PERL_UNUSED_CONTEXT;
    while (generator->chain_callee)
        generator = generator->chain_callee;
    return generator;
}

/* Check that a new or suspended execution can take this call, and hand
 * over the arguments, and the exception to raise in their place if there
 * is one. Releasing what the previous call passed in can run Perl code,
 * so the execution is revalidated afterwards and the new arguments stay
 * guarded until it has passed. Returns the holder for the caller's regex
 * match state, which has to be prepared inside that guarded scope.
 *
 * The arguments go to the execution which is waiting for them, which may
 * be some way beneath this one. That is done here, and not on the way
 * down, because the caller is still the current execution here. What is
 * replaced is then released on the caller's side. An execution suspended
 * in the middle of a call runs no statement of its own until that call
 * ends, so anything left with it would pile up for as long. */
static SV *
S_generator_accept_call(pTHX_ PERL_GENERATOR *generator, AV *args,
                        SV *exception)
{
    const bool new_generator = generator->state == PERL_GENERATOR_NEW;
    const I32 caller_save = PL_savestack_ix;
    SV *caller_matches;

    SAVEBOOL(generator->pads_switching);
    SAVEFREESV(args);
    generator->pads_switching = TRUE;
    if (!local_bindings_validate(generator->local_bindings,
                                &generator->process, generator->environment.rsgv))
        PERL_THROW_ERROR_ITERATOR_GENERATOR_CONTINUATION_UNAVAILABLE();
    if (new_generator) {
        if (generator->initial_args)
            PERL_THROW_ERROR_ITERATOR_GENERATOR_ALREADY_INVOKED();
    }
    else {
        PERL_GENERATOR * const waiting =
            S_execution_waiting(aTHX_ generator);
        AV * const old_args = waiting->resume_args;
        SV * const old_exception = waiting->resume_exception;

        waiting->resume_args = NULL;
        waiting->resume_exception = NULL;
        SvREFCNT_dec((SV *)old_args);
        SvREFCNT_dec(old_exception);
        /* Releasing old arguments can call Perl and change the resumer's
         * aliases. The new arguments stay guarded until validation succeeds. */
        if (!local_bindings_validate(generator->local_bindings,
                                    &generator->process, generator->environment.rsgv))
            PERL_THROW_ERROR_ITERATOR_GENERATOR_CONTINUATION_UNAVAILABLE();
    }
    caller_matches = S_execution_matches_prepare(aTHX_ TRUE);
    if (new_generator)
        generator->initial_args = (AV *)SvREFCNT_inc(args);
    else {
        /* Nothing since the release could have entered the executions
         * beneath this one, which are held, but look again all the same. */
        PERL_GENERATOR * const waiting =
            S_execution_waiting(aTHX_ generator);

        SvREFCNT_dec((SV *)waiting->resume_args);
        SvREFCNT_dec(waiting->resume_exception);
        waiting->resume_args = (AV *)SvREFCNT_inc(args);
        waiting->resume_exception = SvREFCNT_inc(exception);
    }
    LEAVE_SCOPE(caller_save);

    return caller_matches;
}

/* An eval frame records the JMPENV which restarts it after a catch. In a
 * suspended execution that was the environment of the resume which last
 * ran it, and that C frame is gone. */
static void
S_execution_adopt_evals(pTHX_ JMPENV *env)
{
    I32 i;

    for (i = 0; i <= cxstack_ix; i++) {
        if (CxTYPE(&cxstack[i]) == CXt_EVAL)
            cxstack[i].blk_eval.cur_top_env = env;
    }
}

/* Start a new execution: give it stacks of its own, swap in its bindings
 * and leave the interpreter about to call its body. This runs under the
 * resume's JMPENV. *swapped is set as soon as the bindings are exchanged,
 * so that an exception from here on still puts them back. */
static void
S_generator_first_entry(pTHX_ PERL_GENERATOR *generator, volatile bool *swapped)
{
    I32 i;

    process_state_capture(&generator->process);
#ifdef PERL_RC_STACK
    push_stackinfo(PERLSI_GENERATOR, 1);
#else
    push_stackinfo(PERLSI_GENERATOR, 0);
#endif
    generator->stack_pushed = TRUE;
    S_generator_new_stacks(aTHX);
    /* The owner is an execution boundary, not a Perl caller frame.
     * Do not save an unowned pointer to the initial caller's pad. */
    PL_comppad = NULL;
    PL_curpad = NULL;
    /* A new execution has no previous match. Inheriting a caller's
     * opcode would leave a dangling pointer if that caller returns
     * while this execution is suspended. */
    PL_curpm = NULL;
    PL_curpm_under = NULL;
    /* The creator may be the scheduler, which holds signals while
     * it works. The new body receives them normally. */
    PL_sig_hold = 0;
    S_generator_swap_environment(aTHX_ generator, TRUE);
    *swapped = TRUE;
    PL_in_eval = 0;
    PL_restartop = NULL;
    PUSHMARK(PL_stack_sp);
    create_eval_scope(NULL, PL_stack_sp, G_FAKINGEVAL);
    generator->eval_active = TRUE;
    for (i = 0; generator->initial_args
            && i <= AvFILLp(generator->initial_args); i++)
        rpp_xpush_1(*av_fetch(generator->initial_args, i, 0));
    rpp_xpush_1(MUTABLE_SV(generator->body));
    PL_op = (OP *)&generator->invoke;
}

/* Continue a suspended execution whose state is already installed: swap
 * in its bindings, reinstate its locals, and give the suspended op what
 * this call passed in. This runs under the resume's JMPENV, and can throw
 * the exception a caller asked to have raised at the suspension point.
 *
 * An execution which was suspended in the middle of a call it had made is
 * given nothing. What was passed in is for the one which is waiting. */
static void
S_generator_reentry(pTHX_ PERL_GENERATOR *generator, JMPENV *env,
                    U8 context, volatile bool *swapped, bool deliver)
{
    I32 i;

    S_execution_adopt_evals(aTHX_ env);
    S_generator_swap_environment(aTHX_ generator, TRUE);
    *swapped = TRUE;
    local_bindings_resume(generator->local_bindings, PL_savestack);
    if (deliver && generator->resume_exception) {
        SV * const error = generator->resume_exception;
        generator->resume_exception = NULL;
        Perl_diag_propagate_exception(aTHX_ sv_2mortal(error));
    }
    /* The body's sub frame was entered by the first call, with that
     * call's context. Each call runs the body in its own context, so
     * wantarray and the final return list must follow this call.
     * An async fiber keeps the context its task was started with. */
    if (!generator->await_allowed) {
        for (i = 0; i <= cxstack_ix; i++) {
            PERL_CONTEXT * const frame = &cxstack[i];
            if (CxTYPE(frame) == CXt_SUB
                && frame->blk_sub.cv == generator->body) {
                frame->blk_gimme = context;
                break;
            }
        }
    }
    if (deliver)
        S_generator_push_resume_result(aTHX_ generator);
}

/* An execution whose body has ended still has its stacks. Unwind what is
 * left on them and give them up. The resumer's state is installed around
 * the stackinfo change, which has to start from the resumer's chain. */
static void
S_generator_retire(pTHX_ PERL_GENERATOR *generator, EXECUTION_RESUMER *resumer)
{
    if (generator->eval_active) {
        process_state_restore(&generator->process);
        dounwind(-1);
        process_state_save(&generator->process);
        generator->eval_active = FALSE;
    }
    process_state_restore(&resumer->state);
    S_generator_attach_stackinfo(aTHX_ generator);
    process_state_restore(&generator->process);
    S_generator_pop_stackinfo(aTHX_ generator);
    generator->captured = FALSE;
}

/* An exception escaped the body. Record it, unwind the execution's frames
 * and give up its stacks. The caller then puts the resumer back and
 * rethrows there. */
static void
S_generator_fail(pTHX_ PERL_GENERATOR *generator)
{
    generator->state = PERL_GENERATOR_FAILED;
    generator->awaiting = FALSE;
    generator->ceding = FALSE;
    generator->eval_active = FALSE;
    SvREFCNT_dec(generator->error);
    generator->error = newSVsv(SvROK(PERL_ERROR_OBJ) ? PERL_ERROR_OBJ : ERRSV);
    if (generator->stack_pushed && cxstack_ix >= 0)
        dounwind(-1);
    if (generator->stack_pushed) {
        /* A new generator may fail before reaching a runops boundary,
         * so its private stack pointers have not yet been copied into
         * its saved process state. */
        process_state_save(&generator->process);
        S_generator_pop_stackinfo(aTHX_ generator);
    }
    S_generator_restore_pads(aTHX_ generator);
}

/* The process is exiting from inside the body. Unwind the execution under
 * env, with nothing left for a yield in its cleanup code to find, and give
 * up its stacks. */
static void
S_generator_unwind_for_exit(pTHX_ PERL_GENERATOR *generator, JMPENV *env)
{
    generator->eval_active = FALSE;
    generator->captured = FALSE;
    generator->yield_pending = FALSE;
    generator->state = PERL_GENERATOR_EXHAUSTED;
    PL_runops_boundary_hook = NULL;
    PL_runops_boundary_data = NULL;
    S_generator_unwind(aTHX_ generator, env);
    S_generator_pop_stackinfo(aTHX_ generator);
    S_generator_restore_pads(aTHX_ generator);
}

/* Release everything an exiting execution still holds. Its wrapper may
 * survive into END, so this cannot wait for the wrapper to be freed, even
 * if the caller keeps a reference to it. */
static void
S_generator_release_for_exit(pTHX_ PERL_GENERATOR *generator)
{
    I32 floor;
    AV *release;

    S_generator_free_process_stacks(aTHX_ &generator->process);
    S_generator_free_pads(aTHX_ generator);
    local_bindings_free(generator->local_bindings);
    generator->local_bindings = NULL;

    floor = PL_savestack_ix;
    release = newAV();
    SAVEFREESV(release);
#define RELEASE_FIELD(field) STMT_START {              \
    if (generator->field) {                            \
        av_push(release, MUTABLE_SV(generator->field)); \
        generator->field = NULL;                       \
    }                                                 \
} STMT_END
    RELEASE_FIELD(initial_args);
    RELEASE_FIELD(resume_args);
    RELEASE_FIELD(values);
    RELEASE_FIELD(value);
    RELEASE_FIELD(result);
    RELEASE_FIELD(defsv);
    RELEASE_FIELD(defav);
    RELEASE_FIELD(errsv);
    RELEASE_FIELD(errorobj);
    RELEASE_FIELD(environment.rsgv);
    RELEASE_FIELD(environment.irs);
    RELEASE_FIELD(environment.rs);
    RELEASE_FIELD(environment.hinthv);
    RELEASE_FIELD(environment.defoutgv);
    cophh_free(generator->environment.hints_hash);
    generator->environment.hints_hash = NULL;
    RELEASE_FIELD(error);
    RELEASE_FIELD(resume_exception);
    RELEASE_FIELD(match_state);
    RELEASE_FIELD(callsite);
    RELEASE_FIELD(body);
#undef RELEASE_FIELD
    LEAVE_SCOPE(floor);
}

/* Mark an execution as running a call made in the given context. */
static void
S_generator_begin_run(pTHX_ PERL_GENERATOR *generator, U8 context)
{
    generator->invoke.op_flags = OPf_STACKED
        | (context == G_LIST ? OPf_WANT_LIST
           : context == G_VOID ? OPf_WANT_VOID : OPf_WANT_SCALAR);
    generator->captured = FALSE;
    generator->yield_pending = FALSE;
    generator->explicit_return = FALSE;
    generator->awaiting = FALSE;
    generator->ceding = FALSE;
    generator->state = PERL_GENERATOR_RUNNING;
}

static void S_chain_resume(pTHX_ GENERATOR_RUN *run, PERL_GENERATOR *parent,
                           PERL_GENERATOR *child);

/* Continue a suspended execution which has just been made current. It is
 * usually waiting at a yield or an await of its own, and is given what
 * this resume or call passed in.
 *
 * It may instead have been suspended in the middle of a call it had made:
 * by a wait further down, or because it was delegating with "yield_from"
 * and the generator it delegated to yielded. Then it is given nothing.
 * S_generator_accept_call() has already left what was passed in with the
 * execution which is waiting, and this goes down to it. */
static void
S_execution_reenter(pTHX_ GENERATOR_RUN *run, PERL_GENERATOR *generator,
                    U8 context, volatile bool *swapped)
{
    PERL_GENERATOR * const callee = generator->chain_callee;

    if (!callee) {
        S_generator_reentry(aTHX_ generator, run->env, context, swapped, TRUE);
        return;
    }

    generator->chain_callee = NULL;
    callee->chain->parent = NULL;
    S_generator_reentry(aTHX_ generator, run->env, context, swapped, FALSE);
    S_chain_resume(aTHX_ run, generator, callee);
}

/* Enter run->entering from the loop of the execution which is calling it.
 * The steps are those of a resume, without a JMPENV or a loop of their
 * own: the root's serve the whole chain. Returns the op at which the
 * callee starts or carries on. */
static OP *
S_chain_enter(pTHX_ GENERATOR_RUN *run, bool from_entersub)
{
    PERL_GENERATOR * const parent = run->generator;
    PERL_GENERATOR * const child = run->entering;
    struct perl_execution_chain * const chain = child->chain;
    const bool new_generator = child->state == PERL_GENERATOR_NEW;
    AV * const args = chain->args;
    const U8 context = chain->gimme;

    run->entering = NULL;
    chain->args = NULL;

    /* The wrapper XSUB returned nothing, so pp_entersub supplied an undef
     * for a call in scalar context. The real value replaces it later. */
    if (from_entersub && context == G_SCALAR)
        rpp_popfree_1();

    /* The callee is still waiting for a task, or has ceded, and whoever
     * was waiting with it has gone. This caller takes that over: it waits
     * as if the callee had just asked, and the callee carries on from its
     * own await when the answer comes. The arguments of this call go
     * unused, as there is no yield for them to be the value of. */
    if (child->state == PERL_GENERATOR_YIELDED
        && (child->awaiting || child->ceding)) {
        sv_2mortal(MUTABLE_SV(args));
        S_chain_suspend(aTHX_ run, child);
        NOT_REACHED;
    }

    chain->resumer.hook = PL_runops_boundary_hook;
    chain->resumer.data = PL_runops_boundary_data;
    chain->resumer.restartjmpenv = PL_restartjmpenv;

    /* This can throw. The caller is still the current execution, so the
     * error is raised there, at the call. */
    chain->resumer.matches = S_generator_accept_call(aTHX_ child, args, NULL);

    S_execution_matches_park(aTHX_ chain->resumer.matches);
    process_state_save(&chain->resumer.state);
    S_generator_begin_run(aTHX_ child, context);
    if (child->stack_pushed)
        S_execution_install(aTHX_ child);

    /* From here the callee is the current execution, and an exception
     * belongs to it. */
    chain->parent = parent;
    chain->swapped = FALSE;
    run->root->chain_leaf = child;
    run->generator = child;
    run->stackinfo = NULL;

    if (!new_generator) {
        S_execution_adopt_evals(aTHX_ run->env);
        S_generator_owner_hold(aTHX_ child);
    }
    if (new_generator
        && child->state == PERL_GENERATOR_RUNNING
        && !child->captured)
        S_generator_first_entry(aTHX_ child, &chain->swapped);
    else
        S_execution_reenter(aTHX_ run, child, context, &chain->swapped);

    run->stackinfo = PL_curstackinfo;
    return PL_op;
}

/* The op which S_chain_call() has the loop run straight after a call op
 * whose wrapper XSUB chose the chain. */
static OP *
S_chain_enter_op(pTHX)
{
    return S_chain_enter(aTHX_ (GENERATOR_RUN *)PL_runops_boundary_data, TRUE);
}

/* Called by a generator's wrapper XSUB with the arguments of a call. If
 * the call comes straight from the loop of another generator, arrange for
 * that loop to enter this one, and return true. The XSUB then returns no
 * values. Otherwise return false, and the XSUB resumes it in a nested loop.
 *
 * pp_entersub returns PL_op->op_next once the XSUB is back, so leaving a
 * fabricated op in PL_op chooses what the loop runs next. That only holds
 * when pp_entersub itself is running in the owning loop. A call made by
 * goto, by sort or through call_sv() comes back to other code, and takes
 * the nested path.
 *
 * The loop may belong to a task. A generator which is waiting for a task
 * can be entered from no other kind: only a task can wait with it. */
static bool
S_chain_call(pTHX_ PERL_GENERATOR *generator, AV *args)
{
    GENERATOR_RUN * const run = (GENERATOR_RUN *)PL_runops_boundary_data;
    struct perl_execution_chain *chain;

    if (!run || !run->root
        || run->generator->state != PERL_GENERATOR_RUNNING
        || generator->await_allowed
        || PL_op->op_type != OP_ENTERSUB
        || PL_op->op_ppaddr != PL_ppaddr[OP_ENTERSUB]
        || !S_execution_owns_loop(aTHX_ run))
        return FALSE;

    if (generator->state == PERL_GENERATOR_YIELDED
        && (generator->awaiting || generator->ceding)
        && !run->root->await_allowed)
        return FALSE;

    chain = generator->chain;
    if (!chain) {
        Newxz(chain, 1, struct perl_execution_chain);
        generator->chain = chain;
    }
    assert(!chain->parent);
    /* An earlier call can only have left its arguments here if it never
     * reached the op which enters the callee. */
    SvREFCNT_dec(MUTABLE_SV(chain->args));
    chain->args = args;
    chain->gimme = GIMME_V;
    chain->return_op = PL_op->op_next;
    chain->delegated = FALSE;
    run->entering = generator;

    Zero(&run->enter_op, 1, OP);
    run->enter_op.op_type = OP_NULL;
    run->enter_op.op_ppaddr = S_chain_enter_op;
    run->enter_op.op_next = chain->return_op;
    Zero(&run->enter_redirect, 1, OP);
    run->enter_redirect.op_type = OP_NULL;
    run->enter_redirect.op_ppaddr = PL_ppaddr[OP_NULL];
    run->enter_redirect.op_next = &run->enter_op;
    PL_op = &run->enter_redirect;
    return TRUE;
}

/* An execution entered through a chain has been parked, because it
 * yielded or its body ended. Put its caller back and give it the values,
 * as the wrapper XSUB does after a nested resume. Returns the op at which
 * the caller carries on. */
static OP *
S_chain_return(pTHX_ GENERATOR_RUN *run)
{
    PERL_GENERATOR * const child = run->generator;
    struct perl_execution_chain * const chain = child->chain;
    PERL_GENERATOR * const parent = chain->parent;
    const bool finished = child->state == PERL_GENERATOR_EXHAUSTED;
    SSize_t count, i;
    AV *values;

    /* Code run while the stacks are given up belongs to the caller. */
    chain->parent = NULL;
    run->generator = parent;
    run->root->chain_leaf = parent == run->root ? NULL : parent;

    if (finished)
        S_generator_retire(aTHX_ child, &chain->resumer);
    S_execution_restore_resumer(aTHX_ child, &chain->resumer, chain->swapped);
    PL_restartjmpenv = chain->resumer.restartjmpenv;
    run->stackinfo = PL_curstackinfo;

    values = finished ? child->result : child->values;
    count = values ? AvFILLp(values) + 1 : 0;
    if (chain->gimme == G_SCALAR) {
        rpp_xpush_1(count ? sv_mortalcopy(*av_fetch(values, 0, 0))
                          : &PL_sv_undef);
    }
    else if (chain->gimme == G_LIST) {
        for (i = 0; i < count; i++)
            rpp_xpush_1(sv_mortalcopy(*av_fetch(values, i, 0)));
    }

    PL_op = chain->return_op;
    return chain->return_op;
}

/* The execution a chain was running has been parked with its call still
 * unfinished. Make the one which called it current again, without giving
 * it anything, and return the parked one. The two are left unlinked. */
static PERL_GENERATOR *
S_chain_leave(pTHX_ GENERATOR_RUN *run)
{
    PERL_GENERATOR * const child = run->generator;
    struct perl_execution_chain * const chain = child->chain;
    PERL_GENERATOR * const parent = chain->parent;

    chain->parent = NULL;
    run->generator = parent;
    run->root->chain_leaf = parent == run->root ? NULL : parent;

    S_execution_restore_resumer(aTHX_ child, &chain->resumer, chain->swapped);
    PL_restartjmpenv = chain->resumer.restartjmpenv;
    run->stackinfo = PL_curstackinfo;

    return child;
}

/* Suspend a task from somewhere beneath it. child is parked, waiting for a
 * task or ceding, and the current execution is the one which called it.
 * Park that one too, in the middle of its call, then the one which called
 * that, and so on up to the task, which leaves the loop as it would after
 * an await of its own. Each one reports the same wait, so whichever of
 * them is asked knows what the task is waiting for.
 *
 * Parking can fail. The error is raised in the execution which could not
 * be parked, at its call. Those beneath it stay suspended and linked, but
 * are cut loose from it, and the next task to call the topmost of them
 * takes the wait over. This does not return.
 *
 * Parking can also run Perl code, in the destructors of what the caller's
 * finished frames still held. That code must find the callee taken, so the
 * two are linked before the caller is parked. If the park then throws, the
 * handler in S_generator_resume() cuts the link again. */
static void
S_chain_suspend(pTHX_ GENERATOR_RUN *run, PERL_GENERATOR *child)
{
    for (;;) {
        PERL_GENERATOR * const parent = run->generator;
        struct perl_execution_chain * const chain = child->chain;
        SV * const old_value = parent->value;

        parent->value = child->value ? newSVsv(child->value) : NULL;
        parent->awaiting = child->awaiting;
        parent->ceding = child->ceding;
        parent->yield_pending = TRUE;

        /* Were the callee to vanish, the answer to the wait would stand in
         * for the values its call was to return. */
        parent->yield_context = chain->gimme;
        PL_op = chain->return_op;

        chain->parent = parent;
        parent->chain_callee = child;

        /* What the caller reported last time is released here and not
         * left to its temporaries, which are not cleared while it stays
         * in the middle of this call. That can run a destructor, like
         * the park which follows, and the callee is already held. */
        SvREFCNT_dec(old_value);
        S_execution_park(aTHX_ parent);

        if (parent == run->root)
            break;
        child = S_chain_leave(aTHX_ run);
    }

    run->root->chain_leaf = NULL;
    PerlProc_longjmp(run->env->je_buf, 3);
    NOT_REACHED;
}

/* parent heads a suspended chain and has been made current again, with
 * nothing delivered to it. Enter each execution beneath it in turn, as the
 * call which first entered it did, and give the last of them what parent
 * was resumed with: that is the one which was waiting.
 *
 * Each link is cut before the execution above it is re-entered and made
 * again once the one below is current. An error on the way down is then
 * raised in a running execution with nothing suspended beneath it, and
 * whatever it did not reach is left as S_chain_suspend() leaves it. The
 * waiting execution then still holds what it was to be given. That is
 * never delivered: the next call which reaches it replaces it first. */
static void
S_chain_resume(pTHX_ GENERATOR_RUN *run, PERL_GENERATOR *parent,
               PERL_GENERATOR *child)
{
    PERL_GENERATOR * const root = run->root;

    while (child) {
        struct perl_execution_chain * const chain = child->chain;
        PERL_GENERATOR * const next = child->chain_callee;

        if (!local_bindings_validate(child->local_bindings, &child->process,
                                     child->environment.rsgv))
            PERL_THROW_ERROR_ITERATOR_GENERATOR_CONTINUATION_UNAVAILABLE();

        if (next) {
            child->chain_callee = NULL;
            next->chain->parent = NULL;
        }

        chain->resumer.hook = PL_runops_boundary_hook;
        chain->resumer.data = PL_runops_boundary_data;
        chain->resumer.restartjmpenv = PL_restartjmpenv;
        chain->resumer.matches = S_execution_matches_prepare(aTHX_ TRUE);
        S_execution_matches_park(aTHX_ chain->resumer.matches);
        process_state_save(&chain->resumer.state);
        S_generator_begin_run(aTHX_ child, chain->gimme);
        S_execution_install(aTHX_ child);

        chain->parent = parent;
        chain->swapped = FALSE;
        root->chain_leaf = child;
        run->generator = child;
        run->stackinfo = NULL;

        S_generator_owner_hold(aTHX_ child);
        S_generator_reentry(aTHX_ child, run->env, chain->gimme,
                            &chain->swapped, !next);

        parent = child;
        child = next;
    }
    run->stackinfo = PL_curstackinfo;
}

/* A generator which was entered by its caller's "yield_from" has yielded
 * and been parked. The values are not for that caller but for whoever
 * called it. So the caller is parked too, in the middle of the delegation,
 * holding the same values as its own yield. If it was itself delegated to,
 * the same happens one level further up.
 *
 * The values then leave in the usual way for a yield. If the last one
 * parked is the root, this jumps to its resume and does not return.
 * Otherwise it returns the op at which the next caller up carries on, with
 * the values on its stack. The next call to any of the delegating
 * generators finds the one it had called recorded in chain_callee, and
 * S_execution_reenter() goes straight back down. */
static OP *
S_chain_delegate(pTHX_ GENERATOR_RUN *run)
{
    PERL_GENERATOR * const yielded = run->generator;
    PERL_GENERATOR *child = S_chain_leave(aTHX_ run);

    for (;;) {
        PERL_GENERATOR * const parent = run->generator;
        struct perl_execution_chain * const chain = child->chain;
        const bool last = parent == run->root || !parent->chain->delegated;
        AV *old_values = NULL;
        SV *old_value = NULL;

        /* Only the last generator parked hands the values on, so only it
         * is given them. Neither is ever changed in place, so they can
         * be shared with the generator which yielded them. */
        if (last) {
            old_values = parent->values;
            old_value = parent->value;
            parent->values =
                MUTABLE_AV(SvREFCNT_inc(MUTABLE_SV(yielded->values)));
            parent->value = SvREFCNT_inc(yielded->value);
        }
        parent->awaiting = FALSE;
        parent->ceding = FALSE;
        parent->yield_pending = TRUE;
        parent->yield_context = chain->gimme;
        PL_op = chain->return_op;

        /* As in S_chain_suspend(): the callee is held before its caller
         * is parked, and the resume's handler undoes that if the park
         * throws. The error is then raised at the "yield_from". What
         * the caller yielded last time is released once the callee is
         * held, and not left to temporaries which are not cleared for as
         * long as the delegation lasts. */
        chain->parent = parent;
        parent->chain_callee = child;
        SvREFCNT_dec(MUTABLE_SV(old_values));
        SvREFCNT_dec(old_value);
        S_execution_park(aTHX_ parent);

        if (parent == run->root) {
            run->root->chain_leaf = NULL;
            PerlProc_longjmp(run->env->je_buf, 3);
            NOT_REACHED;
        }
        if (last)
            return S_chain_return(aTHX_ run);
        child = S_chain_leave(aTHX_ run);
    }
}

/* Enter a generator from an op of the current execution, which the loop
 * owning that execution is running. The generator gets no arguments. Its
 * values, or what it returns, are pushed for return_op to find. */
static OP *
S_chain_enter_from_op(pTHX_ GENERATOR_RUN *run, PERL_GENERATOR *inner,
                      U8 gimme, OP *return_op, bool delegated)
{
    struct perl_execution_chain *chain = inner->chain;

    if (!chain) {
        Newxz(chain, 1, struct perl_execution_chain);
        inner->chain = chain;
    }
    assert(!chain->parent);
    SvREFCNT_dec(MUTABLE_SV(chain->args));
    chain->args = newAV();
    chain->gimme = gimme;
    chain->return_op = return_op;
    chain->delegated = delegated;
    run->entering = inner;

    return S_chain_enter(aTHX_ run, FALSE);
}

/* pp_yield calls this for "yield_from EXPR". The generator is entered as
 * a call from this body would enter it, with no arguments and in the
 * context of the expression, and marked as delegated to. Its yields then
 * go to this generator's caller, through S_chain_delegate(), and the
 * arguments of later calls to this generator go to it. When its body ends,
 * what it returned becomes the value of the expression, and if it dies the
 * error is raised here, both as for an ordinary call.
 *
 * Returns the op at which the loop carries on: in the other generator, or
 * after the expression if that one had nothing left to run. */
OP *
Perl_generator_yield_from(pTHX_ SV **values, SSize_t count)
{
    GENERATOR_RUN * const run = (GENERATOR_RUN *)PL_runops_boundary_data;
    PERL_GENERATOR * const outer = run ? run->generator : NULL;
    const U8 gimme = GIMME_V;
    PERL_GENERATOR *inner;
    SV *wrapper;

    PERL_ARGS_ASSERT_GENERATOR_YIELD_FROM;

    if (!outer || outer->magic != PERL_GENERATOR_MAGIC
        || outer->state != PERL_GENERATOR_RUNNING)
        PERL_THROW_ERROR_ITERATOR_GENERATOR_YIELD_WITHOUT_RUNNING_CONTEXT();

    /* The other generator's yields suspend this one, so the rule for a
     * yield applies here too. */
    if (!S_execution_owns_loop(aTHX_ run))
        PERL_THROW_ERROR_ITERATOR_GENERATOR_NATIVE_CALLBACK_UNSUPPORTED();

    if (count == 1)
        SvGETMAGIC(values[0]);
    if (count != 1 || !S_iterator_is_generator(aTHX_ values[0]))
        PERL_THROW_ERROR_ITERATOR_GENERATOR_DELEGATE_REQUIRES_GENERATOR();

    wrapper = SvRV(values[0]);
    inner = (PERL_GENERATOR *)CvXSUBANY(MUTABLE_CV(wrapper)).any_ptr;

    /* Keep it for as long as this statement lasts, which is at least as
     * long as the delegation. */
    sv_2mortal(SvREFCNT_inc_simple_NN(wrapper));
    rpp_popfree_to_NN(values - 1);

    if (S_chain_holds(aTHX_ inner))
        PERL_THROW_ERROR_ASYNC_RELAY_BUSY();
    if (inner->pads_switching)
        PERL_THROW_ERROR_ITERATOR_GENERATOR_NO_SUSPENDED_CONTINUATION();

    /* One which has ended has nothing to yield and returns nothing. One
     * which failed, or is running, cannot be entered, and the resume says
     * so in the same words as for a call. */
    if (inner->state == PERL_GENERATOR_EXHAUSTED
        || inner->state == PERL_GENERATOR_FAILED
        || (inner->state != PERL_GENERATOR_NEW && !inner->captured)) {
        S_generator_resume(aTHX_ inner, NULL, NULL, gimme);
        if (gimme == G_SCALAR)
            rpp_xpush_1(&PL_sv_undef);
        return PL_op->op_next;
    }

    /* Only a task can wait with one which is waiting. */
    if (inner->state == PERL_GENERATOR_YIELDED
        && (inner->awaiting || inner->ceding)
        && !run->root->await_allowed)
        PERL_THROW_ERROR_ASYNC_GENERATOR_ADAPTER_REQUIRED();

    return S_chain_enter_from_op(aTHX_ run, inner, gimme, PL_op->op_next,
                                 TRUE);
}

static AV *
S_iter_state(pTHX_ SV *adapter)
{
    MAGIC * const mg = mg_findext(SvRV(adapter), PERL_MAGIC_ext,
                                  &S_iter_adapter_magic);

    return mg ? MUTABLE_AV(mg->mg_obj) : NULL;
}

/* The comparison which equ makes: undef matches only undef, and defined
 * values are compared as strings, through any overloading.
 *
 * Pragmas in force where the loop was written, such as "no overloading" or
 * "use bytes", should have no say in it. They would here, where the
 * current statement is the loop's. The comparison is therefore made as of
 * the first statement of the adapter, which is a sub of the core's. An
 * exception puts the current statement right as it unwinds. */
static bool
S_iter_is_stop(pTHX_ SV *adapter, SV *value, SV *stop)
{
    COP * const loop_cop = PL_curcop;
    OP * const start = CvSTART(MUTABLE_CV(SvRV(adapter)));
    bool is_stop;

    SvGETMAGIC(value);
    if (value != stop)
        SvGETMAGIC(stop);

    if (!SvOK(value) || !SvOK(stop))
        return !SvOK(value) && !SvOK(stop);

    if (start && (start->op_type == OP_NEXTSTATE
                  || start->op_type == OP_DBSTATE))
        PL_curcop = (COP *)start;
    is_stop = sv_streq_flags(value, stop, 0);
    PL_curcop = loop_cop;

    return is_stop;
}

/* Take in what one call of the source returned. A source with a lifecycle
 * is called in list context, and every value is an item, until it says
 * after a call that it has ended. What that last call returned is its
 * result and not items. A CALL method is the exception: it is a step of
 * its own making, which can finish the iterator beneath it part-way, so
 * all that it returns is items.
 *
 * A plain callable is called in list context too, until it returns an
 * empty list, or in scalar context for one item if there is a stop value.
 *
 * If the call completed the adapter itself, what it returned is not
 * wanted. The values are count entries of the argument stack, starting at
 * offset first. */
static void
S_iter_absorb(pTHX_ AV *state, PERL_ITERATOR *lifecycle, SSize_t first,
              SSize_t count)
{
    const U32 kind = (U32)SvUV(AvARRAY(state)[ITER_STATE_KIND]);
    AV * const pending = MUTABLE_AV(SvRV(AvARRAY(state)[ITER_STATE_PENDING]));
    SSize_t i;

    if (!lifecycle || lifecycle->state != PERL_ITERATOR_RUNNING)
        return;

    if (kind & ITER_SOURCE_LIFECYCLE
        ? S_iterator_state(aTHX_ AvARRAY(state)[ITER_STATE_SOURCE])
            != PERL_ITERATOR_RUNNING
        : !count && ITER_SOURCE_GIMME(kind) == G_LIST)
    {
        sv_setiv(SvRV(AvARRAY(state)[ITER_STATE_DONE]), 1);
        if (!(kind & ITER_SOURCE_METHOD)) {
            if (kind & ITER_SOURCE_LIFECYCLE)
                S_iterator_keep_result(aTHX_
                    AvARRAY(state)[ITER_STATE_SOURCE], first, count);
            return;
        }
    }

    /* Copying a value can run code, and that code can move the stack. */
    if (ITER_SOURCE_GIMME(kind) == G_LIST) {
        for (i = 0; i < count; i++)
            av_push(pending, newSVsv(PL_stack_base[first + i]));
    }
    else
        av_push(pending, count ? newSVsv(PL_stack_base[first]) : newSV(0));
}

/* Call a source which is not a generator, from here, and take in what it
 * returns. Its temporaries and regex captures are kept inside the call. */
static void
S_iter_call_source(pTHX_ AV *state, PERL_ITERATOR *lifecycle)
{
    const U32 kind = (U32)SvUV(AvARRAY(state)[ITER_STATE_KIND]);
    SV * const source = AvARRAY(state)[ITER_STATE_SOURCE];
    const U8 gimme = ITER_SOURCE_GIMME(kind);
    const SSize_t base = PL_stack_sp - PL_stack_base;

    ENTER;
    SAVETMPS;
    S_iter_call_begin(aTHX_ source, gimme, NULL);
    PUSHMARK(PL_stack_sp);
    if (kind & ITER_SOURCE_METHOD) {
        rpp_xpush_1(source);
        call_method("CALL", gimme);
    }
    else
        call_sv(source, gimme);
    S_iter_call_end(aTHX);
    S_iter_absorb(aTHX_ state, lifecycle, base + 2,
                  (PL_stack_sp - PL_stack_base) - (base + 1));
    rpp_popfree_to(PL_stack_base + base);
    FREETMPS;
    LEAVE;
}

/* The sub which steps a source through its CALL method, or NULL. The
 * method's $_[0] is the scalar kept in the state, so a CALL which
 * assigned to it can have left anything there. */
static CV *
S_iter_call_method(pTHX_ SV *source)
{
    GV *method;

    if (!SvROK(source) || !SvOBJECT(SvRV(source)))
        return NULL;

    method = gv_fetchmethod_autoload(SvSTASH(SvRV(source)), "CALL", FALSE);
    return method && isGV(method) ? GvCV(method) : NULL;
}

/* for, map and grep over iter() call this for their next item. It returns
 * the item, or NULL at the end, unless it sets *by_loop.
 *
 * Every value a source with a lifecycle returns from one call is an item,
 * so a yield of several is spread over as many passes and an empty one is
 * skipped. What it returns from the call which ends it is its result and
 * not an item. A stop value ends the sequence when an item matches it, and
 * is not itself handed out.
 *
 * When the buffer is empty the source has to be run. Where the loop which
 * owns the current execution can do that, it must, so that the source can
 * suspend: a generator is entered through the chain, and beneath a task
 * any other source is called as an ordinary sub. *by_loop then says so,
 * and nothing has been run. The consumer notes that it has a pull in
 * progress and returns the op from iter_direct_enter(). When the loop
 * comes back to the consumer's op, iter_direct_take() takes in what was
 * produced, and the consumer asks here again. Otherwise the source is
 * run here and now, as it is for a consumer which passes no by_loop. */
SV *
Perl_iter_direct_pull(pTHX_ SV *adapter, bool *by_loop)
{
    AV * const state = S_iter_state(aTHX_ adapter);
    PERL_ITERATOR *lifecycle;
    AV *pending;
    SV *done;
    U32 kind;

    PERL_ARGS_ASSERT_ITER_DIRECT_PULL;

    if (by_loop)
        *by_loop = FALSE;

    /* An adapter has no state if its source is not a reference. Calling
     * the adapter gets that refused. */
    if (!state)
        return S_iter_call_adapter(aTHX_ adapter);

    lifecycle = S_iterator_from_sv(aTHX_ adapter);
    pending = MUTABLE_AV(SvRV(AvARRAY(state)[ITER_STATE_PENDING]));
    done = SvRV(AvARRAY(state)[ITER_STATE_DONE]);
    kind = (U32)SvUV(AvARRAY(state)[ITER_STATE_KIND]);

    for (;;) {
        SV * const source = AvARRAY(state)[ITER_STATE_SOURCE];
        GENERATOR_RUN * const run = (GENERATOR_RUN *)PL_runops_boundary_data;
        PERL_GENERATOR *generator;

        if (!lifecycle || lifecycle->state != PERL_ITERATOR_RUNNING)
            return NULL;

        if (AvFILL(pending) >= 0) {
            SV * const value = sv_2mortal(av_shift(pending));

            if (kind & ITER_SOURCE_STOP) {
                const bool is_stop =
                    S_iter_is_stop(aTHX_ adapter, value,
                                   AvARRAY(state)[ITER_STATE_STOP]);

                /* An overloaded comparison can have completed the adapter. */
                if (lifecycle->state != PERL_ITERATOR_RUNNING)
                    return NULL;
                if (is_stop) {
                    lifecycle->state = PERL_ITERATOR_COMPLETED;
                    return NULL;
                }
            }
            if (SvTRUE(done) && AvFILL(pending) < 0)
                lifecycle->state = PERL_ITERATOR_COMPLETED;
            return value;
        }
        if (SvTRUE(done)) {
            lifecycle->state = PERL_ITERATOR_COMPLETED;
            return NULL;
        }

        if (!(kind & ITER_SOURCE_GENERATOR)) {
            if (kind & ITER_SOURCE_LIFECYCLE
                && S_iterator_state(aTHX_ source) != PERL_ITERATOR_RUNNING) {
                sv_setiv(done, 1);
                continue;
            }

            /* Beneath a task the source may wait, so the task's loop has
             * to be the one which calls it. What is no longer an object
             * with a CALL method is called below, and fails as the
             * adapter's own method call would. */
            if (by_loop && async_owner()
                && (!(kind & ITER_SOURCE_METHOD)
                    || S_iter_call_method(aTHX_ source)))
            {
                *by_loop = TRUE;
                return NULL;
            }

            S_iter_call_source(aTHX_ state, lifecycle);
            continue;
        }

        /* A generator which has been closed is no longer one. */
        if (!S_iterator_is_generator(aTHX_ source)) {
            sv_setiv(done, 1);
            continue;
        }
        generator = (PERL_GENERATOR *)CvXSUBANY(MUTABLE_CV(SvRV(source))).any_ptr;
        if (generator->state == PERL_GENERATOR_EXHAUSTED
            || generator->state == PERL_GENERATOR_FAILED) {
            sv_setiv(done, 1);
            continue;
        }

        /* From here on, the same answers as a call to it would get. */
        if (S_chain_holds(aTHX_ generator))
            PERL_THROW_ERROR_ASYNC_RELAY_BUSY();
        if (generator->pads_switching)
            PERL_THROW_ERROR_ITERATOR_GENERATOR_NO_SUSPENDED_CONTINUATION();
        if (generator->state != PERL_GENERATOR_NEW && !generator->captured)
            S_generator_resume(aTHX_ generator, NULL, NULL, G_LIST);

        if (by_loop && run && run->root
            && run->generator->state == PERL_GENERATOR_RUNNING
            && !generator->await_allowed
            && S_execution_owns_loop(aTHX_ run))
        {
            if (generator->state == PERL_GENERATOR_YIELDED
                && (generator->awaiting || generator->ceding)
                && !run->root->await_allowed)
                PERL_THROW_ERROR_ASYNC_GENERATOR_ADAPTER_REQUIRED();

            *by_loop = TRUE;
            return NULL;
        }

        if (generator->state == PERL_GENERATOR_YIELDED
            && (generator->awaiting || generator->ceding))
            PERL_THROW_ERROR_ASYNC_GENERATOR_ADAPTER_REQUIRED();

        if (S_generator_resume(aTHX_ generator, newAV(), NULL, G_LIST)) {
            AV * const values = generator->values;
            const SSize_t count = values ? AvFILLp(values) + 1 : 0;
            SSize_t i;

            /* The generator's body can have completed the adapter while it
             * ran. What it then yielded is not kept, as the adapter's own
             * sub would not keep it. */
            if (lifecycle->state != PERL_ITERATOR_RUNNING)
                return NULL;

            for (i = 0; i < count; i++)
                av_push(pending, newSVsv(AvARRAY(values)[i]));
        }
        else
            sv_setiv(done, 1);
    }
}

/* A source which the owning loop called for iter_direct_enter() has
 * returned. Leave what it returned where the source was, and go back to
 * the consumer. The loop can suspend between the call and its return, so
 * this op cannot be kept in the loop's own frame, as the op for the call
 * is. */
static OP *
S_iter_leave(pTHX)
{
    OP * const retop = CX_CUR()->blk_iter_call.retop;
    const SSize_t base = S_iter_call_end(aTHX);
    SV ** const svp = PL_stack_base + base;
    SV * const source = *svp;

    Move(svp + 1, svp, PL_stack_sp - svp, SV *);
    PL_stack_sp--;
    if (rpp_stack_is_rc())
        SvREFCNT_dec_NN(source);
    return retop;
}

static OP S_iter_leave_op = {
    NULL, NULL, S_iter_leave, 0, OP_NULL, 0, 0, 0, 0, 0, 0, 0, 0, 0
};

/* iter_direct_pull() has said that the loop which owns the current
 * execution has to run the adapter's source. Returns the op which does
 * that. The source's values are pushed where the stack now ends, and the
 * loop carries on at return_op, which is the consumer's own op. */
OP *
Perl_iter_direct_enter(pTHX_ SV *adapter, OP *return_op)
{
    AV * const state = S_iter_state(aTHX_ adapter);
    GENERATOR_RUN * const run = (GENERATOR_RUN *)PL_runops_boundary_data;
    SV *source;
    SV *callee;
    SV *argument = NULL;
    U32 kind;

    PERL_ARGS_ASSERT_ITER_DIRECT_ENTER;

    assert(state && run);
    source = AvARRAY(state)[ITER_STATE_SOURCE];
    kind = (U32)SvUV(AvARRAY(state)[ITER_STATE_KIND]);

    if (kind & ITER_SOURCE_GENERATOR)
        return S_chain_enter_from_op(aTHX_ run,
            (PERL_GENERATOR *)CvXSUBANY(MUTABLE_CV(SvRV(source))).any_ptr,
            G_LIST, return_op, FALSE);

    callee = source;
    if (kind & ITER_SOURCE_METHOD) {
        CV * const method = S_iter_call_method(aTHX_ source);

        assert(method);
        callee = MUTABLE_SV(method);
        argument = source;
    }

    S_iter_call_begin(aTHX_ source, ITER_SOURCE_GIMME(kind), return_op);
    return S_async_call(aTHX_ callee, &argument, argument ? 1 : 0,
                        ITER_SOURCE_GIMME(kind),
                        &S_iter_leave_op);
}

/* The call which step() made of its iterator has returned, and what it
 * returned lies above the iterator on the argument stack, at offset base.
 * Keep it, and say whether it was a step. It was unless it ended the
 * iterator, whatever it returned. */
static bool
S_iterator_step_taken(pTHX_ SSize_t base)
{
    SV * const iterator = PL_stack_base[base];
    const SSize_t count = (PL_stack_sp - PL_stack_base) - base;

    if (S_iterator_state(aTHX_ iterator) == PERL_ITERATOR_RUNNING) {
        S_iterator_list_set(aTHX_ MUTABLE_CV(SvRV(iterator)),
                            &S_iterator_step_magic,
                            S_stack_list(aTHX_ base + 1, count));
        return TRUE;
    }
    S_iterator_keep_result(aTHX_ iterator, base + 1, count);
    return FALSE;
}

/* The owning loop has made the call for step(), and goes on after it. */
static OP *
S_iterator_step_leave(pTHX)
{
    OP * const retop = CX_CUR()->blk_iter_call.retop;
    const U8 gimme = CX_CUR()->blk_gimme;
    const SSize_t base = S_iter_call_end(aTHX);
    const bool stepped = S_iterator_step_taken(aTHX_ base);

    rpp_popfree_to_NN(PL_stack_base + base - 1);
    if (gimme != G_VOID) {
        rpp_extend(1);
        rpp_push_IMM(boolSV(stepped));
    }
    return retop;
}

static OP S_iterator_step_leave_op = {
    NULL, NULL, S_iterator_step_leave, 0, OP_NULL, 0, 0, 0, 0, 0, 0, 0, 0, 0
};

/* The op which step() has the owning loop run straight after the op that
 * called it. The XSUB returned the iterator and the arguments for it. */
static OP *
S_iterator_step_enter(pTHX)
{
    OP * const retop = PL_op->op_next;
    const U8 gimme = GIMME_V;
    AV * const call = MUTABLE_AV(SvRV(*PL_stack_sp));

    sv_2mortal(SvREFCNT_inc_simple_NN(MUTABLE_SV(call)));
    rpp_popfree_1_NN();
    S_iter_call_begin(aTHX_ AvARRAY(call)[0], gimme, retop);
    return S_async_call(aTHX_ AvARRAY(call)[0], AvARRAY(call) + 1,
                        AvFILLp(call), G_LIST, &S_iterator_step_leave_op);
}

/* $iterator->step(@args) calls the iterator for its next items, and returns
 * whether there were any more to ask for. The items are kept, for items()
 * to give.
 *
 * The iterator may have to wait for a task, so the call is made by the
 * loop which owns the current execution, if there is one and it is the
 * loop that called this. S_chain_call() explains how that is arranged. */
static XS(XS_iterator_step)
{
    dXSARGS;
    const U8 gimme = GIMME_V;
    const SSize_t base = ax - 1;
    GENERATOR_RUN * const run = (GENERATOR_RUN *)PL_runops_boundary_data;
    SV *self;
    CV *iterator;
    AV *left;
    bool stepped = FALSE;

    if (items < 1)
        croak_xs_usage(cv, "iterator, ...");

    self = ST(0);
    if (S_iterator_state(aTHX_ self) == PERL_ITERATOR_INVALID)
        PERL_THROW_ERROR_ITERATOR_STEP_ITERATOR_REQUIRED();
    iterator = MUTABLE_CV(SvROK(self) ? SvRV(self) : self);
    sv_2mortal(SvREFCNT_inc_simple_NN(MUTABLE_SV(iterator)));

    left = S_iterator_list(aTHX_ iterator, &S_iterator_items_magic);
    if (left && AvFILL(left) >= 0) {
        AV *list;

        if (items > 1)
            PERL_THROW_ERROR_ITERATOR_STEP_UNEXPECTED_ARGUMENTS();
        list = MUTABLE_AV(sv_2mortal(MUTABLE_SV(newAV())));
        while (AvFILL(left) >= 0)
            av_push(list, av_shift(left));
        S_iterator_list_set(aTHX_ iterator, &S_iterator_step_magic, list);
        stepped = TRUE;
    }
    else {
        PERL_ITERATOR_STATE state;

        S_iterator_list_set(aTHX_ iterator, &S_iterator_step_magic, NULL);
        state = S_iterator_state(aTHX_ MUTABLE_SV(iterator));

        /* A generator which has failed reports that itself. */
        if (state == PERL_ITERATOR_FAILED
            && !S_iterator_is_generator(aTHX_ MUTABLE_SV(iterator)))
            PERL_THROW_ERROR_ITERATOR_STEP_FAILED();

        if (state != PERL_ITERATOR_COMPLETED) {
            AV * const call = MUTABLE_AV(sv_2mortal(MUTABLE_SV(newAV())));
            SSize_t i;

            av_push(call, newRV_inc(MUTABLE_SV(iterator)));
            for (i = 1; i < items; i++)
                av_push(call, SvREFCNT_inc_simple_NN(ST(i)));

            if (run && run->root
                && run->generator->state == PERL_GENERATOR_RUNNING
                && PL_op->op_type == OP_ENTERSUB
                && PL_op->op_ppaddr == PL_ppaddr[OP_ENTERSUB]
                && S_execution_owns_loop(aTHX_ run))
            {
                Zero(&run->enter_op, 1, OP);
                run->enter_op.op_type = OP_NULL;
                run->enter_op.op_ppaddr = S_iterator_step_enter;
                run->enter_op.op_flags = gimme;
                run->enter_op.op_next = PL_op->op_next;
                Zero(&run->enter_redirect, 1, OP);
                run->enter_redirect.op_type = OP_NULL;
                run->enter_redirect.op_ppaddr = PL_ppaddr[OP_NULL];
                run->enter_redirect.op_next = &run->enter_op;
                PL_op = &run->enter_redirect;

                rpp_popfree_to_NN(PL_stack_base + base);
                rpp_xpush_1(sv_2mortal(newRV_inc(MUTABLE_SV(call))));
                return;
            }

            S_iter_call_begin(aTHX_ AvARRAY(call)[0], gimme, NULL);
            PUSHMARK(PL_stack_sp);
            for (i = 1; i <= AvFILLp(call); i++)
                rpp_xpush_1(AvARRAY(call)[i]);
            call_sv(AvARRAY(call)[0], G_LIST);
            stepped = S_iterator_step_taken(aTHX_ S_iter_call_end(aTHX));
        }
    }

    rpp_popfree_to(PL_stack_base + base);
    if (gimme != G_VOID) {
        rpp_extend(1);
        rpp_push_IMM(boolSV(stepped));
    }
}

/* The owning loop has run the source, for iter_direct_enter(), and is back
 * at the consumer's op. What the source produced is on the stack above
 * the offset base. Take it in, by the rules for its kind, and remove it.
 * What a generator leaves when it has ended is what it returned, and is
 * dropped. */
void
Perl_iter_direct_take(pTHX_ SV *adapter, SSize_t base)
{
    AV * const state = S_iter_state(aTHX_ adapter);
    const SSize_t count = (PL_stack_sp - PL_stack_base) - base;

    PERL_ARGS_ASSERT_ITER_DIRECT_TAKE;

    if (state) {
        const U32 kind = (U32)SvUV(AvARRAY(state)[ITER_STATE_KIND]);
        PERL_ITERATOR * const lifecycle = S_iterator_from_sv(aTHX_ adapter);
        SV * const source = AvARRAY(state)[ITER_STATE_SOURCE];

        if (!(kind & ITER_SOURCE_GENERATOR))
            S_iter_absorb(aTHX_ state, lifecycle, base + 1, count);
        else if (!S_iterator_is_generator(aTHX_ source)
            || ((PERL_GENERATOR *)CvXSUBANY(MUTABLE_CV(SvRV(source))).any_ptr)->state
                    != PERL_GENERATOR_YIELDED)
            sv_setiv(SvRV(AvARRAY(state)[ITER_STATE_DONE]), 1);
        else if (lifecycle && lifecycle->state == PERL_ITERATOR_RUNNING) {
            AV * const pending =
                MUTABLE_AV(SvRV(AvARRAY(state)[ITER_STATE_PENDING]));
            SSize_t i;

            /* Copying a value can run code, and that can move the stack. */
            for (i = 1; i <= count; i++)
                av_push(pending, newSVsv(PL_stack_base[base + i]));
        }
    }
    rpp_popfree_to_NN(PL_stack_base + base);
}

/* pp_iter calls this for the next item of a loop over iter(), to go into
 * the loop variable at position index. It returns the item, or NULL at the
 * end, unless it sets *opp to the op which has the owning loop run the
 * source. The loop's context then holds an array in iter_async_values for
 * as long as that pull is in progress, and a mark says where the values
 * will start. The loop comes back to the iter op from the top, and carries
 * on at this variable. */
SV *
Perl_iter_direct_next(pTHX_ PERL_CONTEXT *cx, PADOFFSET index, OP **opp)
{
    SV * const adapter = cx->blk_loop.iter_source;
    bool by_loop;
    SV * const item = iter_direct_pull(adapter, &by_loop);

    PERL_ARGS_ASSERT_ITER_DIRECT_NEXT;

    *opp = NULL;
    if (!by_loop)
        return item;

    /* Nothing has run since pp_iter read its context. */
    cx->blk_loop.iter_async_values = newAV();
    cx->blk_loop.iter_async_index = index;
    PUSHMARK(PL_stack_sp);
    *opp = iter_direct_enter(adapter, PL_op);
    return NULL;
}

/* The owning loop is back at the iter op after a pull which
 * iter_direct_next() began. */
void
Perl_iter_direct_collect(pTHX_ PERL_CONTEXT *cx)
{
    AV * const marker = cx->blk_loop.iter_async_values;

    PERL_ARGS_ASSERT_ITER_DIRECT_COLLECT;

    /* The marker stays on the loop until the values are in, so that the
     * loop releases it if copying one of them dies. */
    iter_direct_take(cx->blk_loop.iter_source, POPMARK);

    /* Copying and releasing the values can have moved the context stack.
     * The loop is still the innermost context. */
    CX_CUR()->blk_loop.iter_async_values = NULL;
    SvREFCNT_dec(MUTABLE_SV(marker));
}

/* An execution entered through a chain died. It fails as it would after a
 * nested resume, and its error is raised again in the caller. This does
 * not return: the error is either caught in the caller or fails it in
 * turn, and both arrive back at the root's JMPENV. */
static void
S_chain_fail(pTHX_ GENERATOR_RUN *run)
{
    PERL_GENERATOR * const child = run->generator;
    struct perl_execution_chain * const chain = child->chain;
    PERL_GENERATOR * const parent = chain->parent;
    SV *error;

    S_generator_fail(aTHX_ child);
    chain->parent = NULL;
    run->generator = parent;
    run->root->chain_leaf = parent == run->root ? NULL : parent;
    S_execution_restore_resumer(aTHX_ child, &chain->resumer, chain->swapped);
    run->stackinfo = PL_curstackinfo;
    S_generator_free_pads(aTHX_ child);
    PL_restartjmpenv = PL_top_env;

    error = child->error;
    child->error = NULL;
    Perl_diag_propagate_exception(aTHX_ sv_2mortal(error));
}

/* The process is exiting from inside an execution entered through a
 * chain. Unwind and release each one, from the one which was running up
 * to the root, which the resume then deals with itself. */
static void
S_chain_unwind_for_exit(pTHX_ GENERATOR_RUN *run, JMPENV *env)
{
    while (run->generator != run->root) {
        PERL_GENERATOR * const child = run->generator;
        struct perl_execution_chain * const chain = child->chain;
        PERL_GENERATOR * const parent = chain->parent;

        S_generator_unwind_for_exit(aTHX_ child, env);
        chain->parent = NULL;
        run->generator = parent;
        run->root->chain_leaf = parent == run->root ? NULL : parent;
        S_execution_restore_resumer(aTHX_ child, &chain->resumer,
                                    chain->swapped);
        S_generator_release_for_exit(aTHX_ child);
    }
}

static int
S_generator_resume(pTHX_ PERL_GENERATOR *generator, AV *args, SV *exception,
                   U8 context)
{
    EXECUTION_RESUMER resumer;
    const bool new_generator = generator->state == PERL_GENERATOR_NEW;
    volatile bool default_variables_swapped = FALSE;
    volatile bool exiting = FALSE;
    AV * volatile exit_errors = NULL;
    GENERATOR_RUN run;
    int ret;

    PERL_ARGS_ASSERT_GENERATOR_RESUME;
    Zero(&run, 1, GENERATOR_RUN);
    run.generator = generator;
    run.root = generator;
    resumer.hook = PL_runops_boundary_hook;
    resumer.data = PL_runops_boundary_data;
    resumer.restartjmpenv = PL_restartjmpenv;
    if (generator->pads_switching)
        PERL_THROW_ERROR_ITERATOR_GENERATOR_CONTINUATION_UNAVAILABLE();
    if (generator->state == PERL_GENERATOR_EXHAUSTED) {
        AV * const old_result = generator->result;
        /* Releasing old values can call this exhausted wrapper again. */
        generator->result = newAV();
        SvREFCNT_dec((SV *)old_result);
        return 0;
    }
    if (generator->state == PERL_GENERATOR_FAILED)
        PERL_THROW_ERROR_ITERATOR_GENERATOR_CANNOT_RESUME_FAILED();
    if (generator->state != PERL_GENERATOR_NEW && !generator->captured)
        PERL_THROW_ERROR_ITERATOR_GENERATOR_NO_SUSPENDED_CONTINUATION();

    resumer.matches = S_generator_accept_call(aTHX_ generator, args,
                                              exception);

    S_execution_matches_park(aTHX_ resumer.matches);
    process_state_save(&resumer.state);
    S_generator_begin_run(aTHX_ generator, context);
    if (generator->stack_pushed)
        S_execution_install(aTHX_ generator);
    /* Native callbacks can run another loop on this same Perl stack. Their
     * return is not completion of the generator. Only its owning loop gets
     * the generator boundary hook. Yield operations use the active data. */
    PL_runops_boundary_hook = NULL;
    PL_runops_boundary_data = &run;

    dJMPENV;
    JMPENV_PUSH(ret);
    /* Rebuild run before callbacks can read it after a longjmp. The
     * execution which was running is kept in the root's record, where a
     * longjmp cannot lose it. */
    run.root = generator;
    run.generator = generator->chain_leaf ? generator->chain_leaf : generator;
    run.entering = NULL;
    run.env = &cur_env;
    run.stackinfo = ret ? PL_curstackinfo : NULL;
    /* An execution which is still running but names a callee could not be
     * parked on top of it. See S_chain_suspend(). */
    if (ret && run.generator->chain_callee
        && run.generator->state == PERL_GENERATOR_RUNNING) {
        run.generator->chain_callee->chain->parent = NULL;
        run.generator->chain_callee = NULL;
    }
    switch (ret) {
    case 0:
        /* This loop owns the exception guard and can restart an eval after
         * a catch. A nested docatch loop would disappear when we yield. */
        cur_env.je_mustcatch = FALSE;
        if (!new_generator) {
            S_execution_adopt_evals(aTHX_ &cur_env);
            S_generator_owner_hold(aTHX_ generator);
        }
        if (new_generator
            && generator->state == PERL_GENERATOR_RUNNING
            && !generator->captured)
            S_generator_first_entry(aTHX_ generator,
                                    &default_variables_swapped);
        else
            S_execution_reenter(aTHX_ &run, generator, context,
                                &default_variables_swapped);
    run_execution:
        run.stackinfo = PL_curstackinfo;
        if (generator->await_allowed)
            S_async_runops(aTHX_ &run);
        else
            S_generator_runops(aTHX_ &run);
        break;
    case 2:
        exiting = TRUE;
    unwind_exit:
        S_chain_unwind_for_exit(aTHX_ &run, &cur_env);
        S_generator_unwind_for_exit(aTHX_ generator, &cur_env);
        JMPENV_POP;
        S_execution_restore_resumer(aTHX_ generator, &resumer,
                                    default_variables_swapped);
        PL_runops_boundary_hook = resumer.hook;
        PL_runops_boundary_data = resumer.data;
        PL_restartjmpenv = resumer.restartjmpenv;
        S_generator_release_for_exit(aTHX_ generator);
        if (exit_errors)
            S_generator_defer_cleanup_errors(aTHX_ exit_errors);
        my_exit_jump();
        NOT_REACHED;
    default:
        if (exiting && ret == 3) {
            SV * const error = SvROK(PERL_ERROR_OBJ) ? PERL_ERROR_OBJ : ERRSV;
            if (!exit_errors)
                exit_errors = newAV();
            av_push(exit_errors, newSVsv(error));
            goto unwind_exit;
        }
        if (generator->captured)
            break;
        if (ret == 3 && PL_restartjmpenv == PL_top_env && PL_restartop) {
            /* A failed park is a caught exception, not a completed yield.
             * Do not hand its packet to the caller at the next boundary.
             * The park had already weakened the references to the owning
             * object, which a running execution needs strong again. */
            if (run.generator->yield_pending) {
                S_generator_drop_packet(aTHX_ run.generator);
                S_generator_owner_hold(aTHX_ run.generator);
            }
            PL_op = PL_restartop;
            PL_restartop = NULL;
            PL_restartjmpenv = NULL;
#ifdef PERL_RC_STACK
            /* An exception thrown through an XSUB leaves the split that
             * runops_wrap restores for it as it rethrows. Every frame
             * above this restart is gone, so the split is stale.
             * docatch() clears it the same way. */
            assert(PL_curstackinfo->si_stack_nonrc_base
                   <= PL_stack_sp - PL_stack_base + 1);
            PL_curstackinfo->si_stack_nonrc_base = 0;
#endif
            goto run_execution;
        }
        if (run.generator != generator) {
            S_chain_fail(aTHX_ &run);
            NOT_REACHED;
        }
        S_generator_fail(aTHX_ generator);
        JMPENV_POP;
        PL_runops_boundary_hook = resumer.hook;
        PL_runops_boundary_data = resumer.data;
        S_execution_restore_resumer(aTHX_ generator, &resumer,
                                    default_variables_swapped);
        S_generator_free_pads(aTHX_ generator);
        PL_restartjmpenv = PL_top_env;
        {
            SV * const error = generator->error;
            generator->error = NULL;
            /* The body delivered this error inside its own eval frame, so it
             * was marked as caught and not printed. Propagating it reports
             * it if nothing in the caller catches it either. */
            Perl_diag_propagate_exception(aTHX_ sv_2mortal(error));
        }
        NOT_REACHED;
    }
    JMPENV_POP;

    PL_runops_boundary_hook = resumer.hook;
    PL_runops_boundary_data = resumer.data;
    if (generator->state == PERL_GENERATOR_EXHAUSTED)
        S_generator_retire(aTHX_ generator, &resumer);
    S_execution_restore_resumer(aTHX_ generator, &resumer,
                                default_variables_swapped);
    PL_restartjmpenv = resumer.restartjmpenv;
    return generator->state == PERL_GENERATOR_YIELDED ? 1 : 0;
}

int
Perl_generator_resume(pTHX_ PERL_GENERATOR *generator, AV *args)
{
    return S_generator_resume(aTHX_ generator, args, NULL, GIMME_V);
}

static int
S_runops_with_boundary(pTHX)
{
    return S_runops_with_hook(aTHX_ PL_runops_boundary_hook,
                             PL_runops_boundary_data);
}

static int
S_runops_with_hook(pTHX_ runops_boundary_proc_t hook, void *data)
{
    OP *op = PL_op;
    PERL_DTRACE_PROBE_OP(op);
    while ((PL_op = op = op->op_ppaddr(aTHX))) {
        PERL_DTRACE_PROBE_OP(op);
        if (hook && hook(aTHX_ op, data))
            return PERL_RUNOPS_BOUNDARY_YIELD;
    }
    if (hook && hook(aTHX_ NULL, data))
        return PERL_RUNOPS_BOUNDARY_YIELD;
    PERL_ASYNC_CHECK();

    TAINT_NOT;
    return 0;
}

int
Perl_runops_standard(pTHX)
{
    OP *op;

    PERL_ARGS_ASSERT_RUNOPS_STANDARD;

    op = PL_op;
    PERL_DTRACE_PROBE_OP(op);
    while ((PL_op = op = op->op_ppaddr(aTHX)))
        PERL_DTRACE_PROBE_OP(op);
    PERL_ASYNC_CHECK();

    TAINT_NOT;
    return 0;
}


#ifdef PERL_RC_STACK

/* this is a wrapper for all runops-style functions. It temporarily
 * reifies the stack if necessary, then calls the real runops function
 */
int
Perl_runops_wrap(pTHX)
{
    PERL_ARGS_ASSERT_RUNOPS_WRAP;

    /* runops loops assume a ref-counted stack. If we have been called via a
     * wrapper (pp_wrap or xs_wrap) with the top half of the stack not
     * reference-counted, or with a non-real stack, temporarily convert it
     * to reference-counted. This is because the si_stack_nonrc_base
     * mechanism only allows a single split in the stack, not multiple
     * stripes.
     * At the end, we revert the stack (or part thereof) to non-refcounted
     * to keep whoever our caller is happy.
     *
     * If what we call croaks, catch it, revert, then rethrow.
     */

    I32 cut;          /* the cut point between refcnted and non-refcnted */
    bool was_real  = cBOOL(AvREAL(PL_curstack));
    I32  old_base  = PL_curstackinfo->si_stack_nonrc_base;

    if (was_real && !old_base) {
        PL_runops(aTHX); /* call the real loop */
        return 0;
    }

    if (was_real) {
        cut = old_base;
        assert(PL_stack_base + cut <= PL_stack_sp + 1);
        PL_curstackinfo->si_stack_nonrc_base = 0;
    }
    else {
        assert(!old_base);
        assert(!AvREIFY(PL_curstack));
        AvREAL_on(PL_curstack);
        /* skip the PL_sv_undef guard at PL_stack_base[0] but still
         * signal adjusting may be needed on return by setting to a
         * non-zero value - even if stack is empty */
        cut = 1;
    }

    if (cut) {
        SV **svp = PL_stack_base + cut;
        while (svp <= PL_stack_sp) {
            SvREFCNT_inc_simple_void(*svp);
            svp++;
        }
    }

    AV * old_curstack = PL_curstack;

    /* run the real loop while catching exceptions */
    dJMPENV;
    int ret;
    JMPENV_PUSH(ret);
    switch (ret) {
    case 0: /* normal return from JMPENV_PUSH */
        cur_env.je_mustcatch = cur_env.je_prev->je_mustcatch;
        PL_runops(aTHX); /* call the real loop */

      revert:
        /* revert stack back its non-ref-counted state */
        assert(AvREAL(PL_curstack));

        if (cut) {
            /* undo the stack reification that took place at the beginning of
             * this function */
            if (UNLIKELY(!was_real))
                AvREAL_off(PL_curstack);

            SSize_t n = PL_stack_sp - (PL_stack_base + cut) + 1;
            if (n > 0) {
                /* we need to decrement the refcount of every SV from cut
                 * upwards; but this may prematurely free them, so
                 * mortalise them instead */
                EXTEND_MORTAL(n);
                for (SSize_t i = 0; i < n; i ++) {
                    SV* sv = PL_stack_base[cut + i];
                    if (sv)
                        PL_tmps_stack[++PL_tmps_ix] = sv;
                }
            }

            I32 sp1 = PL_stack_sp - PL_stack_base + 1;
            PL_curstackinfo->si_stack_nonrc_base =
                                old_base > sp1 ? sp1 : old_base;
        }
        break;

    case 3: /* exception trapped by eval - stack only partially unwound */

        /* if the exception has already unwound to before the current
         * stack, no need to fix it up */
        if (old_curstack == PL_curstack)
            goto revert;
        break;

    default:
        break;
    }

    JMPENV_POP;

    if (ret) {
        JMPENV_JUMP(ret); /* re-throw the exception */
        NOT_REACHED; /* NOTREACHED */
    }

    return 0;
}

#endif

/*
 * ex: set ts=8 sts=4 sw=4 et:
 */
