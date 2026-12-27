/* A regex engine that is not perl's own.
 *
 * It looks for the text of the pattern as it is written. Its private data
 * has nothing in common with that of perl's engine, so it shows whether
 * something takes the one for the other.
 *
 * These package variables are read when a pattern is compiled:
 *
 *   $XS::APItest::fake_regex_text   what the object has as its text:
 *                                   "raw" for the pattern as written, "none"
 *                                   for nothing, or else (?^:...) around it
 *   $XS::APItest::fake_regex_pok    set the POK flags of the object
 *   $XS::APItest::fake_regex_fill   what to fill the private data with
 */

typedef struct {
    /* This has the place of the fields, and the start of the program, that
     * perl's own engine would have here. All zeroes make an empty program
     * without any data. */
    UV     fill[64];
    char  *text;
    STRLEN len;
} fake_regex_private;

static fake_regex_private *
fake_regex_new_private(UV fill, const char *text, STRLEN len)
{
    fake_regex_private *priv;

    Newxz(priv, 1, fake_regex_private);
    for (Size_t i = 0; i < C_ARRAY_LENGTH(priv->fill); i++)
        priv->fill[i] = fill;
    priv->text = savepvn(text, len);
    priv->len  = len;
    return priv;
}

static I32
fake_regex_exec(pTHX_ REGEXP * const rx, char *stringarg, char *strend,
                char *strbeg, SSize_t minend, SV *sv, void *data, U32 flags)
{
    regexp * const re = ReANY(rx);
    const fake_regex_private * const priv
                                = (const fake_regex_private *)re->pprivate;
    PERL_UNUSED_ARG(minend);
    PERL_UNUSED_ARG(sv);
    PERL_UNUSED_ARG(data);
    PERL_UNUSED_ARG(flags);

    const char * const found
        = ninstr(stringarg, strend, priv->text, priv->text + priv->len);
    if (!found)
        return 0;

    re->offs[0].start = found - strbeg;
    re->offs[0].end   = found - strbeg + priv->len;
    re->lastparen     = 0;
    re->lastcloseparen = 0;
    return 1;
}

static char *
fake_regex_intuit(pTHX_ REGEXP * const rx, SV *sv, const char * const strbeg,
                  char *strpos, char *strend, const U32 flags,
                  re_scream_pos_data *data)
{
    PERL_UNUSED_ARG(rx);
    PERL_UNUSED_ARG(sv);
    PERL_UNUSED_ARG(strbeg);
    PERL_UNUSED_ARG(strend);
    PERL_UNUSED_ARG(flags);
    PERL_UNUSED_ARG(data);
    return strpos;
}

static SV *
fake_regex_checkstr(pTHX_ REGEXP * const rx)
{
    PERL_UNUSED_ARG(rx);
    return NULL;
}

static void
fake_regex_free(pTHX_ REGEXP * const rx)
{
    fake_regex_private * const priv
                            = (fake_regex_private *)ReANY(rx)->pprivate;
    if (priv) {
        Safefree(priv->text);
        Safefree(priv);
    }
}

#ifdef USE_ITHREADS

static void *
fake_regex_dupe(pTHX_ REGEXP * const rx, CLONE_PARAMS *param)
{
    const fake_regex_private * const priv
                        = (const fake_regex_private *)ReANY(rx)->pprivate;
    PERL_UNUSED_ARG(param);
    return fake_regex_new_private(priv->fill[0], priv->text, priv->len);
}

#endif

static REGEXP *fake_regex_comp(pTHX_ SV * const pattern, U32 flags);
static REGEXP *fake_regex_op_comp(pTHX_ SV ** const patternp, int pat_count,
                    OP *expr, const struct regexp_engine *eng, REGEXP *old_re,
                    bool *is_bare_re, U32 orig_rx_flags, U32 pm_flags);

#ifdef USE_ITHREADS
#  define FAKE_REGEX_DUPE  fake_regex_dupe,
#else
#  define FAKE_REGEX_DUPE
#endif

