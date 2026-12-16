/*    builtin.c
 *
 *    Copyright (C) 2021 by Paul Evans and others
 *
 *    You may distribute under the terms of either the GNU General Public
 *    License or the Artistic License, as specified in the README file.
 *
 */

/*
 *      Any sufficiently advanced technology is indistinguishable from magic.
 *              --Arthur C. Clarke
 *
 *     [_Profiles of the Future_]
 */

/* This file contains the code that implements functions in perl's "builtin::"
 * namespace
 */

#include "EXTERN.h"
#define PERL_IN_BUILTIN_C
#include "perl.h"

#include "XSUB.h"
#include "class.h"
#include "overload.inc"

/* copied from op.c */
#define SHORTVER(maj,min) (((maj) << 8) | (min))

struct BuiltinFuncDescriptor {
    const char *name;
    U16 since_ver;
    bool is_experimental;
    XSUBADDR_t xsub;
    OP *(*checker)(pTHX_ OP *, GV *, SV *);
    IV ckval;
};

#define warn_experimental_builtin(name) S_warn_experimental_builtin(aTHX_ name)
static void S_warn_experimental_builtin(pTHX_ const char *name)
{
    /* diag_listed_as: Built-in function '%s' is experimental */
    PERL_WARN_WARNING_EXPERIMENTAL_BUILTIN_FUNCTION_USED(name);
}


XS(XS_builtin_true);
XS(XS_builtin_true)
{
    dXSARGS;
    if(items)
        croak_xs_usage(cv, "");
    EXTEND(SP, 1);
    XSRETURN_YES;
}

XS(XS_builtin_false);
XS(XS_builtin_false)
{
    dXSARGS;
    if(items)
        croak_xs_usage(cv, "");
    EXTEND(SP, 1);
    XSRETURN_NO;
}

XS(XS_builtin_inf);
XS(XS_builtin_inf)
{
    dXSARGS;
    if(items)
        croak_xs_usage(cv, "");
#ifdef DOUBLE_HAS_INF
    EXTEND(SP, 1);
    XSRETURN_NV(NV_INF);
#else
    PERL_THROW_BUILTIN_INF_NOT_IMPLEMENTED();
#endif
}

XS(XS_builtin_nan);
XS(XS_builtin_nan)
{
    dXSARGS;
    if(items)
        croak_xs_usage(cv, "");
#ifdef DOUBLE_HAS_NAN
    EXTEND(SP, 1);
    XSRETURN_NV(NV_NAN);
#else
    PERL_THROW_BUILTIN_NAN_NOT_IMPLEMENTED();
#endif
}

XS(XS_builtin_rand_bytes);
XS(XS_builtin_rand_bytes)
{
    dXSARGS;
    SV *count_sv;
    NV count_nv;
    NV integer;
    UV count;

    if (items != 1)
        croak_xs_usage(cv, "count");

    count_sv = ST(0);
    SvGETMAGIC(count_sv);
    if (!SvOK(count_sv) || !looks_like_number(count_sv))
        PERL_THROW_ERROR_RNG_BYTES_COUNT_INVALID();

    count_nv = SvNV_nomg(count_sv);
    integer = Perl_floor(count_nv);
    if (Perl_isnan(count_nv) || Perl_isinf(count_nv)
        || count_nv < 0.0 || count_nv != integer || count_nv > (NV)UV_MAX)
        PERL_THROW_ERROR_RNG_BYTES_COUNT_INVALID();

    count = SvUV_nomg(count_sv);
    if ((NV)count != integer || (STRLEN)count != count)
        PERL_THROW_ERROR_RNG_BYTES_COUNT_TOO_LARGE();

    {
        SV *result = sv_2mortal(Perl_call_rand_bytes(aTHX_ (STRLEN)count));
        SPAGAIN;
        ST(0) = result;
    }
    XSRETURN(1);
}

static UV
S_builtin_siphash_rounds(pTHX_ SV *value)
{
    STRLEN len;
    const char *digits;
    UV rounds = 0;

    SvGETMAGIC(value);
    if (!SvOK(value) || SvROK(value))
        PERL_THROW_ERROR_VALUE_SIPHASH_ROUND_COUNT_INVALID();
    digits = SvPV_nomg(value, len);
    if (!len)
        PERL_THROW_ERROR_VALUE_SIPHASH_ROUND_COUNT_INVALID();
    for (STRLEN i = 0; i < len; i++) {
        UV digit;
        if (!isDIGIT_A(digits[i]))
            PERL_THROW_ERROR_VALUE_SIPHASH_ROUND_COUNT_INVALID();
        digit = (UV)(digits[i] - '0');
        if (rounds > (UV_MAX - digit) / 10)
            PERL_THROW_ERROR_VALUE_SIPHASH_ROUND_COUNT_TOO_LARGE();
        rounds = rounds * 10 + digit;
    }
    return rounds;
}

XS(XS_builtin_siphash);
XS(XS_builtin_siphash)
{
    dXSARGS;
    const U8 default_seed[16] = {
        0x00, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07,
        0x08, 0x09, 0x0a, 0x0b, 0x0c, 0x0d, 0x0e, 0x0f
    };
    const U8 *seed = default_seed;
    const U8 *input;
    STRLEN input_len;
    UV rounds, final_rounds;
    U64 hash;
    U8 result[8];
    const bool variable = XSANY.any_i32 == 0;
    const I32 string_arg = variable ? 2 : 0;

    if (items < string_arg + 1 || items > string_arg + 2)
        croak_xs_usage(cv, variable ? "rounds, final_rounds, string, seed = undef"
                                    : "string, seed = undef");

    if (variable) {
        rounds = S_builtin_siphash_rounds(aTHX_ ST(0));
        final_rounds = S_builtin_siphash_rounds(aTHX_ ST(1));
    }
    else {
        rounds = XSANY.any_i32 == 1 ? 1 : 2;
        final_rounds = XSANY.any_i32 == 1 ? 3 : 4;
    }

    if (items == string_arg + 2) {
        SV *seed_sv = ST(string_arg + 1);
        STRLEN seed_len;
        SvGETMAGIC(seed_sv);
        if (!SvOK(seed_sv) || SvROK(seed_sv))
            PERL_THROW_ERROR_VALUE_SIPHASH_SEED_LENGTH_INVALID();
        seed = (const U8 *)SvPVbyte_nomg(seed_sv, seed_len);
        if (seed_len != 16)
            PERL_THROW_ERROR_VALUE_SIPHASH_SEED_LENGTH_INVALID();
    }

    {
        SV *input_sv = ST(string_arg);
        SvGETMAGIC(input_sv);
        if (!SvOK(input_sv) || SvROK(input_sv))
            PERL_THROW_ERROR_VALUE_SIPHASH_INPUT_BYTE_STRING_REQUIRED();
        input = (const U8 *)SvPVbyte_nomg(input_sv, input_len);
    }

    if (variable)
        hash = S_perl_hash_siphash_with_rounds_64(seed, input, input_len,
                                                   rounds, final_rounds);
    else if (rounds == 1)
        hash = S_perl_hash_siphash_1_3_64(seed, input, input_len);
    else
        hash = S_perl_hash_siphash_2_4_64(seed, input, input_len);

    for (int i = 0; i < 8; i++)
        result[i] = (U8)(hash >> (i * 8));
    ST(0) = sv_2mortal(newSVpvn((const char *)result, sizeof(result)));
    XSRETURN(1);
}

static U64
S_builtin_jumphash_unsigned(pTHX_ SV *value, bool bucket_count, U64 limit)
{
    STRLEN len;
    const char *digits;
    U64 number = 0;

    SvGETMAGIC(value);
    if (!SvOK(value) || SvROK(value)) {
        if (bucket_count)
            PERL_THROW_ERROR_VALUE_JUMPHASH_BUCKET_COUNT_INVALID();
        PERL_THROW_ERROR_VALUE_JUMPHASH_KEY_INVALID();
    }
    digits = SvPV_nomg(value, len);
    if (!len) {
        if (bucket_count)
            PERL_THROW_ERROR_VALUE_JUMPHASH_BUCKET_COUNT_INVALID();
        PERL_THROW_ERROR_VALUE_JUMPHASH_KEY_INVALID();
    }
    for (STRLEN i = 0; i < len; i++) {
        U64 digit;
        if (!isDIGIT_A(digits[i])) {
            if (bucket_count)
                PERL_THROW_ERROR_VALUE_JUMPHASH_BUCKET_COUNT_INVALID();
            PERL_THROW_ERROR_VALUE_JUMPHASH_KEY_INVALID();
        }
        digit = (U64)(digits[i] - '0');
        if (number > (limit - digit) / 10) {
            if (bucket_count)
                PERL_THROW_ERROR_VALUE_JUMPHASH_BUCKET_COUNT_TOO_LARGE();
            PERL_THROW_ERROR_VALUE_JUMPHASH_KEY_TOO_LARGE();
        }
        number = number * 10 + digit;
    }
    return number;
}

static I32
S_builtin_jumphash(U64 key, I32 buckets)
{
    I64 bucket = -1;
    I64 next = 0;

    while (next < buckets) {
        bucket = next;
        key = key * UINT64_C(2862933555777941757) + 1;
        next = (I64)((bucket + 1) *
                     (2147483648.0 / (double)((key >> 33) + 1)));
    }
    return (I32)bucket;
}

XS(XS_builtin_jumphash_integer);
XS(XS_builtin_jumphash_integer)
{
    dXSARGS;
    U64 key;
    U64 count;

    if (items != 2)
        croak_xs_usage(cv, "key, buckets");
    key = S_builtin_jumphash_unsigned(aTHX_ ST(0), FALSE, ~(U64)0);
    count = S_builtin_jumphash_unsigned(aTHX_ ST(1), TRUE, I32_MAX);
    if (!count)
        PERL_THROW_ERROR_VALUE_JUMPHASH_BUCKET_COUNT_INVALID();

    ST(0) = sv_2mortal(newSViv(S_builtin_jumphash(key, (I32)count)));
    XSRETURN(1);
}

XS(XS_builtin_jumphash_string);
XS(XS_builtin_jumphash_string)
{
    dXSARGS;
    static const U8 zero_seed[16] = { 0 };
    SV *string;
    const U8 *bytes;
    STRLEN len;
    U64 count;
    U64 key;

    if (items != 2)
        croak_xs_usage(cv, "string, buckets");
    string = ST(0);
    SvGETMAGIC(string);
    if (!SvOK(string) || SvROK(string))
        PERL_THROW_ERROR_VALUE_JUMPHASH_INPUT_BYTE_STRING_REQUIRED();
    bytes = (const U8 *)SvPVbyte_nomg(string, len);
    count = S_builtin_jumphash_unsigned(aTHX_ ST(1), TRUE, I32_MAX);
    if (!count)
        PERL_THROW_ERROR_VALUE_JUMPHASH_BUCKET_COUNT_INVALID();

    key = S_perl_hash_siphash_2_4_64(zero_seed, bytes, len);
    ST(0) = sv_2mortal(newSViv(S_builtin_jumphash(key, (I32)count)));
    XSRETURN(1);
}

XS(Perl_builtin_get_diagnostic_data);
XS(Perl_builtin_get_diagnostic_data)
{
    dXSARGS;
    SV *identifier;
    SV *result = NULL;

    if (items != 1)
        croak_xs_usage(cv, "number_or_code");

    identifier = ST(0);
    SvGETMAGIC(identifier);
    if (SvOK(identifier) && !SvROK(identifier)) {
        STRLEN length;
        const char *value = SvPV_nomg(identifier, length);
        bool decimal = length != 0;

        for (STRLEN i = 0; i < length; i++)
            if (!isDIGIT_A(value[i])) {
                decimal = FALSE;
                break;
            }

        if (decimal) {
            UV number = 0;
            bool valid = TRUE;

            for (STRLEN i = 0; i < length; i++) {
                const UV digit = (UV)(value[i] - '0');
                if (number > (UV_MAX - digit) / 10) {
                    valid = FALSE;
                    break;
                }
                number = number * 10 + digit;
            }
            if (valid)
                result = Perl_diag_data_by_number(aTHX_ number);
        }
        else
            result = Perl_diag_data_by_code(aTHX_ value, length);
    }

    SPAGAIN;
    ST(0) = result ? sv_2mortal(result) : &PL_sv_undef;
    XSRETURN(1);
}

enum {
    BUILTIN_CONST_FALSE,
    BUILTIN_CONST_TRUE,
    BUILTIN_CONST_INF,
    BUILTIN_CONST_NAN,
};

static OP *ck_builtin_const(pTHX_ OP *entersubop, GV *namegv, SV *ckobj)
{
    const struct BuiltinFuncDescriptor *builtin = NUM2PTR(const struct BuiltinFuncDescriptor *, SvUV(ckobj));

    if(builtin->is_experimental)
        warn_experimental_builtin(builtin->name);

    SV *prototype = newSVpvs("");
    SAVEFREESV(prototype);

    assert(entersubop->op_type == OP_ENTERSUB);

    entersubop = ck_entersub_args_proto(entersubop, namegv, prototype);

    SV *constval;
    switch(builtin->ckval) {
        case BUILTIN_CONST_FALSE: constval = &PL_sv_no; break;
        case BUILTIN_CONST_TRUE:  constval = &PL_sv_yes; break;
#ifdef DOUBLE_HAS_INF
        case BUILTIN_CONST_INF:   constval = newSVnv(NV_INF); break;
#else
        case BUILTIN_CONST_INF:   return entersubop;
#endif
#ifdef DOUBLE_HAS_NAN
        case BUILTIN_CONST_NAN:   constval = newSVnv(NV_NAN); break;
#else
        case BUILTIN_CONST_NAN:   return entersubop;
#endif
        default:
            PERL_PANIC_ERROR_INTERNAL_OPCODE_BUILTIN_CONSTANT_ID_UNKNOWN(builtin->ckval);
            break;
    }

    op_free(entersubop);

    return newSVOP(OP_CONST, 0, constval);
}

XS(XS_builtin_func1_scalar);
XS(XS_builtin_func1_scalar)
{
    dXSARGS;
    dXSI32;

    if(items != 1)
        croak_xs_usage(cv, "arg");

    switch(ix) {
        case OP_IS_BOOL:
            warn_experimental_builtin(PL_op_name[ix]);
            Perl_pp_is_bool(aTHX);
            break;

        case OP_IS_WEAK:
            Perl_pp_is_weak(aTHX);
            break;

        case OP_BLESSED:
            Perl_pp_blessed(aTHX);
            break;

        case OP_REFADDR:
            Perl_pp_refaddr(aTHX);
            break;

        case OP_REFTYPE:
            Perl_pp_reftype(aTHX);
            break;

        case OP_CEIL:
            Perl_pp_ceil(aTHX);
            break;

        case OP_FLOOR:
            Perl_pp_floor(aTHX);
            break;

        case OP_IS_TAINTED:
            Perl_pp_is_tainted(aTHX);
            break;

        case OP_STRINGIFY:
            {
                /* we could only call pp_stringify if we're sure there is a TARG
                   and if the XSUB is called from call_sv() or goto it may not
                   have one.
                */
                dXSTARG;
                sv_copypv(TARG, *PL_stack_sp);
                SvSETMAGIC(TARG);
                rpp_replace_1_1_NN(TARG);
            }
            break;

        default:
            PERL_PANIC_ERROR_INTERNAL_OPCODE_BUILTIN_SCALAR_DISPATCH_OP_UNKNOWN((IV) ix);
    }

    XSRETURN(1);
}

XS(XS_builtin_trim);
XS(XS_builtin_trim)
{
    dXSARGS;

    if (items != 1) {
        croak_xs_usage(cv, "arg");
    }

    dXSTARG;
    SV *source = TOPs;
    STRLEN len;
    const U8 *start;

    SvGETMAGIC(source);

    if (SvOK(source))
        start = (const U8*)SvPV_nomg_const(source, len);
    else {
        if (ckWARN(WARN_UNINITIALIZED))
            report_uninit(source);
        start = (const U8*)"";
        len = 0;
    }

    if (DO_UTF8(source)) {
        const U8 *end = start + len;

        /* Find the first non-space */
        while(len) {
            STRLEN thislen;
            if (!isSPACE_utf8_safe(start, end))
                break;
            start += (thislen = UTF8SKIP(start));
            len -= thislen;
        }

        /* Find the final non-space */
        STRLEN thislen;
        const U8 *cur_end = end;
        while ((thislen = is_SPACE_utf8_safe_backwards(cur_end, start))) {
            cur_end -= thislen;
        }
        len -= (end - cur_end);
    }
    else if (len) {
        while(len) {
            if (!isSPACE_L1(*start))
                break;
            start++;
            len--;
        }

        while(len) {
            if (!isSPACE_L1(start[len-1]))
                break;
            len--;
        }
    }

    sv_setpvn(TARG, (const char *)start, len);

    if (DO_UTF8(source))
        SvUTF8_on(TARG);
    else
        SvUTF8_off(TARG);

    SETTARG;

    XSRETURN(1);
}

XS(XS_builtin_export_lexically);
XS(XS_builtin_export_lexically)
{
    dXSARGS;

    warn_experimental_builtin("export_lexically");

    if(!PL_compcv)
        PERL_THROW_ERROR_LEXICAL_EXPORT_OUTSIDE_COMPILATION();

    if(items % 2)
        PERL_THROW_ERROR_LEXICAL_EXPORT_ODD_ARGUMENT_COUNT();

    for(int i = 0; i < items; i += 2) {
        SV *name = ST(i);
        SV *ref  = ST(i+1);

        if(!SvROK(ref))
            /* diag_listed_as: Expected %s reference in export_lexically */
            PERL_THROW_ERROR_LEXICAL_EXPORT_REFERENCE_REQUIRED();

        char sigil = SvPVX(name)[0];
        SV *rv = SvRV(ref);

        const char *bad = NULL;
        switch(sigil) {
            default:
                /* overwrites the pointer on the stack; but this is fine, the
                 * caller's value isn't modified */
                ST(i) = name = sv_2mortal(newSVpvf("&%" SVf, SVfARG(name)));

                /* FALLTHROUGH */
            case '&':
                if(SvTYPE(rv) != SVt_PVCV)
                    bad = "code";
                break;

            case '$':
                /* Permit any of SVt_NULL to SVt_PVMG. Technically this also
                 * includes SVt_INVLIST but it isn't thought possible for pureperl
                 * code to ever manage to see one of those. */
                if(SvTYPE(rv) > SVt_PVMG)
                    bad = "SCALAR";
                break;

            case '@':
                if(SvTYPE(rv) != SVt_PVAV)
                    bad = "ARRAY";
                break;

            case '%':
                if(SvTYPE(rv) != SVt_PVHV)
                    bad = "HASH";
                break;
        }

        if(bad)
            PERL_THROW_ERROR_LEXICAL_EXPORT_REFERENCE_TYPE_MISMATCH(
                PERL_DIAG_SELECTOR_FROM_ERROR_LEXICAL_EXPORT_REFERENCE_TYPE_MISMATCH_REFERENCE_TYPE(
                    bad));
    }

    prepare_export_lexical();

    for(int i = 0; i < items; i += 2) {
        SV *name = ST(i);
        SV *ref  = ST(i+1);

        export_lexical(name, SvRV(ref));
    }

    finish_export_lexical();
}

XS(XS_builtin_func1_void);
XS(XS_builtin_func1_void)
{
    dXSARGS;
    dXSI32;

    if(items != 1)
        croak_xs_usage(cv, "arg");

    switch(ix) {
        case OP_WEAKEN:
            Perl_pp_weaken(aTHX);
            break;

        case OP_UNWEAKEN:
            Perl_pp_unweaken(aTHX);
            break;

        default:
            PERL_PANIC_ERROR_INTERNAL_OPCODE_BUILTIN_VOID_DISPATCH_OP_UNKNOWN((IV) ix);
    }

    XSRETURN(0);
}

XS(XS_builtin_created_as_string)
{
    dXSARGS;

    if(items != 1)
        croak_xs_usage(cv, "arg");

    SV *arg = ST(0);
    SvGETMAGIC(arg);

    /* SV was created as string if it has POK and isn't bool */
    ST(0) = boolSV(SvPOK(arg) && !SvIsBOOL(arg));
    XSRETURN(1);
}

XS(XS_builtin_created_as_number)
{
    dXSARGS;

    if(items != 1)
        croak_xs_usage(cv, "arg");

    SV *arg = ST(0);
    SvGETMAGIC(arg);

    /* SV was created as number if it has NOK or IOK but not POK and is not bool */
    ST(0) = boolSV(SvNIOK(arg) && !SvPOK(arg) && !SvIsBOOL(arg));
    XSRETURN(1);
}

static OP *ck_builtin_func1(pTHX_ OP *entersubop, GV *namegv, SV *ckobj)
{
    const struct BuiltinFuncDescriptor *builtin = NUM2PTR(const struct BuiltinFuncDescriptor *, SvUV(ckobj));

    if(builtin->is_experimental)
        warn_experimental_builtin(builtin->name);

    SV *prototype = newSVpvs("$");
    SAVEFREESV(prototype);

    assert(entersubop->op_type == OP_ENTERSUB);

    entersubop = ck_entersub_args_proto(entersubop, namegv, prototype);

    OPCODE opcode = builtin->ckval;
    if(!opcode)
        return entersubop;

    OP *pushop = cUNOPx(entersubop)->op_first;
    if (!OpHAS_SIBLING(pushop)) {
        pushop = cUNOPx(pushop)->op_first;
    }

    OP *argop = OpSIBLING(pushop);

    if (!argop || !OpHAS_SIBLING(argop) || OpHAS_SIBLING(OpSIBLING(argop)))
        return entersubop;

    {
        OP *const excised = op_sibling_splice(NULL, pushop, 1, NULL);
        PERL_UNUSED_VAR(excised);
        assert(excised == argop);
    }

    U8 wantflags = entersubop->op_flags & OPf_WANT;

    op_free(entersubop);

    if(opcode == OP_STRINGIFY)
        /* Even though pp_stringify only looks at TOPs and conceptually works
         * on a single argument, it happens to be a LISTOP. I've no idea why
         */
        return newLISTOPn(opcode, wantflags,
            argop,
            NULL);
    else {
        OP * const op = newUNOP(opcode, wantflags, argop);

        /* since these pp funcs can be called from XS, and XS may be called
           without a normal ENTERSUB, we need to indicate to them that a targ
           has been allocated.
        */
        if (op->op_targ)
            op->op_private |= OPpENTERSUB_HASTARG;

        return op;
    }
}

