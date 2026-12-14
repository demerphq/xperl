/* File workers own descriptors and copied request data. Only the owning
 * interpreter touches PerlIO layers or runs encoding callbacks.
 */
typedef struct {
    char *path;
    int directory;
    pid_t owner;
} worker_file_path;

static int
worker_file_path_free(pTHX_ SV *holder, MAGIC *magic)
{
    worker_file_path *path = (worker_file_path *)magic->mg_ptr;
    PERL_UNUSED_CONTEXT;
    PERL_UNUSED_ARG(holder);
    magic->mg_ptr = NULL;
    if (path) {
        if (path->directory >= 0)
            close(path->directory);
        Safefree(path->path);
        Safefree(path);
    }
    return 0;
}

#ifdef USE_ITHREADS
static int
worker_file_path_dup(pTHX_ MAGIC *magic, CLONE_PARAMS *parameters)
{
    PERL_UNUSED_CONTEXT;
    PERL_UNUSED_ARG(parameters);
    magic->mg_ptr = NULL;
    return 0;
}
#endif

static const MGVTBL worker_file_path_magic = {
    .svt_free = worker_file_path_free,
#ifdef USE_ITHREADS
    .svt_dup = worker_file_path_dup,
#endif
};

static SV *
worker_file_path_snapshot(pTHX_ SV *name)
{
    STRLEN size;
    const char *bytes = SvPVbyte(name, size);
    SV *holder = sv_2mortal(newSV(0));
    MAGIC *magic;
    worker_file_path *path;
    if (!size || size > 1024 * 1024 || memchr(bytes, 0, size)) {
        SETERRNO(EINVAL, 0);
        return NULL;
    }
    Newxz(path, 1, worker_file_path);
    path->directory = -1;
    path->owner = getpid();
    magic = sv_magicext(holder, NULL, PERL_MAGIC_ext, &worker_file_path_magic, NULL, 0);
    magic->mg_ptr = (char *)path;
    magic->mg_flags |= MGf_DUP;
    Newx(path->path, size + 1, char);
    Copy(bytes, path->path, size, char);
    path->path[size] = 0;
    if (*bytes != '/') {
#ifdef AT_FDCWD
        int flags = O_NONBLOCK;
#ifdef O_PATH
        flags |= O_PATH;
#else
        flags |= O_RDONLY;
#endif
#ifdef O_DIRECTORY
        flags |= O_DIRECTORY;
#endif
#ifdef O_CLOEXEC
        flags |= O_CLOEXEC;
#endif
        path->directory = open(".", flags);
        if (path->directory < 0)
            return NULL;
        if (fcntl(path->directory, F_SETFD, FD_CLOEXEC) < 0)
            return NULL;
#else
        SETERRNO(ENOSYS, 0);
        return NULL;
#endif
    }
    return newRV_inc(holder);
}

typedef struct {
    U32 references;
    struct xw_pool *pool;
    struct xw_job *pending, *input, *failed;
    Size_t input_offset;
    off_t position;
    UV generation;
    uint64_t epoch;
    UV end_sequence, end_completed;
    off_t end_target;
    int end_error;
    int descriptor, flags, error, phase, close_error;
    /* A private test hook: a descriptor whose read blocks the next job. */
    int hold;
    bool teardown;
    void *interpreter;
} worker_file_state;

typedef struct {
    PerlIOl base;
    worker_file_state *state;
} worker_file_layer;

static const PerlIO_funcs *worker_file_table(void);

static void
worker_file_job_free(worker_file_state *state, struct xw_job *job)
{
    if (job) {
        xw_release(state->pool, job->reserved);
        xw_job_free(job);
    }
}

static void
worker_file_release(pTHX_ void *pointer)
{
    worker_file_state *state = (worker_file_state *)pointer;
    PERL_UNUSED_CONTEXT;
    if (--state->references)
        return;
    if (state->hold >= 0)
        close(state->hold);
    if (state->pool) {
        if (state->pool->owner == getpid()) {
            worker_file_job_free(state, state->input);
            worker_file_job_free(state, state->failed);
            xw_stop(state->pool);
        }
        else {
            /* The child has no worker to unlock inherited pool mutexes. */
            if (state->input)
                xw_job_free(state->input);
            if (state->failed)
                xw_job_free(state->failed);
        }
    }
    Safefree(state);
}

