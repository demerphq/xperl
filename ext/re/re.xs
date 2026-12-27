#if defined(PERL_EXT_RE_DEBUG) && !defined(DEBUGGING)
#  define DEBUGGING
#  define DEBUGGING_RE_ONLY
#endif

#define PERL_NO_GET_CONTEXT
#include "EXTERN.h"
#include "perl.h"
#include "XSUB.h"
#include "re_comp.h"

#undef dXSBOOTARGSXSAPIVERCHK
/* skip API version checking due to different interp struct size but,
   this hack is until GitHub issue #14169 is resolved */
#define dXSBOOTARGSXSAPIVERCHK dXSBOOTARGSNOVERCHK

START_EXTERN_C

extern void my_nurex_optimize(pTHX_ SV *pattern, SV *output);
extern REGEXP*  my_re_compile (pTHX_ SV * const pattern, const U32 pm_flags);
extern REGEXP*  my_nurex_re_compile (pTHX_ SV * const pattern, const U32 pm_flags);
extern REGEXP*  my_re_op_compile (pTHX_ SV ** const patternp, int pat_count,
                    OP *expr, const regexp_engine* eng, REGEXP *volatile old_re,
                     bool *is_bare_re, U32 rx_flags, U32 pm_flags);

extern I32      my_regexec (pTHX_ REGEXP * const prog, char* stringarg, char* strend,
                            char* strbeg, SSize_t minend, SV* screamer,
                            void* data, U32 flags);

extern char*    my_re_intuit_start(pTHX_
                    REGEXP * const rx,
                    SV *sv,
                    const char * const strbeg,
                    char *strpos,
                    char *strend,
                    const U32 flags,
                    re_scream_pos_data *data);

extern SV*      my_re_intuit_string (pTHX_ REGEXP * const prog);

extern void     my_regfree (pTHX_ REGEXP * const r);

extern void     my_reg_numbered_buff_fetch(pTHX_ REGEXP * const rx, const I32 paren,
                                           SV * const usesv);
extern void     my_reg_numbered_buff_store(pTHX_ REGEXP * const rx, const I32 paren,
                                           SV const * const value);
extern I32      my_reg_numbered_buff_length(pTHX_ REGEXP * const rx,
                                            const SV * const sv, const I32 paren);

extern SV*      my_reg_named_buff(pTHX_ REGEXP * const, SV * const, SV * const,
                                  const U32);
extern SV*      my_reg_named_buff_iter(pTHX_ REGEXP * const rx,
                                       const SV * const lastkey, const U32 flags);

extern SV*      my_reg_qr_package(pTHX_ REGEXP * const rx);
#if defined(USE_ITHREADS)
extern void*    my_regdupe (pTHX_ REGEXP * const r, CLONE_PARAMS *param);
#endif
extern void     my_regprop(pTHX_
    const regexp *prog, SV* sv, const regnode* o,
    const regmatch_info *reginfo, const RExC_state_t *pRExC_state
);

EXTERN_C const struct regexp_engine my_reg_engine;
EXTERN_C const struct regexp_engine my_nurex_reg_engine;
EXTERN_C const struct regexp_engine wild_reg_engine;
EXTERN_C const struct regexp_engine wild_nurex_reg_engine;

END_EXTERN_C

/* The dupe entry exists only on threaded builds. */
#if defined(USE_ITHREADS)
#  define MY_REGDUPE(dupe) dupe,
#else
#  define MY_REGDUPE(dupe)
#endif

/* Each debugging engine comes in a pair, one for each compiler. */
#define MY_ENGINE(name, comp, flags)                                        \
const struct regexp_engine name = {                                         \
        comp,                                                               \
        my_regexec,                                                         \
        my_re_intuit_start,                                                 \
        my_re_intuit_string,                                                \
        my_regfree,                                                         \
        my_reg_numbered_buff_fetch,                                         \
        my_reg_numbered_buff_store,                                         \
        my_reg_numbered_buff_length,                                        \
        my_reg_named_buff,                                                  \
        my_reg_named_buff_iter,                                             \
        my_reg_qr_package,                                                  \
        MY_REGDUPE(my_regdupe)                                              \
        my_re_op_compile,                                                   \
        REGEXP_ENGINEf_PERL_PROGRAM|(flags)                                 \
}

/* For use with Unicode property wildcards, when we want to see the compilation
 * of the wildcard subpattern, but don't want to see the matching process.  All
 * but the compilation are the regcomp.c/regexec.c functions which aren't
 * subject to 'use re' */