/* This does not use the XS() macro so that op.c can see its prototype */
void
Perl_XS_builtin_indexed(pTHX_ CV *cv)
{
    PERL_ARGS_ASSERT_XS_BUILTIN_INDEXED;

    dXSARGS;
    PERL_UNUSED_ARG(cv);

    switch(GIMME_V) {
        case G_VOID:
            PERL_WARN_WARNING_VOID_USELESS_EXPRESSION_PV(
                PERL_DIAG_SEL_VOID_EXPR_LITERAL,
                perl_diag_word_operation_none, "builtin::indexed");
            XSRETURN(0);

        case G_SCALAR:
            PERL_WARN_WARNING_SCALAR_USELESS_EXPRESSION("builtin::indexed");
            ST(0) = sv_2mortal(newSViv(items * 2));
            XSRETURN(1);

        case G_LIST:
            break;
    }

    SSize_t retcount = items * 2;
    EXTEND(SP, retcount);

    /* Copy from [items-1] down to [0] so we don't have to make
     * temporary copies */
    for(SSize_t index = items - 1; index >= 0; index--) {
        /* Copy, not alias */
        ST(index * 2 + 1) = sv_mortalcopy(ST(index));
        ST(index * 2)     = sv_2mortal(newSViv(index));
    }

    XSRETURN(retcount);
}

/* Both builtins share argument handling. XSUBANY selects the rule family,
 * keeping cardinal and ordinal mappings independent of template selection. */
XS(Perl_builtin_plural_form);
XS(Perl_builtin_plural_form)
{
    dXSARGS;
    dXSI32;
    if (items != 2)
        croak_xs_usage(cv, "language, n");

    /* Snapshot magical arguments once. FETCH may run Perl and change either
     * argument, so keep the language PV alive while reading the number. */
    SV *language_sv = sv_mortalcopy(ST(0));
    SV *n_sv = sv_mortalcopy(ST(1));
    STRLEN language_length;
    STRLEN n_length;
    const char *language;
    const char *digits;
    const char *end;
    UV n;

    if (!SvOK(n_sv) || SvROK(n_sv))
        croak_xs_usage(cv, "language, unsigned integer n");
    digits = SvPV(n_sv, n_length);
    end = digits + n_length;
    while (digits + 1 < end && *digits == '0')
        digits++;
    const char *parsed_end = end;
    if (!grok_atoUV(digits, &n, &parsed_end) || parsed_end != end)
        croak_xs_usage(cv, "language, unsigned integer n");

    if (!SvOK(language_sv) || SvROK(language_sv))
        XSRETURN_UNDEF;
    language = SvPV(language_sv, language_length);
    if (strlen(language) != language_length)
        XSRETURN_UNDEF;

    const char *form = ix
        ? Perl_ordinal_plural_form(aTHX_ language, n)
        : Perl_cardinal_plural_form(aTHX_ language, n);
    if (!form)
        XSRETURN_UNDEF;
    ST(0) = sv_2mortal(newSVpv(form, 0));
    XSRETURN(1);
}

XS(XS_builtin_load_module);
XS(XS_builtin_load_module)
{
    dXSARGS;
    if (items != 1)
        croak_xs_usage(cv, "arg");
    SV *module_name = newSVsv(ST(0));
    if (!SvPOK(module_name)) {
        SvREFCNT_dec(module_name);
        croak_xs_usage(cv, "defined string");
    }
    load_module(PERL_LOADMOD_NOIMPORT, module_name, NULL, NULL);
    /* The loaded module's name is left intentionally on the stack for the
     * caller's benefit, and becomes load_module's return value. */
    XSRETURN(1);
}

XS(XS_builtin_package_does);
XS(XS_builtin_class_object_to_hash);
XS(XS_builtin_class_object_from_hash);

/*
=for apidoc_section $SV
=for apidoc builtin_package_does

Returns TRUE if a package or object has composed the specified role, without
dispatching an overridable method.

=cut
*/
bool
Perl_builtin_package_does(pTHX_ SV *package_or_object, SV *role)
{
    PERL_ARGS_ASSERT_BUILTIN_PACKAGE_DOES;
    return sv_does_role_sv(package_or_object, role);
}

XS(XS_builtin_package_does)
{
    dXSARGS;

    if (items != 2)
        croak_xs_usage(cv, "package-or-object, role");

    if (builtin_package_does(ST(0), ST(1)))
        XSRETURN_YES;

    XSRETURN_NO;
}
#define META_PACKAGE_CLASS "XPerl::Meta::Package"

static const MGVTBL S_meta_package_vtbl = { 0 };

static SV *
S_meta_stash_slot(pTHX_ HV *stash, const char *key, STRLEN len, bool utf8)
{
    /* A normal hash fetch can run FETCH on a tied symbol table.
     * Compare the keys kept in the stash itself in that case. */
    if (SvRMAGICAL(stash)) {
        SV *name = newSVpvn_flags(key, len, SVs_TEMP | (utf8 ? SVf_UTF8 : 0));
        for (STRLEN i = 0; i < HvENTRY_LIMIT(stash); i++) {
            HE *entry = HvENTRY_FIRST(stash, i);
            if (entry && HeKLEN(entry) >= 0 && HeVAL(entry) != &PL_sv_placeholder
                && sv_eq(name, hv_iterkeysv(entry)))
                return HeVAL(entry);
        }
        return NULL;
    }
    assert(len <= I32_MAX);
    SV **entry = hv_fetch(stash, key, utf8 ? -(I32)len : (I32)len, 0);
    return entry && *entry != &PL_sv_placeholder ? *entry : NULL;
}

static HV *
S_meta_package_lookup(pTHX_ const char *name, STRLEN len, bool utf8)
{
    HV *stash = PL_defstash;
    const char *part = name;
    const char *const end = name + len;

    if (!len || len > I32_MAX - 2)
        return NULL;
    if (memEQs(name, len, "main"))
        return stash;
    if (len >= 2 && memEQ(name, "::", 2))
        part += 2;

    /* gv_stash* can install a hash slot in an existing namespace glob. */
    while (part < end) {
        const char *separator = part;
        while (separator < end
               && *separator != '\''
               && !(*separator == ':' && end - separator > 1
                    && separator[1] == ':'))
            separator++;

        const STRLEN part_len = separator - part;
        if (!part_len)
            return NULL;
        const bool doubled_colon = end - separator >= 2 && separator[0] == ':';
        const char *key = part;
        if (!doubled_colon) {
            SV *qualified = newSVpvn_flags(part, part_len, SVs_TEMP);
            sv_catpvs(qualified, "::");
            key = SvPVX(qualified);
        }

        SV *entry = S_meta_stash_slot(aTHX_ stash, key, part_len + 2, utf8);
        if (!entry || !isGV_with_GP(entry) || !GvHV(MUTABLE_GV(entry)))
            return NULL;
        stash = GvHV(MUTABLE_GV(entry));

        if (separator == end)
            break;
        part = separator + (doubled_colon ? 2 : 1);
    }
    return stash;
}

static HV *
S_meta_package_referent(pTHX_ SV *mirror)
{
    if (!SvROK(mirror) || SvTYPE(SvRV(mirror)) != SVt_PVMG)
        return NULL;
    const MAGIC *magic = mg_findext(SvRV(mirror), PERL_MAGIC_ext,
                                    &S_meta_package_vtbl);
    return magic ? MUTABLE_HV(magic->mg_obj) : NULL;
}

static HV *
S_meta_package_invocant(pTHX_ SV *mirror)
{
    HV *stash = S_meta_package_referent(aTHX_ mirror);
    if (!stash)
        PERL_THROW_ERROR_TYPE_META_PACKAGE_MIRROR_REQUIRED();
    return stash;
}

XS_INTERNAL(XS_meta_package_name)
{
    dXSARGS;
    if (items != 1)
        croak_xs_usage(cv, "self");
    HV *stash = S_meta_package_invocant(aTHX_ ST(0));
    const HEK *name = HvNAME_HEK(stash);
    if (!name)
        XSRETURN_UNDEF;
    ST(0) = sv_2mortal(newSVhek(name));
    XSRETURN(1);
}

XS_INTERNAL(XS_meta_package_is_current)
{
    dXSARGS;
    if (items != 1)
        croak_xs_usage(cv, "self");
    HV *stash = S_meta_package_invocant(aTHX_ ST(0));
    const HEK *name = HvNAME_HEK(stash);
    ST(0) = boolSV(name && S_meta_package_lookup(aTHX_ HEK_KEY(name),
                                                HEK_LEN(name), HEK_UTF8(name))
                           == stash);
    XSRETURN(1);
}

XS_INTERNAL(XS_meta_package_equal)
{
    dXSARGS;
    if (items != 3)
        croak_xs_usage(cv, "self, other, swapped");
    HV *stash = S_meta_package_invocant(aTHX_ ST(0));
    const bool equal = stash == S_meta_package_referent(aTHX_ ST(1));
    ST(0) = boolSV(equal != cBOOL(XSANY.any_i32));
    XSRETURN(1);
}

XS_INTERNAL(XS_meta_package_stringify)
{
    dXSARGS;
    if (items != 3)
        croak_xs_usage(cv, "self, other, swapped");
    HV *stash = S_meta_package_invocant(aTHX_ ST(0));
    const HEK *name = HvNAME_HEK(stash);
    SV *text = newSVpvs_flags(META_PACKAGE_CLASS "(", SVs_TEMP);
    if (name)
        sv_catsv_nomg(text, sv_2mortal(newSVhek(name)));
    sv_catpvs(text, ")");
    ST(0) = text;
    XSRETURN(1);
}

static SSize_t
S_meta_names_finish(pTHX_ SV **results, SSize_t count)
{
    if (GIMME_V != G_LIST) {
        results[0] = sv_2mortal(newSViv(count));
        return 1;
    }
    if (count > 1)
        sortsv(results, count, Perl_sv_cmp);
    return count;
}

XS_INTERNAL(XS_meta_package_packages)
{
    dXSARGS;
    if (items != 1)
        croak_xs_usage(cv, "self");
    HV *stash = S_meta_package_invocant(aTHX_ ST(0));
    const HEK *name = HvNAME_HEK(stash);
    SSize_t count = 0;
    for (STRLEN i = 0; i < HvENTRY_LIMIT(stash); i++) {
        HE *entry = HvENTRY_FIRST(stash, i);
        if (!entry || !isGV_with_GP(HeVAL(entry))
            || !GvHV(MUTABLE_GV(HeVAL(entry))))
            continue;
        const I32 len = HeKLEN(entry);
        if (len <= 2 || !memEQ(HeKEY(entry) + len - 2, "::", 2))
            continue;

        SV *child = newSVpvn_flags(HeKEY(entry), len - 2,
                                    SVs_TEMP | (HeKUTF8(entry) ? SVf_UTF8 : 0));
        if (name && !memEQs(HEK_KEY(name), HEK_LEN(name), "main")) {
            SV *qualified = sv_2mortal(newSVhek(name));
            sv_catpvs(qualified, "::");
            sv_catsv_nomg(qualified, child);
            child = qualified;
        }
        EXTEND(SP, count + 1);
        ST(count++) = child;
    }
    XSRETURN(S_meta_names_finish(aTHX_ &ST(0), count));
}

static bool
S_meta_overload_key(const char *key, STRLEN len)
{
    if (!len || key[0] != '(')
        return FALSE;
    if (memEQs(key, len, "(("))
        return TRUE;
    for (int i = 0; i < NofAMmeth; i++)
        if (len == PL_AMG_namelens[i] && memEQ(key, PL_AMG_names[i], len))
            return TRUE;
    return FALSE;
}

enum meta_slot {
    META_SCALAR, META_ARRAY, META_HASH, META_CODE, META_IO, META_FORMAT
};

static const struct {
    const char *prefix;
    STRLEN len;
} S_meta_slot_names[] = {
    { STR_WITH_LEN("$") }, { STR_WITH_LEN("@") }, { STR_WITH_LEN("%") },
    { STR_WITH_LEN("&") }, { STR_WITH_LEN("IO::") }, { STR_WITH_LEN("FORMAT::") },
};

static SV *
S_meta_symbol_slot(SV *entry, int slot)
{
    if (!entry || !isGV_with_GP(entry))
        return NULL;
    GV *gv = MUTABLE_GV(entry);
    switch (slot) {
    case META_SCALAR: return GvSV(gv);
    case META_ARRAY: return MUTABLE_SV(GvAV(gv));
    case META_HASH: return MUTABLE_SV(GvHV(gv));
    case META_CODE: return MUTABLE_SV(GvCVu(gv));
    case META_IO: return MUTABLE_SV(GvIOp(gv));
    case META_FORMAT: return MUTABLE_SV(GvFORM(gv));
    }
    NOT_REACHED;
    return NULL;
}

static bool
S_meta_compact_code(SV *entry)
{
    if (!entry || SvTYPE(entry) >= SVt_PVGV)
        return FALSE;
    if (SvROK(entry)) {
        const svtype type = SvTYPE(SvRV(entry));
        return type != SVt_PVHV && type != SVt_PVFM && type != SVt_PVIO;
    }
    return SvPOK(entry) || (SvIOK(entry) && SvIVX(entry) == -1);
}

static CV *
S_meta_binding_cv(SV *entry)
{
    SV *code = S_meta_symbol_slot(entry, META_CODE);
    if (!code && entry && SvROK(entry) && SvTYPE(SvRV(entry)) == SVt_PVCV)
        code = SvRV(entry);
    return code ? MUTABLE_CV(code) : NULL;
}

static bool
S_meta_symbol_hidden(pTHX_ SV *entry, const char *key, STRLEN len, int slot)
{
    /* These globs own their namespace, overload or anonymous CV
     * bookkeeping slots. User variables sharing the glob remain visible. */
    if (slot == META_HASH && len >= 2 && memEQ(key + len - 2, "::", 2))
        return TRUE;
    if (S_meta_overload_key(key, len)) {
        if (slot == META_CODE)
            return TRUE;
        if (slot == META_SCALAR) {
            if (memEQs(key, len, "()"))
                return TRUE;
            HV *overload = S_meta_package_lookup(aTHX_ STR_WITH_LEN("overload"), FALSE);
            SV *nil = overload ? S_meta_stash_slot(aTHX_ overload, STR_WITH_LEN("nil"), FALSE) : NULL;
            SV *handler = S_meta_symbol_slot(entry, META_CODE);
            if (handler && handler == S_meta_symbol_slot(nil, META_CODE))
                return TRUE;
        }
    }
    if (slot == META_CODE) {
        if (memEQs(key, len, "__ANON__")) {
            SV *cv = S_meta_symbol_slot(entry, slot);
            return cv && CvANON(MUTABLE_CV(cv));
        }
    }
    return FALSE;
}

static int
S_meta_symbol_prefix(const char *value, STRLEN len)
{
    for (int i = 0; i < (int)C_ARRAY_LENGTH(S_meta_slot_names); i++) {
        const STRLEN prefix_len = S_meta_slot_names[i].len;
        if (prefix_len <= len && memEQ(value, S_meta_slot_names[i].prefix, prefix_len))
            return i;
    }
    return -1;
}

XS_INTERNAL(XS_meta_package_symbols)
{
    dXSARGS;
    if (items < 1 || items > 2)
        croak_xs_usage(cv, "self, slot = undef");
    HV *stash = S_meta_package_invocant(aTHX_ ST(0));
    int filter = -1;
    if (items == 2) {
        STRLEN len;
        const char *prefix;
        SvGETMAGIC(ST(1));
        if (!SvOK(ST(1)) || SvROK(ST(1)))
            PERL_THROW_ERROR_VALUE_META_SYMBOL_SLOT_INVALID();
        prefix = SvPV_nomg(ST(1), len);
        filter = S_meta_symbol_prefix(prefix, len);
        if (filter < 0 || S_meta_slot_names[filter].len != len)
            PERL_THROW_ERROR_VALUE_META_SYMBOL_SLOT_INVALID();
    }
    SPAGAIN;

    SSize_t count = 0;
    for (STRLEN i = 0; i < HvENTRY_LIMIT(stash); i++) {
        HE *entry = HvENTRY_FIRST(stash, i);
        if (!entry || HeKLEN(entry) < 0 || HeVAL(entry) == &PL_sv_placeholder)
            continue;
        const char *key = HeKEY(entry);
        const STRLEN len = HeKLEN(entry);
        for (int slot = 0; slot < (int)C_ARRAY_LENGTH(S_meta_slot_names); slot++) {
            if (filter >= 0 && filter != slot)
                continue;
            SV *value = HeVAL(entry);
            if (S_meta_symbol_hidden(aTHX_ value, key, len, slot)
                || (!S_meta_symbol_slot(value, slot)
                    && !(slot == META_CODE && S_meta_compact_code(value))))
                continue;
            SV *symbol = newSVpvn_flags(S_meta_slot_names[slot].prefix,
                                       S_meta_slot_names[slot].len, SVs_TEMP);
            sv_catpvn_flags(symbol, key, len, HeKUTF8(entry) ? SV_CATUTF8 : SV_CATBYTES);
            EXTEND(SP, count + 1);
            ST(count++) = symbol;
        }
    }
    XSRETURN(S_meta_names_finish(aTHX_ &ST(0), count));
}

XS_INTERNAL(XS_meta_package_symbol)
{
    dXSARGS;
    if (items != 2)
        croak_xs_usage(cv, "self, name");
    HV *stash = S_meta_package_invocant(aTHX_ ST(0));
    STRLEN len;
    SvGETMAGIC(ST(1));
    if (!SvOK(ST(1)) || SvROK(ST(1)))
        PERL_THROW_ERROR_VALUE_META_SYMBOL_NAME_INVALID();
    const char *key = SvPV_nomg(ST(1), len);
    const int slot = S_meta_symbol_prefix(key, len);
    if (slot < 0 || len <= S_meta_slot_names[slot].len || len > I32_MAX)
        PERL_THROW_ERROR_VALUE_META_SYMBOL_NAME_INVALID();
    const STRLEN prefix_len = S_meta_slot_names[slot].len;
    key += prefix_len;
    len -= prefix_len;
    const bool utf8 = SvUTF8(ST(1));
    SV *entry = S_meta_stash_slot(aTHX_ stash, key, len, utf8);
    if (!entry || S_meta_symbol_hidden(aTHX_ entry, key, len, slot))
        XSRETURN_UNDEF;
    SV *value = S_meta_symbol_slot(entry, slot);
    if (slot == META_CODE && S_meta_compact_code(entry)) {
        if (SvROK(entry) && SvTYPE(SvRV(entry)) == SVt_PVCV)
            value = SvRV(entry);
        else {
            gv_init_pvn(MUTABLE_GV(entry), stash, key, len,
                        GV_ADDMULTI | (utf8 ? SVf_UTF8 : 0));
            value = S_meta_symbol_slot(entry, slot);
        }
    }
    SPAGAIN;
    if (!value)
        XSRETURN_UNDEF;
    ST(0) = sv_2mortal(newRV_inc(value));
    XSRETURN(1);
}

XS_INTERNAL(XS_meta_package_overloads)
{
    dXSARGS;
    if (items != 1)
        croak_xs_usage(cv, "self");
    HV *stash = S_meta_package_invocant(aTHX_ ST(0));
    SSize_t count = 0;
    for (int id = 1; id < NofAMmeth; id++) {
        SV *entry = S_meta_stash_slot(aTHX_ stash, PL_AMG_names[id],
                                     PL_AMG_namelens[id], FALSE);
        if (S_meta_symbol_slot(entry, META_CODE) || S_meta_compact_code(entry)) {
            EXTEND(SP, count + 1);
            ST(count++) = newSVpvn_flags(AMG_id2name(id), AMG_id2namelen(id), SVs_TEMP);
        }
    }
    XSRETURN(S_meta_names_finish(aTHX_ &ST(0), count));
}

#define META_SUB_CLASS "XPerl::Meta::Sub"

static const MGVTBL S_meta_sub_vtbl = { 0 };

enum meta_sub_compact_slot {
    SUB_OWNER, SUB_KEY, SUB_ENTRY, SUB_VALUE, SUB_PROTOTYPE, SUB_PACKAGE, SUB_CV
};

enum meta_sub_member {
    SUB_NAME_QUERY, SUB_PACKAGE_QUERY, SUB_FULLNAME, SUB_FILE, SUB_LINE, SUB_CODE,
    SUB_PROTOTYPE_QUERY, SUB_ASYNC, SUB_MULTI, SUB_METHOD, SUB_PREDICATE,
    SUB_LEXICAL, SUB_ANON, SUB_XS, SUB_CONSTANT, SUB_LVALUE, SUB_HAS_BODY
};