static IV
worker_file_pushed(pTHX_ PerlIO *f, const char *mode, SV *arg, PerlIO_funcs *table)
{
    IV result = PerlIOBase_pushed(aTHX_ f, mode, arg, table);
    worker_file_state *state = INT2PTR(worker_file_state *, SvUV(arg));
    if (result)
        return result;
    ++state->references;
    PerlIOSelf(f, worker_file_layer)->state = state;
    return 0;
}

static IV
worker_file_popped(pTHX_ PerlIO *f)
{
    worker_file_layer *layer = PerlIOSelf(f, worker_file_layer);
    if (layer->state) {
        worker_file_release(aTHX_ layer->state);
        layer->state = NULL;
    }
    return 0;
}

static bool
worker_file_owned(pTHX_ worker_file_state *state)
{
#ifdef MULTIPLICITY
    if (state->interpreter != (void *)aTHX)
        return FALSE;
#else
    PERL_UNUSED_CONTEXT;
#endif
    return state->pool && state->pool->owner == getpid();
}

static U32
worker_file_query(pTHX_ PerlIO *f)
{
    worker_file_layer *layer = PerlIOSelf(f, worker_file_layer);
    U32 flags = layer->base.flags;
    if (!layer->state || layer->state->phase || layer->state->teardown
        || !worker_file_owned(aTHX_ layer->state)
        || flags & (PERLIO_F_UTF8 | PERLIO_F_LINEBUF | PERLIO_F_TTY))
        return 0;
    return ((flags & PERLIO_F_CANREAD) ? PERLIO_NBIO_READ : 0)
        | ((flags & PERLIO_F_CANWRITE) ? PERLIO_NBIO_WRITE | PERLIO_NBIO_FINISH : 0)
        | PERLIO_NBIO_POSITION;
}

static int
worker_file_wait_fd(pTHX_ PerlIO *f)
{
    worker_file_state *state = PerlIOSelf(f, worker_file_layer)->state;
    if (!state || !worker_file_owned(aTHX_ state)) {
        SETERRNO(ECHILD, 0);
        return -1;
    }
    return state->pool->notify[0];
}

static IV
worker_file_fileno(pTHX_ PerlIO *f)
{
    worker_file_state *state = PerlIOSelf(f, worker_file_layer)->state;
    PERL_UNUSED_CONTEXT;
    return state ? state->descriptor : -1;
}

static int
worker_file_fail(pTHX_ PerlIO *f, int error)
{
    worker_file_state *state = PerlIOSelf(f, worker_file_layer)->state;
    PERL_UNUSED_CONTEXT;
    state->error = error ? error : EIO;
    PerlIOBase(f)->flags |= PERLIO_F_ERROR;
    PerlIOBase(f)->err = state->error;
    SETERRNO(state->error, 0);
    return -1;
}

static int
worker_file_submit(pTHX_ PerlIO *f, int operation, off_t offset,
                   Size_t length, const void *payload)
{
    worker_file_state *state = PerlIOSelf(f, worker_file_layer)->state;
    struct xw_job *job;
    int error = 0;
    if (!worker_file_owned(aTHX_ state))
        return worker_file_fail(aTHX_ f, ECHILD);
    if (state->pending) { SETERRNO(EBUSY, 0); return -1; }
    if (!xw_reserve(state->pool, length, &error)) {
        SETERRNO(error, 0);
        return -1;
    }
    job = (struct xw_job *)calloc(1, sizeof(*job));
    if (!job) {
        xw_release(state->pool, length);
        SETERRNO(ENOMEM, 0);
        return -1;
    }
    job->fd = job->directory = -1;
    job->operation = operation;
    if (state->hold >= 0) {
        job->fd = state->hold;
        state->hold = -1;
    }
    job->offset = offset;
    job->length = job->reserved = length;
    job->generation = operation == XW_FILE_END ? state->end_sequence : state->epoch;
    if (length) {
        job->bytes = (char *)malloc(length);
        if (!job->bytes) {
            worker_file_job_free(state, job);
            SETERRNO(ENOMEM, 0);
            return -1;
        }
        if (payload) memcpy(job->bytes, payload, length);
    }
    state->pending = job;
    xw_submit(state->pool, job);
    return 0;
}

