/* This file is included before Perl's headers. Workers own C allocations
 * and descriptors only. They never call Perl, including its allocators.
 * A service belongs to one interpreter and survives that interpreter long
 * enough to dispose of an outstanding syscall's results without joining it.
 * Jobs run on the service's own thread, or on libuv's shared pool when the
 * UV extension has published it. */
#if defined(XPERL_HAVE_NATIVE_WORKER) && !defined(DL_UNLOAD_ALL_AT_EXIT)
#define XPERL_WORKER_SUPPORTED 1
#include <pthread.h>
#include <unistd.h>
#include <fcntl.h>
#include <errno.h>
#include <stdlib.h>
#include <string.h>
#include <sys/types.h>
#include <sys/stat.h>
#include <stdint.h>
#include <signal.h>
#include <time.h>
#include <math.h>
#include <dirent.h>
#include <limits.h>
#include "../XPerl-Async-IO-UV/xperl_uv_pool.h"
#ifdef XPERL_HAVE_NATIVE_RESOLVER
#include <sys/socket.h>
#include <netdb.h>
#define XW_RESOLVE 12
#define XW_ADDRESS_LIMIT 128
struct xw_address {
    int family, socktype, protocol;
    size_t length;
    struct sockaddr_storage address;
    char canonname[1025];
};
#endif

#define XW_QUEUE_LIMIT 128
#define XW_BYTE_LIMIT ((size_t)128 * 1024 * 1024)
#define XW_READ 1
#define XW_WRITE 2
#define XW_SYNC 3
#define XW_FSTAT 4
#define XW_STAT 5
#define XW_READ_FILE 6
#define XW_WRITE_FILE 7
#define XW_READ_PATH 8
#define XW_WRITE_PATH 9
#define XW_TEST_WAIT 10
#define XW_SYNC_PATH 11
#define XW_READ_DIR 13
#define XW_OPEN 14
#define XW_FILE_READ 15
#define XW_FILE_WRITE 16
#define XW_FILE_APPEND 17
#define XW_FILE_END 18
#define XW_FILE_CLOSE 19
#define XW_TEST_HOLD 20
#define XW_OFF_MAX ((off_t)(((uintmax_t)1 << (sizeof(off_t) * CHAR_BIT - 1)) - 1))

struct xw_pool;

struct xw_job {
    struct xw_job *next;
    uint64_t id;
    uint64_t generation;
    int operation, fd, flags, mode, error, cancelled, directory;
    off_t offset;
    size_t length, reserved, transferred;
    ssize_t result;
    char *bytes, *path;
    struct stat info;
    double deadline;
    struct xw_pool *opened_file;
    struct xw_pool *pool;
#ifdef XPERL_HAVE_NATIVE_RESOLVER
    int family, socktype, protocol, resolver_flags, resolver_error;
    char *service;
    struct xw_address *addresses;
#endif
};
struct xw_pool {
    pthread_mutex_t mutex;
    pthread_cond_t condition;
    pthread_t thread;
    struct xw_job *head, *tail, *active, *done, *done_tail;
    uint64_t next_id;
    uint64_t maximum_id;
    unsigned int queued;
    unsigned int outstanding;
    size_t retained_bytes;
    int notify[2], stopping;
    pid_t owner;
    int file_fd;
    struct stat file_info;
    /* Set when jobs run on libuv's shared pool instead of this pool's
     * own thread. Started jobs are linked through running. The mutex also
     * keeps calls on uv_loop from overlapping. */
    const struct xperl_uv_pool *uv;
    void *uv_loop;
    struct xw_job *running;
    unsigned int running_count, running_limit;
    int barrier;
    /* Test holds that have started their blocking read. */
    unsigned int holding;
};

static void xw_stop(struct xw_pool *pool);
static struct xw_pool *xw_create_file(int fd, const struct stat *info, int *error);

