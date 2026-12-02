#include "worker_native.h"
#include "EXTERN.h"
#include "perl.h"
#include "XSUB.h"
#ifdef USE_PERLIO
#  include "perliol.h"
#endif

typedef PerlIO *InputStream;
typedef PerlIO *OutputStream;

#define MY_CXT_KEY "XPerl::Async::IO::Worker::_context" XS_VERSION
typedef struct {
    void *owner;
    bool closed;
    UV file_sequence;
#ifdef XPERL_WORKER_SUPPORTED
    struct xw_pool *pools[2];
#else
    void *pools[2];
#endif
} my_cxt_t;
START_MY_CXT

#if defined(XPERL_WORKER_SUPPORTED) && defined(XPERL_HAVE_SIGPIPE_GUARD)
struct worker_sigpipe {
    sigset_t pipe;
    bool unblock, pending;
};

static int
worker_sigpipe_release(pTHX_ SV *holder, MAGIC *magic)
{
    struct worker_sigpipe *guard = (struct worker_sigpipe *)magic->mg_ptr;
    int saved = errno;
    PERL_UNUSED_ARG(holder);
    magic->mg_ptr = NULL;
    if (!guard) return 0;
    if (!guard->pending) {
        struct timespec zero = {0, 0};
        int result;
        do { result = sigtimedwait(&guard->pipe, NULL, &zero); }
        while (result < 0 && errno == EINTR);
    }
    if (guard->unblock) {
        /* A callback may change other signal masks. Undo only our change. */
        pthread_sigmask(SIG_UNBLOCK, &guard->pipe, NULL);
    }
    Safefree(guard);
    errno = saved;
    return 0;
}

#ifdef USE_ITHREADS
static int
worker_sigpipe_dup(pTHX_ MAGIC *magic, CLONE_PARAMS *parameters)
{
    PERL_UNUSED_CONTEXT;
    PERL_UNUSED_ARG(parameters);
    magic->mg_ptr = NULL;
    return 0;
}
#endif

static MGVTBL worker_sigpipe_magic = {
    0, 0, 0, 0, worker_sigpipe_release, 0,
#ifdef USE_ITHREADS
    worker_sigpipe_dup,
#else
    0,
#endif
    0
};
#endif

/* A clone initially has its parent's context pointer. Another package's
 * CLONE hook may call us before ours runs. Check the interpreter owner
 * before touching a pool, including during failed-clone cleanup. */
static bool
worker_owned(pTHX)
{
    dMY_CXT;
#ifdef MULTIPLICITY
    return MY_CXT.owner == (void *)aTHX;
#else
    return TRUE;
#endif
}

static void
worker_shutdown(pTHX_ void *unused)
{
    dMY_CXT;
    PERL_UNUSED_ARG(unused);
    if (!worker_owned(aTHX)) return;
    MY_CXT.closed = TRUE;
#ifdef XPERL_WORKER_SUPPORTED
    int service;
    for (service = 0; service < 2; ++service) {
        struct xw_pool *pool = MY_CXT.pools[service];
        MY_CXT.pools[service] = NULL;
        xw_stop(pool);
    }
#else
    PERL_UNUSED_CONTEXT;
#endif
}

#ifdef XPERL_WORKER_SUPPORTED
struct worker_results {
    struct xw_pool *pool;
    struct xw_job *jobs;
};

static int
worker_results_free(pTHX_ SV *holder, MAGIC *magic)
{
    struct worker_results *results = (struct worker_results *)magic->mg_ptr;
    PERL_UNUSED_ARG(holder);
    magic->mg_ptr = NULL;
    if (!results) return 0;
    while (results->jobs) {
        struct xw_job *job = results->jobs;
        results->jobs = job->next;
        xw_release(results->pool, job->reserved);
        xw_job_free(job);
    }
    Safefree(results);
    return 0;
}

#ifdef USE_ITHREADS
static int
worker_results_dup(pTHX_ MAGIC *magic, CLONE_PARAMS *parameters)
{
    PERL_UNUSED_CONTEXT;
    PERL_UNUSED_ARG(parameters);
    magic->mg_ptr = NULL;
    return 0;
}
#endif

static MGVTBL worker_results_magic = {
    0, 0, 0, 0, worker_results_free, 0,
#ifdef USE_ITHREADS
    worker_results_dup,
#else
    0,
#endif
    0
};

