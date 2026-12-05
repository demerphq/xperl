#define PERL_NO_GET_CONTEXT
#include "EXTERN.h"
#include "perl.h"
#include "XSUB.h"
#define U8 U8

#define OUR_DEFAULT_FB	"Encode::PERLQQ"
#define OUR_STOP_AT_PARTIAL "Encode::STOP_AT_PARTIAL"
#define OUR_LEAVE_SRC "Encode::LEAVE_SRC"
#define OUR_FORCE_MODIFY "Encode::ONLY_PRAGMA_WARNINGS"
#define OUR_NBIO_CODEC "PerlIO::encoding::NbioUTF8"
#define OUR_NBIO_ENCODE "PerlIO::encoding::nbio_encode"
#define OUR_NBIO_DECODE "PerlIO::encoding::nbio_decode"
#define OUR_NBIO_XS_ENCODE "PerlIO::encoding::nbio_xs_encode"
#define OUR_NBIO_XS_DECODE "PerlIO::encoding::nbio_xs_decode"
#define OUR_NBIO_UNICODE_ENCODE "PerlIO::encoding::nbio_unicode_encode"
#define OUR_NBIO_UNICODE_DECODE "PerlIO::encoding::nbio_unicode_decode"

/* This will be set during BOOT */
static unsigned int encode_stop_at_partial = 0;
static unsigned int encode_leave_src = 0;
static unsigned int encode_force_modify = 0;

#if defined(USE_PERLIO)

/* Define an encoding "layer" in the perliol.h sense.

   The layer defined here "inherits" in an object-oriented sense from
   the "perlio" layer with its PerlIOBuf_* "methods".  The
   implementation is particularly efficient as until Encode settles
   down there is no point in tryint to tune it.

   The layer works by overloading the "fill" and "flush" methods.

   "fill" calls "SUPER::fill" in perl terms, then calls the encode OO
   perl API to convert the encoded data to UTF-8 form, then copies it
   back to the buffer. The "base class's" read methods then see the
   UTF-8 data.

   "flush" transforms the UTF-8 data deposited by the "base class's
   write method in the buffer back into the encoded form using the
   encode OO perl API, then copies data back into the buffer and calls
   "SUPER::flush.

   Note that "flush" is _also_ called for read mode - we still do the
   (back)-translate so that the base class's "flush" sees the
   correct number of encoded chars for positioning the seek
   pointer. (This double translation is the worst performance issue -
   particularly with all-perl encode engine.)

*/

#include "perliol.h"

static bool
S_encoding_would_block(int error)
{
#ifdef EWOULDBLOCK
    return error == EAGAIN || error == EWOULDBLOCK;
#else
    return error == EAGAIN;
#endif
}

typedef struct {
    PerlIOBuf base;		/* PerlIOBuf stuff */
    SV *bufsv;			/* buffer seen by layers above */
    SV *dataSV;			/* data we have read from layer below */
    SV *enc;			/* the encoding object */
    SV *chk;                    /* CHECK in Encode methods */
    SV *output;                 /* encoded bytes not accepted downstream */
    STRLEN output_offset;
    int draining;
    int flags;			/* Flags currently just needs lines */
    int inEncodeCall;		/* trap recursive encode calls */
} PerlIOEncode;

#define NEEDS_LINES	1

static void
XS_PerlIOEncode_nbio_renewed(pTHX_ CV *cv)
{
    dXSARGS;
    PERL_UNUSED_ARG(cv);
    PERL_UNUSED_VAR(items);
    XSRETURN_IV(0);
}

/* Whether the codec object is one of Encode's table-driven codecs. Their
 * encode and decode are native, take no Perl callbacks for an integer
 * check, keep no state between calls, and leave an incomplete trailing
 * sequence in the source, so they work on whatever part of the input a
 * nonblocking read delivers. */
static bool
PerlIOEncode_is_table_codec(pTHX_ SV *enc)
{
    return SvROK(enc) && SvOBJECT(SvRV(enc))
        && SvSTASH(SvRV(enc)) == gv_stashpvs("Encode::XS", 0)
        && SvTYPE(SvRV(enc)) < SVt_PVAV && !SvMAGICAL(SvRV(enc))
        && SvIOK(SvRV(enc));
}

/* Whether the codec object is one of Encode's UTF-16 and UTF-32 codecs.
 * They are native and stop at an incomplete code unit. A codec that reads
 * its byte order from a BOM keeps it in the object PerlIO renewed for
 * this layer, so the state survives between partial reads. */
static bool
PerlIOEncode_is_unicode_codec(pTHX_ SV *enc)
{
    static const char *const keys[] = { "Name", "endian", "size", "ucs2", "renewed" };
    HV *hash;
    size_t i;
    if (!SvROK(enc) || !SvOBJECT(SvRV(enc))
        || SvSTASH(SvRV(enc)) != gv_stashpvs("Encode::Unicode", 0)
        || SvTYPE(SvRV(enc)) != SVt_PVHV || SvMAGICAL(SvRV(enc)))
        return FALSE;
    hash = (HV *)SvRV(enc);
    for (i = 0; i < C_ARRAY_LENGTH(keys); i++) {
        SV **field = hv_fetch(hash, keys[i], (I32)strlen(keys[i]), 0);
        if (field && (SvROK(*field) || SvMAGICAL(*field)))
            return FALSE;
    }
    return TRUE;
}

/* Whether the class's encode and decode methods are still the native
 * subs saved at load time, so no Perl code replaced them. */
static bool
PerlIOEncode_methods_native(pTHX_ HV *stash, const char *encode_name,
                            const char *decode_name)
{
    GV *method = gv_fetchmethod_autoload(stash, "encode", FALSE);
    CV *encode = method ? GvCV(method) : NULL;
    SV *original_encode = get_sv(encode_name, 0);
    SV *original_decode = get_sv(decode_name, 0);
    CV *decode;
    method = gv_fetchmethod_autoload(stash, "decode", FALSE);
    decode = method ? GvCV(method) : NULL;
    return encode && decode && CvISXSUB(encode) && CvISXSUB(decode)
        && original_encode && original_decode
        && SvROK(original_encode) && SvROK(original_decode)
        && SvTYPE(SvRV(original_encode)) == SVt_PVCV
        && SvTYPE(SvRV(original_decode)) == SVt_PVCV
        && CvISXSUB((CV *)SvRV(original_encode))
        && CvISXSUB((CV *)SvRV(original_decode))
        && CvXSUB(encode) == CvXSUB((CV *)SvRV(original_encode))
        && CvXSUB(decode) == CvXSUB((CV *)SvRV(original_decode));
}