static SV *
S_meta_sub_record(pTHX_ SV *mirror)
{
    if (!SvROK(mirror) || SvTYPE(SvRV(mirror)) != SVt_PVMG)
        return NULL;
    const MAGIC *magic = mg_findext(SvRV(mirror), PERL_MAGIC_ext, &S_meta_sub_vtbl);
    return magic ? magic->mg_obj : NULL;
}

static SV *
S_meta_sub_invocant(pTHX_ SV *mirror)
{
    SV *record = S_meta_sub_record(aTHX_ mirror);
    if (!record)
        PERL_THROW_ERROR_TYPE_META_SUB_MIRROR_REQUIRED();
    return record;
}

static CV *
S_meta_sub_retained_cv(SV *record)
{
    if (SvTYPE(record) == SVt_PVCV)
        return MUTABLE_CV(record);
    SV *saved = AvARRAY(MUTABLE_AV(record))[SUB_CV];
    return SvTYPE(saved) == SVt_PVCV ? MUTABLE_CV(saved) : NULL;
}

static CV *
S_meta_sub_body(CV *cv)
{
    if (cv && CvISXSUB(cv) && CvASYNC(cv) && CvREFCOUNTED_ANYSV(cv))
        return MUTABLE_CV(CvXSUBANY(cv).any_sv);
    return cv;
}

static HV *
S_meta_cv_package(pTHX_ CV *cv)
{
    if (!CvHasNAME_HEK(cv) && CvHasNAME(cv)) {
        const GV *gv = CvGV(cv);
        /* A fully qualified declaration can have a different compiling stash. */
        if (gv)
            return GvSTASH(gv);
    }
    return CvSTASH(cv);
}

static SV *
S_meta_sub_name(pTHX_ SV *record, bool package)
{
    if (SvTYPE(record) == SVt_PVAV) {
        SV *value = AvARRAY(MUTABLE_AV(record))[package ? SUB_PACKAGE : SUB_KEY];
        return sv_mortalcopy(value);
    }

    CV *cv = MUTABLE_CV(record);
    const HEK *name = NULL;
    if (package) {
        HV *stash = S_meta_cv_package(aTHX_ cv);
        name = stash ? HvNAME_HEK(stash) : NULL;
    }
    else if (CvHasNAME_HEK(cv))
        name = CvNAME_HEK(cv);
    else if (CvHasNAME(cv)) {
        const GV *gv = CvGV(cv);
        if (gv)
            name = GvNAME_HEK(gv);
    }
    if (name)
        return newSVhek_mortal(name);
    return package ? &PL_sv_undef : newSVpvs_flags("__ANON__", SVs_TEMP);
}

static SV *
S_meta_sub_fullname(pTHX_ SV *record)
{
    SV *qualified = S_meta_sub_name(aTHX_ record, TRUE);
    if (!SvOK(qualified))
        qualified = newSVpvs_flags("__ANON__", SVs_TEMP);
    sv_catpvs(qualified, "::");
    sv_catsv_nomg(qualified, S_meta_sub_name(aTHX_ record, FALSE));
    return qualified;
}

static SV *
S_meta_sub_proto(pTHX_ CV *cv)
{
    return SvPOK(cv)
        ? newSVpvn_flags(SvPVX(cv), SvCUR(cv),
                        SVs_TEMP | (SvUTF8(cv) ? SVf_UTF8 : 0))
        : &PL_sv_undef;
}

static bool
S_meta_sub_same_text(pTHX_ SV *left, SV *right)
{
    return cBOOL(SvOK(left)) == cBOOL(SvOK(right))
        && (!SvOK(left) || sv_eq(left, right));
}

static bool
S_meta_sub_compact_matches(pTHX_ AV *record, SV *entry)
{
    SV **facts = AvARRAY(record);
    SV *value = facts[SUB_VALUE];

    if (entry != facts[SUB_ENTRY])
        return FALSE;
    if (isGV_with_GP(entry)) {
        CV *cv = GvCVu(MUTABLE_GV(entry));
        /* A constant retains its value SV during an ordinary upgrade.
         * A placeholder carries no comparable value into its new CV. */
        return SvOK(value) && cv && cv_const_sv_or_av(cv) == SvRV(value);
    }
    if (!S_meta_compact_code(entry))
        return FALSE;
    if (SvOK(value))
        return SvROK(entry) && SvRV(entry) == SvRV(value);
    return !SvROK(entry)
        && cBOOL(SvPOK(entry)) == cBOOL(SvOK(facts[SUB_PROTOTYPE]))
        && (!SvPOK(entry) || sv_eq(entry, facts[SUB_PROTOTYPE]));
}

static CV *
S_meta_sub_compact_cv(pTHX_ AV *record, bool materialize)
{
    SV **facts = AvARRAY(record);
    HV *stash = MUTABLE_HV(facts[SUB_OWNER]);
    SV *key = facts[SUB_KEY];
    const STRLEN len = SvCUR(key);
    const bool utf8 = SvUTF8(key);
    SV *entry = S_meta_stash_slot(aTHX_ stash, SvPVX(key), len, utf8);

    if (!S_meta_sub_compact_matches(aTHX_ record, entry))
        return NULL;
    if (isGV_with_GP(entry))
        return GvCVu(MUTABLE_GV(entry));
    if (!materialize)
        return NULL;

    gv_init_pvn(MUTABLE_GV(entry), stash, SvPVX(key), len,
                GV_ADDMULTI | (utf8 ? SVf_UTF8 : 0));
    return GvCVu(MUTABLE_GV(entry));
}

static const COP *
S_meta_sub_first_statement(CV *body)
{
    if (!body || CvISXSUB(body) || !CvROOT(body))
        return NULL;

    const COP *location = NULL;
    for (const OP *op = CvSTART(body); op && op != CvROOT(body); op = op->op_next) {
        if (OP_TYPE_IS_COP_NN(op)) {
            location = (const COP *)op;
            continue;
        }
        switch (op->op_type) {
        case OP_MULTIPARAM:
        case OP_ARGCHECK:
        case OP_ARGELEM:
        case OP_ARGDEFELEM:
        case OP_METHSTART:
            /* A prologue can have a COP on the declaration line. */
            location = NULL;
            break;
        default:
            if (location)
                return location;
        }
    }
    return NULL;
}

XS_INTERNAL(XS_meta_sub_property)
{
    dXSARGS;
    if (items != 1)
        croak_xs_usage(cv, "self");
    SV *record = S_meta_sub_invocant(aTHX_ ST(0));
    CV *bound = S_meta_sub_retained_cv(record);
    CV *body = S_meta_sub_body(bound);
    const cv_flags_t flags = body ? CvFLAGS(body) : 0;
    SV *value;

    switch (XSANY.any_i32) {
    case SUB_NAME_QUERY:    value = S_meta_sub_name(aTHX_ record, FALSE); break;
    case SUB_PACKAGE_QUERY: value = S_meta_sub_name(aTHX_ record, TRUE); break;
    case SUB_FULLNAME:      value = S_meta_sub_fullname(aTHX_ record); break;
    case SUB_FILE:
    case SUB_LINE: {
        const COP *location = S_meta_sub_first_statement(body);
        if (XSANY.any_i32 == SUB_LINE)
            value = location ? sv_2mortal(newSVuv(CopLINE(location))) : &PL_sv_undef;
        else {
            const char *file = location ? CopFILE(location) : body ? CvFILE(body) : NULL;
            value = file ? sv_2mortal(newSVpv(file, 0)) : &PL_sv_undef;
        }
        break;
    }
    case SUB_CODE:
        if (!bound) {
            bound = S_meta_sub_compact_cv(aTHX_ MUTABLE_AV(record), TRUE);
            if (!bound)
                PERL_THROW_ERROR_VALUE_META_SUB_STALE_BINDING(S_meta_sub_fullname(aTHX_ record));
            av_store(MUTABLE_AV(record), SUB_CV, SvREFCNT_inc_simple_NN(MUTABLE_SV(bound)));
        }
        value = sv_2mortal(newRV_inc(MUTABLE_SV(bound)));
        break;
    case SUB_PROTOTYPE_QUERY:
        value = body ? S_meta_sub_proto(aTHX_ body)
                     : sv_mortalcopy(AvARRAY(MUTABLE_AV(record))[SUB_PROTOTYPE]);
        break;
    case SUB_ASYNC:
        value = boolSV((bound && CvASYNC(bound)) || (flags & PERL_CVf_ASYNC));
        break;
    case SUB_MULTI:     value = boolSV(flags & PERL_CVf_MULTISUB); break;
    case SUB_METHOD:    value = boolSV(flags & CVf_IsMETHOD); break;
    case SUB_PREDICATE: value = boolSV(flags & PERL_CVf_PREDICATE); break;
    case SUB_LEXICAL:   value = boolSV(flags & CVf_LEXICAL); break;
    case SUB_ANON:      value = boolSV(flags & CVf_ANON); break;
    case SUB_XS:
        value = boolSV(flags & CVf_ISXSUB);
        break;
    case SUB_CONSTANT:
        value = boolSV(body ? flags & CVf_CONST
                   : SvOK(AvARRAY(MUTABLE_AV(record))[SUB_VALUE]));
        break;
    case SUB_LVALUE: value = boolSV(flags & CVf_LVALUE); break;
    case SUB_HAS_BODY:
        value = boolSV(body ? (CvISXSUB(body) ? CvXSUB(body) != NULL : CvROOT(body) != NULL)
                            : SvOK(AvARRAY(MUTABLE_AV(record))[SUB_VALUE]));
        break;
    default:
        NOT_REACHED;
        value = &PL_sv_undef;
    }
    SPAGAIN;
    ST(0) = value;
    XSRETURN(1);
}

XS_INTERNAL(XS_meta_sub_attributes)
{
    dXSARGS;
    if (items != 1)
        croak_xs_usage(cv, "self");
    CV *body = S_meta_sub_body(S_meta_sub_retained_cv(S_meta_sub_invocant(aTHX_ ST(0))));
    SSize_t count = 0;
    EXTEND(SP, 3);
    if (body && CvLVALUE(body))
        ST(count++) = newSVpvs_flags("lvalue", SVs_TEMP);
    if (body && CvNOWARN_AMBIGUOUS(body))
        ST(count++) = newSVpvs_flags("method", SVs_TEMP);
    if (body && CvPREDICATE(body))
        ST(count++) = newSVpvs_flags("predicate", SVs_TEMP);
    XSRETURN(S_meta_names_finish(aTHX_ &ST(0), count));
}

static bool
S_meta_sub_records_equal(pTHX_ SV *left, SV *right)
{
    CV *left_cv = S_meta_sub_retained_cv(left);
    CV *right_cv = S_meta_sub_retained_cv(right);
    if (!left_cv)
        left_cv = S_meta_sub_compact_cv(aTHX_ MUTABLE_AV(left), FALSE);
    if (!right_cv)
        right_cv = S_meta_sub_compact_cv(aTHX_ MUTABLE_AV(right), FALSE);
    if (left_cv && right_cv)
        return left_cv == right_cv;
    if (SvTYPE(left) != SVt_PVAV || SvTYPE(right) != SVt_PVAV)
        return FALSE;
    SV **a = AvARRAY(MUTABLE_AV(left));
    SV **b = AvARRAY(MUTABLE_AV(right));
    return a[SUB_OWNER] == b[SUB_OWNER] && a[SUB_ENTRY] == b[SUB_ENTRY]
        && S_meta_sub_same_text(aTHX_ a[SUB_KEY], b[SUB_KEY])
        && S_meta_sub_same_text(aTHX_ a[SUB_PROTOTYPE], b[SUB_PROTOTYPE])
        && cBOOL(SvROK(a[SUB_VALUE])) == cBOOL(SvROK(b[SUB_VALUE]))
        && (!SvROK(a[SUB_VALUE]) || SvRV(a[SUB_VALUE]) == SvRV(b[SUB_VALUE]));
}

XS_INTERNAL(XS_meta_sub_equal)
{
    dXSARGS;
    if (items != 3)
        croak_xs_usage(cv, "self, other, swapped");
    SV *left = S_meta_sub_invocant(aTHX_ ST(0));
    SV *right = S_meta_sub_record(aTHX_ ST(1));
    const bool equal = right && S_meta_sub_records_equal(aTHX_ left, right);
    ST(0) = boolSV(equal != cBOOL(XSANY.any_i32));
    XSRETURN(1);
}

XS_INTERNAL(XS_meta_sub_stringify)
{
    dXSARGS;
    if (items != 3)
        croak_xs_usage(cv, "self, other, swapped");
    SV *text = newSVpvs_flags(META_SUB_CLASS "(", SVs_TEMP);
    sv_catsv_nomg(text, S_meta_sub_fullname(aTHX_ S_meta_sub_invocant(aTHX_ ST(0))));
    sv_catpvs(text, ")");
    ST(0) = text;
    XSRETURN(1);
}

#define META_SIGNATURE_CLASS "XPerl::Meta::Signature"
#define META_PARAMETER_CLASS "XPerl::Meta::Parameter"

static const MGVTBL S_meta_signature_vtbl = { 0 };
static const MGVTBL S_meta_parameter_vtbl = { 0 };

enum meta_signature_member { SIGNATURE_SUB, SIGNATURE_PARAMS, SIGNATURE_MIN,
                             SIGNATURE_MAX, SIGNATURE_TEXT };
enum meta_parameter_member { PARAMETER_NAME, PARAMETER_SIGIL, PARAMETER_KIND,
                             PARAMETER_REQUIRED, PARAMETER_MODE, PARAMETER_INDEX };

enum meta_parameter_reference { PARAMETER_SIGNATURE, PARAMETER_POSITION };

enum meta_snapshot_kind { META_PARAMETER = 1, META_NOT_EQUAL = 2 };

static AV *
S_meta_signature_record(pTHX_ SV *mirror, bool parameter)
{
    if (!SvROK(mirror))
        return NULL;
    const MGVTBL *vtbl = parameter ? &S_meta_parameter_vtbl : &S_meta_signature_vtbl;
    const MAGIC *magic = mg_findext(SvRV(mirror), PERL_MAGIC_ext, vtbl);
    return magic ? MUTABLE_AV(magic->mg_obj) : NULL;
}

static AV *
S_meta_signature_invocant(pTHX_ SV *mirror, bool parameter)
{
    AV *record = S_meta_signature_record(aTHX_ mirror, parameter);
    if (!record) {
        if (parameter)
            PERL_THROW_ERROR_TYPE_META_PARAMETER_MIRROR_REQUIRED();
        PERL_THROW_ERROR_TYPE_META_SIGNATURE_MIRROR_REQUIRED();
    }
    return record;
}

static AV *
S_meta_signature_params(AV *signature)
{
    return MUTABLE_AV(AvARRAY(signature)[SIGNATURE_PARAMS]);
}

static AV *
S_meta_parameter_facts(AV *reference)
{
    AV *params = S_meta_signature_params(MUTABLE_AV(AvARRAY(reference)[PARAMETER_SIGNATURE]));
    return MUTABLE_AV(AvARRAY(params)[SvUVX(AvARRAY(reference)[PARAMETER_POSITION])]);
}

XS_INTERNAL(XS_meta_signature_property)
{
    dXSARGS;
    if (items != 1)
        croak_xs_usage(cv, "self");
    AV *record = S_meta_signature_invocant(aTHX_ ST(0), FALSE);
    ST(0) = sv_mortalcopy(AvARRAY(record)[XSANY.any_i32]);
    XSRETURN(1);
}

XS_INTERNAL(XS_meta_parameter_property)
{
    dXSARGS;
    if (items != 1)
        croak_xs_usage(cv, "self");
    AV *reference = S_meta_signature_invocant(aTHX_ ST(0), TRUE);
    const I32 member = XSANY.any_i32;
    ST(0) = sv_mortalcopy(member == PARAMETER_INDEX ? AvARRAY(reference)[PARAMETER_POSITION]
                         : AvARRAY(S_meta_parameter_facts(reference))[member]);
    XSRETURN(1);
}

static bool
S_meta_signatures_equal(pTHX_ AV *left, AV *right)
{
    SV **a = AvARRAY(left);
    SV **b = AvARRAY(right);
    if (left == right)
        return TRUE;
    if (a[SIGNATURE_SUB] != b[SIGNATURE_SUB]
        || !S_meta_sub_same_text(aTHX_ a[SIGNATURE_MIN], b[SIGNATURE_MIN])
        || !S_meta_sub_same_text(aTHX_ a[SIGNATURE_MAX], b[SIGNATURE_MAX])
        || !sv_eq(a[SIGNATURE_TEXT], b[SIGNATURE_TEXT]))
        return FALSE;
    AV *ap = S_meta_signature_params(left);
    AV *bp = S_meta_signature_params(right);
    if (AvFILLp(ap) != AvFILLp(bp))
        return FALSE;
    for (SSize_t i = 0; i <= AvFILLp(ap); i++) {
        SV **af = AvARRAY(MUTABLE_AV(AvARRAY(ap)[i]));
        SV **bf = AvARRAY(MUTABLE_AV(AvARRAY(bp)[i]));
        for (size_t j = PARAMETER_NAME; j <= PARAMETER_MODE; j++)
            if (!S_meta_sub_same_text(aTHX_ af[j], bf[j]))
                return FALSE;
    }
    return TRUE;
}

XS_INTERNAL(XS_meta_signature_equal)
{
    dXSARGS;
    if (items != 3)
        croak_xs_usage(cv, "self, other, swapped");
    const bool parameter = cBOOL(XSANY.any_i32 & META_PARAMETER);
    AV *left = S_meta_signature_invocant(aTHX_ ST(0), parameter);
    AV *right = S_meta_signature_record(aTHX_ ST(1), parameter);
    bool equal = FALSE;
    if (right) {
        if (parameter)
            equal = SvUVX(AvARRAY(left)[PARAMETER_POSITION])
                    == SvUVX(AvARRAY(right)[PARAMETER_POSITION])
                && S_meta_signatures_equal(aTHX_ MUTABLE_AV(AvARRAY(left)[PARAMETER_SIGNATURE]),
                                           MUTABLE_AV(AvARRAY(right)[PARAMETER_SIGNATURE]));
        else
            equal = S_meta_signatures_equal(aTHX_ left, right);
    }
    ST(0) = boolSV(equal != cBOOL(XSANY.any_i32 & META_NOT_EQUAL));
    XSRETURN(1);
}

XS_INTERNAL(XS_meta_signature_stringify)
{
    dXSARGS;
    if (items != 3)
        croak_xs_usage(cv, "self, other, swapped");
    const bool parameter = cBOOL(XSANY.any_i32 & META_PARAMETER);
    AV *record = S_meta_signature_invocant(aTHX_ ST(0), parameter);
    SV *text;
    if (parameter) {
        SV **facts = AvARRAY(S_meta_parameter_facts(record));
        text = newSVpvs_flags(META_PARAMETER_CLASS "(", SVs_TEMP);
        sv_catsv_nomg(text, SvOK(facts[PARAMETER_NAME]) ? facts[PARAMETER_NAME]
                        : facts[PARAMETER_SIGIL]);
        sv_catpvs(text, ")");
    }
    else {
        text = newSVpvs_flags(META_SIGNATURE_CLASS, SVs_TEMP);
        sv_catsv_nomg(text, AvARRAY(record)[SIGNATURE_TEXT]);
    }
    ST(0) = text;
    XSRETURN(1);
}

static SV *S_meta_signature_wrap(pTHX_ AV *record, bool parameter);

XS_INTERNAL(XS_meta_signature_params)
{
    dXSARGS;
    if (items != 1)
        croak_xs_usage(cv, "self");
    AV *record = S_meta_signature_invocant(aTHX_ ST(0), FALSE);
    const SSize_t count = av_count(S_meta_signature_params(record));
    if (GIMME_V != G_LIST)
        XSRETURN_IV(count);

    EXTEND(SP, count);
    for (SSize_t i = 0; i < count; i++) {
        AV *reference = newAV_mortal();
        av_extend(reference, PARAMETER_POSITION);
        av_push_simple(reference, SvREFCNT_inc_simple_NN(MUTABLE_SV(record)));
        av_push_simple(reference, newSVuv(i));
        SV *mirror = S_meta_signature_wrap(aTHX_ reference, TRUE);
        SPAGAIN;
        ST(i) = mirror;
    }
    XSRETURN(count);
}

