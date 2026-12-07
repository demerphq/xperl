/*    xperl_fork.c
 *
 *    Copyright (C) 2026 by Larry Wall and others
 *
 *    You may distribute under the terms of either the GNU General Public
 *    License or the Artistic License, as specified in the README file.
 *
 * Fork hooks, included by pp_sys.c. It is named .c so that the porting
 * checks of C sources scan it; it is not compiled on its own.
 *
 * Hooks run around every Perl fork: prepare in the parent before it,
 * parent in the parent after it, and child in the child after it. They
 * come from registrations of two kinds. A package that defines any of
 * FORK_PREPARE, FORK_PARENT and FORK_CHILD is one registration, found
 * through the sub name index (sub_index_stashes() in gv.c), and each
 * XPerl::Fork::at_fork() call is another. Both kinds are ordered together
 * by when they were made: a package when it first created a glob with an
 * indexed name, an at_fork registration when at_fork() was called.
 * Prepare hooks run in reverse registration order and the others in
 * registration order, as with pthread_atfork().
 *
 * Each fork attempt works from one snapshot of the registrations, taken
 * by fork_prepare_hooks(). A snapshot entry pairs a registration's hooks,
 * so that when a fork is abandoned, the parent hooks that run are those of
 * the registrations that finished preparing.
 *
 * PL_fork_hooks holds the at_fork registrations. Each entry is a
 * reference to an AV with one slot per hook kind. The guard returned by
 * at_fork() is a blessed scalar holding a second reference to that AV,
 * and its DESTROY removes the entry.
 */

#include "XSUB.h"

/* Hook kinds, which are also the slots of an at_fork entry. */
enum {
    FORK_HOOK_PREPARE,
    FORK_HOOK_PARENT,
    FORK_HOOK_CHILD,
    FORK_HOOK_EXIT,
    FORK_HOOK_KINDS
};

static const struct {
    const char *name;
    STRLEN len;
    U32 index_id;
} S_fork_hook_kinds[FORK_HOOK_KINDS] = {
    { STR_WITH_LEN("prepare"), PERL_SUB_INDEX_FORK_PREPARE },
    { STR_WITH_LEN("parent"),  PERL_SUB_INDEX_FORK_PARENT },
    { STR_WITH_LEN("child"),   PERL_SUB_INDEX_FORK_CHILD },
    { STR_WITH_LEN("exit"),    PERL_SUB_INDEX_FORK_EXIT },
};

/* A snapshot is a mortal AV of entries, one per registration in
 * registration order. Each entry is an AV holding the registration's key,
 * its package or its at_fork slots AV, then a slot per hook kind with the
 * CV or NULL. The snapshot holds references to all of them, so a guard
 * dropped during the attempt leaves its hooks callable until it ends. */
#define FORK_ENTRY_KEY      0
#define FORK_ENTRY_HOOK(k)  ((k) + 1)
#define FORK_ENTRY_SLOTS    (FORK_HOOK_KINDS + 1)

/* An at_fork slots AV holds a reference per hook kind, then the
 * registration sequence number. */
#define FORK_SLOT_SEQ       FORK_HOOK_KINDS

static AV *
S_fork_entry(pTHX_ AV *snap, SSize_t i)
{
    return MUTABLE_AV(AvARRAY(snap)[i]);
}

static CV *
S_fork_entry_hook(pTHX_ AV *entry, int kind)
{
    SV * const sv = AvARRAY(entry)[FORK_ENTRY_HOOK(kind)];

    return sv && SvTYPE(sv) == SVt_PVCV ? MUTABLE_CV(sv) : NULL;
}

/* The hook of this kind that the package stash defines, or NULL. A sub
 * installed in several packages, imported or anonymous, is a hook of each
 * of them; the phases call it once (see S_fork_cv_seen). */
static CV *
S_fork_package_hook(pTHX_ HV *stash, int kind)
{
    return sub_index_cv(stash, S_fork_hook_kinds[kind].index_id);
}

/* Each unique hook sub runs at most once per phase, whichever
 * registrations hold it. The snapshot keeps every registration's own
 * hooks, so that each still pairs its prepare and parent hooks; the
 * merge happens as a phase runs, over the registrations eligible for it,
 * and a sub runs at its first position in the order the phase runs in.
 * A set is a mortal HV keyed by CV address. The snapshot holds the CVs,
 * so an address cannot be reused while a set is in use. */
static HV *
S_fork_cv_set(pTHX)
{
    return MUTABLE_HV(sv_2mortal(MUTABLE_SV(newHV())));
}

static bool
S_fork_cv_seen(pTHX_ HV *set, CV *cv)
{
    return cBOOL(hv_exists(set, (const char *)&cv, sizeof(cv)));
}

static void
S_fork_cv_add(pTHX_ HV *set, CV *cv)
{
    (void)hv_store(set, (const char *)&cv, sizeof(cv), &PL_sv_yes, 0);
}