/* Saves a codec's native encode and decode subs at load time, read-only,
 * so later checks can tell whether Perl code has replaced them. */
static void
PerlIOEncode_save_native(pTHX_ const char *encode_name, const char *decode_name,
                         const char *saved_encode, const char *saved_decode)
{
    CV *encode = get_cv(encode_name, 0);
    CV *decode = get_cv(decode_name, 0);
    if (encode && decode && CvISXSUB(encode) && CvISXSUB(decode)) {
        SV *original_encode = get_sv(saved_encode, GV_ADD | GV_ADDMULTI);
        SV *original_decode = get_sv(saved_decode, GV_ADD | GV_ADDMULTI);
        if (!SvOK(original_encode)) {
            sv_setsv(original_encode, sv_2mortal(newRV_inc((SV *)encode)));
            SvREADONLY_on(original_encode);
        }
        if (!SvOK(original_decode)) {
            sv_setsv(original_decode, sv_2mortal(newRV_inc((SV *)decode)));
            SvREADONLY_on(original_decode);
        }
    }
}

static U32
PerlIOEncode_nbio(pTHX_ PerlIO *f)
{
    PerlIOEncode *e = PerlIOSelf(f, PerlIOEncode);
    HV *stash;
    CV *decode;
    SV **field;
    U32 capabilities = 0;

    if (!e->enc || !SvROK(e->enc) || !SvOBJECT(SvRV(e->enc))
        || (e->flags & NEEDS_LINES)
        || (PerlIOBase(f)->flags & (PERLIO_F_TTY | PERLIO_F_LINEBUF)))
        return 0;
    stash = SvSTASH(SvRV(e->enc));
    if (PerlIOEncode_is_table_codec(aTHX_ e->enc)) {
        if (!PerlIOEncode_methods_native(aTHX_ stash, OUR_NBIO_XS_ENCODE,
                                         OUR_NBIO_XS_DECODE))
            return 0;
        goto qualified;
    }
    if (PerlIOEncode_is_unicode_codec(aTHX_ e->enc)) {
        if (!PerlIOEncode_methods_native(aTHX_ stash, OUR_NBIO_UNICODE_ENCODE,
                                         OUR_NBIO_UNICODE_DECODE))
            return 0;
        goto qualified;
    }
    if (stash != gv_stashpvs("Encode::utf8", 0)
        || SvTYPE(SvRV(e->enc)) != SVt_PVHV || SvMAGICAL(SvRV(e->enc)))
        return 0;
    decode = get_cv(OUR_NBIO_CODEC "::renewed", 0);
    if (!decode || !CvISXSUB(decode)
        || CvXSUB(decode) != XS_PerlIOEncode_nbio_renewed)
        return 0;
    field = hv_fetchs((HV *)SvRV(e->enc), "renewed", 0);
    if (field && (SvROK(*field) || SvMAGICAL(*field)))
        return 0;
    field = hv_fetchs((HV *)SvRV(e->enc), "strict_utf8", 0);
    if (field && (SvROK(*field) || SvMAGICAL(*field)))
        return 0;
    if (!PerlIOEncode_methods_native(aTHX_ stash, OUR_NBIO_ENCODE, OUR_NBIO_DECODE))
        return 0;
  qualified:
    if (PerlIOBase(f)->flags & PERLIO_F_CANREAD)
        capabilities |= PERLIO_NBIO_READ;
    if (PerlIOBase(f)->flags & PERLIO_F_CANWRITE)
        capabilities |= PERLIO_NBIO_WRITE | PERLIO_NBIO_FINISH;
    capabilities |= PERLIO_NBIO_POSITION;
    if (((PerlIOBase(f)->flags & PERLIO_F_RDBUF) && e->base.ptr < e->base.end)
        || (e->dataSV && SvCUR(e->dataSV)))
        capabilities &= ~(PERLIO_NBIO_WRITE | PERLIO_NBIO_FINISH);
    return capabilities;
}

static SV *
PerlIOEncode_final_check(pTHX_ const PerlIOEncode *e)
{
    UV check = SvUV(e->chk) & ~encode_stop_at_partial;
    /* A zero CHECK leaves the source unchanged. Keep modification enabled
     * without changing its replacement policy.
     */
    return sv_2mortal(newSVuv(check ? check : encode_force_modify));
}

/* An empty hook structure just for the purpose of marking an SV */
static const struct MagicFunctions magicfuncs_perlencoding = {
    .ver   = 2,
    .shape = MGv2s_BASE,
    .debug_name = "PerlIO::encoding/tag",
};

static SV *
PerlIOEncode_getarg(pTHX_ PerlIO * f, CLONE_PARAMS * param, int flags)
{
    PerlIOEncode *e = PerlIOSelf(f, PerlIOEncode);
    SV *sv;
    PERL_UNUSED_ARG(flags);
    /* During cloning, return an undef token object so that _pushed() knows
     * that it should not call methods and wait for _dup() to actually dup the
     * encoding object. */
    if (param) {
        sv = newSV(0);
        sv_magicv2_add(sv, &magicfuncs_perlencoding, 0, NULL);
        return sv;
    }
    sv = &PL_sv_undef;
    if (e->enc) {
	dSP;
	/* Not 100% sure stack swap is right thing to do during dup ... */
	PUSHSTACKi(PERLSI_MAGIC);
	ENTER;
	SAVETMPS;
	PUSHMARK(sp);
	XPUSHs(e->enc);
	PUTBACK;
	if (call_method("name", G_SCALAR) == 1) {
	    SPAGAIN;
	    sv = newSVsv(POPs);
	    PUTBACK;
	}
	FREETMPS;
	LEAVE;
	POPSTACK;
    }
    return sv;
}

