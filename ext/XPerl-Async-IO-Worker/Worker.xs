#include "worker_native.h"
#include "EXTERN.h"
#include "perl.h"
#include "XSUB.h"
#include "xperl_task_data.h"
#ifdef USE_PERLIO
#  include "perliol.h"
#endif

typedef PerlIO *InputStream;
typedef PerlIO *OutputStream;

/* The subs and variables this extension uses by name. Each interpreter
 * keeps their GVs once used, since a lookup walks one stash per package
 * level. Calls go through the GV, so a local replacement takes effect. */
#define WORKER_GV_LIST(X) \
    X(WG_NOW, "XPerl::Task::_now", SVt_PVCV) \
    X(WG_NEW_STEP, "XPerl::Task::_new_step", SVt_PVCV) \
    X(WG_READ_STEP, "XPerl::Async::IO::Worker::_read_step", SVt_PVCV) \
    X(WG_WRITE_BURST, "XPerl::Async::IO::_WRITE_BURST", SVt_PVCV) \
    X(WG_WRITE_STEP, "XPerl::Async::IO::Worker::_write_step", SVt_PVCV) \
    X(WG_CHECK, "XPerl::Async::IO::_check", SVt_PVCV) \
    X(WG_STEP_CLAIM, "XPerl::Async::IO::_step_claim", SVt_PVCV) \
    X(WG_STEP_INVALID_WAIT, "XPerl::Async::IO::_step_invalid_wait", SVt_PVCV) \
    X(WG_STEP_CLOSED_ERROR, "XPerl::Async::IO::_step_closed_error", SVt_PVCV) \
    X(WG_TIMEOUT_ERROR, "XPerl::Async::IO::_timeout_error", SVt_PVCV) \
    X(WG_STEP_FAILURE, "XPerl::Async::IO::_step_failure", SVt_PVCV) \
    X(WG_STEP_OS_ERROR, "XPerl::Async::IO::_step_os_error", SVt_PVCV) \
    X(WG_STEP_TIMEOUT, "XPerl::Async::IO::_step_timeout", SVt_PVCV)

#define WORKER_GV_ENUM(id, name, type) id,
typedef enum { WORKER_GV_LIST(WORKER_GV_ENUM) WORKER_GV_COUNT } worker_gv_index;
#undef WORKER_GV_ENUM

/* The hash keys the step code uses. Each is a shared key SV, so a lookup
 * uses its stored hash and matches the hash's own shared key by address. */
#define WORKER_KEY_LIST(X) \
    X(closed) \
    X(closed_error) \
    X(closing) \
    X(device) \
    X(fd) \
    X(file) \
    X(handle) \
    X(inode) \
    X(interest) \
    X(key) \
    X(notification_fd) \
    X(reader) \
    X(socket) \
    X(state) \
    X(timeout_error) \
    X(tls) \
    X(verified) \
    X(verified_until) \
    X(writer)

#define WORKER_KEY_ENUM(key) WK_##key,
typedef enum {
    WORKER_KEY_LIST(WORKER_KEY_ENUM) WORKER_KEY_COUNT
} worker_key_index;
#undef WORKER_KEY_ENUM

/* The classes this extension blesses into, cached like the GVs. */
#define WORKER_STASH_LIST(X) \
    X(WS_STASH_OP, "XPerl::Async::IO::StepOp") \
    X(WS_STASH_STATE, "XPerl::Async::IO::HandleState")

#define WORKER_STASH_ENUM(id, name) id,
typedef enum {
    WORKER_STASH_LIST(WORKER_STASH_ENUM) WORKER_STASH_COUNT
} worker_stash_index;
#undef WORKER_STASH_ENUM

