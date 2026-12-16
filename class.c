/*    class.c
 *
 *    Copyright (C) 2022 by Paul Evans and others
 *
 *    You may distribute under the terms of either the GNU General Public
 *    License or the Artistic License, as specified in the README file.
 *
 */

/*
 *      I ought to be thy Adam, but I am rather the fallen angel.
 *              --The Creature
 *
 *     [Chapter X of _Frankenstein_]
 */

/* This file contains the code that implements perl's new `use feature 'class'`
 * object model
 */

#include "EXTERN.h"
#define PERL_IN_CLASS_C
#include "perl.h"

#include "XSUB.h"
#include "class.h"

static OP *S_find_op_methstart(pTHX_ OP *o);
#define find_op_methstart(o)  S_find_op_methstart(aTHX_ o)
static PADOFFSET S_class_own_field_base(pTHX_ HV *stash);
static PADOFFSET S_class_own_field_count(pTHX_ HV *stash);
#define class_own_field_count(stash) S_class_own_field_count(aTHX_ stash)

static void
Perl_class_xs_throw_missing_required_constructor_parameter(pTHX_ CV *cv)
{
    dXSARGS;

    if (items != 2)
        croak_xs_usage(cv, "class_name, parameter");

    PERL_THROW_ERROR_OBJECT_CONSTRUCTOR_REQUIRED_PARAMETER_MISSING(ST(1), ST(0));
    NOT_REACHED;
}

static OP *
Perl_class_missing_required_constructor_parameter_op(pTHX_ SV *class_name,
                                             SV *parameter,
                                             CV **throw_xsub)
{
    if (!*throw_xsub)
        *throw_xsub = newXS_flags(NULL,
            Perl_class_xs_throw_missing_required_constructor_parameter,
            __FILE__, NULL, 0);
    else
        SvREFCNT_inc_simple_NN((SV *)*throw_xsub);

    return newLISTOPn(OP_ENTERSUB, OPf_WANT_VOID|OPf_STACKED,
        newSVOP(OP_CONST, 0, SvREFCNT_inc(class_name)),
        newSVOP(OP_CONST, 0, SvREFCNT_inc(parameter)),
        newSVOP(OP_CONST, 0, (SV *)*throw_xsub),
        NULL);
}

static const MGVTBL S_class_cv_context_vtbl = {0};

/* The token owns a scalar containing a weak stash reference. Copies share
 * that scalar, so copying the token cannot strengthen the stash reference.
 * A token whose stash has expired remains distinct from an unbound pad. */
static SV *
S_class_owner_token(pTHX_ HV *owner)
{
    SV *weak = newRV_inc((SV *)owner);
    sv_rvweaken(weak);
    return newRV_noinc(weak);
}

static HV *
S_class_owner_stash(SV *token)
{
    if(!token || !SvROK(token) || !SvROK(SvRV(token))
            || SvTYPE(SvRV(SvRV(token))) != SVt_PVHV)
        return NULL;
    return (HV *)SvRV(SvRV(token));
}

/* Async methods publish an XS task factory. Field bindings and closure
 * storage belong to its Perl body, which class composition must inspect. */
static CV *
S_class_method_body(CV *cv)
{
    if (CvISXSUB(cv) && CvASYNC(cv) && CvREFCOUNTED_ANYSV(cv))
        return MUTABLE_CV(CvXSUBANY(cv).any_sv);
    return cv;
}
#define method_body(cv) S_class_method_body(cv)

static CV *
S_class_finish_method_clone(pTHX_ CV *source, CV *body)
{
    if (method_body(source) == source)
        return body;
    if (CvLEXICAL(source)) {
        CV * const factory = MUTABLE_CV(newSV_type(SVt_PVCV));
        async_lexical_factory(factory, body);
        SvREFCNT_dec_NN(body);
        return factory;
    }
    SV * const reference = async_wrap(body);
    CV * const factory = MUTABLE_CV(SvREFCNT_inc_simple_NN(SvRV(reference)));
    SvREFCNT_dec_NN(body);
    return factory;
}

/* Clone a role CV and store a fieldix offset in its pad for composition.
 * The clone gets its own padlist (via cv_clone) and shares the optree
 * (via OpREFCNT). The offset is stored in pad slot PADIX_ROLE_OFFSET,
 * read by pp_methstart and pp_initfield at runtime. */
static CV *
S_cv_clone_with_field_offset(pTHX_ CV *proto, PADOFFSET offset, HV *owner)
{
    CV *cv = cv_clone(method_body(proto));
    PAD *pad1 = PadlistARRAY(CvPADLIST(cv))[1];
    sv_setuv(PadARRAY(pad1)[PADIX_ROLE_OFFSET], offset);
    SV *token = S_class_owner_token(aTHX_ owner);
    sv_setsv(PadARRAY(pad1)[PADIX_FIELD_OWNER], token);
    /* Execution pads are cleared during recursion and interpreter cloning.
     * Keep permanent composition identity on the CV as well. */
    sv_magicext((SV *)cv, token, PERL_MAGIC_ext,
        &S_class_cv_context_vtbl, NULL, 0);
    SvREFCNT_dec_NN(token);
    return S_class_finish_method_clone(aTHX_ proto, cv);
}
#define cv_clone_with_field_offset(proto, offset, owner) \
    S_cv_clone_with_field_offset(aTHX_ proto, offset, owner)

static PADOFFSET
S_cv_field_offset(pTHX_ CV *cv)
{
    cv = method_body(cv);
    PAD *pad1 = PadlistARRAY(CvPADLIST(cv))[1];
    SV *offset = PadARRAY(pad1)[PADIX_ROLE_OFFSET];
    return SvOK(offset) ? SvUV(offset) : 0;
}
#define cv_field_offset(cv) S_cv_field_offset(aTHX_ cv)

static CV *
S_stash_method_cv(pTHX_ HV *stash, SV *name)
{
    HE *he = hv_fetch_ent(stash, name, 0, 0);
    SV *entry;

    if(!he)
        return NULL;
    entry = HeVAL(he);

    if(SvTYPE(entry) == SVt_PVGV && isGV_with_GP(entry))
        return GvCV((GV *)entry);
    if(SvROK(entry) && SvTYPE(SvRV(entry)) == SVt_PVCV)
        return (CV *)SvRV(entry);
    return NULL;
}
#define stash_method_cv(stash, name) S_stash_method_cv(aTHX_ stash, name)

void
Perl_croak_kw_unless_class(pTHX_ const char *kw)
{
    PERL_ARGS_ASSERT_CROAK_KW_UNLESS_CLASS;

    if(!HvSTASH_IS_CLASS_OR_ROLE(PL_curstash))
        PERL_THROW_ERROR_OBJECT_DEFINITION_CLASS_OR_ROLE_CONTEXT_REQUIRED(kw);
}

#define newSVobject(fieldcount)  Perl_newSVobject(aTHX_ fieldcount)
SV *
Perl_newSVobject(pTHX_ Size_t fieldcount)
{
    SV *sv = newSV_type(SVt_PVOBJ);

    if (fieldcount) {
        ObjectMAXFIELD(sv) = fieldcount - 1;
        Newx(ObjectFIELDS(sv), fieldcount, SV *);
        Zero(ObjectFIELDS(sv), fieldcount, SV *);
    }
#ifdef DEBUGGING
    else {
        assert(!ObjectFIELDS(sv));
        assert(ObjectMAXFIELD(sv) == -1);
    }
#endif
    return sv;
}

/* The public referent owns an internal class object. That object holds
 * the field vector and owns its package metadata without a blessing. */
SV *
Perl_class_storage(pTHX_ SV *self)
{
    PERL_ARGS_ASSERT_CLASS_STORAGE;
    if(!SvROK(self) || !SvOBJECT(SvRV(self)))
        return NULL;
    MAGIC *mg = SvMAGICAL(SvRV(self))
        ? mg_find(SvRV(self), PERL_MAGIC_class_storage) : NULL;
    return mg ? mg->mg_obj : NULL;
}

enum {
    CLASS_LAYOUT_PACKAGE,
    CLASS_LAYOUT_CLASSES,
    CLASS_LAYOUT_SHIFTS
};

static AV *
S_class_layout(pTHX_ SV *instance)
{
    return (AV *)mg_find(instance, PERL_MAGIC_class_storage)->mg_obj;
}

/* The position of a class in a layout's classes array, or -1.  Classes are
 * matched by stash identity, not name: a stash deleted and redeclared under
 * the same name must not bind its methods to an older layout.  The array
 * owns a reference to each stash, so an address cannot be recycled while the
 * layout exists, and cloning an interpreter remaps the stashes with the
 * array. */
static SSize_t
S_class_layout_index(AV *classes, const HV *owner)
{
    SV **array = AvARRAY(classes);
    for(SSize_t i = AvFILLp(classes); i >= 0; i--)
        if((const HV *)array[i] == owner)
            return i;
    return -1;
}

static bool
S_class_layout_shift(pTHX_ SV *instance, HV *owner, PADOFFSET *shift)
{
    AV *layout = S_class_layout(aTHX_ instance);
    /* The shifts are a packed PADOFFSET array parallel to the classes. */
    SSize_t i = S_class_layout_index(
        (AV *)AvARRAY(layout)[CLASS_LAYOUT_CLASSES], owner);
    if(i < 0)
        return FALSE;
    *shift = ((PADOFFSET *)SvPVX(AvARRAY(layout)[CLASS_LAYOUT_SHIFTS]))[i];
    return TRUE;
}

struct class_shape_iterator {
    PADNAMELIST *names;
    AV *roles;
    HV *view_role;     /* a role-qualified view, or NULL for a class view */
    const struct class_shape_view *view;
    PADOFFSET shift;
    PADOFFSET role_offset;
    SSize_t role;
    SSize_t next_name;
};

static bool S_class_role_offset(pTHX_ HV *consumer, HV *role, PADOFFSET *offset);

/* The most derived class in an object's layout that composes the role.
 * That class owns the role's field slots for this object. */
static HV *
S_class_role_consumer(pTHX_ SV *instance, HV *role)
{
    AV *classes = (AV *)AvARRAY(S_class_layout(aTHX_ instance))[CLASS_LAYOUT_CLASSES];
    for(SSize_t i = AvFILLp(classes); i >= 0; i--) {
        HV *consumer = (HV *)AvARRAY(classes)[i];
        PADOFFSET offset;
        if(S_class_role_offset(aTHX_ consumer, role, &offset))
            return consumer;
    }
    return NULL;
}

/* A role view contains the role's own fields and those of the roles it
 * composes, the way a class view contains its composed roles. */
static bool
S_class_role_in_view(HV *view_role, HV *role)
{
    if(!view_role || role == view_role)
        return TRUE;
    AV *roles = HvAUX(view_role)->xhv_class_roles;
    for(SSize_t i = 0; roles && i <= AvFILLp(roles); i++)
        if((HV *)AvARRAY(roles)[i] == role)
            return TRUE;
    return FALSE;
}

/* A :private field is part of a shape's view only if the pattern was
 * compiled within the lexical scope of the field's declaration. */
static bool
S_class_shape_private_visible(const struct class_shape_view *view,
                              const PADNAME *pn, HV *fieldstash)
{
    if (!view)
        return FALSE;
    const HEK *hek = HvNAME_HEK(fieldstash);
    if (!hek || (STRLEN)HEK_LEN(hek) != view->package_len
        || memNE(HEK_KEY(hek), view->package, view->package_len))
        return FALSE;
    for (U32 i = 0; i < view->count; i++)
        if (view->name_lens[i] == PadnameLEN(pn)
            && memEQ(view->names[i], PadnamePV(pn), PadnameLEN(pn)))
            return TRUE;
    return FALSE;
}

static bool
S_class_shape_begin(pTHX_ SV *instance, HV *stash,
                    const struct class_shape_view *view,
                    struct class_shape_iterator *it)
{
    if (!instance)
        return FALSE;
    it->view_role = NULL;
    it->view = view;
    if (HvSTASH_IS_ROLE(stash)) {
        HV *consumer = S_class_role_consumer(aTHX_ instance, stash);
        if (!consumer)
            return FALSE;
        it->view_role = stash;
        stash = consumer;
    }
    if (!S_class_layout_shift(aTHX_ instance, stash, &it->shift))
        return FALSE;
    const struct xpvhv_aux *aux = HvAUX(stash);
    /* A role view skips the consumer's own declarations. */
    it->names = it->view_role ? NULL : aux->xhv_class_fields;
    it->roles = aux->xhv_class_roles;
    it->role_offset = aux->xhv_class_superclass
        ? HvAUX(aux->xhv_class_superclass)->xhv_class_next_fieldix : 0;
    it->role = -1;
    it->next_name = 0;
    return TRUE;
}

static SV *
S_class_shape_next(pTHX_ SV *instance, struct class_shape_iterator *it,
                   SV *key, PADNAME **name)
{
    STRLEN len;
    const char *pv = key ? SvPV_const(key, len) : NULL;
    for (;;) {
        while (it->names && it->next_name <= PadnamelistMAX(it->names)) {
            PADNAME *pn = PadnamelistARRAY(it->names)[it->next_name++];
            if (!pn || !PadnameIsFIELD(pn))
                continue;
            if (pv && (SvUTF8(key)
                ? (len != PadnameLEN(pn) || !memEQ(pv, PadnamePV(pn), len))
                : bytes_cmp_utf8((const U8 *)pv, len,
                                 (const U8 *)PadnamePV(pn), PadnameLEN(pn))))
                continue;

            const struct padname_fieldinfo *fi = PadnameFIELDINFO(pn);
            if (fi->is_private
                && !S_class_shape_private_visible(it->view, pn, fi->fieldstash))
                continue;

            PADOFFSET shift = it->shift;
            PADOFFSET fieldix = fi->fieldix;
            if (it->role >= 0)
                fieldix = it->role_offset + fi->relative_fieldix;
            else if (fi->is_inherited
                     && !S_class_layout_shift(aTHX_ instance, fi->storage_owner, &shift))
                continue;

            fieldix += shift;
            if (fieldix >= 0 && fieldix <= ObjectMAXFIELD(instance)
                && ObjectFIELDS(instance)[fieldix]) {
                *name = pn;
                return ObjectFIELDS(instance)[fieldix];
            }
        }
        if (!it->roles || it->role + 1 > AvFILLp(it->roles))
            return NULL;
        if (it->role >= 0)
            it->role_offset += class_own_field_count(MUTABLE_HV(AvARRAY(it->roles)[it->role]));
        HV *role = MUTABLE_HV(AvARRAY(it->roles)[++it->role]);
        /* Roles outside the view still advance the offset above. */
        it->names = S_class_role_in_view(it->view_role, role)
            ? HvAUX(role)->xhv_class_fields : NULL;
        it->next_name = 0;
    }
}

SV *
Perl_class_shape_field(pTHX_ SV *instance, HV *stash, SV *key,
                       const struct class_shape_view *view)
{
    PERL_ARGS_ASSERT_CLASS_SHAPE_FIELD;
    struct class_shape_iterator it;
    PADNAME *name;
    if (!S_class_shape_begin(aTHX_ instance, stash, view, &it))
        return NULL;
    SV *field = S_class_shape_next(aTHX_ instance, &it, key, &name);
    if (field && PadnamePV(name)[0] != '$')
        return sv_2mortal(newRV_inc(field));
    return field;
}

bool
Perl_class_shape_remaining(pTHX_ SV *instance, HV *stash, HV *covered, SV *rest,
                           const struct class_shape_view *view)
{
    PERL_ARGS_ASSERT_CLASS_SHAPE_REMAINING;
    struct class_shape_iterator it;
    PADNAME *name;
    SV *field;
    if (!S_class_shape_begin(aTHX_ instance, stash, view, &it))
        return TRUE;
    while ((field = S_class_shape_next(aTHX_ instance, &it, NULL, &name))) {
        SV *key = PadnameSV(name);
        if (hv_exists_ent(covered, key, 0))
            continue;
        if (!rest)
            return FALSE;

        /* An explicit inherited alias takes precedence over a composed
         * role field of the same name. The iterator visits aliases first. */
        (void)hv_store_ent(covered, key, SvREFCNT_inc(&PL_sv_yes), 0);
        SV *value = PadnamePV(name)[0] == '$' ? newSVsv(field) : newRV_inc(field);
        if (SvTYPE(rest) == SVt_PVHV)
            (void)hv_store_ent(MUTABLE_HV(rest), key, value, 0);
        else {
            av_push(MUTABLE_AV(rest), newSVsv(key));
            av_push(MUTABLE_AV(rest), value);
        }
    }
    return TRUE;
}

PADNAME *
Perl_class_field_name(pTHX_ SV *instance, PADOFFSET fieldix)
{
    PERL_ARGS_ASSERT_CLASS_FIELD_NAME;
    AV *layout = S_class_layout(aTHX_ instance);
    AV *classes = (AV *)AvARRAY(layout)[CLASS_LAYOUT_CLASSES];
    const PADOFFSET *shifts = (const PADOFFSET *)SvPVX(AvARRAY(layout)[CLASS_LAYOUT_SHIFTS]);
    for(SSize_t ci = 0; ci <= AvFILL(classes); ci++) {
        HV *decl = (HV *)AvARRAY(classes)[ci];
        struct xpvhv_aux *aux = HvAUX(decl);
        const PADOFFSET shift = shifts[ci];
        PADNAMELIST *names = aux->xhv_class_fields;
        for(SSize_t i = 0; names && i <= PadnamelistMAX(names); i++) {
            PADNAME *pn = PadnamelistARRAY(names)[i];
            if(pn && PadnameIsFIELD(pn) && !PadnameFIELDINFO(pn)->is_inherited
                    && shift + PadnameFIELDINFO(pn)->fieldix == fieldix)
                return pn;
        }
        PADOFFSET base = shift + (aux->xhv_class_superclass
            ? HvAUX(aux->xhv_class_superclass)->xhv_class_next_fieldix : 0);
        AV *roles = aux->xhv_class_roles;
        for(SSize_t ri = 0; roles && ri <= AvFILL(roles); ri++) {
            HV *role = (HV *)AvARRAY(roles)[ri];
            names = HvAUX(role)->xhv_class_fields;
            for(SSize_t i = 0; names && i <= PadnamelistMAX(names); i++) {
                PADNAME *pn = PadnamelistARRAY(names)[i];
                if(pn && PadnameIsFIELD(pn)
                        && base + PadnameFIELDINFO(pn)->relative_fieldix == fieldix)
                    return pn;
            }
            base += class_own_field_count(role);
        }
    }
    return NULL;
}

static bool
S_class_role_offset(pTHX_ HV *consumer, HV *role, PADOFFSET *offset)
{
    struct xpvhv_aux *aux = HvAUX(consumer);
    PADOFFSET base = aux->xhv_class_superclass
        ? HvAUX(aux->xhv_class_superclass)->xhv_class_next_fieldix : 0;
    AV *roles = aux->xhv_class_roles;
    for(SSize_t i = 0; roles && i <= AvFILL(roles); i++) {
        HV *candidate = (HV *)AvARRAY(roles)[i];
        if(candidate == role) {
            *offset = base - S_class_own_field_base(aTHX_ role);
            return TRUE;
        }
        base += class_own_field_count(candidate);
    }
    return FALSE;
}

static HV *
S_class_context_owner(pTHX_ SV *instance, HV *role, CV *cv, PAD *pad)
{
    if(!CvIsMETHOD(cv) || CvISXSUB(cv) || !CvPADLIST(cv))
        return NULL;
    if(!pad)
        pad = PadlistARRAY(CvPADLIST(cv))[CvDEPTH(cv) ? CvDEPTH(cv) : 1];
    SV *owner = PadARRAY(pad)[PADIX_FIELD_OWNER];
    if(!SvOK(owner))
        return NULL;
    HV *consumer = S_class_owner_stash(owner);
    PADOFFSET offset, shift;
    return consumer && S_class_layout_shift(aTHX_ instance, consumer, &shift)
        && S_class_role_offset(aTHX_ consumer, role, &offset) ? consumer : NULL;
}

static SV *
S_class_captured_owner(pTHX_ CV *cv, PAD *pad)
{
    if(CvIsMETHOD(cv) && !CvISXSUB(cv) && CvPADLIST(cv)) {
        if(!pad)
            pad = PadlistARRAY(CvPADLIST(cv))[CvDEPTH(cv) ? CvDEPTH(cv) : 1];
        SV *owner = PadARRAY(pad)[PADIX_FIELD_OWNER];
        if(owner && SvOK(owner))
            return owner;
    }
    MAGIC *mg = SvMAGIC(cv)
        ? mg_findext((SV *)cv, PERL_MAGIC_ext, &S_class_cv_context_vtbl) : NULL;
    return mg ? mg->mg_obj : NULL;
}

CV *
Perl_class_bind_context(pTHX_ CV *cv, bool force_clone)
{
    PERL_ARGS_ASSERT_CLASS_BIND_CONTEXT;
    CV * const source = cv;
    cv = method_body(cv);
    /* A captured lexical context wins over an unrelated caller. The shared
     * token preserves identity without owning the consumer stash. */
    SV *owner = S_class_captured_owner(aTHX_ cv, NULL);
    bool captured = owner != NULL;
    if(!owner) {
        for(I32 level = 0; ; level++) {
            const PERL_CONTEXT *cx;
            if(!caller_cx(level, &cx))
                break;
            if(CxTYPE(cx) != CXt_SUB)
                continue;
            CV *caller = cx->blk_sub.cv;
            if(!caller)
                continue;
            PAD *pad = !CvISXSUB(caller) && CvPADLIST(caller)
                ? PadlistARRAY(CvPADLIST(caller))[cx->blk_sub.olddepth + 1] : NULL;
            SV *candidate = S_class_captured_owner(aTHX_ caller, pad);
            HV *consumer = S_class_owner_stash(candidate);
            PADOFFSET offset;
            if(consumer && S_class_role_offset(aTHX_ consumer, CvSTASH(cv), &offset)) {
                owner = candidate;
                break;
            }
        }
    }
    if(!force_clone && (!owner || captured))
        return source;
    CV *bound = cv_clone(cv);
    if(owner) {
        if(CvIsMETHOD(bound)) {
            HV *consumer = S_class_owner_stash(owner);
            PADOFFSET offset;
            if(consumer && S_class_role_offset(aTHX_ consumer, CvSTASH(bound), &offset)) {
                PAD *pad = PadlistARRAY(CvPADLIST(bound))[1];
                sv_setsv(PadARRAY(pad)[PADIX_FIELD_OWNER], owner);
                sv_setuv(PadARRAY(pad)[PADIX_ROLE_OFFSET], offset);
            }
        }
        SV *token = newSVsv(owner);
        sv_magicext((SV *)bound, token, PERL_MAGIC_ext,
            &S_class_cv_context_vtbl, NULL, 0);
        SvREFCNT_dec_NN(token);
    }
    return S_class_finish_method_clone(aTHX_ source, bound);
}

/* Return the stash where a SUPER:: lookup from code compiled in stash
 * starts. For ordinary packages and classes, that is the stash itself.
 * A role has no parents, so SUPER:: in a role method means the parent of
 * the class it was composed into, as if the method had been written there.
 *
 * The consumer comes from the running activation, never from the
 * invocant. A subclass of the consumer that inherits the composed method
 * would otherwise find the same method again and recurse forever. Every
 * consumer runs the same optree, so the answer cannot be stored on the op.
 * Returning the consumer also keeps the super method cache per consumer.
 * Code with no composing class, such as a method called on the role
 * itself, falls back to the role and fails the lookup as before. */
HV *
Perl_class_super_stash(pTHX_ HV *stash)
{
    PERL_ARGS_ASSERT_CLASS_SUPER_STASH;

    if(!stash || !HvSTASH_IS_ROLE(stash))
        return stash;

    /* Closures inside the method share its role stash. A string eval has
     * no stash of its own. Walk out to the nearest activation which knows
     * its consumer. */
    for(CV *cv = find_runcv(NULL);
            cv && (CvSTASH(cv) == stash || CvEVAL(cv));
            cv = CvOUTSIDE(cv)) {
        HV *owner = S_class_owner_stash(S_class_captured_owner(aTHX_ cv, NULL));

        /* A method composed into an intermediate role can record that
         * role as its owner. Only a class has parents to search. */
        if(owner && !HvSTASH_IS_ROLE(owner))
            return owner;
    }

    return stash;
}