static IV
PerlIOEncode_pushed(pTHX_ PerlIO * f, const char *mode, SV * arg, PerlIO_funcs *tab)
{
    PerlIOEncode *e = PerlIOSelf(f, PerlIOEncode);
    dSP;
    IV  code = PerlIOBuf_pushed(aTHX_ f, mode, Nullsv,tab);
    SV *result = Nullsv;

    if (SvTYPE(arg) >= SVt_PVMG
		&& (bool)sv_magicv2_find_by_funcs(arg, &magicfuncs_perlencoding)) {
	e->enc = NULL;
	e->chk = NULL;
	e->inEncodeCall = 0;
	return code;
    }

    PUSHSTACKi(PERLSI_MAGIC);
    ENTER;
    SAVETMPS;

    PUSHMARK(sp);
    XPUSHs(arg);
    PUTBACK;
    if (call_pv("Encode::find_encoding", G_SCALAR) != 1) {
	/* should never happen */
	Perl_die(aTHX_ "Encode::find_encoding did not return a value");
	return -1;
    }
    SPAGAIN;
    result = POPs;
    PUTBACK;

    if (!SvROK(result) || !SvOBJECT(SvRV(result))) {
	e->enc = Nullsv;
        if (ckWARN_d(WARN_IO))
            Perl_warner(aTHX_ packWARN(WARN_IO), "Cannot find encoding \"%" SVf "\"",
                    arg);
	errno = EINVAL;
	code = -1;
    }
    else {

       /* $enc->renew */
	PUSHMARK(sp);
	XPUSHs(result);
	PUTBACK;
	if (call_method("renew",G_SCALAR|G_EVAL) != 1 || SvTRUE(ERRSV)) {
            if (ckWARN_d(WARN_IO))
                Perl_warner(aTHX_ packWARN(WARN_IO), "\"%" SVf "\" does not support renew method",
                        arg);
	}
	else {
	    SPAGAIN;
	    result = POPs;
	    PUTBACK;
	}
	e->enc = newSVsv(result);
	PUSHMARK(sp);
	XPUSHs(e->enc);
	PUTBACK;
	if (call_method("needs_lines",G_SCALAR|G_EVAL) != 1 || SvTRUE(ERRSV)) {
            if (ckWARN_d(WARN_IO))
                Perl_warner(aTHX_ packWARN(WARN_IO), "\"%" SVf "\" does not support needs_lines",
			arg);
	}
	else {
	    SPAGAIN;
	    result = POPs;
	    PUTBACK;
	    if (SvTRUE(result)) {
		e->flags |= NEEDS_LINES;
	    }
	}
	PerlIOBase(f)->flags |= PERLIO_F_UTF8;
    }

    e->chk = newSVsv(get_sv("PerlIO::encoding::fallback", 0));
    if (SvROK(e->chk))
        Perl_croak(aTHX_ "PerlIO::encoding::fallback must be an integer");
    SvUV_set(e->chk, ((SvUV(e->chk) & ~encode_leave_src) | encode_stop_at_partial));
    e->inEncodeCall = 0;

    FREETMPS;
    LEAVE;
    POPSTACK;
    return code;
}

static IV
PerlIOEncode_popped(pTHX_ PerlIO * f)
{
    PerlIOEncode *e = PerlIOSelf(f, PerlIOEncode);
    if (e->enc) {
	SvREFCNT_dec(e->enc);
	e->enc = Nullsv;
    }
    if (e->bufsv) {
	SvREFCNT_dec(e->bufsv);
	e->bufsv = Nullsv;
    }
    if (e->dataSV) {
	SvREFCNT_dec(e->dataSV);
	e->dataSV = Nullsv;
    }
    if (e->chk) {
	SvREFCNT_dec(e->chk);
	e->chk = Nullsv;
    }
    SvREFCNT_dec(e->output);
    e->output = NULL;
    return 0;
}

static STDCHAR *
PerlIOEncode_get_base(pTHX_ PerlIO * f)
{
    PerlIOEncode *e = PerlIOSelf(f, PerlIOEncode);
    if (!e->base.bufsiz)
	e->base.bufsiz = 1024;
    if (!e->bufsv) {
	e->bufsv = newSV(e->base.bufsiz);
	SvPVCLEAR(e->bufsv);
    }
    e->base.buf = (STDCHAR *) SvPVX(e->bufsv);
    if (!e->base.ptr)
	e->base.ptr = e->base.buf;
    if (!e->base.end)
	e->base.end = e->base.buf;
    if (e->base.ptr < e->base.buf
	|| e->base.ptr > e->base.buf + SvLEN(e->bufsv)) {
	Perl_warn(aTHX_ " ptr %p(%p)%p", e->base.buf, e->base.ptr,
		  e->base.buf + SvLEN(e->bufsv));
	abort();
    }
    if (SvLEN(e->bufsv) < e->base.bufsiz) {
	SSize_t poff = e->base.ptr - e->base.buf;
	SSize_t eoff = e->base.end - e->base.buf;
	e->base.buf = (STDCHAR *) SvGROW(e->bufsv, e->base.bufsiz);
	e->base.ptr = e->base.buf + poff;
	e->base.end = e->base.buf + eoff;
    }
    if (e->base.ptr < e->base.buf
	|| e->base.ptr > e->base.buf + SvLEN(e->bufsv)) {
	Perl_warn(aTHX_ " ptr %p(%p)%p", e->base.buf, e->base.ptr,
		  e->base.buf + SvLEN(e->bufsv));
	abort();
    }
    return e->base.buf;
}

