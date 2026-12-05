/* Process callbacks retain only native state. Logical cancellation drops
 * the observer, while the service keeps the child until its exit callback
 * reaps it and every standard-stream close callback has finished.
 *
 * A child started with fork() belongs to the whole program: wait() and
 * waitpid(-1, ...) in Perl code can reap it before libuv does, and a
 * $SIG{CHLD} handler or SIGCHLD set to IGNORE takes over the notification
 * libuv relies on. libuv then never reports the exit.
 *
 * Where the kernel supports it, the service instead starts a supervisor
 * with clone3(), an exit signal of 0 and a pidfd. The kernel hides such a
 * child from wait calls that do not ask for __WALL or __WCLONE, sends no
 * SIGCHLD for it and never reaps it automatically. exec() would reset its
 * exit signal to SIGCHLD and undo all of that, so the supervisor never
 * execs. It starts the program as its own child, waits for it and writes
 * the wait status to a pipe the service watches. The program dies with the
 * supervisor through PR_SET_PDEATHSIG, so killing the supervisor through
 * its pidfd stops both. Kernels or sandboxes without clone3() keep libuv's
 * fork-based uv_spawn(). */
#ifdef WIN32
/* The service reports process completion through a notification pipe,
 * and Windows libuv cannot watch a pipe for readiness. Process capture
 * is unavailable there. This record keeps the shared entry points. */
#define PROOF_PROCESS_UNAVAILABLE 1

struct proof_process {
    proof_process *next;
    UV id;
    int notify[2], done[3], error, overflow, term_signal;
    int64_t exit_status;
    size_t length[3], used[3], requested;
    char *bytes[3];
};

static proof_process *
proof_process_find(proof_service *service, UV id)
{
    proof_process *process;
    for (process = service->processes; process; process = process->next)
        if (process->id == id) return process;
    return NULL;
}

static int
proof_process_terminal(proof_process *process)
{
    PERL_UNUSED_ARG(process);
    return 0;
}

static void
proof_process_release(proof_process *process)
{
    PERL_UNUSED_ARG(process);
}

static void
proof_process_shutdown(proof_service *service)
{
    PERL_UNUSED_ARG(service);
}

static int
proof_process_spawn(proof_service *service, UV id, char **arguments,
                    const char *input, size_t input_length, size_t output_limit, size_t error_limit)
{
    PERL_UNUSED_ARG(service);
    PERL_UNUSED_ARG(id);
    PERL_UNUSED_ARG(arguments);
    PERL_UNUSED_ARG(input);
    PERL_UNUSED_ARG(input_length);
    PERL_UNUSED_ARG(output_limit);
    PERL_UNUSED_ARG(error_limit);
    return UV_ENOSYS;
}
#else
#include <sys/wait.h>
#include <sys/syscall.h>
#include <sys/prctl.h>

#ifndef CLONE_PIDFD
#  define CLONE_PIDFD 0x00001000
#endif
#ifndef P_PIDFD
#  define P_PIDFD 3
#endif
#if defined(__NR_clone3) && defined(__NR_pidfd_send_signal) && defined(__WALL)
#  define PROOF_PROCESS_PIDFD 1
#endif

#define PROOF_PROCESSES 16
#define PROOF_PROCESS_BYTES (64 * 1024 * 1024)

struct proof_process {
    proof_process *next;
    proof_service *service;
    UV id;
    uv_process_t child;
    uv_poll_t exit_watch;
    int pidfd, status_fd;
    uv_pipe_t pipes[3];
    uv_write_t write;
    int notify[2], initialized, child_initialized, references;
    int exited, done[3], released, notified, error, overflow;
    int64_t exit_status;
    int term_signal;
    size_t length[3], used[3], reserved, requested;
    char *bytes[3];
    char scratch[65536];
};

static proof_process *
proof_process_find(proof_service *service, UV id)
{
    proof_process *process;
    for (process = service->processes; process; process = process->next)
        if (process->id == id) return process;
    return NULL;
}

static void
proof_process_free(proof_process *process)
{
    proof_service *service = process->service;
    proof_process **slot;
    if (!process->released || process->references) return;
    for (slot = &service->processes; *slot != process; slot = &(*slot)->next) {}
    *slot = process->next;
    --service->process_count;
    service->process_bytes -= process->reserved;
    for (int i = 0; i < 3; ++i) free(process->bytes[i]);
    if (process->pidfd >= 0) close(process->pidfd);
    if (process->status_fd >= 0) close(process->status_fd);
    if (process->notify[0] >= 0) close(process->notify[0]);
    if (process->notify[1] >= 0) close(process->notify[1]);
    free(process);
}