static HV *
S_class_field_owner(pTHX_ SV *self, SV *instance, CV *cv)
{
    SV *owner = PAD_SVl(PADIX_FIELD_OWNER);
    if(SvOK(owner))
        return S_class_owner_stash(owner);
    HV *role = CvSTASH(cv);
    if(!role || !HvSTASH_IS_ROLE(role))
        return role;
    SV *captured = S_class_captured_owner(aTHX_ cv, NULL);
    HV *consumer = captured ? S_class_owner_stash(captured) : NULL;
    if(captured && !consumer)
        return NULL;
    /* Escaped anonymous methods retain their composing context through the
     * outside CV. Lexical methods can inherit it from an active caller. */
    for(CV *outside = CvOUTSIDE(cv); outside && !consumer; outside = CvOUTSIDE(outside))
        consumer = S_class_context_owner(aTHX_ instance, role, outside, NULL);
    for(I32 level = 1; !consumer; level++) {
        const PERL_CONTEXT *cx;
        if(!caller_cx(level, &cx))
            break;
        if(CxTYPE(cx) != CXt_SUB)
            continue;
        CV *caller = cx->blk_sub.cv;
        if(!caller || !CvIsMETHOD(caller) || CvISXSUB(caller))
            continue;
        PAD *pad = PadlistARRAY(CvPADLIST(caller))[cx->blk_sub.olddepth + 1];
        SV *caller_self = PadARRAY(pad)[PADIX_SELF];
        if(SvROK(caller_self) && SvROK(self) && SvRV(caller_self) == SvRV(self))
            consumer = S_class_context_owner(aTHX_ instance, role, caller, pad);
    }
    if(!consumer) {
        AV *classes = (AV *)AvARRAY(S_class_layout(aTHX_ instance))[CLASS_LAYOUT_CLASSES];
        for(SSize_t i = 0; i <= AvFILL(classes); i++) {
            HV *candidate = (HV *)AvARRAY(classes)[i];
            PADOFFSET offset;
            if(S_class_role_offset(aTHX_ candidate, role, &offset)) {
                if(consumer)
                    return NULL;
                consumer = candidate;
            }
        }
    }
    if(consumer) {
        PADOFFSET offset;
        bool found = S_class_role_offset(aTHX_ consumer, role, &offset);
        assert(found);
        PERL_UNUSED_VAR(found);
        /* These bindings belong to this activation. Save pad slots rather
         * than mutating their SVs so a suspended call owns private bindings. */
        save_padsv(PADIX_FIELD_OWNER);
        PAD_SVl(PADIX_FIELD_OWNER) = S_class_owner_token(aTHX_ consumer);
        save_padsv(PADIX_ROLE_OFFSET);
        PAD_SVl(PADIX_ROLE_OFFSET) = newSVuv(offset);
    }
    return consumer;
}

PP(pp_initfield)
{
    UNOP_AUX_item *aux = cUNOP_AUX->op_aux;

    SV *self = PAD_SVl(PADIX_SELF);
    SV *instance = class_storage(self);
    if(!instance)
        PERL_THROW_ERROR_OBJECT_FIELD_INITIALIZATION_STORAGE_RELEASED();
    assert(SvTYPE(instance) == SVt_PVOBJ);

    SAVEFREESV(SvREFCNT_inc(instance));
    SV **fields = ObjectFIELDS(instance);

    PADOFFSET fieldix = aux[0].uv;

    /* Apply per-CV fieldix offset from role composition.
     * Cloned role CVs have the offset stored in pad slot PADIX_ROLE_OFFSET.
     * For non-role CVs this slot is undef (SvIOK false), so the check is
     * a single flag test — no magic walk needed. */
    {
        SV *offset_sv = PAD_SVl(PADIX_ROLE_OFFSET);
        if(UNLIKELY(SvIOK(offset_sv)))
            fieldix += SvUVX(offset_sv);
    }

    PADOFFSET class_shift;
    HV *owner = S_class_field_owner(aTHX_ self, instance, find_runcv(NULL));
    if(!owner || !S_class_layout_shift(aTHX_ instance, owner, &class_shift))
        PERL_THROW_ERROR_OBJECT_METHOD_CALL_STORAGE_REQUIRED();
    fieldix += class_shift;

    SV *val = NULL;

    switch(PL_op->op_private & (OPpINITFIELD_AV|OPpINITFIELD_HV)) {
        case 0:
            if(PL_op->op_flags & OPf_STACKED) {
                val = newSVsv(*PL_stack_sp);
                rpp_popfree_1();
            }
            else
                val = newSV(0);
            break;

        case OPpINITFIELD_AV:
        {
            AV *av;
            if(PL_op->op_flags & OPf_STACKED) {
                SV **svp = PL_stack_base + POPMARK + 1;
                STRLEN count = PL_stack_sp - svp + 1;

                if (count != 0) {
                    av = newAV_alloc_x(count);

                    while(svp <= PL_stack_sp) {
                        av_push_simple(av, newSVsv(*svp));
                        svp++;
                    }
                    rpp_popfree_to(PL_stack_sp - count);
                }
                else
                    av = newAV();
            }
            else
                av = newAV();
            val = (SV *)av;
            break;
        }

        case OPpINITFIELD_HV:
        {
            HV *hv = newHV();
            if(PL_op->op_flags & OPf_STACKED) {
                SV **svp = PL_stack_base + POPMARK + 1;
                STRLEN svcount = PL_stack_sp - svp + 1;

                if(svcount % 2)
                    PERL_WARN_WARNING_MISC_HASH_FIELD_INITIALIZER_ODD_ELEMENT_COUNT();

                while(svp <= PL_stack_sp) {
                    SV *key = *svp; svp++;
                    SV *val = svp <= PL_stack_sp ? *svp : &PL_sv_undef; svp++;

                    (void)hv_store_ent(hv, key, newSVsv(val), 0);
                }
                rpp_popfree_to(PL_stack_sp - svcount);
            }
            val = (SV *)hv;
            break;
        }
    }

    fields[fieldix] = val;
    PADOFFSET padix = PL_op->op_targ;
    if(padix) {
        SAVESPTR(PAD_SVl(padix));
        SV *sv = PAD_SVl(padix) = SvREFCNT_inc(val);
        save_freesv(sv);
    }

    return NORMAL;
}

enum {
    CLASS_INITIALIZING = 1,
    CLASS_READY = 2,
    CLASS_RELEASING = 3,
    CLASS_FAILED = 4,
    CLASS_RELEASING_FIELDS = 5,
    CLASS_RELEASED = 6
};

/* Unwinding initialization or TEARDOWN releases partial state. Individual
 * field aliases retain their own references after the vectors disappear. */
struct class_storage_guard {
    SV *referent;
    SV *storages;
    bool destroying;
    bool preserve_failed;
};

static void
S_class_storage_guard(pTHX_ void *arg)
{
    struct class_storage_guard *guard = (struct class_storage_guard *)arg;
    MAGIC *mg = SvMAGICAL(guard->referent)
        ? mg_find(guard->referent, PERL_MAGIC_class_storage) : NULL;
    bool detach = mg && mg->mg_obj == guard->storages
        && mg->mg_private != CLASS_READY;
    if(detach && guard->destroying && SvREFCNT(guard->referent) == 1
            && mg->mg_private == CLASS_RELEASING) {
        /* sv_clear takes this ownership into its iterative container walk.
         * Live or resurrected referents need synchronous storage release. */
        mg->mg_private = CLASS_RELEASED;
        detach = FALSE;
    }
    if(detach && guard->preserve_failed && mg->mg_private == CLASS_INITIALIZING) {
        mg->mg_private = CLASS_FAILED;
        detach = FALSE;
    }
    if(detach) {
        /* Keep a busy marker while field destructors run. They may rebless
         * the owner, but cannot attach fresh storage inside this release. */
        mg->mg_private = CLASS_RELEASING_FIELDS;
        mg->mg_obj = NULL;
        mg->mg_flags &= ~MGf_REFCOUNTED;
        SvREFCNT_dec(guard->storages);
    }
    SvREFCNT_dec(guard->storages);
    if(detach && SvMAGICAL(guard->referent)) {
        MAGIC *current = mg_find(guard->referent, PERL_MAGIC_class_storage);
        if(current == mg && current->mg_private == CLASS_RELEASING_FIELDS)
            sv_unmagic(guard->referent, PERL_MAGIC_class_storage);
    }
    if(guard->destroying)
        SvREFCNT(guard->referent)--;
    else
        SvREFCNT_dec(guard->referent);
    Safefree(guard);
}

static void
S_class_save_storage_guard(pTHX_ SV *referent, SV *storages, bool destroying, bool preserve_failed)
{
    struct class_storage_guard *guard;
    Newx(guard, 1, struct class_storage_guard);
    guard->referent = SvREFCNT_inc(referent);
    guard->storages = SvREFCNT_inc(storages);
    guard->destroying = destroying;
    guard->preserve_failed = preserve_failed;
    SAVEDESTRUCTOR_X(S_class_storage_guard, guard);
}

static void
S_class_collect(pTHX_ HV *stash, AV *classes, HV *seen)
{
    const char *identity = (const char *)&stash;
    if(hv_exists(seen, identity, sizeof(stash)))
        return;
    (void)hv_store(seen, identity, sizeof(stash), newSViv(1), 0);
    if(HvSTASH_IS_CLASS(stash)) {
        struct xpvhv_aux *aux = HvAUX(stash);
        HV *parent = aux->xhv_class_superclass
            ? aux->xhv_class_superclass : aux->xhv_class_legacy_parent;
        if(parent)
            S_class_collect(aTHX_ parent, classes, seen);
        av_push(classes, SvREFCNT_inc((SV *)stash));
        return;
    }
    GV **gvp = (GV **)hv_fetchs(stash, "ISA", 0);
    AV *isa = gvp && isGV_with_GP(*gvp) ? GvAV(*gvp) : NULL;
    for(SSize_t i = 0; isa && i <= AvFILL(isa); i++) {
        HV *parent = gv_stashsv(AvARRAY(isa)[i], 0);
        if(parent)
            S_class_collect(aTHX_ parent, classes, seen);
    }
}

struct class_field_binding {
    PADNAME *field;
    HV *owner;
    PADOFFSET index;
};

static void
S_class_find_inherited(pTHX_ PADNAME *alias, PADNAME *candidate, HV *owner,
        PADOFFSET index, struct class_field_binding *found)
{
    if(!candidate || !PadnameIsFIELD(candidate)
            || !sv_eq(PadnameSV(alias), PadnameSV(candidate)))
        return;
    struct padname_fieldinfo *fi = PadnameFIELDINFO(candidate);
    if(fi->is_inherited) {
        candidate = fi->inherited_field;
        owner = fi->storage_owner;
        index = fi->fieldix;
    }
    if(found->field && (found->field != candidate || found->owner != owner))
        PERL_THROW_ERROR_OBJECT_FIELD_INHERITANCE_AMBIGUOUS(PadnameSV(alias));
    found->field = candidate;
    found->owner = owner;
    found->index = index;
}

static void
S_class_resolve_inherited(pTHX_ HV *stash, AV *classes)
{
    PADNAMELIST *aliases = HvAUX(stash)->xhv_class_fields;
    for(SSize_t ai = 0; aliases && ai <= PadnamelistMAX(aliases); ai++) {
        PADNAME *alias = PadnamelistARRAY(aliases)[ai];
        struct padname_fieldinfo *fi = PadnameFIELDINFO(alias);
        if(!fi->is_inherited)
            continue;
        struct class_field_binding found = { NULL, NULL, 0 };
        for(SSize_t ci = 0; ci <= AvFILL(classes); ci++) {
            HV *decl = (HV *)AvARRAY(classes)[ci];
            if(decl == stash)
                continue;
            struct xpvhv_aux *aux = HvAUX(decl);
            PADNAMELIST *names = aux->xhv_class_fields;
            for(SSize_t j = 0; names && j <= PadnamelistMAX(names); j++) {
                PADNAME *pn = PadnamelistARRAY(names)[j];
                S_class_find_inherited(aTHX_ alias, pn, decl,
                    PadnameFIELDINFO(pn)->fieldix, &found);
            }
            PADOFFSET base = aux->xhv_class_superclass
                ? HvAUX(aux->xhv_class_superclass)->xhv_class_next_fieldix : 0;
            AV *roles = aux->xhv_class_roles;
            for(SSize_t ri = 0; roles && ri <= AvFILL(roles); ri++) {
                HV *role = (HV *)AvARRAY(roles)[ri];
                names = HvAUX(role)->xhv_class_fields;
                for(SSize_t j = 0; names && j <= PadnamelistMAX(names); j++) {
                    PADNAME *pn = PadnamelistARRAY(names)[j];
                    S_class_find_inherited(aTHX_ alias, pn, decl,
                        base + PadnameFIELDINFO(pn)->relative_fieldix, &found);
                }
                base += class_own_field_count(role);
            }
        }
        if(!found.field)
            PERL_THROW_ERROR_OBJECT_FIELD_INHERITANCE_MISSING(PadnameSV(alias));
        if(PadnameFIELDINFO(found.field)->is_private)
            PERL_THROW_ERROR_OBJECT_FIELD_INHERITANCE_PRIVATE(PadnameSV(alias));
        fi->inherited_field = found.field;
        PadnameREFCNT_inc(found.field);
        fi->storage_owner = HvREFCNT_inc(found.owner);
        fi->fieldix = found.index;
    }
}

static void
S_class_validate_field(pTHX_ PADNAME *pn, HV *owner, HV *fields, HV *parameters)
{
    if(!pn || !PadnameIsFIELD(pn))
        return;
    struct padname_fieldinfo *fi = PadnameFIELDINFO(pn);
    if(fi->is_inherited)
        return;
    HE *he = hv_fetch_ent(fields, PadnameSV(pn), 0, 0);
    if(he) {
        HV *previous = INT2PTR(HV *, SvUV(HeVAL(he)));
        SV *errors = NULL;
        PERL_APPEND_ERROR_OBJECT_COMPOSITION_FIELD_PROVIDER_CONFLICT(&errors,
            PadnameSV(pn), newSVhek_mortal(HvNAME_HEK(previous)),
            newSVhek_mortal(HvNAME_HEK(owner)));
        PERL_THROW_ERROR_USER_OPAQUE_SV_DELIVERY(errors);
    }
    (void)hv_store_ent(fields, PadnameSV(pn), newSVuv(PTR2UV(owner)), 0);
    if(fi->paramname) {
        if(hv_exists_ent(parameters, fi->paramname, 0))
            PERL_THROW_ERROR_OBJECT_FIELD_ATTRIBUTE_PARAMETER_NAME_CONFLICT(
                fi->paramname, PadnameSV(pn));
        (void)hv_store_ent(parameters, fi->paramname, newSViv(1), 0);
    }
}

static void
S_class_validate_fields(pTHX_ AV *classes, bool check_owners)
{
    HV *fields = newHV();
    HV *parameters = newHV();
    SAVEFREESV((SV *)fields);
    SAVEFREESV((SV *)parameters);
    for(SSize_t ci = 0; ci <= AvFILL(classes); ci++) {
        HV *decl = (HV *)AvARRAY(classes)[ci];
        struct xpvhv_aux *aux = HvAUX(decl);
        /* Names are private to their storage owner. Constructor parameter
         * names remain shared by the whole construction call. */
        hv_clear(fields);
        PADNAMELIST *names = aux->xhv_class_fields;
        for(SSize_t j = 0; names && j <= PadnamelistMAX(names); j++) {
            PADNAME *pn = PadnamelistARRAY(names)[j];
            struct padname_fieldinfo *fi = PadnameFIELDINFO(pn);
            if(check_owners && fi->is_inherited
                    && S_class_layout_index(classes, fi->storage_owner) < 0)
                PERL_THROW_ERROR_OBJECT_FIELD_INHERITANCE_OWNER_MISSING(PadnameSV(pn));
            S_class_validate_field(aTHX_ pn, decl, fields, parameters);
        }
        AV *roles = aux->xhv_class_roles;
        for(SSize_t ri = 0; roles && ri <= AvFILL(roles); ri++) {
            HV *role = (HV *)AvARRAY(roles)[ri];
            names = HvAUX(role)->xhv_class_fields;
            for(SSize_t j = 0; names && j <= PadnamelistMAX(names); j++)
                S_class_validate_field(aTHX_ PadnamelistARRAY(names)[j], decl, fields, parameters);
        }
    }
}

/* Zero leaves construction on a supplied referent disabled. A typed
 * declaration stores the same ID as builtin::reftype's lookup table. */
#define CLASS_ACCEPT_ANY U8_MAX

static U8
S_class_blessed_policy(pTHX_ AV *classes)
{
    U8 policy = 0;
    for (SSize_t i = 0; i <= AvFILLp(classes); i++) {
        HV *decl = MUTABLE_HV(AvARRAY(classes)[i]);
        U8 type = HvAUX(decl)->xhv_class_accept_blessed;
        if (!type)
            continue;
        if (!policy || policy == CLASS_ACCEPT_ANY)
            policy = type;
        else if (type != CLASS_ACCEPT_ANY && type != policy)
            PERL_THROW_ERROR_OBJECT_DEFINITION_BLESSED_TYPE_CONFLICT();
    }
    return policy;
}

static void
S_class_check_blessed(pTHX_ AV *classes, HV *stash, SV *referent)
{
    const U8 policy = S_class_blessed_policy(aTHX_ classes);
    if (!policy)
        PERL_THROW_ERROR_OBJECT_CONSTRUCTOR_BLESSED_DISABLED(stash);
    if (policy != CLASS_ACCEPT_ANY && policy != sv_reftype_id(referent))
        PERL_THROW_ERROR_OBJECT_CONSTRUCTOR_BLESSED_TYPE_MISMATCH(stash,
            PL_sv_reftype_lookup[policy].str, sv_reftype(referent, FALSE));
}

static SV *
S_class_new_storage(pTHX_ HV *stash, SV *supplied)
{
    AV *layout = newAV();
    SAVEFREESV((SV *)layout);
    av_push(layout, SvREFCNT_inc((SV *)stash));
    AV *classes = newAV();
    av_push(layout, (SV *)classes);
    HV *seen = newHV();
    SAVEFREESV((SV *)seen);
    S_class_collect(aTHX_ stash, classes, seen);
    SV *shifts = newSV((AvFILL(classes) + 1) * sizeof(PADOFFSET) + 1);
    SvPOK_only(shifts);
    SvCUR_set(shifts, (AvFILL(classes) + 1) * sizeof(PADOFFSET));
    *SvEND(shifts) = '\0';
    av_push(layout, shifts);
    PADOFFSET fields = 0;
    for(SSize_t i = 0; i <= AvFILL(classes); i++) {
        HV *decl = (HV *)AvARRAY(classes)[i];
        struct xpvhv_aux *aux = HvAUX(decl);
        if(!aux->xhv_class_initfields_cv)
            PERL_THROW_ERROR_OBJECT_CONSTRUCTOR_CLASS_INCOMPLETE(decl);
        PADOFFSET prefix = aux->xhv_class_superclass
            ? HvAUX(aux->xhv_class_superclass)->xhv_class_next_fieldix : 0;
        assert(fields >= prefix);
        ((PADOFFSET *)SvPVX(shifts))[i] = fields - prefix;
        fields += aux->xhv_class_next_fieldix - prefix;
    }
    if(AvFILL(classes) < 0)
        PERL_THROW_ERROR_OBJECT_CONSTRUCTOR_MODERN_ANCESTOR_REQUIRED();
    if (supplied)
        S_class_check_blessed(aTHX_ classes, stash, supplied);
    S_class_validate_fields(aTHX_ classes, TRUE);
    SV *instance = newSVobject(fields);
    sv_magicext(instance, (SV *)layout, PERL_MAGIC_class_storage, NULL, NULL, 0);
    return instance;
}

void
Perl_class_release(pTHX_ SV *referent, bool destroying)
{
    PERL_ARGS_ASSERT_CLASS_RELEASE;
    MAGIC *mg = SvMAGICAL(referent)
        ? mg_find(referent, PERL_MAGIC_class_storage) : NULL;
    if(!mg || mg->mg_private == CLASS_RELEASING_FIELDS)
        return;
    if(mg->mg_private == CLASS_RELEASING)
        PERL_THROW_ERROR_OBJECT_BLESS_DURING_TEARDOWN();
    ENTER;
    SAVETMPS;
    mg->mg_private = CLASS_RELEASING;
    S_class_save_storage_guard(aTHX_ referent, mg->mg_obj, destroying, FALSE);
    HV *stash = SvSTASH(referent);
    GV *gv = stash ? gv_fetchmeth_pvn(stash, "TEARDOWN", sizeof("TEARDOWN")-1, -1, 0) : NULL;
    CV *hook = gv ? GvCV(gv) : NULL;
    if(hook) {
        dSP;
        PUSHSTACKi(PERLSI_DESTROY);
        EXTEND(SP, 1);
        PUSHMARK(SP);
        SV *tmpref = newRV_inc(referent);
        SAVEFREESV(tmpref);
        PUSHs(tmpref);
        PUTBACK;
        call_sv((SV *)hook, G_DISCARD|G_VOID
            | (destroying ? G_EVAL|G_KEEPERR : 0));
        POPSTACK;
        FREETMPS;
        if(SvREFCNT(tmpref) < 2) {
            SvREFCNT(referent)--;
            SvRV_set(tmpref, NULL);
            SvROK_off(tmpref);
        }
    }
    LEAVE;
}

SV *
Perl_class_take_storage(pTHX_ SV *referent)
{
    PERL_ARGS_ASSERT_CLASS_TAKE_STORAGE;
    MAGIC *mg = SvMAGIC(referent)
        ? mg_find(referent, PERL_MAGIC_class_storage) : NULL;
    if(!mg || mg->mg_private != CLASS_RELEASED)
        return NULL;
    SV *storage = mg->mg_obj;
    mg->mg_obj = NULL;
    mg->mg_flags &= ~MGf_REFCOUNTED;
    sv_unmagic(referent, PERL_MAGIC_class_storage);
    return storage;
}

XS(injected_constructor);
XS(injected_constructor)
{
    dXSARGS;
    if(!items)
        croak_xs_usage(cv, "invocant, ...");
    SV *self;
    HV *stash;
    if(SvROK(ST(0))) {
        if(!SvOBJECT(SvRV(ST(0))))
            PERL_THROW_ERROR_OBJECT_CONSTRUCTOR_INVOCANT_INVALID();
        self = sv_2mortal(newSVsv(ST(0)));
        stash = SvSTASH(SvRV(self));
    }
    else {
        stash = gv_stashsv(ST(0), GV_ADD);
        self = sv_2mortal(newRV_noinc(newSV(0)));
    }
    SV *referent = SvRV(self);
    MAGIC *old = SvMAGICAL(referent)
        ? mg_find(referent, PERL_MAGIC_class_storage) : NULL;
    if(old) {
        if(old->mg_private != CLASS_READY)
            PERL_THROW_ERROR_OBJECT_CONSTRUCTOR_STORAGE_BUSY();
        AV *layout = S_class_layout(aTHX_ old->mg_obj);
        S_class_check_blessed(aTHX_ MUTABLE_AV(AvARRAY(layout)[CLASS_LAYOUT_CLASSES]),
                              stash, referent);
        if(items != 1)
            PERL_THROW_ERROR_OBJECT_CONSTRUCTOR_ALREADY_INITIALIZED();
        ST(0) = self;
        XSRETURN(1);
    }
    if((items - 1) % 2)
        PERL_WARN_WARNING_OBJECT_CONSTRUCTOR_ARGUMENT_PAIRS_ODD(stash);
    HV *params = newHV();
    SAVEFREESV((SV *)params);
    for(SSize_t i = 1; i < items; i += 2)
        (void)hv_store_ent(params, ST(i),
            SvREFCNT_inc(i+1 < items ? ST(i+1) : &PL_sv_undef), 0);

    SV *storages = S_class_new_storage(aTHX_ stash, SvROK(ST(0)) ? referent : NULL);
    if(!SvROK(ST(0)))
        sv_bless(self, stash);
    sv_magicext(referent, storages, PERL_MAGIC_class_storage, NULL, NULL, 0);
    SvREFCNT_dec_NN(storages);
    mg_find(referent, PERL_MAGIC_class_storage)->mg_private = CLASS_INITIALIZING;
    S_class_save_storage_guard(aTHX_ referent, storages, FALSE, !SvROK(ST(0)));
    AV *classes = (AV *)AvARRAY(S_class_layout(aTHX_ storages))[CLASS_LAYOUT_CLASSES];

    PUSHSTACKi(PERLSI_CONSTRUCTOR);
    for(SSize_t i = 0; i <= AvFILL(classes); i++) {
        HV *decl = (HV *)AvARRAY(classes)[i];
        ENTER;
        SAVETMPS;
        SPAGAIN;
        EXTEND(SP, 2);
        PUSHMARK(SP);
        PUSHs(self);
        PUSHs((SV *)params);
        PUTBACK;
        call_sv((SV *)HvAUX(decl)->xhv_class_initfields_cv, G_VOID);
        FREETMPS;
        LEAVE;
    }
    for(SSize_t i = 0; i <= AvFILL(classes); i++) {
        AV *adjust = HvAUX((HV *)AvARRAY(classes)[i])->xhv_class_adjust_blocks;
        for(SSize_t j = 0; adjust && j <= AvFILL(adjust); j++) {
            ENTER;
            SAVETMPS;
            SPAGAIN;
            EXTEND(SP, 1);
            PUSHMARK(SP);
            PUSHs(self);
            PUTBACK;
            call_sv(AvARRAY(adjust)[j], G_VOID);
            FREETMPS;
            LEAVE;
        }
    }
    POPSTACK;
    SPAGAIN;
    I32 param_count = hv_iterinit(params);
    if(param_count > 0) {
        HE *he = hv_iternext(params);
        SV *names = sv_2mortal(newSVsv(HeSVKEY_force(he)));
        while((he = hv_iternext(params)))
            sv_catpvf(names, ", %" SVf, SVfARG(HeSVKEY_force(he)));
        PERL_THROW_ERROR_OBJECT_CONSTRUCTOR_UNKNOWN_PARAMETERS(stash, names,
                (UV)param_count);
    }
    MAGIC *mg = mg_find(referent, PERL_MAGIC_class_storage);
    if(!mg || mg->mg_obj != (SV *)storages || SvSTASH(referent) != stash)
        PERL_THROW_ERROR_OBJECT_CONSTRUCTOR_BLESSING_CHANGED();
    mg->mg_private = CLASS_READY;
    ST(0) = self;
    XSRETURN(1);
}