static IV
PerlIOEncode_fill(pTHX_ PerlIO * f)
{
    PerlIOEncode *e = PerlIOSelf(f, PerlIOEncode);
    dSP;
    IV code = 0;
    PerlIO *n;
    SSize_t avail;
    bool final = FALSE;

    if (PerlIO_flush(f) != 0)
	return -1;
    n  = PerlIONext(f);
    if (!PerlIO_fast_gets(n)) {
	/* Things get too messy if we don't have a buffer layer
	   push a :perlio to do the job */
	char mode[8];
	n  = PerlIO_push(aTHX_ n, &PerlIO_perlio, PerlIO_modestr(f,mode), Nullsv);
	if (!n) {
	    Perl_die(aTHX_ "panic: cannot push :perlio for %p",f);
	}
    }
    PUSHSTACKi(PERLSI_MAGIC);
    ENTER;
    SAVETMPS;
  retry:
    avail = PerlIO_get_cnt(n);
    if (avail <= 0) {
	avail = PerlIO_fill(n);
	if (avail == 0) {
	    avail = PerlIO_get_cnt(n);
	}
	else {
	    if (!PerlIO_error(n) && PerlIO_eof(n))
		avail = 0;
	}
    }
    if (avail < 0 && S_encoding_would_block(errno) && !PerlIO_error(n)) {
        code = -1;
        goto done;
    }
    final = avail == 0 && e->dataSV && SvCUR(e->dataSV);
    if (avail > 0 || (e->flags & NEEDS_LINES) || final) {
	STDCHAR *ptr = PerlIO_get_ptr(n);
	SSize_t use  = (avail >= 0) ? avail : 0;
	SV *uni;
	SV *decoder = e->enc;
        CV *decode_method = NULL;
	char *s = NULL;
	STRLEN len = 0;
	e->base.ptr = e->base.end = (STDCHAR *) NULL;
	(void) PerlIOEncode_get_base(aTHX_ f);
	if (!e->dataSV)
	    e->dataSV = newSVpvs("");
	else if (SvTYPE(e->dataSV) < SVt_PV) {
	    sv_upgrade(e->dataSV,SVt_PV);
	}
	if (e->flags & NEEDS_LINES) {
	    /* Encoding needs whole lines (e.g. iso-2022-*)
	       search back from end of available data for
	       and line marker
	     */
	    STDCHAR *nl = ptr+use-1;
	    while (nl >= ptr) {
		if (*nl == '\n') {
		    break;
		}
		nl--;
	    }
	    if (nl >= ptr && *nl == '\n') {
		/* found a line - take up to and including that */
		use = (nl+1)-ptr;
	    }
	    else if (avail > 0) {
		/* No line, but not EOF - append avail to the pending data */
		sv_catpvn(e->dataSV, (char*)ptr, use);
		PerlIO_set_ptrcnt(n, ptr+use, 0);
		goto retry;
	    }
	    else if (!SvCUR(e->dataSV)) {
		goto end_of_file;
	    }
	}
	if (!SvCUR(e->dataSV))
	    SvPVCLEAR(e->dataSV);
	if (use + SvCUR(e->dataSV) > e->base.bufsiz) {
	    if (e->flags & NEEDS_LINES) {
		/* Have to grow buffer */
		e->base.bufsiz = use + SvCUR(e->dataSV);
		PerlIOEncode_get_base(aTHX_ f);
	    }
	    else {
		use = e->base.bufsiz - SvCUR(e->dataSV);
	    }
	}
	sv_catpvn(e->dataSV,(char*)ptr,use);
	/* :crlf exposes its buffer one translated line at a time. Decoding
	 * each line separately costs a method call per line, so take the
	 * following lines it already holds, without refilling it. */
	while (!(e->flags & NEEDS_LINES) && !final && use == avail
	       && SvCUR(e->dataSV) < (STRLEN)e->base.bufsiz) {
	    SSize_t more;
	    PerlIO_set_ptrcnt(n, ptr + use, 0);
	    more = PerlIO_get_cnt(n);
	    if (more <= 0) {
		/* Use the layer's own pointer: a CRLF layer has stepped
		 * over the LF of a translated pair. */
		ptr = PerlIO_get_ptr(n);
		avail = use = 0;
		break;
	    }
	    ptr = PerlIO_get_ptr(n);
	    avail = more;
	    use = (STRLEN)more > e->base.bufsiz - SvCUR(e->dataSV)
		? (SSize_t)(e->base.bufsiz - SvCUR(e->dataSV)) : more;
	    sv_catpvn(e->dataSV, (char *)ptr, use);
	}
	SvUTF8_off(e->dataSV);
        if (PerlIONbioActive(f)) {
            GV *method;
            HV *state;
            if (!(PerlIOEncode_nbio(aTHX_ f) & PERLIO_NBIO_READ)) {
                SETERRNO(ENOSYS, 0);
                PerlIOBase(f)->flags |= PERLIO_F_ERROR;
                Perl_PerlIO_save_errno(aTHX_ f);
                code = -1;
                goto done;
            }
            method = gv_fetchmethod_autoload(SvSTASH(SvRV(e->enc)), "decode", FALSE);
            decode_method = GvCV(method);
            SAVEFREESV(SvREFCNT_inc_simple_NN((SV *)decode_method));
            /* Table and UTF-16/32 codecs decode directly: the first keeps
             * no state and the second keeps it in this layer's object. The
             * UTF-8 codec decides partial handling from its renewed
             * method, so it decodes through a copy whose renewed is the
             * native shim. */
            if (!PerlIOEncode_is_table_codec(aTHX_ e->enc)
                && !PerlIOEncode_is_unicode_codec(aTHX_ e->enc)) {
                state = newHVhv((HV *)SvRV(e->enc));
                decoder = sv_2mortal(newRV_noinc((SV *)state));
                sv_bless(decoder, gv_stashpvs(OUR_NBIO_CODEC, GV_ADD));
            }
        }
        else if (final && SvROK(decoder) && SvTYPE(SvRV(decoder)) == SVt_PVHV
            && SvSTASH(SvRV(decoder)) == gv_stashpvs("Encode::utf8", 0)) {
            /* A renewed UTF-8 codec always stops at a partial character.
             * Finalize a copy so EOF can apply the configured fallback.
             */
            HV *state = newHVhv((HV *)SvRV(decoder));
            (void)hv_stores(state, "renewed", newSViv(0));
            decoder = sv_2mortal(newRV_noinc((SV *)state));
            sv_bless(decoder, SvSTASH(SvRV(e->enc)));
        }

        /* Warning handlers can close the stream before the decoder returns. */
        SAVEFREESV(SvREFCNT_inc_simple_NN(decoder));
        SAVEFREESV(SvREFCNT_inc_simple_NN(e->dataSV));
        SAVEFREESV(SvREFCNT_inc_simple_NN(e->chk));
	PUSHMARK(sp);
	XPUSHs(decoder);
	XPUSHs(e->dataSV);
	XPUSHs(final ? PerlIOEncode_final_check(aTHX_ e)
                    : e->chk);
	PUTBACK;
	if ((decode_method ? call_sv((SV *)decode_method, G_SCALAR)
                           : call_method("decode", G_SCALAR)) != 1) {
	    Perl_die(aTHX_ "panic: decode did not return a value");
	}
	SPAGAIN;
	uni = POPs;
	PUTBACK;
        if (!PerlIOValid(f) || PerlIOBase(f) != (PerlIOl *)e
            || !(PerlIOBase(f)->flags & PERLIO_F_CANREAD)
            || (PerlIOBase(f)->flags & PERLIO_F_CLEARED)) {
            SETERRNO(EBADF, SS_IVCHAN);
            if (PerlIOValid(f)) {
                PerlIOBase(f)->flags |= PERLIO_F_ERROR;
                Perl_PerlIO_save_errno(aTHX_ f);
            }
            code = -1;
            goto done;
        }
        if (final && SvCUR(e->dataSV)) {
#ifdef EILSEQ
            SETERRNO(EILSEQ, 0);
#else
            SETERRNO(EINVAL, 0);
#endif
            PerlIOBase(f)->flags |= PERLIO_F_ERROR;
            Perl_PerlIO_save_errno(aTHX_ f);
            code = -1;
            goto done;
        }
	/* No cows allowed. */
	if (SvTHINKFIRST(e->dataSV)) SvPV_force_nolen(e->dataSV);
	/* Now get translated string (forced to UTF-8) and use as buffer */
	if (SvPOK(uni)) {
	    s = SvPVutf8(uni, len);
#ifdef PARANOID_ENCODE_CHECKS
	    if (len && !is_utf8_string((U8*)s,len)) {
		Perl_warn(aTHX_ "panic: decode did not return UTF-8 '%.*s'",(int) len,s);
	    }
#endif
	}
	if (len > 0) {
	    /* Got _something */
	    /* if decode gave us back dataSV then data may vanish when
	       we do ptrcnt adjust - so take our copy now.
	       (The copy is a pain - need a put-it-here option for decode.)
	     */
	    sv_setpvn(e->bufsv,s,len);
	    e->base.ptr = e->base.buf = (STDCHAR*)SvPVX(e->bufsv);
	    e->base.end = e->base.ptr + SvCUR(e->bufsv);
	    PerlIOBase(f)->flags |= PERLIO_F_RDBUF;
	    SvUTF8_on(e->bufsv);

	    /* Adjust ptr/cnt not taking anything which
	       did not translate - not clear this is a win */
	    /* compute amount we took */
	    if (!SvPOKp(e->dataSV)) (void)SvPV_force_nolen(e->dataSV);
	    if ((STRLEN)use >= SvCUR(e->dataSV)) {
		use -= SvCUR(e->dataSV);
		PerlIO_set_ptrcnt(n, ptr+use, (avail-use));
		/* and as we did not take it, it isn't pending */
		SvCUR_set(e->dataSV,0);
	    }
	    else {
		/* The remainder began in an earlier line gathered above,
		 * which the lower layer has already passed. Keep it pending,
		 * as for a partial character at the end of the input. */
		PerlIO_set_ptrcnt(n, ptr+use, (avail-use));
	    }
	} else {
	    /* Got nothing - assume partial character so we need some more */
	    /* Make sure e->dataSV is a normal SV before re-filling as
	       buffer alias will change under us
	     */
	    s = SvPV(e->dataSV,len);
	    sv_setpvn(e->dataSV,s,len);
	    PerlIO_set_ptrcnt(n, ptr+use, (avail-use));
	    goto retry;
	}
    }
    else {
    end_of_file:
	code = -1;
	if (avail == 0)
	    PerlIOBase(f)->flags |= PERLIO_F_EOF;
	else
	{
	    PerlIOBase(f)->flags |= PERLIO_F_ERROR;
	    Perl_PerlIO_save_errno(aTHX_ f);
	}
    }
  done:
    FREETMPS;
    LEAVE;
    POPSTACK;
    return code;
}