#define WILD_ENGINE(name, comp, flags)                                      \
const struct regexp_engine name = {                                         \
        comp,                                                               \
        Perl_regexec_flags,                                                 \
        Perl_re_intuit_start,                                               \
        Perl_re_intuit_string,                                              \
        Perl_regfree_internal,                                              \
        Perl_reg_numbered_buff_fetch,                                       \
        Perl_reg_numbered_buff_store,                                       \
        Perl_reg_numbered_buff_length,                                      \
        Perl_reg_named_buff,                                                \
        Perl_reg_named_buff_iter,                                           \
        Perl_reg_qr_package,                                                \
        MY_REGDUPE(Perl_regdupe_internal)                                   \
        my_re_op_compile,                                                   \
        REGEXP_ENGINEf_PERL_PROGRAM|(flags)                                 \
}

MY_ENGINE(my_reg_engine, my_re_compile, 0);
MY_ENGINE(my_nurex_reg_engine, my_nurex_re_compile, REGEXP_ENGINEf_NUREX);
WILD_ENGINE(wild_reg_engine, my_re_compile, 0);
WILD_ENGINE(wild_nurex_reg_engine, my_nurex_re_compile, REGEXP_ENGINEf_NUREX);

/* True for the engines supplied with perl, whose regexps this module
 * knows how to inspect. */
#define KNOWN_ENGINE(engine)                                                \
    (   (engine) == &my_reg_engine || (engine) == &my_nurex_reg_engine      \
     || (engine) == &wild_reg_engine || (engine) == &wild_nurex_reg_engine  \
     || (engine) == &PL_core_reg_engine                                     \
     || (engine) == &PL_nurex_reg_engine)

#define newSVbool_(x) newSViv((x) ? 1 : 0)

MODULE = re     PACKAGE = re

void
_source_map(pattern)
    SV *pattern
    ALIAS:
        _rewrite_info = 1
        _pretty_info = 2
    PPCODE:
        REGEXP *rx = SvRX(pattern);
        if (rx && RX_ENGINE(rx) == &my_nurex_reg_engine) {
            const regexp_internal *ri = RXi_GET(ReANY(rx));
            const struct reg_data *data = ri ? ri->data : NULL;
            if (data) {
                for (U32 i = 1; i < data->count; i++) {
                    if (data->what[i] == (ix ? 'M' : 'm')) {
                        if (ix == 2) {
                            assert(i + 3 < data->count && data->what[i + 2] == 'S'
                                                && data->what[i + 3] == 'S');
                            i += 2;
                        }
                        XPUSHs(sv_mortalcopy(MUTABLE_SV(data->data[i])));
                        if (ix) {
                            assert(i + 1 < data->count && data->what[i + 1] == 'S');
                            XPUSHs(sv_mortalcopy(MUTABLE_SV(data->data[i + 1])));
                            XSRETURN(2);
                        }
                        XSRETURN(1);
                    }
                }
            }
        }
        XSRETURN_UNDEF;

void
_record_state_name(state)
    UV state
    PPCODE:
        if (state > REGMATCH_STATE_MAX)
            XSRETURN_UNDEF;
        XPUSHs(sv_2mortal(newSVpv(REGNODE_NAME(state), 0)));

void
_select(current, nurex, debug)
    SV *current
    int nurex
    int debug
    PPCODE:
        /* Return the engine for the scope after a change of compiler or
         * of debugging, as an integer for $^H{regcomp}, or undef for the
         * default engine. A negative argument keeps the setting that
         * the engine now in scope has. */
        const regexp_engine *engine = SvOK(current)
            ? INT2PTR(const regexp_engine *, SvIV(current)) : NULL;
        const bool now_nurex = engine
            ? cBOOL(engine->flags & REGEXP_ENGINEf_NUREX) : PL_nurex_default;
        const bool now_debug = engine == &my_reg_engine
                            || engine == &my_nurex_reg_engine;
        const bool want_nurex = nurex < 0 ? now_nurex : cBOOL(nurex);
        const bool want_debug = debug < 0 ? now_debug : cBOOL(debug);
        if (want_debug) {
            PL_colorset = 0;        /* Allow reinspection of ENV. */
            engine = want_nurex ? &my_nurex_reg_engine : &my_reg_engine;
        }
        else if (want_nurex == PL_nurex_default)
            XSRETURN_UNDEF;
        else
            engine = want_nurex ? &PL_nurex_reg_engine : &PL_core_reg_engine;
        XPUSHs(sv_2mortal(newSViv(PTR2IV(engine))));

void
optimize(pattern)
    SV *pattern
    PPCODE:
        SV *input = sv_mortalcopy(pattern);
        SV *output = sv_newmortal();
        if (SvROK(input))
            croak("re::optimize expects a pattern string");
        my_nurex_optimize(aTHX_ input, output);
        XPUSHs(output);

void
regmust(sv)
    SV * sv
PROTOTYPE: $
PREINIT:
    REGEXP *re;