XS(class_does);
XS(class_does)
{
    dXSARGS;

    if (items != 2)
        croak_xs_usage(cv, "invocant, role");

    if (builtin_package_does(ST(0), ST(1)))
        XSRETURN_YES;

    XSRETURN_NO;
}

static void S_class_object_fields_to_hash(pTHX_ HV *, HV *, SV *, PADOFFSET);
static void S_class_object_fields_from_hash(pTHX_ HV *, HV *, SV *, PADOFFSET);

/* The class object representation is deliberately shallow.  Object fields
 * contain the values themselves (AVs and HVs are stored without an RV), so
 * the conversion routines below only adjust reference counts while changing
 * the outer representation.  This is useful to serializers which perform
 * their own graph handling. */
static void
S_class_object_fields_to_hash(pTHX_ HV *hash, HV *stash, SV *instance, PADOFFSET shift)
{
    struct xpvhv_aux *aux = HvAUX(stash);


    PADNAMELIST *fields = aux->xhv_class_fields;
    for (SSize_t i = 0; fields && i <= PadnamelistMAX(fields); i++) {
        PADNAME *pn = PadnamelistARRAY(fields)[i];
        if (!pn || !PadnameIsFIELD(pn) || PadnameFIELDINFO(pn)->is_inherited)
            continue;

        struct padname_fieldinfo *fi = PadnameFIELDINFO(pn);
        SV *value = ObjectFIELDS(instance)[shift + fi->fieldix];
        if (!value)
            value = &PL_sv_undef;

        SV *out;
        if (PadnamePV(pn)[0] == '@' || PadnamePV(pn)[0] == '%')
            out = newRV_inc(value);
        else
            out = SvREFCNT_inc(value);

        (void)hv_store_ent(hash, PadnameSV(pn), out, 0);
    }

    /* Each entry contributes only its own fields.  The list is the flattened,
     * dependency-ordered role graph used when the object was laid out. */
    if (aux->xhv_class_roles) {
        PADOFFSET offset = aux->xhv_class_superclass
            ? HvAUX(aux->xhv_class_superclass)->xhv_class_next_fieldix : 0;
        for (SSize_t ri = 0; ri <= AvFILL(aux->xhv_class_roles); ri++) {
            HV *role = (HV *)AvARRAY(aux->xhv_class_roles)[ri];
            struct xpvhv_aux *roleaux = HvAUX(role);
            PADNAMELIST *rolefields = roleaux->xhv_class_fields;
            if (rolefields) {
                for (SSize_t i = 0; i <= PadnamelistMAX(rolefields); i++) {
                    PADNAME *pn = PadnamelistARRAY(rolefields)[i];
                    if (!pn || !PadnameIsFIELD(pn) || PadnameFIELDINFO(pn)->is_inherited)
                        continue;
                    SV *value = ObjectFIELDS(instance)[shift + offset
                        + PadnameFIELDINFO(pn)->relative_fieldix];
                    if (!value)
                        value = &PL_sv_undef;
                    SV *out = (PadnamePV(pn)[0] == '@' || PadnamePV(pn)[0] == '%')
                        ? newRV_inc(value) : SvREFCNT_inc(value);
                    (void)hv_store_ent(hash, PadnameSV(pn), out, 0);
                }
            }
            offset += class_own_field_count(role);
        }
    }
}

/* Snapshot buckets use names, so distinct generations of one class cannot
 * share a snapshot even though their field storage remains independent. */
static void
S_class_check_snapshot_owners(pTHX_ AV *classes)
{
    HV *seen = (HV *)sv_2mortal((SV *)newHV());
    for(SSize_t i = 0; i <= AvFILL(classes); i++) {
        HV *decl = (HV *)AvARRAY(classes)[i];
        struct xpvhv_aux *aux = HvAUX(decl);
        PADOFFSET prefix = aux->xhv_class_superclass
            ? HvAUX(aux->xhv_class_superclass)->xhv_class_next_fieldix : 0;
        if(aux->xhv_class_next_fieldix == prefix)
            continue;
        SV *owner = newSVhek_mortal(HvNAME_HEK(decl));
        if(hv_exists_ent(seen, owner, 0))
            PERL_THROW_ERROR_OBJECT_CONVERSION_OWNER_AMBIGUOUS(owner);
        (void)hv_store_ent(seen, owner, newSViv(1), 0);
    }
}

/*
=for apidoc_section $SV
=for apidoc class_object_to_hash

Returns a shallow hash representation of a class object, keyed by storage
owner class and then sigiled field name, with C<$self> holding the actual
blessed object. Field slots are shared with the object. Owners with no
original storage fields are omitted.

=cut
*/
SV *
Perl_class_object_to_hash(pTHX_ SV *object)
{
    PERL_ARGS_ASSERT_CLASS_OBJECT_TO_HASH;

    if(!SvROK(object) || !SvOBJECT(SvRV(object)))
        PERL_THROW_ERROR_OBJECT_CONVERSION_NATIVE_OBJECT_REQUIRED();
    SV *storages = class_storage(object);
    if(!storages)
        PERL_THROW_ERROR_OBJECT_CONVERSION_NATIVE_OBJECT_REQUIRED();
    SV *instance = class_storage(object);
    AV *layout = S_class_layout(aTHX_ instance);
    AV *classes = (AV *)AvARRAY(layout)[CLASS_LAYOUT_CLASSES];
    S_class_check_snapshot_owners(aTHX_ classes);
    HV *hash = newHV();
    (void)hv_stores(hash, "$self", newSVsv(object));
    const PADOFFSET *shifts = (const PADOFFSET *)SvPVX(AvARRAY(layout)[CLASS_LAYOUT_SHIFTS]);
    for(SSize_t i = 0; i <= AvFILL(classes); i++) {
        HV *decl = (HV *)AvARRAY(classes)[i];
        const PADOFFSET shift = shifts[i];
        struct xpvhv_aux *aux = HvAUX(decl);
        PADOFFSET prefix = aux->xhv_class_superclass
            ? HvAUX(aux->xhv_class_superclass)->xhv_class_next_fieldix : 0;
        if(aux->xhv_class_next_fieldix == prefix)
            continue;
        HV *bucket = newHV();
        (void)hv_store_ent(hash, newSVhek_mortal(HvNAME_HEK(decl)),
                newRV_noinc((SV *)bucket), 0);
        S_class_object_fields_to_hash(aTHX_ bucket, decl, instance, shift);
    }
    return newRV_noinc((SV *)hash);
}

static SV *
S_class_object_field_from_hash(pTHX_ HV *hash, PADNAME *pn)
{
    SV *name = PadnameSV(pn);
    HE *he = hv_fetch_ent(hash, name, 0, 0);
    const char sigil = PadnamePV(pn)[0];
    if (sigil == '$')
        return he ? SvREFCNT_inc(HeVAL(he)) : newSV(0);

    if (!he || !SvROK(HeVAL(he)))
        PERL_THROW_ERROR_OBJECT_CONVERSION_FIELD_REFERENCE_REQUIRED(SvPV_nolen(name));
    SV *referent = SvRV(HeVAL(he));
    const svtype wanted = sigil == '@' ? SVt_PVAV : SVt_PVHV;
    if (SvTYPE(referent) != wanted)
        PERL_THROW_ERROR_OBJECT_CONVERSION_FIELD_REFERENCE_TYPE_MISMATCH(SvPV_nolen(name));
    return SvREFCNT_inc(referent);
}

static void
S_class_object_fields_from_hash(pTHX_ HV *hash, HV *stash, SV *instance, PADOFFSET shift)
{
    struct xpvhv_aux *aux = HvAUX(stash);
    PADNAMELIST *fields = aux->xhv_class_fields;
    for (SSize_t i = 0; fields && i <= PadnamelistMAX(fields); i++) {
        PADNAME *pn = PadnamelistARRAY(fields)[i];
        if (!pn || !PadnameIsFIELD(pn) || PadnameFIELDINFO(pn)->is_inherited)
            continue;

        const struct padname_fieldinfo *fi = PadnameFIELDINFO(pn);
        ObjectFIELDS(instance)[shift + fi->fieldix] =
            S_class_object_field_from_hash(aTHX_ hash, pn);
    }

    if (aux->xhv_class_roles) {
        PADOFFSET offset = aux->xhv_class_superclass
            ? HvAUX(aux->xhv_class_superclass)->xhv_class_next_fieldix : 0;
        for (SSize_t ri = 0; ri <= AvFILL(aux->xhv_class_roles); ri++) {
            HV *role = (HV *)AvARRAY(aux->xhv_class_roles)[ri];
            struct xpvhv_aux *roleaux = HvAUX(role);
            PADNAMELIST *rolefields = roleaux->xhv_class_fields;
            if (rolefields) {
                for (SSize_t i = 0; i <= PadnamelistMAX(rolefields); i++) {
                    PADNAME *pn = PadnamelistARRAY(rolefields)[i];
                    if (!pn || !PadnameIsFIELD(pn) || PadnameFIELDINFO(pn)->is_inherited)
                        continue;
                    const struct padname_fieldinfo *fi = PadnameFIELDINFO(pn);
                    ObjectFIELDS(instance)[shift + offset + fi->relative_fieldix] =
                        S_class_object_field_from_hash(aTHX_ hash, pn);
                }
            }
            offset += class_own_field_count(role);
        }
    }
}

/*
=for apidoc class_object_from_hash

Creates a class object from the owner-keyed shallow hash representation,
sharing its field values and bypassing the constructor.

=cut
*/
SV *
Perl_class_object_from_hash(pTHX_ SV *hashref, SV *classname)
{
    PERL_ARGS_ASSERT_CLASS_OBJECT_FROM_HASH;
    return class_object_restore(hashref, classname, NULL);
}

SV *
Perl_class_object_restore(pTHX_ SV *hashref, SV *classname, SV *payload)
{
    PERL_ARGS_ASSERT_CLASS_OBJECT_RESTORE;

    if (!SvROK(hashref) || SvTYPE(SvRV(hashref)) != SVt_PVHV)
        PERL_THROW_ERROR_OBJECT_CONVERSION_HASH_REFERENCE_REQUIRED();

    bool hydrate = classname == NULL;
    if(hydrate) {
        SV **selfp = hv_fetchs((HV *)SvRV(hashref), "$self", 0);
        payload = selfp ? *selfp : NULL;
        if(!payload || !SvROK(payload) || !SvOBJECT(SvRV(payload)))
            PERL_THROW_ERROR_OBJECT_CONVERSION_SNAPSHOT_SELF_REQUIRED();
    }
    HV *stash = hydrate ? SvSTASH(SvRV(payload)) : gv_stashsv(classname, 0);
    if(!stash)
        PERL_THROW_ERROR_OBJECT_CONVERSION_NATIVE_CLASS_REQUIRED();
    ENTER;
    if(!hydrate && payload && (!SvROK(payload) || SvOBJECT(SvRV(payload))))
        PERL_THROW_ERROR_OBJECT_CONVERSION_PAYLOAD_REFERENCE_REQUIRED();
    SV *result = payload ? newSVsv(payload) : newRV_noinc(newSV(0));
    SAVEFREESV(result);
    MAGIC *old = hydrate && SvMAGICAL(SvRV(result))
        ? mg_find(SvRV(result), PERL_MAGIC_class_storage) : NULL;
    if(old && old->mg_private != CLASS_READY)
        PERL_THROW_ERROR_OBJECT_CONSTRUCTOR_STORAGE_BUSY();
    SV *instance;
    if(old) {
        instance = newSVobject(ObjectMAXFIELD(old->mg_obj) + 1);
        sv_magicext(instance, (SV *)S_class_layout(aTHX_ old->mg_obj),
            PERL_MAGIC_class_storage, NULL, NULL, 0);
    }
    else
        instance = S_class_new_storage(aTHX_ stash, NULL);
    SAVEFREESV(instance);
    AV *layout = S_class_layout(aTHX_ instance);
    AV *classes = (AV *)AvARRAY(layout)[CLASS_LAYOUT_CLASSES];
    S_class_check_snapshot_owners(aTHX_ classes);
    const PADOFFSET *shifts = (const PADOFFSET *)SvPVX(AvARRAY(layout)[CLASS_LAYOUT_SHIFTS]);
    for(SSize_t i = 0; i <= AvFILL(classes); i++) {
        HV *decl = (HV *)AvARRAY(classes)[i];
        const PADOFFSET shift = shifts[i];
        struct xpvhv_aux *aux = HvAUX(decl);
        PADOFFSET prefix = aux->xhv_class_superclass
            ? HvAUX(aux->xhv_class_superclass)->xhv_class_next_fieldix : 0;
        if(aux->xhv_class_next_fieldix == prefix)
            continue;
        SV *owner = newSVhek_mortal(HvNAME_HEK(decl));
        HE *he = hv_fetch_ent((HV *)SvRV(hashref), owner, 0, 0);
        SV *bucket = he ? HeVAL(he) : NULL;
        if(!bucket || !SvROK(bucket) || SvTYPE(SvRV(bucket)) != SVt_PVHV)
            PERL_THROW_ERROR_OBJECT_CONVERSION_OWNER_BUCKET_REQUIRED(owner);
        S_class_object_fields_from_hash(aTHX_ (HV *)SvRV(bucket), decl, instance, shift);
    }
    if(!hydrate && SvOBJECT(SvRV(result)))
        PERL_THROW_ERROR_OBJECT_CONVERSION_PAYLOAD_REFERENCE_REQUIRED();
    if(!class_storage(result)) {
        if(!hydrate)
            sv_bless(result, stash);
        sv_magicext(SvRV(result), instance, PERL_MAGIC_class_storage, NULL, NULL, 0);
        mg_find(SvRV(result), PERL_MAGIC_class_storage)->mg_private = CLASS_READY;
    }
    SvREFCNT_inc_simple_void_NN(result);
    LEAVE;
    return result;
}

/* OP_METHSTART is an UNOP_AUX whose AUX list contains
 *   [0].uv = count of fieldbinding pairs
 *   [1].uv = maximum fieldidx found in the binding list
 *   [...] = pairs of (padix, fieldix) to bind in .uv fields
 */

/* TODO: People would probably expect to find this in pp.c  ;) */
PP(pp_methstart)
{
    bool self_in_pad = PL_op->op_private & OPpSELF_IN_PAD;
    SV *self;
    if (self_in_pad)
        self = PAD_SVl(PADIX_SELF);
    else
        /* note that if AvREAL(@_), be careful not to leak self:
         * so keep it in @_ for now, and only shift it later */
        self = *(av_fetch(GvAV(PL_defgv), 0, 1));
    SV *rv = NULL;

    /* pp_methstart happens before the first OP_NEXTSTATE of the method body,
     * meaning PL_curcop still points at the callsite. This is useful for
     * croak() messages. However, it means we have to find our current stash
     * via a different technique.
     */
    CV *curcv;
    if(LIKELY(CxTYPE(CX_CUR()) == CXt_SUB))
        curcv = CX_CUR()->blk_sub.cv;
    else
        curcv = find_runcv(NULL);

    if(!SvROK(self) || !SvOBJECT((rv = SvRV(self)))) {
        HEK *namehek = CvGvNAME_HEK(curcv);
        namehek ? PERL_THROW_ERROR_OBJECT_METHOD_CALL_NAMED_NATIVE_INSTANCE_REQUIRED(namehek) : PERL_THROW_ERROR_OBJECT_METHOD_CALL_ANONYMOUS_NATIVE_INSTANCE_REQUIRED();
    }
    SV *instance = class_storage(self);
    if(!instance)
        PERL_THROW_ERROR_OBJECT_METHOD_CALL_STORAGE_REQUIRED();

    HV *owner = S_class_field_owner(aTHX_ self, instance, curcv);
    PADOFFSET class_shift;
    if(!owner && !CvSTASH(curcv))
        PERL_THROW_ERROR_OBJECT_METHOD_CALL_STORAGE_REQUIRED();
    if(!owner || !S_class_layout_shift(aTHX_ instance, owner, &class_shift))
        PERL_THROW_ERROR_OBJECT_METHOD_CALL_INVOCANT_CLASS_INCOMPATIBLE(CvSTASH(curcv), SvSTASH(rv));

    if (!self_in_pad) {
        save_clearsv(&PAD_SVl(PADIX_SELF));
        sv_setsv(PAD_SVl(PADIX_SELF), self);
    }

    UNOP_AUX_item *aux = cUNOP_AUX->op_aux;
    if(aux) {
        assert(SvTYPE(instance) == SVt_PVOBJ);
        SV **fieldp = ObjectFIELDS(instance);

        /* Check for a per-CV fieldix offset (set during role composition).
         * Role methods carry role-local field indices in their OP_METHSTART
         * aux; when composed into a class with existing fields, the indices
         * need to be offset. The offset is stored in pad slot
         * PADIX_ROLE_OFFSET. For non-role CVs, the slot is undef (SvIOK
         * false), so this is a single flag test. */
        PADOFFSET fieldix_offset = class_shift;
        {
            SV *offset_sv = PAD_SVl(PADIX_ROLE_OFFSET);
            if(UNLIKELY(SvIOK(offset_sv)))
                fieldix_offset += SvUVX(offset_sv);
        }
        U32 fieldcount = (aux++)->uv;
        aux++; /* compile-time maximum does not include cross-owner aliases */

        for(Size_t i = 0; i < fieldcount; i++) {
            PADOFFSET padix   = (aux++)->uv;
            PADOFFSET fieldix = (aux++)->uv + fieldix_offset;
            PADNAME *pn = PadnamelistARRAY(PadlistNAMES(CvPADLIST(curcv)))[padix];
            struct padname_fieldinfo *fi = PadnameFIELDINFO(pn);
            if(fi->is_inherited) {
                PADOFFSET shift;
                if(!S_class_layout_shift(aTHX_ instance, fi->storage_owner, &shift))
                    PERL_THROW_ERROR_OBJECT_FIELD_INHERITANCE_OWNER_MISSING(PadnameSV(pn));
                fieldix = fi->fieldix + shift;
            }
            if(fieldix < 0 || fieldix > ObjectMAXFIELD(instance))
                PERL_THROW_ERROR_OBJECT_METHOD_CALL_STORAGE_REQUIRED();

            /* Defend against fields that don't yet exist; e.g. because of
             * method invoked during DESTROY of an aborted constructor
             *   See also https://github.com/Perl/perl5/issues/22278
             */
            if(fieldp[fieldix]) {
                save_padsv(padix);
                PAD_SVl(padix) = SvREFCNT_inc(fieldp[fieldix]);
            }
        }
    }

    if (!self_in_pad) {
        /* safe to shift and free self now */
        self = av_shift(GvAV(PL_defgv));
        if (AvREAL(GvAV(PL_defgv)))
            SvREFCNT_dec_NN(self);
    }

    if(PL_op->op_private & OPpINITFIELDS) {
        SV *params = *av_fetch(GvAV(PL_defgv), 0, 0);
        if(params && SvTYPE(params) == SVt_PVHV) {
            save_padsv(PADIX_PARAMS);
            PAD_SVl(PADIX_PARAMS) = SvREFCNT_inc(params);
        }
    }

    return NORMAL;
}

PERL_STATIC_INLINE SV *
S_class_accessor_field(pTHX_ CV *cv, SV *objr)
{
    if(!SvROK(objr) || !SvOBJECT(SvRV(objr))) {
        HEK *namehek = CvGvNAME_HEK(cv);
        if(namehek)
            PERL_THROW_ERROR_OBJECT_METHOD_CALL_NAMED_NATIVE_INSTANCE_REQUIRED(namehek);
        PERL_THROW_ERROR_OBJECT_METHOD_CALL_ANONYMOUS_NATIVE_INSTANCE_REQUIRED();
    }
    SV *instance = class_storage(objr);
    if(!instance)
        PERL_THROW_ERROR_OBJECT_METHOD_CALL_STORAGE_REQUIRED();

    HV *provider = CvSTASH(cv);
    HV *owner = provider;
    PADOFFSET fieldix = CvXSUBANY(cv).any_ssize;
    if(HvSTASH_IS_ROLE(provider)) {
        /* An accessor called through its role has no fixed consumer. */
        AV *classes = (AV *)AvARRAY(S_class_layout(aTHX_ instance))[CLASS_LAYOUT_CLASSES];
        owner = NULL;
        for(SSize_t i = AvFILL(classes); i >= 0; i--) {
            HV *decl = (HV *)AvARRAY(classes)[i];
            PADOFFSET offset;
            if(S_class_role_offset(aTHX_ decl, provider, &offset)) {
                owner = decl;
                fieldix += S_class_own_field_base(aTHX_ provider) + offset;
                break;
            }
        }
    }

    PADOFFSET shift;
    if(!owner || !S_class_layout_shift(aTHX_ instance, owner, &shift))
        PERL_THROW_ERROR_OBJECT_METHOD_CALL_INVOCANT_CLASS_INCOMPATIBLE(
            provider, SvSTASH(SvRV(objr)));

    if(fieldix < 0) {
        PADNAME *pn = padnamelist_fetch(HvAUX(provider)->xhv_class_fields, -1 - fieldix);
        struct padname_fieldinfo *fi = PadnameFIELDINFO(pn);
        if(!S_class_layout_shift(aTHX_ instance, fi->storage_owner, &shift))
            PERL_THROW_ERROR_OBJECT_FIELD_INHERITANCE_OWNER_MISSING(PadnameSV(pn));
        fieldix = fi->fieldix;
    }

    fieldix += shift;
    if(fieldix < 0 || fieldix > ObjectMAXFIELD(instance) || !ObjectFIELDS(instance)[fieldix])
        PERL_THROW_ERROR_OBJECT_METHOD_CALL_STORAGE_REQUIRED();

    SV *field = ObjectFIELDS(instance)[fieldix];
    /* Field magic can rebless the invocant and release its storage. */
    SAVEFREESV(SvREFCNT_inc_simple_NN(field));
    return field;
}

PERL_STATIC_INLINE SV *
S_class_reader_common(pTHX_ CV *cv)
{
    dXSARGS;
    if (items != 1) {
        SV* cvname = newSV_type_mortal(SVt_PV);
        gv_fullname4(cvname, CvGV(cv), NULL, TRUE);

        /* diag_listed_as: Too many arguments for subroutine '%s' (got %d; expected %d) */
        PERL_THROW_ERROR_CALL_BINDING_ARITY_SUBROUTINE_COUNT_MISMATCH(
            PERL_DIAG_SEL_ARGUMENT_COUNT_TOO_MANY, cvname, (UV)items,
            PERL_DIAG_SEL_ARG_BOUND_EXACT, 1);
    }

    SV *objr = *PL_stack_sp;
#ifdef PERL_RC_STACK
    assert(SvREFCNT(objr) > 1); /* Will get decremented by AV/HV reader in list context */
    if (UNLIKELY(SvREFCNT(objr) == 1)) { /* Just in case it happens on a non-DEBUGGING build */
        (void)sv_2mortal(SvREFCNT_inc_NN(objr));
    }
#endif
    return S_class_accessor_field(aTHX_ cv, objr);
}