static void
S_fork_snap_add(pTHX_ AV *snap, SV *key, CV **cvs)
{
    AV * const entry = newAV();
    bool any = FALSE;
    int kind;

    av_extend(entry, FORK_ENTRY_SLOTS - 1);
    av_store(entry, FORK_ENTRY_KEY, SvREFCNT_inc_simple_NN(key));
    for (kind = 0; kind < FORK_HOOK_KINDS; kind++) {
        if (!cvs[kind])
            continue;
        av_store(entry, FORK_ENTRY_HOOK(kind),
                 SvREFCNT_inc_simple_NN(MUTABLE_SV(cvs[kind])));
        any = TRUE;
    }
    if (any)
        av_push_simple(snap, MUTABLE_SV(entry));
    else
        SvREFCNT_dec_NN(entry);
}

/* Drop the at_fork registrations whose guards have been destroyed. A
 * guard's DESTROY only empties the registration's slots AV, so that
 * dropping many guards costs time in proportion to their number; the
 * entries are removed here, in one pass. */
static void
S_fork_compact_registrations(pTHX)
{
    SV ** const svp = AvARRAY(PL_fork_hooks);
    const SSize_t top = AvFILLp(PL_fork_hooks);
    SSize_t i, kept = 0;

    for (i = 0; i <= top; i++) {
        SV * const entry = svp[i];

        if (entry && SvROK(entry) && AvFILLp(MUTABLE_AV(SvRV(entry))) >= 0)
            svp[kept++] = entry;
        else
            SvREFCNT_dec(entry);
    }
    for (i = kept; i <= top; i++)
        svp[i] = NULL;
    AvFILLp(PL_fork_hooks) = kept - 1;
}

/* Take a snapshot of the registrations, in registration order. Packages
 * and at_fork registrations draw their sequence numbers from one counter,
 * PL_registration_seq, so the two lists, each already in order, are
 * merged by sequence number. */
static AV *
S_fork_snapshot(pTHX)
{
    AV * const snap = MUTABLE_AV(sv_2mortal(MUTABLE_SV(newAV())));
    AV * const seqs = MUTABLE_AV(sv_2mortal(MUTABLE_SV(newAV())));
    AV * const stashes = sub_index_stashes(seqs);
    const SSize_t npkg = av_top_index(stashes) + 1;
    SSize_t nreg = 0;
    SSize_t p = 0, r = 0;
    CV *cvs[FORK_HOOK_KINDS];
    int kind;

    if (PL_fork_hooks) {
        S_fork_compact_registrations(aTHX);
        nreg = av_top_index(PL_fork_hooks) + 1;
    }

    while (p < npkg || r < nreg) {
        AV * const slots = r < nreg
            ? MUTABLE_AV(SvRV(AvARRAY(PL_fork_hooks)[r]))
            : NULL;
        const UV pseq = p < npkg ? SvUV(AvARRAY(seqs)[p]) : UV_MAX;
        const UV rseq = slots ? SvUV(AvARRAY(slots)[FORK_SLOT_SEQ]) : UV_MAX;

        if (p < npkg && pseq < rseq) {
            HV * const stash = MUTABLE_HV(AvARRAY(stashes)[p++]);

            for (kind = 0; kind < FORK_HOOK_KINDS; kind++)
                cvs[kind] = S_fork_package_hook(aTHX_ stash, kind);
            S_fork_snap_add(aTHX_ snap, MUTABLE_SV(stash), cvs);
            continue;
        }

        for (kind = 0; kind < FORK_HOOK_KINDS; kind++) {
            SV ** const slot = av_fetch(slots, kind, FALSE);

            cvs[kind] = slot && SvROK(*slot) ? MUTABLE_CV(SvRV(*slot)) : NULL;
        }
        S_fork_snap_add(aTHX_ snap, MUTABLE_SV(slots), cvs);
        r++;
    }
    return snap;
}

/* The catalog selector value naming a hook kind. */
static U16
S_fork_hook_selector(int kind)
{
    switch (kind) {
    case FORK_HOOK_PREPARE: return PERL_DIAG_SEL_FORK_HOOK_KIND_PREPARE;
    case FORK_HOOK_PARENT:  return PERL_DIAG_SEL_FORK_HOOK_KIND_PARENT;
    case FORK_HOOK_CHILD:   return PERL_DIAG_SEL_FORK_HOOK_KIND_CHILD;
    default:                return PERL_DIAG_SEL_FORK_HOOK_KIND_EXIT;
    }
}

/* The package that a hook sub belongs to: the stash of its glob, or of
 * its name for a sub without one. NULL if it has none. */
static HV *
S_fork_cv_home(pTHX_ CV *cv)
{
    GV * const gv = CvHasNAME_HEK(cv) ? NULL : CvGV(cv);

    if (gv)
        return GvSTASH(gv);
    return CvSTASH(cv);
}

