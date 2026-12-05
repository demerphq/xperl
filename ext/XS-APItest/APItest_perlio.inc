#ifdef USE_PERLIO
#include "perliol.h"

static Off_t APItest_position;
static int APItest_position_mode;
static PerlIO_funcs APItest_position_transport;

static PerlIO *
APItest_noclone_dup(pTHX_ PerlIO *f, PerlIO *source, CLONE_PARAMS *parameters, int flags)
{
    if (flags & PERLIO_DUP_CLONE) {
        SETERRNO(ENOTSUP, 0);
        return NULL;
    }
    return PerlIOBase_dup(aTHX_ f, source, parameters, flags);
}

static const PerlIO_funcs APItest_noclone = {
    .fsize = sizeof(PerlIO_funcs),
    .name = "APItest_noclone",
    .size = sizeof(PerlIOl),
    .kind = PERLIO_K_RAW,
    .Pushed = PerlIOBase_pushed,
    .Dup = APItest_noclone_dup,
    .Fileno = PerlIOBase_fileno,
    .Flush = PerlIOBase_noop_ok,
    .Close = PerlIOBase_close,
};

static U32
APItest_position_query(pTHX_ PerlIO *f)
{
    PERL_UNUSED_CONTEXT;
    return (PerlIOBase(f)->flags & PERLIO_F_CANREAD)
        ? PERLIO_NBIO_READ | PERLIO_NBIO_POSITION : 0;
}

static Off_t
APItest_position_tell(pTHX_ PerlIO *f)
{
    if (APItest_position_mode == 1) {
        PerlIOBase(f)->flags |= PERLIO_F_WANTREAD;
        SETERRNO(EAGAIN, 0);
        return -1;
    }
    if (APItest_position_mode == 2) {
        PerlIO_close(f);
        SETERRNO(EBADF, 0);
        return -1;
    }
    return APItest_position;
}

static IV
APItest_position_seek(pTHX_ PerlIO *f, Off_t offset, int whence)
{
    if (APItest_position_tell(aTHX_ f) < 0)
        return -1;
    if (whence == SEEK_SET && offset >= 0) {
        APItest_position = offset;
        return 0;
    }
    SETERRNO(EINVAL, 0);
    return -1;
}

static SV *
APItest_nbio_result(pTHX_ int status, const PerlIO_nbio_result *result, SV *data)
{
    HV *values = newHV();
    (void)hv_stores(values, "status", newSViv(status));
    (void)hv_stores(values, "transferred", newSVuv(result->transferred));
    (void)hv_stores(values, "error", newSViv(result->error));
    (void)hv_stores(values, "fd", newSViv(result->fd));
    (void)hv_stores(values, "events", newSVuv(result->events));
    if (data)
        (void)hv_stores(values, "data", SvREFCNT_inc_simple_NN(data));
    return newRV_noinc((SV *)values);
}

static IV
APItest_legacy_popped(pTHX_ PerlIO *f)
{
    PERL_UNUSED_CONTEXT;
    Safefree(PerlIOBase(f)->tab);
    PerlIOBase(f)->tab = NULL;
    return 0;
}

static const PerlIO_funcs APItest_legacy_layer = {
    .fsize = sizeof(PerlIO_funcs),
    .name = "APItest_legacy",
    .size = sizeof(PerlIOl),
    .Pushed = PerlIOBase_pushed,
    .Popped = APItest_legacy_popped,
    .Fileno = PerlIOBase_fileno,
    .Flush = PerlIOBase_noop_ok,
    .Close = PerlIOBase_close,
};

static bool
APItest_push_legacy(pTHX_ PerlIO *f)
{
    PerlIO_funcs *table;
    Newxc(table, sizeof(PerlIO_funcs), char, PerlIO_funcs);
    Copy((const char *)&APItest_legacy_layer, (char *)table,
         sizeof(PerlIO_funcs), char);
    if (PerlIO_push(aTHX_ f, table, "r", NULL))
        return TRUE;
    Safefree(table);
    return FALSE;
}

static const PerlIO_funcs APItest_nbio_passthrough = {
    .fsize = sizeof(PerlIO_funcs),
    .name = "APItest_nbio_passthrough",
    .size = sizeof(PerlIOBuf),
    .kind = PERLIO_K_BUFFERED | PERLIO_K_RAW,
    .Pushed = PerlIOBuf_pushed,
    .Popped = PerlIOBuf_popped,
    .Fileno = PerlIOBase_fileno,
    .Dup = PerlIOBuf_dup,
    .Read = PerlIOBuf_read,
    .Unread = PerlIOBuf_unread,
    .Write = PerlIOBuf_write,
    .Flush = PerlIOBuf_flush,
    .Fill = PerlIOBuf_fill,
    .Close = PerlIOBuf_close,
    .Error = PerlIOBase_error,
    .Eof = PerlIOBase_eof,
    .Clearerr = PerlIOBase_clearerr,
    .Get_base = PerlIOBuf_get_base,
    .Get_bufsiz = PerlIOBuf_bufsiz,
    .Get_ptr = PerlIOBuf_get_ptr,
    .Get_cnt = PerlIOBuf_get_cnt,
    .Set_ptrcnt = PerlIOBuf_set_ptrcnt,
};

static U32
APItest_nbio_query(pTHX_ PerlIO *f)
{
    U32 flags = PerlIOBase(f)->flags;
    PERL_UNUSED_CONTEXT;
    if (flags & (PERLIO_F_UTF8 | PERLIO_F_LINEBUF | PERLIO_F_TTY))
        return 0;
    return ((flags & PERLIO_F_CANREAD) ? PERLIO_NBIO_READ : 0)
        | ((flags & PERLIO_F_CANWRITE) ? PERLIO_NBIO_WRITE : 0);
}