PPCODE:
{
    if ((re = SvRX(sv)) /* assign deliberate */
       /* only for re engines we know about */
       && KNOWN_ENGINE(RX_ENGINE(re)))
    {
        SV *an = &PL_sv_no;
        SV *fl = &PL_sv_no;
        if (RX_ANCHORED_SUBSTR(re)) {
            an = sv_2mortal(newSVsv(RX_ANCHORED_SUBSTR(re)));
        } else if (RX_ANCHORED_UTF8(re)) {
            an = sv_2mortal(newSVsv(RX_ANCHORED_UTF8(re)));
        }
        if (RX_FLOAT_SUBSTR(re)) {
            fl = sv_2mortal(newSVsv(RX_FLOAT_SUBSTR(re)));
        } else if (RX_FLOAT_UTF8(re)) {
            fl = sv_2mortal(newSVsv(RX_FLOAT_UTF8(re)));
        }
        EXTEND(SP, 2);
        PUSHs(an);
        PUSHs(fl);
        XSRETURN(2);
    }
    XSRETURN_UNDEF;
}

SV *
optimization(sv)
    SV * sv
PROTOTYPE: $
PREINIT:
    REGEXP *re;
    regexp *r;
    struct reg_substr_datum * data;
    HV *hv;
CODE:
{
    re = SvRX(sv);
    if (!re) {
        XSRETURN_UNDEF;
    }

    /* only for re engines we know about */
    if (!KNOWN_ENGINE(RX_ENGINE(re))) {
        XSRETURN_UNDEF;
    }

    if (!PL_colorset) {
        reginitcolors();
    }

    r = ReANY(re);
    hv = newHV();

    hv_stores(hv, "minlen", newSViv(r->minlen));
    hv_stores(hv, "minlenret", newSViv(r->minlenret));
    hv_stores(hv, "gofs", newSViv(r->gofs));

    data = &r->substrs->data[0];
    hv_stores(hv, "anchored", data->substr
            ? newSVsv(data->substr) : &PL_sv_undef);
    hv_stores(hv, "anchored utf8", data->utf8_substr
            ? newSVsv(data->utf8_substr) : &PL_sv_undef);
    hv_stores(hv, "anchored min offset", newSViv(data->min_offset));
    hv_stores(hv, "anchored max offset", newSViv(data->max_offset));
    hv_stores(hv, "anchored end shift", newSViv(data->end_shift));

    data = &r->substrs->data[1];
    hv_stores(hv, "floating", data->substr
            ? newSVsv(data->substr) : &PL_sv_undef);
    hv_stores(hv, "floating utf8", data->utf8_substr
            ? newSVsv(data->utf8_substr) : &PL_sv_undef);
    hv_stores(hv, "floating min offset", newSViv(data->min_offset));
    hv_stores(hv, "floating max offset", newSViv(data->max_offset));
    hv_stores(hv, "floating end shift", newSViv(data->end_shift));

    hv_stores(hv, "checking", newSVpv(
        (!r->check_substr && !r->check_utf8)
            ? "none"
        : (    r->check_substr == r->substrs->data[1].substr
            && r->check_utf8   == r->substrs->data[1].utf8_substr
        )
            ? "floating"
        : "anchored"
    , 0));

    hv_stores(hv, "noscan", newSVbool_(r->intflags & PREGf_NOSCAN));
    hv_stores(hv, "isall", newSVbool_(r->extflags & RXf_CHECK_ALL));
    hv_stores(hv, "anchor SBOL", newSVbool_(r->intflags & PREGf_ANCH_SBOL));
    hv_stores(hv, "anchor MBOL", newSVbool_(r->intflags & PREGf_ANCH_MBOL));
    hv_stores(hv, "anchor GPOS", newSVbool_(r->intflags & PREGf_ANCH_GPOS));
    hv_stores(hv, "skip", newSVbool_(r->intflags & PREGf_SKIP));
    hv_stores(hv, "implicit", newSVbool_(r->intflags & PREGf_IMPLICIT));
    hv_stores(hv, "stclass_match",
              newSVbool_(r->intflags & (PREGf_STCLASS_MATCH | PREGf_STCLASS_RUN
                                       | PREGf_STCLASS_OPTIONAL
                                       | PREGf_LITERAL_LOOKBEHIND
                                       | PREGf_WHOLE_SPACE)));
    hv_stores(hv, "pending_fold", newSVbool_(r->intflags & PREGf_PENDING_FOLD));

    {
        RXi_GET_DECL(r, ri);
        if (ri->regstclass) {
            SV* sv = newSV(0);
            /* not Perl_regprop, we must have the DEBUGGING version */
            my_regprop(aTHX_ r, sv, ri->regstclass, NULL, NULL);
            hv_stores(hv, "stclass", sv);
        } else {
            hv_stores(hv, "stclass", &PL_sv_undef);
        }
    }

    RETVAL = newRV_noinc((SV *)hv);
}
OUTPUT:
    RETVAL

#
# ex: set ts=8 sts=4 sw=4 et:
#