static IV
PerlIOEncode_drain(pTHX_ PerlIO *f)
{
    PerlIOEncode *e = PerlIOSelf(f, PerlIOEncode);
    PerlIO *n = PerlIONext(f);

    if (e->output) {
        SV *pending = e->output;
        STRLEN length;
        const char *bytes;

        if (e->draining) {
            SETERRNO(EBUSY, 0);
            return -1;
        }
        ENTER;
        SAVEINT(e->draining);
        e->draining = 1;
        /* A signal handler can close this stream during a downstream write.
         * Keep the bytes alive. Reject recursive flushes from downstream
         * callbacks so they cannot send the pending prefix again.
         */
        SAVEFREESV(SvREFCNT_inc_simple_NN(pending));
        bytes = SvPV(pending, length);
        while (e->output_offset < length) {
            SSize_t count = PerlIO_write(n, bytes + e->output_offset,
                                        length - e->output_offset);
            if (e->output != pending
                || !(PerlIOBase(f)->flags & PERLIO_F_CANWRITE)
                || (PerlIOBase(f)->flags & PERLIO_F_CLEARED)) {
                SETERRNO(EBADF, SS_IVCHAN);
                PerlIOBase(f)->flags |= PERLIO_F_ERROR;
                Perl_PerlIO_save_errno(aTHX_ f);
                LEAVE;
                return -1;
            }
            if (count > 0) {
                e->output_offset += count;
            }
            else {
                if (count == 0 && !PerlIO_error(n))
                    SETERRNO(EIO, 0);
                if (!S_encoding_would_block(errno) || PerlIO_error(n)) {
                    PerlIOBase(f)->flags |= PERLIO_F_ERROR;
                    Perl_PerlIO_save_errno(aTHX_ f);
                }
                LEAVE;
                return -1;
            }
        }
        SvREFCNT_dec(e->output);
        e->output = NULL;
        e->output_offset = 0;
        LEAVE;
    }
    return 0;
}