static HV *
S_meta_signature_class(pTHX_ bool parameter)
{
    const char *name = parameter ? META_PARAMETER_CLASS : META_SIGNATURE_CLASS;
    CV *method = parameter ? get_cvs(META_PARAMETER_CLASS "::name", 0)
                           : get_cvs(META_SIGNATURE_CLASS "::text", 0);
    XSUBADDR_t property = parameter ? XS_meta_parameter_property : XS_meta_signature_property;
    if (!method || !CvISXSUB(method) || CvXSUB(method) != property) {
        static const struct {
            const char *name;
            int member;
        } signature_members[] = {
            { META_SIGNATURE_CLASS "::min_args", SIGNATURE_MIN },
            { META_SIGNATURE_CLASS "::max_args", SIGNATURE_MAX },
            { META_SIGNATURE_CLASS "::text", SIGNATURE_TEXT },
        }, parameter_members[] = {
            { META_PARAMETER_CLASS "::name", PARAMETER_NAME },
            { META_PARAMETER_CLASS "::sigil", PARAMETER_SIGIL },
            { META_PARAMETER_CLASS "::kind", PARAMETER_KIND },
            { META_PARAMETER_CLASS "::index", PARAMETER_INDEX },
            { META_PARAMETER_CLASS "::is_required", PARAMETER_REQUIRED },
            { META_PARAMETER_CLASS "::default_mode", PARAMETER_MODE },
        };
        const size_t count = parameter ? C_ARRAY_LENGTH(parameter_members)
                                       : C_ARRAY_LENGTH(signature_members);
        for (size_t i = 0; i < count; i++) {
            method = newXS(parameter ? parameter_members[i].name : signature_members[i].name,
                           property, __FILE__);
            CvXSUBANY(method).any_i32 = parameter ? parameter_members[i].member
                                                 : signature_members[i].member;
        }
        if (!parameter)
            newXS(META_SIGNATURE_CLASS "::params", XS_meta_signature_params, __FILE__);
        method = newXS(parameter ? META_PARAMETER_CLASS "::(\"\"" : META_SIGNATURE_CLASS "::(\"\"",
                       XS_meta_signature_stringify, __FILE__);
        CvXSUBANY(method).any_i32 = parameter ? META_PARAMETER : 0;
        method = newXS(parameter ? META_PARAMETER_CLASS "::(==" : META_SIGNATURE_CLASS "::(==",
                       XS_meta_signature_equal, __FILE__);
        CvXSUBANY(method).any_i32 = parameter ? META_PARAMETER : 0;
        method = newXS(parameter ? META_PARAMETER_CLASS "::(!=" : META_SIGNATURE_CLASS "::(!=",
                       XS_meta_signature_equal, __FILE__);
        CvXSUBANY(method).any_i32 = parameter ? META_PARAMETER | META_NOT_EQUAL : META_NOT_EQUAL;
        method = newXS(parameter ? META_PARAMETER_CLASS "::()" : META_SIGNATURE_CLASS "::()",
                       XS_meta_signature_equal, __FILE__);
        sv_setiv(GvSVn(CvGV(method)), 1);
    }
    return gv_stashpv(name, 0);
}

static SV *
S_meta_signature_wrap(pTHX_ AV *record, bool parameter)
{
    SV *wrapped = newSV(0);
    SV *mirror = sv_2mortal(newRV_noinc(wrapped));
    const MGVTBL *vtbl = parameter ? &S_meta_parameter_vtbl : &S_meta_signature_vtbl;
    sv_magicext(wrapped, MUTABLE_SV(record), PERL_MAGIC_ext, vtbl, NULL, 0);
    sv_bless(mirror, S_meta_signature_class(aTHX_ parameter));
    SvREADONLY_on(wrapped);
    return mirror;
}

static AV *
S_meta_snapshot_signature(pTHX_ CV *bound, CV *body, const OP *binder)
{
    const struct op_multiparam_aux *aux = (const struct op_multiparam_aux *)cUNOP_AUXx(binder)->op_aux;
    struct op_signature_iterator it = { aux, OpSIBLING(binder), 0 };
    const Size_t count = aux->n_positional + aux->n_named + cBOOL(aux->slurpy);
    const bool invocant = CvIsMETHOD(body) && aux->n_positional;
    const PADNAMELIST *pad = PadlistNAMES(CvPADLIST(body));
    AV *params = newAV_mortal();
    SV *text = newSVpvs_flags("(", SVs_TEMP);

    for (Size_t i = 0; i < count; i++) {
        struct op_signature_parameter param;
        Perl_op_signature_next(&it, &param);
        if (i == 0 && invocant)
            continue;
        const PADNAME *pn = param.padix ? PadnamelistARRAY(pad)[param.padix] : NULL;
        SV *name = pn && PadnameLEN(pn) > 1
            ? newSVpvn_flags(PadnamePV(pn), PadnameLEN(pn), SVs_TEMP | (PadnameUTF8(pn) ? SVf_UTF8 : 0))
            : &PL_sv_undef;
        const char *mode = Perl_op_signature_default_mode(param.paramtest);
        AV *facts = newAV_mortal();
        av_extend(facts, PARAMETER_MODE);
        av_push_simple(facts, SvOK(name) ? SvREFCNT_inc_simple_NN(name) : &PL_sv_undef);
        av_push_simple(facts, newSVpvn(&param.sigil, 1));
        av_push_simple(facts, param.named ? newSVpvs("named")
                        : param.sigil == '$' ? newSVpvs("positional") : newSVpvs("slurpy"));
        av_push_simple(facts, boolSV(param.required));
        av_push_simple(facts, mode ? newSVpv(mode, 0) : &PL_sv_undef);
        if (AvFILLp(params) >= 0)
            sv_catpvs(text, ", ");
        if (param.named)
            sv_catpvs(text, ":");
        sv_catsv_nomg(text, SvOK(name) ? name : AvARRAY(facts)[PARAMETER_SIGIL]);
        if (mode)
            Perl_sv_catpvf(aTHX_ text, " %s ...", mode);
        av_push_simple(params, SvREFCNT_inc_simple_NN(MUTABLE_SV(facts)));
    }
    sv_catpvs(text, ")");

    AV *record = newAV_mortal();
    av_extend(record, SIGNATURE_TEXT);
    av_push_simple(record, SvREFCNT_inc_simple_NN(MUTABLE_SV(bound)));
    av_push_simple(record, SvREFCNT_inc_simple_NN(MUTABLE_SV(params)));
    av_push_simple(record, newSVuv(aux->min_args - invocant));
    av_push_simple(record, aux->slurpy ? &PL_sv_undef : newSVuv(aux->n_positional - invocant));
    av_push_simple(record, SvREFCNT_inc_simple_NN(text));
    return record;
}

XS_INTERNAL(XS_meta_sub_signature)
{
    dXSARGS;
    if (items != 1)
        croak_xs_usage(cv, "self");
    CV *bound = S_meta_sub_retained_cv(S_meta_sub_invocant(aTHX_ ST(0)));
    CV *body = S_meta_sub_body(bound);
    if (!body || CvMULTISUB(body))
        XSRETURN_UNDEF;
    const OP *binder = Perl_cv_signature_op(body);
    if (!binder)
        XSRETURN_UNDEF;
    AV *record = S_meta_snapshot_signature(aTHX_ bound, body, binder);
    SV *mirror = S_meta_signature_wrap(aTHX_ record, FALSE);
    SPAGAIN;
    ST(0) = mirror;
    XSRETURN(1);
}

#undef META_SIGNATURE_CLASS
#undef META_PARAMETER_CLASS

XS_INTERNAL(XS_meta_sub_clauses);

static HV *
S_meta_sub_class(pTHX)
{
    CV *method = get_cvs(META_SUB_CLASS "::name", 0);
    if (!method || !CvISXSUB(method) || CvXSUB(method) != XS_meta_sub_property) {
        static const struct {
            const char *method;
            int member;
        } members[] = {
            { META_SUB_CLASS "::name", SUB_NAME_QUERY },
            { META_SUB_CLASS "::package", SUB_PACKAGE_QUERY },
            { META_SUB_CLASS "::fullname", SUB_FULLNAME },
            { META_SUB_CLASS "::file", SUB_FILE },
            { META_SUB_CLASS "::line", SUB_LINE },
            { META_SUB_CLASS "::code", SUB_CODE },
            { META_SUB_CLASS "::prototype", SUB_PROTOTYPE_QUERY },
            { META_SUB_CLASS "::is_async", SUB_ASYNC },
            { META_SUB_CLASS "::is_multi", SUB_MULTI },
            { META_SUB_CLASS "::is_method", SUB_METHOD },
            { META_SUB_CLASS "::is_predicate", SUB_PREDICATE },
            { META_SUB_CLASS "::is_lexical", SUB_LEXICAL },
            { META_SUB_CLASS "::is_anon", SUB_ANON },
            { META_SUB_CLASS "::is_xs", SUB_XS },
            { META_SUB_CLASS "::is_constant", SUB_CONSTANT },
            { META_SUB_CLASS "::is_lvalue", SUB_LVALUE },
            { META_SUB_CLASS "::has_body", SUB_HAS_BODY },
        };
        for (size_t i = 0; i < C_ARRAY_LENGTH(members); i++) {
            method = newXS(members[i].method, XS_meta_sub_property, __FILE__);
            CvXSUBANY(method).any_i32 = members[i].member;
        }
        newXS(META_SUB_CLASS "::attributes", XS_meta_sub_attributes, __FILE__);
        newXS(META_SUB_CLASS "::signature", XS_meta_sub_signature, __FILE__);
        newXS(META_SUB_CLASS "::clauses", XS_meta_sub_clauses, __FILE__);
        newXS(META_SUB_CLASS "::(\"\"", XS_meta_sub_stringify, __FILE__);
        newXS(META_SUB_CLASS "::(==", XS_meta_sub_equal, __FILE__);
        method = newXS(META_SUB_CLASS "::(!=", XS_meta_sub_equal, __FILE__);
        CvXSUBANY(method).any_i32 = 1;
        method = newXS(META_SUB_CLASS "::()", XS_meta_sub_equal, __FILE__);
        sv_setiv(GvSVn(CvGV(method)), 1);
    }
    return gv_stashpvs(META_SUB_CLASS, 0);
}

static SV *
S_meta_sub_wrap(pTHX_ SV *record)
{
    SV *wrapped = newSV(0);
    SV *mirror = sv_2mortal(newRV_noinc(wrapped));
    sv_magicext(wrapped, record, PERL_MAGIC_ext, &S_meta_sub_vtbl, NULL, 0);
    sv_bless(mirror, S_meta_sub_class(aTHX));
    SvREADONLY_on(wrapped);
    return mirror;
}

#define META_CLAUSE_CLASS "XPerl::Meta::Clause"
static const MGVTBL S_meta_clause_vtbl = { 0 };

enum meta_clause_member { CLAUSE_SUB, CLAUSE_INDEX, CLAUSE_FILE, CLAUSE_LINE,
                          CLAUSE_GUARD, CLAUSE_MIN, CLAUSE_MAX, CLAUSE_BINDINGS };

static AV *
S_meta_clause_record(pTHX_ SV *mirror)
{
    const MAGIC *magic = SvROK(mirror)
        ? mg_findext(SvRV(mirror), PERL_MAGIC_ext, &S_meta_clause_vtbl) : NULL;
    return magic ? MUTABLE_AV(magic->mg_obj) : NULL;
}

static AV *
S_meta_clause_invocant(pTHX_ SV *mirror)
{
    AV *record = S_meta_clause_record(aTHX_ mirror);
    if (!record)
        PERL_THROW_ERROR_TYPE_META_CLAUSE_MIRROR_REQUIRED();
    return record;
}

XS_INTERNAL(XS_meta_clause_property)
{
    dXSARGS;
    if (items != 1)
        croak_xs_usage(cv, "self");
    AV *record = S_meta_clause_invocant(aTHX_ ST(0));
    const I32 member = XSANY.any_i32;
    SV *value = AvARRAY(record)[member];
    if (member == CLAUSE_SUB) {
        value = S_meta_sub_wrap(aTHX_ value);
        SPAGAIN;
    }
    else
        value = sv_mortalcopy(value);
    ST(0) = value;
    XSRETURN(1);
}

XS_INTERNAL(XS_meta_clause_bindings)
{
    dXSARGS;
    if (items != 1)
        croak_xs_usage(cv, "self");
    AV *record = S_meta_clause_invocant(aTHX_ ST(0));
    AV *names = MUTABLE_AV(AvARRAY(record)[CLAUSE_BINDINGS]);
    const SSize_t count = av_count(names);
    if (GIMME_V != G_LIST)
        XSRETURN_IV(count);
    EXTEND(SP, count);
    for (SSize_t i = 0; i < count; i++)
        ST(i) = sv_mortalcopy(AvARRAY(names)[i]);
    XSRETURN(count);
}

static bool
S_meta_clause_equal(pTHX_ AV *left, AV *right)
{
    if (left == right)
        return TRUE;
    SV **a = AvARRAY(left);
    SV **b = AvARRAY(right);
    if (a[CLAUSE_SUB] != b[CLAUSE_SUB])
        return FALSE;
    for (size_t i = CLAUSE_INDEX; i <= CLAUSE_MAX; i++)
        if (!S_meta_sub_same_text(aTHX_ a[i], b[i]))
            return FALSE;
    AV *an = MUTABLE_AV(a[CLAUSE_BINDINGS]);
    AV *bn = MUTABLE_AV(b[CLAUSE_BINDINGS]);
    if (AvFILLp(an) != AvFILLp(bn))
        return FALSE;
    for (SSize_t i = 0; i <= AvFILLp(an); i++)
        if (!sv_eq(AvARRAY(an)[i], AvARRAY(bn)[i]))
            return FALSE;
    return TRUE;
}

XS_INTERNAL(XS_meta_clause_equal)
{
    dXSARGS;
    if (items != 3)
        croak_xs_usage(cv, "self, other, swapped");
    AV *left = S_meta_clause_invocant(aTHX_ ST(0));
    AV *right = S_meta_clause_record(aTHX_ ST(1));
    const bool equal = right && S_meta_clause_equal(aTHX_ left, right);
    ST(0) = boolSV(equal != cBOOL(XSANY.any_i32));
    XSRETURN(1);
}

XS_INTERNAL(XS_meta_clause_stringify)
{
    dXSARGS;
    if (items != 3)
        croak_xs_usage(cv, "self, other, swapped");
    AV *record = S_meta_clause_invocant(aTHX_ ST(0));
    SV **facts = AvARRAY(record);
    SV *text = newSVpvs_flags(META_CLAUSE_CLASS "(", SVs_TEMP);
    sv_catsv_nomg(text, facts[CLAUSE_INDEX]);
    if (SvOK(facts[CLAUSE_FILE])) {
        sv_catpvs(text, ", ");
        sv_catsv_nomg(text, facts[CLAUSE_FILE]);
        if (SvOK(facts[CLAUSE_LINE])) {
            sv_catpvs(text, ":");
            sv_catsv_nomg(text, facts[CLAUSE_LINE]);
        }
    }
    sv_catpvs(text, ")");
    ST(0) = text;
    XSRETURN(1);
}

static HV *
S_meta_clause_class(pTHX)
{
    CV *method = get_cvs(META_CLAUSE_CLASS "::index", 0);
    if (!method || !CvISXSUB(method) || CvXSUB(method) != XS_meta_clause_property) {
        static const struct {
            const char *name;
            int member;
        } members[] = {
            { META_CLAUSE_CLASS "::sub", CLAUSE_SUB },
            { META_CLAUSE_CLASS "::index", CLAUSE_INDEX },
            { META_CLAUSE_CLASS "::file", CLAUSE_FILE },
            { META_CLAUSE_CLASS "::line", CLAUSE_LINE },
            { META_CLAUSE_CLASS "::has_guard", CLAUSE_GUARD },
            { META_CLAUSE_CLASS "::min_args", CLAUSE_MIN },
            { META_CLAUSE_CLASS "::max_args", CLAUSE_MAX },
        };
        for (size_t i = 0; i < C_ARRAY_LENGTH(members); i++) {
            method = newXS(members[i].name, XS_meta_clause_property, __FILE__);
            CvXSUBANY(method).any_i32 = members[i].member;
        }
        newXS(META_CLAUSE_CLASS "::bindings", XS_meta_clause_bindings, __FILE__);
        newXS(META_CLAUSE_CLASS "::(\"\"", XS_meta_clause_stringify, __FILE__);
        newXS(META_CLAUSE_CLASS "::(==", XS_meta_clause_equal, __FILE__);
        method = newXS(META_CLAUSE_CLASS "::(!=", XS_meta_clause_equal, __FILE__);
        CvXSUBANY(method).any_i32 = 1;
        method = newXS(META_CLAUSE_CLASS "::()", XS_meta_clause_equal, __FILE__);
        sv_setiv(GvSVn(CvGV(method)), 1);
    }
    return gv_stashpvs(META_CLAUSE_CLASS, 0);
}

static SV *
S_meta_op_clause(pTHX_ CV *bound, CV *body, const struct op_multisub_clause *clause,
                 SSize_t index)
{
    const struct dispatch_pattern_aux *pattern = clause->pattern;
    const OP *header = pattern->header_cop;
    const COP *cop = header && OP_TYPE_IS_COP_NN(header) ? cCOPx(header) : NULL;
    const char *file = cop ? CopFILE(cop) : NULL;
    SSize_t min, max;
    const bool known = Perl_multisub_clause_arity(aTHX_ body, pattern, &min, &max);
    AV *names = Perl_multisub_binding_names(aTHX_ body, pattern);
    AV *record = newAV_mortal();
    av_extend(record, CLAUSE_BINDINGS);
    av_push_simple(record, SvREFCNT_inc_simple_NN(MUTABLE_SV(bound)));
    av_push_simple(record, newSVuv(index));
    av_push_simple(record, file ? newSVpv(file, 0) : &PL_sv_undef);
    av_push_simple(record, cop && CopLINE(cop) != NOLINE ? newSVuv(CopLINE(cop)) : &PL_sv_undef);
    av_push_simple(record, boolSV(clause->has_guard));
    av_push_simple(record, known ? newSViv(min) : &PL_sv_undef);
    av_push_simple(record, known && max >= 0 ? newSViv(max) : &PL_sv_undef);
    av_push_simple(record, SvREFCNT_inc_simple_NN(MUTABLE_SV(names)));

    SV *wrapped = newSV(0);
    SV *mirror = sv_2mortal(newRV_noinc(wrapped));
    sv_magicext(wrapped, MUTABLE_SV(record), PERL_MAGIC_ext, &S_meta_clause_vtbl, NULL, 0);
    sv_bless(mirror, S_meta_clause_class(aTHX));
    SvREADONLY_on(wrapped);
    return mirror;
}

XS_INTERNAL(XS_meta_sub_clauses)
{
    dXSARGS;
    if (items != 1)
        croak_xs_usage(cv, "self");
    CV *bound = S_meta_sub_retained_cv(S_meta_sub_invocant(aTHX_ ST(0)));
    CV *body = S_meta_sub_body(bound);
    const OP *cursor = body ? Perl_cv_multisub_first_clause(body) : NULL;
    const bool list = GIMME_V == G_LIST;
    SSize_t count = 0;
    struct op_multisub_clause clause;
    while (Perl_op_multisub_next(&cursor, &clause)) {
        if (list) {
            SV *mirror = S_meta_op_clause(aTHX_ bound, body, &clause, count);
            SPAGAIN;
            EXTEND(SP, count + 1);
            ST(count) = mirror;
        }
        count++;
    }
    if (list)
        XSRETURN(count);
    XSRETURN_IV(count);
}

#undef META_CLAUSE_CLASS

static bool
S_meta_sub_binding(pTHX_ SV *entry, const char *key, STRLEN len)
{
    return !S_meta_symbol_hidden(aTHX_ entry, key, len, META_CODE)
        && (S_meta_symbol_slot(entry, META_CODE) || S_meta_compact_code(entry));
}

static SV *
S_meta_sub_for_binding(pTHX_ HV *owner, SV *key, SV *entry)
{
    CV *cv = S_meta_binding_cv(entry);
    if (cv)
        return S_meta_sub_wrap(aTHX_ MUTABLE_SV(cv));

    const HEK *package = HvNAME_HEK(owner);
    AV *facts = MUTABLE_AV(sv_2mortal(MUTABLE_SV(newAV())));
    av_extend(facts, SUB_CV);
    av_push_simple(facts, SvREFCNT_inc_simple_NN(MUTABLE_SV(owner)));
    av_push_simple(facts, newSVsv_nomg(key));
    av_push_simple(facts, SvREFCNT_inc_simple_NN(entry));
    av_push_simple(facts, SvROK(entry) ? newRV_inc(SvRV(entry)) : newSV(0));
    av_push_simple(facts, SvROK(entry) ? newSVpvs("")
                 : SvPOK(entry) ? newSVsv(entry) : newSV(0));
    av_push_simple(facts, package ? newSVhek(package) : newSV(0));
    av_push_simple(facts, newSV(0));
    return S_meta_sub_wrap(aTHX_ MUTABLE_SV(facts));
}

XS_INTERNAL(XS_meta_package_sub)
{
    dXSARGS;
    if (items != 2)
        croak_xs_usage(cv, "self, name");
    HV *stash = S_meta_package_invocant(aTHX_ ST(0));
    SV *name = ST(1);
    SvGETMAGIC(name);
    STRLEN len;
    if (!SvOK(name) || SvROK(name))
        PERL_THROW_ERROR_VALUE_META_SUB_NAME_INVALID();
    const char *key = SvPV_nomg(name, len);
    if (!len || len > I32_MAX)
        PERL_THROW_ERROR_VALUE_META_SUB_NAME_INVALID();
    SV *entry = S_meta_stash_slot(aTHX_ stash, key, len, SvUTF8(name));
    if (!entry || !S_meta_sub_binding(aTHX_ entry, key, len))
        XSRETURN_UNDEF;
    SV *mirror = S_meta_sub_for_binding(aTHX_ stash, name, entry);
    SPAGAIN;
    ST(0) = mirror;
    XSRETURN(1);
}