static struct xw_job *
worker_prepare(pTHX_ struct xw_pool *pool, int operation, IV offset,
               UV length, SV *payload, SV *path)
{
    struct xw_job *job;
    int error = 0;
    STRLEN payload_length = 0, path_length = 0;
    const char *bytes = NULL, *name = NULL;
    size_t reserved;
    if (offset < 0 || (IV)(off_t)offset != offset || length > 64 * 1024 * 1024) {
        SETERRNO(EINVAL, 0);
        return NULL;
    }
    SvGETMAGIC(payload);
    if (path) SvGETMAGIC(path);
    if (SvROK(payload) || (path && SvROK(path))) {
        SETERRNO(EINVAL, 0);
        return NULL;
    }
    if (operation == XW_WRITE || operation == XW_WRITE_FILE || operation == XW_WRITE_PATH) {
        bytes = SvPVbyte_nomg(payload, payload_length);
        if (payload_length < length) {
            SETERRNO(EINVAL, 0);
            return NULL;
        }
    }
    if (path) {
        name = SvPVbyte_nomg(path, path_length);
        if (path_length > 1024 * 1024 || memchr(name, 0, path_length)) {
            SETERRNO(EINVAL, 0);
            return NULL;
        }
    }
    reserved = (size_t)length + (path ? (size_t)path_length + 1 : 0);
    if (!xw_reserve(pool, reserved, &error)) {
        SETERRNO(error, 0);
        return NULL;
    }
    job = (struct xw_job *)calloc(1, sizeof(*job));
    if (!job) {
        xw_release(pool, reserved);
        SETERRNO(ENOMEM, 0);
        return NULL;
    }
    job->fd = -1;
    job->directory = -1;
    job->result = -1;
    job->operation = operation;
    job->offset = (off_t)offset;
    job->length = (size_t)length;
    job->reserved = reserved;
    if (length || operation == XW_READ || operation == XW_WRITE || operation == XW_READ_FILE
        || operation == XW_WRITE_FILE || operation == XW_READ_PATH
        || operation == XW_WRITE_PATH || operation == XW_TEST_WAIT) {
        job->bytes = (char *)malloc(length ? (size_t)length : 1);
        if (!job->bytes) goto no_memory;
        if (bytes && length) Copy(bytes, job->bytes, length, char);
    }
    if (path) {
        job->path = (char *)malloc((size_t)path_length + 1);
        if (!job->path) goto no_memory;
        Copy(name, job->path, path_length, char);
        job->path[path_length] = 0;
    }
    return job;
no_memory:
    xw_release(pool, reserved);
    xw_job_free(job);
    SETERRNO(ENOMEM, 0);
    return NULL;
}

static struct xw_pool *
worker_pool(pTHX_ bool create, int service)
{
    dMY_CXT;
    int error = 0;
    if (service < 0 || service > 1) {
        SETERRNO(EINVAL, 0);
        return NULL;
    }
    if (!worker_owned(aTHX) || MY_CXT.closed) {
        SETERRNO(ECHILD, 0);
        return NULL;
    }
    if (!MY_CXT.pools[service] && !create) {
        SETERRNO(0, 0);
        return NULL;
    }
    if (MY_CXT.pools[service] && MY_CXT.pools[service]->owner != getpid()) {
        SETERRNO(ENOTSUP, 0);
        return NULL;
    }
    if (!MY_CXT.pools[service])
        MY_CXT.pools[service] = xw_create(&error, (uint64_t)UV_MAX);
    if (!MY_CXT.pools[service]) {
        SETERRNO(error, 0);
        return NULL;
    }
    return MY_CXT.pools[service];
}
#endif

#ifdef USE_PERLIO
static bool
worker_perlio_raw_safe(PerlIO *stream)
{
    while (PerlIOValid(stream)) {
        PerlIOl *layer = PerlIOBase(stream);
        if (layer->flags & (PERLIO_F_RDBUF | PERLIO_F_WRBUF)) {
            if (layer->tab == &PerlIO_perlio || layer->tab == &PerlIO_crlf) {
                PerlIOBuf *buffer = PerlIOSelf(stream, PerlIOBuf);
                if (((layer->flags & PERLIO_F_RDBUF) && buffer->ptr < buffer->end)
                    || ((layer->flags & PERLIO_F_WRBUF) && buffer->ptr > buffer->buf))
                    return FALSE;
            }
            else
                return FALSE;
        }
        stream = PerlIONext(stream);
    }
    return TRUE;
}

static SV *
worker_perlio_result(pTHX_ int status, const PerlIO_nbio_result *result, SV *data)
{
    HV *record = newHV();
    (void)hv_stores(record, "status", newSViv(status));
    (void)hv_stores(record, "transferred", newSVuv(result->transferred));
    (void)hv_stores(record, "error", newSViv(result->error));
    (void)hv_stores(record, "fd", newSViv(result->fd));
    (void)hv_stores(record, "events", newSVuv(result->events));
    if (data)
        (void)hv_stores(record, "data", SvREFCNT_inc_simple_NN(data));
    return newRV_noinc((SV *)record);
}
#ifdef XPERL_WORKER_SUPPORTED
#include "file_layer.h"
#endif
#include "record_layer.h"
#endif

MODULE = XPerl::Async::IO::Worker    PACKAGE = XPerl::Async::IO::Worker
PROTOTYPES: DISABLE

bool
_perlio_raw_safe(SV *handle)
  CODE:
#ifdef USE_PERLIO
    IO *io = sv_2io(handle);
    RETVAL = io && worker_perlio_raw_safe(IoIFP(io))
        && worker_perlio_raw_safe(IoOFP(io));
#else
    PERL_UNUSED_ARG(handle);
    RETVAL = TRUE;
#endif
  OUTPUT:
    RETVAL

bool
_perlio_supported(SV *handle)
  CODE:
#ifdef USE_PERLIO
    IO *io = sv_2io(handle);
    PerlIO *input = io ? IoIFP(io) : NULL;
    PerlIO *output = io ? IoOFP(io) : NULL;
    RETVAL = (input || output)
        && (!input || PerlIO_nbio_capabilities(input))
        && (!output || output == input || PerlIO_nbio_capabilities(output));
#else
    PERL_UNUSED_ARG(handle);
    RETVAL = FALSE;
#endif
  OUTPUT:
    RETVAL

SV *
_perlio_read(InputStream stream, UV limit, bool characters = FALSE)
  CODE:
#ifdef USE_PERLIO
    PerlIO_nbio_result result;
    int status;
    SV *buffer;
    if (limit > PERLIO_NBIO_MAX)
        limit = PERLIO_NBIO_MAX;
    buffer = sv_2mortal(newSV(limit + 1));
    if (!PerlIOValid(stream)) {
        Zero(&result, 1, PerlIO_nbio_result);
        result.fd = -1;
        result.error = EBADF;
        status = PERLIO_NBIO_ERROR;
    }
    else if (characters)
        status = PerlIO_nbio_read_sv(stream, buffer, limit, &result);
    else {
        SvPOK_on(buffer);
        status = PerlIO_nbio_read(stream, SvPVX(buffer), limit, &result);
        SvCUR_set(buffer, result.transferred);
        *SvEND(buffer) = '\0';
    }
    IO *io = sv_2io(ST(0));
    if (io && !(IoFLAGS(io) & IOf_UNTAINT))
        SvTAINTED_on(buffer);
    RETVAL = worker_perlio_result(aTHX_ status, &result, buffer);
#else
    PERL_UNUSED_ARG(stream);
    PERL_UNUSED_ARG(limit);
    PERL_UNUSED_ARG(characters);
    XSRETURN_UNDEF;
#endif
  OUTPUT:
    RETVAL

SV *
_perlio_record(SV *handle, int mode, SV *separator, UV fixed = 0)
  CODE:
#ifdef USE_PERLIO
    IO *io = sv_2io(handle);
    RETVAL = worker_record_step(aTHX_ io ? IoIFP(io) : NULL, mode, separator, fixed,
        TRUE, io && mode == 3 && !(IoFLAGS(io) & IOf_NOLINE));
    if (io && RETVAL && hv_exists((HV *)SvRV(RETVAL), "data", 4)) {
        SV **data = hv_fetchs((HV *)SvRV(RETVAL), "data", 0);
        if (data && !(IoFLAGS(io) & IOf_UNTAINT))
            SvTAINTED_on(*data);
        ++IoLINES(io);
        IoFLAGS(io) |= IOf_NOLINE;
        if (SvROK(handle) && SvTYPE(SvRV(handle)) == SVt_PVGV)
            PL_last_in_gv = (GV *)SvRV(handle);
    }
#else
    PERL_UNUSED_ARG(handle);
    PERL_UNUSED_ARG(mode);
    PERL_UNUSED_ARG(separator);
    PERL_UNUSED_ARG(fixed);
    XSRETURN_UNDEF;
#endif
  OUTPUT:
    RETVAL

bool
_perlio_canwrite(SV *handle)
  CODE:
#ifdef USE_PERLIO
    IO *io = sv_2io(handle);
    PerlIO *output = io ? IoOFP(io) : NULL;
    RETVAL = PerlIOValid(output) && (PerlIOBase(output)->flags & PERLIO_F_CANWRITE);
#else
    PERL_UNUSED_ARG(handle);
    RETVAL = FALSE;
#endif
  OUTPUT:
    RETVAL

SV *
_perlio_peek(SV *handle)
  CODE:
#ifdef USE_PERLIO
    IO *io = sv_2io(handle);
    SV *separator = sv_2mortal(newSVpvs(""));
    RETVAL = worker_record_step(aTHX_ io ? IoIFP(io) : NULL, 2, separator, 1, FALSE, FALSE);
#else
    PERL_UNUSED_ARG(handle);
    XSRETURN_UNDEF;
#endif
  OUTPUT:
    RETVAL

SV *
_perlio_write(OutputStream stream, SV *payload, UV offset, bool characters = FALSE)
  CODE:
#ifdef USE_PERLIO
    STRLEN length;
    SV *snapshot = sv_2mortal(newSVsv(payload));
    const char *bytes = SvPVbyte(snapshot, length);
    PerlIO_nbio_result result;
    int status;
    if (offset > length)
        XSRETURN_UNDEF;
    Size_t count = length - offset;
    if (characters) {
        const char *p = bytes + offset;
        const char *end = p + (count > PERLIO_NBIO_MAX ? PERLIO_NBIO_MAX : count);
        while (p < end && UTF8SKIP(p) <= (Size_t)(end - p))
            p += UTF8SKIP(p);
        count = p - (bytes + offset);
    }
    if (!PerlIOValid(stream)) {
        Zero(&result, 1, PerlIO_nbio_result);
        result.fd = -1;
        result.error = EBADF;
        status = PERLIO_NBIO_ERROR;
    }
    else
        status = PerlIO_nbio_write(stream, bytes + offset, count, &result);
    RETVAL = worker_perlio_result(aTHX_ status, &result, NULL);
    if (characters)
        (void)hv_stores((HV *)SvRV(RETVAL), "characters",
            newSVuv(utf8_length((const U8 *)bytes + offset,
                               (const U8 *)bytes + offset + result.transferred)));
#else
    PERL_UNUSED_ARG(stream);
    PERL_UNUSED_ARG(payload);
    PERL_UNUSED_ARG(offset);
    PERL_UNUSED_ARG(characters);
    XSRETURN_UNDEF;
#endif
  OUTPUT:
    RETVAL

SV *
_perlio_seek(SV *handle, IV offset, int whence)
  CODE:
#ifdef USE_PERLIO
    IO *io = sv_2io(handle);
    PerlIO_nbio_result result;
    int status = PerlIO_nbio_seek(io ? IoIFP(io) : NULL, (Off_t)offset, whence, &result);
    RETVAL = worker_perlio_result(aTHX_ status, &result, NULL);
#else
    PERL_UNUSED_ARG(handle);
    PERL_UNUSED_ARG(offset);
    PERL_UNUSED_ARG(whence);
    XSRETURN_UNDEF;
#endif
  OUTPUT:
    RETVAL

SV *
_perlio_tell(SV *handle)
  CODE:
#ifdef USE_PERLIO
    IO *io = sv_2io(handle);
    PerlIO_nbio_result result;
    Off_t position = -1;
    int status = PerlIO_nbio_tell(io ? IoIFP(io) : NULL, &position, &result);
    if (status == PERLIO_NBIO_DONE
        && (PERL_UINTMAX_T)position > (PERL_UINTMAX_T)IV_MAX) {
        status = PERLIO_NBIO_ERROR;
        result.error = EOVERFLOW;
    }
    RETVAL = worker_perlio_result(aTHX_ status, &result, NULL);
    if (status == PERLIO_NBIO_DONE)
        (void)hv_stores((HV *)SvRV(RETVAL), "position", newSViv((IV)position));
#else
    PERL_UNUSED_ARG(handle);
    XSRETURN_UNDEF;
#endif
  OUTPUT:
    RETVAL

SV *
_perlio_close_check(SV *handle)
  CODE:
#ifdef USE_PERLIO
    IO *io = sv_2io(handle);
    PerlIO_nbio_result result;
    int status = PERLIO_NBIO_UNSUPPORTED;
    Zero(&result, 1, PerlIO_nbio_result);
    result.fd = -1;
    result.error = ENOSYS;
#if defined(HAS_SOCKET) && defined(SO_LINGER)
    PerlIO *stream = io ? IoIFP(io) : NULL;
    int fd = PerlIO_fileno(stream);
    struct linger option;
    Sock_size_t length = sizeof(option);
    if (fd < 0) {
        status = PERLIO_NBIO_ERROR;
        result.error = EBADF;
    }
    else if (PerlSock_getsockopt(fd, SOL_SOCKET, SO_LINGER,
                                (char *)&option, &length) < 0) {
        status = PERLIO_NBIO_ERROR;
        result.error = errno;
    }
    else if ((Size_t)length != sizeof(option)) {
        status = PERLIO_NBIO_ERROR;
        result.error = EIO;
    }
    else if (option.l_onoff && option.l_linger != 0) {
#ifdef EOPNOTSUPP
        result.error = EOPNOTSUPP;
#endif
    }
    else {
        status = PERLIO_NBIO_DONE;
        result.error = 0;
    }
#else
    PERL_UNUSED_VAR(io);
#endif
    RETVAL = worker_perlio_result(aTHX_ status, &result, NULL);
#else
    PERL_UNUSED_ARG(handle);
    XSRETURN_UNDEF;
#endif
  OUTPUT:
    RETVAL

SV *
_perlio_finish(SV *handle)
  CODE:
#ifdef USE_PERLIO
    IO *io = sv_2io(handle);
    PerlIO_nbio_result result;
    int status;
    if (io && (PerlIO_nbio_capabilities(IoIFP(io)) & PERLIO_NBIO_READ)
        && (!PerlIOValid(IoOFP(io))
            || !(PerlIOBase(IoOFP(io))->flags & PERLIO_F_CANWRITE))) {
        Zero(&result, 1, PerlIO_nbio_result);
        result.fd = -1;
        status = PERLIO_NBIO_DONE;
    }
    else if (io && PerlIOValid(IoOFP(io)))
        status = PerlIO_nbio_finish(IoOFP(io), &result);
    else {
        Zero(&result, 1, PerlIO_nbio_result);
        result.fd = -1;
        result.error = EBADF;
        status = PERLIO_NBIO_ERROR;
    }
    RETVAL = worker_perlio_result(aTHX_ status, &result, NULL);
#else
    PERL_UNUSED_ARG(handle);
    XSRETURN_UNDEF;
#endif
  OUTPUT:
    RETVAL

SV *
_perlio_flush(OutputStream stream)
  CODE:
#ifdef USE_PERLIO
    PerlIO_nbio_result result;
    int status;
    if (PerlIOValid(stream))
        status = PerlIO_nbio_flush(stream, &result);
    else {
        Zero(&result, 1, PerlIO_nbio_result);
        result.fd = -1;
        result.error = EBADF;
        status = PERLIO_NBIO_ERROR;
    }
    RETVAL = worker_perlio_result(aTHX_ status, &result, NULL);
#else
    PERL_UNUSED_ARG(stream);
    XSRETURN_UNDEF;
#endif
  OUTPUT:
    RETVAL

bool
_sigpipe_available()
  CODE:
#if defined(XPERL_WORKER_SUPPORTED) && defined(XPERL_HAVE_SIGPIPE_GUARD)
    RETVAL = TRUE;
#else
    RETVAL = FALSE;
#endif
  OUTPUT:
    RETVAL

SV *
_sigpipe_guard()
  CODE:
#if defined(XPERL_WORKER_SUPPORTED) && defined(XPERL_HAVE_SIGPIPE_GUARD)
    SV *holder = sv_2mortal(newSV(0));
    MAGIC *magic = sv_magicext(holder, NULL, PERL_MAGIC_ext, &worker_sigpipe_magic, NULL, 0);
    struct worker_sigpipe *guard;
    sigset_t previous, pending;
    Newxz(guard, 1, struct worker_sigpipe);
    guard->pending = TRUE;
    magic->mg_ptr = (char *)guard;
    magic->mg_flags |= MGf_DUP;
    sigemptyset(&guard->pipe);
    sigaddset(&guard->pipe, SIGPIPE);
    int error = pthread_sigmask(SIG_BLOCK, &guard->pipe, &previous);
    if (error) { SETERRNO(error, 0); XSRETURN_UNDEF; }
    guard->unblock = !sigismember(&previous, SIGPIPE);
    if (sigpending(&pending) < 0) {
        /* Without the snapshot we must preserve any pending signal. */
        guard->pending = TRUE;
        worker_sigpipe_release(aTHX_ holder, magic);
        XSRETURN_UNDEF;
    }
    guard->pending = sigismember(&pending, SIGPIPE) != 0;
    RETVAL = newRV_inc(holder);