static void
proof_process_closed(uv_handle_t *handle)
{
    proof_process *process = (proof_process *)handle->data;
    --process->references;
    proof_process_free(process);
}

static void
proof_process_close_pipe(proof_process *process, int index)
{
    process->done[index] = 1;
    if (index < process->initialized
        && !uv_is_closing((uv_handle_t *)&process->pipes[index]))
        uv_close((uv_handle_t *)&process->pipes[index], proof_process_closed);
}

static int
proof_process_terminal(proof_process *process)
{
    return process->exited && process->done[0] && process->done[1] && process->done[2];
}

static void
proof_process_notify(proof_process *process)
{
    if (!process->released && !process->notified && proof_process_terminal(process)) {
        char byte = 1;
        ssize_t result;
        do { result = write(process->notify[1], &byte, 1); }
        while (result < 0 && errno == EINTR);
        process->notified = 1;
    }
}

static void
proof_process_kill(proof_process *process)
{
#ifdef PROOF_PROCESS_PIDFD
    if (process->pidfd >= 0) {
        (void)syscall(__NR_pidfd_send_signal, process->pidfd, SIGKILL, NULL, 0);
        return;
    }
#endif
    uv_process_kill(&process->child, SIGKILL);
}

static void
proof_process_stop(proof_process *process, int error)
{
    if (!process->error) process->error = error;
    if (process->child_initialized && !process->exited)
        proof_process_kill(process);
    for (int i = 0; i < 3; ++i) proof_process_close_pipe(process, i);
    proof_process_notify(process);
}

/* Record the exit and close the handle that watched for it, which holds
 * one of the process references. */
static void
proof_process_exited(proof_process *process, uv_handle_t *watch,
                     int64_t status, int signal_number)
{
    process->exited = 1;
    process->exit_status = status;
    process->term_signal = signal_number;
    proof_process_close_pipe(process, 0);
    uv_close(watch, proof_process_closed);
    proof_process_notify(process);
}

static void
proof_process_exit(uv_process_t *child, int64_t status, int signal_number)
{
    proof_process_exited((proof_process *)child->data, (uv_handle_t *)child,
        status, signal_number);
}

#ifdef PROOF_PROCESS_PIDFD

/* Set once clone3() is refused, so later spawns go straight to uv_spawn(). */
static int proof_process_clone3_missing;

static long
proof_process_clone3(uint64_t flags, int *pidfd, int exit_signal)
{
    struct {
        uint64_t flags, pidfd, child_tid, parent_tid;
        uint64_t exit_signal, stack, stack_size, tls;
    } clone_arguments;

    memset(&clone_arguments, 0, sizeof(clone_arguments));
    clone_arguments.flags = flags;
    clone_arguments.pidfd = (uint64_t)(uintptr_t)pidfd;
    clone_arguments.exit_signal = (uint64_t)exit_signal;
    return syscall(__NR_clone3, &clone_arguments, sizeof(clone_arguments));
}

static void
proof_process_report(int fd, int value)
{
    while (write(fd, &value, sizeof(value)) < 0 && errno == EINTR) {}
}

/* Wait for the supervisor to exit and collect it. Nothing else can wait
 * for it, so a failure here is reported rather than ignored. */
static void
proof_process_reap(proof_process *process)
{
    siginfo_t info;
    int result;

    memset(&info, 0, sizeof(info));
    do {
        result = waitid((idtype_t)P_PIDFD, (id_t)process->pidfd, &info, WEXITED | __WALL);
    } while (result < 0 && errno == EINTR);
    if (result < 0 && !process->error) process->error = uv_translate_sys_error(errno);
}

/* The supervisor writes the program's wait status and then exits. If it
 * was killed first, it took the program with it through PR_SET_PDEATHSIG. */
static void
proof_process_status_ready(uv_poll_t *watch, int poll_status, int events)
{
    proof_process *process = (proof_process *)watch->data;
    int status = 0;
    int64_t exit_status = 0;
    int signal_number = 0;
    ssize_t count;
    PERL_UNUSED_ARG(poll_status);
    PERL_UNUSED_ARG(events);

    do {
        count = read(process->status_fd, &status, sizeof(status));
    } while (count < 0 && errno == EINTR);
    if (count < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) return;

    uv_poll_stop(watch);
    proof_process_reap(process);
    if (count == (ssize_t)sizeof(status) && WIFEXITED(status))
        exit_status = WEXITSTATUS(status);
    else if (count == (ssize_t)sizeof(status) && WIFSIGNALED(status))
        signal_number = WTERMSIG(status);
    else
        signal_number = SIGKILL;
    proof_process_exited(process, (uv_handle_t *)watch, exit_status, signal_number);
}