XS_INTERNAL(XS_meta_package_subs)
{
    dXSARGS;
    if (items != 1)
        croak_xs_usage(cv, "self");
    HV *stash = S_meta_package_invocant(aTHX_ ST(0));
    SSize_t count = 0;
    const bool names = GIMME_V == G_LIST;
    for (STRLEN i = 0; i < HvENTRY_LIMIT(stash); i++) {
        HE *entry = HvENTRY_FIRST(stash, i);
        if (!entry || HeKLEN(entry) < 0 || HeVAL(entry) == &PL_sv_placeholder)
            continue;
        if (!S_meta_sub_binding(aTHX_ HeVAL(entry), HeKEY(entry), HeKLEN(entry)))
            continue;
        if (names) {
            EXTEND(SP, count + 1);
            ST(count) = hv_iterkeysv(entry);
        }
        count++;
    }

    if (!names)
        XSRETURN_IV(count);
    if (!count)
        XSRETURN_EMPTY;
    if (count > 1)
        sortsv(&ST(0), count, Perl_sv_cmp);

    SSize_t filled = 0;
    for (SSize_t i = 0; i < count; i++) {
        SV *key = ST(i);
        SV *entry = S_meta_stash_slot(aTHX_ stash, SvPVX(key), SvCUR(key), SvUTF8(key));
        if (entry && S_meta_sub_binding(aTHX_ entry, SvPVX(key), SvCUR(key))) {
            SV *mirror = S_meta_sub_for_binding(aTHX_ stash, key, entry);
            SPAGAIN;
            ST(filled++) = mirror;
        }
    }
    XSRETURN(filled);
}

XS_INTERNAL(XS_builtin_meta_sub)
{
    dXSARGS;
    if (items != 1)
        croak_xs_usage(cv, "code");
    SV *arg = ST(0);
    SvGETMAGIC(arg);
    if (!SvROK(arg) || SvTYPE(SvRV(arg)) != SVt_PVCV)
        PERL_THROW_ERROR_TYPE_META_SUB_ARGUMENT_INVALID();
    SV *mirror = S_meta_sub_wrap(aTHX_ SvRV(arg));
    SPAGAIN;
    ST(0) = mirror;
    XSRETURN(1);
}

#undef META_SUB_CLASS

static AV *
S_meta_isa(pTHX_ HV *stash)
{
    SV *isa = S_meta_stash_slot(aTHX_ stash, STR_WITH_LEN("ISA"), FALSE);
    return isa && isGV_with_GP(isa) ? GvAV(MUTABLE_GV(isa)) : NULL;
}

static HV *
S_meta_stash_for_name(pTHX_ SV *name)
{
    STRLEN len;
    const char *key = SvPV_nomg_const(name, len);
    return S_meta_package_lookup(aTHX_ key, len, SvUTF8(name));
}

static AV *
S_meta_isa_names(pTHX_ HV *stash)
{
    AV *const names = newAV_mortal();
    const AV *isa = S_meta_isa(aTHX_ stash);
    if (!isa)
        return names;

    for (SSize_t i = 0; i <= AvFILLp(isa); i++) {
        SV *entry = AvARRAY(isa)[i];
        SV *name;
        if (entry && SvOK(entry)) {
            STRLEN len;
            SV *copy = sv_2mortal(newSVsv_nomg(entry));
            const char *pv = SvPV_flags_const(copy, len, SV_SKIP_OVERLOAD);
            if (!pv) {
                const HEK *package = HvNAME_HEK(stash);
                SV *owner = package ? newSVhek_mortal(package)
                    : newSVpvs_flags("__ANON__", SVs_TEMP);
                PERL_THROW_ERROR_VALUE_META_ISA_OVERLOADED_NAME(owner);
            }
            name = newSVpvn_flags(pv, len, SvUTF8(copy) ? SVf_UTF8 : 0);
        }
        else
            name = newSVpvs("");
        av_push_simple(names, name);
    }
    return names;
}

static void
S_meta_append_dfs(pTHX_ AV *result, AV *parents)
{
    HV *seen = MUTABLE_HV(newSV_type_mortal(SVt_PVHV));
    for (SSize_t i = 0; i <= AvFILLp(parents); i++) {
        AV *sequence = MUTABLE_AV(AvARRAY(parents)[i]);
        for (SSize_t j = 0; j <= AvFILLp(sequence); j++) {
            SV *name = AvARRAY(sequence)[j];
            if (!hv_exists_ent(seen, name, 0)) {
                av_push_simple(result, SvREFCNT_inc_simple_NN(name));
                (void)hv_store_ent(seen, name, &PL_sv_undef, 0);
            }
        }
        /* The first parent's DFS membership includes implicit UNIVERSAL. */
        if (!i)
            (void)hv_stores(seen, "UNIVERSAL", &PL_sv_undef);
    }
}

static void
S_meta_append_c3(pTHX_ const HEK *stash_name, AV *result, AV *sequences)
{
    const SSize_t count = av_count(sequences);
    HV *tails = MUTABLE_HV(newSV_type_mortal(SVt_PVHV));
    SSize_t *heads;
    SSize_t active = count;

    ENTER;
    Newxz(heads, count, SSize_t);
    SAVEFREEPV((char *)heads);
    for (SSize_t i = 0; i < count; i++) {
        AV *sequence = MUTABLE_AV(AvARRAY(sequences)[i]);
        for (SSize_t j = 1; j <= AvFILLp(sequence); j++) {
            HE *tail = hv_fetch_ent(tails, AvARRAY(sequence)[j], 1, 0);
            sv_inc_nomg(HeVAL(tail));
        }
    }

    while (active) {
        SV *winner = NULL;
        SV *candidate = NULL;
        for (SSize_t i = 0; i < count; i++) {
            AV *sequence = MUTABLE_AV(AvARRAY(sequences)[i]);
            if (heads[i] > AvFILLp(sequence))
                continue;
            candidate = AvARRAY(sequence)[heads[i]];
            HE *tail = hv_fetch_ent(tails, candidate, 0, 0);
            if (!tail || !SvIVX(HeVAL(tail))) {
                winner = candidate;
                break;
            }
        }
        if (!winner) {
            SV *exception = NULL;
            PERL_APPEND_ERROR_OBJECT_COMPOSITION_INHERITANCE_C3_HIERARCHY_INCONSISTENT(&exception, stash_name);
            for (SSize_t i = 0; i <= AvFILLp(result); i++)
                PERL_APPEND_ERROR_OBJECT_COMPOSITION_INHERITANCE_C3_MERGE_RESULT_CONTEXT(&exception, AvARRAY(result)[i]);
            PERL_APPEND_ERROR_OBJECT_COMPOSITION_INHERITANCE_C3_PARENT_CONFLICT_CONTEXT(&exception, candidate);
            Perl_diag_throw_exception_slot(aTHX_ &exception);
        }

        av_push_simple(result, SvREFCNT_inc_simple_NN(winner));
        for (SSize_t i = 0; i < count; i++) {
            AV *sequence = MUTABLE_AV(AvARRAY(sequences)[i]);
            if (heads[i] > AvFILLp(sequence) || !sv_eq(AvARRAY(sequence)[heads[i]], winner))
                continue;
            if (++heads[i] > AvFILLp(sequence)) {
                active--;
                continue;
            }
            HE *tail = hv_fetch_ent(tails, AvARRAY(sequence)[heads[i]], 0, 0);
            sv_dec(HeVAL(tail));
        }
    }
    LEAVE;
}

static AV *
S_meta_linearize(pTHX_ HV *stash, HV *memo, bool c3, U32 depth)
{
    const HEK *name = HvENAME_HEK(stash);
    if (!name)
        name = HvNAME_HEK(stash);
    if (!name)
        PERL_THROW_ERROR_OBJECT_COMPOSITION_INHERITANCE_LINEARIZATION_ANONYMOUS_STASH();

    SV **saved = hv_fetch(memo, (const char *)&stash, sizeof(stash), 0);
    if (depth > 100 || (saved && *saved == &PL_sv_undef))
        PERL_THROW_ERROR_OBJECT_COMPOSITION_INHERITANCE_LINEARIZATION_DEPTH_EXCEEDED(name);
    if (saved)
        return MUTABLE_AV(*saved);
    (void)hv_store(memo, (const char *)&stash, sizeof(stash), &PL_sv_undef, 0);

    AV *result = newAV_mortal();
    av_push_simple(result, newSVhek(name));
    AV *parents = S_meta_isa_names(aTHX_ stash);
    if (AvFILLp(parents) >= 0) {
        AV *sequences = newAV_mortal();
        for (SSize_t i = 0; i <= AvFILLp(parents); i++) {
            SV *parent = AvARRAY(parents)[i];
            HV *parent_stash = S_meta_stash_for_name(aTHX_ parent);
            AV *sequence;
            if (parent_stash)
                sequence = S_meta_linearize(aTHX_ parent_stash, memo, c3, depth + 1);
            else {
                sequence = newAV_mortal();
                av_push_simple(sequence, SvREFCNT_inc_simple_NN(parent));
            }
            av_push_simple(sequences, SvREFCNT_inc_simple_NN(MUTABLE_SV(sequence)));
        }
        if (c3 && AvFILLp(parents) > 0) {
            av_push_simple(sequences, SvREFCNT_inc_simple_NN(MUTABLE_SV(parents)));
            S_meta_append_c3(aTHX_ name, result, sequences);
        }
        else
            S_meta_append_dfs(aTHX_ result, sequences);
    }
    (void)hv_store(memo, (const char *)&stash, sizeof(stash),
                   SvREFCNT_inc_simple_NN(MUTABLE_SV(result)), 0);
    return result;
}

static const struct mro_alg *
S_meta_mro_algorithm(HV *stash)
{
    return HvHasAUX(stash) && HvAUX(stash)->xhv_mro_meta
        ? HvAUX(stash)->xhv_mro_meta->mro_which : NULL;
}

static AV *
S_meta_mro_order(pTHX_ HV *stash)
{
    const struct mro_alg *algorithm = S_meta_mro_algorithm(stash);
    const bool c3 = algorithm && memEQs(algorithm->name, algorithm->length, "c3");
    if (algorithm && !c3 && !memEQs(algorithm->name, algorithm->length, "dfs")) {
        SV *name = newSVpvn_flags(algorithm->name, algorithm->length,
                                 SVs_TEMP | (algorithm->kflags & HVhek_UTF8 ? SVf_UTF8 : 0));
        PERL_THROW_ERROR_VALUE_META_MRO_UNSUPPORTED(name);
    }

    /* Use separate per-query storage. Runtime MRO caches were built with
     * namespace lookup that can materialize stashes along the path. */
    HV *memo = MUTABLE_HV(newSV_type_mortal(SVt_PVHV));
    return S_meta_linearize(aTHX_ stash, memo, c3, 0);
}

struct meta_binding {
    HV *owner;
    SV *entry;
};

static AV *
S_meta_method_order(pTHX_ HV *root, bool include_universal)
{
    AV *owners = newAV_mortal();
    HV *universal = include_universal
        ? S_meta_package_lookup(aTHX_ STR_WITH_LEN("UNIVERSAL"), FALSE) : NULL;
    HV *const roots[] = { root, universal == root ? NULL : universal };
    for (size_t r = 0; r < C_ARRAY_LENGTH(roots); r++) {
        if (!roots[r])
            continue;
        AV *order = S_meta_mro_order(aTHX_ roots[r]);
        for (SSize_t i = 0; i <= AvFILLp(order); i++) {
            HV *owner = i ? S_meta_stash_for_name(aTHX_ AvARRAY(order)[i]) : roots[r];
            if (owner)
                av_push_simple(owners, SvREFCNT_inc_simple_NN(MUTABLE_SV(owner)));
        }
    }
    return owners;
}

static struct meta_binding
S_meta_resolve(pTHX_ AV *order, const char *key, STRLEN len, bool utf8,
               bool include_overload)
{
    struct meta_binding found = { NULL, NULL };
    for (SSize_t i = 0; i <= AvFILLp(order); i++) {
        HV *owner = MUTABLE_HV(AvARRAY(order)[i]);
        SV *entry = S_meta_stash_slot(aTHX_ owner, key, len, utf8);
        if ((S_meta_symbol_slot(entry, META_CODE) || S_meta_compact_code(entry))
            && (include_overload || !S_meta_symbol_hidden(aTHX_ entry, key, len, META_CODE))) {
            found.owner = owner;
            found.entry = entry;
            break;
        }
    }
    return found;
}

enum meta_class_query {
    META_KIND, META_SEALED, META_PARENTS, META_MRO, META_CHILDREN,
    META_DESCENDANTS, META_EVIDENCE, META_LOOKS_LIKE_CLASS
};

enum meta_evidence {
    META_DECLARED, META_ISA, META_SUBCLASSED, META_CONSTRUCTOR,
    META_OVERLOAD, META_DESTRUCTOR
};

static const HEK *
S_meta_require_current(pTHX_ HV *stash)
{
    const HEK *name = HvNAME_HEK(stash);
    if (!name)
        PERL_THROW_ERROR_VALUE_META_PACKAGE_UNNAMED();
    if (S_meta_package_lookup(aTHX_ HEK_KEY(name), HEK_LEN(name), HEK_UTF8(name))
        != stash)
        PERL_THROW_ERROR_VALUE_META_PACKAGE_STALE(newSVhek_mortal(name));
    return name;
}

static HV *
S_meta_reverse_isa(pTHX_ HV *stash, const HEK *canonical)
{
    const HEK *name = HvENAME_HEK(stash);
    if (!name)
        name = canonical;
    SV **entry = PL_isarev ? hv_fetchhek(PL_isarev, name, 0) : NULL;
    return entry ? MUTABLE_HV(*entry) : NULL;
}

static AV *
S_meta_subclass_names(pTHX_ HV *stash, HV *descendants, bool direct)
{
    AV *names = newAV_mortal();
    if (!descendants)
        return names;

    for (STRLEN i = 0; i < HvENTRY_LIMIT(descendants); i++) {
        HE *entry = HvENTRY_FIRST(descendants, i);
        if (!entry || HeKLEN(entry) < 0 || HeVAL(entry) == &PL_sv_placeholder)
            continue;
        SV *name = hv_iterkeysv(entry);
        HV *child = S_meta_stash_for_name(aTHX_ name);
        if (!child)
            continue;
        if (direct) {
            AV *parents = S_meta_isa_names(aTHX_ child);
            bool matches = FALSE;
            for (SSize_t j = 0; j <= AvFILLp(parents); j++) {
                if (S_meta_stash_for_name(aTHX_ AvARRAY(parents)[j]) == stash) {
                    matches = TRUE;
                    break;
                }
            }
            if (!matches)
                continue;
        }
        av_push_simple(names, SvREFCNT_inc_simple_NN(name));
    }
    return names;
}

static U32
S_meta_class_evidence(pTHX_ HV *stash, const HEK *canonical)
{
    AV *order = S_meta_method_order(aTHX_ stash, TRUE);
    AV *isa = S_meta_isa(aTHX_ stash);
    HV *descendants = S_meta_reverse_isa(aTHX_ stash, canonical);
    U32 evidence = 0;

    if (HvSTASH_IS_CLASS(stash))
        evidence |= 1U << META_DECLARED;
    if (isa && AvFILLp(isa) >= 0)
        evidence |= 1U << META_ISA;
    if (descendants && HvUSEDKEYS(descendants))
        evidence |= 1U << META_SUBCLASSED;

    static const struct {
        const char *key;
        STRLEN len;
        enum meta_evidence tag;
    } bindings[] = {
        { STR_WITH_LEN("new"), META_CONSTRUCTOR },
        { STR_WITH_LEN("(("), META_OVERLOAD },
        { STR_WITH_LEN("DESTROY"), META_DESTRUCTOR },
    };
    for (size_t i = 0; i < C_ARRAY_LENGTH(bindings); i++)
        if (S_meta_resolve(aTHX_ order, bindings[i].key, bindings[i].len, FALSE, TRUE).owner)
            evidence |= 1U << bindings[i].tag;
    return evidence;
}

static AV *
S_meta_evidence_names(pTHX_ U32 evidence)
{
    static const char *const tags[] = {
        "declared", "isa", "subclassed", "constructor", "overload", "destructor"
    };
    AV *names = newAV_mortal();
    for (size_t i = 0; i < C_ARRAY_LENGTH(tags); i++)
        if (evidence & (1U << i))
            av_push_simple(names, newSVpv(tags[i], 0));
    return names;
}

XS_INTERNAL(XS_meta_class_query)
{
    dXSARGS;
    if (items != 1)
        croak_xs_usage(cv, "self");
    HV *stash = S_meta_package_invocant(aTHX_ ST(0));
    const enum meta_class_query query = (enum meta_class_query)XSANY.any_i32;
    AV *names;
    bool sort = FALSE;

    switch (query) {
    case META_KIND:
        ST(0) = HvSTASH_IS_ROLE(stash) ? newSVpvs_flags("role", SVs_TEMP)
               : HvSTASH_IS_CLASS(stash) ? newSVpvs_flags("class", SVs_TEMP)
               : newSVpvs_flags("package", SVs_TEMP);
        XSRETURN(1);
    case META_SEALED:
        ST(0) = boolSV(HvSTASH_IS_CLASS_SEALED(stash));
        XSRETURN(1);
    case META_PARENTS:
        names = S_meta_isa_names(aTHX_ stash);
        break;
    case META_MRO:
        (void)S_meta_require_current(aTHX_ stash);
        names = S_meta_mro_order(aTHX_ stash);
        break;
    case META_CHILDREN:
    case META_DESCENDANTS: {
        const HEK *name = S_meta_require_current(aTHX_ stash);
        names = S_meta_subclass_names(aTHX_ stash, S_meta_reverse_isa(aTHX_ stash, name),
                                      query == META_CHILDREN);
        sort = TRUE;
        break;
    }
    case META_LOOKS_LIKE_CLASS:
        if (HvSTASH_IS_ROLE(stash))
            XSRETURN_NO;
        /* FALLTHROUGH */
    case META_EVIDENCE: {
        const HEK *name = S_meta_require_current(aTHX_ stash);
        const U32 evidence = S_meta_class_evidence(aTHX_ stash, name);
        if (query == META_LOOKS_LIKE_CLASS) {
            ST(0) = boolSV(evidence != 0);
            XSRETURN(1);
        }
        names = S_meta_evidence_names(aTHX_ evidence);
        break;
    }
    default:
        NOT_REACHED;
        XSRETURN_EMPTY;
    }

    const SSize_t count = AvFILLp(names) + 1;
    if (GIMME_V != G_LIST)
        XSRETURN_IV(count);
    EXTEND(SP, count);
    for (SSize_t i = 0; i < count; i++)
        ST(i) = AvARRAY(names)[i];
    XSRETURN(sort ? S_meta_names_finish(aTHX_ &ST(0), count) : count);
}


#define META_METHOD_CLASS "XPerl::Meta::Method"

static const MGVTBL S_meta_method_vtbl = { 0 };

enum meta_method_fact {
    METHOD_OWNER, METHOD_KEY, METHOD_SUB, METHOD_ORIGIN, METHOD_FLAGS
};

enum meta_method_record_slot {
    METHOD_BINDING, METHOD_FIELD
};

enum meta_method_query {
    METHOD_NAME, METHOD_OWNER_NAME, METHOD_ORIGIN_NAME, METHOD_SUB_MIRROR,
    METHOD_CURRENT, METHOD_GENERATED, METHOD_REQUIRED, METHOD_ACCESSOR_KIND,
    METHOD_FIELD_MIRROR
};

enum meta_method_collection {
    METHODS_LOCAL, METHODS_EFFECTIVE, METHODS_REQUIRED
};

struct meta_field_capture {
    HV *layouts;     /* Native layout stash to accessor slot and declaration. */
    HV *accessors;   /* Binding owner stash to declaration and binding names. */
};

static AV *S_meta_snapshot_method_field(pTHX_ struct meta_field_capture *capture,
                                         HV *owner, CV *cv);
static SV *S_meta_field_wrap(pTHX_ AV *record);

static SV **
S_meta_method_facts(AV *record)
{
    return AvARRAY(MUTABLE_AV(AvARRAY(record)[METHOD_BINDING]));
}

static AV *
S_meta_method_record(pTHX_ SV *mirror)
{
    if (!SvROK(mirror) || SvTYPE(SvRV(mirror)) != SVt_PVMG)
        return NULL;
    const MAGIC *magic = mg_findext(SvRV(mirror), PERL_MAGIC_ext, &S_meta_method_vtbl);
    return magic ? MUTABLE_AV(magic->mg_obj) : NULL;
}

static AV *
S_meta_method_invocant(pTHX_ SV *mirror)
{
    AV *record = S_meta_method_record(aTHX_ mirror);
    if (!record)
        PERL_THROW_ERROR_TYPE_META_METHOD_MIRROR_REQUIRED();
    return record;
}

static SV *
S_meta_method_description(pTHX_ SV **facts)
{
    HV *owner = MUTABLE_HV(facts[METHOD_OWNER]);
    HEK *const package = HvNAME_HEK(owner);
    SV *text = newSVpvs_flags(META_METHOD_CLASS "(", SVs_TEMP);
    if (package)
        sv_cathek(text, package);
    else
        sv_catpvs(text, "__ANON__");
    sv_catpvs(text, "::");
    sv_catsv_nomg(text, facts[METHOD_KEY]);
    sv_catpvs(text, ")");
    return text;
}

static bool
S_meta_method_is_current(pTHX_ SV **facts)
{
    HV *owner = MUTABLE_HV(facts[METHOD_OWNER]);
    const HEK *package = HvNAME_HEK(owner);
    if (!package
        || S_meta_package_lookup(aTHX_ HEK_KEY(package), HEK_LEN(package), HEK_UTF8(package))
           != owner)
        return FALSE;

    SV *key = facts[METHOD_KEY];
    SV *entry = S_meta_stash_slot(aTHX_ owner, SvPVX(key), SvCUR(key), SvUTF8(key));
    if (!entry)
        return FALSE;

    SV *record = S_meta_sub_record(aTHX_ facts[METHOD_SUB]);
    CV *retained = S_meta_sub_retained_cv(record);
    return retained ? retained == S_meta_binding_cv(entry)
                    : S_meta_sub_compact_matches(aTHX_ MUTABLE_AV(record), entry);
}