static int
worker_file_collect(pTHX_ PerlIO *f, bool blocking)
{
    worker_file_state *state = PerlIOSelf(f, worker_file_layer)->state;
    struct xw_job *job;
    if (!state->pending)
        return 1;
    if (!worker_file_owned(aTHX_ state))
        return worker_file_fail(aTHX_ f, ECHILD);
    if (blocking) {
        pthread_mutex_lock(state->pool->lock);
        while (!state->pool->done && !state->pool->stopping)
            pthread_cond_wait(state->pool->signal, state->pool->lock);
        pthread_mutex_unlock(state->pool->lock);
    }
    job = xw_take(state->pool);
    if (!job) {
        PerlIOBase(f)->flags |= PERLIO_F_WANTREAD;
        SETERRNO(EAGAIN, 0);
        return 0;
    }
    state->pending = NULL;
    if (job->operation == XW_FILE_CLOSE) {
        state->phase = 2;
        state->close_error = job->error;
        worker_file_job_free(state, job);
        return 1;
    }
    if (job->operation == XW_FILE_END) {
        /* Metadata belongs to one seek request. A later seek must obtain
         * fresh metadata even if an abandoned request used the same offset.
         */
        state->end_completed = (UV)job->generation;
        state->end_target = job->offset;
        state->end_error = job->error;
        worker_file_job_free(state, job);
        return 1;
    }
    if (job->operation == XW_FILE_READ && job->generation != state->epoch) {
        worker_file_job_free(state, job);
        return 1;
    }
    if (job->result < 0) {
        state->failed = job;
        return worker_file_fail(aTHX_ f, job->error);
    }
    if (job->operation == XW_FILE_READ) {
        state->input = job;
        state->input_offset = 0;
    }
    else {
        if (job->operation == XW_FILE_APPEND)
            state->position = job->offset;
        worker_file_job_free(state, job);
    }
    return 1;
}

static bool
worker_file_blocking(PerlIO *f)
{
    worker_file_state *state = PerlIOSelf(f, worker_file_layer)->state;
    int flags;
    if (PerlIONbioActive(f) || state->descriptor < 0)
        return FALSE;
    flags = fcntl(state->descriptor, F_GETFL, 0);
    return flags >= 0 && !(flags & O_NONBLOCK);
}

static SSize_t
worker_file_read(pTHX_ PerlIO *f, void *target, Size_t count)
{
    worker_file_state *state = PerlIOSelf(f, worker_file_layer)->state;
    if (!worker_file_owned(aTHX_ state))
        return worker_file_fail(aTHX_ f, ECHILD);
    if (state->phase || state->teardown) { SETERRNO(EBADF, 0); return -1; }
    if (!count) return 0;
    while (1) {
        if (state->error) { SETERRNO(state->error, 0); return -1; }
        if (state->input) {
            Size_t remaining = (Size_t)state->input->result - state->input_offset;
            Size_t take = remaining < count ? remaining : count;
            if (take) {
                Copy(state->input->bytes + state->input_offset, target, take, char);
                state->input_offset += take;
                state->position += (off_t)take;
                if (state->input_offset == (Size_t)state->input->result) {
                    worker_file_job_free(state, state->input);
                    state->input = NULL;
                }
                return take;
            }
            worker_file_job_free(state, state->input);
            state->input = NULL;
            PerlIOBase(f)->flags |= PERLIO_F_EOF;
            return 0;
        }
        if (!state->pending) {
            Size_t limit = count > PERLIO_NBIO_MAX ? PERLIO_NBIO_MAX : count;
            if (state->position > XW_OFF_MAX - (off_t)limit) {
                SETERRNO(EFBIG, 0);
                return -1;
            }
            if (worker_file_submit(aTHX_ f, XW_FILE_READ, state->position, limit, NULL) < 0)
                return -1;
        }
        int ready = worker_file_collect(aTHX_ f, worker_file_blocking(f));
        if (ready <= 0)
            return -1;
    }
}