/* Warn about a hook sub that is the same kind of hook of several
 * packages while its own package does not hold it, as when one
 * anonymous sub is installed as FORK_CHILD in two packages. It runs
 * once per fork, which its installer may not expect. A library hook
 * imported into its callers is held by its own package too and is not
 * reported, nor are at_fork registrations, where sharing a sub is
 * normal. Each sub is reported once per interpreter. */
static void
S_fork_warn_shared_hooks(pTHX_ AV *snap)
{
    SSize_t i;
    int kind;

    if (!ckWARN(WARN_MISC))
        return;

    for (kind = 0; kind < FORK_HOOK_KINDS; kind++) {
        HV * const first = MUTABLE_HV(sv_2mortal(MUTABLE_SV(newHV())));

        for (i = 0; i <= av_top_index(snap); i++) {
            AV * const entry = S_fork_entry(aTHX_ snap, i);
            SV * const key = AvARRAY(entry)[FORK_ENTRY_KEY];
            CV * const cv = S_fork_entry_hook(aTHX_ entry, kind);
            SV **seen;
            HV *home;

            /* Package registrations only: an at_fork key is its slots AV. */
            if (!cv || SvTYPE(key) != SVt_PVHV)
                continue;
            if (PL_fork_hook_warned
                && hv_exists(PL_fork_hook_warned, (const char *)&cv,
                             sizeof(cv)))
                continue;

            seen = hv_fetch(first, (const char *)&cv, sizeof(cv), 0);
            if (!seen) {
                (void)hv_store(first, (const char *)&cv, sizeof(cv),
                               SvREFCNT_inc_simple_NN(key), 0);
                continue;
            }

            home = S_fork_cv_home(aTHX_ cv);
            if (home && HvHasENAME(home)
                && sub_index_cv(home, S_fork_hook_kinds[kind].index_id) == cv)
                continue;

            if (!PL_fork_hook_warned)
                PL_fork_hook_warned = newHV();
            (void)hv_store(PL_fork_hook_warned, (const char *)&cv, sizeof(cv),
                           &PL_sv_yes, 0);
            PERL_WARN_WARNING_SYSTEM_PROCESS_FORK_HOOK_SHARED_BY_PACKAGES(
                S_fork_hook_selector(kind), cv_name(cv, NULL, 0),
                sv_2mortal(newSVhek(HvENAME_HEK(MUTABLE_HV(*seen)))),
                sv_2mortal(newSVhek(HvENAME_HEK(MUTABLE_HV(key)))));
        }
    }
}

/* Reject a hooked fork from inside fork hooks: a prepare hook may hold
 * locks that a nested fork's hooks would need, and the nested child would
 * inherit a half-finished fork. */
static void
S_fork_check_nesting(pTHX)
{
    if (PL_fork_hook_phase)
        PERL_THROW_ERROR_FORK_NESTED_IN_HOOK(
            newSVpvn_flags(S_fork_hook_kinds[PL_fork_hook_phase - 1].name,
                           S_fork_hook_kinds[PL_fork_hook_phase - 1].len,
                           SVs_TEMP));
}

/* Call one hook with an optional argument, contained by
 * call_sv_contained(): loop control and goto cannot leave the hook.
 *
 * The hook runs inside an eval with $@ localized, and the exception it
 * threw is returned as a mortal, or NULL if it returned normally; $@ is
 * left as it was. errno, $? and ${^CHILD_ERROR_NATIVE} are preserved,
 * so they still describe what the code around the fork did. So is the
 * execution context's signal hold.
 * cflags go to call_sv_contained(). */
static SV *
S_fork_call_args(pTHX_ CV *cv, SV **args, SSize_t nargs, U32 cflags)
{
    SV *failure = NULL;
    dSAVE_ERRNO;

    ENTER;
    SAVETMPS;
    save_scalar(PL_errgv);
    /* A hook that runs system or waits must not change $? or
     * ${^CHILD_ERROR_NATIVE} for the code around the fork. */
    SAVEI32(PL_statusvalue);
    SAVEI32(PL_statusvalue_posix);
#ifdef VMS
    save_I32((I32 *)&PL_statusvalue_vms);
#endif
    /* $XPerl::Task::SIGNAL_HOLD assigned without local must not outlast
     * the hook. */
    SAVEI32(PL_sig_hold);

    (void)call_sv_contained(MUTABLE_SV(cv), G_VOID | G_DISCARD | G_EVAL,
                            args, nargs, cflags);
    /* An exception object counts even if its boolean overload is false. */
    if (SvROK(ERRSV) || SvTRUE(ERRSV))
        failure = newSVsv(SvROK(PERL_ERROR_OBJ) ? PERL_ERROR_OBJ : ERRSV);

    FREETMPS;
    LEAVE;
    RESTORE_ERRNO;

    return failure ? sv_2mortal(failure) : NULL;
}