XS(class_reader_sv_xsub);
XS(class_reader_sv_xsub)
{
    SV *const fsv = S_class_reader_common(aTHX_ cv);
    SvGETMAGIC(fsv);

    U8 gimme = GIMME_V;
    if (gimme == G_VOID) {
        rpp_popfree_1();
        return;
    }

    dXSTARG;
    SV *rsv = SvROK(fsv) ? sv_newmortal() : TARG;

    /* TODO - optimize bodiless assignment here and in class_writer_sv_xsub */
    sv_setsv_flags(rsv, fsv, SV_DO_COW_SVSETSV|SV_NOSTEAL);

    rpp_replace_1_1_NN(rsv);
    return;
}

XS(class_reader_av_xsub);
XS(class_reader_av_xsub)
{
    SV *const fsv = S_class_reader_common(aTHX_ cv);
    SvGETMAGIC(fsv);
    assert(SvTYPE(fsv) == SVt_PVAV);

    const size_t count = av_count((AV*)fsv);

    U8 gimme = GIMME_V;
    switch (gimme) {
        case G_VOID:
          rpp_popfree_1_NN();
          return;
        case G_SCALAR:
        {
            dXSTARG;
            TARGi(count, 0);
            rpp_replace_1_1_NN(TARG);
            return;
        }
        case G_LIST:
        {
            rpp_popfree_1_NN();
            rpp_extend(count);
#ifndef PERL_RC_STACK
                /* Note: rpp_push_1_norc() calls sv_2mortal(), which will
                 * extend the mortals stack should this turn out to be
                 * insuffient when handling a tied array. */
            EXTEND_MORTAL(count);
#endif

            AV* const av = (AV*)fsv;
            /* This is very like S_pushav in pp_hot.c, but instead of
             * the retrieved SV onto the stack it pushes a copy. */
            if (UNLIKELY(SvMAGICAL(av))) {
                PADOFFSET i;
                for (i=0; i < (PADOFFSET)count; i++) {
                    SV ** const svp = av_fetch(av, i, FALSE);
                    if (LIKELY(svp))
                        rpp_push_1_norc(newSVsv_flags_NN(*svp, SV_GMAGIC|SV_DO_COW_SVSETSV));
                    else if (UNLIKELY(PL_op->op_flags & OPf_MOD))
                        rpp_push_1_norc(av_nonelem(av,i));
                    else
                        rpp_push_IMM(&PL_sv_undef);
                }
            } else {
                PADOFFSET i;
                for (i=0; i < (PADOFFSET)count; i++) {
                    SV* sv = AvARRAY(av)[i];
                    if (LIKELY(sv))
                        rpp_push_1_norc(newSVsv_flags_NN(sv, SV_GMAGIC|SV_DO_COW_SVSETSV));
                    else
                        rpp_push_IMM(&PL_sv_undef);
                }
            }
            return;
        }
    }
    NOT_REACHED;
}

XS(class_reader_hv_xsub);
XS(class_reader_hv_xsub)
{
    SV *const fsv = S_class_reader_common(aTHX_ cv);
    SvGETMAGIC(fsv);
    assert(SvTYPE(fsv) == SVt_PVHV);

    const Size_t nkeys = HvUSEDKEYS(fsv);

    U8 gimme = GIMME_V;
    switch (gimme) {
        case G_VOID:
            rpp_popfree_1_NN();
            return;
        case G_SCALAR:
        {
            dXSTARG;
            TARGi(nkeys, 1);
            rpp_replace_1_1_NN(targ);
            return;
        }
        case G_LIST:
        {
            rpp_popfree_1_NN();

            HV *hv = MUTABLE_HV(fsv);
            bool tied = SvRMAGICAL(hv) && (mg_find(MUTABLE_SV(hv), PERL_MAGIC_tied)
#ifdef DYNAMIC_ENV_FETCH  /* might not know number of keys yet */
                                        || mg_find(MUTABLE_SV(hv), PERL_MAGIC_env)
#endif
            );

            if (tied) { /* HvUSEDKEYS(fsv) cannot be relied upon here */
                HE *entry;
                while ((entry = hv_iternext(hv))) {
                    rpp_extend(2);
#ifndef PERL_RC_STACK
                    /* hv_iterkeysv and hv_iterval (for tied hashes)
                     * return a sv_newmortal() SV. */
                    rpp_push_1(hv_iterkeysv(entry));
                    rpp_push_1(hv_iterval(hv, entry));
#else
                    /* We don't want to return mortal SVs */
                    rpp_push_1_norc(newSVhek(HeKEY_hek(entry)));

                    SV* const valsv = newSV_type(SVt_NULL);
                    if (HeKLEN(entry) == HEf_SVKEY)
                        mg_copy(MUTABLE_SV(hv), valsv, (char*)HeKEY_sv(entry), HEf_SVKEY);
                    else
                        mg_copy(MUTABLE_SV(hv), valsv, HeKEY(entry), HeKLEN(entry));
                    rpp_push_1_norc(valsv);

#endif
                }
            } else if (nkeys) {
                assert(nkeys <= (Size_t_MAX >> 1));
                SSize_t ext = nkeys * 2;
                (void)hv_iterinit(hv);
#ifndef PERL_RC_STACK
                EXTEND_MORTAL(ext);
#endif
                rpp_extend(ext);

                HE *entry;
                while ((entry = hv_iternext(hv))) {
                    rpp_push_1_norc(newSVhek(HeKEY_hek(entry)));
                    rpp_push_1_norc(newSVsv(HeVAL(entry)));
                }
            }
            return;
        }
    }
    NOT_REACHED;
}

XS(class_writer_sv_xsub);
XS(class_writer_sv_xsub)
{
    dXSARGS;

    if (items != 2) {
        SV* cvname = newSV_type_mortal(SVt_PV);
        gv_fullname4(cvname, CvGV(cv), NULL, TRUE);

        /* diag_listed_as: Too few arguments for subroutine '%s' (got %d; expected %d) */
        /* diag_listed_as: Too many arguments for subroutine '%s' (got %d; expected %d) */
        PERL_THROW_ERROR_CALL_BINDING_ARITY_SUBROUTINE_COUNT_MISMATCH(
            items < 2 ? PERL_DIAG_SEL_ARGUMENT_COUNT_TOO_FEW
                      : PERL_DIAG_SEL_ARGUMENT_COUNT_TOO_MANY,
            cvname, (UV)items, PERL_DIAG_SEL_ARG_BOUND_EXACT, 2);
    }

    SV *const fsv = S_class_accessor_field(aTHX_ cv, ST(0));
    assert(SvTYPE(fsv) <= SVt_PVMG);

    SV *argsv = ST(1);

    /* TODO - optimize bodiless assignment here and in class_reader_sv_xsub */
    sv_setsv_flags(fsv, argsv, SV_DO_COW_SVSETSV|SV_NOSTEAL);
    SvSETMAGIC(fsv);

    U8 gimme = GIMME_V;
    if (gimme == G_VOID) {
        rpp_popfree_2_NN();
    } else {
        rpp_popfree_1_NN();
    }
    return;
}

static bool
S_is_field_accessor(const CV *cv)
{
    if (!CvISXSUB(cv))
        return FALSE;
    XSUBADDR_t xsub = CvXSUB(cv);
    return xsub == class_reader_sv_xsub || xsub == class_reader_av_xsub ||
           xsub == class_reader_hv_xsub || xsub == class_writer_sv_xsub;
}

U8
Perl_class_method_flags(pTHX_ HV *owner, SV *name, const CV *cv)
{
    PERL_ARGS_ASSERT_CLASS_METHOD_FLAGS;
    if (CvISXSUB(cv)) {
        XSUBADDR_t xsub = CvXSUB(cv);
        if (S_is_field_accessor(cv))
            return CLASS_METHOD_GENERATED | (xsub == class_writer_sv_xsub
                                             ? CLASS_METHOD_WRITER : CLASS_METHOD_READER);
        if (xsub == injected_constructor || xsub == class_does)
            return CLASS_METHOD_GENERATED;
    }
    else if (HvSTASH_IS_ROLE(owner) && CvIsMETHOD(cv) && !CvROOT(cv)) {
        const proto_role_t *proto = HvAUX(owner)->xhv_class_proto_role;
        if (proto) {
            for (UV i = 0; i < proto->method_count; i++)
                if (sv_eq(name, proto->method_slots[i].name))
                    return proto->method_slots[i].cv ? 0 : CLASS_METHOD_REQUIRED;
        }
        if (CvFORWARD_DECL(cv))
            return CLASS_METHOD_REQUIRED;
    }
    return 0;
}

static void
S_class_index_field(pTHX_ HV *index, PADOFFSET slot, PADNAME *field)
{
    const char *key = (const char *)&slot;
    if (!hv_exists(index, key, sizeof(slot)))
        (void)hv_store(index, key, sizeof(slot), newSVuv(PTR2UV(field)), 0);
}

static HV *
S_class_accessor_index(pTHX_ HV *stash)
{
    const struct xpvhv_aux *aux = HvAUX(stash);
    const bool relative = HvSTASH_IS_ROLE(stash);
    HV *index = MUTABLE_HV(newSV_type_mortal(SVt_PVHV));
    PADNAMELIST *fields = aux->xhv_class_fields;

    for (SSize_t i = 0; fields && i <= PadnamelistMAX(fields); i++) {
        PADNAME *field = PadnamelistARRAY(fields)[i];
        if (!field || !PadnameIsFIELD(field))
            continue;
        const struct padname_fieldinfo *info = PadnameFIELDINFO(field);
        if (info->is_inherited && info->fieldix != (PADOFFSET)-1)
            S_class_index_field(aTHX_ index, -1 - info->relative_fieldix, field);
        else
            S_class_index_field(aTHX_ index,
                relative || info->fieldix == (PADOFFSET)-1
                ? info->relative_fieldix : info->fieldix, field);
    }

    /* A class copy of a role accessor stores its index in the
     * consumer's layout rather than the role's own index. */
    PADOFFSET base = aux->xhv_class_superclass
        ? HvAUX(aux->xhv_class_superclass)->xhv_class_next_fieldix : 0;
    AV *roles = aux->xhv_class_roles;
    for (SSize_t ri = 0; roles && ri <= AvFILLp(roles); ri++) {
        HV *role = MUTABLE_HV(AvARRAY(roles)[ri]);
        fields = HvAUX(role)->xhv_class_fields;
        for (SSize_t i = 0; fields && i <= PadnamelistMAX(fields); i++) {
            PADNAME *field = PadnamelistARRAY(fields)[i];
            if (field && PadnameIsFIELD(field))
                S_class_index_field(aTHX_ index,
                    base + PadnameFIELDINFO(field)->relative_fieldix, field);
        }
        base += class_own_field_count(role);
    }
    return index;
}

PADNAME *
Perl_class_method_field(pTHX_ const CV *cv, HV *layouts)
{
    PERL_ARGS_ASSERT_CLASS_METHOD_FIELD;
    if (!S_is_field_accessor(cv))
        return NULL;
    HV *stash = CvSTASH(cv);
    if (!stash || !HvSTASH_IS_CLASS_OR_ROLE(stash))
        return NULL;

    const char *identity = (const char *)&stash;
    SV **saved = hv_fetch(layouts, identity, sizeof(stash), 0);
    HV *index;
    if (saved)
        index = MUTABLE_HV(*saved);
    else {
        index = S_class_accessor_index(aTHX_ stash);
        (void)hv_store(layouts, identity, sizeof(stash),
                       SvREFCNT_inc_simple_NN(MUTABLE_SV(index)), 0);
    }

    const PADOFFSET slot = CvXSUBANY(cv).any_ssize;
    SV **field = hv_fetch(index, (const char *)&slot, sizeof(slot), 0);
    return field ? INT2PTR(PADNAME *, SvUVX(*field)) : NULL;
}

static void
invoke_class_seal(pTHX_ void *arg_)
{
    class_seal_stash((HV *)arg_);
}

static void
invoke_role_seal(pTHX_ void *arg_)
{
    role_seal_stash((HV *)arg_);
}

void
Perl_class_setup_stash(pTHX_ HV *stash)
{
    PERL_ARGS_ASSERT_CLASS_SETUP_STASH;

    assert(HvHasAUX(stash));

    if(HvSTASH_IS_CLASS(stash)) {
        PERL_THROW_ERROR_OBJECT_DEFINITION_CLASS_REOPEN_FORBIDDEN(stash);
    }

    {
        SV *isaname = newSVpvf("%" HEKf "::ISA", HvNAME_HEK(stash));
        sv_2mortal(isaname);

        AV *isa = get_av(SvPV_nolen(isaname), (SvFLAGS(isaname) & SVf_UTF8));

        if(isa && av_count(isa) > 0)
            PERL_THROW_ERROR_OBJECT_DEFINITION_CLASS_EXISTING_ISA_FORBIDDEN(stash);
    }

    char *classname = HvNAME(stash);
    U32 nameflags = HvNAMEUTF8(stash) ? SVf_UTF8 : 0;

    /* TODO:
     *   Set some kind of flag on the stash to point out it's a class
     *   Allocate storage for all the extra things a class needs
     *     See https://github.com/leonerd/perl5/discussions/1
     */

    /* Keep the generated construction path available to custom new subs. */
    {
        SV *newname = Perl_newSVpvf(aTHX_ "%s::CONSTRUCT", classname);
        SAVEFREESV(newname);

        CV *newcv = newXS_flags(SvPV_nolen(newname), injected_constructor, __FILE__, NULL, nameflags);
        CvSTASH_set(newcv, stash);
    }

    /* Expose the nominal role query on class-system classes.  It is
     * deliberately installed here rather than in UNIVERSAL: ordinary Perl
     * packages must remain free to use their existing DOES() fallback. */
    {
        SV *does_name = Perl_newSVpvf(aTHX_ "%s::does", classname);
        SAVEFREESV(does_name);

        CV *does_cv = newXS_flags(SvPV_nolen(does_name), class_does,
                                 __FILE__, NULL, nameflags);
        CvSTASH_set(does_cv, stash);
    }

    struct xpvhv_aux *aux = HvAUX(stash);
    aux->xhv_class_accept_blessed     = 0;
    aux->xhv_class_legacy_parent      = NULL;
    aux->xhv_class_superclass         = NULL;
    aux->xhv_class_initfields_cv      = NULL;
    aux->xhv_class_adjust_blocks      = NULL;
    aux->xhv_class_fields             = NULL;
    aux->xhv_class_next_fieldix       = 0;
    aux->xhv_class_param_map          = NULL;
    aux->xhv_class_pending_method_cvs = NULL;
    aux->xhv_class_direct_roles      = NULL;
    aux->xhv_class_roles              = NULL;
    aux->xhv_class_proto_role         = proto_role_new(stash);

    aux->xhv_aux_flags |= HvAUXf_IS_CLASS;

    SAVEDESTRUCTOR_X(invoke_class_seal, stash);

    /* Prepare a suspended compcv for parsing field init expressions */
    {
        I32 floor_ix = start_subparse(FALSE, 0);

        CvIsMETHOD_on(PL_compcv);

        /* We don't want to make `$self` visible during the expression but we
         * still need to give it a name. Make it unusable from pure perl
         */
        PADOFFSET padix = pad_add_name_pvs("$(self)", 0, NULL, NULL);
        assert(padix == PADIX_SELF);

        padix = pad_add_name_pvs("%(params)", 0, NULL, NULL);
        assert(padix == PADIX_PARAMS);

        padix = pad_add_name_pvs("$(role_offset)", 0, NULL, NULL);
        assert(padix == PADIX_ROLE_OFFSET);

    padix = pad_add_name_pvs("$(field_owner)", 0, NULL, NULL);
    assert(padix == PADIX_FIELD_OWNER);


        PERL_UNUSED_VAR(padix);

        Newx(aux->xhv_class_suspended_initfields_compcv, 1, struct suspended_compcv);
        suspend_compcv(aux->xhv_class_suspended_initfields_compcv);

        LEAVE_SCOPE(floor_ix);
    }
}

#define split_package_ver(value, pkgname, pkgversion)  S_split_package_ver(aTHX_ value, pkgname, pkgversion)
static const char *S_split_package_ver(pTHX_ SV *value, SV *pkgname, SV *pkgversion)
{
    const char *start = SvPVX(value),
               *p     = start,
               *end   = start + SvCUR(value);

    while(*p && !isSPACE_utf8_safe(p, end))
        p += UTF8SKIP(p);

    sv_setpvn(pkgname, start, p - start);
    if(SvUTF8(value))
        SvUTF8_on(pkgname);

    Size_t advance;
    while(*p && (advance = isSPACE_utf8_safe(p, end)))
        p += advance;

    if(*p) {
        /* scan_version() gets upset about trailing content. We need to extract
         * exactly what it wants
         */
        start = p;
        if(*p == 'v')
            p++;
        while(*p && strchr("0123456789._", *p))
            p++;
        SV *tmpsv = newSVpvn(start, p - start);
        SAVEFREESV(tmpsv);

        scan_version(SvPVX(tmpsv), pkgversion, FALSE);
    }

    while(*p && (advance = isSPACE_utf8_safe(p, end)))
        p += advance;

    return p;
}

#define ensure_module_version(module, version)  S_ensure_module_version(aTHX_ module, version)
static void S_ensure_module_version(pTHX_ SV *module, SV *version)
{
    ENTER;

    PUSHMARK(PL_stack_sp);
    rpp_xpush_2(module, version);
    call_method("VERSION", G_VOID);

    LEAVE;
}

#define split_attr_nameval(sv, namp, valp)  S_split_attr_nameval(aTHX_ sv, namp, valp)
static void S_split_attr_nameval(pTHX_ SV *sv, SV **namp, SV **valp)
{
    STRLEN svlen = SvCUR(sv);
    U32 do_utf8 = SvUTF8(sv) ? SVf_UTF8 : 0;

    const char *paren_at = (const char *)memchr(SvPVX(sv), '(', svlen);
    if(paren_at) {
        STRLEN namelen = paren_at - SvPVX(sv);

        if(SvPVX(sv)[svlen-1] != ')')
            /* Should be impossible to reach this by parsing regular perl code
             * by as class_apply_attributes() is XS-visible API it might still
             * be reachable. As it's likely unreachable by normal perl code,
             * don't bother listing it in perldiag.
             */
            /* diag_listed_as: SKIPME */
            PERL_THROW_ERROR_OBJECT_DEFINITION_ATTRIBUTE_VALUE_UNTERMINATED();
        *namp = newSVpvn_flags(SvPVX(sv), namelen, SVs_TEMP|do_utf8);

        const char *value_at = paren_at + 1;
        const char *value_end = SvPVX(sv) + svlen - 1;

        /* TODO: We're only obeying ASCII whitespace here */

        /* Trim whitespace at the start */
        while(value_at < value_end && isSPACE(*value_at))
            value_at += 1;
        while(value_end > value_at && isSPACE(value_end[-1]))
            value_end -= 1;

        if(value_end > value_at)
            *valp = newSVpvn_flags(value_at, value_end - value_at, SVs_TEMP|do_utf8);
        else
            *valp = NULL;
    }
    else {
        *namp = sv;
        *valp = NULL;
    }
}

static void
apply_class_attribute_isa(pTHX_ HV *stash, SV *value)
{
    if(HvSTASH_IS_ROLE(stash))
        PERL_THROW_ERROR_OBJECT_COMPOSITION_INHERITANCE_ROLE_ISA_FORBIDDEN();

    assert(HvSTASH_IS_CLASS(stash));
    struct xpvhv_aux *aux = HvAUX(stash);

    /* Parse `value` into name + version */
    SV *superclassname = sv_newmortal(), *superclassver = sv_newmortal();
    const char *end = split_package_ver(value, superclassname, superclassver);
    if(*end)
        PERL_THROW_ERROR_OBJECT_COMPOSITION_INHERITANCE_ISA_ATTRIBUTE_TRAILING_TEXT(end);

    if(aux->xhv_class_superclass || aux->xhv_class_legacy_parent)
        PERL_THROW_ERROR_OBJECT_COMPOSITION_INHERITANCE_SUPERCLASS_ALREADY_ASSIGNED();

    HV *superstash = gv_stashsv(superclassname, 0);
    bool have_parent = superstash && HvSTASH_IS_CLASS_OR_ROLE(superstash);
    if(superstash && !have_parent) {
        /* A::B creates an A stash before A.pm has been loaded. Namespace
         * entries alone do not establish a conventional parent definition. */
        HE *he;
        hv_iterinit(superstash);
        while((he = hv_iternext(superstash))) {
            STRLEN len;
            const char *key = HePV(he, len);
            if(len < 2 || !memEQ(key + len - 2, "::", 2)) {
                have_parent = true;
                break;
            }
        }
    }
    if (!have_parent) {
        /* Try to `require` the module then attempt a second time */
        load_module(PERL_LOADMOD_NOIMPORT, newSVsv(superclassname), NULL, NULL);
        superstash = gv_stashsv(superclassname, 0);
    }
    if(!superstash || HvSTASH_IS_ROLE(superstash))
        PERL_THROW_ERROR_OBJECT_COMPOSITION_INHERITANCE_NATIVE_SUPERCLASS_REQUIRED(superclassname);

    if(superclassver && SvOK(superclassver))
        ensure_module_version(superclassname, superclassver);

    /* TODO: Suuuurely there's a way to fetch this neatly with stash + "ISA"
     * You'd think that GvAV() of hv_fetchs() would do it, but no, because it
     * won't lazily create a proper (magical) GV if one didn't already exist.
     */
    {
        SV *isaname = newSVpvf("%" HEKf "::ISA", HvNAME_HEK(stash));
        sv_2mortal(isaname);

        AV *isa = get_av(SvPV_nolen(isaname), GV_ADD | (SvFLAGS(isaname) & SVf_UTF8));

        ENTER;

        /* Temporarily remove the SVf_READONLY flag */
        SAVESETSVFLAGS((SV *)isa, SVf_READONLY|SVf_PROTECT, SVf_READONLY|SVf_PROTECT);
        SvREADONLY_off((SV *)isa);

        av_push(isa, newSVsv(superclassname));

        LEAVE;
    }

    if(!HvSTASH_IS_CLASS(superstash)) {
        aux->xhv_class_legacy_parent = (HV *)SvREFCNT_inc(superstash);
        return;
    }

    aux->xhv_class_superclass = (HV *)SvREFCNT_inc(superstash);

    struct xpvhv_aux *superaux = HvAUX(superstash);

    /* Don't copy next_fieldix from the parent here. Field indices are now
     * assigned as class-relative values during parsing and resolved to
     * absolute indices at seal time. The base offset from the superclass
     * will be applied during class_seal_stash().
     */

    if(superaux->xhv_class_param_map) {
        aux->xhv_class_param_map = newHVhv(superaux->xhv_class_param_map);
    }
}

static void
S_apply_one_role(pTHX_ struct xpvhv_aux *aux, SV *namesv)
{
    SV *rolename = sv_newmortal(), *rolever = sv_newmortal();
    const char *end = split_package_ver(namesv, rolename, rolever);
    if(*end)
        PERL_THROW_ERROR_OBJECT_COMPOSITION_DOES_ATTRIBUTE_TRAILING_TEXT(end);

    HV *rolestash = gv_stashsv(rolename, 0);
    if (!rolestash) {
        load_module(PERL_LOADMOD_NOIMPORT, newSVsv(rolename), NULL, NULL);
        rolestash = gv_stashsv(rolename, 0);
    }
    if(!rolestash || !HvSTASH_IS_ROLE(rolestash))
        PERL_THROW_ERROR_OBJECT_COMPOSITION_NATIVE_ROLE_REQUIRED(rolestash);

    if(rolever && SvOK(rolever))
        ensure_module_version(rolename, rolever);

    if(!aux->xhv_class_direct_roles)
        aux->xhv_class_direct_roles = newAV();

    av_push(aux->xhv_class_direct_roles, SvREFCNT_inc((SV *)rolestash));
}