static IV
PerlIOEncode_flush_next(pTHX_ PerlIO *f)
{
    PerlIO *n = PerlIONext(f);
    IV code = PerlIO_flush(n);

    if (!(PerlIOBase(f)->flags & PERLIO_F_CANWRITE)
        || (PerlIOBase(f)->flags & PERLIO_F_CLEARED)) {
        SETERRNO(EBADF, SS_IVCHAN);
        code = -1;
    }
    if (code != 0 && (!S_encoding_would_block(errno) || PerlIO_error(n))) {
        PerlIOBase(f)->flags |= PERLIO_F_ERROR;
        Perl_PerlIO_save_errno(aTHX_ f);
    }
    return code;
}

static IV
PerlIOEncode_flush(pTHX_ PerlIO * f)
{
    PerlIOEncode *e = PerlIOSelf(f, PerlIOEncode);
    IV code = 0;

    if (PerlIOEncode_drain(aTHX_ f) != 0)
        return -1;

    if (e->bufsv) {
	dSP;
	SV *str;
	char *s;
	STRLEN len;
	SSize_t count = 0;
        CV *encode_method = NULL;
	if ((PerlIOBase(f)->flags & PERLIO_F_WRBUF) && (e->base.ptr > e->base.buf)) {
	    if (e->inEncodeCall) return 0;
        if (PerlIONbioActive(f)) {
            GV *method;
            if (!(PerlIOEncode_nbio(aTHX_ f) & PERLIO_NBIO_WRITE)) {
                SETERRNO(ENOSYS, 0);
                PerlIOBase(f)->flags |= PERLIO_F_ERROR;
                Perl_PerlIO_save_errno(aTHX_ f);
                return -1;
            }
            method = gv_fetchmethod_autoload(SvSTASH(SvRV(e->enc)), "encode", FALSE);
            encode_method = GvCV(method);
        }
	    /* Write case - encode the buffer and write() to layer below */
	    PUSHSTACKi(PERLSI_MAGIC);
	    ENTER;
	    SAVETMPS;
        SAVEFREESV(SvREFCNT_inc_simple_NN(e->enc));
        SAVEFREESV(SvREFCNT_inc_simple_NN(e->bufsv));
        SAVEFREESV(SvREFCNT_inc_simple_NN(e->chk));
        if (encode_method)
            SAVEFREESV(SvREFCNT_inc_simple_NN((SV *)encode_method));
	    PUSHMARK(sp);
	    XPUSHs(e->enc);
	    SvCUR_set(e->bufsv, e->base.ptr - e->base.buf);
	    SvUTF8_on(e->bufsv);
	    XPUSHs(e->bufsv);
            if (PerlIONbioFinishing(f)) {
                XPUSHs(PerlIOEncode_final_check(aTHX_ e));
            }
            else
                XPUSHs(e->chk);
	    PUTBACK;
        if (PerlIONbioActive(f))
            SAVEINT(e->inEncodeCall);
	    e->inEncodeCall = 1;
	    if ((encode_method ? call_sv((SV *)encode_method, G_SCALAR)
                               : call_method("encode", G_SCALAR)) != 1) {
		e->inEncodeCall = 0;
		Perl_die(aTHX_ "panic: encode did not return a value");
	    }
	    SPAGAIN;
	    str = POPs;
	    PUTBACK;
        if (!PerlIOValid(f) || PerlIOBase(f) != (PerlIOl *)e
            || !(PerlIOBase(f)->flags & PERLIO_F_CANWRITE)
            || (PerlIOBase(f)->flags & PERLIO_F_CLEARED)) {
            SETERRNO(EBADF, SS_IVCHAN);
            if (PerlIOValid(f)) {
                PerlIOBase(f)->flags |= PERLIO_F_ERROR;
                Perl_PerlIO_save_errno(aTHX_ f);
            }
            FREETMPS;
            LEAVE;
            POPSTACK;
            return -1;
        }
	    e->inEncodeCall = 0;
        /* Encode each input prefix once. Retain the encoded bytes until
         * the next layer accepts them, independently of any input suffix
         * left by STOP_AT_PARTIAL.
         */
        e->output = newSVsv(str);
	    FREETMPS;
	    LEAVE;
	    POPSTACK;
	    if (!SvPOKp(e->bufsv) || SvTHINKFIRST(e->bufsv))
		(void)SvPV_force_nolen(e->bufsv);
	    if ((STDCHAR *)SvPVX(e->bufsv) != e->base.buf) {
		e->base.ptr = (STDCHAR *)SvEND(e->bufsv);
		e->base.end = (STDCHAR *)SvPVX(e->bufsv) + (e->base.end-e->base.buf);
		e->base.buf = (STDCHAR *)SvPVX(e->bufsv);
	    }
	    (void)PerlIOEncode_get_base(aTHX_ f);

        e->base.ptr = e->base.buf + SvCUR(e->bufsv);
        e->base.end = e->base.buf;
        if (PerlIOEncode_drain(aTHX_ f) != 0)
            return -1;

	    if (SvCUR(e->bufsv)) {
                if (PerlIONbioFinishing(f)) {
#ifdef EILSEQ
                    SETERRNO(EILSEQ, 0);
#else
                    SETERRNO(EINVAL, 0);
#endif
                    PerlIOBase(f)->flags |= PERLIO_F_ERROR;
                    Perl_PerlIO_save_errno(aTHX_ f);
                    return -1;
                }
		/* Did not all translate */
		return PerlIOEncode_flush_next(aTHX_ f);
	    }
	}
	else if ((PerlIOBase(f)->flags & PERLIO_F_RDBUF)) {
	    /* read case */
	    /* if we have any untranslated stuff then unread that first */
	    /* FIXME - unread is fragile is there a better way ? */
	    if (e->dataSV && SvCUR(e->dataSV)) {
		s = SvPV(e->dataSV, len);
		count = PerlIO_unread(PerlIONext(f),s,len);
		if ((STRLEN)count != len) {
		    code = -1;
		}
		SvCUR_set(e->dataSV,0);
	    }
	    /* See if there is anything left in the buffer */
	    if (e->base.ptr < e->base.end) {
		if (e->inEncodeCall) return 0;
                if (PerlIONbioActive(f)) {
                    GV *method;
                    if (!(PerlIOEncode_nbio(aTHX_ f) & PERLIO_NBIO_POSITION)) {
                        SETERRNO(ENOSYS, 0);
                        return -1;
                    }
                    method = gv_fetchmethod_autoload(SvSTASH(SvRV(e->enc)), "encode", FALSE);
                    encode_method = GvCV(method);
                }
		/* Bother - have unread data.
		   re-encode and unread() to layer below
		 */
		PUSHSTACKi(PERLSI_MAGIC);
		ENTER;
		SAVETMPS;
            SAVEFREESV(SvREFCNT_inc_simple_NN(e->enc));
            SAVEFREESV(SvREFCNT_inc_simple_NN(e->bufsv));
            SAVEFREESV(SvREFCNT_inc_simple_NN(e->chk));
            if (encode_method)
                SAVEFREESV(SvREFCNT_inc_simple_NN((SV *)encode_method));
		str = newSV_type_mortal(SVt_PV);
		SvPV_set(str, (char*)e->base.ptr);
		SvLEN_set(str, 0);
		SvCUR_set(str, e->base.end - e->base.ptr);
		SvPOK_only(str);
		SvUTF8_on(str);
		PUSHMARK(sp);
		XPUSHs(e->enc);
		XPUSHs(str);
		XPUSHs(e->chk);
		PUTBACK;
                if (PerlIONbioActive(f))
                    SAVEINT(e->inEncodeCall);
		e->inEncodeCall = 1;
		if ((encode_method ? call_sv((SV *)encode_method, G_SCALAR)
                                  : call_method("encode", G_SCALAR)) != 1) {
		    e->inEncodeCall = 0;
		    Perl_die(aTHX_ "panic: encode did not return a value");
		}
		e->inEncodeCall = 0;
		SPAGAIN;
		str = POPs;
		PUTBACK;
            if (!PerlIOValid(f) || PerlIOBase(f) != (PerlIOl *)e
                || !(PerlIOBase(f)->flags & PERLIO_F_CANREAD)
                || (PerlIOBase(f)->flags & PERLIO_F_CLEARED)) {
                SETERRNO(EBADF, SS_IVCHAN);
                if (PerlIOValid(f)) {
                    PerlIOBase(f)->flags |= PERLIO_F_ERROR;
                    Perl_PerlIO_save_errno(aTHX_ f);
                }
                FREETMPS;
                LEAVE;
                POPSTACK;
                return -1;
            }
		s = SvPV(str, len);
		count = PerlIO_unread(PerlIONext(f),s,len);
		if ((STRLEN)count != len) {
		    code = -1;
		}
		FREETMPS;
		LEAVE;
		POPSTACK;
	    }
	}
        if ((PerlIOBase(f)->flags & PERLIO_F_WRBUF)
            && PerlIOEncode_flush_next(aTHX_ f) != 0)
            return -1;

	e->base.ptr = e->base.end = e->base.buf;
	PerlIOBase(f)->flags &= ~(PERLIO_F_RDBUF | PERLIO_F_WRBUF);
    }
    return code;
}