static SSize_t
worker_file_write(pTHX_ PerlIO *f, const void *bytes, Size_t count)
{
    worker_file_state *state = PerlIOSelf(f, worker_file_layer)->state;
    if (state->phase || state->teardown) { SETERRNO(EBADF, 0); return -1; }
    if (!count) return 0;
    if (state->error) { SETERRNO(state->error, 0); return -1; }
    if (worker_file_collect(aTHX_ f, worker_file_blocking(f)) <= 0)
        return -1;
    if (state->input) { SETERRNO(EBUSY, 0); return -1; }
    if (count > PERLIO_NBIO_MAX)
        count = PERLIO_NBIO_MAX;
    if (state->position > XW_OFF_MAX - (off_t)count) { SETERRNO(EFBIG, 0); return -1; }
    if (worker_file_submit(aTHX_ f, state->flags & O_APPEND ? XW_FILE_APPEND : XW_FILE_WRITE,
            state->position, count, bytes) < 0)
        return -1;
    state->position += (off_t)count;
    return count;
}

static IV
worker_file_flush(pTHX_ PerlIO *f)
{
    worker_file_state *state = PerlIOSelf(f, worker_file_layer)->state;
    if (!state || state->phase || state->teardown)
        return 0;
    if (!worker_file_owned(aTHX_ state))
        return worker_file_fail(aTHX_ f, ECHILD);
    if (state->error) { SETERRNO(state->error, 0); return -1; }
    if (state->pending && state->pending->operation != XW_FILE_READ)
        return worker_file_collect(aTHX_ f, worker_file_blocking(f)) > 0 ? 0 : -1;
    return 0;
}

static IV
worker_file_seek(pTHX_ PerlIO *f, Off_t offset, int whence)
{
    worker_file_state *state = PerlIOSelf(f, worker_file_layer)->state;
    off_t position;
    if (state->teardown)
        return 0;
    if (!worker_file_owned(aTHX_ state))
        return worker_file_fail(aTHX_ f, ECHILD);
    if (state->phase) { SETERRNO(EBADF, 0); return -1; }
    if (whence == SEEK_SET)
        position = (off_t)offset;
    else if (whence == SEEK_CUR) {
        if ((offset > 0 && state->position > XW_OFF_MAX - offset)
            || (offset < 0 && offset < -state->position)) {
            SETERRNO(EINVAL, 0);
            return -1;
        }
        position = state->position + offset;
    }
    else { SETERRNO(ENOTSUP, 0); return -1; }
    if (position < 0 || ((Off_t)position != offset && whence == SEEK_SET)) {
        SETERRNO(EINVAL, 0);
        return -1;
    }
    if (worker_file_flush(aTHX_ f) < 0)
        return -1;
    ++state->epoch;
    worker_file_job_free(state, state->input);
    state->input = NULL;
    state->position = position;
    PerlIOBase(f)->flags &= ~PERLIO_F_EOF;
    return 0;
}

static Off_t
worker_file_tell(pTHX_ PerlIO *f)
{
    worker_file_state *state = PerlIOSelf(f, worker_file_layer)->state;
    if (!worker_file_owned(aTHX_ state))
        return worker_file_fail(aTHX_ f, ECHILD);
    if (state->phase && !state->teardown) { SETERRNO(EBADF, 0); return -1; }
    return (Off_t)state->position;
}

static SSize_t
worker_file_unread(pTHX_ PerlIO *f, const void *bytes, Size_t count)
{
    PERL_UNUSED_ARG(bytes);
    if (PerlIOSelf(f, worker_file_layer)->state->teardown)
        return (SSize_t)count;
    if ((Size_t)PerlIOSelf(f, worker_file_layer)->state->position < count) {
        SETERRNO(EINVAL, 0);
        return -1;
    }
    return worker_file_seek(aTHX_ f, -(Off_t)count, SEEK_CUR) == 0 ? (SSize_t)count : -1;
}

