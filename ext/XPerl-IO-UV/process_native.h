/* Process callbacks retain only native state. Logical cancellation drops
 * the observer, while the service keeps the child until its exit callback
 * reaps it and every standard-stream close callback has finished. */
#define PROOF_PROCESSES 16
#define PROOF_PROCESS_BYTES (64 * 1024 * 1024)

struct proof_process {
    proof_process *next;
    proof_service *service;
    UV id;
    uv_process_t child;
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
proof_process_stop(proof_process *process, int error)
{
    if (!process->error) process->error = error;
    if (process->child_initialized && !process->exited)
        uv_process_kill(&process->child, SIGKILL);
    for (int i = 0; i < 3; ++i) proof_process_close_pipe(process, i);
    proof_process_notify(process);
}

static void
proof_process_exit(uv_process_t *child, int64_t status, int signal_number)
{
    proof_process *process = (proof_process *)child->data;
    process->exited = 1;
    process->exit_status = status;
    process->term_signal = signal_number;
    proof_process_close_pipe(process, 0);
    uv_close((uv_handle_t *)child, proof_process_closed);
    proof_process_notify(process);
}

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
    process->child_initialized = 1;
    ++process->references;
    error = uv_spawn(&service->loop, &process->child, &options);
    for (int i = 0; i < 3; ++i) {
        close(stdio[i].data.fd);
        descriptors[i][i == 0 ? 0 : 1] = -1;
    }
    if (error) {
        if (process->child.pid == 0) {
            process->exited = 1;
            uv_close((uv_handle_t *)&process->child, proof_process_closed);
        }
        goto failed;
    }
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