XS_INTERNAL(XS_meta_method_property)
{
    dXSARGS;
    if (items != 1)
        croak_xs_usage(cv, "self");
    AV *record = S_meta_method_invocant(aTHX_ ST(0));
    SV **facts = S_meta_method_facts(record);
    const U8 flags = (U8)SvUVX(facts[METHOD_FLAGS]);
    SV *value;

    switch (XSANY.any_i32) {
    case METHOD_NAME:
        value = sv_mortalcopy(facts[METHOD_KEY]);
        break;
    case METHOD_OWNER_NAME: {
        HV *owner = MUTABLE_HV(facts[METHOD_OWNER]);
        const HEK *package = HvNAME_HEK(owner);
        value = package ? newSVhek_mortal(package) : &PL_sv_undef;
        break;
    }
    case METHOD_ORIGIN_NAME:
        value = sv_mortalcopy(facts[METHOD_ORIGIN]);
        break;
    case METHOD_SUB_MIRROR:
        value = sv_mortalcopy(facts[METHOD_SUB]);
        break;
    case METHOD_CURRENT:
        value = boolSV(S_meta_method_is_current(aTHX_ facts));
        break;
    case METHOD_GENERATED:
        value = boolSV(flags & CLASS_METHOD_GENERATED);
        break;
    case METHOD_REQUIRED:
        value = boolSV(flags & CLASS_METHOD_REQUIRED);
        break;
    case METHOD_ACCESSOR_KIND:
        value = flags & CLASS_METHOD_READER ? newSVpvs_flags("reader", SVs_TEMP)
               : flags & CLASS_METHOD_WRITER ? newSVpvs_flags("writer", SVs_TEMP)
               : &PL_sv_undef;
        break;
    case METHOD_FIELD_MIRROR: {
        SV *field = AvARRAY(record)[METHOD_FIELD];
        value = SvTYPE(field) == SVt_PVAV
            ? S_meta_field_wrap(aTHX_ MUTABLE_AV(field)) : &PL_sv_undef;
        break;
    }
    default:
        NOT_REACHED;
        value = &PL_sv_undef;
    }
    ST(0) = value;
    XSRETURN(1);
}

XS_INTERNAL(XS_meta_method_equal)
{
    dXSARGS;
    if (items != 3)
        croak_xs_usage(cv, "self, other, swapped");
    SV **left = S_meta_method_facts(S_meta_method_invocant(aTHX_ ST(0)));
    AV *other = S_meta_method_record(aTHX_ ST(1));
    bool equal = FALSE;

    if (other) {
        SV **right = S_meta_method_facts(other);
        equal = left[METHOD_OWNER] == right[METHOD_OWNER]
             && sv_eq(left[METHOD_KEY], right[METHOD_KEY])
             && S_meta_sub_records_equal(aTHX_ S_meta_sub_record(aTHX_ left[METHOD_SUB]),
                                       S_meta_sub_record(aTHX_ right[METHOD_SUB]));
    }
    ST(0) = boolSV(equal != cBOOL(XSANY.any_i32));
    XSRETURN(1);
}

XS_INTERNAL(XS_meta_method_stringify)
{
    dXSARGS;
    if (items != 3)
        croak_xs_usage(cv, "self, other, swapped");
    AV *record = S_meta_method_invocant(aTHX_ ST(0));
    ST(0) = S_meta_method_description(aTHX_ S_meta_method_facts(record));
    XSRETURN(1);
}

static HV *
S_meta_method_class(pTHX)
{
    CV *method = get_cvs(META_METHOD_CLASS "::name", 0);
    if (!method || !CvISXSUB(method) || CvXSUB(method) != XS_meta_method_property) {
        static const struct {
            const char *name;
            enum meta_method_query query;
        } queries[] = {
            { META_METHOD_CLASS "::name", METHOD_NAME },
            { META_METHOD_CLASS "::owner", METHOD_OWNER_NAME },
            { META_METHOD_CLASS "::origin", METHOD_ORIGIN_NAME },
            { META_METHOD_CLASS "::sub", METHOD_SUB_MIRROR },
            { META_METHOD_CLASS "::is_current", METHOD_CURRENT },
            { META_METHOD_CLASS "::is_generated", METHOD_GENERATED },
            { META_METHOD_CLASS "::is_required", METHOD_REQUIRED },
            { META_METHOD_CLASS "::accessor_kind", METHOD_ACCESSOR_KIND },
            { META_METHOD_CLASS "::field", METHOD_FIELD_MIRROR },
        };
        for (size_t i = 0; i < C_ARRAY_LENGTH(queries); i++) {
            method = newXS(queries[i].name, XS_meta_method_property, __FILE__);
            CvXSUBANY(method).any_i32 = queries[i].query;
        }
        newXS(META_METHOD_CLASS "::(\"\"", XS_meta_method_stringify, __FILE__);
        newXS(META_METHOD_CLASS "::(==", XS_meta_method_equal, __FILE__);
        method = newXS(META_METHOD_CLASS "::(!=", XS_meta_method_equal, __FILE__);
        CvXSUBANY(method).any_i32 = 1;
        method = newXS(META_METHOD_CLASS "::()", XS_meta_method_equal, __FILE__);
        sv_setiv(GvSVn(CvGV(method)), 1);
    }
    return gv_stashpvs(META_METHOD_CLASS, 0);
}

static AV *
S_meta_method_describe(pTHX_ HV *owner, SV *key, SV *entry)
{
    CV *code = S_meta_binding_cv(entry);
    const U8 flags = code ? Perl_class_method_flags(aTHX_ owner, key, code) : 0;
    CV *body = S_meta_sub_body(code);

    /* A composed accessor runs against the consumer's layout. Its
     * original glob names the role that generated it. */
    HV *origin = !body ? owner
        : CvIsMETHOD(body) && !(flags & (CLASS_METHOD_READER | CLASS_METHOD_WRITER))
          ? CvSTASH(body) : S_meta_cv_package(aTHX_ body);
    const HEK *package = origin ? HvNAME_HEK(origin) : NULL;
    SV *sub = S_meta_sub_for_binding(aTHX_ owner, key, entry);
    AV *facts = newAV_mortal();
    av_extend(facts, METHOD_FLAGS);
    av_push_simple(facts, SvREFCNT_inc_simple_NN(MUTABLE_SV(owner)));
    av_push_simple(facts, newSVsv_nomg(key));
    av_push_simple(facts, SvREFCNT_inc_simple_NN(sub));
    av_push_simple(facts, package ? newSVhek(package) : newSV(0));
    av_push_simple(facts, newSVuv(flags));
    return facts;
}

static SV *
S_meta_method_wrap_record(pTHX_ AV *binding, AV *field)
{
    AV *record = newAV_mortal();
    av_push_simple(record, SvREFCNT_inc_simple_NN(MUTABLE_SV(binding)));
    av_push_simple(record, field ? SvREFCNT_inc_simple_NN(MUTABLE_SV(field)) : &PL_sv_undef);

    SV *wrapped = newSV(0);
    SV *mirror = sv_2mortal(newRV_noinc(wrapped));
    sv_magicext(wrapped, MUTABLE_SV(record), PERL_MAGIC_ext, &S_meta_method_vtbl, NULL, 0);
    sv_bless(mirror, S_meta_method_class(aTHX));
    SvREADONLY_on(wrapped);
    return mirror;
}

static SV *
S_meta_method_wrap(pTHX_ struct meta_field_capture *capture,
                   HV *owner, SV *key, SV *entry)
{
    AV *binding = S_meta_method_describe(aTHX_ owner, key, entry);
    const U8 flags = (U8)SvUVX(AvARRAY(binding)[METHOD_FLAGS]);
    AV *field = flags & (CLASS_METHOD_READER | CLASS_METHOD_WRITER)
        ? S_meta_snapshot_method_field(aTHX_ capture, owner, S_meta_binding_cv(entry)) : NULL;
    return S_meta_method_wrap_record(aTHX_ binding, field);
}

static bool
S_meta_local_method(pTHX_ HV *owner, SV *key, SV *entry)
{
    CV *code = S_meta_binding_cv(entry);
    if (HvSTASH_IS_CLASS_OR_ROLE(owner))
        return code && (CvIsMETHOD(code) || (Perl_class_method_flags(aTHX_ owner, key, code)
                                             & CLASS_METHOD_GENERATED));
    return code ? S_meta_cv_package(aTHX_ code) == owner : !SvPCS_IMPORTED(entry);
}

static void
S_meta_collect_methods(pTHX_ HV *bindings, HV *owner, enum meta_method_collection mode)
{
    if (mode == METHODS_REQUIRED && !HvSTASH_IS_ROLE(owner))
        return;
    for (STRLEN i = 0; i < HvENTRY_LIMIT(owner); i++) {
        HE *entry = HvENTRY_FIRST(owner, i);
        if (!entry || HeKLEN(entry) < 0 || HeVAL(entry) == &PL_sv_placeholder)
            continue;
        if (!S_meta_sub_binding(aTHX_ HeVAL(entry), HeKEY(entry), HeKLEN(entry)))
            continue;
        SV *key = hv_iterkeysv(entry);
        if (mode == METHODS_LOCAL && !S_meta_local_method(aTHX_ owner, key, HeVAL(entry)))
            continue;
        if (mode == METHODS_REQUIRED) {
            CV *cv = S_meta_binding_cv(HeVAL(entry));
            if (!cv || !(Perl_class_method_flags(aTHX_ owner, key, cv) & CLASS_METHOD_REQUIRED))
                continue;
        }
        if (!hv_exists_ent(bindings, key, 0))
            (void)hv_store_ent(bindings, key, SvREFCNT_inc_simple_NN(MUTABLE_SV(owner)), 0);
    }
}

XS_INTERNAL(XS_meta_package_method)
{
    dXSARGS;
    if (items != 2)
        croak_xs_usage(cv, "self, name");
    HV *stash = S_meta_package_invocant(aTHX_ ST(0));
    SV *name = ST(1);
    SvGETMAGIC(name);
    STRLEN len;
    if (!SvOK(name) || SvROK(name))
        PERL_THROW_ERROR_VALUE_META_METHOD_NAME_INVALID();
    const char *key = SvPV_nomg(name, len);
    if (!len || len > I32_MAX)
        PERL_THROW_ERROR_VALUE_META_METHOD_NAME_INVALID();
    SV *entry = S_meta_stash_slot(aTHX_ stash, key, len, SvUTF8(name));

    if (XSANY.any_i32) {
        (void)S_meta_require_current(aTHX_ stash);
        if (!S_meta_sub_binding(aTHX_ entry, key, len)) {
            AV *order = S_meta_method_order(aTHX_ stash, FALSE);
            struct meta_binding found = S_meta_resolve(aTHX_ order, key, len, SvUTF8(name), FALSE);
            if (!found.owner) {
                HV *universal = S_meta_package_lookup(aTHX_ STR_WITH_LEN("UNIVERSAL"), FALSE);
                if (universal && universal != stash) {
                    order = S_meta_method_order(aTHX_ universal, FALSE);
                    found = S_meta_resolve(aTHX_ order, key, len, SvUTF8(name), FALSE);
                }
            }
            if (!found.owner)
                XSRETURN_UNDEF;
            stash = found.owner;
            entry = found.entry;
        }
    }
    else if (!S_meta_sub_binding(aTHX_ entry, key, len)
             || !S_meta_local_method(aTHX_ stash, name, entry))
        XSRETURN_UNDEF;
    struct meta_field_capture capture = { NULL, NULL };
    SV *mirror = S_meta_method_wrap(aTHX_ &capture, stash, name, entry);
    SPAGAIN;
    ST(0) = mirror;
    XSRETURN(1);
}

XS_INTERNAL(XS_meta_package_methods)
{
    dXSARGS;
    if (items != 1)
        croak_xs_usage(cv, "self");
    HV *stash = S_meta_package_invocant(aTHX_ ST(0));
    HV *bindings = MUTABLE_HV(newSV_type_mortal(SVt_PVHV));

    const enum meta_method_collection mode = (enum meta_method_collection)XSANY.any_i32;
    if (mode == METHODS_EFFECTIVE) {
        (void)S_meta_require_current(aTHX_ stash);
        AV *order = S_meta_method_order(aTHX_ stash, TRUE);
        for (SSize_t i = 0; i <= AvFILLp(order); i++)
            S_meta_collect_methods(aTHX_ bindings, MUTABLE_HV(AvARRAY(order)[i]), mode);
    }
    else
        S_meta_collect_methods(aTHX_ bindings, stash, mode);

    if (GIMME_V != G_LIST)
        XSRETURN_UV(HvUSEDKEYS(bindings));
    SSize_t count = 0;
    for (STRLEN i = 0; i < HvENTRY_LIMIT(bindings); i++) {
        HE *entry = HvENTRY_FIRST(bindings, i);
        if (entry) {
            EXTEND(SP, count + 1);
            ST(count++) = hv_iterkeysv(entry);
        }
    }
    if (count > 1)
        sortsv(&ST(0), count, Perl_sv_cmp);

    struct meta_field_capture capture = { NULL, NULL };
    SSize_t filled = 0;
    for (SSize_t i = 0; i < count; i++) {
        SV *key = ST(i);
        HE *binding = hv_fetch_ent(bindings, key, 0, 0);
        HV *owner = MUTABLE_HV(HeVAL(binding));
        SV *entry = S_meta_stash_slot(aTHX_ owner, SvPVX(key), SvCUR(key), SvUTF8(key));
        if (entry && S_meta_sub_binding(aTHX_ entry, SvPVX(key), SvCUR(key))) {
            SV *mirror = S_meta_method_wrap(aTHX_ &capture, owner, key, entry);
            SPAGAIN;
            ST(filled++) = mirror;
        }
    }
    XSRETURN(filled);
}

#undef META_METHOD_CLASS

#define META_FIELD_CLASS "XPerl::Meta::Field"

static const MGVTBL S_meta_field_vtbl = { 0 };

enum meta_field_fact {
    FIELD_VIEW, FIELD_DECLARER, FIELD_ORIGIN, FIELD_STORAGE, FIELD_VIEW_NAME,
    FIELD_ORIGIN_NAME, FIELD_STORAGE_NAME, FIELD_NAME, FIELD_PARAM, FIELD_MODE,
    FIELD_SLOT, FIELD_PRIVATE, FIELD_INHERITED, FIELD_ACCESSOR_OWNER,
    FIELD_ACCESSOR_OWNER_NAME, FIELD_ACCESSORS
};

static SV *
S_meta_field_package_name(pTHX_ HV *stash)
{
    const HEK *name = stash ? HvNAME_HEK(stash) : NULL;
    return name ? newSVhek(name) : newSV(0);
}

static AV *
S_meta_field_record(pTHX_ SV *mirror)
{
    if (!SvROK(mirror) || SvTYPE(SvRV(mirror)) != SVt_PVMG)
        return NULL;
    const MAGIC *magic = mg_findext(SvRV(mirror), PERL_MAGIC_ext, &S_meta_field_vtbl);
    return magic ? MUTABLE_AV(magic->mg_obj) : NULL;
}

static AV *
S_meta_field_invocant(pTHX_ SV *mirror)
{
    AV *record = S_meta_field_record(aTHX_ mirror);
    if (!record)
        PERL_THROW_ERROR_TYPE_META_FIELD_MIRROR_REQUIRED();
    return record;
}

XS_INTERNAL(XS_meta_field_property)
{
    dXSARGS;
    if (items != 1)
        croak_xs_usage(cv, "self");
    AV *record = S_meta_field_invocant(aTHX_ ST(0));
    SV *value = AvARRAY(record)[XSANY.any_i32];
    ST(0) = sv_mortalcopy(value);
    XSRETURN(1);
}

XS_INTERNAL(XS_meta_field_has_default)
{
    dXSARGS;
    if (items != 1)
        croak_xs_usage(cv, "self");
    AV *record = S_meta_field_invocant(aTHX_ ST(0));
    ST(0) = boolSV(SvOK(AvARRAY(record)[FIELD_MODE]));
    XSRETURN(1);
}

XS_INTERNAL(XS_meta_field_equal)
{
    dXSARGS;
    if (items != 3)
        croak_xs_usage(cv, "self, other, swapped");
    SV **left = AvARRAY(S_meta_field_invocant(aTHX_ ST(0)));
    AV *other = S_meta_field_record(aTHX_ ST(1));
    bool equal = FALSE;

    if (other) {
        SV **right = AvARRAY(other);
        equal = left[FIELD_VIEW] == right[FIELD_VIEW]
             && left[FIELD_DECLARER] == right[FIELD_DECLARER]
             && left[FIELD_ORIGIN] == right[FIELD_ORIGIN]
             && left[FIELD_STORAGE] == right[FIELD_STORAGE]
             && sv_eq(left[FIELD_NAME], right[FIELD_NAME])
             && S_meta_sub_same_text(aTHX_ left[FIELD_PARAM], right[FIELD_PARAM])
             && S_meta_sub_same_text(aTHX_ left[FIELD_MODE], right[FIELD_MODE])
             && S_meta_sub_same_text(aTHX_ left[FIELD_SLOT], right[FIELD_SLOT])
             && left[FIELD_PRIVATE] == right[FIELD_PRIVATE]
             && left[FIELD_INHERITED] == right[FIELD_INHERITED];
    }
    ST(0) = boolSV(equal != cBOOL(XSANY.any_i32));
    XSRETURN(1);
}

XS_INTERNAL(XS_meta_field_stringify)
{
    dXSARGS;
    if (items != 3)
        croak_xs_usage(cv, "self, other, swapped");
    AV *record = S_meta_field_invocant(aTHX_ ST(0));
    SV **facts = AvARRAY(record);
    SV *text = newSVpvs_flags(META_FIELD_CLASS "(", SVs_TEMP);
    if (SvOK(facts[FIELD_VIEW_NAME]))
        sv_catsv_nomg(text, facts[FIELD_VIEW_NAME]);
    else
        sv_catpvs(text, "__ANON__");
    sv_catpvs(text, "::");
    sv_catsv_nomg(text, facts[FIELD_NAME]);
    sv_catpvs(text, ")");
    ST(0) = text;
    XSRETURN(1);
}

static AV *
S_meta_accessor_field_view(pTHX_ AV *record)
{
    SV **facts = AvARRAY(record);
    if (facts[FIELD_VIEW] == facts[FIELD_ACCESSOR_OWNER])
        return record;
    AV *view = newAV_mortal();
    av_extend(view, FIELD_ACCESSORS);
    for (SSize_t i = 0; i <= FIELD_ACCESSORS; i++) {
        SV *fact = i == FIELD_VIEW ? facts[FIELD_ACCESSOR_OWNER]
                   : i == FIELD_VIEW_NAME ? facts[FIELD_ACCESSOR_OWNER_NAME]
                   : facts[i];
        av_push_simple(view, SvREFCNT_inc_simple_NN(fact));
    }
    return view;
}

XS_INTERNAL(XS_meta_field_accessors)
{
    dXSARGS;
    if (items != 1)
        croak_xs_usage(cv, "self");
    AV *record = S_meta_field_invocant(aTHX_ ST(0));
    AV *accessors = MUTABLE_AV(AvARRAY(record)[FIELD_ACCESSORS]);
    const SSize_t count = AvFILLp(accessors) + 1;
    if (GIMME_V != G_LIST)
        XSRETURN_IV(count);
    if (!count)
        XSRETURN_EMPTY;

    AV *field = S_meta_accessor_field_view(aTHX_ record);
    EXTEND(SP, count);
    for (SSize_t i = 0; i < count; i++) {
        SV *method = S_meta_method_wrap_record(aTHX_ MUTABLE_AV(AvARRAY(accessors)[i]), field);
        SPAGAIN;
        ST(i) = method;
    }
    XSRETURN(count);
}

static HV *
S_meta_field_class(pTHX)
{
    CV *method = get_cvs(META_FIELD_CLASS "::name", 0);
    if (!method || !CvISXSUB(method) || CvXSUB(method) != XS_meta_field_property) {
        static const struct {
            const char *name;
            enum meta_field_fact fact;
        } queries[] = {
            { META_FIELD_CLASS "::name", FIELD_NAME },
            { META_FIELD_CLASS "::viewing_class", FIELD_VIEW_NAME },
            { META_FIELD_CLASS "::origin", FIELD_ORIGIN_NAME },
            { META_FIELD_CLASS "::storage_owner", FIELD_STORAGE_NAME },
            { META_FIELD_CLASS "::param_name", FIELD_PARAM },
            { META_FIELD_CLASS "::is_private", FIELD_PRIVATE },
            { META_FIELD_CLASS "::is_inherited", FIELD_INHERITED },
            { META_FIELD_CLASS "::default_mode", FIELD_MODE },
        };
        for (size_t i = 0; i < C_ARRAY_LENGTH(queries); i++) {
            method = newXS(queries[i].name, XS_meta_field_property, __FILE__);
            CvXSUBANY(method).any_i32 = queries[i].fact;
        }
        newXS(META_FIELD_CLASS "::has_default", XS_meta_field_has_default, __FILE__);
        newXS(META_FIELD_CLASS "::accessors", XS_meta_field_accessors, __FILE__);
        newXS(META_FIELD_CLASS "::(\"\"", XS_meta_field_stringify, __FILE__);
        newXS(META_FIELD_CLASS "::(==", XS_meta_field_equal, __FILE__);
        method = newXS(META_FIELD_CLASS "::(!=", XS_meta_field_equal, __FILE__);
        CvXSUBANY(method).any_i32 = 1;
        method = newXS(META_FIELD_CLASS "::()", XS_meta_field_equal, __FILE__);
        sv_setiv(GvSVn(CvGV(method)), 1);
    }
    return gv_stashpvs(META_FIELD_CLASS, 0);
}