#else
    SETERRNO(ENOSYS, 0);
    XSRETURN_UNDEF;
#endif
  OUTPUT:
    RETVAL

void
_sigpipe_release(token)
    SV *token
  CODE:
#if defined(XPERL_WORKER_SUPPORTED) && defined(XPERL_HAVE_SIGPIPE_GUARD)
    MAGIC *magic = SvROK(token) ? mg_findext(SvRV(token), PERL_MAGIC_ext, &worker_sigpipe_magic) : NULL;
    if (magic) worker_sigpipe_release(aTHX_ SvRV(token), magic);
#else
    PERL_UNUSED_ARG(token);
#endif

BOOT:
    MY_CXT_INIT;
#ifdef USE_PERLIO
    PerlIO_define_layer(aTHX_ (PerlIO_funcs *)&worker_record_funcs);
    PerlIO_define_nbio_layer(&worker_record_funcs, worker_record_query);
#ifdef XPERL_WORKER_SUPPORTED
    PerlIO_define_nbio_transport(worker_file_table(), worker_file_query, worker_file_wait_fd);
#endif
#endif
    /* Without MULTIPLICITY this context is static. A later interpreter in
     * the same embedding process must reopen it after the previous shutdown. */
    MY_CXT.closed = FALSE;
#ifdef MULTIPLICITY
    MY_CXT.owner = (void *)aTHX;
#endif
    Perl_call_atexit(aTHX_ worker_shutdown, NULL);

void
CLONE(...)
  CODE:
#ifdef USE_ITHREADS
    /* Perl copies the exit callback as well as the context pointer. */
    if (!worker_owned(aTHX)) {
        MY_CXT_CLONE;
        MY_CXT.owner = (void *)aTHX;
        MY_CXT.pools[0] = MY_CXT.pools[1] = NULL;
        MY_CXT.closed = FALSE;
    }
#endif

bool
_available(service = 0)
    int service
  CODE:
#ifdef XPERL_WORKER_SUPPORTED
    RETVAL = service == 0;
#ifdef XPERL_HAVE_NATIVE_RESOLVER
    RETVAL = RETVAL || service == 1;
#endif
#else
    PERL_UNUSED_ARG(service);
    RETVAL = FALSE;
#endif
  OUTPUT:
    RETVAL

UV
_context_id()
  CODE:
    dMY_CXT;
    RETVAL = worker_owned(aTHX) ? PTR2UV(&MY_CXT) : 0;
  OUTPUT:
    RETVAL

int
_notification_fd(service = 0)
    int service
  CODE:
#ifdef XPERL_WORKER_SUPPORTED
    struct xw_pool *pool = worker_pool(aTHX_ TRUE, service);
    RETVAL = pool ? pool->notify[0] : -1;
#else
    PERL_UNUSED_ARG(service);
    SETERRNO(ENOSYS, 0);
    RETVAL = -1;
#endif
  OUTPUT:
    RETVAL

UV
_submit_fd(operation, descriptor, offset, length, payload = &PL_sv_undef, timeout = -1, service = 0)
    int operation
    int descriptor
    IV offset
    UV length
    SV *payload
    NV timeout
    int service
  CODE:
#ifdef XPERL_WORKER_SUPPORTED
    double deadline;
    if (!xw_make_deadline((double)timeout, &deadline)) XSRETURN_UNDEF;
    struct xw_pool *pool = worker_pool(aTHX_ TRUE, service);
    if (!pool) XSRETURN_UNDEF;
    if (operation != XW_READ && operation != XW_WRITE && operation != XW_SYNC
        && operation != XW_FSTAT && operation != XW_TEST_WAIT) {
        SETERRNO(EINVAL, 0);
        XSRETURN_UNDEF;
    }
    if (operation == XW_TEST_WAIT && length != 1) {
        SETERRNO(EINVAL, 0);
        XSRETURN_UNDEF;
    }
    struct xw_job *job = worker_prepare(aTHX_ pool, operation, offset, length, payload, NULL);
    if (!job) XSRETURN_UNDEF;
    job->deadline = deadline;
    int error;
#ifdef F_DUPFD_CLOEXEC
    job->fd = fcntl(descriptor, F_DUPFD_CLOEXEC, 0);
#else
    job->fd = dup(descriptor);
    if (job->fd >= 0 && fcntl(job->fd, F_SETFD, FD_CLOEXEC) < 0) {
        error = errno;
        close(job->fd);
        job->fd = -1;
        errno = error;
    }
#endif
    if (job->fd < 0) {
        error = errno;
        xw_release(pool, job->reserved);
        xw_job_free(job);
        SETERRNO(error, 0);
        XSRETURN_UNDEF;
    }
    RETVAL = (UV)xw_submit(pool, job);
#else
    PERL_UNUSED_ARG(operation);
    PERL_UNUSED_ARG(descriptor);
    PERL_UNUSED_ARG(offset);
    PERL_UNUSED_ARG(length);
    PERL_UNUSED_ARG(payload);
    PERL_UNUSED_ARG(timeout);
    PERL_UNUSED_ARG(service);
    SETERRNO(ENOSYS, 0);
    XSRETURN_UNDEF;
#endif
  OUTPUT:
    RETVAL

UV
_submit_file_open(SV *snapshot, int flags, int mode, NV timeout = -1)
  CODE:
#if defined(XPERL_WORKER_SUPPORTED) && defined(USE_PERLIO)
    MAGIC *magic = SvROK(snapshot)
        ? mg_findext(SvRV(snapshot), PERL_MAGIC_ext, &worker_file_path_magic) : NULL;
    worker_file_path *path = magic ? (worker_file_path *)magic->mg_ptr : NULL;
    double deadline;
    TAINT_IF(SvTAINTED(ST(1)) || SvTAINTED(ST(2)));
    TAINT_PROPER("open");
    if (!path || path->owner != getpid()) { SETERRNO(ECHILD, 0); XSRETURN_UNDEF; }
    if (!xw_make_deadline((double)timeout, &deadline)) XSRETURN_UNDEF;
    struct xw_pool *pool = worker_pool(aTHX_ TRUE, 0);
    if (!pool) XSRETURN_UNDEF;
    SV *name = sv_2mortal(newSVpv(path->path, 0));
    struct xw_job *job = worker_prepare(aTHX_ pool, XW_OPEN, 0, 0, &PL_sv_undef, name);
    if (!job) XSRETURN_UNDEF;
    job->flags = flags;
    job->mode = mode;
    job->deadline = deadline;
    if (path->directory >= 0) {
#ifdef F_DUPFD_CLOEXEC
        job->directory = fcntl(path->directory, F_DUPFD_CLOEXEC, 0);
#else
        job->directory = dup(path->directory);
        if (job->directory >= 0 && fcntl(job->directory, F_SETFD, FD_CLOEXEC) < 0) {
            int error = errno;
            close(job->directory);
            job->directory = -1;
            errno = error;
        }
#endif
        if (job->directory < 0) {
            int error = errno;
            xw_release(pool, job->reserved);
            xw_job_free(job);
            SETERRNO(error, 0);
            XSRETURN_UNDEF;
        }
    }
    RETVAL = (UV)xw_submit(pool, job);
#else
    PERL_UNUSED_ARG(snapshot);
    PERL_UNUSED_ARG(flags);
    PERL_UNUSED_ARG(mode);
    PERL_UNUSED_ARG(timeout);
    SETERRNO(ENOSYS, 0);
    XSRETURN_UNDEF;
#endif
  OUTPUT:
    RETVAL

SV *
_file_path_snapshot(SV *path)
  CODE:
#if defined(XPERL_WORKER_SUPPORTED) && defined(USE_PERLIO)
    TAINT_IF(SvTAINTED(path));
    TAINT_PROPER("open");
    RETVAL = worker_file_path_snapshot(aTHX_ path);
    if (!RETVAL) XSRETURN_UNDEF;
#else
    PERL_UNUSED_ARG(path);
    SETERRNO(ENOSYS, 0);
    XSRETURN_UNDEF;
#endif
  OUTPUT:
    RETVAL

SV *
_file_info(SV *handle)
  CODE:
#if defined(XPERL_WORKER_SUPPORTED) && defined(USE_PERLIO)
    PerlIO *stream = worker_file_find(aTHX_ handle);
    if (!stream) XSRETURN_UNDEF;
    worker_file_state *state = PerlIOSelf(stream, worker_file_layer)->state;
    HV *info = newHV();
    (void)hv_stores(info, "generation", newSVuv(state->generation));
    (void)hv_stores(info, "fd", newSViv(state->descriptor));
    (void)hv_stores(info, "phase", newSViv(state->phase));
    (void)hv_stores(info, "teardown", newSVbool(state->teardown));
    (void)hv_stores(info, "owned", newSVbool(worker_file_owned(aTHX_ state)));
    (void)hv_stores(info, "notification", newSViv(state->pool ? state->pool->notify[0] : -1));
    RETVAL = newRV_noinc((SV *)info);
#else
    PERL_UNUSED_ARG(handle);
    XSRETURN_UNDEF;
#endif
  OUTPUT:
    RETVAL

SV *
_file_end(SV *handle, IV offset, UV request = 0)
  CODE:
#if defined(XPERL_WORKER_SUPPORTED) && defined(USE_PERLIO)
    RETVAL = worker_file_end_step(aTHX_ handle, (Off_t)offset, request);
#else
    PERL_UNUSED_ARG(handle);
    PERL_UNUSED_ARG(offset);
    PERL_UNUSED_ARG(request);
    XSRETURN_UNDEF;
#endif
  OUTPUT:
    RETVAL

SV *
_file_close(SV *handle)
  CODE:
#if defined(XPERL_WORKER_SUPPORTED) && defined(USE_PERLIO)
    RETVAL = worker_file_close_step(aTHX_ handle);
#else
    PERL_UNUSED_ARG(handle);
    XSRETURN_UNDEF;
#endif
  OUTPUT:
    RETVAL

void
_file_teardown(SV *handle)
  CODE:
#if defined(XPERL_WORKER_SUPPORTED) && defined(USE_PERLIO)
    PerlIO *stream = worker_file_find(aTHX_ handle);
    if (stream)
        PerlIOSelf(stream, worker_file_layer)->state->teardown = TRUE;
#else
    PERL_UNUSED_ARG(handle);
#endif

UV
_submit_path(operation, path, offset, length, payload = &PL_sv_undef, mode = 0666, timeout = -1)
    int operation
    SV *path
    IV offset
    UV length
    SV *payload
    int mode
    NV timeout
  CODE:
#ifdef XPERL_WORKER_SUPPORTED
    double deadline;
    if (!xw_make_deadline((double)timeout, &deadline)) XSRETURN_UNDEF;
    struct xw_pool *pool = worker_pool(aTHX_ TRUE, 0);
    if (!pool) XSRETURN_UNDEF;
    if (((operation < XW_STAT || operation > XW_WRITE_PATH)
            && operation != XW_SYNC_PATH && operation != XW_READ_DIR)
        || (operation == XW_READ_DIR && (offset < 0 || offset > 65536))) {
        SETERRNO(EINVAL, 0);
        XSRETURN_UNDEF;
    }
    struct xw_job *job = worker_prepare(aTHX_ pool, operation, offset, length, payload, path);
    if (!job) XSRETURN_UNDEF;
    job->mode = mode;
    job->deadline = deadline;
    RETVAL = (UV)xw_submit(pool, job);
#else
    PERL_UNUSED_ARG(operation);
    PERL_UNUSED_ARG(path);
    PERL_UNUSED_ARG(offset);
    PERL_UNUSED_ARG(length);
    PERL_UNUSED_ARG(payload);
    PERL_UNUSED_ARG(mode);
    PERL_UNUSED_ARG(timeout);
    SETERRNO(ENOSYS, 0);
    XSRETURN_UNDEF;
#endif
  OUTPUT:
    RETVAL

UV
_submit_resolve(host, service, family, socktype, protocol, flags, timeout = -1)
    SV *host
    SV *service
    int family
    int socktype
    int protocol
    int flags
    NV timeout
  CODE:
#if defined(XPERL_WORKER_SUPPORTED) && defined(XPERL_HAVE_NATIVE_RESOLVER)
    double deadline;
    if (!xw_make_deadline((double)timeout, &deadline)) XSRETURN_UNDEF;
    SV *hostname = sv_2mortal(newSVsv(host));
    SV *servicename = sv_2mortal(newSVsv(service));
    STRLEN service_length = 0;
    const char *name = NULL;
    if (SvOK(servicename)) {
        if (SvROK(servicename)) { SETERRNO(EINVAL, 0); XSRETURN_UNDEF; }
        name = SvPVbyte(servicename, service_length);
        if (service_length > 256 || memchr(name, 0, service_length)) {
            SETERRNO(EINVAL, 0);
            XSRETURN_UNDEF;
        }
    }
    struct xw_pool *pool = worker_pool(aTHX_ TRUE, 1);
    if (!pool) XSRETURN_UNDEF;
    size_t records = sizeof(struct xw_address) * XW_ADDRESS_LIMIT;
    struct xw_job *job = worker_prepare(aTHX_ pool, XW_RESOLVE, 0,
        (UV)(records + service_length + 1), &PL_sv_undef, SvOK(hostname) ? hostname : NULL);
    if (!job) XSRETURN_UNDEF;
    job->addresses = (struct xw_address *)job->bytes;
    if (name) {
        job->service = job->bytes + records;
        memcpy(job->service, name, service_length);
        job->service[service_length] = 0;
    }
    job->family = family;
    job->socktype = socktype;
    job->protocol = protocol;
    job->resolver_flags = flags;
    job->deadline = deadline;
    RETVAL = (UV)xw_submit(pool, job);
#else
    PERL_UNUSED_ARG(host);
    PERL_UNUSED_ARG(service);
    PERL_UNUSED_ARG(family);
    PERL_UNUSED_ARG(socktype);
    PERL_UNUSED_ARG(protocol);
    PERL_UNUSED_ARG(flags);
    PERL_UNUSED_ARG(timeout);
    SETERRNO(ENOSYS, 0);
    XSRETURN_UNDEF;
#endif
  OUTPUT:
    RETVAL

SV *
_take(service = 0)
    int service
  CODE:
    AV *rows = MUTABLE_AV(sv_2mortal(MUTABLE_SV(newAV())));