static SV *
S_fork_call_hook(pTHX_ CV *cv, SV *arg, U32 cflags)
{
    SV *args[1];

    args[0] = arg;
    return S_fork_call_args(aTHX_ cv, args, arg ? 1 : 0,
                            cflags | PERL_CALL_CONTAINED_KIND(PERL_CONTAINED_FORK_HOOK));
}

/* Append a failed hook's exception to the exception in slot, wrapped in a
 * diagnostic that names the hook: the failure's diagnostics become the
 * contents of the new one. With no failure, only that diagnostic is
 * appended. */
static void
S_fork_wrap_failure(pTHX_ SV **slot, SV *failure, int kind, CV *cv, IV pid)
{
    const SSize_t first = *slot
        ? Perl_diag_exception_message_count(aTHX_ slot) : 0;
    SV * const hook = cv_name(cv, NULL, 0);

    if (failure)
        Perl_diag_append_exception(aTHX_ slot, failure);
    switch (kind) {
    case FORK_HOOK_PARENT:
        PERL_APPEND_ERROR_FORK_PARENT_HOOK_FAILED(slot, hook, pid);
        break;
    case FORK_HOOK_CHILD:
    default:
        PERL_APPEND_ERROR_FORK_CHILD_HOOK_FAILED(slot, hook);
        break;
    }
    Perl_diag_adopt_since(aTHX_ slot, first);
}

/* Emit one hook-failure warning. Called through call_sv_contained() with
 * G_EVAL, so a __WARN__ handler that dies, or a fatal warning, cannot
 * unwind past the fork that has already happened. The arguments are the
 * kind of warning, the hook's name, the PID, the failure and a flag. The
 * failure is rendered here, inside the protection, since a string
 * overload on it runs Perl code; the flag is set once it has been, so the
 * caller can tell a render that threw from a warning that did. When the
 * flag is already set, the failure is text to use as it is. */
XS(XS_XPerl_Fork_warn_hook_failure);
XS(XS_XPerl_Fork_warn_hook_failure)
{
    dXSARGS;
    SV *text;

    PERL_UNUSED_VAR(items);
    if (SvTRUE(ST(4)))
        text = ST(3);
    else {
        text = sv_2mortal(newSVpvf("%" SVf, SVfARG(ST(3))));
        while (SvCUR(text) && SvPVX(text)[SvCUR(text) - 1] == '\n')
            SvCUR_set(text, SvCUR(text) - 1);
        sv_setsv(ST(4), &PL_sv_yes);
    }

    if (SvTRUE(ST(0)))
        PERL_WARN_WARNING_SYSTEM_PROCESS_FORK_PARENT_HOOK_FAILED(
            ST(1), SvIV(ST(2)), text);
    else
        PERL_WARN_WARNING_SYSTEM_PROCESS_FORK_PARENT_HOOK_FAILED_UNWINDING(
            ST(1), text);
    XSRETURN_EMPTY;
}

/* The failure as text that runs no Perl code: for a reference, its class,
 * type and address, as overload::StrVal() gives them. Used when the
 * failure's own rendering threw. */
static SV *
S_fork_plain_text(pTHX_ SV *failure)
{
    SV *rv;

    if (!SvROK(failure))
        return sv_2mortal(newSVpvs("?"));
    rv = SvRV(failure);
    if (SvOBJECT(rv) && HvHasNAME(SvSTASH(rv)))
        return sv_2mortal(newSVpvf("%" HEKf "=%s(0x%" UVxf ")",
                                   HEKfARG(HvNAME_HEK(SvSTASH(rv))),
                                   sv_reftype(rv, 0), PTR2UV(rv)));
    return sv_2mortal(newSVpvf("%s(0x%" UVxf ")", sv_reftype(rv, 0),
                               PTR2UV(rv)));
}

/* Warn about a failed parent hook without letting the rendering or the
 * warning unwind. This runs before the failure is wrapped, since wrapping
 * adds to the same object. If rendering the failure throws, the warning
 * is issued with S_fork_plain_text() instead. Returns what was thrown, as
 * a mortal, or NULL. */
static SV *
S_fork_warn_hook_failure(pTHX_ bool forked, CV *hook, Pid_t pid, SV *failure)
{
    CV * const warner = MUTABLE_CV(sv_2mortal(MUTABLE_SV(
        newXS_flags(NULL, XS_XPerl_Fork_warn_hook_failure, __FILE__, NULL, 0))));
    SV * const rendered = sv_newmortal();
    SV *thrown;
    SV *args[5];

    args[0] = forked ? &PL_sv_yes : &PL_sv_no;
    args[1] = cv_name(hook, NULL, 0);
    args[2] = sv_2mortal(newSViv((IV)pid));
    args[3] = failure;
    args[4] = rendered;
    thrown = S_fork_call_args(aTHX_ warner, args, 5, 0);
    if (thrown && !SvTRUE(rendered)) {
        SV *again;

        args[3] = S_fork_plain_text(aTHX_ failure);
        sv_setsv(rendered, &PL_sv_yes);
        again = S_fork_call_args(aTHX_ warner, args, 5, 0);
        if (again)
            Perl_diag_append_exception(aTHX_ &thrown, again);
    }
    return thrown;
}

