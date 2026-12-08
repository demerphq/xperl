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

/* Not a hook: a fork_sub body, for S_fork_wrap_failure(). */
#define FORK_SUB_BODY  FORK_HOOK_KINDS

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
    case FORK_HOOK_EXIT:
        PERL_APPEND_ERROR_FORK_EXIT_HOOK_FAILED(slot, hook, pid);
        break;
    case FORK_SUB_BODY:
        PERL_APPEND_ERROR_FORK_SUB_BODY_FAILED(slot, hook);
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
 * flag is already set, the failure is text to use as it is. The kind of
 * warning is one of these: */
enum {
    FORK_WARN_UNWINDING,        /* a parent hook, while a fork was abandoned */
    FORK_WARN_PARENT,           /* a parent hook, after a fork */
    FORK_WARN_EXIT              /* an exit hook */
};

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

    switch (SvIV(ST(0))) {
    case FORK_WARN_PARENT:
        PERL_WARN_WARNING_SYSTEM_PROCESS_FORK_PARENT_HOOK_FAILED(
            ST(1), SvIV(ST(2)), text);
        break;
    case FORK_WARN_EXIT:
        PERL_WARN_WARNING_SYSTEM_PROCESS_FORK_EXIT_HOOK_FAILED(
            ST(1), SvIV(ST(2)), text);
        break;
    default:
        PERL_WARN_WARNING_SYSTEM_PROCESS_FORK_PARENT_HOOK_FAILED_UNWINDING(
            ST(1), text);
        break;
    }
    XSRETURN_EMPTY;
}

/* The failure as text that runs no Perl code: what an XPerl::Exception
 * stores, or for another reference, its class, type and address, as
 * overload::StrVal() gives them. Used when the failure's own rendering
 * threw. */