/* Duplicates a descriptor that a child process must not inherit. */
static int
xw_dup_cloexec(int fd)
{
#ifdef F_DUPFD_CLOEXEC
    return fcntl(fd, F_DUPFD_CLOEXEC, 0);
#else
    int copy = dup(fd);
    if (copy >= 0 && fcntl(copy, F_SETFD, FD_CLOEXEC) < 0) {
        int error = errno;
        close(copy);
        copy = -1;
        errno = error;
    }
    return copy;
#endif
}

static void
xw_job_free(struct xw_job *job)
{
    if (job->opened_file)
        xw_stop(job->opened_file);
    if (job->operation == XW_OPEN && job->directory >= 0)
        close(job->directory);
    if (job->fd >= 0)
        close(job->fd);
    free(job->bytes);
    free(job->path);
#ifdef XPERL_HAVE_NATIVE_RESOLVER
#endif
    free(job);
}

static int
xw_make_deadline(double timeout, double *deadline)
{
    struct timespec now;
    if (!isfinite(timeout)) { errno = EINVAL; return 0; }
    if (timeout < 0) { *deadline = 0; return 1; }
    if (clock_gettime(CLOCK_MONOTONIC, &now) < 0) return 0;
    *deadline = (double)now.tv_sec + (double)now.tv_nsec / 1e9 + timeout;
    if (!isfinite(*deadline)) { errno = EINVAL; return 0; }
    return 1;
}

static int
xw_before_deadline(struct xw_job *job)
{
    struct timespec now;
    if (!job->deadline) return 1;
    if (clock_gettime(CLOCK_MONOTONIC, &now) < 0) return 0;
    if ((double)now.tv_sec + (double)now.tv_nsec / 1e9 >= job->deadline) {
        errno = ETIMEDOUT;
        return 0;
    }
    return 1;
}