static void
worker_file_clearerr(pTHX_ PerlIO *f)
{
    worker_file_state *state = PerlIOSelf(f, worker_file_layer)->state;
    struct xw_job *job = state->failed;
    if (!worker_file_owned(aTHX_ state)) {
        (void)worker_file_fail(aTHX_ f, ECHILD);
        return;
    }
    if (state->phase || state->teardown)
        return;
    state->error = 0;
    state->failed = NULL;
    PerlIOBase_clearerr(aTHX_ f);
    if (job && (job->operation == XW_FILE_WRITE || job->operation == XW_FILE_APPEND)
        && job->transferred < job->length) {
        Size_t remaining = job->length - job->transferred;
        memmove(job->bytes, job->bytes + job->transferred, remaining);
        job->offset += (off_t)job->transferred;
        job->length = remaining;
        job->transferred = 0;
        job->result = -1;
        job->error = 0;
        state->pending = job;
        xw_submit(state->pool, job);
    }
    else
        worker_file_job_free(state, job);
}

static IV
worker_file_close(pTHX_ PerlIO *f)
{
    IV result = worker_file_flush(aTHX_ f);
    worker_file_state *state = PerlIOSelf(f, worker_file_layer)->state;
    if (state) {
        state->descriptor = -1;
        state->phase = 2;
        PerlIOBase(f)->flags &= ~(PERLIO_F_CANREAD | PERLIO_F_CANWRITE | PERLIO_F_OPEN);
    }
    return result;
}

/* Duplicating an async file gives an ordinary synchronous handle on a
 * duplicate descriptor, so code that redirects output or hands a file to
 * a library keeps working. The copy starts at the async file's logical
 * position and the async file keeps its worker. A request still in flight
 * could change the file after the copy is made, so the caller must let it
 * finish first. Cloning into another interpreter is not supported: the
 * worker and its state belong to one interpreter. */
static PerlIO *
worker_file_dup(pTHX_ PerlIO *f, PerlIO *source, CLONE_PARAMS *parameters, int flags)
{
    worker_file_state *state = PerlIOSelf(source, worker_file_layer)->state;
    const bool reading = PerlIOBase(source)->flags & PERLIO_F_CANREAD;
    const bool writing = PerlIOBase(source)->flags & PERLIO_F_CANWRITE;
    /* An "a" mode would make PerlIOUnix_open seek to the end. The copy
     * still appends, through the O_APPEND it shares with the async file. */
    const char *mode = reading && writing ? "r+" : reading ? "r" : "w";
    int fd;
    if (parameters || !(flags & PERLIO_DUP_FD)) {
        SETERRNO(ENOTSUP, 0);
        return NULL;
    }
    if (!state || state->teardown || state->phase || state->descriptor < 0) {
        SETERRNO(EBADF, 0);
        return NULL;
    }
    if (state->pending) {
        SETERRNO(EBUSY, 0);
        return NULL;
    }
    fd = xw_dup_cloexec(state->descriptor);
    if (fd < 0)
        return NULL;
    if (lseek(fd, state->position, SEEK_SET) < 0) {
        const int error = errno;
        close(fd);
        SETERRNO(error, 0);
        return NULL;
    }
    /* The caller supplies an empty slot for the copy and pushes the upper
     * layers onto what this returns. PerlIOUnix_open reads the layer's
     * argument from a list, and closes the descriptor if it fails. */
    PerlIO_list_t *layers = PerlIO_list_alloc(aTHX);
    PerlIO_list_push(aTHX_ layers, (PerlIO_funcs *)&PerlIO_unix, &PL_sv_undef);
    f = PerlIOUnix_open(aTHX_ (PerlIO_funcs *)&PerlIO_unix, layers, 0, mode, fd,
                        state->flags & (O_ACCMODE | O_APPEND), 0, f, 0, NULL);
    PerlIO_list_free(aTHX_ layers);
    return f;
}

static const PerlIO_funcs worker_file_funcs = {
    .fsize = sizeof(PerlIO_funcs),
    .name = "async_file",
    .size = sizeof(worker_file_layer),
    .kind = PERLIO_K_RAW,
    .Pushed = worker_file_pushed,
    .Popped = worker_file_popped,
    .Binmode = PerlIOBase_binmode,
    .Fileno = worker_file_fileno,
    .Dup = worker_file_dup,
    .Read = worker_file_read,
    .Unread = worker_file_unread,
    .Write = worker_file_write,
    .Seek = worker_file_seek,
    .Tell = worker_file_tell,
    .Close = worker_file_close,
    .Flush = worker_file_flush,
    .Eof = PerlIOBase_eof,
    .Error = PerlIOBase_error,
    .Clearerr = worker_file_clearerr,
    .Setlinebuf = PerlIOBase_setlinebuf,
};