static SV *
S_meta_field_wrap(pTHX_ AV *record)
{
    SV *wrapped = newSV(0);
    SV *mirror = sv_2mortal(newRV_noinc(wrapped));
    sv_magicext(wrapped, MUTABLE_SV(record), PERL_MAGIC_ext, &S_meta_field_vtbl, NULL, 0);
    sv_bless(mirror, S_meta_field_class(aTHX));
    SvREADONLY_on(wrapped);
    return mirror;
}

static HV *
S_meta_field_layouts(pTHX_ struct meta_field_capture *capture)
{
    if (!capture->layouts)
        capture->layouts = MUTABLE_HV(newSV_type_mortal(SVt_PVHV));
    return capture->layouts;
}

static AV *
S_meta_field_accessor_names(pTHX_ struct meta_field_capture *capture,
                            HV *owner, PADNAME *field)
{
    if (!capture->accessors)
        capture->accessors = MUTABLE_HV(newSV_type_mortal(SVt_PVHV));
    const char *identity = (const char *)&owner;
    SV **saved = hv_fetch(capture->accessors, identity, sizeof(owner), 0);
    HV *groups;
    if (saved)
        groups = MUTABLE_HV(*saved);
    else {
        groups = MUTABLE_HV(newSV_type_mortal(SVt_PVHV));
        (void)hv_store(capture->accessors, identity, sizeof(owner),
                       SvREFCNT_inc_simple_NN(MUTABLE_SV(groups)), 0);
        HV *layouts = S_meta_field_layouts(aTHX_ capture);
        for (STRLEN i = 0; i < HvENTRY_LIMIT(owner); i++) {
            HE *entry = HvENTRY_FIRST(owner, i);
            if (!entry || HeKLEN(entry) < 0 || HeVAL(entry) == &PL_sv_placeholder)
                continue;
            CV *cv = S_meta_binding_cv(HeVAL(entry));
            PADNAME *declaration = cv ? Perl_class_method_field(aTHX_ cv, layouts) : NULL;
            if (!declaration)
                continue;
            const char *key = (const char *)&declaration;
            SV **group = hv_fetch(groups, key, sizeof(declaration), 0);
            AV *names;
            if (group)
                names = MUTABLE_AV(*group);
            else {
                names = newAV_mortal();
                (void)hv_store(groups, key, sizeof(declaration),
                               SvREFCNT_inc_simple_NN(MUTABLE_SV(names)), 0);
            }
            SV *name = hv_iterkeysv(entry);
            av_push_simple(names, SvREFCNT_inc_simple_NN(name));
        }
    }
    SV **names = hv_fetch(groups, (const char *)&field, sizeof(field), 0);
    return names ? MUTABLE_AV(*names) : NULL;
}

static AV *
S_meta_field_accessor_records(pTHX_ struct meta_field_capture *capture,
                              HV *holder, PADNAME *field)
{
    AV *records = newAV_mortal();
    AV *names = S_meta_field_accessor_names(aTHX_ capture, holder, field);
    if (!names)
        return records;
    if (AvFILLp(names) > 0)
        sortsv(AvARRAY(names), av_count(names), Perl_sv_cmp);
    for (SSize_t i = 0; i <= AvFILLp(names); i++) {
        SV *key = AvARRAY(names)[i];
        SV *entry = S_meta_stash_slot(aTHX_ holder, SvPVX(key), SvCUR(key), SvUTF8(key));
        if (entry) {
            AV *binding = S_meta_method_describe(aTHX_ holder, key, entry);
            av_push_simple(records, SvREFCNT_inc_simple_NN(MUTABLE_SV(binding)));
        }
    }
    return records;
}

static AV *
S_meta_snapshot_field(pTHX_ struct meta_field_capture *capture,
                      HV *view, HV *holder, PADNAME *field, PADOFFSET slot)
{
    const struct padname_fieldinfo *info = PadnameFIELDINFO(field);
    HV *declaring = info->fieldstash;
    HV *origin = info->inherited_field
        ? PadnameFIELDINFO(info->inherited_field)->fieldstash : declaring;
    HV *storage = info->is_inherited ? info->storage_owner
        : HvSTASH_IS_ROLE(holder) ? NULL : holder;

    AV *record = newAV_mortal();
    av_extend(record, FIELD_ACCESSORS);
    av_push_simple(record, SvREFCNT_inc_simple_NN(MUTABLE_SV(view)));
    av_push_simple(record, SvREFCNT_inc_simple_NN(MUTABLE_SV(declaring)));
    av_push_simple(record, SvREFCNT_inc_simple_NN(MUTABLE_SV(origin)));
    av_push_simple(record, storage ? SvREFCNT_inc_simple_NN(MUTABLE_SV(storage)) : &PL_sv_undef);
    av_push_simple(record, S_meta_field_package_name(aTHX_ view));
    av_push_simple(record, S_meta_field_package_name(aTHX_ origin));
    av_push_simple(record, S_meta_field_package_name(aTHX_ storage));
    av_push_simple(record, newSVpvn_flags(PadnamePV(field), PadnameLEN(field),
                                         PadnameUTF8(field) ? SVf_UTF8 : 0));
    av_push_simple(record, info->paramname ? newSVsv_nomg(info->paramname) : newSV(0));
    SV *mode = !info->has_default ? newSV(0) : info->def_if_undef ? newSVpvs("//=")
              : info->def_if_false ? newSVpvs("||=") : newSVpvs("=");
    av_push_simple(record, mode);
    av_push_simple(record, storage && slot != (PADOFFSET)-1 ? newSViv(slot) : newSV(0));
    av_push_simple(record, boolSV(info->is_private));
    av_push_simple(record, boolSV(info->is_inherited));
    av_push_simple(record, SvREFCNT_inc_simple_NN(MUTABLE_SV(holder)));
    av_push_simple(record, S_meta_field_package_name(aTHX_ holder));
    /* Keep descriptions of accessor bindings without their field links. */
    AV *accessors = S_meta_field_accessor_records(aTHX_ capture, holder, field);
    av_push_simple(record, SvREFCNT_inc_simple_NN(MUTABLE_SV(accessors)));
    return record;
}

static AV *
S_meta_snapshot_method_field(pTHX_ struct meta_field_capture *capture, HV *owner, CV *cv)
{
    PADNAME *field = Perl_class_method_field(aTHX_ cv, S_meta_field_layouts(aTHX_ capture));
    if (!field)
        return NULL;
    HV *view = CvSTASH(cv);
    if (HvSTASH_IS_ROLE(view) && HvSTASH_IS_ROLE(owner) && view != owner) {
        struct class_role_iterator iterator = { owner, 0 };
        for (HV *role; (role = S_class_next_nominal_role(&iterator)); ) {
            if (role == view) {
                view = owner;
                break;
            }
        }
    }
    const struct padname_fieldinfo *info = PadnameFIELDINFO(field);
    PADOFFSET slot = info->is_inherited || info->fieldix == (PADOFFSET)-1
        ? info->fieldix : CvXSUBANY(cv).any_ssize;
    return S_meta_snapshot_field(aTHX_ capture, view, view, field, slot);
}

static SSize_t
S_meta_append_holder_fields(pTHX_ struct meta_field_capture *capture, AV *results,
                            HV *view, HV *holder, bool aliases)
{
    const struct xpvhv_aux *aux = HvAUX(holder);
    PADOFFSET base = aux->xhv_class_superclass
        ? HvAUX(aux->xhv_class_superclass)->xhv_class_next_fieldix : 0;
    AV *roles = aux->xhv_class_roles;
    SSize_t count = 0;

    for (SSize_t ri = 0; roles && ri <= AvFILLp(roles); ri++) {
        HV *role = MUTABLE_HV(AvARRAY(roles)[ri]);
        PADNAMELIST *fields = HvAUX(role)->xhv_class_fields;
        PADOFFSET own = 0;
        for (SSize_t i = 0; fields && i <= PadnamelistMAX(fields); i++) {
            PADNAME *field = PadnamelistARRAY(fields)[i];
            if (!field || !PadnameIsFIELD(field))
                continue;
            const struct padname_fieldinfo *info = PadnameFIELDINFO(field);
            if (results) {
                AV *record = S_meta_snapshot_field(aTHX_ capture, view, holder, field,
                                                   base + info->relative_fieldix);
                av_push_simple(results, SvREFCNT_inc_simple_NN(MUTABLE_SV(record)));
            }
            own++;
        }
        base += own;
        count += own;
    }
    PADNAMELIST *fields = aux->xhv_class_fields;
    for (SSize_t i = 0; fields && i <= PadnamelistMAX(fields); i++) {
        PADNAME *field = PadnamelistARRAY(fields)[i];
        if (!field || !PadnameIsFIELD(field))
            continue;
        const struct padname_fieldinfo *info = PadnameFIELDINFO(field);
        if (!aliases && info->is_inherited)
            continue;
        if (results) {
            AV *record = S_meta_snapshot_field(aTHX_ capture, view, holder, field, info->fieldix);
            av_push_simple(results, SvREFCNT_inc_simple_NN(MUTABLE_SV(record)));
        }
        count++;
    }
    return count;
}

static void
S_meta_field_classes(pTHX_ HV *stash, AV *classes, HV *seen)
{
    const char *identity = (const char *)&stash;
    if (hv_exists(seen, identity, sizeof(stash)))
        return;
    (void)hv_store(seen, identity, sizeof(stash), &PL_sv_undef, 0);
    if (HvSTASH_IS_CLASS(stash)) {
        const struct xpvhv_aux *aux = HvAUX(stash);
        HV *parent = aux->xhv_class_superclass
            ? aux->xhv_class_superclass : aux->xhv_class_legacy_parent;
        if (parent)
            S_meta_field_classes(aTHX_ parent, classes, seen);
        av_push_simple(classes, SvREFCNT_inc_simple_NN(MUTABLE_SV(stash)));
        return;
    }
    AV *parents = S_meta_isa_names(aTHX_ stash);
    for (SSize_t i = 0; i <= AvFILLp(parents); i++) {
        HV *parent = S_meta_stash_for_name(aTHX_ AvARRAY(parents)[i]);
        if (parent)
            S_meta_field_classes(aTHX_ parent, classes, seen);
    }
}

XS_INTERNAL(XS_meta_package_fields)
{
    dXSARGS;
    if (items != 1)
        croak_xs_usage(cv, "self");
    HV *view = S_meta_package_invocant(aTHX_ ST(0));
    const bool list = GIMME_V == G_LIST;
    if (!HvSTASH_IS_CLASS_OR_ROLE(view)) {
        if (list)
            XSRETURN_EMPTY;
        XSRETURN_IV(0);
    }

    AV *records = list ? newAV_mortal() : NULL;
    struct meta_field_capture capture = { NULL, NULL };
    SSize_t count = 0;
    if (XSANY.any_i32 && HvSTASH_IS_CLASS(view)) {
        HV *seen = MUTABLE_HV(newSV_type_mortal(SVt_PVHV));
        AV *classes = newAV_mortal();
        S_meta_field_classes(aTHX_ view, classes, seen);
        for (SSize_t i = 0; i <= AvFILLp(classes); i++)
            count += S_meta_append_holder_fields(aTHX_ &capture, records, view,
                                                MUTABLE_HV(AvARRAY(classes)[i]), FALSE);
    }
    else
        count = S_meta_append_holder_fields(aTHX_ &capture, records, view, view, !XSANY.any_i32);
    if (!list)
        XSRETURN_IV(count);

    EXTEND(SP, count);
    for (SSize_t i = 0; i < count; i++) {
        SV *mirror = S_meta_field_wrap(aTHX_ MUTABLE_AV(AvARRAY(records)[i]));
        SPAGAIN;
        ST(i) = mirror;
    }
    XSRETURN(count);
}

static PADNAME *
S_meta_field_named(pTHX_ const PADNAMELIST *fields, SV *name)
{
    for (SSize_t i = 0; fields && i <= PadnamelistMAX(fields); i++) {
        PADNAME *field = PadnamelistARRAY(fields)[i];
        if (field && PadnameIsFIELD(field) && sv_eq(PadnameSV(field), name))
            return field;
    }
    return NULL;
}

XS_INTERNAL(XS_meta_package_field)
{
    dXSARGS;
    if (items != 2)
        croak_xs_usage(cv, "self, name");
    HV *view = S_meta_package_invocant(aTHX_ ST(0));
    SV *name = ST(1);
    SvGETMAGIC(name);
    if (!SvOK(name) || SvROK(name))
        PERL_THROW_ERROR_VALUE_META_FIELD_NAME_INVALID();
    STRLEN len;
    const char *key = SvPV_nomg(name, len);
    if (len < 2 || (*key != '$' && *key != '@' && *key != '%'))
        PERL_THROW_ERROR_VALUE_META_FIELD_NAME_INVALID();
    if (!HvSTASH_IS_CLASS_OR_ROLE(view))
        XSRETURN_UNDEF;

    const struct xpvhv_aux *aux = HvAUX(view);
    PADNAME *field = S_meta_field_named(aTHX_ aux->xhv_class_fields, name);
    PADOFFSET slot;
    if (field)
        slot = PadnameFIELDINFO(field)->fieldix;
    else {
        slot = (PADOFFSET)-1;
        PADOFFSET base = aux->xhv_class_superclass
            ? HvAUX(aux->xhv_class_superclass)->xhv_class_next_fieldix : 0;
        AV *roles = aux->xhv_class_roles;
        for (SSize_t i = 0; roles && i <= AvFILLp(roles); i++) {
            HV *role = MUTABLE_HV(AvARRAY(roles)[i]);
            const struct xpvhv_aux *provider = HvAUX(role);
            field = S_meta_field_named(aTHX_ provider->xhv_class_fields, name);
            if (field) {
                slot = base + PadnameFIELDINFO(field)->relative_fieldix;
                break;
            }
            /* A role's total includes its composed roles, which have
             * their own consecutive entries in this holder's layout. */
            PADNAMELIST *fields = provider->xhv_class_fields;
            for (SSize_t j = 0; fields && j <= PadnamelistMAX(fields); j++)
                if (PadnamelistARRAY(fields)[j] && PadnameIsFIELD(PadnamelistARRAY(fields)[j]))
                    base++;
        }
        if (!field)
            XSRETURN_UNDEF;
    }
    struct meta_field_capture capture = { NULL, NULL };
    AV *record = S_meta_snapshot_field(aTHX_ &capture, view, view, field, slot);
    SV *mirror = S_meta_field_wrap(aTHX_ record);
    SPAGAIN;
    ST(0) = mirror;
    XSRETURN(1);
}

#undef META_FIELD_CLASS

static const HEK *
S_meta_role_name(pTHX_ HV *role, bool live)
{
    const HEK *canonical = HvNAME_HEK(role);
    if (!live)
        return canonical;
    if (canonical
        && S_meta_package_lookup(aTHX_ HEK_KEY(canonical), HEK_LEN(canonical),
                                 HEK_UTF8(canonical)) == role)
        return canonical;
    const HEK *effective = HvENAME_HEK(role);
    return effective
        && S_meta_package_lookup(aTHX_ HEK_KEY(effective), HEK_LEN(effective),
                                 HEK_UTF8(effective)) == role ? effective : NULL;
}

XS_INTERNAL(XS_meta_package_roles)
{
    dXSARGS;
    if (items != 1)
        croak_xs_usage(cv, "self");
    HV *stash = S_meta_package_invocant(aTHX_ ST(0));
    const bool all = cBOOL(XSANY.any_i32);
    AV *direct = HvSTASH_IS_CLASS_OR_ROLE(stash) && !all
        ? HvAUX(stash)->xhv_class_direct_roles : NULL;
    struct class_role_iterator iterator = { stash, 0 };
    HV *seen = MUTABLE_HV(newSV_type_mortal(SVt_PVHV));
    SSize_t count = 0;
    for (SSize_t i = 0; ; i++) {
        HV *role = all ? S_class_next_nominal_role(&iterator)
            : direct && i <= AvFILLp(direct) ? MUTABLE_HV(AvARRAY(direct)[i]) : NULL;
        if (!role)
            break;
        const HEK *name = S_meta_role_name(aTHX_ role, all);
        if (!name || hv_existshek(seen, name))
            continue;
        (void)hv_storehek(seen, name, &PL_sv_undef);
        EXTEND(SP, count + 1);
        ST(count++) = newSVhek_mortal(name);
    }
    XSRETURN(S_meta_names_finish(aTHX_ &ST(0), count));
}

XS_INTERNAL(XS_meta_package_adjust_blocks)
{
    dXSARGS;
    if (items != 1)
        croak_xs_usage(cv, "self");
    HV *stash = S_meta_package_invocant(aTHX_ ST(0));
    AV *blocks = HvSTASH_IS_CLASS_OR_ROLE(stash)
        ? HvAUX(stash)->xhv_class_adjust_blocks : NULL;
    const SSize_t count = blocks ? AvFILLp(blocks) + 1 : 0;
    if (GIMME_V != G_LIST)
        XSRETURN_IV(count);
    EXTEND(SP, count);
    for (SSize_t i = 0; i < count; i++) {
        SV *mirror = S_meta_sub_wrap(aTHX_ AvARRAY(blocks)[i]);
        SPAGAIN;
        ST(i) = mirror;
    }
    XSRETURN(count);
}


static HV *
S_meta_package_class(pTHX)
{
    CV *method = get_cvs(META_PACKAGE_CLASS "::name", 0);
    if (!method || !CvISXSUB(method) || CvXSUB(method) != XS_meta_package_name) {
        newXS(META_PACKAGE_CLASS "::name", XS_meta_package_name, __FILE__);
        newXS(META_PACKAGE_CLASS "::is_current", XS_meta_package_is_current, __FILE__);
        newXS(META_PACKAGE_CLASS "::packages", XS_meta_package_packages, __FILE__);
        newXS(META_PACKAGE_CLASS "::symbols", XS_meta_package_symbols, __FILE__);
        newXS(META_PACKAGE_CLASS "::symbol", XS_meta_package_symbol, __FILE__);
        newXS(META_PACKAGE_CLASS "::overloads", XS_meta_package_overloads, __FILE__);
        newXS(META_PACKAGE_CLASS "::sub", XS_meta_package_sub, __FILE__);
        newXS(META_PACKAGE_CLASS "::subs", XS_meta_package_subs, __FILE__);
        newXS(META_PACKAGE_CLASS "::method", XS_meta_package_method, __FILE__);
        method = newXS(META_PACKAGE_CLASS "::find_method", XS_meta_package_method, __FILE__);
        CvXSUBANY(method).any_i32 = 1;
        newXS(META_PACKAGE_CLASS "::methods", XS_meta_package_methods, __FILE__);
        method = newXS(META_PACKAGE_CLASS "::all_methods", XS_meta_package_methods, __FILE__);
        CvXSUBANY(method).any_i32 = METHODS_EFFECTIVE;
        method = newXS(META_PACKAGE_CLASS "::required_methods", XS_meta_package_methods, __FILE__);
        CvXSUBANY(method).any_i32 = METHODS_REQUIRED;
        newXS(META_PACKAGE_CLASS "::roles", XS_meta_package_roles, __FILE__);
        method = newXS(META_PACKAGE_CLASS "::all_roles", XS_meta_package_roles, __FILE__);
        CvXSUBANY(method).any_i32 = 1;
        newXS(META_PACKAGE_CLASS "::field", XS_meta_package_field, __FILE__);
        newXS(META_PACKAGE_CLASS "::fields", XS_meta_package_fields, __FILE__);
        method = newXS(META_PACKAGE_CLASS "::all_fields", XS_meta_package_fields, __FILE__);
        CvXSUBANY(method).any_i32 = 1;
        newXS(META_PACKAGE_CLASS "::adjust_blocks", XS_meta_package_adjust_blocks, __FILE__);
        static const struct {
            const char *name;
            enum meta_class_query query;
        } class_queries[] = {
            { META_PACKAGE_CLASS "::kind", META_KIND },
            { META_PACKAGE_CLASS "::is_sealed", META_SEALED },
            { META_PACKAGE_CLASS "::superclasses", META_PARENTS },
            { META_PACKAGE_CLASS "::mro", META_MRO },
            { META_PACKAGE_CLASS "::subclasses", META_CHILDREN },
            { META_PACKAGE_CLASS "::all_subclasses", META_DESCENDANTS },
            { META_PACKAGE_CLASS "::class_evidence", META_EVIDENCE },
            { META_PACKAGE_CLASS "::looks_like_class", META_LOOKS_LIKE_CLASS },
        };
        for (size_t i = 0; i < C_ARRAY_LENGTH(class_queries); i++) {
            method = newXS(class_queries[i].name, XS_meta_class_query, __FILE__);
            CvXSUBANY(method).any_i32 = class_queries[i].query;
        }
        newXS(META_PACKAGE_CLASS "::(\"\"", XS_meta_package_stringify, __FILE__);
        newXS(META_PACKAGE_CLASS "::(==", XS_meta_package_equal, __FILE__);
        method = newXS(META_PACKAGE_CLASS "::(!=", XS_meta_package_equal, __FILE__);
        CvXSUBANY(method).any_i32 = 1;
        method = newXS(META_PACKAGE_CLASS "::()", XS_meta_package_equal, __FILE__);
        sv_setiv(GvSVn(CvGV(method)), 1);
    }
    return gv_stashpvs(META_PACKAGE_CLASS, 0);
}