static void
xw_execute(struct xw_job *job, struct xw_pool *pool)
{
    int saved;
    job->result = -1;
    errno = 0;
    if (!xw_before_deadline(job)) goto done;
    if (job->operation == XW_OPEN) {
        int error = 0;
        /* A job without a path adopts a descriptor the caller duplicated.
         * Its file status flags belong to an open file description shared
         * with the caller's handle, so they are left alone. */
        if (job->path) {
            int flags = job->flags | O_NONBLOCK;
#ifdef O_CLOEXEC
            flags |= O_CLOEXEC;
#endif
#ifdef AT_FDCWD
            job->fd = job->directory >= 0
                ? openat(job->directory, job->path, flags, (mode_t)job->mode)
                : open(job->path, flags, (mode_t)job->mode);
#else
            if (job->directory >= 0) { errno = ENOSYS; goto done; }
            job->fd = open(job->path, flags, (mode_t)job->mode);
#endif
        }
        else if (job->fd < 0) { errno = EBADF; goto done; }
        if (job->fd < 0 || fstat(job->fd, &job->info) < 0)
            goto done;
        if (!S_ISREG(job->info.st_mode)) { errno = ENOTSUP; goto done; }
        if (fcntl(job->fd, F_SETFD, FD_CLOEXEC) < 0)
            goto done;
        job->opened_file = xw_create_file(job->fd, &job->info, &error);
        if (!job->opened_file) { errno = error; goto done; }
        job->fd = -1;
        job->result = 0;
        goto done;
    }
    if (job->operation >= XW_FILE_READ && job->operation <= XW_FILE_CLOSE) {
        int fd = pool->file_fd;
        if (fd < 0) { errno = EBADF; goto done; }
        if (fstat(fd, &job->info) < 0)
            goto done;
        if (job->info.st_dev != pool->file_info.st_dev
            || job->info.st_ino != pool->file_info.st_ino) {
            errno = EBADF;
            goto done;
        }
        if (job->operation == XW_FILE_READ) {
            do { job->result = pread(fd, job->bytes, job->length, job->offset); }
            while (job->result < 0 && errno == EINTR);
        }
        else if (job->operation == XW_FILE_WRITE || job->operation == XW_FILE_APPEND) {
            while (job->transferred < job->length) {
                ssize_t count = job->operation == XW_FILE_APPEND
                    ? write(fd, job->bytes + job->transferred, job->length - job->transferred)
                    : pwrite(fd, job->bytes + job->transferred, job->length - job->transferred,
                        job->offset + (off_t)job->transferred);
                if (count < 0 && errno == EINTR)
                    continue;
                if (count <= 0) {
                    if (!count) errno = EIO;
                    goto done;
                }
                job->transferred += (size_t)count;
            }
            job->result = (ssize_t)job->transferred;
            if (job->operation == XW_FILE_APPEND) {
                off_t position = lseek(fd, 0, SEEK_CUR);
                if (position >= 0)
                    job->offset = position;
            }
        }
        else if (job->operation == XW_FILE_END) {
            if (job->info.st_size < 0
                || (job->offset > 0 && job->info.st_size > XW_OFF_MAX - job->offset)
                || (job->offset < 0 && job->offset < -job->info.st_size)) {
                errno = EINVAL;
                goto done;
            }
            job->offset += job->info.st_size;
            job->result = 0;
        }
        else {
            pool->file_fd = -1;
            job->result = close(fd);
        }
        goto done;
    }
    if (job->operation == XW_READ_FILE || job->operation == XW_WRITE_FILE
        || job->operation == XW_READ_PATH || job->operation == XW_WRITE_PATH
        || job->operation == XW_SYNC_PATH) {
        int flags = O_NONBLOCK;
        if (job->operation == XW_WRITE_FILE)
            flags |= O_WRONLY | O_CREAT;
        else if (job->operation == XW_WRITE_PATH || job->operation == XW_SYNC_PATH)
            flags |= O_WRONLY;
        else
            flags |= O_RDONLY;
#ifdef O_CLOEXEC
        flags |= O_CLOEXEC;
#endif
        job->fd = open(job->path, flags, (mode_t)job->mode);
        if (job->fd < 0)
            goto done;
    }
    switch (job->operation) {
    case XW_READ:
    case XW_WRITE:
    case XW_READ_PATH:
    case XW_WRITE_PATH:
    case XW_READ_FILE:
    case XW_WRITE_FILE:
    case XW_SYNC_PATH:
        if (fstat(job->fd, &job->info) < 0)
            break;
        if (!S_ISREG(job->info.st_mode)) {
            errno = EINVAL;
            break;
        }
        if (!xw_before_deadline(job)) break;
        if (job->operation == XW_SYNC_PATH) {
            do { job->result = fsync(job->fd); }
            while (job->result < 0 && errno == EINTR);
            break;
        }
        if (job->operation == XW_READ || job->operation == XW_READ_PATH) {
            do { job->result = pread(job->fd, job->bytes, job->length, job->offset); }
            while (job->result < 0 && errno == EINTR);
        }
        else if (job->operation == XW_WRITE || job->operation == XW_WRITE_PATH) {
            int flags = fcntl(job->fd, F_GETFL);
            if (flags < 0)
                break;
            if (flags & O_APPEND) {
                errno = EINVAL;
                break;
            }
            do { job->result = pwrite(job->fd, job->bytes, job->length, job->offset); }
            while (job->result < 0 && errno == EINTR);
            if (job->result > 0) job->transferred = (size_t)job->result;
        }
        else if (job->operation == XW_READ_FILE) {
            size_t used = 0;
            while (used < job->length) {
                if (!xw_before_deadline(job)) goto done;
                ssize_t count = pread(job->fd, job->bytes + used,
                    job->length - used, (off_t)used);
                if (count < 0) {
                    if (errno == EINTR) continue;
                    goto done;
                }
                if (!count) break;
                used += (size_t)count;
            }
            if (used == job->length) {
                char extra;
                ssize_t count;
                do { count = pread(job->fd, &extra, 1, (off_t)used); }
                while (count < 0 && errno == EINTR);
                if (count < 0) goto done;
                if (count > 0) { errno = EFBIG; goto done; }
            }
            job->result = (ssize_t)used;
        }
        else {
            if (!xw_before_deadline(job)) goto done;
            if (ftruncate(job->fd, 0) < 0) goto done;
            while (job->transferred < job->length) {
                if (!xw_before_deadline(job)) goto done;
                ssize_t count = pwrite(job->fd, job->bytes + job->transferred,
                    job->length - job->transferred, (off_t)job->transferred);
                if (count < 0) {
                    if (errno == EINTR) continue;
                    goto done;
                }
                if (!count) { errno = EIO; goto done; }
                job->transferred += (size_t)count;
            }
            job->result = (ssize_t)job->transferred;
        }
        break;
    case XW_SYNC:
        do { job->result = fsync(job->fd); }
        while (job->result < 0 && errno == EINTR);
        break;
    case XW_FSTAT:
        job->result = fstat(job->fd, &job->info);
        break;
    case XW_STAT:
        job->result = stat(job->path, &job->info);
        break;
    case XW_READ_DIR: {
        DIR *directory = opendir(job->path);
        size_t used = 0, entries = 0;
        if (!directory) break;
        for (;;) {
            struct dirent *entry;
            size_t length;
            if (!xw_before_deadline(job)) break;
            errno = 0;
            entry = readdir(directory);
            if (!entry) {
                if (!errno) job->result = (ssize_t)used;
                break;
            }
            if (strcmp(entry->d_name, ".") == 0
                || strcmp(entry->d_name, "..") == 0)
                continue;
            length = strlen(entry->d_name);
            /* Keep complete names only. The terminator is part of the
             * byte budget, and no directory handle crosses publication. */
            if (entries == (size_t)job->offset || length >= job->length - used) {
                errno = EFBIG;
                break;
            }
            memcpy(job->bytes + used, entry->d_name, length + 1);
            used += length + 1;
            ++entries;
        }
        saved = errno;
        if (closedir(directory) < 0 && job->result >= 0) {
            job->result = -1;
            saved = errno;
        }
        errno = saved;
        break;
    }
    case XW_TEST_WAIT:
    case XW_TEST_HOLD:
        /* Private test barriers make cancellation during a physical
         * syscall reproducible without depending on filesystem latency.
         * On libuv's pool a running XW_TEST_WAIT also holds back the
         * rest of its queue, as a single worker thread would. */
        if (job->operation == XW_TEST_HOLD) {
            /* Tests use this count to know the job got past the stop
             * check and is about to block, not merely queued. */
            pthread_mutex_lock(&pool->mutex);
            ++pool->holding;
            pthread_mutex_unlock(&pool->mutex);
        }
        do { job->result = read(job->fd, job->bytes, 1); }
        while (job->result < 0 && errno == EINTR);
        if (job->operation == XW_TEST_HOLD) {
            saved = errno;
            pthread_mutex_lock(&pool->mutex);
            --pool->holding;
            pthread_mutex_unlock(&pool->mutex);
            errno = saved;
        }
        break;
#ifdef XPERL_HAVE_NATIVE_RESOLVER
    case XW_RESOLVE: {
        struct addrinfo hints, *answers = NULL, *answer;
        size_t count = 0;
        memset(&hints, 0, sizeof(hints));
        hints.ai_family = job->family;
        hints.ai_socktype = job->socktype;
        hints.ai_protocol = job->protocol;
        hints.ai_flags = job->resolver_flags;
        job->resolver_error = getaddrinfo(job->path, job->service, &hints, &answers);
        saved = errno;
        if (job->resolver_error) {
            errno = job->resolver_error == EAI_SYSTEM ? saved : 0;
            break;
        }
        /* Only bounded C records survive publication. The resolver owns its
         * temporary list until we have copied it, then frees it here. */
        for (answer = answers; answer; answer = answer->ai_next) {
            size_t name_length = answer->ai_canonname ? strlen(answer->ai_canonname) : 0;
            if (count == XW_ADDRESS_LIMIT || answer->ai_addrlen > sizeof(struct sockaddr_storage)
                || name_length > 1024) {
                errno = EOVERFLOW;
                break;
            }
            struct xw_address *record = &job->addresses[count++];
            record->family = answer->ai_family;
            record->socktype = answer->ai_socktype;
            record->protocol = answer->ai_protocol;
            record->length = answer->ai_addrlen;
            memcpy(&record->address, answer->ai_addr, record->length);
            record->canonname[0] = 0;
            if (name_length) memcpy(record->canonname, answer->ai_canonname, name_length + 1);
        }
        saved = answer ? errno : 0;
        freeaddrinfo(answers);
        errno = saved;
        if (!saved) job->result = (ssize_t)count;
        break;
    }
#endif
    default:
        errno = EINVAL;
    }
done:
    saved = job->result < 0 ? errno : 0;
    if (job->operation == XW_OPEN && job->directory >= 0) {
        close(job->directory);
        job->directory = -1;
    }
    if (job->fd >= 0) {
        if (close(job->fd) < 0 && job->result >= 0) {
            job->result = -1;
            saved = errno;
        }
        job->fd = -1;
    }
    job->error = saved;
}