#define MY_CXT_KEY "XPerl::Async::IO::Worker::_context" XS_VERSION
typedef struct {
    void *owner;
    bool closed;
    bool prefer_thread;
    UV file_sequence;
    GV *gvs[WORKER_GV_COUNT];
    SV *keys[WORKER_KEY_COUNT];
    HV *stashes[WORKER_STASH_COUNT];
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

#define WORKER_GV_NAME(id, name, type) name,
static const char * const worker_gv_names[] = { WORKER_GV_LIST(WORKER_GV_NAME) };
#undef WORKER_GV_NAME
#define WORKER_GV_TYPE(id, name, type) type,
static const svtype worker_gv_types[] = { WORKER_GV_LIST(WORKER_GV_TYPE) };
#undef WORKER_GV_TYPE

/* The context holds a reference to each GV until the interpreter exits.
 * A clone uses plain lookups until its CLONE hook gives it a context. */
static GV *
worker_gv(pTHX_ worker_gv_index index)
{
    dMY_CXT;
    if (!worker_owned(aTHX) || MY_CXT.closed)
        return gv_fetchpv(worker_gv_names[index], GV_ADD, worker_gv_types[index]);
    if (!MY_CXT.gvs[index])
        MY_CXT.gvs[index] = MUTABLE_GV(SvREFCNT_inc_simple_NN(
            gv_fetchpv(worker_gv_names[index], GV_ADD, worker_gv_types[index])));
    return MY_CXT.gvs[index];
}

/* Returns the named sub, declaring it if it does not exist yet. */
static CV *
worker_cv(pTHX_ worker_gv_index index)
{
    CV * const cv = GvCV(worker_gv(aTHX_ index));
    return cv ? cv : get_cv(worker_gv_names[index], GV_ADD);
}

#define WORKER_KEY_NAME(key) #key,
static const char * const worker_key_names[] = {
    WORKER_KEY_LIST(WORKER_KEY_NAME)
};
#undef WORKER_KEY_NAME

/* Shared like the GVs above, with a mortal copy outside the context. */
static SV *
worker_key(pTHX_ worker_key_index index)
{
    dMY_CXT;
    const char * const name = worker_key_names[index];
    if (!worker_owned(aTHX) || MY_CXT.closed)
        return sv_2mortal(newSVpvn_share(name, (I32)strlen(name), 0));
    if (!MY_CXT.keys[index])
        MY_CXT.keys[index] = newSVpvn_share(name, (I32)strlen(name), 0);
    return MY_CXT.keys[index];
}

#define WORKER_STASH_NAME(id, name) name,
static const char * const worker_stash_names[] = {
    WORKER_STASH_LIST(WORKER_STASH_NAME)
};
#undef WORKER_STASH_NAME

/* A stash lookup walks one stash per package level, as a GV lookup does. */
static HV *
worker_stash(pTHX_ worker_stash_index index)
{
    dMY_CXT;
    if (!worker_owned(aTHX) || MY_CXT.closed)
        return gv_stashpv(worker_stash_names[index], GV_ADD);
    if (!MY_CXT.stashes[index])
        MY_CXT.stashes[index] = MUTABLE_HV(SvREFCNT_inc_simple_NN(
            gv_stashpv(worker_stash_names[index], GV_ADD)));
    return MY_CXT.stashes[index];
}

static void
worker_shutdown(pTHX_ void *unused)
{
    dMY_CXT;
    PERL_UNUSED_ARG(unused);
    if (!worker_owned(aTHX)) return;
    MY_CXT.closed = TRUE;
    {
        int index;
        for (index = 0; index < WORKER_GV_COUNT; ++index) {
            SvREFCNT_dec(MY_CXT.gvs[index]);
            MY_CXT.gvs[index] = NULL;
        }
        for (index = 0; index < WORKER_KEY_COUNT; ++index) {
            SvREFCNT_dec(MY_CXT.keys[index]);
            MY_CXT.keys[index] = NULL;
        }
        for (index = 0; index < WORKER_STASH_COUNT; ++index) {
            SvREFCNT_dec(MY_CXT.stashes[index]);
            MY_CXT.stashes[index] = NULL;
        }
    }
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
        || operation == XW_WRITE_PATH || operation == XW_TEST_WAIT
        || operation == XW_TEST_HOLD) {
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

/* Disk and DNS work run on libuv's pool when the UV extension has
 * published it in this interpreter. Otherwise each service starts its own
 * thread. */
static const struct xperl_uv_pool *
worker_uv_pool(pTHX)
{
    dMY_CXT;
    SV **slot;
    const struct xperl_uv_pool *uv;
    if (MY_CXT.prefer_thread) return NULL;
    slot = hv_fetchs(PL_modglobal, XPERL_UV_POOL_KEY, 0);
    if (!slot || !SvIOK(*slot)) return NULL;
    uv = INT2PTR(const struct xperl_uv_pool *, SvIVX(*slot));
    return uv && uv->version == XPERL_UV_POOL_VERSION ? uv : NULL;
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
    if (!MY_CXT.pools[service]) {
        const struct xperl_uv_pool *uv = worker_uv_pool(aTHX);
        MY_CXT.pools[service] = uv
            ? xw_create_uv(&error, (uint64_t)UV_MAX, uv,
                service == 0 ? XW_DISK_SHARE : XW_RESOLVE_SHARE)
            : xw_create(&error, (uint64_t)UV_MAX);
    }
    if (!MY_CXT.pools[service]) {
        SETERRNO(error, 0);
        return NULL;
    }
    return MY_CXT.pools[service];
}
#endif

#ifdef USE_PERLIO
/* Look up the crlf layer by name. MinGW links extensions against an import
 * library that lists only exported functions and selected data, and
 * PerlIO_crlf is not among them. */
static bool
worker_perlio_raw_safe(pTHX_ PerlIO *stream)
{
    PerlIO_funcs *crlf = PerlIO_find_layer(aTHX_ STR_WITH_LEN("crlf"), 0);
    while (PerlIOValid(stream)) {
        PerlIOl *layer = PerlIOBase(stream);
        if (layer->flags & (PERLIO_F_RDBUF | PERLIO_F_WRBUF)) {
            if (layer->tab == &PerlIO_perlio || layer->tab == crlf) {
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

/* Step tasks. XPerl::Async::IO runs a read or write on a pipe or socket
 * as a step task (see _step_task in XPerl/Task.pm). The driver calls the
 * step each time it runs the task, with no fiber, and the step finishes
 * the task, parks it on readiness or yields. The common cases run here.
 * Anything unusual, such as an error, a handle that may have been closed
 * or replaced, or a claim held by another operation, calls a Perl helper
 * in XPerl::Async::IO, so the checks and exceptions are those of the
 * general path. Each attempt runs the whole layer stack through the
 * nonblocking PerlIO API. */
#define WK(key) worker_key(aTHX_ WK_##key)
#define WS_STORE(hv, key, value) (void)hv_store_ent((hv), WK(key), (value), 0)

/* Removes a field from a hash, returning its value to the caller to own. */
static SV *
worker_take(pTHX_ HV *hv, SV *key)
{
    SV * const value = hv_delete_ent(hv, key, 0, 0);
    return value ? SvREFCNT_inc_simple_NN(value) : newSV(0);
}
#define WS_DELETE(hv, key) (void)hv_delete_ent((hv), WK(key), G_DISCARD, 0)

/* Calls a Perl sub in scalar context with up to four arguments. Most of
 * the subs called here are the core's XSUBs, such as the clock and task
 * registration, and call_sv costs several times what they do. An XSUB is
 * called directly, as pp_entersub would call it, under a scalar-context
 * op as call_sv provides, and the last value it returns is the result.
 * Calls still go through the GV, so a replacement sub takes effect. */
static SV *
worker_call(pTHX_ worker_gv_index name, SV *a, SV *b, SV *c, SV *d)
{
    dSP;
    GV * const gv = worker_gv(aTHX_ name);
    CV * const cv = GvCV(gv);
    const SSize_t base = SP - PL_stack_base;
    SV *result;
    I32 count;
    PUSHMARK(SP);
    if (a) XPUSHs(a);
    if (b) XPUSHs(b);
    if (c) XPUSHs(c);
    if (d) XPUSHs(d);
    PUTBACK;
    /* As in the task driver's direct calls, a reference-counted stack
     * needs pp_entersub's wrapping unless it is already uncounted. */
    if (cv && CvISXSUB(cv)
#ifdef PERL_RC_STACK
        && !rpp_stack_is_rc()
#endif
        ) {
        OP * const caller_op = PL_op;
        OP scalar_op;
        Zero(&scalar_op, 1, OP);
        scalar_op.op_flags = OPf_WANT_SCALAR;
        PL_op = &scalar_op;
        CvXSUB(cv)(aTHX_ cv);
        PL_op = caller_op;
        SPAGAIN;
        result = SP - PL_stack_base > base ? *SP : &PL_sv_undef;
        SP = PL_stack_base + base;
        PUTBACK;
        return result;
    }
    count = call_sv(MUTABLE_SV(gv), G_SCALAR);
    SPAGAIN;
    result = count ? POPs : &PL_sv_undef;
    PUTBACK;
    return result;
}

/* A handle state's fields live in a C structure in magic on it, so a step
 * building or checking a state touches no hash keys. The state stays a
 * hash so Perl code can keep its own fields there. Perl reads and changes
 * these through the XPerl::Async::IO::HandleState accessors. */
#define WHS_CLOSING  0x01
#define WHS_CLOSED   0x02
#define WHS_TLS      0x04
#define WHS_FILE     0x08  /* a worker-backed file, not a stream */
#define WHS_VERIFIED 0x10  /* verified holds a descriptor generation */
#define WHS_SOCKET   0x20

typedef struct {
    SV *key;          /* the IO's address, as Perl's registry keys it */
    SV *handle;
    SV *device;
    SV *inode;
    SV *file;         /* a worker-backed file's generation, or undef */
    SV *notification; /* a worker-backed file's notification descriptor */
    SV *reader;       /* a claim: 1, or a weak reference to a step task */
    SV *writer;
    IO *io;           /* the IO this state is registered on, or NULL */
    IV fd;
    UV verified;      /* the generation of the last identity check */
    NV verified_until;
    U32 flags;
} worker_hstate;

static int worker_hstate_free(pTHX_ SV *holder, MAGIC *magic);
#ifdef USE_ITHREADS
static int worker_hstate_dup(pTHX_ MAGIC *magic, CLONE_PARAMS *parameters);
#endif

static MGVTBL worker_hstate_magic = {
    0, 0, 0, 0, worker_hstate_free, 0,
#ifdef USE_ITHREADS
    worker_hstate_dup,
#else
    0,
#endif
    0
};

static worker_hstate *
worker_hstate_of(HV *state)
{
    MAGIC *magic;
    for (magic = SvMAGIC(state); magic; magic = magic->mg_moremagic)
        if (magic->mg_virtual == &worker_hstate_magic && magic->mg_ptr)
            return (worker_hstate *)magic->mg_ptr;
    return NULL;
}

/* The registry. Operations on the same handle share one state, whose
 * claims keep them from overlapping, so each IO records its live state
 * in magic. Neither holds a reference to the other: freeing the state
 * clears the IO's pointer to it, and freeing the IO clears the state's
 * pointer back. A new thread starts with no states registered, as
 * XPerl::Async::IO's CLONE empties its own registry. */
static int
worker_registry_free(pTHX_ SV *io, MAGIC *magic)
{
    HV * const state = (HV *)magic->mg_ptr;
    PERL_UNUSED_CONTEXT;
    magic->mg_ptr = NULL;
    if (state) {
        worker_hstate * const hs = worker_hstate_of(state);
        if (hs && hs->io == (IO *)io)
            hs->io = NULL;
    }
    return 0;
}

#ifdef USE_ITHREADS
static int
worker_registry_dup(pTHX_ MAGIC *magic, CLONE_PARAMS *parameters)
{
    PERL_UNUSED_CONTEXT;
    PERL_UNUSED_ARG(parameters);
    magic->mg_ptr = NULL;
    return 0;
}
#endif

static MGVTBL worker_registry_magic = {
    0, 0, 0, 0, worker_registry_free, 0,
#ifdef USE_ITHREADS
    worker_registry_dup,
#else
    0,
#endif
    0
};

static MAGIC *
worker_registry_find(pTHX_ IO *io)
{
    return io ? mg_findext((SV *)io, PERL_MAGIC_ext, &worker_registry_magic) : NULL;
}

/* The state registered on io, or NULL. */
static HV *
worker_registered(pTHX_ IO *io)
{
    MAGIC * const magic = worker_registry_find(aTHX_ io);
    return magic ? (HV *)magic->mg_ptr : NULL;
}

/* Removes a state from the registry, unless another state for its handle
 * has replaced it. */
static void
worker_forget(pTHX_ HV *state, worker_hstate *hs)
{
    if (hs->io) {
        MAGIC * const magic = worker_registry_find(aTHX_ hs->io);
        if (magic && magic->mg_ptr == (char *)state)
            magic->mg_ptr = NULL;
        hs->io = NULL;
    }
}

/* Makes state the one registered on io, replacing any other. */
static void
worker_register(pTHX_ IO *io, HV *state, worker_hstate *hs)
{
    MAGIC *magic = worker_registry_find(aTHX_ io);
    if (!magic) {
        magic = sv_magicext((SV *)io, NULL, PERL_MAGIC_ext,
            &worker_registry_magic, NULL, 0);
#ifdef USE_ITHREADS
        magic->mg_flags |= MGf_DUP;
#endif
    }
    else if (magic->mg_ptr && magic->mg_ptr != (char *)state) {
        worker_hstate * const replaced = worker_hstate_of((HV *)magic->mg_ptr);
        if (replaced && replaced->io == io)
            replaced->io = NULL;
    }
    if (hs->io != io)
        worker_forget(aTHX_ state, hs);
    magic->mg_ptr = (char *)state;
    hs->io = io;
}

/* Removes the state from the registry as it is freed. */
static int
worker_hstate_free(pTHX_ SV *holder, MAGIC *magic)
{
    worker_hstate * const hs = (worker_hstate *)magic->mg_ptr;
    magic->mg_ptr = NULL;
    if (!hs)
        return 0;
    worker_forget(aTHX_ MUTABLE_HV(holder), hs);
    SvREFCNT_dec(hs->key);
    SvREFCNT_dec(hs->handle);
    SvREFCNT_dec(hs->device);
    SvREFCNT_dec(hs->inode);
    SvREFCNT_dec(hs->file);
    SvREFCNT_dec(hs->notification);
    SvREFCNT_dec(hs->reader);
    SvREFCNT_dec(hs->writer);
    Safefree(hs);
    return 0;
}

#ifdef USE_ITHREADS
static int
worker_hstate_dup(pTHX_ MAGIC *magic, CLONE_PARAMS *parameters)
{
    const worker_hstate * const from = (const worker_hstate *)magic->mg_ptr;
    worker_hstate *hs;
    if (!from)
        return 0;
    Newx(hs, 1, worker_hstate);
    *hs = *from;
    hs->key = sv_dup_inc(from->key, parameters);
    hs->handle = sv_dup_inc(from->handle, parameters);
    hs->device = sv_dup_inc(from->device, parameters);
    hs->inode = sv_dup_inc(from->inode, parameters);
    hs->file = sv_dup_inc(from->file, parameters);
    hs->notification = sv_dup_inc(from->notification, parameters);
    hs->reader = sv_dup_inc(from->reader, parameters);
    hs->writer = sv_dup_inc(from->writer, parameters);
    hs->io = NULL;
    magic->mg_ptr = (char *)hs;
    return 0;
}
#endif

/* Gives a state hash its structure. The magic needs no hooks on access,
 * so the hash is not marked magical, and fetches from it keep the plain
 * path. Takes ownership of the SVs it is given; file and notification
 * may be NULL. */
static worker_hstate *
worker_hstate_attach(pTHX_ HV *state, SV *key, SV *handle, IV fd,
                     SV *device, SV *inode, SV *file, SV *notification,
                     U32 flags)
{
    worker_hstate *hs;
    MAGIC *magic;
    Newxz(hs, 1, worker_hstate);
    hs->key = key;
    hs->handle = handle;
    hs->device = device;
    hs->inode = inode;
    hs->file = file ? file : newSV(0);
    hs->notification = notification ? notification : newSV(0);
    hs->fd = fd;
    hs->flags = flags;
    magic = sv_magicext(MUTABLE_SV(state), NULL, PERL_MAGIC_ext,
        &worker_hstate_magic, (const char *)hs, 0);
#ifdef USE_ITHREADS
    magic->mg_flags |= MGf_DUP;
#else
    PERL_UNUSED_VAR(magic);
#endif
    SvRMAGICAL_off(state);
    return hs;
}

static worker_hstate *
worker_hstate_find(pTHX_ SV *ref)
{
    PERL_UNUSED_CONTEXT;
    return SvROK(ref) && SvTYPE(SvRV(ref)) == SVt_PVHV
        ? worker_hstate_of(MUTABLE_HV(SvRV(ref))) : NULL;
}

static worker_hstate *
worker_hstate_get(pTHX_ SV *ref)
{
    worker_hstate * const hs = worker_hstate_find(aTHX_ ref);
    if (!hs)
        PERL_THROW_ERROR_ASYNC_IO_HANDLE_STATE();
    return hs;
}

/* Replaces a claim. A NULL or undefined value releases it. */
static void
worker_hstate_claim(pTHX_ SV **slot, SV *value)
{
    SV * const old = *slot;
    *slot = value && SvOK(value) ? value : NULL;
    if (value && !*slot)
        SvREFCNT_dec(value);
    SvREFCNT_dec(old);
}

/* True if the handle passed its identity check since the last descriptor
 * change the core counted, as _still_verified in Perl decides. */
static bool
worker_still_verified(pTHX_ const worker_hstate *hs)
{
#ifdef PERL_IMPLICIT_SYS
    PERL_UNUSED_ARG(hs);
    return FALSE;
#else
    if (!(hs->flags & WHS_VERIFIED) || hs->verified != PL_fd_generation)
        return FALSE;
    return SvNV(worker_call(aTHX_ WG_NOW, NULL, NULL, NULL, NULL))
        < hs->verified_until;
#endif
}

/* What a stream check established about a handle's descriptor. The facts
 * live in magic on the IO, so they outlast the handle state of a single
 * operation and are freed with the handle. They stay valid while the
 * core's descriptor generation is unchanged, until the same deadline that
 * limits a live state's check. */
typedef struct {
    U32 generation;
    NV until;
    IV fd;
    UV device;
    UV inode;
    bool socket;
} worker_identity;

static MGVTBL worker_identity_magic;

/* Make a device number as stat() reports it. Perl code compares stored
 * identities with stat() results, and where st_dev is signed, as on macOS,
 * a socket can report -1. An unsigned copy of that never compares equal. */
static SV *
worker_device_sv(pTHX_ UV device)
{
#if ST_DEV_SIGN < 0
    return newSViv((IV)device);
#else
    return newSVuv(device);
#endif
}

static IO *
worker_handle_io(pTHX_ SV *handle)
{
    SV *target;
    if (!SvROK(handle))
        return NULL;
    target = SvRV(handle);
    if (SvTYPE(target) == SVt_PVGV)
        return isGV_with_GP(target) ? GvIOp((GV *)target) : NULL;
    return SvTYPE(target) == SVt_PVIO ? (IO *)target : NULL;
}

static worker_identity *
worker_identity_find(pTHX_ IO *io)
{
    MAGIC *magic = io && SvMAGICAL(io)
        ? mg_findext((SV *)io, PERL_MAGIC_ext, &worker_identity_magic) : NULL;
    return magic ? (worker_identity *)magic->mg_ptr : NULL;
}

static bool
worker_step_plain(pTHX_ const worker_hstate *hs)
{
    return !(hs->flags & (WHS_CLOSING | WHS_CLOSED | WHS_TLS | WHS_FILE))
        && worker_still_verified(aTHX_ hs);
}

/* Whether a handle's streams support nonblocking I/O. PerlIO reports a
 * blocking descriptor with EINVAL. */
static bool
worker_streams_capable(pTHX_ PerlIO *input, PerlIO *output)
{
    return (!input || PerlIO_nbio_capabilities(input))
        && (!output || output == input || PerlIO_nbio_capabilities(output));
}

/* Returns the handle state for a stream handle whose identity check still
 * holds, building one from the recorded facts when no operation holds a
 * state. It returns NULL when any check fails, and _state then decides with
 * its full check and reports any error. */
static SV *
worker_known_state(pTHX_ SV *handle)
{
#if defined(USE_PERLIO) && !defined(PERL_IMPLICIT_SYS) && defined(F_GETFL) \
    && defined(F_SETFL) && defined(O_NONBLOCK)
    IO *io;
    worker_identity *facts;
    PerlIO *input, *output, *stream;
    HV *state;
    SV *ref;
    NV now = 0;
    int flags;

    if (sv_isobject(handle) && sv_derived_from(handle, "IO::Socket::SSL"))
        return NULL;
    io = worker_handle_io(aTHX_ handle);
    facts = worker_identity_find(aTHX_ io);
    if (!facts || (SvRMAGICAL(io) && mg_find((SV *)io, PERL_MAGIC_tiedscalar)))
        return NULL;
    input = IoIFP(io);
    output = IoOFP(io);
    stream = input ? input : output;
    if (!stream)
        return NULL;

    /* Confirm the descriptor is the one checked before touching it. A live
     * state carries its own check, which _check repeats on each attempt. */
    state = worker_registered(aTHX_ io);
    if (state) {
        worker_hstate * const live = worker_hstate_of(state);
        if (!live || !worker_step_plain(aTHX_ live))
            return NULL;
    }
    else {
        if (facts->generation != PL_fd_generation || PerlIO_fileno(stream) != facts->fd)
            return NULL;
        now = SvNV(worker_call(aTHX_ WG_NOW, NULL, NULL, NULL, NULL));
        if (!(now < facts->until))
            return NULL;
    }

    /* The layers can change without a descriptor change, so check them on
     * every operation, as _check_layers does. The check also requires
     * nonblocking mode. The mode belongs to the connection, and user code
     * can make it blocking again without changing the descriptor, so when
     * the check finds it blocking, set it as _state does for a new state
     * and check again. */
    if (!worker_streams_capable(aTHX_ input, output)) {
        if (errno != EINVAL)
            return NULL;
        flags = fcntl((int)facts->fd, F_GETFL);
        if (flags < 0 || (flags & O_NONBLOCK)
                || fcntl((int)facts->fd, F_SETFL, flags | O_NONBLOCK) < 0
                || !worker_streams_capable(aTHX_ input, output))
            return NULL;
    }
    if (state)
        return sv_2mortal(newRV_inc(MUTABLE_SV(state)));

    /* The fields match the state _state builds for a socket or pipe. The
     * registry does not hold the state, so it still ends with the
     * operations that use it. */
    state = newHV();
    {
        worker_hstate * const hs = worker_hstate_attach(aTHX_ state,
            newSVuv(PTR2UV(io)), newSVsv(handle), facts->fd,
            worker_device_sv(aTHX_ facts->device), newSVuv(facts->inode), NULL, NULL,
            WHS_VERIFIED | (facts->socket ? WHS_SOCKET : 0));
        hs->verified = PL_fd_generation;
        hs->verified_until = now + 1;
        worker_register(aTHX_ io, state, hs);
    }
    facts->until = now + 1;
    ref = sv_2mortal(newRV_noinc(MUTABLE_SV(state)));
    sv_bless(ref, worker_stash(aTHX_ WS_STASH_STATE));
    return ref;
#else
    PERL_UNUSED_ARG(handle);
    return NULL;
#endif
}

/* An operation a step task runs. Steps read and update it on every turn,
 * so it is a C structure rather than a hash. Perl sees an opaque
 * XPerl::Async::IO::StepOp object, built and read through the XSUBs
 * below. */
#define WOP_DEADLINE     0x0001  /* deadline is set */
#define WOP_CHARACTERS   0x0002  /* the caller asked for characters */
#define WOP_TEXT         0x0004  /* the layers carry characters */
#define WOP_ALL          0x0008  /* write the whole payload */
#define WOP_PROBE        0x0010  /* a zero-time attempt, which never cedes */
#define WOP_CLAIMED      0x0020  /* the direction is claimed */
#define WOP_CEDED        0x0040  /* the last turn gave way to other tasks */
#define WOP_DRAINING     0x0080  /* the payload is in the layers */
#define WOP_PRINT_RESULT 0x0100  /* finish with 1, as print does */

typedef struct {
    SV *state;      /* reference to the handle state */
    SV *operation;  /* the operation's name, for diagnostics */
    SV *bytes;      /* a write's payload, until the layers hold it */
    NV deadline;
    UV length;      /* a read's length */
    UV offset;      /* bytes of the payload written */
    UV progress;    /* bytes or characters the caller has transferred */
    IV remaining;   /* writes left in this turn's burst */
    IV burst;
    U32 flags;
} worker_op;

static int
worker_op_free(pTHX_ SV *holder, MAGIC *magic)
{
    worker_op * const op = (worker_op *)magic->mg_ptr;
    PERL_UNUSED_ARG(holder);
    magic->mg_ptr = NULL;
    if (!op)
        return 0;
    SvREFCNT_dec(op->state);
    SvREFCNT_dec(op->operation);
    SvREFCNT_dec(op->bytes);
    Safefree(op);
    return 0;
}

#ifdef USE_ITHREADS
static int
worker_op_dup(pTHX_ MAGIC *magic, CLONE_PARAMS *parameters)
{
    const worker_op * const from = (const worker_op *)magic->mg_ptr;
    worker_op *op;
    if (!from)
        return 0;
    Newx(op, 1, worker_op);
    *op = *from;
    op->state = sv_dup_inc(from->state, parameters);
    op->operation = sv_dup_inc(from->operation, parameters);
    op->bytes = sv_dup_inc(from->bytes, parameters);
    magic->mg_ptr = (char *)op;
    return 0;
}
#endif

static MGVTBL worker_op_magic = {
    0, 0, 0, 0, worker_op_free, 0,
#ifdef USE_ITHREADS
    worker_op_dup,
#else
    0,
#endif
    0
};

/* Takes ownership of state, operation and bytes. */
static SV *
worker_op_new(pTHX_ SV *state, SV *operation, SV *bytes, U32 flags)
{
    SV * const body = newSV_type(SVt_PVMG);
    SV * const ref = sv_2mortal(newRV_noinc(body));
    MAGIC *magic;
    worker_op *op;
    Newxz(op, 1, worker_op);
    op->state = state;
    op->operation = operation;
    op->bytes = bytes;
    op->flags = flags;
    magic = sv_magicext(body, NULL, PERL_MAGIC_ext, &worker_op_magic, (const char *)op, 0);
#ifdef USE_ITHREADS
    magic->mg_flags |= MGf_DUP;
#else
    PERL_UNUSED_VAR(magic);
#endif
    sv_bless(ref, worker_stash(aTHX_ WS_STASH_OP));
    return ref;
}

static worker_op *
worker_op_get(pTHX_ SV *ref)
{
    if (SvROK(ref) && SvTYPE(SvRV(ref)) >= SVt_PVMG) {
        MAGIC *magic;
        for (magic = SvMAGIC(SvRV(ref)); magic; magic = magic->mg_moremagic)
            if (magic->mg_virtual == &worker_op_magic && magic->mg_ptr)
                return (worker_op *)magic->mg_ptr;
    }
    PERL_THROW_ERROR_ASYNC_IO_STEP_OPERATION();
    NOT_REACHED; /* NOTREACHED */
}

/* A field of a task's structure. Every task has one, since the scheduler
 * core makes them all. */
static SV **
worker_task_field(pTHX_ HV *task, tc_slot_index index)
{
    tc_data * const data = Perl_task_data(aTHX_ task);
    if (!data)
        PERL_THROW_ERROR_ASYNC_TASK_RECORD();
    return &data->slot[index];
}

/* Replaces a task field, freeing the old value at the next FREETMPS as
 * the scheduler core does. */
static void
worker_task_set(pTHX_ HV *task, tc_slot_index index, SV *value)
{
    SV ** const field = worker_task_field(aTHX_ task, index);
    SV * const old = *field;
    *field = value;
    if (old)
        sv_2mortal(old);
}

/* The operation a step task runs. The step holds a reference to it while
 * it runs, since Perl code a step calls could replace the task's op. */
static worker_op *
worker_step_op(pTHX_ HV *task, SV **body)
{
    SV ** const field = worker_task_field(aTHX_ task, TCS_op);
    SV * const ref = *field ? *field : &PL_sv_undef;
    worker_op * const op = worker_op_get(aTHX_ ref);
    *body = sv_2mortal(SvREFCNT_inc_simple_NN(SvRV(ref)));
    return op;
}

/* Turns a plain numeric timeout into a deadline, as _deadline does. Values
 * _deadline would format, reject or treat specially return FALSE, so the
 * Perl path handles them. */
static bool
worker_request_deadline(pTHX_ SV *timeout, worker_op *op, bool *zero)
{
    NV seconds, end;
    *zero = FALSE;
    if (!timeout || (!SvGMAGICAL(timeout) && !SvOK(timeout)))
        return TRUE;
    if (SvGMAGICAL(timeout) || SvROK(timeout) || SvPOK(timeout)
        || !(SvIOK(timeout) || SvNOK(timeout)))
        return FALSE;
    seconds = SvNV(timeout);
    if (!(seconds >= 0) || Perl_signbit(seconds))
        return FALSE;
    end = SvNV(worker_call(aTHX_ WG_NOW, NULL, NULL, NULL, NULL)) + seconds;
    if (end - end != 0)
        return FALSE;
    *zero = seconds == 0;
    op->deadline = end;
    op->flags |= WOP_DEADLINE;
    return TRUE;
}

/* Registers a step task running the named step on the operation. */
static SV *
worker_step_task(pTHX_ worker_gv_index step, SV *op_ref)
{
    CV * const step_cv = GvCV(worker_gv(aTHX_ step));
    if (!step_cv)
        return NULL;
    return worker_call(aTHX_ WG_NEW_STEP,
        sv_2mortal(newRV_inc(MUTABLE_SV(step_cv))), op_ref, NULL, NULL);
}

/* Readiness waits need the signal guard where SIGPIPE exists, as
 * _steppable decides. */
#if defined(SIGPIPE) && !(defined(XPERL_WORKER_SUPPORTED) && defined(XPERL_HAVE_SIGPIPE_GUARD))
#  define WORKER_STEPPABLE 0
#else
#  define WORKER_STEPPABLE 1
#endif

/* Starts a read as _read_request and _read_task do, for a plain length and
 * timeout on a stream handle whose identity check still holds. Returns NULL
 * for anything else, and the Perl path then validates and reports. */
static SV *
worker_read_request(pTHX_ SV *handle, SV *length, SV *timeout, bool characters)
{
    SV *state, *op_ref;
    worker_op *op;
    bool zero;
    IV bytes;

    if (!WORKER_STEPPABLE || SvGMAGICAL(length) || SvROK(length) || SvPOK(length)
        || !SvIOK(length) || SvIsUV(length))
        return NULL;
    bytes = SvIVX(length);
    if (bytes < 0 || bytes > 0x7fffffff)
        return NULL;
    if (!(state = worker_known_state(aTHX_ handle)))
        return NULL;

    op_ref = worker_op_new(aTHX_ newSVsv(state), newSVpvs("read"), NULL,
        characters ? WOP_CHARACTERS : 0);
    op = worker_op_get(aTHX_ op_ref);
    op->length = (UV)bytes;
    if (!worker_request_deadline(aTHX_ timeout, op, &zero))
        return NULL;
    return worker_step_task(aTHX_ WG_READ_STEP, op_ref);
}

/* Starts a write as _write_request and _write_task do, under the same
 * conditions as worker_read_request. */
static SV *
worker_write_request(pTHX_ SV *handle, SV *payload, SV *timeout, bool all, bool characters)
{
    SV *state, *bytes, *burst, *op_ref;
    CV *burst_cv;
    IO *io;
    worker_op *op;
    bool zero, text = FALSE;

    if (!WORKER_STEPPABLE || SvGMAGICAL(payload) || SvROK(payload) || !SvOK(payload))
        return NULL;
    burst_cv = worker_cv(aTHX_ WG_WRITE_BURST);
    burst = burst_cv ? cv_const_sv(burst_cv) : NULL;
    if (!burst || !(state = worker_known_state(aTHX_ handle)))
        return NULL;

    /* A character write to a handle whose output layer decodes UTF-8 sends
     * the string's UTF-8 form, as _text_mode decides. */
#ifdef USE_PERLIO
    io = worker_handle_io(aTHX_ handle);
    if (characters) {
        PerlIO * const output = io ? IoOFP(io) : NULL;
        if (!output)
            return NULL;
        text = (PerlIOBase(output)->flags & PERLIO_F_UTF8) != 0;
    }
#else
    PERL_UNUSED_VAR(io);
    return NULL;
#endif
    bytes = newSVsv(payload);
    op_ref = worker_op_new(aTHX_ newSVsv(state), newSVpvs("write"), bytes,
        (all ? WOP_ALL : 0) | (text ? WOP_TEXT : 0));
    if (text) {
        sv_utf8_upgrade(bytes);
        sv_utf8_encode(bytes);
    }
    else if (!sv_utf8_downgrade(bytes, TRUE))
        return NULL;
    op = worker_op_get(aTHX_ op_ref);
    if (!worker_request_deadline(aTHX_ timeout, op, &zero))
        return NULL;
    if (zero)
        op->flags |= WOP_PROBE;
    op->burst = op->remaining = SvIV(burst);
    return worker_step_task(aTHX_ WG_WRITE_STEP, op_ref);
}

/* Passes a request on to the Perl implementation the XSUB replaced, with
 * its original arguments and context. */
static I32
worker_request_pp(pTHX_ const char *name, SV **mark, SV **last)
{
    PUSHMARK(mark);
    PL_stack_sp = last;
    return call_pv(name, GIMME_V);
}

static void
worker_step_check(pTHX_ SV *state_ref, const worker_hstate *hs, SV *operation, UV progress)
{
    if (!worker_step_plain(aTHX_ hs))
        (void)worker_call(aTHX_ WG_CHECK, state_ref, operation,
            sv_2mortal(newSVuv(progress)), NULL);
}

/* Claims the direction for the task, as _claim does. The claim is a weak
 * reference, so it lapses when the task settles or is freed. */
static void
worker_step_claim(pTHX_ SV *task_ref, worker_hstate *hs, worker_key_index direction)
{
    SV ** const slot = direction == WK_reader ? &hs->reader : &hs->writer;
    SV * const held = *slot;
    bool busy = held && SvTRUE(held);
    SV *claim;
    if (busy && SvROK(held) && SvTYPE(SvRV(held)) == SVt_PVHV)
    {
        const tc_data * const data = Perl_task_data(aTHX_ MUTABLE_HV(SvRV(held)));
        busy = !data || data->state < 2;
    }
    if (busy || !worker_step_plain(aTHX_ hs)) {
        (void)worker_call(aTHX_ WG_STEP_CLAIM, task_ref,
            sv_mortalcopy(worker_key(aTHX_ direction)), NULL, NULL);
        return;
    }
    claim = newRV_inc(SvRV(task_ref));
    sv_rvweaken(claim);
    worker_hstate_claim(aTHX_ slot, claim);
}

/* Parks the task on the readiness the layer stack asked for, as
 * _step_park does. The deadline covers the whole operation. */
static void
worker_step_park(pTHX_ HV *task, const worker_op *op, SV *op_body,
                 const worker_hstate *hs, const PerlIO_nbio_result *result)
{
    HV *io;
    AV *closed;
    SV * const done = sv_2mortal(newSVuv(op->progress));
    if (result->fd != hs->fd || !result->events
        || (result->events & ~3)) {
        (void)worker_call(aTHX_ WG_STEP_INVALID_WAIT, op->operation, done,
            NULL, NULL);
        return;
    }
    io = newHV();
    WS_STORE(io, handle, newSVsv(hs->handle));
    WS_STORE(io, fd, newSViv(result->fd));
    WS_STORE(io, interest, newSVuv(result->events));
    WS_STORE(io, device, newSVsv(hs->device));
    WS_STORE(io, inode, newSVsv(hs->inode));
    closed = newAV();
    av_push(closed, newRV_inc(MUTABLE_SV(worker_cv(aTHX_ WG_STEP_CLOSED_ERROR))));
    av_push(closed, newRV_inc(op_body));
    av_push(closed, newSVuv(op->progress));
    WS_STORE(io, closed_error, newRV_noinc(MUTABLE_SV(closed)));
    if (op->flags & WOP_DEADLINE) {
        SV * const timeout = worker_call(aTHX_ WG_TIMEOUT_ERROR,
            op->operation, done, NULL, NULL);
        WS_STORE(io, timeout_error, newSVsv(timeout));
        worker_task_set(aTHX_ task, TCS_deadline, newSVnv(op->deadline));
        worker_task_set(aTHX_ task, TCS_timeout_error, newSVsv(timeout));
    }
    else
        WS_STORE(io, timeout_error, newSV(0));
    worker_task_set(aTHX_ task, TCS_io, newRV_noinc(MUTABLE_SV(io)));
}

/* The step's own deadline check before it gives way or resumes. */
static void
worker_step_deadline(pTHX_ const worker_op *op)
{
    if ((op->flags & WOP_DEADLINE)
        && SvNV(worker_call(aTHX_ WG_NOW, NULL, NULL, NULL, NULL)) >= op->deadline)
        (void)worker_call(aTHX_ WG_STEP_TIMEOUT, op->operation,
            sv_2mortal(newSVuv(op->progress)), NULL, NULL);
}

/* Raises the general path's exception for a failed attempt. */
static void
worker_step_failure(pTHX_ SV *operation, int status, int error, UV progress)
{
    (void)worker_call(aTHX_ WG_STEP_FAILURE, operation,
        sv_2mortal(newSViv(status)), sv_2mortal(newSViv(error)),
        sv_2mortal(newSVuv(progress)));
}

#if defined(XPERL_WORKER_SUPPORTED) && defined(XPERL_HAVE_SIGPIPE_GUARD)
/* Holds SIGPIPE for one attempt, as _sigpipe_guard does, without an
 * object. A write to a closed pipe then fails with EPIPE instead of
 * killing the process. A read holds it only when it can flush output,
 * as worker_read_may_write decides. The caller clears raised after an
 * attempt that failed with no error, since only a failed write raises
 * SIGPIPE, and the release then has nothing to discard. */
typedef struct {
    sigset_t pipe;
    bool unblock, pending, active, raised;
} worker_pipe_hold;

static void
worker_pipe_release(pTHX_ void *data)
{
    worker_pipe_hold *hold = (worker_pipe_hold *)data;
    int saved = errno;
    PERL_UNUSED_CONTEXT;
    if (!hold->active)
        return;
    hold->active = FALSE;
    if (!hold->pending && hold->raised) {
        struct timespec zero = {0, 0};
        int result;
        do { result = sigtimedwait(&hold->pipe, NULL, &zero); }
        while (result < 0 && errno == EINTR);
    }
    if (hold->unblock)
        pthread_sigmask(SIG_UNBLOCK, &hold->pipe, NULL);
    errno = saved;
}

/* Registers the release on the save stack, so an exception from a layer
 * still restores the mask. The caller owns the ENTER and LEAVE. */
static bool
worker_pipe_acquire(pTHX_ worker_pipe_hold *hold)
{
    sigset_t previous, pending;
    int error;
    sigemptyset(&hold->pipe);
    sigaddset(&hold->pipe, SIGPIPE);
    hold->active = FALSE;
    error = pthread_sigmask(SIG_BLOCK, &hold->pipe, &previous);
    if (error)
        return FALSE;
    hold->unblock = !sigismember(&previous, SIGPIPE);
    hold->active = TRUE;
    hold->pending = TRUE;
    hold->raised = TRUE;
    SAVEDESTRUCTOR_X(worker_pipe_release, hold);
    if (sigpending(&pending) < 0)
        return FALSE;
    hold->pending = sigismember(&pending, SIGPIPE) != 0;
    return TRUE;
}
#else
/* Steps run without a SIGPIPE guard only where there is no SIGPIPE. */
typedef struct { bool active, raised; } worker_pipe_hold;

static bool
worker_pipe_acquire(pTHX_ worker_pipe_hold *hold)
{
    PERL_UNUSED_CONTEXT;
    hold->active = FALSE;
    return TRUE;
}
#endif

/* Whether a read from stream can write. Filling a buffer first flushes
 * output the same layers still hold, and on a terminal flushes every
 * line-buffered handle, either of which can raise SIGPIPE. */
static bool
worker_read_may_write(pTHX_ PerlIO *stream)
{
    PerlIO *layer;
    for (layer = stream; PerlIOValid(layer); layer = PerlIONext(layer))
        if (PerlIOBase(layer)->flags & (PERLIO_F_WRBUF | PERLIO_F_TTY))
            return TRUE;
    return FALSE;
}
#endif

MODULE = XPerl::Async::IO::Worker    PACKAGE = XPerl::Async::IO::Worker
PROTOTYPES: DISABLE

bool
_perlio_raw_safe(SV *handle)
  CODE:
#ifdef USE_PERLIO
    IO *io = sv_2io(handle);
    RETVAL = io && worker_perlio_raw_safe(aTHX_ IoIFP(io))
        && worker_perlio_raw_safe(aTHX_ IoOFP(io));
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

void
_remember_identity(SV *handle, IV fd, UV device, UV inode, bool socket, NV until)
  CODE:
#ifdef PERL_IMPLICIT_SYS
    PERL_UNUSED_ARG(handle);
    PERL_UNUSED_ARG(fd);
    PERL_UNUSED_ARG(device);
    PERL_UNUSED_ARG(inode);
    PERL_UNUSED_ARG(socket);
    PERL_UNUSED_ARG(until);
#else
    IO *io = worker_handle_io(aTHX_ handle);
    worker_identity facts;
    worker_identity *stored;
    if (!io)
        XSRETURN_EMPTY;
    facts.generation = PL_fd_generation;
    facts.until = until;
    facts.fd = fd;
    facts.device = device;
    facts.inode = inode;
    facts.socket = socket;
    stored = worker_identity_find(aTHX_ io);
    /* The magic owns a copy of the structure and frees it with the IO. */
    if (stored)
        Copy(&facts, stored, 1, worker_identity);
    else
        (void)sv_magicext((SV *)io, NULL, PERL_MAGIC_ext, &worker_identity_magic,
            (const char *)&facts, sizeof(facts));
#endif

SV *
_known_state(SV *handle)
  CODE:
    RETVAL = worker_known_state(aTHX_ handle);
    if (!RETVAL)
        XSRETURN_UNDEF;
    SvREFCNT_inc_simple_void_NN(RETVAL);
  OUTPUT:
    RETVAL

void
_request_read(...)
  ALIAS:
    _request_read_bytes = 1
  PPCODE:
    {
        SV *task = NULL;
        I32 count;
        if (items == 3 || items == 4)
            task = worker_read_request(aTHX_ ST(1), ST(2), items == 4 ? ST(3) : NULL, ix == 0);
        if (task) {
            ST(0) = task;
            XSRETURN(1);
        }
        count = worker_request_pp(aTHX_ ix == 0 ? "XPerl::Async::IO::_pp_read"
            : "XPerl::Async::IO::_pp_read_bytes", &ST(0) - 1, &ST(items - 1));
        XSRETURN(count);
    }

void
_request_write(...)
  ALIAS:
    _request_write_all = 1
    _request_write_bytes = 2
    _request_write_all_bytes = 3
  PPCODE:
    {
        static const char * const fallback[] = {
            "XPerl::Async::IO::_pp_write", "XPerl::Async::IO::_pp_write_all",
            "XPerl::Async::IO::_pp_write_bytes", "XPerl::Async::IO::_pp_write_all_bytes",
        };
        SV *task = NULL;
        I32 count;
        if (items == 3 || items == 4)
            task = worker_write_request(aTHX_ ST(1), ST(2), items == 4 ? ST(3) : NULL,
                ix & 1, ix < 2);
        if (task) {
            ST(0) = task;
            XSRETURN(1);
        }
        count = worker_request_pp(aTHX_ fallback[ix], &ST(0) - 1, &ST(items - 1));
        XSRETURN(count);
    }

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

void
_read_step(SV *task_ref)
  PPCODE:
    /* The C form of XPerl::Async::IO::_read_step. Returns (0, $data) to
     * finish or (1) after parking. */
#ifdef USE_PERLIO
    HV * const task = MUTABLE_HV(SvRV(task_ref));
    SV *op_body;
    worker_op * const op = worker_step_op(aTHX_ task, &op_body);
    SV * const state_ref = op->state;
    worker_hstate * const hs = worker_hstate_get(aTHX_ state_ref);
    SV * const operation = op->operation;
    PerlIO_nbio_result result;
    worker_pipe_hold hold;
    PerlIO *stream;
    IO *io;
    SV *buffer;
    UV length;
    int status;
    if (!(op->flags & WOP_CLAIMED)) {
        worker_step_claim(aTHX_ task_ref, hs, WK_reader);
        io = sv_2io(hs->handle);
        op->flags |= WOP_CLAIMED;
        if ((op->flags & WOP_CHARACTERS) && io && IoIFP(io) && PerlIO_isutf8(IoIFP(io)))
            op->flags |= WOP_TEXT;
    }
    length = op->length;
    if (!length) {
        worker_hstate_claim(aTHX_ &hs->reader, NULL);
        EXTEND(SP, 2);
        mPUSHi(0);
        mPUSHp("", 0);
        XSRETURN(2);
    }
    worker_step_check(aTHX_ state_ref, hs, operation, 0);
    io = sv_2io(hs->handle);
    stream = io ? IoIFP(io) : NULL;
    if (length > 65536)
        length = 65536;
    buffer = sv_2mortal(newSV(length + 1));
    ENTER;
    hold.active = FALSE;
    if (PerlIOValid(stream) && worker_read_may_write(aTHX_ stream)
            && !worker_pipe_acquire(aTHX_ &hold))
        (void)worker_call(aTHX_ WG_STEP_OS_ERROR, operation,
            sv_2mortal(newSViv(errno)), sv_2mortal(newSVuv(0)), NULL);
    if (!PerlIOValid(stream)) {
        Zero(&result, 1, PerlIO_nbio_result);
        result.fd = -1;
        result.error = EBADF;
        status = PERLIO_NBIO_ERROR;
    }
    else if (op->flags & WOP_TEXT)
        status = PerlIO_nbio_read_sv(stream, buffer, length, &result);
    else {
        SvPOK_on(buffer);
        status = PerlIO_nbio_read(stream, SvPVX(buffer), length, &result);
        SvCUR_set(buffer, result.transferred);
        *SvEND(buffer) = '\0';
    }
    hold.raised = result.error != 0;
    LEAVE;
    /* Deliver consumed input before surfacing a retained stream error on
     * the next read. The result cannot carry both. */
    if (result.transferred) {
        if (io && !(IoFLAGS(io) & IOf_UNTAINT))
            SvTAINTED_on(buffer);
        worker_hstate_claim(aTHX_ &hs->reader, NULL);
        EXTEND(SP, 2);
        mPUSHi(0);
        PUSHs(buffer);
        XSRETURN(2);
    }
    if (status == PERLIO_NBIO_EOF) {
        STRLEN name_length;
        const char * const name = SvPV_const(operation, name_length);
        bool getc = name_length == 4 && memEQ(name, "getc", 4);
        worker_hstate_claim(aTHX_ &hs->reader, NULL);
        EXTEND(SP, 2);
        mPUSHi(0);
        if (getc)
            PUSHs(&PL_sv_undef);
        else
            mPUSHp("", 0);
        XSRETURN(2);
    }
    if (status != PERLIO_NBIO_WAIT)
        worker_step_failure(aTHX_ operation, status, result.error, 0);
    worker_step_check(aTHX_ state_ref, hs, operation, 0);
    worker_step_park(aTHX_ task, op, op_body, hs, &result);
    mXPUSHi(1);
    XSRETURN(1);
#else
    PERL_UNUSED_ARG(task_ref);
    XSRETURN_EMPTY;
#endif

void
_write_step(SV *task_ref)
  PPCODE:
    /* The C form of XPerl::Async::IO::_write_step. Returns (0, $result)
     * to finish, (1) after parking or (2) to let other tasks run. */
#ifdef USE_PERLIO
    HV * const task = MUTABLE_HV(SvRV(task_ref));
    SV *op_body;
    worker_op * const op = worker_step_op(aTHX_ task, &op_body);
    SV * const state_ref = op->state;
    worker_hstate * const hs = worker_hstate_get(aTHX_ state_ref);
    SV * const operation = op->operation;
    const bool text = (op->flags & WOP_TEXT) != 0;
    PerlIO_nbio_result result;
    worker_pipe_hold hold;
    int status;
    if (!(op->flags & WOP_CLAIMED)) {
        worker_step_claim(aTHX_ task_ref, hs, WK_writer);
        op->flags |= WOP_CLAIMED;
    }
    if (op->flags & WOP_CEDED) {
        op->flags &= ~WOP_CEDED;
        worker_step_deadline(aTHX_ op);
    }
    if (!(op->flags & WOP_DRAINING)) {
        STRLEN length;
        const char * const bytes = op->bytes ? SvPV_const(op->bytes, length) : "";
        if (!op->bytes)
            length = 0;
        while (op->offset < length) {
            const UV offset = op->offset;
            Size_t count = length - offset;
            IO *io;
            PerlIO *stream;
            /* A writable peer can take a large payload without a readiness
             * wait. Each turn writes a bounded burst, then lets other
             * tasks run, unless the caller asked for a zero-time attempt. */
            if (!op->remaining && !(op->flags & WOP_PROBE)) {
                worker_step_deadline(aTHX_ op);
                op->remaining = op->burst;
                op->flags |= WOP_CEDED;
                mXPUSHi(2);
                XSRETURN(1);
            }
            worker_step_check(aTHX_ state_ref, hs, operation, op->progress);
            --op->remaining;
            if (text) {
                /* Hand the layers whole characters, so progress is exact. */
                const char *p = bytes + offset;
                const char * const end = p + (count > PERLIO_NBIO_MAX ? PERLIO_NBIO_MAX : count);
                while (p < end && UTF8SKIP(p) <= (Size_t)(end - p))
                    p += UTF8SKIP(p);
                count = p - (bytes + offset);
            }
            io = sv_2io(hs->handle);
            stream = io ? IoOFP(io) : NULL;
            ENTER;
            if (!worker_pipe_acquire(aTHX_ &hold))
                (void)worker_call(aTHX_ WG_STEP_OS_ERROR, operation,
                    sv_2mortal(newSViv(errno)), sv_2mortal(newSVuv(op->progress)), NULL);
            if (!PerlIOValid(stream)) {
                Zero(&result, 1, PerlIO_nbio_result);
                result.fd = -1;
                result.error = EBADF;
                status = PERLIO_NBIO_ERROR;
            }
            else
                status = PerlIO_nbio_write(stream, bytes + offset, count, &result);
            hold.raised = result.error != 0;
            LEAVE;
            op->offset = offset + result.transferred;
            op->progress += text
                ? utf8_length((const U8 *)bytes + offset,
                              (const U8 *)bytes + offset + result.transferred)
                : result.transferred;
            if (status < 0)
                worker_step_failure(aTHX_ operation, status, result.error, op->progress);
            if (result.transferred) {
                if (!(op->flags & WOP_ALL))
                    break;
                continue;
            }
            op->remaining = op->burst;
            worker_step_check(aTHX_ state_ref, hs, operation, op->progress);
            worker_step_park(aTHX_ task, op, op_body, hs, &result);
            mXPUSHi(1);
            XSRETURN(1);
        }
        op->flags |= WOP_DRAINING;
        /* The layers hold the rest, so drop our copy of the payload. */
        SvREFCNT_dec(op->bytes);
        op->bytes = NULL;
    }
    /* Every write is drained through the layers before the task finishes. */
    if (op->offset) {
        IO *io;
        PerlIO *stream;
        worker_step_check(aTHX_ state_ref, hs, operation, op->progress);
        io = sv_2io(hs->handle);
        stream = io ? IoOFP(io) : NULL;
        ENTER;
        if (!worker_pipe_acquire(aTHX_ &hold))
            (void)worker_call(aTHX_ WG_STEP_OS_ERROR, operation,
                sv_2mortal(newSViv(errno)), sv_2mortal(newSVuv(op->progress)), NULL);
        if (!PerlIOValid(stream)) {
            Zero(&result, 1, PerlIO_nbio_result);
            result.fd = -1;
            result.error = EBADF;
            status = PERLIO_NBIO_ERROR;
        }
        else
            status = PerlIO_nbio_flush(stream, &result);
        hold.raised = result.error != 0;
        LEAVE;
        if (status != PERLIO_NBIO_DONE) {
            if (status < 0)
                worker_step_failure(aTHX_ operation, status, result.error, op->progress);
            worker_step_check(aTHX_ state_ref, hs, operation, op->progress);
            worker_step_park(aTHX_ task, op, op_body, hs, &result);
            mXPUSHi(1);
            XSRETURN(1);
        }
    }
    worker_hstate_claim(aTHX_ &hs->writer, NULL);
    EXTEND(SP, 2);
    mPUSHi(0);
    if (op->flags & WOP_PRINT_RESULT)
        mPUSHi(1);
    else
        mPUSHu(op->progress);
    XSRETURN(2);
#else
    PERL_UNUSED_ARG(task_ref);
    XSRETURN_EMPTY;
#endif

bool
_sigpipe_available()
  CODE:
#if defined(XPERL_WORKER_SUPPORTED) && defined(XPERL_HAVE_SIGPIPE_GUARD)
    RETVAL = TRUE;
#elif defined(WIN32)
    /* Windows reports broken pipes and connections as write errors. It
     * never raises SIGPIPE for them, so the guard has nothing to hold. */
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
#elif defined(WIN32)
    RETVAL = newRV_noinc(newSV(0));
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
    MY_CXT.prefer_thread = FALSE;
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
        MY_CXT.prefer_thread = FALSE;
        Zero(MY_CXT.gvs, WORKER_GV_COUNT, GV *);
        Zero(MY_CXT.keys, WORKER_KEY_COUNT, SV *);
        Zero(MY_CXT.stashes, WORKER_STASH_COUNT, HV *);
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
        && operation != XW_FSTAT && operation != XW_TEST_WAIT
        && operation != XW_TEST_HOLD) {
        SETERRNO(EINVAL, 0);
        XSRETURN_UNDEF;
    }
    if ((operation == XW_TEST_WAIT || operation == XW_TEST_HOLD) && length != 1) {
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

UV
_submit_file_adopt(int fd, int flags, IV position, NV timeout = -1)
  CODE:
#if defined(XPERL_WORKER_SUPPORTED) && defined(USE_PERLIO)
    /* Takes a descriptor from _adopt_descriptor. The job owns it once this
     * returns a request; on failure it stays the caller's to close. The
     * file's position is the original handle's, passed in. */
    double deadline;
    if (fd < 0) { SETERRNO(EBADF, 0); XSRETURN_UNDEF; }
    if (!xw_make_deadline((double)timeout, &deadline)) XSRETURN_UNDEF;
    struct xw_pool *pool = worker_pool(aTHX_ TRUE, 0);
    if (!pool) XSRETURN_UNDEF;
    struct xw_job *job = worker_prepare(aTHX_ pool, XW_OPEN, position, 0, &PL_sv_undef, NULL);
    if (!job) XSRETURN_UNDEF;
    job->fd = fd;
    job->flags = flags;
    job->deadline = deadline;
    RETVAL = (UV)xw_submit(pool, job);
#else
    PERL_UNUSED_ARG(fd);
    PERL_UNUSED_ARG(flags);
    PERL_UNUSED_ARG(position);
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
_release_input(SV *handle)
  CODE:
    /* Prepares an ordinary handle for adoption, whose copy starts at the
     * descriptor's offset. Returns false while output waits in a buffer,
     * since writing it would block. Otherwise flushes the input side,
     * which gives back read-ahead and the undecoded bytes of an encoding
     * layer by moving the offset to the logical position, and returns
     * true. Returns undef with errno set if that fails. */
    IO *io = sv_2io(handle);
    PerlIO *stream;
    int pass;
    for (pass = 0; pass < 2; pass++) {
        stream = io ? (pass ? IoOFP(io) : IoIFP(io)) : NULL;
        for (; PerlIOValid(stream); stream = PerlIONext(stream))
            if (PerlIOBase(stream)->flags & PERLIO_F_WRBUF)
                XSRETURN_NO;
    }
    /* PerlIO_flush flushes one layer. A layer that gives input back
     * unreads it into the layer below, so flush from the top down until
     * the bottom layer has moved the offset. */
    for (stream = io ? IoIFP(io) : NULL; PerlIOValid(stream); stream = PerlIONext(stream))
        if (PerlIO_flush(stream) != 0)
            XSRETURN_UNDEF;
    RETVAL = &PL_sv_yes;
  OUTPUT:
    RETVAL

int
_adopt_descriptor(int fd)
  CODE:
    /* Returns a descriptor for adopting the regular file open on fd. A
     * duplicate would share the file offset and status flags with the
     * original handle, so appending through the copy or duplicating it
     * again would move the original's position. Where the system can
     * reopen the file through /proc, the copy gets its own open file
     * description instead, checked to be the same file. */
    RETVAL = -1;
#if defined(XPERL_WORKER_SUPPORTED) && defined(USE_PERLIO)
#  if defined(__linux__) && defined(F_GETFL)
    {
        char path[64];
        struct stat original, reopened;
        const int status = fcntl(fd, F_GETFL);
        if (status >= 0 && fstat(fd, &original) == 0) {
            int flags = status & (O_ACCMODE | O_APPEND);
#    ifdef O_CLOEXEC
            flags |= O_CLOEXEC;
#    endif
            (void)snprintf(path, sizeof(path), "/proc/self/fd/%d", fd);
            RETVAL = open(path, flags);
            if (RETVAL >= 0 && (fstat(RETVAL, &reopened) != 0
                    || reopened.st_dev != original.st_dev
                    || reopened.st_ino != original.st_ino
                    || fcntl(RETVAL, F_SETFD, FD_CLOEXEC) < 0)) {
                close(RETVAL);
                RETVAL = -1;
            }
        }
    }
#  endif
    if (RETVAL < 0)
        RETVAL = xw_dup_cloexec(fd);
    if (RETVAL < 0)
        XSRETURN_UNDEF;
#else
    PERL_UNUSED_ARG(fd);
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
    (void)hv_stores(info, "mode", newSVpv(state->pool && state->pool->uv ? "libuv" : "thread", 0));
    if (state->pool) {
        UV holding;
        pthread_mutex_lock(state->pool->lock);
        holding = (UV)state->pool->holding;
        pthread_mutex_unlock(state->pool->lock);
        (void)hv_stores(info, "holding", newSVuv(holding));
    }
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

bool
_file_hold(SV *handle, int fd)
  CODE:
#if defined(XPERL_WORKER_SUPPORTED) && defined(USE_PERLIO)
    /* A test hook: the file's next job first blocks reading one byte from a
     * duplicate of fd, as an operation on a hung file system would. */
    PerlIO *stream = worker_file_find(aTHX_ handle);
    worker_file_state *state = stream ? PerlIOSelf(stream, worker_file_layer)->state : NULL;
    RETVAL = FALSE;
    if (state && worker_file_owned(aTHX_ state) && state->hold < 0) {
        state->hold = xw_dup_cloexec(fd);
        RETVAL = state->hold >= 0;
    }
#else
    PERL_UNUSED_ARG(handle);
    PERL_UNUSED_ARG(fd);
    RETVAL = FALSE;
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
            av_push(info, worker_device_sv(aTHX_ (UV)job->info.st_dev));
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

bool
_prefer_thread(bool prefer)
  CODE:
    dMY_CXT;
    /* A test hook: services created later in this interpreter use their
     * own thread even when libuv's pool is available. */
    RETVAL = worker_owned(aTHX) && !MY_CXT.pools[0] && !MY_CXT.pools[1];
    if (RETVAL) MY_CXT.prefer_thread = prefer;
  OUTPUT:
    RETVAL

SV *
_debug_state(service = 0)
    int service
  CODE:
#ifdef XPERL_WORKER_SUPPORTED
    struct xw_pool *pool = worker_pool(aTHX_ FALSE, service);
    if (!pool) XSRETURN_UNDEF;
    UV queued, outstanding, retained, active, running, holding;
    pthread_mutex_lock(pool->lock);
    queued = (UV)pool->queued;
    running = pool->uv ? (UV)pool->running_count : pool->active ? 1 : 0;
    holding = (UV)pool->holding;
    outstanding = (UV)pool->outstanding;
    retained = (UV)pool->retained_bytes;
    active = pool->active ? (UV)pool->active->id : 0;
    pthread_mutex_unlock(pool->lock);
    HV *state = newHV();
    hv_stores(state, "queued", newSVuv(queued));
    hv_stores(state, "outstanding", newSVuv(outstanding));
    hv_stores(state, "bytes", newSVuv(retained));
    hv_stores(state, "active", newSVuv(active));
    hv_stores(state, "running", newSVuv(running));
    hv_stores(state, "holding", newSVuv(holding));
    hv_stores(state, "limit", newSVuv(pool->uv ? (UV)pool->running_limit : 1));
    hv_stores(state, "mode", newSVpv(pool->uv ? "libuv" : "thread", 0));
    RETVAL = newRV_noinc(MUTABLE_SV(state));
#else
    PERL_UNUSED_ARG(service);
    XSRETURN_UNDEF;
#endif
  OUTPUT:
    RETVAL

void
_read_op(SV *state, UV length, SV *deadline, bool characters, SV *operation)
  PPCODE:
    /* The operation _read_task gives its step task. */
    SV * const ref = worker_op_new(aTHX_ newSVsv(state), newSVsv(operation), NULL,
        characters ? WOP_CHARACTERS : 0);
    worker_op * const op = worker_op_get(aTHX_ ref);
    op->length = length;
    if (SvOK(deadline)) {
        op->deadline = SvNV(deadline);
        op->flags |= WOP_DEADLINE;
    }
    PUSHs(ref);

void
_write_op(SV *state, SV *bytes, SV *deadline, bool all, bool probe, bool text, SV *operation, IV burst, bool print_result)
  PPCODE:
    /* The operation _write_task gives its step task. */
    SV * const ref = worker_op_new(aTHX_ newSVsv(state), newSVsv(operation),
        newSVsv(bytes), (all ? WOP_ALL : 0) | (probe ? WOP_PROBE : 0)
        | (text ? WOP_TEXT : 0) | (print_result ? WOP_PRINT_RESULT : 0));
    worker_op * const op = worker_op_get(aTHX_ ref);
    if (SvOK(deadline)) {
        op->deadline = SvNV(deadline);
        op->flags |= WOP_DEADLINE;
    }
    op->burst = op->remaining = burst;
    PUSHs(ref);

SV *
_registered_state(SV *io_ref)
  CODE:
    /* The live state for an IO, as %XPerl::Async::IO::handles gives it
     * without the extension. */
    HV *state;
    if (!SvROK(io_ref) || SvTYPE(SvRV(io_ref)) != SVt_PVIO)
        PERL_THROW_ERROR_ASYNC_IO_HANDLE_STATE();
    state = worker_registered(aTHX_ (IO *)SvRV(io_ref));
    if (!state)
        XSRETURN_UNDEF;
    RETVAL = newRV_inc(MUTABLE_SV(state));
  OUTPUT:
    RETVAL

void
_register_state(SV *io_ref, SV *state_ref)
  CODE:
    worker_hstate * const hs = worker_hstate_get(aTHX_ state_ref);
    if (!SvROK(io_ref) || SvTYPE(SvRV(io_ref)) != SVt_PVIO)
        PERL_THROW_ERROR_ASYNC_IO_HANDLE_STATE();
    worker_register(aTHX_ (IO *)SvRV(io_ref), MUTABLE_HV(SvRV(state_ref)), hs);

void
_forget_state(SV *state_ref)
  CODE:
    /* A closed state leaves the registry before it is freed, so the next
     * operation on the handle checks it afresh. */
    worker_hstate * const hs = worker_hstate_get(aTHX_ state_ref);
    worker_forget(aTHX_ MUTABLE_HV(SvRV(state_ref)), hs);

void
_new_state(SV *fields)
  PPCODE:
    /* Blesses the hash _state built into a handle state, moving its fields
     * into the structure the steps read. */
    HV *state;
    SV *ref, *file;
    U32 flags;
    if (!SvROK(fields) || SvTYPE(SvRV(fields)) != SVt_PVHV || SvOBJECT(SvRV(fields)))
        PERL_THROW_ERROR_ASYNC_IO_HANDLE_STATE();
    state = MUTABLE_HV(SvRV(fields));
    file = worker_take(aTHX_ state, WK(file));
    flags = (SvTRUE(file) ? WHS_FILE : 0);
    {
        SV * const socket = worker_take(aTHX_ state, WK(socket));
        if (SvTRUE(socket))
            flags |= WHS_SOCKET;
        SvREFCNT_dec_NN(socket);
    }
    {
        SV * const fd = worker_take(aTHX_ state, WK(fd));
        const IV number = SvIV(fd);
        SvREFCNT_dec_NN(fd);
        (void)worker_hstate_attach(aTHX_ state, worker_take(aTHX_ state, WK(key)),
            worker_take(aTHX_ state, WK(handle)), number,
            worker_take(aTHX_ state, WK(device)), worker_take(aTHX_ state, WK(inode)),
            file, worker_take(aTHX_ state, WK(notification_fd)), flags);
    }
    ref = sv_2mortal(newRV_inc(MUTABLE_SV(state)));
    sv_bless(ref, worker_stash(aTHX_ WS_STASH_STATE));
    PUSHs(ref);

MODULE = XPerl::Async::IO::Worker    PACKAGE = XPerl::Async::IO::Worker::HandleState

# XPerl::Async::IO aliases these into XPerl::Async::IO::HandleState when its
# states use this structure. Defining them there directly would let a late
# load, for another service, replace the accessors of plain hash states.


SV *
closed(SV *self)
  ALIAS:
    closing = 1
    tls = 2
    reader = 3
    writer = 4
    verified = 5
    verified_until = 6
    handle = 7
    key = 8
    fd = 9
    device = 10
    inode = 11
    socket = 12
    file = 13
    notification_fd = 14
  CODE:
    worker_hstate * const hs = worker_hstate_get(aTHX_ self);
    switch (ix) {
    case 0:
        RETVAL = boolSV(hs->flags & WHS_CLOSED);
        break;
    case 1:
        RETVAL = boolSV(hs->flags & WHS_CLOSING);
        break;
    case 2:
        RETVAL = boolSV(hs->flags & WHS_TLS);
        break;
    case 3:
        RETVAL = hs->reader ? sv_mortalcopy(hs->reader) : &PL_sv_undef;
        break;
    case 4:
        RETVAL = hs->writer ? sv_mortalcopy(hs->writer) : &PL_sv_undef;
        break;
    case 5:
        RETVAL = hs->flags & WHS_VERIFIED ? sv_2mortal(newSVuv(hs->verified)) : &PL_sv_undef;
        break;
    case 6:
        RETVAL = hs->flags & WHS_VERIFIED ? sv_2mortal(newSVnv(hs->verified_until)) : &PL_sv_undef;
        break;
    case 7:
        RETVAL = sv_mortalcopy(hs->handle);
        break;
    case 8:
        RETVAL = sv_mortalcopy(hs->key);
        break;
    case 9:
        RETVAL = sv_2mortal(newSViv(hs->fd));
        break;
    case 10:
        RETVAL = sv_mortalcopy(hs->device);
        break;
    case 11:
        RETVAL = sv_mortalcopy(hs->inode);
        break;
    case 12:
        RETVAL = boolSV(hs->flags & WHS_SOCKET);
        break;
    case 13:
        RETVAL = sv_mortalcopy(hs->file);
        break;
    default:
        RETVAL = sv_mortalcopy(hs->notification);
        break;
    }
    SvREFCNT_inc_simple_void_NN(RETVAL);
  OUTPUT:
    RETVAL

void
set_closed(SV *self, SV *value)
  ALIAS:
    set_closing = 1
    set_tls = 2
  CODE:
    /* Flags take any true or false value, as the hash fields did. */
    static const U32 flag[] = { WHS_CLOSED, WHS_CLOSING, WHS_TLS };
    worker_hstate * const hs = worker_hstate_get(aTHX_ self);
    if (SvTRUE(value))
        hs->flags |= flag[ix];
    else
        hs->flags &= ~flag[ix];

void
set_reader(SV *self, SV *value)
  ALIAS:
    set_writer = 1
    set_weak_reader = 2
    set_weak_writer = 3
  CODE:
    /* An undefined value releases the claim. A weak claim lapses when its
     * holder is freed. */
    worker_hstate * const hs = worker_hstate_get(aTHX_ self);
    SV * const copy = newSVsv(value);
    if (ix >= 2 && SvROK(copy))
        sv_rvweaken(copy);
    worker_hstate_claim(aTHX_ ix & 1 ? &hs->writer : &hs->reader, copy);

void
set_verified(SV *self, UV generation, NV until)
  CODE:
    worker_hstate * const hs = worker_hstate_get(aTHX_ self);
    hs->verified = generation;
    hs->verified_until = until;
    hs->flags |= WHS_VERIFIED;

MODULE = XPerl::Async::IO::Worker    PACKAGE = XPerl::Async::IO::StepOp

SV *
state(SV *self)
  ALIAS:
    operation = 1
    progress = 2
  CODE:
    worker_op * const op = worker_op_get(aTHX_ self);
    switch (ix) {
    case 0:
        RETVAL = newSVsv(op->state);
        break;
    case 1:
        RETVAL = newSVsv(op->operation);
        break;
    default:
        RETVAL = newSVuv(op->progress);
        break;
    }
  OUTPUT:
    RETVAL