/* Runs in the program's process, which has skipped the C library's fork
 * handlers. Use only system calls until exec, and report a failure as an
 * errno value on error_fd. */
static void
proof_process_child(char **arguments, const int *descriptors, int error_fd)
{
    int moved[3];
    sigset_t none;

    /* A source descriptor may itself be 0, 1 or 2 when Perl closed a
     * standard stream. Move every source above 2 before installing any,
     * so one dup2() cannot overwrite a source still needed. */
    for (int i = 0; i < 3; ++i) {
        moved[i] = descriptors[i];
        if (moved[i] < 3) {
            moved[i] = fcntl(descriptors[i], F_DUPFD_CLOEXEC, 3);
            if (moved[i] < 0) goto failed;
        }
    }
    for (int i = 0; i < 3; ++i)
        if (dup2(moved[i], i) < 0) goto failed;

    for (int signal_number = 1; signal_number < 32; ++signal_number)
        if (signal_number != SIGKILL && signal_number != SIGSTOP)
            (void)signal(signal_number, SIG_DFL);
    sigemptyset(&none);
    if (sigprocmask(SIG_SETMASK, &none, NULL) < 0) goto failed;

    execvp(arguments[0], arguments);

  failed:
    proof_process_report(error_fd, errno);
    _exit(127);
}

/* Runs in the supervisor. It starts the program as its own child, drops
 * every descriptor except the status pipe so it keeps none of the
 * program's files open, waits, and reports the wait status. */
static void
proof_process_supervisor(char **arguments, const int *descriptors,
                         int error_fd, int status_fd)
{
    pid_t supervisor = getpid();
    struct sigaction default_action;
    long child;
    int status;
    long result;

    /* The supervisor inherits the program's SIGCHLD disposition. IGNORE or
     * SA_NOCLDWAIT would let the kernel discard the status it waits for. */
    memset(&default_action, 0, sizeof(default_action));
    default_action.sa_handler = SIG_DFL;
    sigemptyset(&default_action.sa_mask);
    (void)sigaction(SIGCHLD, &default_action, NULL);

    child = proof_process_clone3(0, NULL, SIGCHLD);

    if (child == 0) {
        /* Die with the supervisor, which is how the service kills the
         * program. Check the parent afterwards in case it already died. */
        if (prctl(PR_SET_PDEATHSIG, SIGKILL) < 0 || getppid() != supervisor)
            _exit(127);
        proof_process_child(arguments, descriptors, error_fd);
    }
    if (child < 0) {
        proof_process_report(error_fd, errno);
        _exit(127);
    }

    /* The parent waits for EOF on the error pipe, so this must close it.
     * Kernels before close_range() get a loop over the descriptor limit. */
    {
        int closed = 0;
#ifdef __NR_close_range
        closed = (status_fd == 0
                || syscall(__NR_close_range, 0U, (unsigned)status_fd - 1, 0U) == 0)
            && syscall(__NR_close_range, (unsigned)status_fd + 1, ~0U, 0U) == 0;
#endif
        if (!closed) {
            long limit = sysconf(_SC_OPEN_MAX);
            if (limit < 0 || limit > (1L << 20)) limit = 1L << 20;
            for (long fd = 0; fd < limit; ++fd)
                if (fd != status_fd) (void)close((int)fd);
        }
    }

    do {
        result = waitpid((pid_t)child, &status, 0);
    } while (result < 0 && errno == EINTR);
    if (result == child) proof_process_report(status_fd, status);
    _exit(0);
}

/* Start the program under a supervisor the rest of the program cannot wait
 * for. Returns UV_ENOSYS when clone3() is unavailable so the caller can use
 * uv_spawn() instead. */