#ifdef XPERL_WORKER_SUPPORTED
    struct xw_pool *pool = worker_pool(aTHX_ FALSE, service);
    if (!pool && errno)
        XSRETURN_UNDEF;
    ENTER;
    SV *holder = newSV(0);
    SAVEFREESV(holder);
    MAGIC *magic = sv_magicext(holder, NULL, PERL_MAGIC_ext,
        &worker_results_magic, NULL, 0);
    struct worker_results *results;
    Newxz(results, 1, struct worker_results);
    magic->mg_ptr = (char *)results;
    magic->mg_flags |= MGf_DUP;
    results->pool = pool;
    results->jobs = pool ? xw_take(pool) : NULL;
    while (results->jobs) {
        struct xw_job *job = results->jobs;
        AV *row = MUTABLE_AV(sv_2mortal(MUTABLE_SV(newAV())));
        av_push(rows, newRV_inc(MUTABLE_SV(row)));
        av_push(row, newSVuv((UV)job->id));
        av_push(row, newSViv((IV)job->result));
        av_push(row, newSViv(job->error));
        av_push(row, newSViv(job->cancelled));
        if (job->operation == XW_OPEN && job->result >= 0 && !job->cancelled) {
#ifdef USE_PERLIO
            SV *handle = worker_file_handle(aTHX_ job);
            if (!handle)
                XSRETURN_UNDEF;
            av_push(row, handle);
#else
            av_push(row, newSV(0));
#endif
        }
        else if ((job->operation == XW_READ || job->operation == XW_READ_FILE
                || job->operation == XW_READ_PATH) && job->result >= 0 && !job->cancelled)
            av_push(row, newSVpvn(job->bytes, (STRLEN)job->result));
        else if (job->operation == XW_READ_DIR && job->result >= 0 && !job->cancelled) {
            AV *names = MUTABLE_AV(sv_2mortal(MUTABLE_SV(newAV())));
            size_t used = 0;
            av_push(row, newRV_inc(MUTABLE_SV(names)));
            while (used < (size_t)job->result) {
                size_t length = strlen(job->bytes + used);
                av_push(names, newSVpvn(job->bytes + used, (STRLEN)length));
                used += length + 1;
            }
        }
        else if (job->operation == XW_FSTAT || job->operation == XW_STAT) {
            AV *info = MUTABLE_AV(sv_2mortal(MUTABLE_SV(newAV())));
            av_push(row, newRV_inc(MUTABLE_SV(info)));
            av_push(info, newSVuv((UV)job->info.st_dev));
            uintmax_t inode = (uintmax_t)job->info.st_ino;
            if (inode <= (uintmax_t)UV_MAX)
                av_push(info, newSVuv((UV)inode));
            else {
                char buffer[3 * sizeof(uintmax_t) + 1];
                char *end = buffer + sizeof(buffer);
                char *digit = end;
                do {
                    *--digit = (char)('0' + inode % 10);
                    inode /= 10;
                } while (inode);
                av_push(info, newSVpvn(digit, (STRLEN)(end - digit)));
            }
            av_push(info, newSVuv((UV)job->info.st_mode));
            av_push(info, newSVuv((UV)job->info.st_nlink));
            av_push(info, newSVuv((UV)job->info.st_uid));
            av_push(info, newSVuv((UV)job->info.st_gid));
#ifdef USE_STAT_RDEV
            av_push(info, newSVuv((UV)job->info.st_rdev));
#else
            av_push(info, newSVpvs(""));
#endif
#if Off_t_size > IVSIZE
            av_push(info, newSVnv((NV)job->info.st_size));
#else
            av_push(info, newSViv((IV)job->info.st_size));
#endif
#ifdef BIG_TIME
            av_push(info, newSVnv((NV)job->info.st_atime));
            av_push(info, newSVnv((NV)job->info.st_mtime));
            av_push(info, newSVnv((NV)job->info.st_ctime));
#else
            av_push(info, newSViv((IV)job->info.st_atime));
            av_push(info, newSViv((IV)job->info.st_mtime));
            av_push(info, newSViv((IV)job->info.st_ctime));
#endif
#ifdef USE_STAT_BLOCKS
            av_push(info, newSVuv((UV)job->info.st_blksize));
            av_push(info, newSVuv((UV)job->info.st_blocks));
#else
            av_push(info, newSVpvs(""));
            av_push(info, newSVpvs(""));
#endif
        }
#ifdef XPERL_HAVE_NATIVE_RESOLVER
        else if (job->operation == XW_RESOLVE && job->result >= 0 && !job->cancelled) {
            AV *addresses = MUTABLE_AV(sv_2mortal(MUTABLE_SV(newAV())));
            av_push(row, newRV_inc(MUTABLE_SV(addresses)));
            ssize_t index;
            for (index = 0; index < job->result; ++index) {
                struct xw_address *record = &job->addresses[index];
                HV *address = MUTABLE_HV(sv_2mortal(MUTABLE_SV(newHV())));
                av_push(addresses, newRV_inc(MUTABLE_SV(address)));
                hv_stores(address, "family", newSViv(record->family));
                hv_stores(address, "socktype", newSViv(record->socktype));
                hv_stores(address, "protocol", newSViv(record->protocol));
                hv_stores(address, "addr", newSVpvn((const char *)&record->address, record->length));
                hv_stores(address, "canonname", record->canonname[0] ? newSVpv(record->canonname, 0) : newSV(0));
            }
        }
#endif
        else
            av_push(row, newSV(0));
        av_push(row, newSVuv((UV)job->transferred));
#ifdef XPERL_HAVE_NATIVE_RESOLVER
        av_push(row, newSViv(job->resolver_error));
#endif
        results->jobs = job->next;
        xw_release(pool, job->reserved);
        xw_job_free(job);
    }
#else
    PERL_UNUSED_ARG(service);
#endif
    RETVAL = newRV_inc(MUTABLE_SV(rows));
#ifdef XPERL_WORKER_SUPPORTED
    LEAVE;
#endif
  OUTPUT:
    RETVAL

void
_cancel(id, service = 0)
    UV id
    int service
  CODE:
#ifdef XPERL_WORKER_SUPPORTED
    struct xw_pool *pool = worker_pool(aTHX_ FALSE, service);
    if (pool) xw_cancel(pool, (uint64_t)id);
#else
    PERL_UNUSED_ARG(id);
    PERL_UNUSED_ARG(service);
#endif

SV *
_debug_state(service = 0)
    int service
  CODE:
#ifdef XPERL_WORKER_SUPPORTED
    struct xw_pool *pool = worker_pool(aTHX_ FALSE, service);
    if (!pool) XSRETURN_UNDEF;
    UV queued, outstanding, retained, active;
    pthread_mutex_lock(&pool->mutex);
    queued = (UV)pool->queued;
    outstanding = (UV)pool->outstanding;
    retained = (UV)pool->retained_bytes;
    active = pool->active ? (UV)pool->active->id : 0;
    pthread_mutex_unlock(&pool->mutex);
    HV *state = newHV();
    hv_stores(state, "queued", newSVuv(queued));
    hv_stores(state, "outstanding", newSVuv(outstanding));
    hv_stores(state, "bytes", newSVuv(retained));
    hv_stores(state, "active", newSVuv(active));
    RETVAL = newRV_noinc(MUTABLE_SV(state));
#else
    PERL_UNUSED_ARG(service);
    XSRETURN_UNDEF;
#endif
  OUTPUT:
    RETVAL