/* Run the parent hooks of the snapshot entries, in registration order,
 * which is the inverse of the order prepare ran in, each unique sub once.
 * When the fork was abandoned, only the registrations whose prepare hook
 * ran to completion take part: those whose prepare sub is in prepared,
 * or, if prepared is NULL, every one with a prepare hook. A registration
 * without a prepare hook has nothing to undo. Every hook runs even if
 * some die. When forked, each receives the PID
 * and the failures are returned together as one mortal exception for the
 * child's record; otherwise each receives undef and nothing is returned.
 * Each failure, and anything its warning throws, is reported once all
 * the hooks have run. errno is preserved. */
static SV *
S_fork_run_parent_hooks(pTHX_ AV *snap, Pid_t pid, bool forked, HV *prepared)
{
    SV * const arg = forked ? sv_2mortal(newSViv((IV)pid)) : &PL_sv_undef;
    AV * const failed = MUTABLE_AV(sv_2mortal(MUTABLE_SV(newAV())));
    HV * const called = S_fork_cv_set(aTHX);
    SV *exception = NULL;
    SSize_t i;
    dSAVE_ERRNO;

    ENTER;
    SAVEI32(PL_fork_hook_phase);
    PL_fork_hook_phase = FORK_HOOK_PARENT + 1;

    for (i = 0; i <= av_top_index(snap); i++) {
        AV * const entry = S_fork_entry(aTHX_ snap, i);
        CV * const cv = S_fork_entry_hook(aTHX_ entry, FORK_HOOK_PARENT);
        SV *failure;

        if (!cv || S_fork_cv_seen(aTHX_ called, cv))
            continue;

        /* When the fork is abandoned, a parent hook runs only to undo what
         * its own registration's prepare hook did. */
        if (!forked) {
            CV * const prep = S_fork_entry_hook(aTHX_ entry, FORK_HOOK_PREPARE);

            if (!prep || (prepared && !S_fork_cv_seen(aTHX_ prepared, prep)))
                continue;
        }
        S_fork_cv_add(aTHX_ called, cv);
        failure = S_fork_call_hook(aTHX_ cv, arg, 0);
        if (!failure)
            continue;
        av_push_simple(failed, SvREFCNT_inc_simple_NN(MUTABLE_SV(cv)));
        av_push_simple(failed, SvREFCNT_inc_simple_NN(failure));
    }
    LEAVE;

    /* Warn only once every hook has run, so that the warnings see the
     * failures as the hooks left them. */
    for (i = 0; i < av_top_index(failed); i += 2) {
        CV * const cv = MUTABLE_CV(AvARRAY(failed)[i]);
        SV * const failure = AvARRAY(failed)[i + 1];
        SV * const thrown = S_fork_warn_hook_failure(aTHX_ forked, cv, pid,
                                                     failure);

        if (!forked)
            continue;
        S_fork_wrap_failure(aTHX_ &exception, failure, FORK_HOOK_PARENT, cv,
                            (IV)pid);
        if (thrown)
            Perl_diag_append_exception(aTHX_ &exception, thrown);
    }

    RESTORE_ERRNO;

    /* The exception is the first failure, which is already mortal, with
     * the later ones appended to it. */
    return exception;
}

/* Whether a child hook's failure is a reference that the hook-failure
 * diagnostic would not show: a reference thrown as is, or an exception
 * that holds one. */
static bool
S_fork_failure_holds_reference(pTHX_ SV *failure)
{
    SV **contents;
    SSize_t i;

    if (!SvROK(failure))
        return FALSE;
    if (!sv_is_xperl_exception(failure)
        || SvTYPE(SvRV(failure)) != SVt_PVHV)
        return TRUE;
    contents = hv_fetchs(MUTABLE_HV(SvRV(failure)), "contents", FALSE);
    if (!contents || !SvROK(*contents)
        || SvTYPE(SvRV(*contents)) != SVt_PVAV)
        return TRUE;
    for (i = 0; i <= av_top_index(MUTABLE_AV(SvRV(*contents))); i++) {
        SV ** const message = av_fetch(MUTABLE_AV(SvRV(*contents)), i, FALSE);
        SV **code;

        if (!message || !SvROK(*message)
            || SvTYPE(SvRV(*message)) != SVt_PVHV)
            continue;
        code = hv_fetchs(MUTABLE_HV(SvRV(*message)), "code", FALSE);
        if (code && SvPOK(*code)
            && strEQ(SvPVX(*code), "ERROR_USER_REFERENCE"))
            return TRUE;
    }
    return FALSE;
}

/* Render a failure as text into the second argument. Called through
 * call_sv_contained() with G_EVAL. */