static SV *
S_fork_plain_text(pTHX_ SV *failure)
{
    SV * const stored = Perl_diag_exception_plain_text(aTHX_ failure);
    SV *rv;

    if (stored)
        return stored;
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

/* Warn about a failed parent or exit hook without letting the rendering
 * or the warning unwind. This runs before the failure is wrapped, since
 * wrapping adds to the same object. If rendering the failure throws, the
 * warning is issued with S_fork_plain_text() instead. kind is one of the
 * FORK_WARN_* values. Returns what was thrown, as a mortal, or NULL. */
static SV *
S_fork_warn_hook_failure(pTHX_ int kind, CV *hook, Pid_t pid, SV *failure)
{
    CV * const warner = MUTABLE_CV(sv_2mortal(MUTABLE_SV(
        newXS_flags(NULL, XS_XPerl_Fork_warn_hook_failure, __FILE__, NULL, 0))));
    SV * const rendered = sv_newmortal();
    SV *thrown;
    SV *args[5];

    args[0] = sv_2mortal(newSViv(kind));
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
        SV * const thrown = S_fork_warn_hook_failure(aTHX_
            forked ? FORK_WARN_PARENT : FORK_WARN_UNWINDING, cv, pid, failure);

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

/* The text reported for a failure in the child if rendering it dies or
 * exits: the diagnostic that names what failed, rendered already, then
 * what the failure stores, if it is an XPerl::Exception, read without
 * running Perl code. */
static SV *
S_fork_child_fallback(pTHX_ SV *named, SV *failure)
{
    SV * const text = sv_2mortal(newSVpvf("%" SVf, SVfARG(named)));
    SV * const stored = Perl_diag_exception_plain_text(aTHX_ failure);

    if (stored) {
        const char *s = SvPV_nolen_const(stored);
        const char *nl;

        while (SvCUR(text) && SvPVX(text)[SvCUR(text) - 1] == '\n')
            SvCUR_set(text, SvCUR(text) - 1);
        while (*s) {
            nl = strchr(s, '\n');
            sv_catpvs(text, "\n  ");
            sv_catpvn(text, s, nl ? (STRLEN)(nl - s) : strlen(s));
            s = nl ? nl + 1 : s + strlen(s);
        }
    }
    if (!SvCUR(text) || SvPVX(text)[SvCUR(text) - 1] != '\n')
        sv_catpvs(text, "\n");
    return text;
}

/* Render a child hook's failure as text, so that the report shows a
 * thrown object as the parent's warning does; the hook-failure
 * diagnostic alone does not. The render can run Perl code, a string
 * overload, so it runs contained, under an exit trap that writes fallback
 * and ends the child with code. Returns the text as a mortal, or NULL if
 * the failure needs no rendering. If rendering dies, the text is what the
 * failure stores, read without running Perl code. Also used for a
 * fork_sub body's failure. */
static SV *
S_fork_render_child_failure(pTHX_ SV *failure, SV *fallback, int code)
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
    trap.code = code;
    trap.pending = SvPV_const(fallback, trap.pending_len);
    trap.flush_all = FALSE;
    SAVEVPTR(PL_exit_trap);
    PL_exit_trap = &trap;
    args[0] = failure;
    args[1] = text;
    thrown = S_fork_call_args(aTHX_ renderer, args, 2, 0);
    LEAVE;

    /* A render that died is replaced by what the failure stores. */
    if (thrown)
        return S_fork_plain_text(aTHX_ failure);
    return SvOK(text) ? text : NULL;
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

            /* What is reported if rendering the failure dies or exits. */
            S_fork_wrap_failure(aTHX_ &fallback, NULL, FORK_HOOK_CHILD,
                                cv, 0);
            fallback = S_fork_child_fallback(aTHX_ fallback, failure);
            text = S_fork_render_child_failure(aTHX_ failure, fallback,
                                    PERL_FORK_EXIT_CHILD_HOOK_FAILED);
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

/* Child records.
 *
 * Each interpreter keeps a table of the children it creates, whichever
 * way it creates them: fork, a piped open with or without a command,
 * system, backticks and fork_for_exec(). A record is published in C
 * straight after the kernel fork, before any Perl code or signal check
 * can run, so a parent hook or a signal handler that reaps the child
 * cannot lose it.
 *
 * Completing a record and delivering it are separate. Completing it means
 * learning how the child ended: a kernel reap, a status handed over with
 * fork_report_exit(), or finding that the status is gone. Every kernel
 * reap goes through wait4pid() or S_fork_child_try_reap(), each of which
 * updates the record in C, with no safe point between the reap and the
 * update. Delivering it means handing the status to a waiter. A wait that
 * reaps the child delivers it at once; reap() completes records without
 * delivering them, and a later wait answers from the record instead of
 * the kernel (S_fork_replay). The table holds a record until it is
 * complete and delivered, or complete with no status to deliver.
 *
 * A pipe handle and system() each keep their own claim on their child's
 * status, apart from the public one: if a wait or a SIGCHLD handler
 * collects the child first, close and system still return the real
 * status. The claim keeps the record in the table until it is released.
 *
 * Children that ran fork hooks, those of fork and of a piped open with no
 * command, get their FORK_EXIT hooks once, whatever completes them. The
 * hooks run at the next hook point outside the fork hook bracket
 * (S_fork_exit_dispatch); a completion queues them. Those still queued at
 * global destruction are dropped.
 *
 * Each record is an XPerl::Fork::Process object: the C struct hangs off
 * ext magic on a blessed scalar, which owns it. The table holds a
 * reference to each scalar, and the same object is handed out every
 * time. A forked child detaches the table it inherits without freeing
 * anything, since that could run destructors that belong to the parent,
 * and moves to a new generation. A record from another generation or
 * interpreter is inert: nothing waits for it, completes it or runs hooks
 * for it.
 */

#if defined(I_POLL) && !defined(WIN32)
#  include <poll.h>
#endif

#if defined(__linux__) && defined(HAS_SYSCALL) && defined(I_SYS_SYSCALL)
#  include <sys/syscall.h>
#  ifdef SYS_pidfd_open
     /* A pidfd ties a record to its process, so a probe cannot mistake
      * another process given the same PID for the child. */
#    define PERL_FORK_PIDFD
#    ifndef P_PIDFD
#      define P_PIDFD 3
#    endif
#  endif
#endif

/* waitid() with WNOWAIT tells a running child, an exited one and one whose
 * status is gone apart, without collecting anything. Configure does not
 * probe for waitid(), but WEXITED and WNOWAIT are its flags: a system that
 * defines them has it. P_PID is an enumerator, not a macro, in glibc. */
#if defined(WNOWAIT) && defined(WEXITED) && defined(WNOHANG) \
 && !defined(WIN32)
#  define PERL_FORK_PROBE
#endif

/* Pidfds are moved to this descriptor or above, if the limit allows, so
 * that they do not change which descriptor numbers the program's own
 * opens get. */
#define FORK_PIDFD_FLOOR  512

/* How many open records each fork probes, in rotation. More are probed
 * while SIGCHLD statuses are discarded, since every exited child is then
 * lost at once. */
#define FORK_PROBE_BATCH          4
#define FORK_PROBE_BATCH_DISCARD  32

/* Record flags. */
#define FORK_CHILD_HOOKED       0x0001  /* ran fork hooks: FORK_EXIT is due */
#define FORK_CHILD_COMPLETE     0x0002  /* reaped, reported or found lost */
#define FORK_CHILD_HAS_STATUS   0x0004  /* complete with a known status */
#define FORK_CHILD_DELIVERED    0x0008  /* the status went to a waiter */
#define FORK_CHILD_CLAIMED      0x0010  /* a pipe handle or system() waits */
#define FORK_CHILD_IN_TABLE     0x0020
#define FORK_CHILD_EXIT_QUEUED  0x0040
#define FORK_CHILD_EXIT_DONE    0x0080
#define FORK_CHILD_DISCARDING   0x0100  /* SIGCHLD statuses were discarded
                                         * when the child was created */

/* Why the status of a complete record is unknown. */
enum {
    FORK_LOST_NONE,
    FORK_LOST_IGNORED,          /* the SIGCHLD disposition discarded it */
    FORK_LOST_FOREIGN,          /* something else reaped the child */
    FORK_LOST_UNKNOWN           /* either; the disposition has changed */
};

static const char * const S_fork_kind_names[] = {
    "fork", "pipe", "command_pipe", "system", "backticks", "fork_for_exec",
    "unknown"
};

static const char * const S_fork_lost_names[] = {
    "", "ignored", "foreign", "unknown"
};

struct perl_fork_child {
    SV *sv;                         /* the object, which owns this */
    struct perl_fork_child *prev;   /* the table, in creation order */
    struct perl_fork_child *next;
    struct perl_fork_child *older;  /* the previous record with this PID */
    struct perl_fork_child *exit_next;  /* the exit hook queue */
    SV *hook_failures;              /* what the parent hooks threw */
    SV *exit_failures;              /* what the exit hooks threw */
    SV *args;                       /* the caller's data, from fork_sub */
    AV *on_exit;                    /* callbacks still to run once the
                                     * child has ended */
    SV *callback;                   /* fork_sub's callback, until a
                                     * wait_for_children() takes it */
#ifdef MULTIPLICITY
    PerlInterpreter *owner;
#endif
    UV generation;
    NV started;
    Pid_t pid;
    Pid_t pgid;                     /* -1 if unknown */
    int status;                     /* the raw wait status, if known */
    int fd;                         /* the pipe's descriptor, or -1 */
    int pidfd;                      /* -1 if none is held */
    int pidfd_errno;                /* why none was taken, or 0 */
    dev_t pidfd_dev;                /* what the pidfd was when taken */
    ino_t pidfd_ino;
    U16 flags;
    U8 kind;                        /* PERL_FORK_KIND_* */
    U8 lost_by;                     /* FORK_LOST_* */
};

struct perl_fork_table {
    struct perl_fork_child *head;   /* in creation order */
    struct perl_fork_child *tail;
    struct perl_fork_child *cursor; /* the next record to probe */
    struct perl_fork_child *exit_head;  /* exit hooks to run, in order */
    struct perl_fork_child *exit_tail;
    HV *by_pid;                     /* PID -> its newest record */
    Size_t count;
    Size_t undelivered;             /* complete with an undelivered status */
    SV *last_waited;                /* the object of the child the last
                                     * kernel wait collected */
    bool dispatching;               /* exit hooks are running */
};

static int S_fork_child_mg_free(pTHX_ SV *sv, MAGIC *mg);
static void S_fork_pidfd_close(pTHX_ struct perl_fork_child *rec);
static SV *S_fork_child_new_sv(pTHX_ struct perl_fork_child *rec);
#ifdef USE_ITHREADS
static int S_fork_child_mg_dup(pTHX_ MAGIC *mg, CLONE_PARAMS *param);
#endif

static const MGVTBL S_fork_child_vtbl = {
    NULL, NULL, NULL, NULL, S_fork_child_mg_free, NULL,
#ifdef USE_ITHREADS
    S_fork_child_mg_dup,
#else
    NULL,
#endif
    NULL
};

/* Whether a record belongs to this interpreter's current generation. */
static bool
S_fork_child_ours(pTHX_ const struct perl_fork_child *rec)
{
#ifdef MULTIPLICITY
    if (rec->owner != aTHX)
        return FALSE;
#endif
    return rec->generation == PL_fork_generation;
}

static int
S_fork_child_mg_free(pTHX_ SV *sv, MAGIC *mg)
{
    struct perl_fork_child * const rec = (struct perl_fork_child *)mg->mg_ptr;

    PERL_UNUSED_ARG(sv);
    if (!rec)
        return 0;
    mg->mg_ptr = NULL;

    /* What an inert record holds belongs to the interpreter or process
     * that made it, so it is left alone. */
    if (S_fork_child_ours(aTHX_ rec)) {
        S_fork_pidfd_close(aTHX_ rec);
    }
    SvREFCNT_dec(rec->hook_failures);
    SvREFCNT_dec(rec->exit_failures);
    SvREFCNT_dec(rec->args);
    SvREFCNT_dec(rec->on_exit);
    SvREFCNT_dec(rec->callback);
    Safefree(rec);
    return 0;
}

#ifdef USE_ITHREADS
/* An object copied into a new interpreter gets an inert copy of its
 * record. */
static int
S_fork_child_mg_dup(pTHX_ MAGIC *mg, CLONE_PARAMS *param)
{
    const struct perl_fork_child * const old =
        (const struct perl_fork_child *)mg->mg_ptr;
    struct perl_fork_child *rec;

    if (!old)
        return 0;
    Newx(rec, 1, struct perl_fork_child);
    StructCopy(old, rec, struct perl_fork_child);
    rec->sv = NULL;
    rec->prev = rec->next = rec->older = rec->exit_next = NULL;
    rec->owner = NULL;
    rec->generation = 0;
    rec->pidfd = -1;
    rec->flags &= ~(FORK_CHILD_IN_TABLE | FORK_CHILD_EXIT_QUEUED
                    | FORK_CHILD_CLAIMED);
    rec->hook_failures = sv_dup_inc(old->hook_failures, param);
    rec->exit_failures = sv_dup_inc(old->exit_failures, param);
    rec->args = sv_dup_inc(old->args, param);
    /* The callbacks belong to the interpreter that will run them. */
    rec->on_exit = NULL;
    rec->callback = NULL;
    mg->mg_ptr = (char *)rec;
    return 0;
}
#endif

/* The record of an object's referent, or NULL. */
static struct perl_fork_child *
S_fork_child_of(pTHX_ SV *sv)
{
    MAGIC *mg;

    if (!sv || SvTYPE(sv) < SVt_PVMG)
        return NULL;
    mg = mg_findext(sv, PERL_MAGIC_ext, &S_fork_child_vtbl);
    return mg ? (struct perl_fork_child *)mg->mg_ptr : NULL;
}

/* Whether a PID names one child rather than a set of them. Windows
 * pseudo-processes have negative PIDs, and Windows has no process
 * groups. */
static bool
S_fork_pid_specific(Pid_t pid)
{
#ifdef WIN32
    return pid != 0 && pid != -1;
#else
    return pid > 0;
#endif
}

/* Whether a wait status says the child has ended, rather than stopped or
 * continued. */
static bool
S_fork_status_terminal(int status)
{
#ifdef WIFSTOPPED
    if (WIFSTOPPED(status))
        return FALSE;
#endif
#ifdef WIFCONTINUED
    if (WIFCONTINUED(status))
        return FALSE;
#endif
    PERL_UNUSED_ARG(status);
    return TRUE;
}

/* Whether the kernel discards child statuses now, as it does under
 * $SIG{CHLD} = 'IGNORE' or with SA_NOCLDWAIT. */
static bool
S_fork_sigchld_discards(pTHX)
{
#if defined(SIGCHLD) && defined(HAS_SIGACTION)
    struct sigaction sa;

    if (sigaction(SIGCHLD, NULL, &sa) == 0) {
        if (sa.sa_handler == SIG_IGN)
            return TRUE;
#  ifdef SA_NOCLDWAIT
        if (sa.sa_flags & SA_NOCLDWAIT)
            return TRUE;
#  endif
    }
#endif
    PERL_UNUSED_CONTEXT;
    return FALSE;
}

/* The process group of a child, or -1 if it cannot be read. */
static Pid_t
S_fork_pgid_of(Pid_t pid)
{
#ifdef HAS_GETPGID
    dSAVE_ERRNO;
    const Pid_t pgid = getpgid(pid);

    RESTORE_ERRNO;
    return pgid >= 0 ? pgid : -1;
#else
    PERL_UNUSED_ARG(pid);
    return -1;
#endif
}

static NV
S_fork_now(pTHX)
{
#ifdef HAS_GETTIMEOFDAY
    struct timeval tv;

    if (PerlProc_gettimeofday(&tv, NULL) == 0)
        return (NV)tv.tv_sec + (NV)tv.tv_usec / 1e6;
#endif
    return (NV)time(NULL);
}

/* Take a pidfd for a child just forked, before anything else can reap it.
 * Returns -1, with the reason in *err, if none could be taken. */
static int
S_fork_pidfd_open(pTHX_ Pid_t pid, int *err)
{
#ifdef PERL_FORK_PIDFD
    int fd = (int)syscall(SYS_pidfd_open, (int)pid, 0);
    int high;

    if (fd < 0) {
        *err = errno;
        return -1;
    }
    *err = 0;
#  ifdef F_DUPFD_CLOEXEC
    high = fcntl(fd, F_DUPFD_CLOEXEC, FORK_PIDFD_FLOOR);
    if (high >= 0) {
        PerlLIO_close(fd);
        fd = high;
    }
#  else
    PERL_UNUSED_VAR(high);
#  endif
    PERL_UNUSED_CONTEXT;
    return fd;
#else
    PERL_UNUSED_CONTEXT;
    PERL_UNUSED_ARG(pid);
    *err = ENOSYS;
    return -1;
#endif
}

/* Whether a record still holds its pidfd. Code that closes descriptors
 * wholesale, as a daemon does on start, can close it behind the record's
 * back, and the number can then be reused for something else, which must
 * not be closed or waited on in its place. The descriptor is checked
 * against what it was when taken; one that has changed is forgotten. */
static bool
S_fork_pidfd_held(pTHX_ struct perl_fork_child *rec)
{
    Stat_t st;
    dSAVE_ERRNO;

    PERL_UNUSED_CONTEXT;
    if (rec->pidfd < 0)
        return FALSE;
    if (PerlLIO_fstat(rec->pidfd, &st) == 0
        && st.st_dev == rec->pidfd_dev && st.st_ino == rec->pidfd_ino)
    {
        RESTORE_ERRNO;
        return TRUE;
    }
    rec->pidfd = -1;
    RESTORE_ERRNO;
    return FALSE;
}

/* Close a record's pidfd, if it still holds one. errno is preserved. */
static void
S_fork_pidfd_close(pTHX_ struct perl_fork_child *rec)
{
    if (S_fork_pidfd_held(aTHX_ rec)) {
        dSAVE_ERRNO;

        PerlLIO_close(rec->pidfd);
        RESTORE_ERRNO;
    }
    rec->pidfd = -1;
}

static struct perl_fork_table *
S_fork_table(pTHX)
{
    if (!PL_fork_table) {
        Newxz(PL_fork_table, 1, struct perl_fork_table);
        PL_fork_table->by_pid = newHV();
    }
    return PL_fork_table;
}

/* The newest record with this PID, whatever its state. */
static struct perl_fork_child *
S_fork_newest(pTHX_ struct perl_fork_table *t, Pid_t pid)
{
    SV ** const svp = hv_fetch(t->by_pid, (const char *)&pid, sizeof(pid), 0);

    return svp ? INT2PTR(struct perl_fork_child *, SvIVX(*svp)) : NULL;
}

static void
S_fork_index_set(pTHX_ struct perl_fork_table *t, Pid_t pid,
                 struct perl_fork_child *rec)
{
    if (rec)
        (void)hv_store(t->by_pid, (const char *)&pid, sizeof(pid),
                       newSViv(PTR2IV(rec)), 0);
    else
        (void)hv_delete(t->by_pid, (const char *)&pid, sizeof(pid),
                        G_DISCARD);
}

/* The record of a child that has not completed, which the kernel may still
 * hold, or NULL. There is at most one, as two processes cannot share a
 * PID. */
static struct perl_fork_child *
S_fork_open_child(pTHX_ Pid_t pid)
{
    struct perl_fork_child *rec;

    if (!PL_fork_table)
        return NULL;
    for (rec = S_fork_newest(aTHX_ PL_fork_table, pid); rec; rec = rec->older)
        if (!(rec->flags & FORK_CHILD_COMPLETE))
            return rec;
    return NULL;
}

/* Take a record out of the table. The table's reference is dropped as a
 * mortal, so a caller still looking at the record can finish with it. */
static void
S_fork_table_remove(pTHX_ struct perl_fork_table *t,
                    struct perl_fork_child *rec)
{
    struct perl_fork_child *newest;

    if (rec->prev)
        rec->prev->next = rec->next;
    else
        t->head = rec->next;
    if (rec->next)
        rec->next->prev = rec->prev;
    else
        t->tail = rec->prev;
    if (t->cursor == rec)
        t->cursor = rec->next;

    newest = S_fork_newest(aTHX_ t, rec->pid);
    if (newest == rec)
        S_fork_index_set(aTHX_ t, rec->pid, rec->older);
    else {
        while (newest && newest->older != rec)
            newest = newest->older;
        if (newest)
            newest->older = rec->older;
    }

    rec->prev = rec->next = rec->older = NULL;
    rec->flags &= ~FORK_CHILD_IN_TABLE;
    t->count--;
    sv_2mortal(rec->sv);
}

/* Drop a record from the table once nothing more can come of it: it is
 * complete, its status has been delivered or is unknown, no handle or
 * system() still waits for it, and its exit hooks have run. */
static void
S_fork_child_settle(pTHX_ struct perl_fork_child *rec)
{
    if (!PL_fork_table || !(rec->flags & FORK_CHILD_IN_TABLE))
        return;
    if (!(rec->flags & FORK_CHILD_COMPLETE)
        || (rec->flags & (FORK_CHILD_CLAIMED | FORK_CHILD_EXIT_QUEUED)))
        return;
    if ((rec->flags & (FORK_CHILD_HAS_STATUS | FORK_CHILD_DELIVERED))
        == FORK_CHILD_HAS_STATUS)
        return;
    S_fork_table_remove(aTHX_ PL_fork_table, rec);
}

/* Queue a complete record for its exit hooks and callbacks, unless it is
 * queued already. The queue holds its own reference until they have run. */
static void
S_fork_queue_exit(pTHX_ struct perl_fork_child *rec)
{
    struct perl_fork_table * const t = S_fork_table(aTHX);

    if (rec->flags & FORK_CHILD_EXIT_QUEUED)
        return;
    rec->flags |= FORK_CHILD_EXIT_QUEUED;
    SvREFCNT_inc_simple_void_NN(rec->sv);
    rec->exit_next = NULL;
    if (t->exit_tail)
        t->exit_tail->exit_next = rec;
    else
        t->exit_head = rec;
    t->exit_tail = rec;
}

/* Whether a complete record has exit hooks or callbacks still to run. */
#define FORK_CHILD_EXIT_DUE(rec)                                        \
    ((((rec)->flags & (FORK_CHILD_HOOKED | FORK_CHILD_EXIT_DONE))       \
          == FORK_CHILD_HOOKED)                                         \
     || ((rec)->on_exit && av_count((rec)->on_exit)))

/* Complete a record with the status a wait returned, or as lost if lost_by
 * says why there is none. If delivered, the status has gone to the waiter
 * that collected it. Exit hooks are queued for a child that ran fork
 * hooks, and callbacks for one that has them. errno is preserved. */
static void
S_fork_child_complete(pTHX_ struct perl_fork_child *rec, int status,
                      U8 lost_by, bool delivered)
{
    struct perl_fork_table * const t = PL_fork_table;
    dSAVE_ERRNO;

    assert(t);
    assert(!(rec->flags & FORK_CHILD_COMPLETE));
    rec->flags |= FORK_CHILD_COMPLETE;
    if (lost_by)
        rec->lost_by = lost_by;
    else {
        rec->status = status;
        rec->flags |= FORK_CHILD_HAS_STATUS;
        if (delivered)
            rec->flags |= FORK_CHILD_DELIVERED;
        else
            t->undelivered++;
    }

    S_fork_pidfd_close(aTHX_ rec);

    if (FORK_CHILD_EXIT_DUE(rec))
        S_fork_queue_exit(aTHX_ rec);

    S_fork_child_settle(aTHX_ rec);
    RESTORE_ERRNO;
}

/* Complete a record whose status is gone. The cause is judged from the
 * SIGCHLD disposition now and when the child was created. */
static void
S_fork_child_lost(pTHX_ struct perl_fork_child *rec)
{
    const bool now = S_fork_sigchld_discards(aTHX);
    const bool then = cBOOL(rec->flags & FORK_CHILD_DISCARDING);

    S_fork_child_complete(aTHX_ rec, 0,
                          now != then ? FORK_LOST_UNKNOWN
                          : now       ? FORK_LOST_IGNORED
                          :             FORK_LOST_FOREIGN,
                          FALSE);
}

/* Mark a complete record's status as handed to a waiter. */
static void
S_fork_child_deliver(pTHX_ struct perl_fork_child *rec)
{
    if ((rec->flags & (FORK_CHILD_HAS_STATUS | FORK_CHILD_DELIVERED))
        == FORK_CHILD_HAS_STATUS)
    {
        rec->flags |= FORK_CHILD_DELIVERED;
        if (PL_fork_table && (rec->flags & FORK_CHILD_IN_TABLE))
            PL_fork_table->undelivered--;
    }
    S_fork_child_settle(aTHX_ rec);
}

/* The results of a probe. */
enum {
    FORK_PROBE_RUNNING,
    FORK_PROBE_EXITED,          /* a zombie, waitable */
    FORK_PROBE_GONE,            /* no status left to collect */
    FORK_PROBE_UNKNOWN          /* the system cannot tell */
};

/* Ask the kernel about an open record's child without collecting
 * anything, so a waitable zombie stays for its waiter. errno is
 * preserved. */
static int
S_fork_child_probe(pTHX_ struct perl_fork_child *rec)
{
#ifdef PERL_FORK_PROBE
    siginfo_t info;
    int result = FORK_PROBE_UNKNOWN;
    int r;
    bool by_pid = TRUE;
    dSAVE_ERRNO;

#  ifdef PERL_FORK_PIDFD
    if (S_fork_pidfd_held(aTHX_ rec)) {
        do {
            Zero(&info, 1, siginfo_t);
            r = waitid((idtype_t)P_PIDFD, (id_t)rec->pidfd, &info,
                       WEXITED | WNOHANG | WNOWAIT);
        } while (r < 0 && errno == EINTR);

        /* A kernel without P_PIDFD rejects it: ask by PID instead. */
        by_pid = r < 0 && errno == EINVAL;
    }
#  endif
    if (by_pid) {
        do {
            Zero(&info, 1, siginfo_t);
            r = waitid(P_PID, (id_t)rec->pid, &info,
                       WEXITED | WNOHANG | WNOWAIT);
        } while (r < 0 && errno == EINTR);
    }

    if (r == 0)
        result = info.si_pid ? FORK_PROBE_EXITED : FORK_PROBE_RUNNING;
    else if (errno == ECHILD)
        result = FORK_PROBE_GONE;
    RESTORE_ERRNO;
    PERL_UNUSED_CONTEXT;
    return result;
#else
    PERL_UNUSED_CONTEXT;
    PERL_UNUSED_ARG(rec);
    return FORK_PROBE_UNKNOWN;
#endif
}

/* Complete an open record as lost if a probe finds its status gone. */
static void
S_fork_child_check(pTHX_ struct perl_fork_child *rec)
{
    if (!(rec->flags & FORK_CHILD_COMPLETE)
        && S_fork_child_probe(aTHX_ rec) == FORK_PROBE_GONE)
        S_fork_child_lost(aTHX_ rec);
}

/* Probe open records for children whose status is gone. With limit 0
 * every record is probed; otherwise up to limit open records, continuing
 * in rotation from where the last pass stopped, so a burst of forks costs
 * time in proportion to their number. */
static void
S_fork_reconcile(pTHX_ Size_t limit)
{
    struct perl_fork_table * const t = PL_fork_table;
    struct perl_fork_child *rec;
    Size_t probed = 0, steps = 0;

    if (!t || !t->head)
        return;

    if (!limit) {
        struct perl_fork_child *next;

        for (rec = t->head; rec; rec = next) {
            next = rec->next;
            S_fork_child_check(aTHX_ rec);
        }
        return;
    }

    rec = t->cursor ? t->cursor : t->head;
    while (rec && probed < limit && steps < t->count) {
        struct perl_fork_child * const next = rec->next ? rec->next : t->head;

        steps++;
        if (!(rec->flags & FORK_CHILD_COMPLETE)) {
            probed++;
            t->cursor = next;
            S_fork_child_check(aTHX_ rec);
        }
        rec = next;
    }
}

/* Complete every open record as lost: a wait for any child found none. */
static void
S_fork_all_lost(pTHX)
{
    struct perl_fork_child *rec, *next;

    for (rec = PL_fork_table->head; rec; rec = next) {
        next = rec->next;
        if (!(rec->flags & FORK_CHILD_COMPLETE))
            S_fork_child_lost(aTHX_ rec);
    }
}

/* Answer a wait from a complete record whose status no waiter has had, as
 * the kernel would have answered it had the child not been reaped
 * already. pid selects as waitpid's does. Returns the PID, setting
 * *statusp and *recp, or 0 if no record matches. system and backtick children
 * deliver their own statuses and are never handed out. */
static Pid_t
S_fork_replay(pTHX_ Pid_t pid, int *statusp,
              struct perl_fork_child **recp)
{
    struct perl_fork_table * const t = PL_fork_table;
    struct perl_fork_child *rec, *found = NULL;

    if (!t || !t->undelivered)
        return 0;

#define FORK_CHILD_REPLAYABLE(rec)                                      \
    (((rec)->flags & (FORK_CHILD_COMPLETE | FORK_CHILD_HAS_STATUS       \
                      | FORK_CHILD_DELIVERED))                          \
         == (FORK_CHILD_COMPLETE | FORK_CHILD_HAS_STATUS)               \
     && (rec)->kind != PERL_FORK_KIND_SYSTEM                            \
     && (rec)->kind != PERL_FORK_KIND_BACKTICKS)

    if (S_fork_pid_specific(pid)) {
        /* The oldest, which the PID named first. */
        for (rec = S_fork_newest(aTHX_ t, pid); rec; rec = rec->older)
            if (FORK_CHILD_REPLAYABLE(rec))
                found = rec;
    }
    else {
        Pid_t group = -1;

        if (pid == 0)
            group = S_fork_pgid_of(0);
        else if (pid < -1)
            group = -pid;
#ifdef WIN32
        group = -1;
#endif
        for (rec = t->head; rec; rec = rec->next) {
            if (!FORK_CHILD_REPLAYABLE(rec))
                continue;
            if (pid == -1 || (group > 0 && rec->pgid == group)) {
                found = rec;
                break;
            }
        }
    }
#undef FORK_CHILD_REPLAYABLE

    if (!found)
        return 0;
    *statusp = found->status;
    pid = found->pid;
    *recp = found;
    S_fork_child_deliver(aTHX_ found);
    return pid;
}

/* What wait or waitpid returns for result and the raw status it got: the
 * child's process object when the status is terminal, otherwise the plain
 * number, as for -1, 0, or a stopped or continued child. rec is the
 * record a replay answered from, or NULL after a kernel wait. A child
 * with no record, which code outside the interpreter created, gets an
 * object holding only its PID and status. Returns a mortal. */
static SV *
S_fork_wait_result(pTHX_ Pid_t result, int status,
                   struct perl_fork_child *rec)
{
    struct perl_fork_table * const t = PL_fork_table;

    if (!S_fork_pid_specific(result) || !S_fork_status_terminal(status))
        return sv_2mortal(newSViv((IV)result));

    if (rec)
        return sv_2mortal(newRV_inc(rec->sv));

    if (t && t->last_waited) {
        SV * const sv = t->last_waited;
        struct perl_fork_child * const found = S_fork_child_of(aTHX_ sv);

        t->last_waited = NULL;
        if (found && found->pid == result)
            return sv_2mortal(newRV_noinc(sv));
        SvREFCNT_dec_NN(sv);
    }

    Newxz(rec, 1, struct perl_fork_child);
    rec->pid = result;
    rec->pgid = -1;
    rec->fd = -1;
    rec->pidfd = -1;
    rec->status = status;
    rec->kind = PERL_FORK_KIND_UNKNOWN;
    rec->generation = PL_fork_generation;
#ifdef MULTIPLICITY
    rec->owner = aTHX;
#endif
    rec->flags = FORK_CHILD_COMPLETE | FORK_CHILD_HAS_STATUS
               | FORK_CHILD_DELIVERED;
    return sv_2mortal(newRV_noinc(S_fork_child_new_sv(aTHX_ rec)));
}

/* Reap one open record's child if it has ended, without blocking and
 * without delivering its status. errno is preserved. */
static void
S_fork_child_try_reap(pTHX_ struct perl_fork_child *rec)
{
#ifdef HAS_WAITPID
    Pid_t result;
    int status = 0;
    dSAVE_ERRNO;

    /* The group, for waitpid(0) and waitpid(-PGID) to answer from this
     * record later: read now, while the child still exists. */
    {
        const Pid_t pgid = S_fork_pgid_of(rec->pid);

        if (pgid >= 0)
            rec->pgid = pgid;
    }

    do {
        result = PerlProc_waitpid(rec->pid, &status, WNOHANG);
    } while (result == -1 && errno == EINTR);

    if (result == rec->pid) {
        if (S_fork_status_terminal(status))
            S_fork_child_complete(aTHX_ rec, status, FORK_LOST_NONE, FALSE);
    }
    else if (result == -1 && errno == ECHILD)
        S_fork_child_lost(aTHX_ rec);
    RESTORE_ERRNO;
#else
    PERL_UNUSED_CONTEXT;
    PERL_UNUSED_ARG(rec);
#endif
}

/* Report the exit hook or callback failures in failed, pairs of sub and
 * failure, as warnings, and keep them on the record. */
static void
S_fork_report_exit_failures(pTHX_ struct perl_fork_child *rec, AV *failed)
{
    SV *exception = NULL;
    SSize_t i;

    for (i = 0; i < av_top_index(failed); i += 2) {
        CV * const cv = MUTABLE_CV(AvARRAY(failed)[i]);
        SV * const failure = AvARRAY(failed)[i + 1];
        SV * const thrown = S_fork_warn_hook_failure(aTHX_ FORK_WARN_EXIT,
                                                     cv, rec->pid, failure);

        S_fork_wrap_failure(aTHX_ &exception, failure, FORK_HOOK_EXIT, cv,
                            (IV)rec->pid);
        if (thrown)
            Perl_diag_append_exception(aTHX_ &exception, thrown);
    }
    if (exception && !rec->exit_failures)
        rec->exit_failures = newSVsv(exception);
}

/* Run the exit hooks of the snapshot for one completed child, which each
 * unique sub receives once. A hook that dies does not stop the others;
 * each failure is reported as a warning once they have all run, and kept
 * on the record. */
static void
S_fork_run_exit_hooks(pTHX_ AV *snap, struct perl_fork_child *rec, SV *arg)
{
    HV * const called = S_fork_cv_set(aTHX);
    AV * const failed = MUTABLE_AV(sv_2mortal(MUTABLE_SV(newAV())));
    const UV generation = PL_fork_generation;
    SSize_t i;

    for (i = 0; i <= av_top_index(snap); i++) {
        CV * const cv = S_fork_entry_hook(aTHX_ S_fork_entry(aTHX_ snap, i),
                                          FORK_HOOK_EXIT);
        SV *failure;

        if (!cv || S_fork_cv_seen(aTHX_ called, cv))
            continue;
        S_fork_cv_add(aTHX_ called, cv);
        failure = S_fork_call_hook(aTHX_ cv, arg, 0);

        /* A hook that forked returns in the child too, which must not run
         * the parent's hooks. */
        if (PL_fork_generation != generation)
            return;
        if (!failure)
            continue;
        av_push_simple(failed, SvREFCNT_inc_simple_NN(MUTABLE_SV(cv)));
        av_push_simple(failed, SvREFCNT_inc_simple_NN(failure));
    }

    S_fork_report_exit_failures(aTHX_ rec, failed);
}

/* Run a record's own exit callbacks, each once, in the order they were
 * added; one added by a callback runs in the same pass. Failures are
 * reported as for the exit hooks. */
static void
S_fork_run_exit_callbacks(pTHX_ struct perl_fork_child *rec, SV *arg)
{
    AV * const failed = MUTABLE_AV(sv_2mortal(MUTABLE_SV(newAV())));
    const UV generation = PL_fork_generation;

    while (rec->on_exit && av_count(rec->on_exit)) {
        SV * const code = sv_2mortal(av_shift(rec->on_exit));
        CV * const cv = MUTABLE_CV(SvRV(code));
        SV * const failure = S_fork_call_hook(aTHX_ cv, arg, 0);

        if (PL_fork_generation != generation)
            return;
        if (!failure)
            continue;
        av_push_simple(failed, SvREFCNT_inc_simple_NN(MUTABLE_SV(cv)));
        av_push_simple(failed, SvREFCNT_inc_simple_NN(failure));
    }
    S_fork_report_exit_failures(aTHX_ rec, failed);
}

/* Run the queued exit hooks, unless fork hooks are running, where a hook
 * that forks would be refused, or exit hooks already are, whose loop
 * takes what is queued now. Called at the hook points: fork, wait,
 * waitpid, an explicit close, and the XPerl::Fork functions. Each hook
 * runs with $?, ${^CHILD_ERROR_NATIVE}, $! and $@ preserved. */
static void
S_fork_exit_dispatch(pTHX)
{
    struct perl_fork_table * const t = PL_fork_table;
    const UV generation = PL_fork_generation;
    AV *snap;

    if (!t || !t->exit_head || t->dispatching)
        return;
    if (PL_fork_bracket || PL_fork_hook_phase
        || PL_phase == PERL_PHASE_DESTRUCT)
        return;

    ENTER;
    SAVEBOOL(t->dispatching);
    t->dispatching = TRUE;
    snap = S_fork_snapshot(aTHX);

    while (PL_fork_table == t && PL_fork_generation == generation
           && t->exit_head)
    {
        struct perl_fork_child * const rec = t->exit_head;
        SV *arg;

        t->exit_head = rec->exit_next;
        if (!t->exit_head)
            t->exit_tail = NULL;
        rec->exit_next = NULL;
        rec->flags &= ~FORK_CHILD_EXIT_QUEUED;

        ENTER;
        SAVETMPS;
        /* The argument takes over the queue's reference. The hooks run
         * once for a child that ran fork hooks; its own callbacks run
         * after them. */
        arg = sv_2mortal(newRV_noinc(rec->sv));
        if ((rec->flags & (FORK_CHILD_HOOKED | FORK_CHILD_EXIT_DONE))
            == FORK_CHILD_HOOKED)
        {
            rec->flags |= FORK_CHILD_EXIT_DONE;
            S_fork_run_exit_hooks(aTHX_ snap, rec, arg);
        }
        if (PL_fork_generation == generation)
            S_fork_run_exit_callbacks(aTHX_ rec, arg);
        S_fork_child_settle(aTHX_ rec);
        FREETMPS;
        LEAVE;
    }
    LEAVE;
}

/* Probe a bounded batch of records and run any exit hooks that are due,
 * before a fork's prepare hooks. Inside fork hooks the fork is about to be
 * refused, and nothing is probed. */
void
Perl_fork_children_before_fork(pTHX)
{
    PERL_ARGS_ASSERT_FORK_CHILDREN_BEFORE_FORK;

    if (!PL_fork_table || PL_fork_bracket || PL_fork_hook_phase)
        return;
    S_fork_reconcile(aTHX_ S_fork_sigchld_discards(aTHX)
                           ? FORK_PROBE_BATCH_DISCARD : FORK_PROBE_BATCH);
    S_fork_exit_dispatch(aTHX);
}

/* Make the object that owns a record. Its referent holds the PID as an
 * integer, which the numeric and string overloads read, so that a copy
 * made without the magic, as Storable makes, still turns into the PID. */
static SV *
S_fork_child_new_sv(pTHX_ struct perl_fork_child *rec)
{
    SV * const sv = newSV_type(SVt_PVMG);
    MAGIC * const mg = sv_magicext(sv, NULL, PERL_MAGIC_ext,
                                   &S_fork_child_vtbl, (const char *)rec, 0);

    mg->mg_flags |= MGf_DUP;
    SvIV_set(sv, (IV)rec->pid);
    SvIOK_on(sv);
    rec->sv = sv;
    (void)sv_bless(sv_2mortal(newRV_inc(sv)),
                   gv_stashpvs("XPerl::Fork::Process", GV_ADD));
    SvREADONLY_on(sv);
    return sv;
}

SV *
Perl_fork_child_publish(pTHX_ Pid_t pid, U32 kind, int fd)
{
    struct perl_fork_table *t;
    struct perl_fork_child *rec, *stale;
    SV *sv;
    dSAVE_ERRNO;

    PERL_ARGS_ASSERT_FORK_CHILD_PUBLISH;
    assert(kind < C_ARRAY_LENGTH(S_fork_kind_names));

    t = S_fork_table(aTHX);

    /* The kernel has given the PID to a new child, so a record still open
     * for it is stale: something else collected that child's status. */
    while ((stale = S_fork_open_child(aTHX_ pid)))
        S_fork_child_lost(aTHX_ stale);

    Newxz(rec, 1, struct perl_fork_child);
    rec->pid = pid;
    rec->kind = (U8)kind;
    rec->fd = fd;
    rec->generation = PL_fork_generation;
#ifdef MULTIPLICITY
    rec->owner = aTHX;
#endif
    rec->started = S_fork_now(aTHX);
    rec->pgid = S_fork_pgid_of(pid);
    rec->pidfd = S_fork_pidfd_open(aTHX_ pid, &rec->pidfd_errno);
    if (rec->pidfd >= 0) {
        Stat_t st;

        if (PerlLIO_fstat(rec->pidfd, &st) == 0) {
            rec->pidfd_dev = st.st_dev;
            rec->pidfd_ino = st.st_ino;
        }
        else {
            PerlLIO_close(rec->pidfd);
            rec->pidfd = -1;
        }
    }
    if (kind == PERL_FORK_KIND_FORK || kind == PERL_FORK_KIND_PIPE)
        rec->flags |= FORK_CHILD_HOOKED;
    if (kind != PERL_FORK_KIND_FORK && kind != PERL_FORK_KIND_FORK_FOR_EXEC)
        rec->flags |= FORK_CHILD_CLAIMED;
    if (S_fork_sigchld_discards(aTHX))
        rec->flags |= FORK_CHILD_DISCARDING;

    sv = S_fork_child_new_sv(aTHX_ rec);

    /* The table holds the reference newSV_type() made. */
    rec->prev = t->tail;
    if (t->tail)
        t->tail->next = rec;
    else
        t->head = rec;
    t->tail = rec;
    rec->older = S_fork_newest(aTHX_ t, pid);
    S_fork_index_set(aTHX_ t, pid, rec);
    rec->flags |= FORK_CHILD_IN_TABLE;
    t->count++;

    RESTORE_ERRNO;
    return sv_2mortal(newRV_inc(sv));
}

void
Perl_fork_child_note_hook_failures(pTHX_ SV *child, SV *failures)
{
    struct perl_fork_child * const rec =
        SvROK(child) ? S_fork_child_of(aTHX_ SvRV(child)) : NULL;

    PERL_ARGS_ASSERT_FORK_CHILD_NOTE_HOOK_FAILURES;
    if (rec && failures && !rec->hook_failures)
        rec->hook_failures = newSVsv(failures);
}

void
Perl_fork_children_detach(pTHX)
{
    struct perl_fork_table * const t = PL_fork_table;
    struct perl_fork_child *rec;

    PERL_ARGS_ASSERT_FORK_CHILDREN_DETACH;

    PL_fork_generation++;
    if (!t)
        return;

    /* The pidfds are this process's own descriptors for its parent's
     * children: close them. Everything else stays allocated, unreachable
     * from the new table, so that no destructor runs here. */
    for (rec = t->head; rec; rec = rec->next) {
        S_fork_pidfd_close(aTHX_ rec);
    }
    PL_fork_table = NULL;
}

void
Perl_fork_children_waited(pTHX_ Pid_t requested, Pid_t result, int status,
                          int err)
{
    struct perl_fork_child *rec;

    PERL_ARGS_ASSERT_FORK_CHILDREN_WAITED;

    if (!PL_fork_table)
        return;

    if (S_fork_pid_specific(result)) {
        SV * const old = PL_fork_table->last_waited;

        /* wait and waitpid return the object of the child collected. */
        PL_fork_table->last_waited = NULL;
        if (S_fork_status_terminal(status)
            && (rec = S_fork_open_child(aTHX_ result)))
        {
            PL_fork_table->last_waited = SvREFCNT_inc_simple_NN(rec->sv);
            S_fork_child_complete(aTHX_ rec, status, FORK_LOST_NONE, TRUE);
        }
        SvREFCNT_dec(old);
    }
    else if (result == -1 && err == ECHILD) {
        /* The kernel has no status for the child, or for any child: those
         * still open were reaped elsewhere or discarded. */
        if (S_fork_pid_specific(requested)) {
            if ((rec = S_fork_open_child(aTHX_ requested)))
                S_fork_child_lost(aTHX_ rec);
        }
        else if (requested == -1)
            S_fork_all_lost(aTHX);
    }
}

SV *
Perl_fork_child_claimed(pTHX_ Pid_t pid, int fd)
{
    struct perl_fork_child *rec;

    PERL_ARGS_ASSERT_FORK_CHILD_CLAIMED;

    if (!PL_fork_table)
        return NULL;
    for (rec = S_fork_newest(aTHX_ PL_fork_table, pid); rec; rec = rec->older)
        if ((rec->flags & FORK_CHILD_CLAIMED) && rec->fd == fd)
            return sv_2mortal(newRV_inc(rec->sv));
    return NULL;
}

int
Perl_fork_child_claim_status(pTHX_ SV *child, int *statusp)
{
    struct perl_fork_child * const rec =
        SvROK(child) ? S_fork_child_of(aTHX_ SvRV(child)) : NULL;

    PERL_ARGS_ASSERT_FORK_CHILD_CLAIM_STATUS;
    if (!rec || !(rec->flags & FORK_CHILD_COMPLETE))
        return 0;
    if (!(rec->flags & FORK_CHILD_HAS_STATUS))
        return -1;
    *statusp = rec->status;
    return 1;
}

void
Perl_fork_child_claim_release(pTHX_ SV *child)
{
    struct perl_fork_child * const rec =
        SvROK(child) ? S_fork_child_of(aTHX_ SvRV(child)) : NULL;

    PERL_ARGS_ASSERT_FORK_CHILD_CLAIM_RELEASE;
    if (!rec || !(rec->flags & FORK_CHILD_CLAIMED))
        return;

    /* Whoever released the claim has the status, so no wait gets it
     * again, as none would have once close or system had reaped the
     * child itself. */
    rec->flags &= ~FORK_CHILD_CLAIMED;
    S_fork_child_deliver(aTHX_ rec);
}

void
Perl_fork_child_pipe_moved(pTHX_ Pid_t pid, int from, int to)
{
    struct perl_fork_child *rec;

    PERL_ARGS_ASSERT_FORK_CHILD_PIPE_MOVED;

    if (!PL_fork_table)
        return;
    for (rec = S_fork_newest(aTHX_ PL_fork_table, pid); rec; rec = rec->older)
        if ((rec->flags & FORK_CHILD_CLAIMED) && rec->fd == from) {
            rec->fd = to;
            return;
        }
}

void
Perl_fork_children_free(pTHX)
{
    struct perl_fork_table * const t = PL_fork_table;
    struct perl_fork_child *rec, *next;

    PERL_ARGS_ASSERT_FORK_CHILDREN_FREE;

    if (!t)
        return;
    PL_fork_table = NULL;

    /* Exit hooks still queued are dropped. Each queued record is still in
     * the table, so dropping the queue's reference frees nothing. */
    for (rec = t->exit_head; rec; rec = next) {
        next = rec->exit_next;
        rec->exit_next = NULL;
        rec->flags &= ~FORK_CHILD_EXIT_QUEUED;
        SvREFCNT_dec(rec->sv);
    }
    for (rec = t->head; rec; rec = next) {
        next = rec->next;
        rec->prev = rec->next = rec->older = NULL;
        rec->flags &= ~FORK_CHILD_IN_TABLE;
        SvREFCNT_dec(rec->sv);
    }
    SvREFCNT_dec(t->last_waited);
    SvREFCNT_dec(t->by_pid);
    Safefree(t);
}

bool
Perl_fork_report_exit(pTHX_ SV *token, int status)
{
    struct perl_fork_child *rec = NULL;

    PERL_ARGS_ASSERT_FORK_REPORT_EXIT;
    if (SvROK(token))
        rec = S_fork_child_of(aTHX_ SvRV(token));
    if (!rec || !S_fork_child_ours(aTHX_ rec)
        || !(rec->flags & FORK_CHILD_IN_TABLE)
        || (rec->flags & FORK_CHILD_COMPLETE)
        || !S_fork_status_terminal(status))
        return FALSE;
    S_fork_child_complete(aTHX_ rec, status, FORK_LOST_NONE, FALSE);
    return TRUE;
}

SV *
Perl_fork_child_token(pTHX_ Pid_t pid)
{
    struct perl_fork_child * const rec = S_fork_open_child(aTHX_ pid);

    PERL_ARGS_ASSERT_FORK_CHILD_TOKEN;
    return rec ? newRV_inc(rec->sv) : NULL;
}

bool
Perl_fork_process_pid(pTHX_ SV *sv, IV *pidp)
{
    SV *referent;

    PERL_ARGS_ASSERT_FORK_PROCESS_PID;
    if (!SvROK(sv))
        return FALSE;
    referent = SvRV(sv);
    if (!SvOBJECT(referent) || !SvIOK(referent)
        || !sv_derived_from_pv(sv, "XPerl::Fork::Process", 0))
        return FALSE;
    *pidp = SvIVX(referent);
    return TRUE;
}

/* Relabel the record of a piped open's child; backticks use a command
 * pipe. */
static void
S_fork_child_relabel_pipe(pTHX_ PerlIO *fp, U8 kind)
{
    const int fd = PerlIO_fileno(fp);
    SV **svp;
    SV *child;

    if (fd < 0 || !PL_fork_table)
        return;
    svp = av_fetch(PL_fdpid, fd, FALSE);
    if (!svp || SvTYPE(*svp) != SVt_IV)
        return;
    child = fork_child_claimed((Pid_t)SvIVX(*svp), fd);
    if (child)
        S_fork_child_of(aTHX_ SvRV(child))->kind = kind;
}

/* The record an argument refers to; croaks naming the function if it is
 * not an XPerl::Fork::Process. */
static struct perl_fork_child *
S_fork_child_arg(pTHX_ SV *arg, SV *function)
{
    struct perl_fork_child *rec = NULL;

    SvGETMAGIC(arg);
    if (SvROK(arg))
        rec = S_fork_child_of(aTHX_ SvRV(arg));
    if (!rec)
        PERL_THROW_ERROR_FORK_NOT_A_PROCESS(function);
    return rec;
}

/* Return the records' objects held in av: as a list in list context, as
 * their number in scalar context. */
#define FORK_RETURN_LIST(av, gimme)                                     \
    STMT_START {                                                        \
        const SSize_t n_ = av_count(av);                                \
        SSize_t i_;                                                     \
                                                                        \
        if ((gimme) == G_SCALAR)                                        \
            XSRETURN_IV((IV)n_);                                        \
        if ((gimme) != G_LIST)                                          \
            XSRETURN_EMPTY;                                             \
        SP = PL_stack_base + ax - 1;                                    \
        EXTEND(SP, n_);                                                 \
        for (i_ = 0; i_ < n_; i_++)                                     \
            PUSHs(AvARRAY(av)[i_]);                                     \
        PUTBACK;                                                        \
        return;                                                         \
    } STMT_END

/* XPerl::Fork::reap([\@children], deliver => BOOL): complete the records
 * of children that have ended, without blocking. */
XS(XS_XPerl_Fork_reap);
XS(XS_XPerl_Fork_reap)
{
    dXSARGS;
    const U8 gimme = GIMME_V;
    AV * const targets = MUTABLE_AV(sv_2mortal(MUTABLE_SV(newAV())));
    AV * const results = MUTABLE_AV(sv_2mortal(MUTABLE_SV(newAV())));
    AV *scope = NULL;
    I32 first = 0;
    I32 i;
    int deliver = -1;
    Size_t t;

    /* An array reference comes first, as reap(@pool) with an empty pool
     * would mean every child. */
    if (items && SvROK(ST(0)) && SvTYPE(SvRV(ST(0))) == SVt_PVAV
        && !SvOBJECT(SvRV(ST(0))))
    {
        scope = MUTABLE_AV(SvRV(ST(0)));
        first = 1;
    }
    if ((items - first) % 2)
        PERL_THROW_ERROR_FORK_OPTIONS_ODD(
            newSVpvs_flags("XPerl::Fork::reap", SVs_TEMP));
    for (i = first; i < items; i += 2) {
        STRLEN len;
        const char * const name = SvPV_const(ST(i), len);

        if (len == 7 && memEQ(name, "deliver", 7))
            deliver = SvTRUE(ST(i + 1));
        else
            PERL_THROW_ERROR_FORK_OPTION_UNKNOWN(
                ST(i), newSVpvs_flags("XPerl::Fork::reap", SVs_TEMP));
    }
    if (deliver < 0)
        deliver = gimme == G_LIST;

    /* Take the targets first: completing a record can drop it from the
     * table. Each is listed once, however often the array holds it. */
    if (scope) {
        HV * const seen = MUTABLE_HV(sv_2mortal(MUTABLE_SV(newHV())));
        SV * const function = newSVpvs_flags("XPerl::Fork::reap", SVs_TEMP);

        for (t = 0; t < av_count(scope); t++) {
            SV ** const svp = av_fetch(scope, t, FALSE);
            struct perl_fork_child * const rec =
                S_fork_child_arg(aTHX_ svp ? *svp : &PL_sv_undef, function);

            if (!S_fork_child_ours(aTHX_ rec)
                || hv_exists(seen, (const char *)&rec, sizeof(rec)))
                continue;
            (void)hv_store(seen, (const char *)&rec, sizeof(rec),
                           &PL_sv_yes, 0);
            av_push_simple(targets, newRV_inc(rec->sv));
        }
    }
    else if (PL_fork_table) {
        struct perl_fork_child *rec;

        for (rec = PL_fork_table->head; rec; rec = rec->next)
            av_push_simple(targets, newRV_inc(rec->sv));
    }

    /* A record completed earlier and still undelivered counts too, so that
     * a reap in list context consumes everything it finds; one completed
     * as lost has nothing to deliver and is returned only by the call that
     * completed it. */
    for (t = 0; t < av_count(targets); t++) {
        SV * const rv = AvARRAY(targets)[t];
        struct perl_fork_child * const rec = S_fork_child_of(aTHX_ SvRV(rv));
        const bool was_complete = cBOOL(rec->flags & FORK_CHILD_COMPLETE);

        if (!was_complete && (rec->flags & FORK_CHILD_IN_TABLE))
            S_fork_child_try_reap(aTHX_ rec);
        if (!(rec->flags & FORK_CHILD_COMPLETE))
            continue;
        if ((rec->flags & FORK_CHILD_HAS_STATUS)
            ? !(rec->flags & FORK_CHILD_DELIVERED) : !was_complete)
            av_push_simple(results, SvREFCNT_inc_simple_NN(rv));
    }
    if (deliver)
        for (t = 0; t < av_count(results); t++)
            S_fork_child_deliver(aTHX_
                S_fork_child_of(aTHX_ SvRV(AvARRAY(results)[t])));

    S_fork_exit_dispatch(aTHX);
    FORK_RETURN_LIST(results, gimme);
}

/* XPerl::Fork::children(): every record in the table, after probing each
 * open one. The list is taken before probing, so that a child found lost
 * is returned once, though its record then leaves the table. */
XS(XS_XPerl_Fork_children);
XS(XS_XPerl_Fork_children)
{
    dXSARGS;
    const U8 gimme = GIMME_V;
    AV * const found = MUTABLE_AV(sv_2mortal(MUTABLE_SV(newAV())));
    struct perl_fork_child *rec;

    if (items)
        croak_xs_usage(cv, "");
    if (PL_fork_table)
        for (rec = PL_fork_table->head; rec; rec = rec->next)
            av_push_simple(found, newRV_inc(rec->sv));
    S_fork_reconcile(aTHX_ 0);
    S_fork_exit_dispatch(aTHX);
    FORK_RETURN_LIST(found, gimme);
}

/* XPerl::Fork::child($pid): the newest record for the PID, probed if it
 * is open, or undef. */
XS(XS_XPerl_Fork_child);
XS(XS_XPerl_Fork_child)
{
    dXSARGS;
    struct perl_fork_child *rec = NULL;
    SV *rv;

    if (items != 1)
        croak_xs_usage(cv, "pid");
    if (PL_fork_table)
        rec = S_fork_newest(aTHX_ PL_fork_table, (Pid_t)SvIV(ST(0)));
    if (!rec)
        XSRETURN_UNDEF;
    rv = sv_2mortal(newRV_inc(rec->sv));
    S_fork_child_check(aTHX_ rec);
    S_fork_exit_dispatch(aTHX);
    ST(0) = rv;
    XSRETURN(1);
}

/* XPerl::Fork::report_exit($child, $status): complete an open record with
 * a status reaped by other code. */
XS(XS_XPerl_Fork_report_exit);
XS(XS_XPerl_Fork_report_exit)
{
    dXSARGS;
    bool done;

    if (items != 2)
        croak_xs_usage(cv, "child, status");
    (void)S_fork_child_arg(aTHX_ ST(0),
        newSVpvs_flags("XPerl::Fork::report_exit", SVs_TEMP));
    done = fork_report_exit(ST(0), (int)SvIV(ST(1)));
    S_fork_exit_dispatch(aTHX);
    ST(0) = boolSV(done);
    XSRETURN(1);
}

/* A raw wait status read as $? is read, which is how Perl decodes it on
 * every platform: the signal in the low seven bits, the core flag in the
 * eighth, and the exit code above them. */
#define FORK_STATUS_SIGNAL(status)  ((status) & 0x7f)
#define FORK_STATUS_CORE(status)    ((status) & 0x80)
#define FORK_STATUS_CODE(status)    (((status) >> 8) & 0xff)

/* What became of a child, for the state accessor. */
static const char *
S_fork_child_state(const struct perl_fork_child *rec)
{
    if (!(rec->flags & FORK_CHILD_COMPLETE))
        return "running";
    if (!(rec->flags & FORK_CHILD_HAS_STATUS))
        return "lost";
    return FORK_STATUS_SIGNAL(rec->status) ? "signalled" : "exited";
}

/* Die because a complete record's status was lost. */
PERL_STATIC_NO_RET void
S_fork_child_status_lost(pTHX_ const struct perl_fork_child *rec)
{
    const char * const by = S_fork_lost_names[rec->lost_by];

    PERL_THROW_ERROR_FORK_STATUS_LOST((IV)rec->pid,
        newSVpvn_flags(by, strlen(by), SVs_TEMP));
    NOT_REACHED; /* NOTREACHED */
}

/* The XPerl::Fork::Process accessors, one XSUB told apart by its index. */
enum {
    FORK_PROC_PID,
    FORK_PROC_KIND,
    FORK_PROC_GENERATION,
    FORK_PROC_STARTED,
    FORK_PROC_EXITED,
    FORK_PROC_HAS_STATUS,
    FORK_PROC_STATUS,
    FORK_PROC_LOST_BY,
    FORK_PROC_DELIVERED,
    FORK_PROC_PGID,
    FORK_PROC_HAS_PIDFD,
    FORK_PROC_HOOK_FAILURES,
    FORK_PROC_EXIT_HOOK_FAILURES,
    FORK_PROC_IS_CURRENT,
    FORK_PROC_STATE,
    FORK_PROC_EXIT_CODE,
    FORK_PROC_SIGNAL,
    FORK_PROC_CORE_DUMPED,
    FORK_PROC_ARGS,
    FORK_PROC_TO_JSON,
    FORK_PROC_ACCESSORS
};

static const char * const S_fork_proc_accessors[FORK_PROC_ACCESSORS] = {
    "pid", "kind", "generation", "started", "exited", "has_status",
    "status", "lost_by", "delivered", "pgid", "has_pidfd", "hook_failures",
    "exit_hook_failures", "is_current", "state", "exit_code", "signal",
    "core_dumped", "args", "TO_JSON"
};

XS(XS_XPerl_Fork_Process_accessor);
XS(XS_XPerl_Fork_Process_accessor)
{
    dXSARGS;
    dXSI32;
    struct perl_fork_child *rec;
    SV *ret;

    if (items != 1)
        croak_xs_usage(cv, "process");
    rec = S_fork_child_arg(aTHX_ ST(0), cv_name(cv, NULL, 0));

    switch (ix) {
    case FORK_PROC_PID:
        ret = newSViv((IV)rec->pid);
        break;
    case FORK_PROC_KIND:
        ret = newSVpv(S_fork_kind_names[rec->kind], 0);
        break;
    case FORK_PROC_GENERATION:
        ret = newSVuv(rec->generation);
        break;
    case FORK_PROC_STARTED:
        ret = rec->kind == PERL_FORK_KIND_UNKNOWN ? &PL_sv_undef
                                                  : newSVnv(rec->started);
        break;
    case FORK_PROC_EXITED:
        ret = boolSV(rec->flags & FORK_CHILD_COMPLETE);
        break;
    case FORK_PROC_HAS_STATUS:
        ret = boolSV(rec->flags & FORK_CHILD_HAS_STATUS);
        break;
    case FORK_PROC_STATUS:
        if (!(rec->flags & FORK_CHILD_COMPLETE))
            ret = &PL_sv_undef;
        else if (rec->flags & FORK_CHILD_HAS_STATUS)
            ret = newSViv((IV)rec->status);
        else
            S_fork_child_status_lost(aTHX_ rec);
        break;
    case FORK_PROC_LOST_BY:
        ret = rec->lost_by ? newSVpv(S_fork_lost_names[rec->lost_by], 0)
                           : &PL_sv_undef;
        break;
    case FORK_PROC_DELIVERED:
        ret = boolSV(rec->flags & FORK_CHILD_DELIVERED);
        break;
    case FORK_PROC_PGID:
        ret = rec->pgid >= 0 ? newSViv((IV)rec->pgid) : &PL_sv_undef;
        break;
    case FORK_PROC_HAS_PIDFD:
        ret = boolSV(S_fork_child_ours(aTHX_ rec)
                     && S_fork_pidfd_held(aTHX_ rec));
        break;
    case FORK_PROC_HOOK_FAILURES:
        ret = rec->hook_failures ? newSVsv(rec->hook_failures)
                                 : &PL_sv_undef;
        break;
    case FORK_PROC_EXIT_HOOK_FAILURES:
        ret = rec->exit_failures ? newSVsv(rec->exit_failures)
                                 : &PL_sv_undef;
        break;
    case FORK_PROC_STATE:
        ret = newSVpv(S_fork_child_state(rec), 0);
        break;
    case FORK_PROC_EXIT_CODE:
    case FORK_PROC_SIGNAL:
    case FORK_PROC_CORE_DUMPED:
        /* These read the status, and die as status does if it was lost. */
        if (!(rec->flags & FORK_CHILD_COMPLETE)) {
            ret = &PL_sv_undef;
            break;
        }
        if (!(rec->flags & FORK_CHILD_HAS_STATUS))
            S_fork_child_status_lost(aTHX_ rec);
        if (ix == FORK_PROC_CORE_DUMPED)
            ret = boolSV(FORK_STATUS_SIGNAL(rec->status)
                         && FORK_STATUS_CORE(rec->status));
        else if (ix == FORK_PROC_SIGNAL)
            ret = FORK_STATUS_SIGNAL(rec->status)
                ? newSViv(FORK_STATUS_SIGNAL(rec->status)) : &PL_sv_undef;
        else
            ret = FORK_STATUS_SIGNAL(rec->status)
                ? &PL_sv_undef : newSViv(FORK_STATUS_CODE(rec->status));
        break;
    case FORK_PROC_ARGS:
        ret = rec->args ? newSVsv(rec->args) : &PL_sv_undef;
        break;
    case FORK_PROC_TO_JSON:
        ret = newSViv((IV)rec->pid);
        break;
    case FORK_PROC_IS_CURRENT:
    default:
        ret = boolSV(S_fork_child_ours(aTHX_ rec));
        break;
    }

    if (!SvIMMORTAL(ret))
        sv_2mortal(ret);
    ST(0) = ret;
    XSRETURN(1);
}

/* $child->kill([$signal]): signal a running child, TERM by default. Once
 * the record is complete the PID may belong to another process, so the
 * signal is refused, as it is for an inert object: returns false with $!
 * set to ESRCH. Where the record holds a pidfd the signal goes through
 * it, which reaches this child and no other. */
XS(XS_XPerl_Fork_Process_kill);
XS(XS_XPerl_Fork_Process_kill)
{
    dXSARGS;
    struct perl_fork_child *rec;
    int sig = SIGTERM;
    int r;

    if (items < 1 || items > 2)
        croak_xs_usage(cv, "process, signal = 'TERM'");
    rec = S_fork_child_arg(aTHX_ ST(0), cv_name(cv, NULL, 0));

    if (items > 1) {
        SV * const arg = ST(1);
        STRLEN len;
        const char *s;

        SvGETMAGIC(arg);
        s = SvPV_nomg_const(arg, len);
        if (SvIOK(arg) || SvNOK(arg) || !isALPHA(*s)) {
            sig = (int)SvIV_nomg(arg);
            if (sig < 0 || sig >= SIG_SIZE)
                PERL_THROW_ERROR_SYSTEM_SIGNAL_KILL_SIGNAL_NAME_UNKNOWN(arg);
        }
        else {
            if (len > 3 && memBEGINs(s, len, "SIG")) {
                s += 3;
                len -= 3;
            }
            if ((sig = whichsig_pvn(s, len)) < 0)
                PERL_THROW_ERROR_SYSTEM_SIGNAL_KILL_SIGNAL_NAME_UNKNOWN(arg);
        }
    }

    if (!S_fork_child_ours(aTHX_ rec)
        || (rec->flags & FORK_CHILD_COMPLETE))
    {
        SETERRNO(ESRCH, SS_NOSUCHPROCESS);
        XSRETURN_NO;
    }

#if defined(PERL_FORK_PIDFD) && defined(SYS_pidfd_send_signal)
    if (S_fork_pidfd_held(aTHX_ rec)) {
        r = (int)syscall(SYS_pidfd_send_signal, rec->pidfd, sig, NULL, 0);
        if (r == 0 || errno != ENOSYS) {
            /* ESRCH from a pidfd means the child has exited and is not
             * yet reaped: report it as kill would. */
            ST(0) = boolSV(r == 0);
            XSRETURN(1);
        }
    }
#endif
    r = PerlProc_kill(rec->pid, sig);
#ifdef WIN32
    /* KILL ends a pseudo-process by terminating its thread with exit code
     * 9 and forgets it at once, so no wait can report it afterwards.
     * win32_kill() treats signal 9 as KILL; MSVC declares no SIGKILL.
     * Complete the record here with the status the thread was given,
     * rather than leave it to be found lost by whoever waits next. */
    if (r == 0 && sig == 9 && rec->pid < 0
        && !(rec->flags & FORK_CHILD_COMPLETE))
    {
        S_fork_child_complete(aTHX_ rec, 9 << 8, FORK_LOST_NONE,
                              FALSE);
        S_fork_exit_dispatch(aTHX);
    }
#endif
    ST(0) = boolSV(r == 0);
    XSRETURN(1);
}

/* Hand the status of a complete record to the caller: set $? as waitpid
 * would, mark the status delivered, and return the object. */
static void
S_fork_child_collect(pTHX_ struct perl_fork_child *rec)
{
    if (rec->flags & FORK_CHILD_HAS_STATUS) {
        STATUS_NATIVE_CHILD_SET(rec->status);
        S_fork_child_deliver(aTHX_ rec);
    }
    else
        STATUS_NATIVE_CHILD_SET(-1);
}

/* $child->wait and $child->try_wait: wait for this child only, blocking
 * or not. Each returns the object once the child has ended, with $? set
 * as waitpid sets it, and try_wait returns undef while the child runs.
 * An inert object returns undef with $! set to ECHILD. */
XS(XS_XPerl_Fork_Process_wait);
XS(XS_XPerl_Fork_Process_wait)
{
    dXSARGS;
    dXSI32;
    struct perl_fork_child *rec;
    SV *self;

    if (items != 1)
        croak_xs_usage(cv, "process");
    rec = S_fork_child_arg(aTHX_ ST(0), cv_name(cv, NULL, 0));
    self = sv_2mortal(newRV_inc(rec->sv));

    if (!S_fork_child_ours(aTHX_ rec)) {
        SETERRNO(ECHILD, SS_NOSUCHPROCESS);
        XSRETURN_UNDEF;
    }

    while (!(rec->flags & FORK_CHILD_COMPLETE)) {
        int status = 0;
        Pid_t result;

        if (!(rec->flags & FORK_CHILD_IN_TABLE)) {
            /* Nothing will complete a record outside the table. */
            SETERRNO(ECHILD, SS_NOSUCHPROCESS);
            XSRETURN_UNDEF;
        }

        /* wait4pid() completes the record, or completes it as lost. */
        result = wait4pid(rec->pid, &status, ix ? WNOHANG : 0);
        if (result == 0)
            break;
        if (result == -1 && errno == EINTR) {
            PERL_ASYNC_CHECK();
            continue;
        }
        if (result == -1 && !(rec->flags & FORK_CHILD_COMPLETE))
            S_fork_child_lost(aTHX_ rec);
    }

    if (!(rec->flags & FORK_CHILD_COMPLETE)) {
        S_fork_exit_dispatch(aTHX);
        XSRETURN_UNDEF;
    }
    S_fork_child_collect(aTHX_ rec);
    S_fork_exit_dispatch(aTHX);
    ST(0) = self;
    XSRETURN(1);
}

/* $child->on_exit($code): run $code with the object once the interpreter
 * learns how the child ended, at the point the exit hooks run, after
 * them. If it already knows, the callback runs before on_exit returns.
 * Returns false, registering nothing, for an inert object. */
XS(XS_XPerl_Fork_Process_on_exit);
XS(XS_XPerl_Fork_Process_on_exit)
{
    dXSARGS;
    struct perl_fork_child *rec;
    SV *code;

    if (items != 2)
        croak_xs_usage(cv, "process, code");
    rec = S_fork_child_arg(aTHX_ ST(0), cv_name(cv, NULL, 0));
    code = ST(1);
    SvGETMAGIC(code);
    if (!SvROK(code) || SvTYPE(SvRV(code)) != SVt_PVCV)
        PERL_THROW_ERROR_FORK_CALLBACK_NOT_CODE(cv_name(cv, NULL, 0));

    if (!S_fork_child_ours(aTHX_ rec))
        XSRETURN_NO;
    if (!rec->on_exit)
        rec->on_exit = newAV();
    av_push(rec->on_exit, newRV_inc(SvRV(code)));
    if (rec->flags & FORK_CHILD_COMPLETE)
        S_fork_queue_exit(aTHX_ rec);
    S_fork_exit_dispatch(aTHX);
    XSRETURN_YES;
}

/* Point PL_curcop at the statement that called the Perl sub this XSUB
 * runs for, so that an argument error names the caller's line rather
 * than a line of XPerl/Fork.pm. */
static void
S_fork_blame_caller(pTHX)
{
    const PERL_CONTEXT * const cx = caller_cx(0, NULL);

    if (cx)
        PL_curcop = cx->blk_oldcop;
}

/* XPerl::Fork::_wait_options($function, $spec, $pool, @options) and
 * _fork_sub_options($function, $spec, $pool, $body, @options): check the
 * arguments of wait_for_children() and fork_sub() for the Perl code in
 * XPerl/Fork.pm, and return the options as a hash reference. $spec maps
 * each option's name to its kind: "code" for a code reference, "seconds"
 * for a number that is not negative, or "any". An error is reported at
 * the line that called the Perl sub. */
XS(XS_XPerl_Fork__options);
XS(XS_XPerl_Fork__options)
{
    dXSARGS;
    dXSI32;
    SV *function;
    HV *spec;
    HV *options;
    SV *pool;
    I32 first = ix ? 4 : 3;
    I32 i;

    if (items < first || !SvROK(ST(1)) || SvTYPE(SvRV(ST(1))) != SVt_PVHV)
        croak_xs_usage(cv, "function, spec, pool, ...");
    function = ST(0);
    spec = MUTABLE_HV(SvRV(ST(1)));
    pool = ST(2);
    options = newHV();
    sv_2mortal(MUTABLE_SV(options));

    /* wait_for_children takes undef for every child of this interpreter,
     * checked against the all option below. */
    SvGETMAGIC(pool);
    if (!ix && !SvOK(pool))
        pool = NULL;
    else if (!SvROK(pool) || SvTYPE(SvRV(pool)) != SVt_PVAV || SvOBJECT(SvRV(pool))) {
        S_fork_blame_caller(aTHX);
        PERL_THROW_ERROR_FORK_POOL_NOT_ARRAY(function);
    }
    if (ix) {
        SV * const body = ST(3);

        SvGETMAGIC(body);
        if (!SvROK(body) || SvTYPE(SvRV(body)) != SVt_PVCV) {
            S_fork_blame_caller(aTHX);
            PERL_THROW_ERROR_FORK_CALLBACK_NOT_CODE(function);
        }
    }
    if ((items - first) % 2) {
        S_fork_blame_caller(aTHX);
        PERL_THROW_ERROR_FORK_OPTIONS_ODD(function);
    }

    for (i = first; i < items; i += 2) {
        SV * const name = ST(i);
        SV * const value = ST(i + 1);
        HE * const kind_he = hv_fetch_ent(spec, name, FALSE, 0);
        const char *kind;
        bool valid = TRUE;

        if (!kind_he) {
            S_fork_blame_caller(aTHX);
            PERL_THROW_ERROR_FORK_OPTION_UNKNOWN(name, function);
        }
        kind = SvPV_nolen_const(HeVAL(kind_he));
        SvGETMAGIC(value);
        if (strEQ(kind, "code"))
            valid = SvROK(value) && SvTYPE(SvRV(value)) == SVt_PVCV;
        else if (strEQ(kind, "seconds"))
            valid = SvOK(value) && !SvROK(value) && looks_like_number(value)
                 && SvNV_nomg(value) >= 0;
        if (!valid) {
            S_fork_blame_caller(aTHX);
            PERL_THROW_ERROR_FORK_OPTION_INVALID(name, function);
        }
        (void)hv_store_ent(options, name, newSVsv_nomg(value), 0);
    }

    /* Waiting for every child also waits for, and with kill_after
     * signals, children that other code started. An unset pool variable
     * must not do that by accident, so it takes an explicit all => 1, and
     * all makes no sense with a pool. */
    if (!ix) {
        SV ** const all = hv_fetchs(options, "all", FALSE);
        const bool want_all = all && SvTRUE_nomg(*all);

        if (!pool && !want_all) {
            S_fork_blame_caller(aTHX);
            PERL_THROW_ERROR_FORK_WAIT_ALL_NOT_REQUESTED(function);
        }
        if (pool && all) {
            S_fork_blame_caller(aTHX);
            PERL_THROW_ERROR_FORK_OPTION_INVALID(
                newSVpvs_flags("all", SVs_TEMP), function);
        }
    }

    ST(0) = sv_2mortal(newRV_inc(MUTABLE_SV(options)));
    XSRETURN(1);
}

/* XPerl::Fork::_run_body($body, $args): run a fork_sub body in the child
 * and end the child. The body is contained like a child hook: it cannot
 * leave with loop control or goto, and an exit inside it ends the child
 * at once with the status it asked for. A body that returns ends the
 * child with 0, and one that dies has its failure reported, wrapped in
 * ERROR_FORK_SUB_BODY_FAILED, and ends it with PERL_FORK_EXIT_SUB_FAILED.
 * None of them runs END blocks or destructors, which belong to the
 * parent. Never returns. */
XS(XS_XPerl_Fork__run_body);
XS(XS_XPerl_Fork__run_body)
{
    dXSARGS;
    CV *body;
    SV *arg;
    SV *failure;

    if (items != 2 || !SvROK(ST(0)) || SvTYPE(SvRV(ST(0))) != SVt_PVCV)
        croak_xs_usage(cv, "body, args");
    body = MUTABLE_CV(SvRV(ST(0)));
    arg = ST(1);

    failure = S_fork_call_args(aTHX_ body, &arg, 1,
        PERL_CALL_CONTAINED_EXIT_NOW
        | PERL_CALL_CONTAINED_KIND(PERL_CONTAINED_FORK_SUB_BODY));
    if (!failure)
        exit_now(0);

    {
        SV *exception = NULL;
        SV *fallback = NULL;
        SV *text;

        /* The report names the line that called fork_sub, not a line of
         * XPerl/Fork.pm. The child ends here, so nothing needs it back. */
        S_fork_blame_caller(aTHX);
        /* What is reported if rendering the failure dies or exits. */
        S_fork_wrap_failure(aTHX_ &fallback, NULL, FORK_SUB_BODY, body, 0);
        fallback = S_fork_child_fallback(aTHX_ fallback, failure);
        text = S_fork_render_child_failure(aTHX_ failure, fallback,
                                           PERL_FORK_EXIT_SUB_FAILED);
        S_fork_wrap_failure(aTHX_ &exception, text ? text : failure,
                            FORK_SUB_BODY, body, 0);
        die_and_exit_fallback(exception, PERL_FORK_EXIT_SUB_FAILED,
                              PERL_DIE_AND_EXIT_SEEN, fallback);
    }
    NOT_REACHED; /* NOTREACHED */
}

/* $child->_attach($args, $callback): keep fork_sub's data and callback on
 * the record. */
XS(XS_XPerl_Fork_Process__attach);
XS(XS_XPerl_Fork_Process__attach)
{
    dXSARGS;
    struct perl_fork_child *rec;

    if (items != 3)
        croak_xs_usage(cv, "process, args, callback");
    rec = S_fork_child_arg(aTHX_ ST(0), cv_name(cv, NULL, 0));
    SvREFCNT_dec(rec->args);
    rec->args = SvOK(ST(1)) ? newSVsv(ST(1)) : NULL;
    SvREFCNT_dec(rec->callback);
    rec->callback = SvOK(ST(2)) ? newSVsv(ST(2)) : NULL;
    XSRETURN_EMPTY;
}

/* $child->_take_callback: remove fork_sub's callback from the record and
 * return it, so that it runs once, or undef. */
XS(XS_XPerl_Fork_Process__take_callback);
XS(XS_XPerl_Fork_Process__take_callback)
{
    dXSARGS;
    struct perl_fork_child *rec;

    if (items != 1)
        croak_xs_usage(cv, "process");
    rec = S_fork_child_arg(aTHX_ ST(0), cv_name(cv, NULL, 0));
    if (!rec->callback)
        XSRETURN_UNDEF;
    ST(0) = sv_2mortal(rec->callback);
    rec->callback = NULL;
    XSRETURN(1);
}

/* Sleep for up to ms milliseconds, or less if a signal arrives. */
static void
S_fork_nap(int ms)
{
#ifdef WIN32
    Sleep((DWORD)ms);
#else
    struct timeval tv;

    tv.tv_sec = ms / 1000;
    tv.tv_usec = (ms % 1000) * 1000;
    (void)select(0, NULL, NULL, NULL, &tv);
#endif
}

/* The longest a wait sleeps without a pidfd before it looks again, in
 * milliseconds, in case a SIGCHLD went elsewhere. */
#define FORK_WAIT_SLICE_MS  1000

#if defined(SIGCHLD) && defined(HAS_SIGACTION) && defined(I_POLL) \
 && !defined(WIN32)
#  define PERL_FORK_SELF_PIPE


/* While a wait without pidfds sleeps, SIGCHLD writes a byte to this pipe,
 * then calls whatever handler was installed before, which is put back when
 * the wait ends. The handler is process-wide, so one wait at a time uses
 * it; another thread's wait meanwhile sleeps in bounded slices. */
static int S_fork_chld_pipe[2] = { -1, -1 };
static struct sigaction S_fork_chld_old;
static bool S_fork_chld_busy;

static void
S_fork_chld_handler(int sig
#  ifdef SA_SIGINFO
                    , siginfo_t *info, void *uap
#  endif
                    )
{
    const int saved = errno;
    const char byte = 0;

    if (S_fork_chld_pipe[1] >= 0)
        (void)!write(S_fork_chld_pipe[1], &byte, 1);
#  ifdef SA_SIGINFO
    if (S_fork_chld_old.sa_flags & SA_SIGINFO) {
        if (S_fork_chld_old.sa_sigaction)
            S_fork_chld_old.sa_sigaction(sig, info, uap);
    }
    else
#  endif
    if (S_fork_chld_old.sa_handler != SIG_DFL
        && S_fork_chld_old.sa_handler != SIG_IGN)
        S_fork_chld_old.sa_handler(sig);
    errno = saved;
}

/* Wait up to ms milliseconds, or forever if ms is negative, for SIGCHLD
 * while any of the n records in recs is running. Returns -1 if the pipe
 * could not be used, else whether anything happened. */
static int
S_fork_wait_self_pipe(pTHX_ struct perl_fork_child **recs, Size_t n, int ms)
{
    struct sigaction act;
    struct pollfd pfd;
    bool claimed = FALSE;
    int result = -1;
    Size_t i;

    OP_REFCNT_LOCK;
    if (!S_fork_chld_busy)
        S_fork_chld_busy = claimed = TRUE;
    OP_REFCNT_UNLOCK;
    if (!claimed)
        return -1;

    if (sigaction(SIGCHLD, NULL, &S_fork_chld_old) != 0
        || S_fork_chld_old.sa_handler == SIG_IGN
        || PerlProc_pipe_cloexec(S_fork_chld_pipe) != 0)
    {
        /* With SIGCHLD ignored the kernel discards every status, and
         * installing a handler would stop it doing so. */
        goto release;
    }
    (void)fcntl(S_fork_chld_pipe[0], F_SETFL, O_NONBLOCK);
    (void)fcntl(S_fork_chld_pipe[1], F_SETFL, O_NONBLOCK);

    Zero(&act, 1, struct sigaction);
    act.sa_mask = S_fork_chld_old.sa_mask;
#  ifdef SA_SIGINFO
    act.sa_sigaction = S_fork_chld_handler;
    act.sa_flags = SA_SIGINFO;
#  else
    act.sa_handler = S_fork_chld_handler;
#  endif
    act.sa_flags |= S_fork_chld_old.sa_flags & (SA_RESTART | SA_NOCLDSTOP);
    if (sigaction(SIGCHLD, &act, NULL) != 0)
        goto close;

    /* A child that ended before the handler was in place sent its signal
     * already. */
    result = 0;
    for (i = 0; i < n; i++)
        if (S_fork_child_probe(aTHX_ recs[i]) != FORK_PROBE_RUNNING) {
            result = 1;
            break;
        }
    if (!result) {
        pfd.fd = S_fork_chld_pipe[0];
        pfd.events = POLLIN;
        pfd.revents = 0;
        if (ms < 0 || ms > FORK_WAIT_SLICE_MS)
            ms = FORK_WAIT_SLICE_MS;
        result = poll(&pfd, 1, ms) != 0;
    }

    (void)sigaction(SIGCHLD, &S_fork_chld_old, NULL);
  close:
    PerlLIO_close(S_fork_chld_pipe[0]);
    PerlLIO_close(S_fork_chld_pipe[1]);
    S_fork_chld_pipe[0] = S_fork_chld_pipe[1] = -1;
  release:
    OP_REFCNT_LOCK;
    S_fork_chld_busy = FALSE;
    OP_REFCNT_UNLOCK;
    return result;
}
#endif

/* XPerl::Fork::_wait_any($pool, $timeout, $pidfds = 1): sleep until a
 * running member of the pool may have ended, a signal arrives, or $timeout
 * seconds pass; undef waits without a limit. On Linux, when every running
 * member holds a pidfd, it polls them, which needs no signal handler.
 * Elsewhere it watches SIGCHLD through a self-pipe, in bounded slices,
 * and without either it sleeps in short slices. $pidfds false skips the
 * pidfds, for tests. Returns true if a member may have ended, false if
 * none is running or the time ran out. */
XS(XS_XPerl_Fork__wait_any);
XS(XS_XPerl_Fork__wait_any)
{
    dXSARGS;
    SV * const function = newSVpvs_flags("XPerl::Fork::wait_for_children",
                                         SVs_TEMP);
    AV *pool;
    struct perl_fork_child **recs;
    Size_t n = 0;
    Size_t i;
    bool pidfds = TRUE;
    int ms = -1;
    int result = -1;

    if (items < 2 || items > 3 || !SvROK(ST(0))
        || SvTYPE(SvRV(ST(0))) != SVt_PVAV)
        croak_xs_usage(cv, "pool, timeout, pidfds = 1");
    pool = MUTABLE_AV(SvRV(ST(0)));
    if (SvOK(ST(1))) {
        const NV seconds = SvNV(ST(1));

        ms = seconds <= 0 ? 0
           : seconds >= (NV)(I32_MAX / 1000) ? I32_MAX
           : (int)(seconds * 1000 + 0.999);
    }
    if (items > 2)
        pidfds = SvTRUE(ST(2));

    Newx(recs, av_count(pool) + 1, struct perl_fork_child *);
    SAVEFREEPV(recs);
    for (i = 0; i < av_count(pool); i++) {
        SV ** const svp = av_fetch(pool, i, FALSE);
        struct perl_fork_child * const rec =
            S_fork_child_arg(aTHX_ svp ? *svp : &PL_sv_undef, function);

        if (S_fork_child_ours(aTHX_ rec)
            && !(rec->flags & FORK_CHILD_COMPLETE)
            && (rec->flags & FORK_CHILD_IN_TABLE))
            recs[n++] = rec;
    }
    if (!n)
        XSRETURN_NO;

#ifdef PERL_FORK_PIDFD
    if (pidfds) {
        struct pollfd *pfds;

        Newx(pfds, n, struct pollfd);
        SAVEFREEPV(pfds);
        for (i = 0; i < n; i++) {
            if (!S_fork_pidfd_held(aTHX_ recs[i]))
                break;
            pfds[i].fd = recs[i]->pidfd;
            pfds[i].events = POLLIN;
            pfds[i].revents = 0;
        }
        if (i == n) {
            const int r = poll(pfds, (nfds_t)n, ms);

            result = r > 0;
        }
    }
#else
    PERL_UNUSED_VAR(pidfds);
#endif
#ifdef PERL_FORK_SELF_PIPE
    if (result < 0)
        result = S_fork_wait_self_pipe(aTHX_ recs, n, ms);
#endif
    if (result < 0) {
        /* No way to be told: look again soon. */
        S_fork_nap(ms < 0 || ms > 50 ? 50 : ms);
        result = 1;
    }
    ST(0) = boolSV(result);
    XSRETURN(1);
}

/* $child->_pidfd_dup: a close-on-exec duplicate of the record's pidfd, for
 * an event loop to watch while the child runs, or undef when the record
 * holds none. The caller owns the duplicate. Watching a duplicate rather
 * than the record's own descriptor means the record can close its copy on
 * completion, as it always does, without pulling it out from under a
 * loop that is still registered on it. Readiness only says the child has
 * ended: the caller still waits through the record, so the status and
 * the exit hooks go where every other wait sends them. */
XS(XS_XPerl_Fork_Process__pidfd_dup);
XS(XS_XPerl_Fork_Process__pidfd_dup)
{
    dXSARGS;
    struct perl_fork_child *rec;

    if (items != 1)
        croak_xs_usage(cv, "process");
    rec = S_fork_child_arg(aTHX_ ST(0), cv_name(cv, NULL, 0));

#ifdef PERL_FORK_PIDFD
    if (S_fork_child_ours(aTHX_ rec)
        && !(rec->flags & FORK_CHILD_COMPLETE)
        && S_fork_pidfd_held(aTHX_ rec)) {
        const int fd = fcntl(rec->pidfd, F_DUPFD_CLOEXEC, 0);

        if (fd >= 0) {
            ST(0) = sv_2mortal(newSViv(fd));
            XSRETURN(1);
        }
    }
#else
    PERL_UNUSED_VAR(rec);
#endif
    XSRETURN_UNDEF;
}

/* The overloads of XPerl::Fork::Process: an object reads as its PID, as a
 * number and as a string, so code written for wait and waitpid returning
 * PIDs keeps working. The PID is read from the referent's integer value,
 * which a copy without the record keeps. */
XS(XS_XPerl_Fork_Process_as_pid);
XS(XS_XPerl_Fork_Process_as_pid)
{
    dXSARGS;
    dXSI32;
    SV * const self = items ? ST(0) : &PL_sv_undef;
    IV pid = 0;

    if (SvROK(self) && SvIOK(SvRV(self)))
        pid = SvIVX(SvRV(self));
    ST(0) = ix ? sv_2mortal(newSVpvf("%" IVdf, pid))
               : sv_2mortal(newSViv(pid));
    XSRETURN(1);
}

/* The placeholder overload.pm installs as the "()" and "((" methods. */
XS(XS_XPerl_Fork_Process_nil);
XS(XS_XPerl_Fork_Process_nil)
{
    dXSARGS;
    PERL_UNUSED_VAR(items);
    XSRETURN_EMPTY;
}

/* XPerl::Fork::at_fork(prepare => ..., parent => ..., child => ...,
 * exit => ..., permanent => BOOL): register hooks, returning a guard that
 * deregisters them. With permanent, the hooks stay for the life of the
 * interpreter and there is no guard. Void context without it is an error
 * rather than a permanent registration, as the context of a call inside a
 * wrapper sub depends on how the wrapper is called. */
XS(XS_XPerl_Fork_at_fork);
XS(XS_XPerl_Fork_at_fork)
{
    dXSARGS;
    AV *slots;
    I32 i;
    bool permanent = FALSE;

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

        if (len == 9 && memEQ(name, "permanent", 9)) {
            permanent = SvTRUE(value);
            continue;
        }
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

    /* Checked before anything is registered. */
    if (!permanent && GIMME_V == G_VOID)
        PERL_THROW_ERROR_FORK_AT_FORK_VOID_CONTEXT();

    av_store(slots, FORK_SLOT_SEQ, newSVuv(++PL_registration_seq));
    if (!PL_fork_hooks)
        PL_fork_hooks = newAV();
    av_push(PL_fork_hooks, newRV_inc(MUTABLE_SV(slots)));

    if (permanent)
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
    /* Publish the record before any signal handler can run and reap the
     * child. */
    if (childpid > 0)
        (void)fork_child_publish(childpid, PERL_FORK_KIND_FORK_FOR_EXEC, -1);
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
        fork_children_detach();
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

/* XPerl::Fork::EXIT_CHILD_HOOK_FAILED() and EXIT_SUB_FAILED(). XSUBs
 * rather than constant subs, which B::Deparse would emit into every
 * program it deparses. */
XS(XS_XPerl_Fork_EXIT_CHILD_HOOK_FAILED);
XS(XS_XPerl_Fork_EXIT_CHILD_HOOK_FAILED)
{
    dXSARGS;
    dXSI32;

    if (items)
        croak_xs_usage(cv, "");
    XSRETURN_IV(ix ? PERL_FORK_EXIT_SUB_FAILED
                   : PERL_FORK_EXIT_CHILD_HOOK_FAILED);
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
    newXS_flags("XPerl::Fork::reap", XS_XPerl_Fork_reap, file, NULL, 0);
    newXS_flags("XPerl::Fork::children", XS_XPerl_Fork_children, file, "",
                0);
    newXS_flags("XPerl::Fork::child", XS_XPerl_Fork_child, file, "$", 0);
    newXS_flags("XPerl::Fork::report_exit", XS_XPerl_Fork_report_exit, file,
                "$$", 0);

    {
        int ix;

        for (ix = 0; ix < FORK_PROC_ACCESSORS; ix++) {
            SV * const name = newSVpvf("XPerl::Fork::Process::%s",
                                       S_fork_proc_accessors[ix]);
            CV * const accessor = newXS_flags(SvPVX(name),
                XS_XPerl_Fork_Process_accessor, file, "$", 0);

            CvXSUBANY(accessor).any_i32 = ix;
            SvREFCNT_dec_NN(name);
        }
    }

    newXS_flags("XPerl::Fork::Process::kill", XS_XPerl_Fork_Process_kill,
                file, NULL, 0);
    newXS_flags("XPerl::Fork::Process::on_exit",
                XS_XPerl_Fork_Process_on_exit, file, NULL, 0);
    {
        CV *waiter = newXS_flags("XPerl::Fork::Process::wait",
                                 XS_XPerl_Fork_Process_wait, file, NULL, 0);

        CvXSUBANY(waiter).any_i32 = 0;
        waiter = newXS_flags("XPerl::Fork::Process::try_wait",
                             XS_XPerl_Fork_Process_wait, file, NULL, 0);
        CvXSUBANY(waiter).any_i32 = 1;
    }

    CvXSUBANY(newXS_flags("XPerl::Fork::EXIT_SUB_FAILED",
                          XS_XPerl_Fork_EXIT_CHILD_HOOK_FAILED, file, "",
                          0)).any_i32 = 1;
    newXS_flags("XPerl::Fork::_wait_options", XS_XPerl_Fork__options, file,
                NULL, 0);
    CvXSUBANY(newXS_flags("XPerl::Fork::_fork_sub_options",
                          XS_XPerl_Fork__options, file, NULL, 0)).any_i32 = 1;
    newXS_flags("XPerl::Fork::_run_body", XS_XPerl_Fork__run_body, file,
                NULL, 0);
    newXS_flags("XPerl::Fork::_wait_any", XS_XPerl_Fork__wait_any, file,
                NULL, 0);
    newXS_flags("XPerl::Fork::Process::_attach",
                XS_XPerl_Fork_Process__attach, file, NULL, 0);
    newXS_flags("XPerl::Fork::Process::_pidfd_dup",
                XS_XPerl_Fork_Process__pidfd_dup, file, NULL, 0);
    newXS_flags("XPerl::Fork::Process::_take_callback",
                XS_XPerl_Fork_Process__take_callback, file, NULL, 0);

    /* Overloading, as "use overload '0+' => ..., '""' => ...,
     * fallback => 1" would set it up. */
    {
        HV * const stash = gv_stashpvs("XPerl::Fork::Process", GV_ADD);
        CV *as_pid;
        GV *fallback;

        newXS_flags("XPerl::Fork::Process::((", XS_XPerl_Fork_Process_nil,
                    file, NULL, 0);
        newXS_flags("XPerl::Fork::Process::()", XS_XPerl_Fork_Process_nil,
                    file, NULL, 0);
        fallback = gv_fetchpvs("XPerl::Fork::Process::()", GV_ADD, SVt_PV);
        sv_setsv(GvSVn(fallback), &PL_sv_yes);
        as_pid = newXS_flags("XPerl::Fork::Process::(0+",
                             XS_XPerl_Fork_Process_as_pid, file, NULL, 0);
        CvXSUBANY(as_pid).any_i32 = 0;
        as_pid = newXS_flags("XPerl::Fork::Process::(\"\"",
                             XS_XPerl_Fork_Process_as_pid, file, NULL, 0);
        CvXSUBANY(as_pid).any_i32 = 1;
        HvOVERLOAD_on(stash);
    }
}

