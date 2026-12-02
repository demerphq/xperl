#ifdef USE_PERLIO
#include "perliol.h"

typedef struct {
    PerlIOl base;
    SV *captured;
    Size_t budget;
    int failure;
    PerlIO *stream;
    bool recursive;
    bool reentered;
    IV recursive_result;
    int recursive_errno;
} APItestPerlIOSink;

static SSize_t
APItest_perlio_sink_write(pTHX_ PerlIO *f, const void *bytes, Size_t count)
{
    APItestPerlIOSink *sink = PerlIOSelf(f, APItestPerlIOSink);

    if (sink->recursive && !sink->reentered) {
        sink->reentered = TRUE;
        sink->recursive_result = PerlIO_flush(sink->stream);
        sink->recursive_errno = errno;
    }
    if (!sink->budget) {
        SETERRNO(sink->failure, 0);
        return sink->failure ? -1 : 0;
    }
    if (count > sink->budget)
        count = sink->budget;
    sv_catpvn(sink->captured, (const char *)bytes, count);
    sink->budget -= count;
    return count;
}

static const PerlIO_funcs APItest_perlio_sink = {
    .fsize = sizeof(PerlIO_funcs),
    .name = "APItest_sink",
    .size = sizeof(APItestPerlIOSink),
    .Pushed = PerlIOBase_pushed,
    .Write = APItest_perlio_sink_write,
    .Flush = PerlIOBase_noop_ok,
    .Close = PerlIOBase_close,
    .Error = PerlIOBase_error,
    .Clearerr = PerlIOBase_clearerr,
};

static SV *
APItest_perlio_flush_test(pTHX_ int failure, bool encoded, bool recursive,
                         bool stacked)
{
    PerlIO *f = PerlIO_allocate(aTHX);
    APItestPerlIOSink *sink;
    AV *results = newAV();
    SV *result = sv_2mortal(newRV_noinc((SV *)results));
    SV *captured = sv_2mortal(newSVpvs(""));
    SSize_t written;
    int saved_errno;

    if (!PerlIO_push(aTHX_ f, &APItest_perlio_sink, "w", NULL))
        croak("Cannot push the test sink");
    sink = PerlIOSelf(f, APItestPerlIOSink);
    sink->captured = captured;
    sink->budget = 3;
    sink->failure = failure;
    sink->stream = f;
    sink->recursive = recursive;

    if (!PerlIO_push(aTHX_ f, &PerlIO_perlio, "w", NULL))
        croak("Cannot push the test buffer");
    PerlIOSelf(f, PerlIOBuf)->bufsiz = 8;
    if (stacked) {
        if (!PerlIO_push(aTHX_ f, &PerlIO_perlio, "w", NULL))
            croak("Cannot push the nested test buffer");
        PerlIOSelf(f, PerlIOBuf)->bufsiz = 8;
    }
    if (encoded) {
        if (PerlIO_apply_layers(aTHX_ f, "w", ":encoding(UTF-16LE)") != 0)
            croak("Cannot push the test encoding");
        PerlIOSelf(f, PerlIOBuf)->bufsiz = 8;
    }
    SETERRNO(0, 0);
    written = PerlIO_write(f, "abcdefgh", 8);
    saved_errno = errno;
    av_push(results, newSViv(written));
    av_push(results, newSViv(saved_errno));
    av_push(results, newSViv(PerlIO_error(f)));
    av_push(results, newSVsv(captured));

    sink->budget = 32;
    PerlIO_clearerr(f);
    av_push(results, newSViv(PerlIO_flush(f)));
    av_push(results, newSVsv(captured));
    av_push(results, newSViv(sink->recursive_result));
    av_push(results, newSViv(sink->recursive_errno));
    PerlIO_close(f);

    return SvREFCNT_inc_simple_NN(result);
}
#endif