XS(XS_XPerl_Fork_render_failure);
XS(XS_XPerl_Fork_render_failure)
{
    dXSARGS;
    SV *text;

    PERL_UNUSED_VAR(items);
    text = sv_2mortal(newSVpvf("%" SVf, SVfARG(ST(0))));
    if (!SvCUR(text) || SvPVX(text)[SvCUR(text) - 1] != '\n')
        sv_catpvs(text, "\n");
    sv_setsv(ST(1), text);
    XSRETURN_EMPTY;
}

/* Render a child hook's failure as text, so that the report shows a
 * thrown object as the parent's warning does; the hook-failure
 * diagnostic alone does not. The render can run Perl code, a string
 * overload, so it runs contained, under an exit trap that writes fallback
 * and ends the child with the hook-failure status. Returns the text as a
 * mortal, or NULL if the failure needs no rendering or rendering died. */
static SV *
S_fork_render_child_failure(pTHX_ SV *failure, SV *fallback)
{
    CV *renderer;
    perl_exit_trap trap;
    SV * const text = sv_newmortal();
    SV *args[2];
    SV *thrown;

    if (!S_fork_failure_holds_reference(aTHX_ failure))
        return NULL;
    renderer = MUTABLE_CV(sv_2mortal(MUTABLE_SV(
        newXS_flags(NULL, XS_XPerl_Fork_render_failure, __FILE__, NULL, 0))));

    ENTER;
    trap.code = PERL_FORK_EXIT_CHILD_HOOK_FAILED;
    trap.pending = SvPV_const(fallback, trap.pending_len);
    trap.flush_all = FALSE;
    SAVEVPTR(PL_exit_trap);
    PL_exit_trap = &trap;
    args[0] = failure;
    args[1] = text;
    thrown = S_fork_call_args(aTHX_ renderer, args, 2, 0);
    LEAVE;

    return !thrown && SvOK(text) ? text : NULL;
}

/* Safe signals are held from the first prepare hook to the last parent
 * hook, and in the child until its child hooks are done, so a handler
 * that forks or dies does not run inside a hook. The handlers run once
 * the hold ends, right after the fork. The hold is its own
 * interpreter-wide count, not PL_sig_hold, which belongs to an execution
 * context: a generator a hook runs starts with its own, and Perl code can
 * set it through $XPerl::Task::SIGNAL_HOLD. */
static void
S_fork_release_signals(pTHX)
{
    if (PL_fork_bracket)
        PL_fork_bracket--;
}

/* S_fork_release_signals() as a destructor, so that a release is tied to
 * a scope and no unwind can skip it. */
static void
S_fork_release_signals_x(pTHX_ void *unused)
{
    PERL_UNUSED_ARG(unused);
    S_fork_release_signals(aTHX);
}

/* Abandon a fork after a prepare hook or the flush failed: run the parent
 * hooks of the registrations whose prepare sub is in prepared, release
 * the signals, and throw failure again. It is rethrown as it is, without
 * being delivered a second time: $SIG{__DIE__} and the exception hooks
 * saw it when it was first thrown. */
PERL_STATIC_NO_RET void
S_fork_abandon(pTHX_ AV *snap, HV *prepared, SV *failure)
{
    ENTER;
    SAVEDESTRUCTOR_X(S_fork_release_signals_x, NULL);
    (void)S_fork_run_parent_hooks(aTHX_ snap, 0, FALSE, prepared);
    LEAVE;

    die_unwind(failure);
}

/* fork_prepare_hooks(), fork_parent_hooks() and fork_child_hooks() are
 * documented in pp_sys.c, beside the include of this file. */

AV *
Perl_fork_prepare_hooks(pTHX)
{
    PERL_ARGS_ASSERT_FORK_PREPARE_HOOKS;

    AV *snap;
    HV *prepared;
    SSize_t i;
    SV *failure;

    S_fork_check_nesting(aTHX);
    snap = S_fork_snapshot(aTHX);
    prepared = S_fork_cv_set(aTHX);
    S_fork_warn_shared_hooks(aTHX_ snap);
    PL_fork_bracket++;

    ENTER;
    SAVEI32(PL_fork_hook_phase);
    PL_fork_hook_phase = FORK_HOOK_PREPARE + 1;

    for (i = av_top_index(snap); i >= 0; i--) {
        CV * const cv = S_fork_entry_hook(aTHX_ S_fork_entry(aTHX_ snap, i),
                                          FORK_HOOK_PREPARE);

        /* A sub shared with a registration later in the order has run
         * already, and that run counts for this registration too. */
        if (!cv || S_fork_cv_seen(aTHX_ prepared, cv))
            continue;
        failure = S_fork_call_hook(aTHX_ cv, NULL, 0);
        if (!failure) {
            S_fork_cv_add(aTHX_ prepared, cv);
            continue;
        }

        /* Abandon the fork. The registrations whose prepare sub completed
         * are unwound. Every registration holding the sub that died owns
         * whatever it did before it died, and those whose sub has not run
         * yet have nothing to undo. */
        LEAVE;
        S_fork_abandon(aTHX_ snap, prepared, failure);
    }

    /* Output the hooks buffered must not be copied into the child, where
     * both processes would write it. Its flush may run Perl code in a
     * layer such as :via, so it is contained like a hook, and a failure
     * abandons the fork. */
    failure = flush_all_contained();
    LEAVE;
    if (failure)
        S_fork_abandon(aTHX_ snap, prepared, failure);
    return snap;
}