/* A job that will not execute still owns descriptors that must close. */
static void
xw_skip(struct xw_job *job, int error)
{
    job->result = -1;
    job->error = error;
    if (job->operation == XW_OPEN && job->directory >= 0) {
        close(job->directory);
        job->directory = -1;
    }
    if (job->fd >= 0) {
        close(job->fd);
        job->fd = -1;
    }
}

/* Queues a finished job for collection. The caller holds the mutex. The
 * pipe becomes readable when the first result is waiting. */
static void
xw_publish(struct xw_pool *pool, struct xw_job *job)
{
    job->next = NULL;
    if (pool->done_tail)
        pool->done_tail->next = job;
    else {
        char notification = 1;
        ssize_t written;
        pool->done = job;
        do { written = write(pool->notify[1], &notification, 1); }
        while (written < 0 && errno == EINTR);
    }
    pool->done_tail = job;
    pthread_cond_broadcast(&pool->condition);
}

/* Frees a pool nobody else can reach: its thread has stopped, or its last
 * job on libuv's pool has finished after the interpreter left. */
static void
xw_dispose(struct xw_pool *pool)
{
    while (pool->head) {
        struct xw_job *job = pool->head;
        pool->head = job->next;
        xw_job_free(job);
    }
    while (pool->done) {
        struct xw_job *job = pool->done;
        pool->done = job->next;
        xw_job_free(job);
    }
    close(pool->notify[1]);
    close(pool->notify[0]);
    if (pool->file_fd >= 0) {
        struct stat info;
        if (fstat(pool->file_fd, &info) == 0
            && info.st_dev == pool->file_info.st_dev && info.st_ino == pool->file_info.st_ino)
            close(pool->file_fd);
    }
    pthread_cond_destroy(&pool->condition);
    pthread_mutex_destroy(&pool->mutex);
    free(pool);
}