static int
proof_process_clone(proof_process *process, char **arguments, const int *descriptors)
{
    int error_pipe[2], status_pipe[2];
    int pidfd = -1;
    int child_error = 0;
    int saved;
    long pid;
    ssize_t count;
    sigset_t blocked, previous;

    if (proof_process_clone3_missing) return UV_ENOSYS;
    if (pipe2(error_pipe, O_CLOEXEC) < 0) return uv_translate_sys_error(errno);
    if (pipe2(status_pipe, O_CLOEXEC) < 0) {
        saved = errno;
        close(error_pipe[0]);
        close(error_pipe[1]);
        return uv_translate_sys_error(saved);
    }

    /* As in libuv, start with signals blocked so no handler runs before the
     * program resets them, except those that report program faults. The
     * supervisor keeps them blocked; SIGKILL still ends it. */
    sigfillset(&blocked);
    sigdelset(&blocked, SIGKILL);
    sigdelset(&blocked, SIGSTOP);
    sigdelset(&blocked, SIGTRAP);
    sigdelset(&blocked, SIGSEGV);
    sigdelset(&blocked, SIGBUS);
    sigdelset(&blocked, SIGILL);
    sigdelset(&blocked, SIGSYS);
    sigdelset(&blocked, SIGABRT);
    pthread_sigmask(SIG_BLOCK, &blocked, &previous);

    pid = proof_process_clone3(CLONE_PIDFD, &pidfd, 0);
    if (pid == 0)
        proof_process_supervisor(arguments, descriptors, error_pipe[1], status_pipe[1]);
    saved = errno;

    pthread_sigmask(SIG_SETMASK, &previous, NULL);
    close(error_pipe[1]);
    close(status_pipe[1]);
    if (pid < 0) {
        close(error_pipe[0]);
        close(status_pipe[0]);
        /* Seccomp profiles that predate clone3() refuse it with ENOSYS or
         * EPERM. Neither means fork() would fail too. */
        if (saved == ENOSYS || saved == EPERM) {
            proof_process_clone3_missing = 1;
            return UV_ENOSYS;
        }
        return uv_translate_sys_error(saved);
    }
    process->pidfd = pidfd;
    process->status_fd = status_pipe[0];

    /* The error pipe reaches EOF once the program has exec'd and the
     * supervisor has closed its copy. */
    do {
        count = read(error_pipe[0], &child_error, sizeof(child_error));
    } while (count < 0 && errno == EINTR);
    saved = errno;
    close(error_pipe[0]);
    if (count == 0) return 0;

    if (count < 0) (void)syscall(__NR_pidfd_send_signal, pidfd, SIGKILL, NULL, 0);
    proof_process_reap(process);
    close(process->status_fd);
    close(pidfd);
    process->status_fd = process->pidfd = -1;
    if (count == (ssize_t)sizeof(child_error)) return uv_translate_sys_error(child_error);
    return uv_translate_sys_error(count < 0 ? saved : EIO);
}

#endif

static void
proof_process_alloc(uv_handle_t *handle, size_t suggested, uv_buf_t *buffer)
{
    proof_process *process = (proof_process *)handle->data;
    PERL_UNUSED_ARG(suggested);
    *buffer = uv_buf_init(process->scratch, sizeof(process->scratch));
}

static void
proof_process_read(uv_stream_t *stream, ssize_t count, const uv_buf_t *buffer)
{
    proof_process *process = (proof_process *)stream->data;
    int index = stream == (uv_stream_t *)&process->pipes[1] ? 1 : 2;
    PERL_UNUSED_ARG(buffer);
    if (count > 0) {
        if ((size_t)count > process->length[index] - process->used[index]) {
            process->overflow = index;
            process->requested = process->used[index] + (size_t)count;
            proof_process_stop(process, UV_ENOBUFS);
            return;
        }
        memcpy(process->bytes[index] + process->used[index], process->scratch, (size_t)count);
        process->used[index] += (size_t)count;
    }
    else if (count < 0) {
        if (count != UV_EOF) proof_process_stop(process, (int)count);
        else proof_process_close_pipe(process, index);
        proof_process_notify(process);
    }
}

static void
proof_process_written(uv_write_t *write_request, int status)
{
    proof_process *process = (proof_process *)write_request->data;
    if (status && status != UV_EPIPE && !process->released && !process->exited)
        proof_process_stop(process, status);
    proof_process_close_pipe(process, 0);
    proof_process_notify(process);
}

static void
proof_process_release(proof_process *process)
{
    process->released = 1;
    proof_process_stop(process, UV_ECANCELED);
    proof_process_free(process);
}

static void
proof_process_shutdown(proof_service *service)
{
    proof_process *process = service->processes;
    while (process) {
        proof_process *next = process->next;
        proof_process_release(process);
        process = next;
    }
}

