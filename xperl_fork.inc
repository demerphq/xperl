/*    xperl_fork.inc
 *
 *    Copyright (C) 2026 by Larry Wall and others
 *
 *    You may distribute under the terms of either the GNU General Public
 *    License or the Artistic License, as specified in the README file.
 *
 * Fork hooks, included by pp_sys.c.
 *
 * Hooks run around every Perl fork: prepare in the parent before it,
 * parent in the parent after it, and child in the child after it. They
 * come from two places. Package subs named FORK_PREPARE, FORK_PARENT and
 * FORK_CHILD are found through the sub name index (sub_index_cvs() in
 * gv.c), and XPerl::Fork::at_fork() registers code references. Package
 * subs count as registered before every at_fork registration. Prepare
 * hooks run in reverse registration order and the others in registration
 * order, as with pthread_atfork().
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

/* A fork attempt's hooks are snapshotted once, by fork_prepare_hooks(),
 * and the same snapshot serves the parent and child hooks, so a hook
 * registered or removed by another hook takes part only from the next
 * fork. The snapshot is a mortal AV with two slots per hook kind: the
 * CVs in registration order, and in parallel the key of the
 * registration each CV came from. The key is the package for a package
 * sub and the slots AV for an at_fork registration, so a prepare hook
 * can be paired with its parent hook when a fork is abandoned. */
#define FORK_SNAP_CVS(kind)  ((kind) * 2)
#define FORK_SNAP_KEYS(kind) ((kind) * 2 + 1)
#define FORK_SNAP_SLOTS      (FORK_HOOK_EXIT * 2)

static AV *
S_fork_snap_av(pTHX_ AV *snap, int slot)
{
    return MUTABLE_AV(AvARRAY(snap)[slot]);
}

/* Fill the snapshot's slots for one hook kind: the package subs first,
 * then the at_fork registrations. */
static void
S_fork_snap_kind(pTHX_ AV *snap, int kind)
{
    AV * const keys = newAV();
    AV * const hooks = sub_index_cvs(S_fork_hook_kinds[kind].index_id, keys);
    SSize_t i;

    SvREFCNT_inc_simple_void_NN(hooks);
    av_store(snap, FORK_SNAP_CVS(kind), MUTABLE_SV(hooks));
    av_store(snap, FORK_SNAP_KEYS(kind), MUTABLE_SV(keys));

    if (!PL_fork_hooks)
        return;

    for (i = 0; i <= av_top_index(PL_fork_hooks); i++) {
        SV ** const entry = av_fetch(PL_fork_hooks, i, FALSE);
        SV **slot;

        if (!entry || !SvROK(*entry))
            continue;
        slot = av_fetch(MUTABLE_AV(SvRV(*entry)), kind, FALSE);
        if (slot && SvROK(*slot)) {
            av_push_simple(hooks, SvREFCNT_inc_simple_NN(SvRV(*slot)));
            av_push_simple(keys, SvREFCNT_inc_simple_NN(SvRV(*entry)));
        }
    }
}

static AV *
S_fork_snapshot(pTHX)
{
    AV * const snap = MUTABLE_AV(sv_2mortal(MUTABLE_SV(newAV())));
    int kind;

    av_extend(snap, FORK_SNAP_SLOTS - 1);
    for (kind = FORK_HOOK_PREPARE; kind <= FORK_HOOK_CHILD; kind++)
        S_fork_snap_kind(aTHX_ snap, kind);
    return snap;
}

static bool
S_fork_key_in(pTHX_ AV *keys, SSize_t last, SV *key)
{
    SSize_t i;

    for (i = 0; i <= last; i++)
        if (AvARRAY(keys)[i] == key)
            return TRUE;
    return FALSE;
}

/* Call one hook with an optional argument, contained by
 * call_sv_contained(): loop control and goto cannot leave the hook.
 *
 * The hook runs inside an eval with $@ localized, and the exception it
 * threw is returned as a mortal, or NULL if it returned normally; $@ is
 * left as it was. errno is preserved, so $! still describes the fork. If
 * exited is not NULL, an exit in the hook sets *exited instead of ending
 * the program; see call_sv_contained() for what the caller may then do. */
static SV *
S_fork_call_hook(pTHX_ CV *cv, SV *arg, bool *exited)
{
    SV *failure = NULL;
    SV *args[1];
    dSAVE_ERRNO;

    args[0] = arg;

    ENTER;
    SAVETMPS;
    save_scalar(PL_errgv);

    (void)call_sv_contained(MUTABLE_SV(cv), G_VOID | G_DISCARD | G_EVAL,
                            args, arg ? 1 : 0, exited);
    if (exited && *exited)
        return NULL;
    if (SvTRUE(ERRSV))
        failure = newSVsv(SvROK(PERL_ERROR_OBJ) ? PERL_ERROR_OBJ : ERRSV);

    FREETMPS;
    LEAVE;
    RESTORE_ERRNO;

    return failure ? sv_2mortal(failure) : NULL;
}