static void *
xw_run(void *argument)
{
    struct xw_pool *pool = (struct xw_pool *)argument;
    for (;;) {
        struct xw_job *job;
        int cancelled;
        pthread_mutex_lock(&pool->mutex);
        while (!pool->head && !pool->stopping)
            pthread_cond_wait(&pool->condition, &pool->mutex);
        if (pool->stopping) {
            pthread_mutex_unlock(&pool->mutex);
            break;
        }
        job = pool->head;
        pool->head = job->next;
        if (!pool->head)
            pool->tail = NULL;
        --pool->queued;
        job->next = NULL;
        pool->active = job;
        cancelled = job->cancelled;
        pthread_mutex_unlock(&pool->mutex);

        if (!cancelled)
            xw_execute(job, pool);
        else
            xw_skip(job, ECANCELED);

        pthread_mutex_lock(&pool->mutex);
        pool->active = NULL;
        if (pool->stopping) {
            pthread_mutex_unlock(&pool->mutex);
            xw_job_free(job);
            break;
        }
        xw_publish(pool, job);
        pthread_mutex_unlock(&pool->mutex);
    }
    /* Shutdown never waits in Perl for a filesystem syscall. The last
     * worker disposes of queued work, undelivered results and its own pipe. */
    xw_dispose(pool);
    return NULL;
}

static void xw_fill(struct xw_pool *pool);