static const PerlIO_funcs *
worker_file_table(void)
{
    return &worker_file_funcs;
}

static PerlIO *
worker_file_find(pTHX_ SV *handle)
{
    IO *io = sv_2io(handle);
    PerlIO *stream = io ? IoIFP(io) : NULL;
    while (PerlIOValid(stream)) {
        if (PerlIOBase(stream)->tab == worker_file_table())
            return stream;
        stream = PerlIONext(stream);
    }
    return NULL;
}

static SV *
worker_file_handle(pTHX_ struct xw_job *job)
{
    dMY_CXT;
    worker_file_state *state;
    GV *handle = (GV *)sv_newmortal();
    IO *io;
    PerlIO *stream;
    int error = 0;
    const bool reading = (job->flags & O_ACCMODE) != O_WRONLY;
    const bool writing = (job->flags & O_ACCMODE) != O_RDONLY;
    const char *mode = job->flags & O_APPEND ? (reading ? "a+" : "a")
        : reading && writing ? "r+" : reading ? "r" : "w";
    if (MY_CXT.file_sequence == UV_MAX) {
        SETERRNO(EOVERFLOW, 0);
        return NULL;
    }
    gv_init_pvn(handle, gv_stashpvs("IO::Handle", GV_ADD), "__ANONIO__", 10, 0);
    io = GvIOn(handle);
    stream = PerlIO_allocate(aTHX);
    IoIFP(io) = stream;
    IoOFP(io) = writing ? stream : NULL;
    IoTYPE(io) = reading && writing ? IoTYPE_RDWR : reading ? IoTYPE_RDONLY : IoTYPE_WRONLY;
    Newxz(state, 1, worker_file_state);
    state->references = 1;
    state->hold = -1;
    state->descriptor = job->fd;
    state->flags = job->flags;
    /* An opened file starts at offset zero; an adopted one where its
     * original handle was. */
    state->position = job->flags & O_APPEND ? job->info.st_size : job->offset;
    state->generation = ++MY_CXT.file_sequence;
#ifdef MULTIPLICITY
    state->interpreter = (void *)aTHX;
#endif
    ENTER;
    SAVEDESTRUCTOR_X(worker_file_release, state);
    /* The file takes the opened descriptor. On libuv's pool it joins the
     * service that opened it. */
    state->pool = job->pool->uv
        ? xw_create_file_uv(job->pool, job->fd, &job->info, &error)
        : xw_create_file(job->fd, &job->info, &error);
    if (!state->pool) {
        state->descriptor = -1;
        LEAVE;
        SETERRNO(error, 0);
        return NULL;
    }
    job->fd = -1;
    SV *argument = sv_2mortal(newSVuv(PTR2UV(state)));
    if (!PerlIO_push(aTHX_ stream, (PerlIO_funcs *)worker_file_table(), mode, argument)
        || !PerlIO_push(aTHX_ stream, (PerlIO_funcs *)&PerlIO_perlio, mode, NULL)) {
        LEAVE;
        return NULL;
    }
    SV *result = newRV_inc((SV *)handle);
    sv_bless(result, gv_stashpvs("IO::Handle", GV_ADD));
    LEAVE;
    return result;
}