static IV
APItest_transport_fileno(pTHX_ PerlIO *f)
{
    PERL_UNUSED_CONTEXT;
    PERL_UNUSED_ARG(f);
    return -1;
}

static int APItest_transport_target = -1;
static int APItest_transport_after_read = -1;

static int
APItest_transport_wait(pTHX_ PerlIO *f)
{
    PERL_UNUSED_CONTEXT;
    return APItest_transport_target >= 0
        ? APItest_transport_target : PerlIO_unix.Fileno(aTHX_ f);
}

static SSize_t
APItest_transport_read(pTHX_ PerlIO *f, void *buffer, Size_t count)
{
    SSize_t result = PerlIO_unix.Read(aTHX_ f, buffer, count);
    if (APItest_transport_after_read >= 0) {
        APItest_transport_target = APItest_transport_after_read;
        APItest_transport_after_read = -1;
    }
    return result;
}

static PerlIO_funcs APItest_nbio_transport;

static SSize_t
APItest_nbio_error_read(pTHX_ PerlIO *f, void *buffer, Size_t count)
{
    PERL_UNUSED_CONTEXT;
    PERL_UNUSED_ARG(buffer);
    PERL_UNUSED_ARG(count);
    PerlIOBase(f)->flags |= PERLIO_F_ERROR | PERLIO_F_EOF;
    PerlIOBase(f)->err = EIO;
    SETERRNO(EIO, 0);
    return -1;
}

static const PerlIO_funcs APItest_nbio_error = {
    .fsize = sizeof(PerlIO_funcs),
    .name = "APItest_nbio_error",
    .size = sizeof(PerlIOl),
    .Pushed = PerlIOBase_pushed,
    .Fileno = PerlIOBase_fileno,
    .Read = APItest_nbio_error_read,
    .Close = PerlIOBase_close,
    .Flush = PerlIOBase_noop_ok,
    .Eof = PerlIOBase_eof,
    .Error = PerlIOBase_error,
    .Clearerr = PerlIOBase_clearerr,
};

/* Reads from the layer below while it is being pushed, as PerlIO::gzip
 * does to check the gzip header, and passes reads through afterwards. */
static IV
APItest_push_read_pushed(pTHX_ PerlIO *f, const char *mode, SV *arg, PerlIO_funcs *tab)
{
    const IV code = PerlIOBase_pushed(aTHX_ f, mode, arg, tab);
    if (code == 0 && (PerlIOBase(f)->flags & PERLIO_F_CANREAD)) {
        PerlIO * const below = PerlIONext(f);
        char byte;
        const SSize_t got = PerlIO_read(below, &byte, 1);
        if (got < 0)
            return -1;
        if (got == 1)
            (void)PerlIO_unread(below, &byte, 1);
    }
    return code;
}

static SSize_t
APItest_push_read_read(pTHX_ PerlIO *f, void *buffer, Size_t count)
{
    return PerlIO_read(PerlIONext(f), buffer, count);
}

static PerlIO_funcs APItest_push_read = {
    .fsize = sizeof(PerlIO_funcs),
    .name = "APItest_push_read",
    .size = sizeof(PerlIOl),
    .Pushed = APItest_push_read_pushed,
    .Popped = PerlIOBase_popped,
    .Fileno = PerlIOBase_fileno,
    .Read = APItest_push_read_read,
    .Close = PerlIOBase_close,
    .Flush = PerlIOBase_noop_ok,
    .Eof = PerlIOBase_eof,
    .Error = PerlIOBase_error,
    .Clearerr = PerlIOBase_clearerr,
};

static SSize_t
APItest_nbio_short_read(pTHX_ PerlIO *f, void *buffer, Size_t count)
{
    return PerlIOBuf_read(aTHX_ f, buffer, count > 1 ? 1 : count);
}

static const PerlIO_funcs APItest_nbio_short_text = {
    .fsize = sizeof(PerlIO_funcs),
    .name = "APItest_short_text",
    .size = sizeof(PerlIOBuf),
    .kind = PERLIO_K_BUFFERED,
    .Pushed = PerlIOBuf_pushed,
    .Popped = PerlIOBuf_popped,
    .Fileno = PerlIOBase_fileno,
    .Read = APItest_nbio_short_read,
    .Unread = PerlIOBuf_unread,
    .Flush = PerlIOBuf_flush,
    .Fill = PerlIOBuf_fill,
    .Close = PerlIOBuf_close,
    .Error = PerlIOBase_error,
    .Eof = PerlIOBase_eof,
    .Clearerr = PerlIOBase_clearerr,
    .Get_base = PerlIOBuf_get_base,
    .Get_bufsiz = PerlIOBuf_bufsiz,
    .Get_ptr = PerlIOBuf_get_ptr,
    .Get_cnt = PerlIOBuf_get_cnt,
    .Set_ptrcnt = PerlIOBuf_set_ptrcnt,
};

static U32
APItest_nbio_unsupported(pTHX_ PerlIO *f)
{
    PERL_UNUSED_CONTEXT;
    PERL_UNUSED_ARG(f);
    return 0;
}

static U32
APItest_nbio_text_query(pTHX_ PerlIO *f)
{
    PERL_UNUSED_CONTEXT;
    return (PerlIOBase(f)->flags & PERLIO_F_CANREAD) ? PERLIO_NBIO_READ : 0;
}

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
                         bool stacked, bool crlf)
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

    if (!PerlIO_push(aTHX_ f, crlf ? &PerlIO_crlf : &PerlIO_perlio, "w", NULL))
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
    written = PerlIO_write(f, crlf ? "ab\ncdef\n" : "abcdefgh", 8);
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