SV *
Perl_fork_parent_hooks(pTHX_ AV *hooks, Pid_t pid, bool forked)
{
    SV *exception;

    PERL_ARGS_ASSERT_FORK_PARENT_HOOKS;

    ENTER;
    SAVEDESTRUCTOR_X(S_fork_release_signals_x, NULL);
    exception = S_fork_run_parent_hooks(aTHX_ hooks, pid, forked, NULL);
    LEAVE;
    return exception;
}

void
Perl_fork_child_hooks(pTHX_ AV *hooks)
{
    PERL_ARGS_ASSERT_FORK_CHILD_HOOKS;

    AV *snap = hooks;
    HV *called;
    SSize_t i;

    if (!snap)
        snap = S_fork_snapshot(aTHX);
    called = S_fork_cv_set(aTHX);

    ENTER;
    SAVEI32(PL_fork_hook_phase);
    PL_fork_hook_phase = FORK_HOOK_CHILD + 1;

    for (i = 0; i <= av_top_index(snap); i++) {
        CV * const cv = S_fork_entry_hook(aTHX_ S_fork_entry(aTHX_ snap, i),
                                          FORK_HOOK_CHILD);
        SV *failure;

        if (!cv || S_fork_cv_seen(aTHX_ called, cv))
            continue;
        S_fork_cv_add(aTHX_ called, cv);

        /* An exit in the hook ends the child at once with _exit(), before
         * it unwinds the parent's scopes or runs its END blocks. */
        failure = S_fork_call_hook(aTHX_ cv, NULL,
                                   PERL_CALL_CONTAINED_EXIT_NOW);
        if (failure) {
            SV *exception = NULL;
            SV *fallback = NULL;
            SV *text;

            /* What is reported if rendering the failure dies or exits:
             * the diagnostic naming the hook, which runs no Perl code. */
            S_fork_wrap_failure(aTHX_ &fallback, NULL, FORK_HOOK_CHILD,
                                cv, 0);
            fallback = sv_2mortal(newSVpvf("%" SVf, SVfARG(fallback)));
            text = S_fork_render_child_failure(aTHX_ failure, fallback);
            S_fork_wrap_failure(aTHX_ &exception, text ? text : failure,
                                FORK_HOOK_CHILD, cv, 0);
            die_and_exit_fallback(exception,
                                  PERL_FORK_EXIT_CHILD_HOOK_FAILED,
                                  PERL_DIE_AND_EXIT_SEEN, fallback);
        }
    }
    LEAVE;
    S_fork_release_signals(aTHX);
}

/* XPerl::Fork::at_fork(prepare => ..., parent => ..., child => ...,
 * exit => ...): register hooks, returning a guard that deregisters them.
 * In void context nothing could hold the guard, so the hooks stay for the
 * life of the interpreter. */
XS(XS_XPerl_Fork_at_fork);
XS(XS_XPerl_Fork_at_fork)
{
    dXSARGS;
    AV *slots;
    I32 i;

    if (items % 2)
        PERL_THROW_ERROR_FORK_HOOK_ARGUMENTS_ODD();

    slots = MUTABLE_AV(sv_2mortal(MUTABLE_SV(newAV())));
    av_fill(slots, FORK_SLOT_SEQ);

    for (i = 0; i < items; i += 2) {
        SV * const key = ST(i);
        SV * const value = ST(i + 1);
        STRLEN len;
        const char * const name = SvPV_const(key, len);
        int kind;

        for (kind = 0; kind < FORK_HOOK_KINDS; kind++)
            if (len == S_fork_hook_kinds[kind].len
                && memEQ(name, S_fork_hook_kinds[kind].name, len))
                break;
        if (kind == FORK_HOOK_KINDS)
            PERL_THROW_ERROR_FORK_HOOK_KIND_UNKNOWN(key);

        if (!SvOK(value))
            continue;
        if (!SvROK(value) || SvTYPE(SvRV(value)) != SVt_PVCV)
            PERL_THROW_ERROR_FORK_HOOK_NOT_CODE(key);
        av_store(slots, kind, newRV_inc(SvRV(value)));
    }

    av_store(slots, FORK_SLOT_SEQ, newSVuv(++PL_registration_seq));
    if (!PL_fork_hooks)
        PL_fork_hooks = newAV();
    av_push(PL_fork_hooks, newRV_inc(MUTABLE_SV(slots)));

    if (GIMME_V == G_VOID)
        XSRETURN_EMPTY;

    {
        SV * const inner = newRV_inc(MUTABLE_SV(slots));
        SV * const guard = sv_2mortal(newRV_noinc(inner));

        sv_bless(guard, gv_stashpvs("XPerl::Fork::Hook", GV_ADD));
        SvREADONLY_on(inner);
        ST(0) = guard;
        XSRETURN(1);
    }
}