static void
apply_class_attribute_does(pTHX_ HV *stash, SV *value)
{
    assert(HvSTASH_IS_CLASS_OR_ROLE(stash));
    struct xpvhv_aux *aux = HvAUX(stash);

    /* Support comma-separated list: :does(R1, R2, R3) */
    const char *p   = SvPVX(value);
    const char *end = p + SvCUR(value);

    while(p < end) {
        /* skip leading whitespace and commas */
        while(p < end && (*p == ',' || isSPACE(*p)))
            p++;
        if(p >= end)
            break;

        /* find end of this entry (up to comma or end) */
        const char *start = p;
        while(p < end && *p != ',')
            p++;

        /* trim trailing whitespace */
        const char *entry_end = p;
        while(entry_end > start && isSPACE(*(entry_end - 1)))
            entry_end--;

        if(entry_end > start) {
            SV *entry = newSVpvn_flags(start, entry_end - start,
                                       SvUTF8(value) ? SVf_UTF8 : 0);
            sv_2mortal(entry);
            S_apply_one_role(aTHX_ aux, entry);
        }
    }
}

static void
apply_class_attribute_accept_blessed(pTHX_ HV *stash, SV *value)
{
    U8 *policy = &HvAUX(stash)->xhv_class_accept_blessed;
    if (HvSTASH_IS_ROLE(stash) || *policy)
        PERL_THROW_ERROR_OBJECT_DEFINITION_ACCEPT_BLESSED_INVALID();
    if (!value) {
        *policy = CLASS_ACCEPT_ANY;
        return;
    }
    for (U8 i = 1; i < PL_sv_reftype_lookup_MAX; i++) {
        const sv_reftype_entry *type = &PL_sv_reftype_lookup[i];
        if (SvCUR(value) == type->len && memEQ(SvPVX(value), type->str, type->len)) {
            *policy = i;
            return;
        }
    }
    PERL_THROW_ERROR_OBJECT_DEFINITION_BLESSED_TYPE_UNKNOWN(value);
}

static struct {
    const char *name;
    bool requires_value;
    void (*apply)(pTHX_ HV *stash, SV *value);
} const class_attributes[] = {
    { .name = "accept_blessed", .apply = &apply_class_attribute_accept_blessed },
    { .name           = "isa",
      .requires_value = true,
      .apply          = &apply_class_attribute_isa,
    },
    { .name           = "does",
      .requires_value = true,
      .apply          = &apply_class_attribute_does,
    },
    { NULL, false, NULL }
};

static void
S_class_apply_attribute(pTHX_ HV *stash, OP *attr)
{
    assert(attr->op_type == OP_CONST);

    SV *name, *value;
    split_attr_nameval(cSVOPx_sv(attr), &name, &value);

    for(int i = 0; class_attributes[i].name; i++) {
        /* TODO: These attribute names are not UTF-8 aware */
        if(!strEQ(SvPVX(name), class_attributes[i].name))
            continue;

        if(class_attributes[i].requires_value && !(value && SvOK(value)))
            PERL_THROW_ERROR_OBJECT_DEFINITION_ATTRIBUTE_VALUE_REQUIRED(name);

        (*class_attributes[i].apply)(aTHX_ stash, value);
        return;
    }

    PERL_THROW_ERROR_OBJECT_DEFINITION_ATTRIBUTE_UNKNOWN(name);
}

void
Perl_class_apply_attributes(pTHX_ HV *stash, OP *attrlist)
{
    PERL_ARGS_ASSERT_CLASS_APPLY_ATTRIBUTES;

    if(!attrlist)
        return;
    if(attrlist->op_type == OP_NULL) {
        op_free(attrlist);
        return;
    }

    if(attrlist->op_type == OP_LIST) {
        OP *o = cLISTOPx(attrlist)->op_first;
        assert(o->op_type == OP_PUSHMARK);
        o = OpSIBLING(o);

        for(; o; o = OpSIBLING(o))
            S_class_apply_attribute(aTHX_ stash, o);
    }
    else
        S_class_apply_attribute(aTHX_ stash, attrlist);

    op_free(attrlist);
}

static void
S_class_deparse_attributes(pTHX_ SV *text, OP *attrs)
{
    if (!attrs || attrs->op_type == OP_NULL)
        return;
    if (attrs->op_type == OP_LIST)
        attrs = OpSIBLING(cLISTOPx(attrs)->op_first);
    for (OP *attr = attrs; attr; attr = OpSIBLING(attr)) {
        sv_catpvs(text, " :");
        sv_catsv(text, cSVOPx_sv(attr));
    }
}

SV *
Perl_class_deparse_header(pTHX_ OP *name, OP *version, OP *attrs, bool is_role)
{
    PERL_ARGS_ASSERT_CLASS_DEPARSE_HEADER;

    SV *text = sv_2mortal(newSVpv(is_role ? "role " : "class ", 0));
    sv_catsv(text, cSVOPx_sv(name));
    if (version) {
        sv_catpvs(text, " ");
        sv_catsv(text, sv_2mortal(vstringify(cSVOPx_sv(version))));
    }
    S_class_deparse_attributes(aTHX_ text, attrs);
    return text;
}

/* A null state op preserves the declaration's location and lexical scope.
 * Its hints belong to the annotation, which is skipped at runtime. */
OP *
Perl_class_deparse_marker(pTHX_ const char *key, SV *value)
{
    PERL_ARGS_ASSERT_CLASS_DEPARSE_MARKER;

    const line_t line = PL_parser->copline;
    COP *cop = (COP *)newSTATEOP(OPf_SPECIAL, NULL, NULL);
    PL_parser->copline = line;
    CopHINTHASH_set(cop,
        cophh_store_pv(CopHINTHASH_get(cop), key, 0, value, 0));
    return (OP *)cop;
}

OP *
Perl_class_deparse_field_header(pTHX_ PADNAME *pn, OP *attrs)
{
    PERL_ARGS_ASSERT_CLASS_DEPARSE_FIELD_HEADER;

    /* A rejected field can leave a placeholder pad name during recovery. */
    if (!pn || !PadnameIsFIELD(pn))
        return newOP(OP_NULL, 0);

    SV *text = newSVpvs("field ");
    if (PadnameTYPE(pn)) {
        sv_catsv(text, newSVhek_mortal(HvNAME_HEK(PadnameTYPE(pn))));
        sv_catpvs(text, " ");
    }
    sv_catpvn_flags(text, PadnamePV(pn), PadnameLEN(pn),
                    PadnameUTF8(pn) ? SV_CATUTF8 : 0);
    S_class_deparse_attributes(aTHX_ text, attrs);
    return newSVOP(OP_CONST, 0, text);
}

OP *
Perl_class_deparse_field(pTHX_ PADNAME *pn, OP *header)
{
    PERL_ARGS_ASSERT_CLASS_DEPARSE_FIELD;

    if (!pn || !PadnameIsFIELD(pn)) {
        op_free(header);
        return newOP(OP_NULL, 0);
    }

    COP *cop = (COP *)class_deparse_marker("B::Deparse/field", cSVOPx_sv(header));
    /* A field declaration still gets its ordinary enclosing state op. */
    cop->op_flags &= ~OPf_SPECIAL;
    op_free(header);

    const struct padname_fieldinfo *fi = PadnameFIELDINFO(pn);
    if (fi->defop) {
        const char *assignment = fi->def_if_undef ? "//="
                               : fi->def_if_false ? "||=" : "=";
        PADNAMELIST *fields = HvAUX(fi->fieldstash)->xhv_class_fields;
        SSize_t index = PadnamelistMAX(fields);
        while (PadnamelistARRAY(fields)[index] != pn) {
            assert(index > 0);
            index--;
        }
        CopHINTHASH_set(cop, cophh_store_pvs(CopHINTHASH_get(cop),
            "B::Deparse/field_operator", sv_2mortal(newSVpv(assignment, 0)), 0));
        CopHINTHASH_set(cop, cophh_store_pvs(CopHINTHASH_get(cop),
            "B::Deparse/field_index", sv_2mortal(newSViv(index)), 0));
    }
    return (OP *)cop;
}

/*

Called when a compilation failure occurs when defining a class.

Returns the given stash to a clean state, as if none of the class has
been defined so a new attempt can be made.

*/

static void
S_class_cleanup_definition(pTHX_ HV *stash)
{
    PERL_ARGS_ASSERT_CLASS_CLEANUP_DEFINITION;

    struct xpvhv_aux *aux = HvAUX(stash);

    SvREFCNT_dec(aux->xhv_class_legacy_parent);
    aux->xhv_class_legacy_parent = NULL;
    SvREFCNT_dec(aux->xhv_class_superclass);
    aux->xhv_class_superclass = NULL;

    /* clean up adjust blocks */
    SvREFCNT_dec(aux->xhv_class_adjust_blocks);
    aux->xhv_class_adjust_blocks = NULL;

    /* name to slot index */
    SvREFCNT_dec(aux->xhv_class_param_map);
    aux->xhv_class_param_map = NULL;

    SvREFCNT_dec(aux->xhv_class_pending_method_cvs);
    aux->xhv_class_pending_method_cvs = NULL;

    /* pending roles */
    SvREFCNT_dec(aux->xhv_class_direct_roles);
    aux->xhv_class_direct_roles = NULL;

    /* composed roles */
    SvREFCNT_dec(aux->xhv_class_roles);
    aux->xhv_class_roles = NULL;

    /* proto-role */
    proto_role_free(aux->xhv_class_proto_role);
    aux->xhv_class_proto_role = NULL;

    /* The saved initializer ops must be restored in the context of the CV
     * whose pad entries contain them before the field defaults are freed. */
    resume_compcv_final(aux->xhv_class_suspended_initfields_compcv);

    /* clean up the ops for defaults for fields, if any, since
       padname_free() doesn't.
    */
    PADNAMELIST *fieldnames = aux->xhv_class_fields;
    if (fieldnames) {
        for(SSize_t i = PadnamelistMAX(fieldnames); i >= 0 ; i--) {
            PADNAME *pn = PadnamelistARRAY(fieldnames)[i];
            op_free(PadnameFIELDINFO(pn)->defop);
            PadnameFIELDINFO(pn)->defop = NULL;
        }
        PadnamelistREFCNT_dec(fieldnames);
        aux->xhv_class_fields = NULL;
    }

    /* clean up methods */
    /* should we keep a separate list of these instead? */
    if (hv_iterinit(stash)) {
        HE *he;
        while ((he = hv_iternext(stash)) != NULL) {
            STRLEN klen;
            const char * const kpv = HePV(he, klen);
            SV *entry = HeVAL(he);
            CV *cv = NULL;
            if (SvTYPE(entry) == SVt_PVGV
                && (cv = GvCV((GV*)entry))
                && (CvIsMETHOD(cv) || memEQs(kpv, klen, "new")
                    || memEQs(kpv, klen, "CONSTRUCT"))) {
                SvREFCNT_dec_NN(cv);
                GvCV_set((GV*)entry, NULL);
            }
            else if (SvROK(entry)) {
                SV *sv = SvRV(entry);
                if (SvTYPE(sv) == SVt_PVCV
                         && (CvIsMETHOD((CV*)sv) || memEQs(kpv, klen, "new")
                             || memEQs(kpv, klen, "CONSTRUCT"))) {
                    (void)hv_delete(stash, kpv, HeUTF8(he) ? -(I32)klen : (I32)klen,
                                    G_DISCARD);
                }
            }
        }
        ++PL_sub_generation;
    }

    /* field clean up */
    SvREFCNT_dec(PL_compcv);
    Safefree(aux->xhv_class_suspended_initfields_compcv);
    aux->xhv_class_suspended_initfields_compcv = NULL;

    /* remove any ISA entries */
    SV *isaname = sv_2mortal(newSVpvf("%" HEKf "::ISA", HvNAME_HEK(stash)));

    AV *isa = get_av(SvPV_nolen(isaname), (SvFLAGS(isaname) & SVf_UTF8));
    if (isa) {
        /* we make this read-only above since class-keyword
           classes manage ISA themselves, the class has failed to
           load, so we no longer manage it.
        */
        SvREADONLY_off((SV *)isa);
        av_clear(isa);
    }

    /* no longer a class or role */
    aux->xhv_aux_flags &= ~(HvAUXf_IS_CLASS | HvAUXf_IS_ROLE);
}

/* Build the OP_METHSTART field-binding aux for a single method CV.
 * Scans the CV's pad for field PADNAMEs and builds an aux array of
 * (padix, fieldix) pairs. Skips CVs whose OP_METHSTART already has aux.
 */
#define class_seal_method_fieldmap(cv)  S_class_seal_method_fieldmap(aTHX_ cv)
static void
S_class_seal_method_fieldmap(pTHX_ CV *cv)
{
    cv = method_body(cv);
    if(CvISXSUB(cv) || !CvROOT(cv))
        return;

    OP *methstartop = find_op_methstart(CvROOT(cv));
    if(!methstartop)
        return;

    /* Already processed (e.g. found via both pending list and stash walk) */
    if(cUNOP_AUXx(methstartop)->op_aux)
        return;

    PADNAMELIST *pnl = PadlistNAMES(CvPADLIST(cv));

    AV *fieldmap = newAV();
    PADOFFSET max_fieldix = 0;

    /* padix 0 == @_; padix 1 == $self. Start at 2 */
    for(PADOFFSET padix = 2; padix <= PadnamelistMAX(pnl); padix++) {
        PADNAME *pn = PadnamelistARRAY(pnl)[padix];
        if(!pn || !PadnameIsFIELD(pn))
            continue;

        PADOFFSET fieldix = PadnameFIELDINFO(pn)->fieldix;
        assert(fieldix != (PADOFFSET)-1); /* must be resolved */

        if(fieldix > max_fieldix)
            max_fieldix = fieldix;

        av_push_simple(fieldmap, newSVuv(padix));
        av_push_simple(fieldmap, newSVuv(fieldix));
    }

    if(av_count(fieldmap)) {
        UNOP_AUX_item *aux = (UNOP_AUX_item *)PerlMemShared_malloc(
            sizeof(UNOP_AUX_item) * (2 + av_count(fieldmap)));

        UNOP_AUX_item *ap = aux;

        (ap++)->uv = av_count(fieldmap) / 2;
        (ap++)->uv = (UV)max_fieldix;

        for(Size_t j = 0; j < av_count(fieldmap); j++)
            (ap++)->uv = SvUV(AvARRAY(fieldmap)[j]);

        cUNOP_AUXx(methstartop)->op_aux = aux;
    }

    SvREFCNT_dec_NN((SV *)fieldmap);
}

/* Remove duplicate roles while preserving the order in which they were
 * declared. */
static void
S_collect_unique_roles(pTHX_ AV *pending, AV *seen, AV *unique)
{
    for(SSize_t i = 0; i <= AvFILL(pending); i++) {
        HV *rolestash = (HV *)AvARRAY(pending)[i];

        /* Check if already seen (diamond dedup) */
        bool found = FALSE;
        for(SSize_t j = 0; j <= AvFILL(seen); j++) {
            if((HV *)AvARRAY(seen)[j] == rolestash) {
                found = TRUE;
                break;
            }
        }
        if(found)
            continue;

        av_push(seen, SvREFCNT_inc((SV *)rolestash));
        av_push(unique, SvREFCNT_inc((SV *)rolestash));
    }
}
#define collect_unique_roles(pending, seen, unique) S_collect_unique_roles(aTHX_ pending, seen, unique)

/* Collect the transitive role closure in dependency order.  A role's own
 * fields are allocated after those of the roles it composes.  Keeping each
 * role as a separate entry makes a shared ancestor in a diamond occupy one
 * field range. */
static void
S_collect_role_closure(pTHX_ AV *pending, AV *seen, AV *roles)
{
    for(SSize_t i = 0; i <= AvFILL(pending); i++) {
        HV *rolestash = (HV *)AvARRAY(pending)[i];
        bool found = FALSE;

        for(SSize_t j = 0; j <= AvFILL(seen); j++) {
            if((HV *)AvARRAY(seen)[j] == rolestash) {
                found = TRUE;
                break;
            }
        }
        if(found)
            continue;

        /* Mark the role before descending so malformed cycles cannot make
         * this recurse forever.  Role-cycle diagnostics are handled when
         * the :does attribute is applied. */
        av_push(seen, SvREFCNT_inc((SV *)rolestash));

        struct xpvhv_aux *roleaux = HvAUX(rolestash);
        if(roleaux->xhv_class_roles)
            S_collect_role_closure(aTHX_ roleaux->xhv_class_roles,
                                   seen, roles);

        av_push(roles, SvREFCNT_inc((SV *)rolestash));
    }
}
#define collect_role_closure(pending, seen, roles) \
    S_collect_role_closure(aTHX_ pending, seen, roles)

static PADOFFSET
S_class_own_field_count(pTHX_ HV *stash)
{
    PADNAMELIST *fields = HvAUX(stash)->xhv_class_fields;
    PADOFFSET count = 0;

    for(SSize_t i = 0; fields && i <= PadnamelistMAX(fields); i++) {
        PADNAME *pn = PadnamelistARRAY(fields)[i];
        if(pn && PadnameIsFIELD(pn) && !PadnameFIELDINFO(pn)->is_inherited)
            count++;
    }

    return count;
}
static PADOFFSET
S_class_own_field_base(pTHX_ HV *stash)
{
    PADNAMELIST *fields = HvAUX(stash)->xhv_class_fields;

    for(SSize_t i = 0; fields && i <= PadnamelistMAX(fields); i++) {
        PADNAME *pn = PadnamelistARRAY(fields)[i];
        if(pn && PadnameIsFIELD(pn) && !PadnameFIELDINFO(pn)->is_inherited) {
            struct padname_fieldinfo *fi = PadnameFIELDINFO(pn);
            assert(fi->fieldix != (PADOFFSET)-1);
            return fi->fieldix - fi->relative_fieldix;
        }
    }

    return 0;
}
#define class_own_field_base(stash) S_class_own_field_base(aTHX_ stash)

static PADOFFSET
S_role_field_base(pTHX_ AV *roles, AV *bases, HV *rolestash)
{
    for(SSize_t i = 0; i <= AvFILL(roles); i++) {
        if((HV *)AvARRAY(roles)[i] == rolestash)
            return SvUV(AvARRAY(bases)[i]);
    }

    PERL_PANIC_ERROR_INTERNAL_OBJECT_COMPOSITION_ROLE_FIELD_LAYOUT_MISSING(rolestash);
}
#define role_field_base(roles, bases, rolestash) \
    S_role_field_base(aTHX_ roles, bases, rolestash)

/* Compose all pending roles into a class/role stash.
 * Called from class_seal_stash / role_seal_stash before Phase 1 (field resolution).
 * For now, this handles methods, required methods, ADJUST blocks, and @ISA.
 * Field composition is handled in Step 5. */
/* Collect named methods, generated accessors and required stubs before
 * composition. The field slots were populated during parsing.
 *
 * Also sorts all slot arrays by name for the merge-join composition. */
static void
S_proto_role_finalize(pTHX_ HV *stash)
{
    struct xpvhv_aux *aux = HvAUX(stash);
    proto_role_t *pr = aux->xhv_class_proto_role;

    if (!pr)
        return;

    /* Walk the stash for named method CVs */
    if (hv_iterinit(stash)) {
        HE *he;
        while ((he = hv_iternext(stash)) != NULL) {
            SV *entry = HeVAL(he);
            CV *cv = NULL;

            if (SvTYPE(entry) == SVt_PVGV && isGV_with_GP(entry))
                cv = GvCV((GV *)entry);
            else if (SvROK(entry) && SvTYPE(SvRV(entry)) == SVt_PVCV)
                cv = (CV *)SvRV(entry);

            if (!cv || !CvIsMETHOD(cv))
                continue;

            PADNAME *field = NULL;
            if (CvSTASH(cv) == stash && S_is_field_accessor(cv)) {
                field = padnamelist_fetch(aux->xhv_class_fields,
                                          CvXSUBANY(cv).any_ssize);
                assert(field && PadnameIsFIELD(field));
            }
            proto_role_add_method(pr, HeSVKEY_force(he), ORIGIN_SET_EMPTY,
                                  (CvISXSUB(cv) || CvROOT(cv)) ? cv : NULL,
                                  field);
        }
    }

    /* Sort method slots by name for merge-join composition */
    if (pr->method_count > 1) {
        /* Simple insertion sort — method counts are small (typically <20) */
        for (UV i = 1; i < pr->method_count; i++) {
            method_slot_t tmp = pr->method_slots[i];
            UV j = i;
            while (j > 0 && sv_cmp(pr->method_slots[j-1].name, tmp.name) > 0) {
                pr->method_slots[j] = pr->method_slots[j-1];
                j--;
            }
            pr->method_slots[j] = tmp;
        }
    }

    /* Sort field slots by name for merge-join composition */
    if (pr->field_count > 1) {
        for (UV i = 1; i < pr->field_count; i++) {
            field_slot_t tmp = pr->field_slots[i];
            UV j = i;
            while (j > 0 && sv_cmp(PadnameSV(pr->field_slots[j-1].padname),
                                    PadnameSV(tmp.padname)) > 0) {
                pr->field_slots[j] = pr->field_slots[j-1];
                j--;
            }
            pr->field_slots[j] = tmp;
        }
    }
}
#define proto_role_finalize(stash) S_proto_role_finalize(aTHX_ stash)

/* Compose and resolve the proto-role slot maps before installing the
 * resulting fields, methods, and ADJUST blocks in the consumer. */

/* Assign origin IDs (bit positions) to all participating proto-roles.
 * Consumer gets bit 0, then roles get bits 1..N.
 * Also sets the origin bits on each proto-role's own slots. */
static void
S_proto_role_assign_ids(pTHX_ proto_role_t *consumer,
                        proto_role_t **roles, UV role_count,
                        origin_map_t *map)
{
    origin_map_init(map);

    map->stashes[map->next_id] = consumer->stash;
    origin_set_t consumer_bit = (origin_set_t)1 << map->next_id++;

    /* Set consumer's own origin bits on its slots.
     * A method with cv != NULL is Defined (gets origin bit).
     * A method with cv == NULL is Required (stays at 0). */
    for (UV i = 0; i < consumer->method_count; i++) {
        if (consumer->method_slots[i].cv != NULL)
            consumer->method_slots[i].origins = consumer_bit;
        /* else: Required — leave origins at 0 */
    }
    for (UV i = 0; i < consumer->field_count; i++)
        consumer->field_slots[i].origins = consumer_bit;

    /* Assign IDs to roles */
    for (UV r = 0; r < role_count; r++) {
        if (map->next_id >= ORIGIN_SET_MAX_BITS)
            PERL_THROW_ERROR_OBJECT_COMPOSITION_DIRECT_ROLE_LIMIT_EXCEEDED(ORIGIN_SET_MAX_BITS - 1);

        map->stashes[map->next_id] = roles[r]->stash;
        origin_set_t role_bit = (origin_set_t)1 << map->next_id++;

        /* Set role's origin bits on its slots */
        for (UV i = 0; i < roles[r]->method_count; i++) {
            if (roles[r]->method_slots[i].cv != NULL)
                roles[r]->method_slots[i].origins = role_bit;
        }
        for (UV i = 0; i < roles[r]->field_count; i++)
            roles[r]->field_slots[i].origins = role_bit;
    }
}
#define proto_role_assign_ids(consumer, roles, count, map) \
    S_proto_role_assign_ids(aTHX_ consumer, roles, count, map)

/* Merge two sorted method-slot arrays into a new allocated array.
 * For same-name entries, origins are OR'd together (the algebra).
 * CV from left is kept as representative. */