static SV *
worker_file_end_step(pTHX_ SV *handle, Off_t offset, UV request)
{
    PerlIO *stream = worker_file_find(aTHX_ handle);
    PerlIO_nbio_result result;
    int status = PERLIO_NBIO_ERROR;
    Zero(&result, 1, PerlIO_nbio_result);
    result.fd = -1;
    result.error = EBADF;
    worker_file_state *state = stream ? PerlIOSelf(stream, worker_file_layer)->state : NULL;
    if (!state || !worker_file_owned(aTHX_ state) || state->phase || state->teardown)
        return worker_perlio_result(aTHX_ status, &result, NULL);
    if (!request) {
        if (state->end_sequence == UV_MAX) {
            result.error = EOVERFLOW;
            return worker_perlio_result(aTHX_ status, &result, NULL);
        }
        request = ++state->end_sequence;
    }
    if (request != state->end_sequence) {
        result.error = EINVAL;
        return worker_perlio_result(aTHX_ status, &result, NULL);
    }
    int ready = worker_file_collect(aTHX_ stream, FALSE);
    if (ready > 0) {
        if (state->end_completed == request) {
            result.error = state->end_error;
            if (!result.error && (uintmax_t)state->end_target > (uintmax_t)IV_MAX)
                result.error = EOVERFLOW;
            status = result.error ? PERLIO_NBIO_ERROR : PERLIO_NBIO_DONE;
        }
        else if (worker_file_submit(aTHX_ stream, XW_FILE_END, (off_t)offset, 0, NULL) < 0)
            result.error = errno;
        else
            status = PERLIO_NBIO_WAIT;
    }
    else {
        status = ready ? PERLIO_NBIO_ERROR : PERLIO_NBIO_WAIT;
        result.error = ready ? errno : 0;
    }
    if (status == PERLIO_NBIO_WAIT) {
        result.error = 0;
        result.fd = state->pool->notify[0];
        result.events = PERLIO_NBIO_READ;
    }
    SV *value = worker_perlio_result(aTHX_ status, &result, NULL);
    (void)hv_stores((HV *)SvRV(value), "request", newSVuv(request));
    if (status == PERLIO_NBIO_DONE)
        (void)hv_stores((HV *)SvRV(value), "position", newSViv((IV)state->end_target));
    return value;
}

static SV *
worker_file_close_step(pTHX_ SV *handle)
{
    PerlIO *stream = worker_file_find(aTHX_ handle);
    PerlIO_nbio_result result;
    int status = PERLIO_NBIO_DONE;
    Zero(&result, 1, PerlIO_nbio_result);
    result.fd = -1;
    if (!stream) {
        result.error = EBADF;
        return worker_perlio_result(aTHX_ PERLIO_NBIO_ERROR, &result, NULL);
    }
    worker_file_state *state = PerlIOSelf(stream, worker_file_layer)->state;
    if (!worker_file_owned(aTHX_ state)) {
        result.error = ECHILD;
        return worker_perlio_result(aTHX_ PERLIO_NBIO_ERROR, &result, NULL);
    }
    if (state->phase == 0) {
        int ready = worker_file_collect(aTHX_ stream, FALSE);
        if (ready <= 0) {
            status = ready ? PERLIO_NBIO_ERROR : PERLIO_NBIO_WAIT;
            result.error = ready ? errno : 0;
            goto complete;
        }
        if (state->error) {
            result.error = state->error;
            status = PERLIO_NBIO_ERROR;
            goto complete;
        }
        worker_file_job_free(state, state->input);
        state->input = NULL;
        /* Withdraw the public descriptor before close can run. A retry
         * adopts this layer's completion and never closes a recycled fd.
         */
        int descriptor = state->descriptor;
        state->descriptor = -1;
        state->phase = 1;
        if (worker_file_submit(aTHX_ stream, XW_FILE_CLOSE, 0, 0, NULL) < 0) {
            state->descriptor = descriptor;
            state->phase = 0;
            result.error = errno;
            status = PERLIO_NBIO_ERROR;
            goto complete;
        }
    }
    if (state->phase == 1) {
        int ready = worker_file_collect(aTHX_ stream, FALSE);
        if (ready <= 0) {
            status = ready ? PERLIO_NBIO_ERROR : PERLIO_NBIO_WAIT;
            result.error = ready ? errno : 0;
            goto complete;
        }
    }
    if (state->close_error) {
        status = PERLIO_NBIO_ERROR;
        result.error = state->close_error;
    }
complete:
    if (status == PERLIO_NBIO_WAIT) {
        result.fd = state->pool->notify[0];
        result.events = PERLIO_NBIO_READ;
    }
    return worker_perlio_result(aTHX_ status, &result, NULL);
}