/* Dropping the guard removes its registration: emptying its slots AV
 * leaves it with no hooks, and the next snapshot drops the entry. */
XS(XS_XPerl_Fork_Hook_DESTROY);
XS(XS_XPerl_Fork_Hook_DESTROY)
{
    dXSARGS;
    SV *inner;

    if (items != 1)
        croak_xs_usage(cv, "guard");
    if (!SvROK(ST(0)))
        XSRETURN_EMPTY;
    inner = SvRV(ST(0));
    if (SvROK(inner) && SvTYPE(SvRV(inner)) == SVt_PVAV)
        av_clear(MUTABLE_AV(SvRV(inner)));
    XSRETURN_EMPTY;
}

/* XPerl::Fork::fork_for_exec(): fork for a child that will exec, as POSIX
 * _Fork() does. No fork hook runs: the prepare and parent hooks would
 * only get the parent ready for a child that runs Perl code, and the
 * child hooks would make running a command depend on every library's
 * child hook succeeding. Since no hook runs, it is allowed inside hooks.
 * It returns as fork does: the PID in the parent, 0 in the child, undef
 * with $! set if the fork failed.
 *
 * Where fork is emulated by cloning the interpreter into a thread, the
 * child starts at the op after the fork, which an XSUB cannot provide,
 * so it is unavailable there. */
XS(XS_XPerl_Fork_fork_for_exec);
XS(XS_XPerl_Fork_fork_for_exec)
{
    dXSARGS;
#ifdef HAS_FORK
    Pid_t childpid;
#  ifdef HAS_SIGPROCMASK
    sigset_t oldmask, newmask;
#  endif

    if (items)
        croak_xs_usage(cv, "");

    /* Buffered output would otherwise be written by both processes if the
     * child exits instead of execing. */
    PERL_FLUSHALL_FOR_CHILD;

#  ifdef HAS_SIGPROCMASK
    sigfillset(&newmask);
    sigprocmask(SIG_SETMASK, &newmask, &oldmask);
#  endif
    childpid = PerlProc_fork();
    if (childpid == 0) {
        /* Signals the parent had pending are the parent's to handle. */
        int sig;

        PL_sig_pending = 0;
        if (PL_psig_pend)
            for (sig = 1; sig < SIG_SIZE; sig++)
                PL_psig_pend[sig] = 0;
    }
#  ifdef HAS_SIGPROCMASK
    {
        dSAVE_ERRNO;
        sigprocmask(SIG_SETMASK, &oldmask, NULL);
        RESTORE_ERRNO;
    }
#  endif

    if (childpid < 0)
        XSRETURN_UNDEF;
    if (childpid == 0) {
#  ifdef PERL_USES_PL_PIDSTATUS
        hv_clear(PL_pidstatus);
#  endif
        PERL_SRAND_OVERRIDE_NEXT_CHILD();
    }
    else
        PERL_SRAND_OVERRIDE_NEXT_PARENT();
    XSRETURN_IV(childpid);
#else
    PERL_UNUSED_VAR(items);
    PERL_THROW_ERROR_SYSTEM_SYSCALL_FUNCTION_UNAVAILABLE_DIE(
        "XPerl::Fork::fork_for_exec");
#endif
}

/* XPerl::Fork::EXIT_CHILD_HOOK_FAILED(). An XSUB rather than a constant
 * sub, which B::Deparse would emit into every program it deparses. */
XS(XS_XPerl_Fork_EXIT_CHILD_HOOK_FAILED);
XS(XS_XPerl_Fork_EXIT_CHILD_HOOK_FAILED)
{
    dXSARGS;

    if (items)
        croak_xs_usage(cv, "");
    XSRETURN_IV(PERL_FORK_EXIT_CHILD_HOOK_FAILED);
}

/* Register the XPerl::Fork functions. Called from perl_parse(). */
void
Perl_boot_core_fork(pTHX)
{
    PERL_ARGS_ASSERT_BOOT_CORE_FORK;

    static const char file[] = __FILE__;

    newXS_flags("XPerl::Fork::at_fork", XS_XPerl_Fork_at_fork, file, NULL, 0);
    newXS_flags("XPerl::Fork::Hook::DESTROY", XS_XPerl_Fork_Hook_DESTROY,
                file, "$", 0);
    newXS_flags("XPerl::Fork::fork_for_exec", XS_XPerl_Fork_fork_for_exec,
                file, "", 0);
    newXS_flags("XPerl::Fork::EXIT_CHILD_HOOK_FAILED",
                XS_XPerl_Fork_EXIT_CHILD_HOOK_FAILED, file, "", 0);
}