/* Runs one job on a libuv pool thread. A job started after its interpreter
 * stopped the pool does nothing, and the last job to finish then frees the
 * pool, so shutdown never waits for a syscall. Otherwise the job starts the
 * next queued one, so the queue advances whether or not the interpreter is
 * collecting results. */
static void
xw_pool_work(void *argument)
{
    struct xw_job *job = (struct xw_job *)argument;
    struct xw_pool *pool = job->pool;
    struct xw_job **link;
    int skip, last;

    pthread_mutex_lock(&pool->mutex);
    skip = job->cancelled ? ECANCELED : pool->stopping ? ECHILD : 0;
    pthread_mutex_unlock(&pool->mutex);

    if (skip)
        xw_skip(job, skip);
    else
        xw_execute(job, pool);

    pthread_mutex_lock(&pool->mutex);
    for (link = &pool->running; *link != job; link = &(*link)->next)
        ;
    *link = job->next;
    --pool->running_count;
    if (pool->active == job)
        pool->active = NULL;
    if (job->operation == XW_TEST_WAIT)
        pool->barrier = 0;
    if (pool->stopping) {
        last = !pool->running_count;
        pthread_mutex_unlock(&pool->mutex);
        xw_job_free(job);
        if (last)
            xw_dispose(pool);
        return;
    }
    xw_publish(pool, job);
    xw_fill(pool);
    pthread_mutex_unlock(&pool->mutex);
}

static struct xw_pool *
xw_new(int *error, uint64_t maximum_id, int file_fd, const struct stat *info)
{
    struct xw_pool *pool = (struct xw_pool *)calloc(1, sizeof(*pool));
    int result;
    if (!pool) { *error = ENOMEM; return NULL; }
    pool->notify[0] = pool->notify[1] = -1;
    pool->owner = getpid();
    pool->maximum_id = maximum_id;
    pool->file_fd = file_fd;
    if (info) pool->file_info = *info;
    result = pthread_mutex_init(&pool->mutex, NULL);
    if (result) { free(pool); *error = result; return NULL; }
    result = pthread_cond_init(&pool->condition, NULL);
    if (result) {
        pthread_mutex_destroy(&pool->mutex);
        free(pool); *error = result; return NULL;
    }
    if (pipe(pool->notify) < 0
        || fcntl(pool->notify[0], F_SETFL, O_NONBLOCK) < 0
        || fcntl(pool->notify[1], F_SETFL, O_NONBLOCK) < 0
        || fcntl(pool->notify[0], F_SETFD, FD_CLOEXEC) < 0
        || fcntl(pool->notify[1], F_SETFD, FD_CLOEXEC) < 0) {
        *error = errno;
        if (pool->notify[0] >= 0) close(pool->notify[0]);
        if (pool->notify[1] >= 0) close(pool->notify[1]);
        pthread_cond_destroy(&pool->condition);
        pthread_mutex_destroy(&pool->mutex);
        free(pool);
        return NULL;
    }
    return pool;
}

/* Frees a pool that never started work. A file pool's descriptor still
 * belongs to its caller. */
static void
xw_discard(struct xw_pool *pool)
{
    pool->file_fd = -1;
    xw_dispose(pool);
}

static struct xw_pool *
xw_create_owned(int *error, uint64_t maximum_id, int file_fd, const struct stat *info)
{
    struct xw_pool *pool = xw_new(error, maximum_id, file_fd, info);
    int result;
    sigset_t all_signals, previous_mask;
    pthread_attr_t attributes;
    if (!pool) return NULL;
    result = pthread_attr_init(&attributes);
    if (result) goto failed;
    result = pthread_attr_setdetachstate(&attributes, PTHREAD_CREATE_DETACHED);
    if (result) {
        pthread_attr_destroy(&attributes);
        goto failed;
    }
    /* Inherit blocked signals before the new thread can execute a Perl
     * signal handler without an interpreter context. Only its creator's
     * mask changes here, and it is restored before returning to Perl. */
    sigfillset(&all_signals);
    result = pthread_sigmask(SIG_BLOCK, &all_signals, &previous_mask);
    if (result) {
        pthread_attr_destroy(&attributes);
        goto failed;
    }
    result = pthread_create(&pool->thread, &attributes, xw_run, pool);
    pthread_sigmask(SIG_SETMASK, &previous_mask, NULL);
    pthread_attr_destroy(&attributes);
    if (result) goto failed;
    return pool;
failed:
    *error = result;
    xw_discard(pool);
    return NULL;
}