static int
proof_process_spawn(proof_service *service, UV id, char **arguments,
                    const char *input, size_t input_length, size_t output_limit, size_t error_limit)
{
    proof_process *process;
    uv_process_options_t options;
    uv_stdio_container_t stdio[3];
    int descriptors[3][2] = {{-1, -1}, {-1, -1}, {-1, -1}};
    int error = 0;
    size_t reserved = input_length + output_limit + error_limit;
    if (service->process_count == PROOF_PROCESSES
        || reserved > PROOF_PROCESS_BYTES - service->process_bytes)
        return UV_EAGAIN;
    process = (proof_process *)calloc(1, sizeof(*process));
    if (!process) return UV_ENOMEM;
    process->service = service;
    process->id = id;
    process->notify[0] = process->notify[1] = -1;
    process->pidfd = process->status_fd = -1;
    process->reserved = reserved;
    process->length[0] = input_length;
    process->length[1] = output_limit;
    process->length[2] = error_limit;
    process->next = service->processes;
    service->processes = process;
    ++service->process_count;
    service->process_bytes += reserved;
    for (int i = 0; i < 3; ++i) {
        process->bytes[i] = (char *)malloc(process->length[i] ? process->length[i] : 1);
        if (!process->bytes[i]) { error = UV_ENOMEM; goto failed; }
    }
    if (input_length) memcpy(process->bytes[0], input, input_length);
    if (pipe2(process->notify, O_CLOEXEC | O_NONBLOCK) < 0) {
        error = uv_translate_sys_error(errno);
        goto failed;
    }
    memset(&options, 0, sizeof(options));
    memset(stdio, 0, sizeof(stdio));
    for (int i = 0; i < 3; ++i) {
        int parent = i == 0 ? 1 : 0;
        if (pipe2(descriptors[i], O_CLOEXEC) < 0) {
            error = uv_translate_sys_error(errno);
            goto failed;
        }
        error = uv_pipe_init(&service->loop, &process->pipes[i], 0);
        if (error) goto failed;
        ++process->initialized;
        ++process->references;
        process->pipes[i].data = process;
        error = uv_pipe_open(&process->pipes[i], descriptors[i][parent]);
        if (error) goto failed;
        descriptors[i][parent] = -1;
        stdio[i].flags = UV_INHERIT_FD;
        stdio[i].data.fd = descriptors[i][1 - parent];
    }
    options.file = arguments[0];
    options.args = arguments;
    options.stdio = stdio;
    options.stdio_count = 3;
    options.exit_cb = proof_process_exit;
    process->child.data = process;
    ++process->references;
    error = UV_ENOSYS;
#ifdef PROOF_PROCESS_PIDFD
    {
        int inherited[3];
        for (int i = 0; i < 3; ++i) inherited[i] = stdio[i].data.fd;
        error = proof_process_clone(process, arguments, inherited);
    }
#endif
    if (error == UV_ENOSYS) {
        process->child_initialized = 1;
        error = uv_spawn(&service->loop, &process->child, &options);
        if (error && process->child.pid == 0) {
            process->exited = 1;
            uv_close((uv_handle_t *)&process->child, proof_process_closed);
        }
    }
#ifdef PROOF_PROCESS_PIDFD
    else if (error) {
        /* No child exists, so the reference taken for its handle is unused. */
        --process->references;
        process->exited = 1;
    }
    else {
        process->exit_watch.data = process;
        error = uv_poll_init(&service->loop, &process->exit_watch, process->status_fd);
        if (!error) {
            process->child_initialized = 1;
            error = uv_poll_start(&process->exit_watch, UV_READABLE,
                proof_process_status_ready);
        }
        if (error) {
            proof_process_kill(process);
            proof_process_reap(process);
            process->exited = 1;
            if (process->child_initialized)
                uv_close((uv_handle_t *)&process->exit_watch, proof_process_closed);
            else
                --process->references;
        }
    }
#endif
    for (int i = 0; i < 3; ++i) {
        close(stdio[i].data.fd);
        descriptors[i][i == 0 ? 0 : 1] = -1;
    }
    if (error) goto failed;
    for (int i = 1; i < 3; ++i) {
        error = uv_read_start((uv_stream_t *)&process->pipes[i], proof_process_alloc, proof_process_read);
        if (error) goto failed;
    }
    if (input_length) {
        uv_buf_t buffer = uv_buf_init(process->bytes[0], (unsigned int)input_length);
        process->write.data = process;
        error = uv_write(&process->write, (uv_stream_t *)&process->pipes[0],
            &buffer, 1, proof_process_written);
        if (error) goto failed;
    }
    else proof_process_close_pipe(process, 0);
    return 0;
failed:
    for (int i = 0; i < 3; ++i)
        for (int end = 0; end < 2; ++end)
            if (descriptors[i][end] >= 0) close(descriptors[i][end]);
    if (!process->child_initialized) process->exited = 1;
    proof_process_stop(process, error);
    return error;
}
#endif