#define FAKE_REGEX_ENGINE(op_comp)                                          \
{                                                                           \
    fake_regex_comp,                                                        \
    fake_regex_exec,                                                        \
    fake_regex_intuit,                                                      \
    fake_regex_checkstr,                                                    \
    fake_regex_free,                                                        \
    Perl_reg_numbered_buff_fetch,                                           \
    Perl_reg_numbered_buff_store,                                           \
    Perl_reg_numbered_buff_length,                                          \
    Perl_reg_named_buff,                                                    \
    Perl_reg_named_buff_iter,                                               \
    Perl_reg_qr_package,                                                    \
    FAKE_REGEX_DUPE                                                         \
    op_comp,                                                                \
    0                                                                       \
}

static const regexp_engine fake_regex_engine_plain = FAKE_REGEX_ENGINE(NULL);

/* The op_comp callback is not for other engines, but some define it. */
static const regexp_engine fake_regex_engine_op_comp
                                    = FAKE_REGEX_ENGINE(fake_regex_op_comp);

static REGEXP *
fake_regex_comp(pTHX_ SV * const pattern, U32 flags)
{
    SV * const text_sv = get_sv("XS::APItest::fake_regex_text", GV_ADD);
    SV * const pok_sv  = get_sv("XS::APItest::fake_regex_pok",  GV_ADD);
    SV * const fill_sv = get_sv("XS::APItest::fake_regex_fill", GV_ADD);
    const char * const kind = SvOK(text_sv) ? SvPV_nolen(text_sv) : "";

    STRLEN len;
    const char * const text = SvPV(pattern, len);

    REGEXP * const rx = (REGEXP *)newSV_type(SVt_REGEXP);
    regexp * const re = ReANY(rx);

    re->engine    = &fake_regex_engine_plain;
    re->extflags  = flags;
    re->compflags = flags & RXf_PMf_FLAGCOPYMASK;
    re->pprivate  = fake_regex_new_private(SvOK(fill_sv) ? SvUV(fill_sv) : 0,
                                           text, len);
    Newxz(re->offs, 1, regexp_paren_pair);

    if (strNE(kind, "none")) {
        SV * const wrapped = strEQ(kind, "raw")
                           ? newSVpvn_flags(text, len, SVs_TEMP)
                           : sv_2mortal(newSVpvs("(?^:"));
        if (strNE(kind, "raw")) {
            re->pre_prefix = SvCUR(wrapped);
            sv_catpvn(wrapped, text, len);
            sv_catpvs(wrapped, ")");
        }

        const STRLEN wraplen = SvCUR(wrapped);
        SvPV_set((SV *)rx, savepvn(SvPVX_const(wrapped), wraplen));
        SvCUR_set((SV *)rx, wraplen);
        SvLEN_set((SV *)rx, wraplen + 1);
        if (SvTRUE(pok_sv))
            SvPOK_on((SV *)rx);
    }
    if (SvUTF8(pattern))
        SvUTF8_on((SV *)rx);

    return rx;
}

static REGEXP *
fake_regex_op_comp(pTHX_ SV ** const patternp, int pat_count, OP *expr,
                   const struct regexp_engine *eng, REGEXP *old_re,
                   bool *is_bare_re, U32 orig_rx_flags, U32 pm_flags)
{
    bool bare = false;
    PERL_UNUSED_ARG(eng);
    PERL_UNUSED_ARG(old_re);

    /* Join the parts as perl does it for an engine without this callback */
    REGEXP * const rx
        = Perl_re_op_compile(aTHX_ patternp, pat_count, expr,
                             &fake_regex_engine_plain, NULL, &bare,
                             orig_rx_flags, pm_flags);
    if (is_bare_re)
        *is_bare_re = bare;
    if (!bare)
        ReANY(rx)->engine = &fake_regex_engine_op_comp;
    return rx;
}