static method_slot_t *
S_merge_method_slots(pTHX_ method_slot_t *a, UV a_count,
                           method_slot_t *b, UV b_count,
                           UV *out_count)
{
    UV max = a_count + b_count;
    method_slot_t *out;
    Newx(out, max ? max : 1, method_slot_t);
    UV ai = 0, bi = 0, oi = 0;

    while (ai < a_count && bi < b_count) {
        int cmp = sv_cmp(a[ai].name, b[bi].name);
        if (cmp < 0) {
            out[oi] = a[ai];
            out[oi].name = SvREFCNT_inc(a[ai].name);
            out[oi].cv   = a[ai].cv ? (CV *)SvREFCNT_inc((SV *)a[ai].cv) : NULL;
            out[oi].from_field = a[ai].from_field
                ? PadnameREFCNT_inc(a[ai].from_field) : NULL;
            oi++; ai++;
        }
        else if (cmp > 0) {
            out[oi] = b[bi];
            out[oi].name = SvREFCNT_inc(b[bi].name);
            out[oi].cv   = b[bi].cv ? (CV *)SvREFCNT_inc((SV *)b[bi].cv) : NULL;
            out[oi].from_field = b[bi].from_field
                ? PadnameREFCNT_inc(b[bi].from_field) : NULL;
            oi++; bi++;
        }
        else {
            /* Same name — compose via OR */
            out[oi].name    = SvREFCNT_inc(a[ai].name);
            out[oi].origins = compose_origins(a[ai].origins, b[bi].origins);
            out[oi].from_field = a[ai].from_field
                ? PadnameREFCNT_inc(a[ai].from_field)
                : b[bi].from_field
                    ? PadnameREFCNT_inc(b[bi].from_field)
                    : NULL;

            /* Keep CV from left for Defined, either for Conflicted (arbitrary) */
            if (a[ai].cv) {
                out[oi].cv = (CV *)SvREFCNT_inc((SV *)a[ai].cv);
            } else {
                out[oi].cv = b[bi].cv ? (CV *)SvREFCNT_inc((SV *)b[bi].cv) : NULL;
            }

            oi++; ai++; bi++;
        }
    }

    /* Copy remaining from a */
    while (ai < a_count) {
        out[oi] = a[ai];
        out[oi].name = SvREFCNT_inc(a[ai].name);
        out[oi].cv   = a[ai].cv ? (CV *)SvREFCNT_inc((SV *)a[ai].cv) : NULL;
        out[oi].from_field = a[ai].from_field
            ? PadnameREFCNT_inc(a[ai].from_field) : NULL;
        oi++; ai++;
    }

    /* Copy remaining from b */
    while (bi < b_count) {
        out[oi] = b[bi];
        out[oi].name = SvREFCNT_inc(b[bi].name);
        out[oi].cv   = b[bi].cv ? (CV *)SvREFCNT_inc((SV *)b[bi].cv) : NULL;
        out[oi].from_field = b[bi].from_field
            ? PadnameREFCNT_inc(b[bi].from_field) : NULL;
        oi++; bi++;
    }

    *out_count = oi;
    return out;
}
#define merge_method_slots(a, ac, b, bc, oc) \
    S_merge_method_slots(aTHX_ a, ac, b, bc, oc)

/* Merge two sorted field-slot arrays into a new allocated array.
 * Same semantics as method slots but no Required variant. */
static field_slot_t *
S_merge_field_slots(pTHX_ field_slot_t *a, UV a_count,
                          field_slot_t *b, UV b_count,
                          UV *out_count)
{
    UV max = a_count + b_count;
    field_slot_t *out;
    Newx(out, max ? max : 1, field_slot_t);
    UV ai = 0, bi = 0, oi = 0;

    while (ai < a_count && bi < b_count) {
        int cmp = sv_cmp(PadnameSV(a[ai].padname), PadnameSV(b[bi].padname));
        if (cmp < 0) {
            out[oi].padname = PadnameREFCNT_inc(a[ai].padname);
            out[oi].origins = a[ai].origins;
            oi++; ai++;
        }
        else if (cmp > 0) {
            out[oi].padname = PadnameREFCNT_inc(b[bi].padname);
            out[oi].origins = b[bi].origins;
            oi++; bi++;
        }
        else {
            /* Same name — compose via OR */
            out[oi].padname = PadnameREFCNT_inc(a[ai].padname);
            out[oi].origins = compose_origins(a[ai].origins, b[bi].origins);
            oi++; ai++; bi++;
        }
    }

    while (ai < a_count) {
        out[oi].padname = PadnameREFCNT_inc(a[ai].padname);
        out[oi].origins = a[ai].origins;
        oi++; ai++;
    }

    while (bi < b_count) {
        out[oi].padname = PadnameREFCNT_inc(b[bi].padname);
        out[oi].origins = b[bi].origins;
        oi++; bi++;
    }

    *out_count = oi;
    return out;
}
#define merge_field_slots(a, ac, b, bc, oc) \
    S_merge_field_slots(aTHX_ a, ac, b, bc, oc)

/* Compose two proto-roles into a new proto-role.
 * The result has merged method and field slot arrays. */
static proto_role_t *
S_proto_role_compose_pair(pTHX_ proto_role_t *left, proto_role_t *right)
{
    proto_role_t *result;
    Newxz(result, 1, proto_role_t);

    result->method_slots = merge_method_slots(
        left->method_slots, left->method_count,
        right->method_slots, right->method_count,
        &result->method_count);
    result->method_alloc = result->method_count;

    result->field_slots = merge_field_slots(
        left->field_slots, left->field_count,
        right->field_slots, right->field_count,
        &result->field_count);
    result->field_alloc = result->field_count;

    return result;
}
#define proto_role_compose_pair(l, r) S_proto_role_compose_pair(aTHX_ l, r)

/* Fold N proto-roles via repeated pairwise merge.
 * roles[0] is the consumer's proto-role. */
static proto_role_t *
S_proto_role_compose_all(pTHX_ proto_role_t **roles, UV count)
{
    assert(count > 0);

    proto_role_t *result = roles[0];

    for (UV i = 1; i < count; i++) {
        proto_role_t *merged = proto_role_compose_pair(result, roles[i]);
        /* Free intermediate results (but not the originals) */
        if (i > 1)
            proto_role_free(result);
        result = merged;
    }

    return result;
}
#define proto_role_compose_all(roles, count) \
    S_proto_role_compose_all(aTHX_ roles, count)

/* Check if the consumer has an explicit method (not generated accessor)
 * with the given name. Uses binary search on sorted array. */
static bool
S_consumer_has_explicit(pTHX_ proto_role_t *consumer, SV *name)
{
    /* Binary search on sorted method_slots */
    UV lo = 0, hi = consumer->method_count;
    while (lo < hi) {
        UV mid = (lo + hi) / 2;
        int cmp = sv_cmp(consumer->method_slots[mid].name, name);
        if (cmp == 0) {
            /* Found — but only counts if explicit (not generated accessor) */
            return consumer->method_slots[mid].from_field == NULL
                && consumer->method_slots[mid].cv != NULL;
        }
        if (cmp < 0) lo = mid + 1;
        else          hi = mid;
    }
    return FALSE;
}
#define consumer_has_explicit(consumer, name) \
    S_consumer_has_explicit(aTHX_ consumer, name)

/* A requirement no role provides is met by anything ordinary method
 * resolution finds on the class: its own subs and methods, and whatever it
 * inherits through modern or conventional ancestors.  This is the answer
 * can() would give, and what the role's methods rely on when they call
 * $self->name.  AUTOLOAD is not consulted.  A bodiless declaration does
 * not count, even when it hides an inherited sub, because a method call
 * stops there too. */
static bool
S_class_resolves_method(pTHX_ HV *stash, SV *name)
{
    /* A negative level does not create a cache glob in the stash, which
     * is still being sealed. */
    GV *gv = gv_fetchmeth_sv(stash, name, -1, 0);
    CV *cv = gv ? GvCV(gv) : NULL;

    return cv && (CvISXSUB(cv) || CvROOT(cv));
}
#define class_resolves_method(stash, name) \
    S_class_resolves_method(aTHX_ stash, name)

/* Resolution: check composed result against consumer's explicit methods. */
static void
S_proto_role_resolve(pTHX_ proto_role_t *composed,
                     proto_role_t *consumer, HV *stash,
                     origin_map_t *map, bool is_role, SV **errors)
{
    for (UV i = 0; i < composed->method_count; i++) {
        method_slot_t *slot = &composed->method_slots[i];
        origin_set_t origins = slot->origins;

        if (origin_is_required(origins)) {
            /* Required — check consumer explicit methods, then method
             * resolution on a class */
            if (consumer_has_explicit(consumer, slot->name))
                continue;
            if (!is_role && class_resolves_method(stash, slot->name))
                continue;

            /* For roles, unresolved Required slots propagate (not errors) */
            if (is_role)
                continue;

            PERL_APPEND_ERROR_OBJECT_COMPOSITION_METHOD_IMPLEMENTATION_REQUIRED(errors, slot->name,
                newSVhek_mortal(HvNAME_HEK(stash)));
        }
        else if (origin_is_conflicted(origins)) {
            /* Conflicted — only consumer explicit method resolves */
            if (consumer_has_explicit(consumer, slot->name))
                continue;

            /* For roles, unresolved Conflicted slots propagate */
            if (is_role)
                continue;

            /* Inherited method does NOT resolve conflicts */
            /* Store each pair separately so the catalog template controls
             * how role names are joined in the current language. */
            for (U8 bit = 0; bit < map->next_id; bit++) {
                if (!(origins & ((origin_set_t)1 << bit))
                    || !map->stashes[bit] || map->stashes[bit] == stash)
                    continue;
                for (U8 other = bit + 1; other < map->next_id; other++) {
                    if ((origins & ((origin_set_t)1 << other))
                        && map->stashes[other]
                        && map->stashes[other] != stash)
                        PERL_APPEND_ERROR_OBJECT_COMPOSITION_METHOD_PROVIDER_CONFLICT(errors,
                            slot->name,
                            newSVhek_mortal(HvNAME_HEK(map->stashes[bit])),
                            newSVhek_mortal(HvNAME_HEK(map->stashes[other])));
                }
            }
        }
        /* Defined (popcount == 1): no action needed */
    }

    /* Field conflicts are always errors */
    for (UV i = 0; i < composed->field_count; i++) {
        field_slot_t *slot = &composed->field_slots[i];
        if (origin_is_conflicted(slot->origins)) {
            for (U8 bit = 0; bit < map->next_id; bit++) {
                if (!(slot->origins & ((origin_set_t)1 << bit))
                    || !map->stashes[bit])
                    continue;
                for (U8 other = bit + 1; other < map->next_id; other++) {
                    if ((slot->origins & ((origin_set_t)1 << other))
                        && map->stashes[other])
                        PERL_APPEND_ERROR_OBJECT_COMPOSITION_FIELD_PROVIDER_CONFLICT(errors,
                            PadnameSV(slot->padname),
                            newSVhek_mortal(HvNAME_HEK(map->stashes[bit])),
                            newSVhek_mortal(HvNAME_HEK(map->stashes[other])));
                }
            }
        }
    }
}
#define PERL_PROTO_ROLE_RESOLVE(composed, consumer, stash, map, is_role, errors) \
    S_proto_role_resolve(aTHX_ composed, consumer, stash, map, is_role, errors)

/* Format and croak with all collected errors */
static void
S_proto_role_croak_errors(pTHX_ SV *errors, HV *stash)
{
    HV *fields;
    SV **messages_slot;
    AV *messages;
    SV *header;
    SV **children_slot;
    AV *children;
    UV error_count;

    assert(errors && sv_derived_from(errors, "XPerl::Exception"));
    fields = MUTABLE_HV(SvRV(errors));
    messages_slot = hv_fetchs(fields, "contents", 0);
    assert(messages_slot && SvROK(*messages_slot)
           && SvTYPE(SvRV(*messages_slot)) == SVt_PVAV);
    messages = MUTABLE_AV(SvRV(*messages_slot));
    error_count = (UV)av_count(messages);
    PERL_APPEND_ERROR_OBJECT_COMPOSITION_FAILED(&errors,
        newSVhek_mortal(HvNAME_HEK(stash)), error_count);
    header = av_pop(messages);
    assert(header);
    children_slot = hv_fetchs(MUTABLE_HV(SvRV(header)), "contents", TRUE);
    if (children_slot && !SvOK(*children_slot))
        sv_setrv_noinc(*children_slot, MUTABLE_SV(newAV()));
    assert(children_slot && SvROK(*children_slot)
           && SvTYPE(SvRV(*children_slot)) == SVt_PVAV);
    children = MUTABLE_AV(SvRV(*children_slot));
    {
        SSize_t i;
        for (i = 0; i <= av_top_index(messages); i++) {
            SV **child = av_fetch(messages, i, FALSE);
            if (child && SvROK(*child))
                av_push(children, newSVsv(*child));
        }
    }
    av_clear(messages);
    av_push(messages, header);
    PERL_THROW_ERROR_USER_OPAQUE_SV_DELIVERY(errors);
}
#define proto_role_croak_errors(errors, stash) \
    S_proto_role_croak_errors(aTHX_ errors, stash)

static void
S_check_role_provider_fields(pTHX_ HV *provider, HV *seen, SV **errors)
{
    PADNAMELIST *fields = HvAUX(provider)->xhv_class_fields;

    for(SSize_t i = 0; fields && i <= PadnamelistMAX(fields); i++) {
        PADNAME *pn = PadnamelistARRAY(fields)[i];
        HE *he;

        if(!pn || !PadnameIsFIELD(pn) || PadnameFIELDINFO(pn)->is_inherited)
            continue;

        he = hv_fetch_ent(seen, PadnameSV(pn), 0, 0);
        if(he) {
            HV *previous = INT2PTR(HV *, SvUV(HeVAL(he)));
            if(previous != provider) {
                PERL_APPEND_ERROR_OBJECT_COMPOSITION_FIELD_PROVIDER_CONFLICT(errors, PadnameSV(pn),
                    newSVhek_mortal(HvNAME_HEK(previous)),
                    newSVhek_mortal(HvNAME_HEK(provider)));
            }
            continue;
        }

        (void)hv_store_ent(seen, PadnameSV(pn),
                           newSVuv(PTR2UV(provider)), 0);
    }
}
#define check_role_provider_fields(provider, seen, errors) \
    S_check_role_provider_fields(aTHX_ provider, seen, errors)

/* Compose the pending roles and install the result.  The returned AV contains
 * the field-initializer CVs which the caller must chain and release. */
static AV *
S_proto_role_compose_and_install(pTHX_ HV *stash)
{
    struct xpvhv_aux *aux = HvAUX(stash);
    bool is_role = HvSTASH_IS_ROLE(stash);
    proto_role_t *consumer_pr = aux->xhv_class_proto_role;

    if (!aux->xhv_class_direct_roles || av_count(aux->xhv_class_direct_roles) == 0)
        return NULL;

    /* Method resolution operates on the roles named by the consumer.  Field
     * layout operates on their full closure, because every role contributes
     * only its own fields to the final object. */
    AV *direct_seen = newAV();
    SAVEFREESV((SV *)direct_seen);
    AV *direct_roles = newAV();
    SAVEFREESV((SV *)direct_roles);
    collect_unique_roles(aux->xhv_class_direct_roles,
                         direct_seen, direct_roles);

    AV *field_seen = newAV();
    SAVEFREESV((SV *)field_seen);
    AV *field_roles = newAV();
    SAVEFREESV((SV *)field_roles);
    collect_role_closure(aux->xhv_class_direct_roles,
                         field_seen, field_roles);

    /* The direct-role algebra cannot see fields hidden behind an
     * intermediate role.  Check the flattened providers so unrelated
     * transitive fields with the same name cannot share an object slot. */
    SV *errors = NULL;
    {
        HV *seen_fields = newHV();
        SAVEFREESV((SV *)seen_fields);

        check_role_provider_fields(stash, seen_fields, &errors);
        for(SSize_t i = 0; i <= AvFILL(field_roles); i++)
            check_role_provider_fields((HV *)AvARRAY(field_roles)[i],
                                       seen_fields, &errors);
    }

    UV role_count = (UV)av_count(direct_roles);
    if (role_count == 0)
        return NULL;

    /* Step 2: Gather role proto-roles and assign origin IDs */
    proto_role_t **all_roles;
    /* all_roles[0] = consumer, all_roles[1..N] = roles */
    Newx(all_roles, 1 + role_count, proto_role_t *);
    all_roles[0] = consumer_pr;

    for (UV i = 0; i < role_count; i++) {
        HV *rolestash = (HV *)AvARRAY(direct_roles)[i];
        struct xpvhv_aux *roleaux = HvAUX(rolestash);

        if (!roleaux->xhv_class_proto_role) {
            Safefree(all_roles);
            PERL_PANIC_ERROR_INTERNAL_OBJECT_COMPOSITION_ROLE_PROTOTYPE_MISSING(rolestash);
        }
        all_roles[1 + i] = roleaux->xhv_class_proto_role;
    }

    origin_map_t map;
    proto_role_assign_ids(consumer_pr, all_roles + 1, role_count, &map);

    /* Step 3: Compose all proto-roles */
    proto_role_t *composed = proto_role_compose_all(all_roles, 1 + role_count);

    /* Step 4: Resolve */
    PERL_PROTO_ROLE_RESOLVE(composed, consumer_pr, stash, &map, is_role, &errors);

    if (errors) {
        proto_role_free(composed);
        Safefree(all_roles);
        proto_role_croak_errors(errors, stash);
        /* NOTREACHED */
    }

    /* Lay out each role's own fields and initializers once.  field_bases is
     * parallel to field_roles and gives the base in the consumer object. */
    AV *role_initfields_cvs = newAV();
    AV *field_bases = newAV();
    SAVEFREESV((SV *)field_bases);

    for(SSize_t ri = 0; ri <= AvFILL(field_roles); ri++) {
        HV *rolestash = (HV *)AvARRAY(field_roles)[ri];
        struct xpvhv_aux *roleaux = HvAUX(rolestash);
        PADOFFSET field_base = aux->xhv_class_next_fieldix;
        PADOFFSET local_base = class_own_field_base(rolestash);

        assert(field_base >= local_base);
        av_push(field_bases, newSVuv(field_base));

        PADNAMELIST *rolefields = roleaux->xhv_class_fields;
        for(SSize_t i = 0; rolefields && i <= PadnamelistMAX(rolefields); i++) {
            PADNAME *rolepn = PadnamelistARRAY(rolefields)[i];
            if(!rolepn || !PadnameIsFIELD(rolepn))
                continue;

            struct padname_fieldinfo *fi = PadnameFIELDINFO(rolepn);
            if(fi->paramname) {
                if(!aux->xhv_class_param_map)
                    aux->xhv_class_param_map = newHV();
                if(!hv_exists_ent(aux->xhv_class_param_map,
                                  fi->paramname, 0))
                    (void)hv_store_ent(aux->xhv_class_param_map,
                        fi->paramname,
                        newSVuv(field_base + fi->relative_fieldix), 0);
            }
        }

        aux->xhv_class_next_fieldix += class_own_field_count(rolestash);

        if(roleaux->xhv_class_initfields_cv) {
            PADOFFSET offset = field_base - local_base;
            CV *initcv = roleaux->xhv_class_initfields_cv;

            initcv = cv_clone_with_field_offset(initcv, offset, stash);
            av_push(role_initfields_cvs, (SV *)initcv);
        }

        if(!aux->xhv_class_roles)
            aux->xhv_class_roles = newAV();
        av_push(aux->xhv_class_roles, SvREFCNT_inc((SV *)rolestash));
    }

    /* Install methods and ADJUST blocks from the directly-composed roles.
     * The field offset comes from the original provider. */
    for (SSize_t ri = 0; ri <= AvFILL(direct_roles); ri++) {
        HV *rolestash = (HV *)AvARRAY(direct_roles)[ri];
        struct xpvhv_aux *roleaux = HvAUX(rolestash);

        /* --- Install methods --- */
        {
            HE *he;
            (void)hv_iterinit(rolestash);
            while ((he = hv_iternext(rolestash))) {
                STRLEN klen;
                const char *key = HePV(he, klen);
                SV *entry = HeVAL(he);
                CV *rolecv = NULL;

                if (memEQs(key, klen, "new"))
                    continue;

                if (SvTYPE(entry) == SVt_PVGV && isGV_with_GP(entry))
                    rolecv = GvCV((GV *)entry);
                else if (SvROK(entry) && SvTYPE(SvRV(entry)) == SVt_PVCV)
                    rolecv = (CV *)SvRV(entry);

                if (!rolecv || !CvIsMETHOD(rolecv))
                    continue;

                /* Required method stub — propagate to role consumers */
                if (!CvISXSUB(rolecv) && !CvROOT(rolecv)) {
                    SV *methname = HeSVKEY_force(he);
                    HE *existing = hv_fetch_ent(stash, methname, 0, 0);

                    if (existing) {
                        SV *existentry = HeVAL(existing);
                        CV *existcv = NULL;
                        if (SvTYPE(existentry) == SVt_PVGV && isGV_with_GP(existentry))
                            existcv = GvCV((GV *)existentry);
                        else if (SvROK(existentry) && SvTYPE(SvRV(existentry)) == SVt_PVCV)
                            existcv = (CV *)SvRV(existentry);
                        if (existcv && (CvISXSUB(existcv) || CvROOT(existcv)))
                            continue; /* satisfied */
                    }

                    /* For role consumers, install stub for transitive propagation */
                    if (is_role && !existing) {
                        (void)hv_store(stash, key,
                                       HeUTF8(he) ? -(I32)klen : (I32)klen,
                                       newRV_inc((SV *)rolecv), 0);
                    }
                    continue;
                }

                /* Check for existing method — skip if same origin (diamond) */
                HE *existing = hv_fetch_ent(stash, HeSVKEY_force(he), 0, 0);
                if (existing) {
                    SV *existentry = HeVAL(existing);
                    CV *existcv = NULL;
                    if (SvTYPE(existentry) == SVt_PVGV && isGV_with_GP(existentry))
                        existcv = GvCV((GV *)existentry);
                    else if (SvROK(existentry) && SvTYPE(SvRV(existentry)) == SVt_PVCV)
                        existcv = (CV *)SvRV(existentry);

                    HV *existing_provider = existcv ? CvSTASH(existcv) : NULL;
                    if (existcv && S_is_field_accessor(existcv))
                        existing_provider = GvSTASH(CvGV(existcv));

                    /* Same CV or same origin (diamond) */
                    if (existcv == rolecv ||
                        existing_provider == CvSTASH(rolecv))
                        continue;

                    /* Consumer stub satisfied by role method */
                    if (existcv && !CvISXSUB(existcv) && !CvROOT(existcv))
                        goto new_install_method;

                    /* Consumer's explicit method takes precedence (conflict
                     * was already checked by PERL_PROTO_ROLE_RESOLVE) */
                    if (existcv && CvIsMETHOD(existcv) &&
                        consumer_has_explicit(consumer_pr, HeSVKEY_force(he)))
                        continue;

                    /* The slot algebra sees methods declared directly by
                     * each role.  Methods composed into those roles are
                     * found while walking their stashes, so retain this
                     * check for conflicts between transitive providers. */
                    if (existcv && CvIsMETHOD(existcv)) {
                        SV *exception = NULL;
                        PERL_APPEND_ERROR_OBJECT_COMPOSITION_METHOD_PROVIDER_CONFLICT(&exception,
                            HeSVKEY_force(he),
                            newSVhek_mortal(HvNAME_HEK(existing_provider)),
                            newSVhek_mortal(HvNAME_HEK(CvSTASH(rolecv))));
                        PERL_THROW_ERROR_USER_OPAQUE_SV_DELIVERY(exception);
                    }
                }

                new_install_method: {
                    CV *composed_cv = rolecv;
                    CV *body = method_body(rolecv);
                    OP *methstart = CvISXSUB(body) || !CvROOT(body) ? NULL
                        : find_op_methstart(CvROOT(body));
                    if (!is_role && S_is_field_accessor(rolecv)) {
                        PADOFFSET base = role_field_base(field_roles,
                            field_bases, CvSTASH(rolecv));

                        /* Bind the accessor to this class's layout. Its GV
                         * keeps the original provider for diamond dedup. */
                        composed_cv = newXS_flags(NULL, CvXSUB(rolecv),
                                                  __FILE__, NULL, 0);
                        CvGV_set(composed_cv, CvGV(rolecv));
                        CvANON_off(composed_cv);
                        CvSTASH_set(composed_cv, stash);
                        CvIsMETHOD_on(composed_cv);
                        CvXS_RCSTACK_on(composed_cv);
                        CvXSUBANY(composed_cv).any_ssize =
                            base + CvXSUBANY(rolecv).any_ssize;
                    }
                    else if (methstart) {
                        U32 fieldcount = cUNOP_AUXx(methstart)->op_aux
                            ? cUNOP_AUXx(methstart)->op_aux[0].uv : 0;
                        HV *provider = CvSTASH(rolecv);
                        PADOFFSET fieldix_offset = fieldcount
                            ? role_field_base(field_roles, field_bases, provider)
                                - class_own_field_base(provider) : 0;
                        if(!is_role || cv_field_offset(rolecv) != fieldix_offset) {
                            /* A CV installed in an intermediate role may
                             * already be a clone.  cv_clone() expects its
                             * prototype's outside pad to still exist, so
                             * clone the method from its original stash. */
                            CV *proto = stash_method_cv(provider, HeSVKEY_force(he));
                            assert(proto &&
                                   CvROOT(method_body(proto)) == CvROOT(body));
                            composed_cv = cv_clone_with_field_offset(
                                              proto, fieldix_offset, stash);
                        }
                    }

                    SV *rv = (composed_cv == rolecv)
                        ? newRV_inc((SV *)rolecv)
                        : newRV_noinc((SV *)composed_cv);
                    (void)hv_store(stash, key,
                                   HeUTF8(he) ? -(I32)klen : (I32)klen,
                                   rv, 0);
                }
            }
        }

        /* --- Compose ADJUST blocks --- */
        if (roleaux->xhv_class_adjust_blocks) {
            if (!aux->xhv_class_adjust_blocks)
                aux->xhv_class_adjust_blocks = newAV();

            for (SSize_t i = 0; i <= AvFILL(roleaux->xhv_class_adjust_blocks); i++) {
                CV *adjust_cv = (CV *)AvARRAY(roleaux->xhv_class_adjust_blocks)[i];
                bool already_composed = FALSE;

                /* A diamond can expose the same ADJUST block through more
                 * than one role.  Cloned CVs share the original optree. */
                for (SSize_t j = 0; j <= AvFILL(aux->xhv_class_adjust_blocks); j++) {
                    CV *existing = (CV *)AvARRAY(aux->xhv_class_adjust_blocks)[j];
                    if (CvROOT(existing) == CvROOT(adjust_cv)) {
                        already_composed = TRUE;
                        break;
                    }
                }
                if (already_composed)
                    continue;

                CV *composed_adjust = adjust_cv;
                OP *methstart = find_op_methstart(CvROOT(adjust_cv));
                if (methstart) {
                    U32 fieldcount = cUNOP_AUXx(methstart)->op_aux
                        ? cUNOP_AUXx(methstart)->op_aux[0].uv : 0;
                    {
                        HV *provider = CvSTASH(adjust_cv);
                        PADOFFSET fieldix_offset = fieldcount
                            ? role_field_base(field_roles, field_bases, provider)
                                - class_own_field_base(provider) : 0;
                        if(!is_role || cv_field_offset(adjust_cv) != fieldix_offset) {
                            AV *provider_adjust =
                                HvAUX(provider)->xhv_class_adjust_blocks;
                            CV *proto = NULL;

                            for(SSize_t k = 0; provider_adjust &&
                                    k <= AvFILL(provider_adjust); k++) {
                                CV *candidate =
                                    (CV *)AvARRAY(provider_adjust)[k];
                                if(CvSTASH(candidate) == provider &&
                                        CvROOT(candidate) ==
                                            CvROOT(adjust_cv)) {
                                    proto = candidate;
                                    break;
                                }
                            }
                            assert(proto);
                            composed_adjust = cv_clone_with_field_offset(
                                                  proto, fieldix_offset, stash);
                        }
                    }
                }

                av_push(aux->xhv_class_adjust_blocks,
                        composed_adjust == adjust_cv
                            ? SvREFCNT_inc((SV *)adjust_cv)
                            : (SV *)composed_adjust);
            }
        }

    }

    /* For roles: propagate transitively-required methods into the stored
     * proto-role so that future consumers detect unsatisfied requirements.
     * Only Required slots are propagated; Defined slots are not, because
     * the stored proto must only carry the role's own implementations
     * (the role metadata records the composed method origins). */
    if (is_role) {
        proto_role_t *stored = aux->xhv_class_proto_role;

        /* Count new Required slots not already present */
        UV add_count = 0;
        for (UV i = 0; i < composed->method_count; i++) {
            method_slot_t *cslot = &composed->method_slots[i];
            if (!origin_is_required(cslot->origins))
                continue;
            bool found = FALSE;
            for (UV j = 0; j < stored->method_count; j++) {
                if (sv_eq(stored->method_slots[j].name, cslot->name)) {
                    found = TRUE;
                    break;
                }
            }
            if (!found) add_count++;
        }

        if (add_count > 0) {
            UV old_count = stored->method_count;
            Renew(stored->method_slots, old_count + add_count, method_slot_t);
            UV k = old_count;
            for (UV i = 0; i < composed->method_count; i++) {
                method_slot_t *cslot = &composed->method_slots[i];
                if (!origin_is_required(cslot->origins))
                    continue;
                bool found = FALSE;
                for (UV j = 0; j < old_count; j++) {
                    if (sv_eq(stored->method_slots[j].name, cslot->name)) {
                        found = TRUE;
                        break;
                    }
                }
                if (!found) {
                    stored->method_slots[k].name       = SvREFCNT_inc(cslot->name);
                    stored->method_slots[k].origins    = 0; /* Required */
                    stored->method_slots[k].cv         = NULL;
                    stored->method_slots[k].from_field = NULL;
                    k++;
                }
            }
            stored->method_count = k;
        }
    }

    proto_role_free(composed);
    Safefree(all_roles);

    return role_initfields_cvs;
}
#define proto_role_compose_and_install(stash) \
    S_proto_role_compose_and_install(aTHX_ stash)