static struct xw_pool *
xw_create(int *error, uint64_t maximum_id)
{
    return xw_create_owned(error, maximum_id, -1, NULL);
}

/* Shares of libuv's pool that one interpreter may occupy at once, as
 * divisors of the pool size. Disk work may use half, as libuv allows its
 * own slow requests. Lookups get a smaller share of their own, so a hung
 * resolver neither holds back disk work nor, together with it, fills the
 * pool. With the default four threads that is one lookup at a time, as
 * the resolver thread allowed. */
#define XW_DISK_SHARE 2
#define XW_RESOLVE_SHARE 4

/* A service whose jobs run on libuv's process-wide pool. All interpreters
 * share that pool, so each runs at most its share of the threads at once
 * and keeps the rest of its work in its own queue. A started job holds its
 * thread until it returns, cancelled or not, and counts until then. */
static struct xw_pool *
xw_create_uv(int *error, uint64_t maximum_id, const struct xperl_uv_pool *uv,
             unsigned int share)
{
    struct xw_pool *pool = xw_new(error, maximum_id, -1, NULL);
    if (!pool) return NULL;
    pool->uv_loop = uv->loop_new(error);
    if (!pool->uv_loop) {
        xw_discard(pool);
        return NULL;
    }
    pool->uv = uv;
    pool->running_limit = uv->threads() / share;
    if (!pool->running_limit)
        pool->running_limit = 1;
    return pool;
}

static struct xw_pool *
xw_create_file(int fd, const struct stat *info, int *error)
{
    return xw_create_owned(error, UINT64_MAX, fd, info);
}

/* Credits cover queued, executing and undelivered requests. Reserve before
 * allocating a buffer, so a producer cannot outrun result collection. */
static int
xw_reserve(struct xw_pool *pool, size_t bytes, int *error)
{
    pthread_mutex_lock(&pool->mutex);
    if (pool->next_id >= pool->maximum_id) {
        pthread_mutex_unlock(&pool->mutex);
        *error = EOVERFLOW;
        return 0;
    }
    if (pool->outstanding >= XW_QUEUE_LIMIT || pool->stopping
        || bytes > XW_BYTE_LIMIT - pool->retained_bytes) {
        pthread_mutex_unlock(&pool->mutex);
        *error = EAGAIN;
        return 0;
    }
    ++pool->outstanding;
    pool->retained_bytes += bytes;
    pthread_mutex_unlock(&pool->mutex);
    return 1;
}

static void
xw_release(struct xw_pool *pool, size_t bytes)
{
    pthread_mutex_lock(&pool->mutex);
    --pool->outstanding;
    pool->retained_bytes -= bytes;
    pthread_mutex_unlock(&pool->mutex);
}

/* Starts queued jobs on libuv's pool while this interpreter is below its
 * share. The caller holds the mutex, which also keeps calls on the loop
 * from overlapping, so the owning interpreter and the pool threads that
 * finish its jobs may both call this. A cancelled job at the head finishes
 * without taking a pool thread. */
static void
xw_fill(struct xw_pool *pool)
{
    for (;;) {
        struct xw_job *job = pool->head;
        struct xw_job **link;
        int error;

        if (!job || pool->stopping
            || (!job->cancelled
                && (pool->barrier || pool->running_count >= pool->running_limit)))
            return;
        pool->head = job->next;
        if (!pool->head)
            pool->tail = NULL;
        --pool->queued;
        if (job->cancelled) {
            xw_skip(job, ECANCELED);
            xw_publish(pool, job);
            continue;
        }
        job->next = pool->running;
        pool->running = job;
        ++pool->running_count;
        pool->active = job;
        if (job->operation == XW_TEST_WAIT)
            pool->barrier = 1;

        error = pool->uv->submit(pool->uv_loop, xw_pool_work, job);
        if (!error)
            continue;

        /* No pool thread has the job, so it fails here. */
        for (link = &pool->running; *link != job; link = &(*link)->next)
            ;
        *link = job->next;
        --pool->running_count;
        if (pool->active == job)
            pool->active = NULL;
        if (job->operation == XW_TEST_WAIT)
            pool->barrier = 0;
        xw_skip(job, error);
        xw_publish(pool, job);
        return;
    }
}