XS_INTERNAL(XS_builtin_meta_package)
{
    dXSARGS;
    if (items != 1)
        croak_xs_usage(cv, "package");
    SV *arg = ST(0);
    SvGETMAGIC(arg);
    HV *stash;
    if (SvROK(arg)) {
        SV *referent = SvRV(arg);
        if (SvOBJECT(referent))
            stash = SvSTASH(referent);
        else if (SvTYPE(referent) == SVt_PVHV)
            stash = HvHasNAME(MUTABLE_HV(referent)) || HvHasENAME(MUTABLE_HV(referent))
                  ? MUTABLE_HV(referent) : NULL;
        else
            PERL_THROW_ERROR_TYPE_META_PACKAGE_ARGUMENT_INVALID();
    }
    else {
        STRLEN len;
        if (!SvOK(arg))
            PERL_THROW_ERROR_TYPE_META_PACKAGE_ARGUMENT_INVALID();
        const char *name = SvPV_nomg(arg, len);
        stash = S_meta_package_lookup(aTHX_ name, len, SvUTF8(arg));
    }
    SPAGAIN;
    if (!stash)
        XSRETURN_UNDEF;

    /* The refcounted magic object pins the stash and is copied by sv_dup. */
    SV *wrapped = newSV(0);
    SV *mirror = sv_2mortal(newRV_noinc(wrapped));
    sv_magicext(wrapped, MUTABLE_SV(stash), PERL_MAGIC_ext,
                &S_meta_package_vtbl, NULL, 0);
    sv_bless(mirror, S_meta_package_class(aTHX));
    SvREADONLY_on(wrapped);
    SPAGAIN;
    ST(0) = mirror;
    XSRETURN(1);
}

#undef META_PACKAGE_CLASS

XS(XS_builtin_is_class_object);
XS(XS_builtin_is_class_object)
{
    dXSARGS;
    if(items != 1)
        croak_xs_usage(cv, "object");
    ST(0) = boolSV(class_storage(ST(0)) != NULL);
    XSRETURN(1);
}

XS(XS_builtin_class_object_to_hash)
{
    dXSARGS;
    if (items != 1)
        croak_xs_usage(cv, "object");
    ST(0) = sv_2mortal(class_object_to_hash(ST(0)));
    XSRETURN(1);
}

XS(XS_builtin_class_object_from_hash)
{
    dXSARGS;
    if (items < 1 || items > 3)
        croak_xs_usage(cv, "hashref, classname = undef, payload = undef");
    ST(0) = sv_2mortal(class_object_restore(ST(0), items > 1 ? ST(1) : NULL,
        items == 3 ? ST(2) : NULL));
    XSRETURN(1);
}

/* These pp_ funcs all need to use dXSTARG */

PP(pp_refaddr)
{
    dXSTARG;
    SV *arg = *PL_stack_sp;

    SvGETMAGIC(arg);

    if(SvROK(arg))
        sv_setuv_mg(TARG, PTR2UV(SvRV(arg)));
    else {
        sv_set_undef(TARG);
        SvSETMAGIC(TARG);
    }

    rpp_replace_1_1_NN(TARG);
    return NORMAL;
}

PP(pp_reftype)
{
    dXSTARG;
    SV *arg = *PL_stack_sp;

    SvGETMAGIC(arg);

    if(SvROK(arg))
        sv_setpv_mg(TARG, sv_reftype(SvRV(arg), FALSE));
    else {
        sv_set_undef(TARG);
        SvSETMAGIC(TARG);
    }

    rpp_replace_1_1_NN(TARG);
    return NORMAL;
}

PP(pp_ceil)
{
    dXSTARG;
    TARGn(Perl_ceil(SvNVx(*PL_stack_sp)), 1);
    rpp_replace_1_1_NN(TARG);
    return NORMAL;
}

PP(pp_floor)
{
    dXSTARG;
    TARGn(Perl_floor(SvNVx(*PL_stack_sp)), 1);
    rpp_replace_1_1_NN(TARG);
    return NORMAL;
}

static OP *ck_builtin_funcN(pTHX_ OP *entersubop, GV *namegv, SV *ckobj)
{
    const struct BuiltinFuncDescriptor *builtin = NUM2PTR(const struct BuiltinFuncDescriptor *, SvUV(ckobj));

    if(builtin->is_experimental)
        warn_experimental_builtin(builtin->name);

    SV *prototype = newSVpvs("@");
    SAVEFREESV(prototype);

    assert(entersubop->op_type == OP_ENTERSUB);

    entersubop = ck_entersub_args_proto(entersubop, namegv, prototype);
    return entersubop;
}

#define NO_BUNDLE SHORTVER(255,255)

static XS(XS_builtin_iter)
{
    dXSARGS;
    SV *adapter;
    if (items < 1 || items > 2)
        croak_xs_usage(cv, "source, stop = omitted");
    if (GIMME_V != G_LIST)
        PERL_THROW_ERROR_ITERATOR_LIST_CONTEXT_NEEDED();

    adapter = iter_create(sv_mortalcopy(ST(0)), items == 2 ? ST(1) : NULL);

    /* Called through a reference, iter has no consumer to pull lazily, so
     * it gives every value now, as the op does for an unflagged list. */
    rpp_popfree_to(PL_stack_base + ax - 1);
    iter_push_list(adapter, FALSE, 0);
}

static OP *ck_builtin_iter(pTHX_ OP *entersubop, GV *namegv, SV *ckobj)
{
    SV *prototype = newSVpvs("$;$");
    PERL_UNUSED_ARG(ckobj);
    SAVEFREESV(prototype);
    warn_experimental_builtin("iter");
    entersubop = ck_entersub_args_proto(entersubop, namegv, prototype);

    /* Become an iterlist op, which a foreach, map or grep directly above
     * can flag to pull from lazily. */
    OP *pushop = cUNOPx(entersubop)->op_first;
    if (!OpHAS_SIBLING(pushop))
        pushop = cUNOPx(pushop)->op_first;

    OP *source = OpSIBLING(pushop);
    if (!source || !OpHAS_SIBLING(source))
        return entersubop;          /* no arguments; already reported */

    OP *stop = OpSIBLING(source);
    if (!OpHAS_SIBLING(stop))
        stop = NULL;                /* that was the CV */
    else if (OpHAS_SIBLING(OpSIBLING(stop)))
        return entersubop;          /* too many; already reported */

    source = op_sibling_splice(NULL, pushop, 1, NULL);
    if (stop)
        stop = op_sibling_splice(NULL, pushop, 1, NULL);

    const U8 wantflags = entersubop->op_flags & OPf_WANT;
    op_free(entersubop);

    return op_convert_list(OP_ITERLIST, wantflags,
                           op_append_elem(OP_LIST, source, stop));
}

static void
S_run_task(pTHX_ U8 context)
{
    SV * const task = sv_mortalcopy(*PL_stack_sp);
    async_load();
    /* The driver can throw. Use an owned stack entry so unwinding does not
     * leave a legacy XS stack segment in the caller's execution context. */
    rpp_replace_1_1_NN(task);
    ENTER;
    PUSHMARK(PL_stack_sp - 1);
    call_pv("XPerl::Task::_run", context);
    LEAVE;
}

static XS(XS_builtin_run)
{
    dXSARGS;
    if (items != 1)
        croak_xs_usage(cv, "task");
    S_run_task(aTHX_ GIMME_V);
}

PP(pp_async_run)
{
    S_run_task(aTHX_ GIMME_V);
    return NORMAL;
}

static XS(XS_builtin_collect)
{
    dXSARGS;
    PERL_UNUSED_VAR(items);
    async_load();
    PUSHMARK(PL_stack_base + ax - 1);
    call_pv("XPerl::Task::_collect", G_SCALAR);
    return;
}

static OP *ck_builtin_collect(pTHX_ OP *entersubop, GV *namegv, SV *ckobj)
{
    OP *mark = cUNOPx(entersubop)->op_first;
    if (!OpHAS_SIBLING(mark))
        mark = cUNOPx(mark)->op_first;
    OP * const first = OpSIBLING(mark);
    /* Preserve the leading aggregate shorthand. All other expressions
     * supply a list of tasks, including the first expression. */
    const bool aggregate = first->op_type == OP_PADAV || first->op_type == OP_RV2AV
                        || first->op_type == OP_PADHV || first->op_type == OP_RV2HV;
    SV *prototype = aggregate ? newSVpvs(";+@") : newSVpvs("@");
    PERL_UNUSED_ARG(ckobj);
    SAVEFREESV(prototype);
    warn_experimental_builtin("collect");
    return ck_entersub_args_proto(entersubop, namegv, prototype);
}

/* A direct use of cede compiles to its own op. This is reached when cede
 * is called through a code reference. If the call was made by an op which
 * the loop owning a task is running, pp_entersub or pp_goto, that loop
 * can still suspend the task: it looks for a pending suspension once the
 * op has returned, and this XSUB's frame has gone by then. A caller which
 * runs a loop of its own, such as sort or call_sv(), has a native frame
 * beneath this one, and async_owner() answers NULL. */
static XS(XS_builtin_cede)
{
    dXSARGS;
    PERL_GENERATOR *owner;

    if (items)
        croak_xs_usage(cv, "");

    owner = async_owner();
    (void)async_cede(owner);

    /* The call returns the empty list itself, so the resume must not push
     * a value for the suspended expression as it does for the op. */
    owner->yield_context = G_VOID;
    XSRETURN_EMPTY;
}

static OP *ck_builtin_cede(pTHX_ OP *entersubop, GV *namegv, SV *ckobj)
{
    SV *prototype = newSVpvs("");
    PERL_UNUSED_ARG(ckobj);
    SAVEFREESV(prototype);
    warn_experimental_builtin("cede");
    entersubop = ck_entersub_args_proto(entersubop, namegv, prototype);
    op_free(entersubop);
    return newOP(OP_CEDE, 0);
}

static const struct BuiltinFuncDescriptor builtins[] = {
    { "cede", NO_BUNDLE, true, &XS_builtin_cede, &ck_builtin_cede, OP_CEDE },
    { "collect", NO_BUNDLE, true, &XS_builtin_collect, &ck_builtin_collect, 0 },
    { "run", NO_BUNDLE, true, &XS_builtin_run, &ck_builtin_func1, OP_ASYNC_RUN },
    { "iter", NO_BUNDLE, true, &XS_builtin_iter, &ck_builtin_iter, 0 },
    /* constants */
    { "true",  SHORTVER(5,39), false, &XS_builtin_true,   &ck_builtin_const, BUILTIN_CONST_TRUE  },
    { "false", SHORTVER(5,39), false, &XS_builtin_false,  &ck_builtin_const, BUILTIN_CONST_FALSE },
    { "inf",        NO_BUNDLE, true,  &XS_builtin_inf,    &ck_builtin_const, BUILTIN_CONST_INF   },
    { "nan",        NO_BUNDLE, true,  &XS_builtin_nan,    &ck_builtin_const, BUILTIN_CONST_NAN   },
    { "rand_bytes", NO_BUNDLE, true,  &XS_builtin_rand_bytes, &ck_builtin_func1, 0 },
    { "siphash", NO_BUNDLE, true, &XS_builtin_siphash, &ck_builtin_funcN, 0 },
    { "siphash_1_3", NO_BUNDLE, true, &XS_builtin_siphash, &ck_builtin_funcN, 1 },
    { "siphash_2_4", NO_BUNDLE, true, &XS_builtin_siphash, &ck_builtin_funcN, 2 },
    { "jumphash_integer", NO_BUNDLE, true, &XS_builtin_jumphash_integer, &ck_builtin_funcN, 0 },
    { "jumphash_string", NO_BUNDLE, true, &XS_builtin_jumphash_string, &ck_builtin_funcN, 0 },
    { "get_diagnostic_data", NO_BUNDLE, true, &Perl_builtin_get_diagnostic_data, &ck_builtin_func1, 0 },

    /* unary functions */
    { "is_bool",         NO_BUNDLE, true,  &XS_builtin_func1_scalar, &ck_builtin_func1, OP_IS_BOOL    },
    { "weaken",     SHORTVER(5,39), false, &XS_builtin_func1_void,   &ck_builtin_func1, OP_WEAKEN     },
    { "unweaken",   SHORTVER(5,39), false, &XS_builtin_func1_void,   &ck_builtin_func1, OP_UNWEAKEN   },
    { "is_weak",    SHORTVER(5,39), false, &XS_builtin_func1_scalar, &ck_builtin_func1, OP_IS_WEAK    },
    { "blessed",    SHORTVER(5,39), false, &XS_builtin_func1_scalar, &ck_builtin_func1, OP_BLESSED    },
    { "refaddr",    SHORTVER(5,39), false, &XS_builtin_func1_scalar, &ck_builtin_func1, OP_REFADDR    },
    { "reftype",    SHORTVER(5,39), false, &XS_builtin_func1_scalar, &ck_builtin_func1, OP_REFTYPE    },
    { "ceil",       SHORTVER(5,39), false, &XS_builtin_func1_scalar, &ck_builtin_func1, OP_CEIL       },
    { "floor",      SHORTVER(5,39), false, &XS_builtin_func1_scalar, &ck_builtin_func1, OP_FLOOR      },
    { "is_tainted", SHORTVER(5,39), false, &XS_builtin_func1_scalar, &ck_builtin_func1, OP_IS_TAINTED },
    { "trim",       SHORTVER(5,39), false, &XS_builtin_trim,         &ck_builtin_func1, 0             },
    { "stringify",       NO_BUNDLE, true,  &XS_builtin_func1_scalar, &ck_builtin_func1, OP_STRINGIFY  },

    { "created_as_string", NO_BUNDLE, true, &XS_builtin_created_as_string, &ck_builtin_func1, 0 },
    { "created_as_number", NO_BUNDLE, true, &XS_builtin_created_as_number, &ck_builtin_func1, 0 },

    { "cardinal_plural_form", NO_BUNDLE, true, &Perl_builtin_plural_form, &ck_builtin_funcN, 0 },
    { "ordinal_plural_form",  NO_BUNDLE, true, &Perl_builtin_plural_form, &ck_builtin_funcN, 1 },

    { "load_module", NO_BUNDLE, true, &XS_builtin_load_module, &ck_builtin_func1, 0 },

    { "meta_package", NO_BUNDLE, true, &XS_builtin_meta_package, NULL, 0 },
    { "meta_sub", NO_BUNDLE, true, &XS_builtin_meta_sub, NULL, 0 },
    { "package_does", NO_BUNDLE, true, &XS_builtin_package_does, NULL, 0 },
    { "is_class_object", NO_BUNDLE, true, &XS_builtin_is_class_object, NULL, 0 },
    { "class_object_to_hash", NO_BUNDLE, true, &XS_builtin_class_object_to_hash, NULL, 0 },
    { "class_object_from_hash", NO_BUNDLE, true, &XS_builtin_class_object_from_hash, NULL, 0 },
    /* list functions */
    { "indexed",          SHORTVER(5,39), false, &Perl_XS_builtin_indexed,     &ck_builtin_funcN, 0 },
    { "export_lexically",      NO_BUNDLE, true,  &XS_builtin_export_lexically, NULL,              0 },

    { NULL, 0, false, NULL, NULL, 0 }
};

static bool S_parse_version(const char *vstr, const char *vend, UV *vmajor, UV *vminor)
{
    /* Parse a string like "5.35" to yield 5 and 35. Ignores an optional
     * trailing third component e.g. "5.35.7". Returns false on parse errors.
     */

    const char *end = vend;
    if (!grok_atoUV(vstr, vmajor, &end))
        return FALSE;

    vstr = end;
    if (*vstr++ != '.')
        return FALSE;

    end = vend;
    if (!grok_atoUV(vstr, vminor, &end))
        return FALSE;

    if(*vminor > 255)
        return FALSE;

    vstr = end;

    if(vstr[0] == '.') {
        vstr++;

        UV _dummy;
        if(!grok_atoUV(vstr, &_dummy, &end))
            return FALSE;
        if(_dummy > 255)
            return FALSE;

        vstr = end;
    }

    if(vstr != vend)
        return FALSE;

    return TRUE;
}

#define import_sym(sym)  S_import_sym(aTHX_ sym)
static bool S_cv_is_builtin(pTHX_ CV *cv);
static void S_import_sym(pTHX_ SV *sym)
{
    SV *ampname = sv_2mortal(newSVpvf("&%" SVf, SVfARG(sym)));
    SV *fqname = sv_2mortal(newSVpvf("builtin::%" SVf, SVfARG(sym)));

    CV *cv = get_cv(SvPV_nolen(fqname), SvUTF8(fqname) ? SVf_UTF8 : 0);
    if(!cv)
        PERL_THROW_ERROR_LEXICAL_IMPORT_UNKNOWN_BUILTIN(sym);

    /* A version declaration can import a builtin bundle before -E's
     * implicit builtin ':all'.  Re-importing the same lexical function is
     * harmless and must not produce a duplicate-declaration warning. */
    {
        PADOFFSET off = pad_findmy_sv(ampname, 0);
        if (off != NOT_IN_PAD
            && SvTYPE(PL_curpad[off]) == SVt_PVCV
            && S_cv_is_builtin(aTHX_ (CV *)PL_curpad[off]))
            return;
    }

    export_lexical(ampname, (SV *)cv);
}

#define cv_is_builtin(cv)  S_cv_is_builtin(aTHX_ cv)
static bool S_cv_is_builtin(pTHX_ CV *cv)
{
    char *file = CvFILE(cv);
    return file && strEQ(file, __FILE__);
}

void
Perl_import_builtin_bundle(pTHX_ U16 ver)
{
    PERL_ARGS_ASSERT_IMPORT_BUILTIN_BUNDLE;

    SV *ampname = sv_newmortal();

    for(int i = 0; builtins[i].name; i++) {
        sv_setpvf(ampname, "&%s", builtins[i].name);

        bool want = (builtins[i].since_ver <= ver);

        bool got = false;
        PADOFFSET off = pad_findmy_sv(ampname, 0);
        CV *cv;
        if(off != NOT_IN_PAD &&
                SvTYPE((cv = (CV *)PL_curpad[off])) == SVt_PVCV &&
                cv_is_builtin(cv))
            got = true;

        if(!got && want) {
            import_sym(newSVpvn_flags(builtins[i].name, strlen(builtins[i].name), SVs_TEMP));
        }
    }
}

XS(XS_builtin_import);
XS(XS_builtin_import)
{
    dXSARGS;

    if(!PL_compcv)
        PERL_THROW_ERROR_LEXICAL_IMPORT_OUTSIDE_COMPILATION();

    prepare_export_lexical();

    for(int i = 1; i < items; i++) {
        SV *sym = ST(i);
        STRLEN symlen;
        const char *sympv = SvPV(sym, symlen);
        if(strEQ(sympv, "import"))
            PERL_THROW_ERROR_LEXICAL_IMPORT_UNKNOWN_BUILTIN(sym);

        if(sympv[0] == ':') {
            if (strEQ(sympv, ":all")) {
                for (int j = 0; builtins[j].name; j++)
                    import_sym(newSVpvn_flags(builtins[j].name,
                                               strlen(builtins[j].name),
                                               SVs_TEMP));
                continue;
            }
            UV vmajor, vminor;
            if(!S_parse_version(sympv + 1, sympv + symlen, &vmajor, &vminor))
                PERL_THROW_ERROR_LEXICAL_IMPORT_INVALID_VERSION_BUNDLE(sym);

            U16 want_ver = SHORTVER(vmajor, vminor);

            if(want_ver < SHORTVER(5,39) ||
                    /* round up devel version to next major release; e.g. 5.39 => 5.40 */
                    want_ver > SHORTVER(PERL_REVISION, PERL_VERSION + (PERL_VERSION % 2)))
                PERL_THROW_ERROR_LEXICAL_IMPORT_UNSUPPORTED_VERSION_BUNDLE(sympv, PERL_VERSION_STRING);

            import_builtin_bundle(want_ver);

            continue;
        }

        import_sym(sym);
    }

    finish_export_lexical();
}

void
Perl_boot_core_builtin(pTHX)
{
    PERL_ARGS_ASSERT_BOOT_CORE_BUILTIN;

    I32 i;
    for(i = 0; builtins[i].name; i++) {
        const struct BuiltinFuncDescriptor *builtin = &builtins[i];

        const char *proto = NULL;
        if(builtin->checker == &ck_builtin_const || builtin->checker == &ck_builtin_cede)
            proto = "";
        else if(builtin->checker == &ck_builtin_func1)
            proto = "$";
        else if(builtin->checker == &ck_builtin_funcN)
            proto = "@";
        else if(builtin->checker == &ck_builtin_iter)
            proto = "$;$";
        else if(builtin->checker == &ck_builtin_collect)
            proto = "@";

        SV *name = newSVpvs_flags("builtin::", SVs_TEMP);
        sv_catpv(name, builtin->name);
        CV *cv = newXS_flags(SvPV_nolen(name), builtin->xsub, __FILE__, proto, 0);
        XSANY.any_i32 = builtin->ckval;

        if (   builtin->xsub == &XS_builtin_func1_void
            || builtin->xsub == &XS_builtin_func1_scalar
            || builtin->xsub == &XS_builtin_run
            || builtin->xsub == &XS_builtin_cede
            || builtin->xsub == &XS_builtin_iter
            || builtin->xsub == &XS_builtin_collect)
        {
            /* These functions use reference-counted stack operations. */
                CvXS_RCSTACK_on(cv);
        }

        if(builtin->checker) {
            cv_set_call_checker_flags(cv, builtin->checker, newSVuv(PTR2UV(builtin)), 0);
        }
    }

    newXS_flags("builtin::import", &XS_builtin_import, __FILE__, NULL, 0);
}

/*
 * ex: set ts=8 sts=4 sw=4 et:
 */