void
Perl_class_seal_stash(pTHX_ HV *stash)
{
    PERL_ARGS_ASSERT_CLASS_SEAL_STASH;

    assert(HvSTASH_IS_CLASS(stash));

    /* If this class has already been sealed (e.g. sealed on-demand by a
     * subclass before our SAVEDESTRUCTOR fires), nothing to do.
     */
    if(HvSTASH_IS_CLASS_SEALED(stash))
        return;

    if (PERL_DIAG_ERROR_COUNT || Perl_diag_error_count(aTHX_ PERL_ERROR_OBJ)) {
        /* we had errors, clean up */
        class_cleanup_definition(stash);
        return;
    }

    struct xpvhv_aux *aux = HvAUX(stash);

    /* If our superclass hasn't been sealed yet (e.g. it was declared with
     * unit syntax `class A;` and its SAVEDESTRUCTOR hasn't fired), seal it
     * now. We need its field count and initfields CV to be available.
     */
    if(aux->xhv_class_superclass && !HvSTASH_IS_CLASS_SEALED(aux->xhv_class_superclass))
        Perl_class_seal_stash(aTHX_ aux->xhv_class_superclass);

    AV *ancestor_classes = newAV();
    SAVEFREESV((SV *)ancestor_classes);
    HV *seen_classes = newHV();
    SAVEFREESV((SV *)seen_classes);
    S_class_collect(aTHX_ stash, ancestor_classes, seen_classes);
    for(SSize_t i = 0; i <= AvFILL(ancestor_classes); i++) {
        HV *ancestor = (HV *)AvARRAY(ancestor_classes)[i];
        if(ancestor != stash && !HvSTASH_IS_CLASS_SEALED(ancestor))
            class_seal_stash(ancestor);
    }

    /* Initialize next_fieldix from superclass before role composition.
     * During parsing, next_fieldix counted our own fields. Now we repurpose
     * it: set it to the superclass's total so compose_roles can allocate
     * role field blocks starting from the right offset. */
    if(aux->xhv_class_superclass) {
        assert(HvSTASH_IS_CLASS(aux->xhv_class_superclass));
        struct xpvhv_aux *superaux = HvAUX(aux->xhv_class_superclass);
        aux->xhv_class_next_fieldix = superaux->xhv_class_next_fieldix;
    }
    else {
        aux->xhv_class_next_fieldix = 0;
    }

    /* Finalize proto-role: collect explicit methods from stash, sort arrays */
    proto_role_finalize(stash);

    /* Compose all pending roles using the proto-role algebra pipeline.
     * This advances next_fieldix past role fields, installs role methods/
     * ADJUST blocks into our stash, and returns role initfields CVs for
     * chaining. Conflict resolution checks consumer's explicit methods. */
    AV *role_initfields_cvs = proto_role_compose_and_install(stash);

    (void)S_class_blessed_policy(aTHX_ ancestor_classes);
    S_class_resolve_inherited(aTHX_ stash, ancestor_classes);
    S_class_validate_fields(aTHX_ ancestor_classes, FALSE);

    /* Phase 1: Resolve class-relative field indices to absolute indices.
     * base_offset = next_fieldix, which now accounts for superclass + role
     * fields (set by compose_roles, or just the superclass if no roles).
     */
    {
        PADOFFSET base_offset = aux->xhv_class_next_fieldix;
        PADNAMELIST *fieldnames = aux->xhv_class_fields;
        PADOFFSET own_field_count = 0;

        if(fieldnames) {
            for(SSize_t i = 0; i <= PadnamelistMAX(fieldnames); i++) {
                PADNAME *pn = PadnamelistARRAY(fieldnames)[i];
                struct padname_fieldinfo *fi = PadnameFIELDINFO(pn);
                if(fi->is_inherited)
                    continue;
                assert(fi->fieldix == (PADOFFSET)-1);
                fi->relative_fieldix = own_field_count++;
                fi->fieldix = base_offset + fi->relative_fieldix;
            }
        }

        /* Set next_fieldix to the total count (inherited + role + own).
         * This is what the constructor uses to size the object.
         */
        aux->xhv_class_next_fieldix = base_offset + own_field_count;

        /* Inherited accessors keep a negative declaration index so their
         * runtime lookup can use the ancestor's shift. */
        proto_role_t *pr = aux->xhv_class_proto_role;
        for (UV i = 0; i < pr->method_count; i++) {
            method_slot_t *slot = &pr->method_slots[i];
            if (slot->from_field) {
                struct padname_fieldinfo *fi = PadnameFIELDINFO(slot->from_field);
                CvXSUBANY(slot->cv).any_ssize = fi->is_inherited
                    ? -1 - fi->relative_fieldix : fi->fieldix;
            }
        }
    }

    /* Phase 2: Build the OP_METHSTART field-binding aux for all method CVs.
     * Field indices are now resolved, so we can build the (padix, fieldix)
     * pairs that OP_METHSTART needs at runtime.
     *
     * We process CVs from two sources:
     *   (a) The pending_method_cvs list — covers anonymous methods, lexical
     *       methods, and ADJUST blocks that aren't in the stash.
     *   (b) A walk of the stash — covers named methods, including those
     *       whose optree was transferred from PL_compcv to a pre-existing
     *       CV by newATTRSUB (e.g. forward-declared methods).
     * The NULL-aux check on OP_METHSTART prevents double-processing.
     */
    {
        /* Process pending (non-stash) method CVs */
        if(aux->xhv_class_pending_method_cvs) {
            AV *pending = aux->xhv_class_pending_method_cvs;

            for(SSize_t i = 0; i <= AvFILL(pending); i++) {
                CV *methcv = (CV *)AvARRAY(pending)[i];
                class_seal_method_fieldmap(methcv);
            }

            SvREFCNT_dec_NN((SV *)pending);
            aux->xhv_class_pending_method_cvs = NULL;
        }

        /* Also walk the stash for named method CVs (catches forward-declared
         * methods where newATTRSUB transferred the optree to the existing CV)
         */
        if(hv_iterinit(stash)) {
            HE *he;
            while((he = hv_iternext(stash)) != NULL) {
                SV *entry = HeVAL(he);
                CV *cv = NULL;
                if(SvTYPE(entry) == SVt_PVGV)
                    cv = GvCV((GV *)entry);
                else if(SvROK(entry) && SvTYPE(SvRV(entry)) == SVt_PVCV)
                    cv = (CV *)SvRV(entry);

                if(cv && CvIsMETHOD(cv))
                    class_seal_method_fieldmap(cv);
            }
        }
    }

    /* Phase 3: Generate initfields CV */
    I32 floor_ix = PL_savestack_ix;
    SAVEI32(PL_subline);
    save_item(PL_subname);

    resume_compcv_final(aux->xhv_class_suspended_initfields_compcv);

    /* Some OP_INITFIELD ops will need to populate the pad with their
     * result because later ops will rely on it. There's no need to do
     * this for every op though. Store a mapping to work out which ones
     * we'll need.
     */
    PADNAMELIST *pnl = PadlistNAMES(CvPADLIST(PL_compcv));
    HV *fieldix_to_padix = newHV();
    SAVEFREESV((SV *)fieldix_to_padix);

    /* padix 0 == @_; padix 1 == $self. Start at 2 */
    for(PADOFFSET padix = 2; padix <= PadnamelistMAX(pnl); padix++) {
        PADNAME *pn = PadnamelistARRAY(pnl)[padix];
        if(!pn || !PadnameIsFIELD(pn) || PadnameFIELDINFO(pn)->is_inherited)
            continue;

        U32 fieldix = PadnameFIELDINFO(pn)->fieldix;
        (void)hv_store_ent(fieldix_to_padix, sv_2mortal(newSVuv(fieldix)), newSVuv(padix), 0);
    }

    OP *ops = NULL;

    ops = op_append_list(OP_LINESEQ, ops,
         newUNOP_AUX(OP_METHSTART, OPpINITFIELDS << 8, NULL, NULL));

    /* Chain composed role initfields CVs. These run after the superclass
     * initfields but before the class's own OP_INITFIELD ops. */
    if(role_initfields_cvs) {
        for(SSize_t i = 0; i <= AvFILL(role_initfields_cvs); i++) {
            CV *role_initcv = (CV *)AvARRAY(role_initfields_cvs)[i];

            OP *o = newLISTOPn(OP_ENTERSUB, OPf_WANT_VOID|OPf_STACKED,
                newPADxVOP(OP_PADSV, 0, PADIX_SELF),
                newPADxVOP(OP_PADHV, OPf_REF, PADIX_PARAMS),
                newSVOP(OP_CONST, 0, SvREFCNT_inc((SV *)role_initcv)),
                NULL);

            ops = op_append_list(OP_LINESEQ, ops, o);
        }
        SvREFCNT_dec((SV *)role_initfields_cvs);
    }

    PADNAMELIST *fieldnames = aux->xhv_class_fields;
    CV *throw_xsub = NULL;
    SV *class_name = NULL;

    for(SSize_t i = 0; fieldnames && i <= PadnamelistMAX(fieldnames); i++) {
        PADNAME *pn = PadnamelistARRAY(fieldnames)[i];
        if(PadnameFIELDINFO(pn)->is_inherited)
            continue;
        char sigil = PadnamePV(pn)[0];
        PADOFFSET fieldix = PadnameFIELDINFO(pn)->fieldix;

        /* Extract the OP_{NEXT,DB}STATE op from the defop so we can
         * splice it in
         */
        OP *valop = PadnameFIELDINFO(pn)->defop;
        if(valop && valop->op_type == OP_LINESEQ) {
            OP *o = cLISTOPx(valop)->op_first;
            cLISTOPx(valop)->op_first = NULL;
            cLISTOPx(valop)->op_last = NULL;
            /* have to clear the OPf_KIDS flag or op_free() will get upset */
            valop->op_flags &= ~OPf_KIDS;
            op_free(valop);

            OP *fieldcop = o;
            assert(fieldcop->op_type == OP_NEXTSTATE || fieldcop->op_type == OP_DBSTATE);
            o = OpSIBLING(o);
            OpLASTSIB_set(fieldcop, NULL);

            valop = o;
            OpLASTSIB_set(valop, NULL);

            ops = op_append_list(OP_LINESEQ, ops, fieldcop);
        }

        SV *paramname = PadnameFIELDINFO(pn)->paramname;

        U8 op_priv = 0;
        switch(sigil) {
        case '$':
            if(paramname) {
                if(!valop) {
                    if (!class_name)
                        class_name = sv_2mortal(newSVpvf("%" HvNAMEf_QUOTEDPREFIX,
                                                        HvNAMEfARG(stash)));
                    valop = Perl_class_missing_required_constructor_parameter_op(aTHX_
                        class_name, paramname, &throw_xsub);
                }

                OP *helemop =
                    newBINOP(OP_HELEM, 0,
                             newPADxVOP(OP_PADHV, OPf_REF, PADIX_PARAMS),
                             newSVOP(OP_CONST, 0, SvREFCNT_inc(paramname)));

                if(PadnameFIELDINFO(pn)->def_if_undef) {
                    /* delete $params{$paramname} // DEFOP */
                    valop = newLOGOP(OP_DOR, 0,
                                     newUNOP(OP_DELETE, 0, helemop), valop);
                }
                else if(PadnameFIELDINFO(pn)->def_if_false) {
                    /* delete $params{$paramname} || DEFOP */
                    valop = newLOGOP(OP_OR, 0,
                                     newUNOP(OP_DELETE, 0, helemop), valop);
                }
                else {
                    /* exists $params{$paramname} ? delete $params{$paramname} : DEFOP */
                    /* more efficient with the new OP_HELEMEXISTSOR */
                    valop = newLOGOP(OP_HELEMEXISTSOR, OPpHELEMEXISTSOR_DELETE << 8,
                                     helemop, valop);
                }

                valop = op_contextualize(valop, G_SCALAR);
            }
            break;

        case '@':
            op_priv = OPpINITFIELD_AV;
            break;

        case '%':
            op_priv = OPpINITFIELD_HV;
            break;

        default:
            NOT_REACHED;
        }

        UNOP_AUX_item *aux;
        aux = (UNOP_AUX_item *)PerlMemShared_malloc(sizeof(UNOP_AUX_item) * 2);

        aux[0].uv = fieldix;

        OP *fieldop = newUNOP_AUX(OP_INITFIELD, valop ? OPf_STACKED : 0, valop, aux);
        fieldop->op_private = op_priv;

        HE *he;
        if((he = hv_fetch_ent(fieldix_to_padix, sv_2mortal(newSVuv(fieldix)), 0, 0)) &&
           SvOK(HeVAL(he))) {
            fieldop->op_targ = SvUV(HeVAL(he));
        }

        ops = op_append_list(OP_LINESEQ, ops, fieldop);
    }

    /* initfields CV should not get class_wrap_method_body() called on its
     * body. pretend it isn't a method for now */
    CvIsMETHOD_off(PL_compcv);
    CV *initfields = newATTRSUB(floor_ix, NULL, NULL, NULL, ops);
    CvIsMETHOD_on(initfields);

    class_seal_method_fieldmap(initfields);
    aux->xhv_class_initfields_cv = initfields;

    /* Wait until the class body has declared its subs, so a custom new
     * neither replaces a generated CV nor emits a redefinition warning.
     * An inherited method cached in this GV is not a local declaration. */
    SV *newname = sv_2mortal(newSVpvf("%" HEKf "::new", HvNAME_HEK(stash)));
    GV *newgv = gv_fetchsv(newname, GV_ADD, SVt_PVCV);
    if(!GvCV(newgv) || GvCVGEN(newgv)) {
        SV *construct_name = sv_2mortal(newSVpvf("%" HEKf "::CONSTRUCT", HvNAME_HEK(stash)));
        GV *construct_gv = gv_fetchsv(construct_name, 0, SVt_PVCV);
        assert(construct_gv && GvCV(construct_gv));
        SvREFCNT_dec(GvCV(newgv));
        GvCV_set(newgv, (CV *)SvREFCNT_inc_simple_NN(GvCV(construct_gv)));
        GvCVGEN(newgv) = 0;
        GvMULTI_on(newgv);
        mro_method_changed_in(stash);
    }

    aux->xhv_aux_flags |= HvAUXf_IS_CLASS_SEALED;
}

void
Perl_role_setup_stash(pTHX_ HV *stash)
{
    PERL_ARGS_ASSERT_ROLE_SETUP_STASH;

    assert(HvHasAUX(stash));

    if(HvSTASH_IS_ROLE(stash)) {
        PERL_THROW_ERROR_OBJECT_DEFINITION_ROLE_REOPEN_FORBIDDEN(stash);
    }

    if(HvSTASH_IS_CLASS(stash)) {
        PERL_THROW_ERROR_OBJECT_DEFINITION_ROLE_PACKAGE_ALREADY_CLASS(stash);
    }

    {
        SV *isaname = newSVpvf("%" HEKf "::ISA", HvNAME_HEK(stash));
        sv_2mortal(isaname);

        AV *isa = get_av(SvPV_nolen(isaname), (SvFLAGS(isaname) & SVf_UTF8));

        if(isa && av_count(isa) > 0)
            PERL_THROW_ERROR_OBJECT_DEFINITION_ROLE_EXISTING_ISA_FORBIDDEN(stash);
    }

    /* A role cannot be instantiated, so it does not get a constructor. */

    {
        char *rolename = HvNAME(stash);
        U32 nameflags = HvNAMEUTF8(stash) ? SVf_UTF8 : 0;
        SV *does_name = Perl_newSVpvf(aTHX_ "%s::does", rolename);
        SAVEFREESV(does_name);

        CV *does_cv = newXS_flags(SvPV_nolen(does_name), class_does,
                                 __FILE__, NULL, nameflags);
        CvSTASH_set(does_cv, stash);
    }

    struct xpvhv_aux *aux = HvAUX(stash);
    aux->xhv_class_accept_blessed     = 0;
    aux->xhv_class_legacy_parent      = NULL;
    aux->xhv_class_superclass         = NULL;
    aux->xhv_class_initfields_cv      = NULL;
    aux->xhv_class_adjust_blocks      = NULL;
    aux->xhv_class_fields             = NULL;
    aux->xhv_class_next_fieldix       = 0;
    aux->xhv_class_param_map          = NULL;
    aux->xhv_class_pending_method_cvs = NULL;
    aux->xhv_class_direct_roles      = NULL;
    aux->xhv_class_roles              = NULL;
    aux->xhv_class_proto_role         = proto_role_new(stash);

    aux->xhv_aux_flags |= HvAUXf_IS_ROLE;

    SAVEDESTRUCTOR_X(invoke_role_seal, stash);

    /* Prepare a suspended compcv for parsing field init expressions */
    {
        I32 floor_ix = start_subparse(FALSE, 0);

        CvIsMETHOD_on(PL_compcv);

        PADOFFSET padix = pad_add_name_pvs("$(self)", 0, NULL, NULL);
        assert(padix == PADIX_SELF);

        padix = pad_add_name_pvs("%(params)", 0, NULL, NULL);
        assert(padix == PADIX_PARAMS);

        padix = pad_add_name_pvs("$(role_offset)", 0, NULL, NULL);
        assert(padix == PADIX_ROLE_OFFSET);

    padix = pad_add_name_pvs("$(field_owner)", 0, NULL, NULL);
    assert(padix == PADIX_FIELD_OWNER);


        PERL_UNUSED_VAR(padix);

        Newx(aux->xhv_class_suspended_initfields_compcv, 1, struct suspended_compcv);
        suspend_compcv(aux->xhv_class_suspended_initfields_compcv);

        LEAVE_SCOPE(floor_ix);
    }
}