static uint64_t
xw_submit(struct xw_pool *pool, struct xw_job *job)
{
    uint64_t id;
    pthread_mutex_lock(&pool->mutex);
    job->id = ++pool->next_id;
    job->pool = pool;
    id = job->id;
    if (pool->tail) pool->tail->next = job;
    else pool->head = job;
    pool->tail = job;
    ++pool->queued;
    pthread_cond_broadcast(&pool->condition);
    if (pool->uv)
        xw_fill(pool);
    pthread_mutex_unlock(&pool->mutex);
    return id;
}

/* Collection also retires the loop's finished submissions. */
static struct xw_job *
xw_take(struct xw_pool *pool)
{
    char buffer[64];
    ssize_t count;
    struct xw_job *jobs;
    pthread_mutex_lock(&pool->mutex);
    if (pool->uv)
        pool->uv->collect(pool->uv_loop);
    do { count = read(pool->notify[0], buffer, sizeof(buffer)); }
    while (count > 0 || (count < 0 && errno == EINTR));
    jobs = pool->done;
    pool->done = pool->done_tail = NULL;
    pthread_mutex_unlock(&pool->mutex);
    return jobs;
}

/* On libuv's pool a cancelled job still in the queue finishes at once, so
 * it holds neither its place nor its credits behind running work. */
static void
xw_cancel(struct xw_pool *pool, uint64_t id)
{
    struct xw_job *job, *previous = NULL;
    pthread_mutex_lock(&pool->mutex);
    if (pool->active && pool->active->id == id) pool->active->cancelled = 1;
    for (job = pool->running; job; job = job->next)
        if (job->id == id) job->cancelled = 1;
    for (job = pool->head; job; ) {
        struct xw_job *next = job->next;
        if (job->id == id) {
            job->cancelled = 1;
            if (pool->uv && !pool->stopping) {
                if (previous) previous->next = next;
                else pool->head = next;
                if (pool->tail == job) pool->tail = previous;
                --pool->queued;
                xw_skip(job, ECANCELED);
                xw_publish(pool, job);
                job = next;
                continue;
            }
        }
        previous = job;
        job = next;
    }
    for (job = pool->done; job; job = job->next)
        if (job->id == id) job->cancelled = 1;
    pthread_mutex_unlock(&pool->mutex);
}

/* Abandons the pool. A pool service frees its queued and undelivered jobs
 * here. Running jobs free themselves, and the last one frees the pool. Its
 * loop goes back to the UV extension, which keeps it until that work is
 * retired. */
static void
xw_stop(struct xw_pool *pool)
{
    const struct xperl_uv_pool *uv;
    struct xw_job *queued, *done;
    void *loop;
    int last;
    if (!pool || pool->owner != getpid()) return;
    pthread_mutex_lock(&pool->mutex);
    pool->stopping = 1;
    pthread_cond_broadcast(&pool->condition);
    uv = pool->uv;
    if (!uv) {
        pthread_mutex_unlock(&pool->mutex);
        return;
    }
    queued = pool->head;
    done = pool->done;
    pool->head = pool->tail = pool->done = pool->done_tail = NULL;
    pool->queued = 0;
    loop = pool->uv_loop;
    pool->uv_loop = NULL;
    last = !pool->running_count;
    pthread_mutex_unlock(&pool->mutex);

    while (queued) {
        struct xw_job *job = queued;
        queued = job->next;
        xw_job_free(job);
    }
    while (done) {
        struct xw_job *job = done;
        done = job->next;
        xw_job_free(job);
    }
    uv->release(loop);
    if (last)
        xw_dispose(pool);
}
#endif