static IV
PerlIOEncode_close(pTHX_ PerlIO * f)
{
    PerlIOEncode *e = PerlIOSelf(f, PerlIOEncode);
    IV code;
    if (e->inEncodeCall && PerlIONbioActive(f))
        e->base.ptr = e->base.end = e->base.buf;
    if (PerlIOBase(f)->flags & PERLIO_F_RDBUF) {
	/* Discard partial character */
	if (e->dataSV) {
	    SvCUR_set(e->dataSV,0);
	}
	/* Don't back decode and unread any pending data */
	e->base.ptr = e->base.end = e->base.buf;
    }
    code = PerlIOBase_close(aTHX_ f);
    if (e->bufsv) {
	/* This should only fire for write case */
	if (e->base.buf && e->base.ptr > e->base.buf) {
            if (PerlIOBase(f)->flags & PERLIO_F_NBIO_ENDING) {
                /* Abandoning a failed finish still closes the handle. */
                e->base.ptr = e->base.end = e->base.buf;
#ifdef EILSEQ
                SETERRNO(EILSEQ, 0);
#else
                SETERRNO(EINVAL, 0);
#endif
                code = -1;
            }
            else
	        Perl_croak(aTHX_ "Close with partial character");
	}
	SvREFCNT_dec(e->bufsv);
	e->bufsv = Nullsv;
    }
    e->base.buf = NULL;
    e->base.ptr = NULL;
    e->base.end = NULL;
    PerlIOBase(f)->flags &= ~(PERLIO_F_RDBUF | PERLIO_F_WRBUF);
    return code;
}

static Off_t
PerlIOEncode_tell(pTHX_ PerlIO * f)
{
    PerlIOBuf *b = PerlIOSelf(f, PerlIOBuf);
    /* Unfortunately the only way to get a position is to (re-)translate,
       the UTF8 we have in buffer and then ask layer below
     */
    if (PerlIO_flush(f) != 0 && PerlIONbioActive(f))
        return -1;
    if (b->buf && b->ptr > b->buf) {
	Perl_croak(aTHX_ "Cannot tell at partial character");
    }
    return PerlIO_tell(PerlIONext(f));
}

static PerlIO *
PerlIOEncode_dup(pTHX_ PerlIO * f, PerlIO * o,
		 CLONE_PARAMS * params, int flags)
{
    if ((f = PerlIOBase_dup(aTHX_ f, o, params, flags))) {
	PerlIOEncode *fe = PerlIOSelf(f, PerlIOEncode);
	PerlIOEncode *oe = PerlIOSelf(o, PerlIOEncode);
	if (oe->enc) {
	    fe->enc = PerlIO_sv_dup(aTHX_ oe->enc, params);
	}
	if (oe->chk) {
	    fe->chk = PerlIO_sv_dup(aTHX_ oe->chk, params);
	}
    }
    return f;
}