void
Perl_role_seal_stash(pTHX_ HV *stash)
{
    PERL_ARGS_ASSERT_ROLE_SEAL_STASH;

    assert(HvSTASH_IS_ROLE(stash));

    if (PERL_DIAG_ERROR_COUNT) {
        class_cleanup_definition(stash);
        return;
    }

    struct xpvhv_aux *aux = HvAUX(stash);

    /* Roles have no superclass, so base starts at 0 */
    aux->xhv_class_next_fieldix = 0;

    /* Finalize proto-role: collect explicit methods from stash, sort arrays */
    proto_role_finalize(stash);

    /* Compose any roles this role composes (role-composes-role).
     * Uses proto-role algebra pipeline for composition and resolution. */
    AV *role_initfields_cvs = proto_role_compose_and_install(stash);

    /* Phase 1: Resolve field indices.
     * base_offset = next_fieldix (includes any composed role fields). */
    {
        PADOFFSET base_offset = aux->xhv_class_next_fieldix;
        PADNAMELIST *fieldnames = aux->xhv_class_fields;
        PADOFFSET own_field_count = 0;

        for(SSize_t i = 0; fieldnames && i <= PadnamelistMAX(fieldnames); i++) {
            PADNAME *pn = PadnamelistARRAY(fieldnames)[i];
            if(!pn || !PadnameIsFIELD(pn))
                continue;

            struct padname_fieldinfo *fi = PadnameFIELDINFO(pn);
            assert(fi->fieldix == (PADOFFSET)-1);  /* should be unresolved */
            fi->fieldix = base_offset + fi->relative_fieldix;
            own_field_count++;
        }
        aux->xhv_class_next_fieldix = base_offset + own_field_count;
    }

    /* Phase 2: Build OP_METHSTART field binding aux for all method CVs */
    {
        /* First process pending method CVs collected during parsing */
        if(aux->xhv_class_pending_method_cvs) {
            AV *pending = aux->xhv_class_pending_method_cvs;
            for(SSize_t i = 0; i <= AvFILL(pending); i++) {
                CV *cv = (CV *)AvARRAY(pending)[i];
                class_seal_method_fieldmap(cv);
            }
        }

        /* Also walk the stash for any named method CVs not in the pending list */
        {
            HE *he;
            (void)hv_iterinit(stash);
            while((he = hv_iternext(stash))) {
                SV *entry = HeVAL(he);
                CV *cv = NULL;

                if(SvTYPE(entry) == SVt_PVGV && isGV_with_GP(entry))
                    cv = GvCV((GV *)entry);
                else if(SvROK(entry) && SvTYPE(SvRV(entry)) == SVt_PVCV)
                    cv = (CV *)SvRV(entry);

                if(!cv || !CvIsMETHOD(cv))
                    continue;

                class_seal_method_fieldmap(cv);
            }
        }

        SvREFCNT_dec(aux->xhv_class_pending_method_cvs);
        aux->xhv_class_pending_method_cvs = NULL;
    }

    /* Phase 3: Generate initfields CV */
    I32 floor_ix = PL_savestack_ix;
    SAVEI32(PL_subline);
    save_item(PL_subname);

    resume_compcv_final(aux->xhv_class_suspended_initfields_compcv);

    PADNAMELIST *pnl = PadlistNAMES(CvPADLIST(PL_compcv));
    HV *fieldix_to_padix = newHV();
    SAVEFREESV((SV *)fieldix_to_padix);

    for(PADOFFSET padix = 2; padix <= PadnamelistMAX(pnl); padix++) {
        PADNAME *pn = PadnamelistARRAY(pnl)[padix];
        if(!pn || !PadnameIsFIELD(pn))
            continue;

        U32 fieldix = PadnameFIELDINFO(pn)->fieldix;
        (void)hv_store_ent(fieldix_to_padix, sv_2mortal(newSVuv(fieldix)), newSVuv(padix), 0);
    }

    OP *ops = NULL;

    ops = op_append_list(OP_LINESEQ, ops,
         newUNOP_AUX(OP_METHSTART, OPpINITFIELDS << 8, NULL, NULL));

    /* A role keeps an initializer for its own fields only.  A class which
     * eventually consumes this role flattens the role graph and chains each
     * original role initializer once, at its final field offset. */
    if(role_initfields_cvs) {
        SvREFCNT_dec((SV *)role_initfields_cvs);
    }

    PADNAMELIST *fieldnames = aux->xhv_class_fields;
    CV *throw_xsub = NULL;
    SV *class_name = NULL;

    for(SSize_t i = 0; fieldnames && i <= PadnamelistMAX(fieldnames); i++) {
        PADNAME *pn = PadnamelistARRAY(fieldnames)[i];
        if(PadnameFIELDINFO(pn)->is_inherited)
            continue;
        char sigil = PadnamePV(pn)[0];
        PADOFFSET fieldix = PadnameFIELDINFO(pn)->fieldix;

        OP *valop = PadnameFIELDINFO(pn)->defop;
        if(valop && valop->op_type == OP_LINESEQ) {
            OP *o = cLISTOPx(valop)->op_first;
            cLISTOPx(valop)->op_first = NULL;
            cLISTOPx(valop)->op_last = NULL;
            valop->op_flags &= ~OPf_KIDS;
            op_free(valop);

            OP *fieldcop = o;
            assert(fieldcop->op_type == OP_NEXTSTATE || fieldcop->op_type == OP_DBSTATE);
            o = OpSIBLING(o);
            OpLASTSIB_set(fieldcop, NULL);

            valop = o;
            OpLASTSIB_set(valop, NULL);

            ops = op_append_list(OP_LINESEQ, ops, fieldcop);
        }

        SV *paramname = PadnameFIELDINFO(pn)->paramname;

        U8 op_priv = 0;
        switch(sigil) {
        case '$':
            if(paramname) {
                if(!valop) {
                    if (!class_name)
                        class_name = sv_2mortal(newSVpvf("%" HvNAMEf_QUOTEDPREFIX,
                                                        HvNAMEfARG(stash)));
                    valop = Perl_class_missing_required_constructor_parameter_op(aTHX_
                        class_name, paramname, &throw_xsub);
                }

                OP *helemop =
                    newBINOP(OP_HELEM, 0,
                             newPADxVOP(OP_PADHV, OPf_REF, PADIX_PARAMS),
                             newSVOP(OP_CONST, 0, SvREFCNT_inc(paramname)));

                if(PadnameFIELDINFO(pn)->def_if_undef) {
                    valop = newLOGOP(OP_DOR, 0,
                                     newUNOP(OP_DELETE, 0, helemop), valop);
                }
                else if(PadnameFIELDINFO(pn)->def_if_false) {
                    valop = newLOGOP(OP_OR, 0,
                                     newUNOP(OP_DELETE, 0, helemop), valop);
                }
                else {
                    valop = newLOGOP(OP_HELEMEXISTSOR, OPpHELEMEXISTSOR_DELETE << 8,
                                     helemop, valop);
                }

                valop = op_contextualize(valop, G_SCALAR);
            }
            break;

        case '@':
            op_priv = OPpINITFIELD_AV;
            break;

        case '%':
            op_priv = OPpINITFIELD_HV;
            break;

        default:
            NOT_REACHED;
        }

        UNOP_AUX_item *faux;
        faux = (UNOP_AUX_item *)PerlMemShared_malloc(sizeof(UNOP_AUX_item) * 2);

        faux[0].uv = fieldix;

        OP *fieldop = newUNOP_AUX(OP_INITFIELD, valop ? OPf_STACKED : 0, valop, faux);
        fieldop->op_private = op_priv;

        HE *he;
        if((he = hv_fetch_ent(fieldix_to_padix, sv_2mortal(newSVuv(fieldix)), 0, 0)) &&
           SvOK(HeVAL(he))) {
            fieldop->op_targ = SvUV(HeVAL(he));
        }

        ops = op_append_list(OP_LINESEQ, ops, fieldop);
    }

    CvIsMETHOD_off(PL_compcv);
    CV *initfields = newATTRSUB(floor_ix, NULL, NULL, NULL, ops);
    CvIsMETHOD_on(initfields);

    class_seal_method_fieldmap(initfields);
    aux->xhv_class_initfields_cv = initfields;
}

void
Perl_class_prepare_initfield_parse(pTHX)
{
    PERL_ARGS_ASSERT_CLASS_PREPARE_INITFIELD_PARSE;

    assert(HvSTASH_IS_CLASS_OR_ROLE(PL_curstash));
    struct xpvhv_aux *aux = HvAUX(PL_curstash);

    resume_compcv_and_save(aux->xhv_class_suspended_initfields_compcv);
    CvOUTSIDE_SEQ(PL_compcv) = PL_cop_seqmax;
}

void
Perl_class_prepare_method_parse(pTHX_ CV *cv)
{
    PERL_ARGS_ASSERT_CLASS_PREPARE_METHOD_PARSE;

    assert(cv == PL_compcv);
    assert(HvSTASH_IS_CLASS_OR_ROLE(PL_curstash));

    CvNOWARN_AMBIGUOUS_on(cv);
    CvIsMETHOD_on(cv);
}

/*
=for apidoc_section $optree_construction

=for apidoc class_method_parse_post_blockstart

Performs the steps necessary at compile-time of a C<method> subroutine that
must be deferred until after the call to L</block_start>.  Only valid during
parsing and compiling of a method subroutine, after having called
L</start_subparse> with the C<CVf_IsMETHOD> flag set.

Currently, its only purpose is to declare the C<$self> lexical variable,
though in future versions it may perform any other steps that are necessary
at this time.

=cut
*/

void
Perl_class_method_parse_post_blockstart(pTHX_ CV *cv)
{
    PERL_ARGS_ASSERT_CLASS_METHOD_PARSE_POST_BLOCKSTART;
    PERL_UNUSED_ARG(cv);

    assert(cv == PL_compcv);
    assert(CvIsMETHOD(cv));
    assert(HvSTASH_IS_CLASS_OR_ROLE(PL_curstash));

    /* We expect this to be at the start of sub parsing, so there won't be
     * anything in the pad yet
     */
    assert(PL_comppad_name_fill == 0);

    PADOFFSET padix = pad_add_name_pvs("$self", 0, NULL, NULL);
    assert(padix == PADIX_SELF);
    PERL_UNUSED_VAR(padix);

    padix = pad_add_name_pvs("$(params)", 0, NULL, NULL);
    assert(padix == PADIX_PARAMS);

    padix = pad_add_name_pvs("$(role_offset)", 0, NULL, NULL);
    assert(padix == PADIX_ROLE_OFFSET);

    padix = pad_add_name_pvs("$(field_owner)", 0, NULL, NULL);
    assert(padix == PADIX_FIELD_OWNER);

    PERL_UNUSED_VAR(padix);

    intro_my();
}

static OP *
S_find_op_methstart(pTHX_ OP *o)
{
    if(o->op_type == OP_METHSTART)
        return o;

    if(!(o->op_flags & OPf_KIDS))
        return NULL;

    for(OP *kid = cUNOPo->op_first; kid; kid = OpSIBLING(kid)) {
        OP *methstart = find_op_methstart(kid);
        if(methstart)
            return methstart;
    }

    return NULL;
}

OP *
Perl_class_wrap_method_body(pTHX_ OP *o)
{
    PERL_ARGS_ASSERT_CLASS_WRAP_METHOD_BODY;

    if(!o)
        return o;

    /* Field indices are not yet resolved (they are class-relative at this
     * point). We insert the OP_METHSTART with NULL aux and record this CV
     * for fixup at seal time, when absolute field indices are known.
     */

    /* If this is an empty method body then o will be an OP_STUB and not a
     * list. This will confuse op_sibling_splice() */
    if(o->op_type != OP_LINESEQ)
        o = newLISTOP(OP_LINESEQ, 0, o, NULL);

    if(CvSIGNATURE(PL_compcv)) {
        /* A signatured method has already injected the OP_METHSTART;
         * leave its aux as NULL for now. Just assert it exists.
         */
#ifdef DEBUGGING
        OP *methstartop = find_op_methstart(o);
        assert(methstartop);
        assert(!cUNOP_AUXx(methstartop)->op_aux);
#endif
    }
    else
        op_sibling_splice(o, NULL, 0, newUNOP_AUX(OP_METHSTART, 0, NULL, NULL));

    /* Record this method CV for field binding fixup at class seal time */
    {
        assert(HvSTASH_IS_CLASS_OR_ROLE(PL_curstash));
        struct xpvhv_aux *aux = HvAUX(PL_curstash);

        if(!aux->xhv_class_pending_method_cvs)
            aux->xhv_class_pending_method_cvs = newAV();

        av_push(aux->xhv_class_pending_method_cvs,
                SvREFCNT_inc_simple_NN((SV *)PL_compcv));
    }

    return o;
}

void
Perl_class_add_field(pTHX_ HV *stash, PADNAME *pn)
{
    PERL_ARGS_ASSERT_CLASS_ADD_FIELD;

    assert(HvSTASH_IS_CLASS_OR_ROLE(stash));
    struct xpvhv_aux *aux = HvAUX(stash);

    PADOFFSET relative_fieldix = aux->xhv_class_next_fieldix;
    aux->xhv_class_next_fieldix++;

    struct padname_fieldinfo *fieldinfo;
    Newxz(fieldinfo, 1, struct padname_fieldinfo);

    fieldinfo->refcount = 1;
    fieldinfo->relative_fieldix = relative_fieldix;
    fieldinfo->fieldix = (PADOFFSET)-1; /* sentinel; resolved at seal time */
    fieldinfo->fieldstash = HvREFCNT_inc(stash);

    PadnameFIELDINFO(pn) = fieldinfo;
    PadnameFLAGS(pn) |= PADNAMEf_FIELD;

    if(!aux->xhv_class_fields)
        aux->xhv_class_fields = newPADNAMELIST(0);

    padnamelist_store(aux->xhv_class_fields, PadnamelistMAX(aux->xhv_class_fields)+1, pn);
    PadnameREFCNT_inc(pn);

    /* Record in proto-role for composition algebra */
    if (aux->xhv_class_proto_role)
        proto_role_add_field(aux->xhv_class_proto_role, pn, ORIGIN_SET_EMPTY);
}

static void
padname_skip_underscore(const PADNAME *pn, const char **pname, STRLEN *plen) {
    /* skip sigil */
    const char *name = PadnamePV(pn) + 1;
    STRLEN len = PadnameLEN(pn) - 1;
    if (len > 0 && *name == '_') {
        name++;
        len--;
    }
    *pname = name;
    *plen = len;
}

static void
apply_field_attribute_inherited(pTHX_ PADNAME *pn, SV *value)
{
    struct padname_fieldinfo *fi = PadnameFIELDINFO(pn);
    if(value || fi->is_inherited || fi->is_private || fi->paramname || fi->defop
            || HvSTASH_IS_ROLE(fi->fieldstash))
        PERL_THROW_ERROR_OBJECT_FIELD_ATTRIBUTE_INHERITED_INVALID(PadnameSV(pn));
    fi->is_inherited = TRUE;
    proto_role_t *pr = HvAUX(fi->fieldstash)->xhv_class_proto_role;
    for(UV i = 0; pr && i < pr->field_count; i++) {
        if(pr->field_slots[i].padname == pn) {
            PadnameREFCNT_dec(pr->field_slots[i].padname);
            Move(pr->field_slots + i + 1, pr->field_slots + i,
                pr->field_count - i - 1, field_slot_t);
            pr->field_count--;
            break;
        }
    }
}

static void
apply_field_attribute_private(pTHX_ PADNAME *pn, SV *value)
{
    struct padname_fieldinfo *fi = PadnameFIELDINFO(pn);
    if(value || fi->is_private || fi->is_inherited)
        PERL_THROW_ERROR_OBJECT_FIELD_ATTRIBUTE_PRIVATE_INVALID(PadnameSV(pn));
    fi->is_private = TRUE;
}

static void
apply_field_attribute_param(pTHX_ PADNAME *pn, SV *value)
{
    if(PadnameFIELDINFO(pn)->is_inherited)
        PERL_THROW_ERROR_OBJECT_FIELD_ATTRIBUTE_INHERITED_INVALID(PadnameSV(pn));
    if(!value) {
        /* Default to name minus the sigil (and one underscore if present) */
        const char *name;
        STRLEN len;
        padname_skip_underscore(pn, &name, &len);
        value = newSVpvn_flags(name, len,
                               SVs_TEMP | (PadnameUTF8(pn) ? SVf_UTF8 : 0));
    }

    if(PadnamePV(pn)[0] != '$')
        PERL_THROW_ERROR_OBJECT_FIELD_ATTRIBUTE_PARAMETER_REQUIRES_SCALAR();

    if(PadnameFIELDINFO(pn)->paramname)
        PERL_THROW_ERROR_OBJECT_FIELD_ATTRIBUTE_PARAMETER_ALREADY_ASSIGNED();

    HV *stash = PadnameFIELDINFO(pn)->fieldstash;
    assert(HvSTASH_IS_CLASS_OR_ROLE(stash));
    struct xpvhv_aux *aux = HvAUX(stash);

    if(aux->xhv_class_param_map &&
            hv_exists_ent(aux->xhv_class_param_map, value, 0))
        PERL_THROW_ERROR_OBJECT_FIELD_ATTRIBUTE_PARAMETER_NAME_CONFLICT(value, PadnameSV(pn));

    PadnameFIELDINFO(pn)->paramname = SvREFCNT_inc(value);

    if(!aux->xhv_class_param_map)
        aux->xhv_class_param_map = newHV();

    /* Store into param_map for duplicate checking. The value is not
     * meaningful at this point (fieldix is unresolved); only the key's
     * existence matters for the duplicate check above.
     */
    (void)hv_store_ent(aux->xhv_class_param_map, value, newSVuv(0), 0);
}

static void
apply_field_attribute_reader(pTHX_ PADNAME *pn, SV *value)
{
    if(value)
        SvREFCNT_inc(value);
    else {
        /* Default to name minus the sigil (and one underscore if present) */
        const char *name;
        STRLEN len;
        padname_skip_underscore(pn, &name, &len);
        value = newSVpvn_flags(name, len,
                               SVs_TEMP | (PadnameUTF8(pn) ? SVf_UTF8 : 0));
    }

    if(!valid_identifier_sv(value))
        PERL_THROW_ERROR_OBJECT_FIELD_ATTRIBUTE_GENERATED_METHOD_NAME_INVALID(value);

    /* This installs an instance of XS(class_reader_{TYPE}_xsub) as the reader. */
    {
        HV *stash = PadnameFIELDINFO(pn)->fieldstash;
        assert(HvSTASH_IS_CLASS_OR_ROLE(stash));

        const PADOFFSET fieldix = PadnameFIELDINFO(pn)->relative_fieldix;

        XSUBADDR_t reader_xsub = NULL;

        char sigil = PadnamePV(pn)[0];
        switch(sigil) {
            case '$':
                reader_xsub = class_reader_sv_xsub;
                break;
            case '@':
                reader_xsub = class_reader_av_xsub;
                break;
            case '%':
                reader_xsub = class_reader_hv_xsub;
                break;
            default:
                NOT_REACHED;
        }

        HV *save_curstash = PL_curstash;
        PL_curstash = stash;

        CV *cv = newXS_flags(SvPV_nolen(value), reader_xsub,
                             __FILE__, NULL,  SvUTF8(value) ? SVf_UTF8 : 0);
        CvIsMETHOD_on(cv);
        CvXS_RCSTACK_on(cv);
        CvXSUBANY(cv).any_ssize = fieldix;

        CvSTASH_set(cv, HvREFCNT_inc_simple(stash));

        PL_curstash = save_curstash;
    }
}

static void
apply_field_attribute_writer(pTHX_ PADNAME *pn, SV *value)
{
    char sigil = PadnamePV(pn)[0];
    if(sigil != '$')
        PERL_THROW_ERROR_OBJECT_FIELD_ATTRIBUTE_WRITER_REQUIRES_SCALAR();

    if(value)
        SvREFCNT_inc(value);
    else {
        /* Default to "set_" . name minus the sigil (and one underscore if present) */
        const char *name;
        STRLEN len;
        padname_skip_underscore(pn, &name, &len);
        value = newSVpvs_flags("set_", SVs_TEMP);
        sv_catpvn_flags(value, name, len, PadnameUTF8(pn) ? SV_CATUTF8 : 0);
    }

    if(!valid_identifier_sv(value))
        PERL_THROW_ERROR_OBJECT_FIELD_ATTRIBUTE_GENERATED_METHOD_NAME_INVALID(value);

    /* This installs an instance of XS(class_writer_sv_xsub) as the writer */
    {
        HV *stash = PadnameFIELDINFO(pn)->fieldstash;
        assert(HvSTASH_IS_CLASS_OR_ROLE(stash));

        const PADOFFSET fieldix = PadnameFIELDINFO(pn)->relative_fieldix;

        XSUBADDR_t writer_xsub = class_writer_sv_xsub; /* Might have AV/HV writers in future */

        HV *save_curstash = PL_curstash;
        PL_curstash = stash;

        CV *cv = newXS_flags(SvPV_nolen(value), writer_xsub,
                             __FILE__, NULL, SvUTF8(value) ? SVf_UTF8 : 0 );

        CvIsMETHOD_on(cv);
        CvXS_RCSTACK_on(cv);
        CvXSUBANY(cv).any_ssize = fieldix;

        CvSTASH_set(cv, HvREFCNT_inc_simple(stash));

        PL_curstash = save_curstash;
    }
    return;
}

static struct {
    const char *name;
    void (*apply)(pTHX_ PADNAME *pn, SV *value);
} const field_attributes[] = {
    { .name = "inherited", .apply = &apply_field_attribute_inherited },
    { .name = "private", .apply = &apply_field_attribute_private },
    { .name           = "param",
      .apply          = &apply_field_attribute_param,
    },
    { .name           = "reader",
      .apply          = &apply_field_attribute_reader,
    },
    { .name           = "writer",
      .apply          = &apply_field_attribute_writer,
    },
    { NULL, NULL }
};

static void
S_class_apply_field_attribute(pTHX_ PADNAME *pn, OP *attr)
{
    assert(attr->op_type == OP_CONST);

    SV *name, *value;
    split_attr_nameval(cSVOPx_sv(attr), &name, &value);

    for(int i = 0; field_attributes[i].name; i++) {
        /* TODO: These attribute names are not UTF-8 aware */
        if(!strEQ(SvPVX(name), field_attributes[i].name))
            continue;

        (*field_attributes[i].apply)(aTHX_ pn, value);
        return;
    }

    PERL_THROW_ERROR_OBJECT_FIELD_ATTRIBUTE_UNKNOWN(name);
}

void
Perl_class_apply_field_attributes(pTHX_ PADNAME *pn, OP *attrlist)
{
    PERL_ARGS_ASSERT_CLASS_APPLY_FIELD_ATTRIBUTES;

    if(!attrlist)
        return;
    if(!pn || !PadnameIsFIELD(pn) || attrlist->op_type == OP_NULL) {
        op_free(attrlist);
        return;
    }

    if(attrlist->op_type == OP_LIST) {
        OP *o = cLISTOPx(attrlist)->op_first;
        assert(o->op_type == OP_PUSHMARK);
        o = OpSIBLING(o);

        for(; o; o = OpSIBLING(o))
            S_class_apply_field_attribute(aTHX_ pn, o);
    }
    else
        S_class_apply_field_attribute(aTHX_ pn, attrlist);

    op_free(attrlist);
}

void
Perl_class_set_field_defop(pTHX_ PADNAME *pn, OPCODE defmode, OP *defop)
{
    PERL_ARGS_ASSERT_CLASS_SET_FIELD_DEFOP;

    if(!pn || !PadnameIsFIELD(pn)) {
        op_free(defop);
        return;
    }

    assert(defmode == 0 || defmode == OP_ORASSIGN || defmode == OP_DORASSIGN);

    assert(HvSTASH_IS_CLASS_OR_ROLE(PL_curstash));

    op_free(PadnameFIELDINFO(pn)->defop);

    /* set here to ensure clean up if forbid_outofblock_ops() throws */
    PadnameFIELDINFO(pn)->defop = defop;
    PadnameFIELDINFO(pn)->has_default = cBOOL(defop);
    if(PadnameFIELDINFO(pn)->is_inherited)
        PERL_THROW_ERROR_OBJECT_FIELD_ATTRIBUTE_INHERITED_INVALID(PadnameSV(pn));

    forbid_outofblock_ops(defop, "field initialiser expression");

    char sigil = PadnamePV(pn)[0];
    switch(sigil) {
        case '$':
            defop = op_contextualize(defop, G_SCALAR);
            break;

        case '@':
        case '%':
            defop = op_contextualize(op_force_list(defop), G_LIST);
            break;
    }

    PadnameFIELDINFO(pn)->defop = newLISTOP(OP_LINESEQ, 0,
        newSTATEOP(0, NULL, NULL), defop);
    switch(defmode) {
        case OP_DORASSIGN:
            PadnameFIELDINFO(pn)->def_if_undef = true;
            break;
        case OP_ORASSIGN:
            PadnameFIELDINFO(pn)->def_if_false = true;
            break;
    }
}

void
Perl_class_add_ADJUST(pTHX_ HV *stash, CV *cv)
{
    PERL_ARGS_ASSERT_CLASS_ADD_ADJUST;

    assert(HvSTASH_IS_CLASS_OR_ROLE(stash));
    struct xpvhv_aux *aux = HvAUX(stash);

    if(!aux->xhv_class_adjust_blocks)
        aux->xhv_class_adjust_blocks = newAV();

    av_push(aux->xhv_class_adjust_blocks, (SV *)cv);

    /* Record in proto-role for composition algebra */
    if (aux->xhv_class_proto_role) {
        if (!aux->xhv_class_proto_role->adjust_blocks)
            aux->xhv_class_proto_role->adjust_blocks = newAV();
        av_push(aux->xhv_class_proto_role->adjust_blocks,
                SvREFCNT_inc_simple_NN((SV *)cv));
    }
}

OP *
Perl_ck_classname(pTHX_ OP *o)
{
    PERL_ARGS_ASSERT_CK_CLASSNAME;

    if(!CvIsMETHOD(PL_compcv))
        PERL_THROW_ERROR_OBJECT_DEFINITION_CLASS_NAME_CONTEXT_REQUIRED();

    return o;
}

PP(pp_classname)
{
    dTARGET;

    SV *self = PAD_SVl(PADIX_SELF);
    if(!SvROK(self) || !SvOBJECT(SvRV(self)))
        PERL_THROW_ERROR_OBJECT_METHOD_CALL_STORAGE_REQUIRED();

    rpp_xpush_1(TARG);
    sv_ref(TARG, SvRV(self), true);

    return NORMAL;
}

/*
 * ex: set ts=8 sts=4 sw=4 et:
 */