/* Append a failed hook's exception to the exception in slot, wrapped in a
 * diagnostic that names the hook: the failure's diagnostics become the
 * contents of the new one. */
static void
S_fork_wrap_failure(pTHX_ SV **slot, SV *failure, int kind, CV *cv, IV pid)
{
    const SSize_t first = *slot
        ? Perl_diag_exception_message_count(aTHX_ slot) : 0;
    SV * const hook = cv_name(cv, NULL, 0);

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

/* Run the parent hooks of a snapshot. When the fork was abandoned, only
 * the registrations that finished preparing take part: those named in
 * skip_keys[0 .. skip_last] had a prepare hook that died or never ran.
 * A registration without a prepare hook counts as prepared. */
static SV *
S_fork_run_parent_hooks(pTHX_ AV *snap, Pid_t pid, bool forked,
                        AV *skip_keys, SSize_t skip_last)
{
    AV * const hooks = S_fork_snap_av(aTHX_ snap, FORK_SNAP_CVS(FORK_HOOK_PARENT));
    AV * const keys = S_fork_snap_av(aTHX_ snap, FORK_SNAP_KEYS(FORK_HOOK_PARENT));
    SV * const arg = forked ? sv_2mortal(newSViv((IV)pid)) : &PL_sv_undef;
    AV * const warnings = MUTABLE_AV(sv_2mortal(MUTABLE_SV(newAV())));
    SV *exception = NULL;
    SSize_t i;
    dSAVE_ERRNO;

    for (i = 0; i <= av_top_index(hooks); i++) {
        CV * const cv = MUTABLE_CV(AvARRAY(hooks)[i]);
        SV *failure;

        if (skip_keys && S_fork_key_in(aTHX_ skip_keys, skip_last,
                                       AvARRAY(keys)[i]))
            continue;
        failure = S_fork_call_hook(aTHX_ cv, arg, NULL);
        if (!failure)
            continue;

        av_push_simple(warnings, SvREFCNT_inc_simple_NN(MUTABLE_SV(cv)));
        /* Render the failure now: wrapping it below adds to the same
         * exception object. */
        {
            SV * const text = newSVpvf("%" SVf, SVfARG(failure));

            while (SvCUR(text) && SvPVX(text)[SvCUR(text) - 1] == '\n')
                SvCUR_set(text, SvCUR(text) - 1);
            av_push_simple(warnings, text);
        }
        if (forked)
            S_fork_wrap_failure(aTHX_ &exception, failure, FORK_HOOK_PARENT,
                                cv, (IV)pid);
    }

    /* Warn only once every hook has run: a fatal warning must not stop
     * the remaining hooks. */
    for (i = 0; i < av_top_index(warnings); i += 2) {
        SV * const hook = cv_name(MUTABLE_CV(AvARRAY(warnings)[i]), NULL, 0);
        SV * const failure = AvARRAY(warnings)[i + 1];

        if (forked)
            PERL_WARN_WARNING_MISC_FORK_PARENT_HOOK_FAILED(hook, (IV)pid,
                                                           failure);
        else
            PERL_WARN_WARNING_MISC_FORK_PARENT_HOOK_FAILED_UNWINDING(hook,
                                                                     failure);
    }

    RESTORE_ERRNO;

    /* The exception is the first failure, which is already mortal, with
     * the later ones appended to it. */
    return exception;
}

AV *
Perl_fork_prepare_hooks(pTHX)
{
    AV * const snap = S_fork_snapshot(aTHX);
    AV * const hooks = S_fork_snap_av(aTHX_ snap, FORK_SNAP_CVS(FORK_HOOK_PREPARE));
    AV * const keys = S_fork_snap_av(aTHX_ snap, FORK_SNAP_KEYS(FORK_HOOK_PREPARE));
    SSize_t i;

    for (i = av_top_index(hooks); i >= 0; i--) {
        SV *failure = S_fork_call_hook(aTHX_ MUTABLE_CV(AvARRAY(hooks)[i]),
                                       NULL, NULL);

        if (!failure)
            continue;

        /* The hooks at 0 .. i have not prepared: this one died, and the
         * earlier registrations have not run yet. */
        (void)S_fork_run_parent_hooks(aTHX_ snap, 0, FALSE, keys, i);
        if (sv_is_xperl_exception(failure))
            Perl_diag_throw_exception_slot(aTHX_ &failure);
        croak_sv(failure);
    }
    return snap;
}

SV *
Perl_fork_parent_hooks(pTHX_ AV *hooks, Pid_t pid, bool forked)
{
    PERL_ARGS_ASSERT_FORK_PARENT_HOOKS;

    return S_fork_run_parent_hooks(aTHX_ hooks, pid, forked, NULL, -1);
}

/* A child hook called exit. The child ends as exit asked, but with
 * _exit(): its END blocks and destructors belong to the parent. */
static void
S_fork_child_exit(pTHX)
{
    const int status = STATUS_EXIT;

#if defined(WIN32) && defined(USE_ITHREADS) && defined(PERL_IMPLICIT_SYS)
    /* A pseudo-process is a thread; _exit() would end them all. */
    my_exit((U32)status);
#else
    PERL_FLUSHALL_FOR_CHILD;
    PerlProc__exit(status);
#endif
    NOT_REACHED;
}

void
Perl_fork_child_hooks(pTHX_ AV *snap)
{
    AV *hooks;
    SSize_t i;

    if (!snap)
        snap = S_fork_snapshot(aTHX);
    hooks = S_fork_snap_av(aTHX_ snap, FORK_SNAP_CVS(FORK_HOOK_CHILD));

    for (i = 0; i <= av_top_index(hooks); i++) {
        CV * const cv = MUTABLE_CV(AvARRAY(hooks)[i]);
        bool exited;
        SV * const failure = S_fork_call_hook(aTHX_ cv, NULL, &exited);

        if (exited)
            S_fork_child_exit(aTHX);
        if (failure) {
            SV *exception = NULL;

            S_fork_wrap_failure(aTHX_ &exception, failure, FORK_HOOK_CHILD,
                                cv, 0);
            die_and_exit(exception, PERL_FORK_EXIT_CHILD_HOOK_FAILED, 0);
        }
    }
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
    av_fill(slots, FORK_HOOK_KINDS - 1);

    for (i = 0; i < items; i += 2) {
        SV * const key = ST(i);
        SV * const value = ST(i + 1);
        STRLEN len;
        const char * const name = SvPV_const(key, len);
        int kind;

        for (kind = 0; kind < FORK_HOOK_KINDS; kind++)
            if (memEQ(name, S_fork_hook_kinds[kind].name, len)
                && len == S_fork_hook_kinds[kind].len)
                break;
        if (kind == FORK_HOOK_KINDS)
            PERL_THROW_ERROR_FORK_HOOK_KIND_UNKNOWN(key);

        if (!SvOK(value))
            continue;
        if (!SvROK(value) || SvTYPE(SvRV(value)) != SVt_PVCV)
            PERL_THROW_ERROR_FORK_HOOK_NOT_CODE(key);
        av_store(slots, kind, newRV_inc(SvRV(value)));
    }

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

/* Dropping the guard removes its registration. */
XS(XS_XPerl_Fork_Hook_DESTROY);
XS(XS_XPerl_Fork_Hook_DESTROY)
{
    dXSARGS;
    SV *inner;
    SSize_t i;

    if (items != 1)
        croak_xs_usage(cv, "guard");
    if (!PL_fork_hooks || !SvROK(ST(0)))
        XSRETURN_EMPTY;
    inner = SvRV(ST(0));
    if (!SvROK(inner))
        XSRETURN_EMPTY;

    for (i = 0; i <= av_top_index(PL_fork_hooks); i++) {
        SV ** const entry = av_fetch(PL_fork_hooks, i, FALSE);

        if (entry && SvROK(*entry) && SvRV(*entry) == SvRV(inner)) {
            SV ** const svp = AvARRAY(PL_fork_hooks);
            SV * const gone = svp[i];

            Move(svp + i + 1, svp + i, AvFILLp(PL_fork_hooks) - i, SV *);
            svp[AvFILLp(PL_fork_hooks)] = NULL;
            AvFILLp(PL_fork_hooks)--;
            SvREFCNT_dec(gone);
            break;
        }
    }
    XSRETURN_EMPTY;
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
    static const char file[] = __FILE__;

    newXS_flags("XPerl::Fork::at_fork", XS_XPerl_Fork_at_fork, file, NULL, 0);
    newXS_flags("XPerl::Fork::Hook::DESTROY", XS_XPerl_Fork_Hook_DESTROY,
                file, "$", 0);
    newXS_flags("XPerl::Fork::EXIT_CHILD_HOOK_FAILED",
                XS_XPerl_Fork_EXIT_CHILD_HOOK_FAILED, file, "", 0);
}