static SSize_t
PerlIOEncode_write(pTHX_ PerlIO *f, const void *vbuf, Size_t count)
{
    PerlIOEncode *e = PerlIOSelf(f, PerlIOEncode);
    if (e->flags & NEEDS_LINES) {
	SSize_t done = 0;
	const char *ptr = (const char *) vbuf;
	const char *end = ptr+count;
	while (ptr < end) {
	    const char *nl = ptr;
	    while (nl < end && *nl++ != '\n') /* empty body */;
	    done = PerlIOBuf_write(aTHX_ f, ptr, nl-ptr);
	    if (done != nl-ptr) {
		if (done > 0) {
		    ptr += done;
		}
		break;
	    }
	    ptr += done;
	    if (ptr[-1] == '\n') {
		if (PerlIOEncode_flush(aTHX_ f) != 0) {
		    break;
		}
	    }
	}
	return (SSize_t) (ptr - (const char *) vbuf);
    }
    else {
	return PerlIOBuf_write(aTHX_ f, vbuf, count);
    }
}

static PERLIO_FUNCS_DECL(PerlIO_encode) = {
    sizeof(PerlIO_funcs),
    "encoding",
    sizeof(PerlIOEncode),
    PERLIO_K_BUFFERED|PERLIO_K_DESTRUCT,
    PerlIOEncode_pushed,
    PerlIOEncode_popped,
    PerlIOBuf_open,
    NULL, /* binmode - always pop */
    PerlIOEncode_getarg,
    PerlIOBase_fileno,
    PerlIOEncode_dup,
    PerlIOBuf_read,
    PerlIOBuf_unread,
    PerlIOEncode_write,
    PerlIOBuf_seek,
    PerlIOEncode_tell,
    PerlIOEncode_close,
    PerlIOEncode_flush,
    PerlIOEncode_fill,
    PerlIOBase_eof,
    PerlIOBase_error,
    PerlIOBase_clearerr,
    PerlIOBase_setlinebuf,
    PerlIOEncode_get_base,
    PerlIOBuf_bufsiz,
    PerlIOBuf_get_ptr,
    PerlIOBuf_get_cnt,
    PerlIOBuf_set_ptrcnt,
};
#endif				/* encode layer */

MODULE = PerlIO::encoding PACKAGE = PerlIO::encoding

PROTOTYPES: ENABLE

BOOT:
{
    /*
     * we now "use Encode ()" here instead of
     * PerlIO/encoding.pm.  This avoids SEGV when ":encoding()"
     * is invoked without prior "use Encode". -- dankogai
     */
    PUSHSTACKi(PERLSI_MAGIC);
    if (!get_cvs(OUR_STOP_AT_PARTIAL, 0)) {
	/* The SV is magically freed by load_module */
	load_module(PERL_LOADMOD_NOIMPORT, newSVpvs("Encode"), Nullsv, Nullsv);
	assert(sp == PL_stack_sp);
    }

    {
        CV *encode = get_cv("Encode::utf8::encode", 0);
        CV *decode = get_cv("Encode::utf8::decode", 0);
        if (encode && decode && CvISXSUB(encode) && CvISXSUB(decode)) {
            SV *original_encode = get_sv(OUR_NBIO_ENCODE, GV_ADD | GV_ADDMULTI);
            SV *original_decode = get_sv(OUR_NBIO_DECODE, GV_ADD | GV_ADDMULTI);
            if (!SvOK(original_encode)) {
                sv_setsv(original_encode, sv_2mortal(newRV_inc((SV *)encode)));
                SvREADONLY_on(original_encode);
            }
            if (!SvOK(original_decode)) {
                sv_setsv(original_decode, sv_2mortal(newRV_inc((SV *)decode)));
                SvREADONLY_on(original_decode);
            }
        }
        newXS(OUR_NBIO_CODEC "::renewed", XS_PerlIOEncode_nbio_renewed, __FILE__);
    }
    PerlIOEncode_save_native(aTHX_ "Encode::XS::encode", "Encode::XS::decode",
                             OUR_NBIO_XS_ENCODE, OUR_NBIO_XS_DECODE);
    /* Encode loads its UTF-16 and UTF-32 codecs on demand. Without them
     * every other codec still works, so a failure to load only leaves
     * these unqualified for nonblocking IO. */
    {
        SV *loaded = eval_pv("require Encode::Unicode; 1", FALSE);
        SPAGAIN;
        if (SvTRUE(loaded))
            PerlIOEncode_save_native(aTHX_ "Encode::Unicode::encode", "Encode::Unicode::decode",
                                     OUR_NBIO_UNICODE_ENCODE, OUR_NBIO_UNICODE_DECODE);
        else
            sv_setpvs(ERRSV, "");
    }

    PUSHMARK(sp);
    PUTBACK;
    if (call_pv(OUR_STOP_AT_PARTIAL, G_SCALAR) != 1) {
	    /* should never happen */
	    Perl_die(aTHX_ "%s did not return a value", OUR_STOP_AT_PARTIAL);
    }
    SPAGAIN;
    encode_stop_at_partial = POPu;

    PUSHMARK(sp);
    PUTBACK;
    if (call_pv(OUR_LEAVE_SRC, G_SCALAR) != 1) {
	    /* should never happen */
	    Perl_die(aTHX_ "%s did not return a value", OUR_LEAVE_SRC);
    }
    SPAGAIN;
    encode_leave_src = POPu;

    PUSHMARK(sp);
    PUTBACK;
    if (call_pv(OUR_FORCE_MODIFY, G_SCALAR) != 1)
        Perl_die(aTHX_ "%s did not return a value", OUR_FORCE_MODIFY);
    SPAGAIN;
    encode_force_modify = POPu;

    PUTBACK;
#ifdef PERLIO_LAYERS
    PerlIO_define_layer(aTHX_ PERLIO_FUNCS_CAST(&PerlIO_encode));
    Perl_PerlIO_define_nbio_layer(aTHX_ &PerlIO_encode, PerlIOEncode_nbio);
#endif
    POPSTACK;
}
