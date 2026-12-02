#include "uv.h"
#include <errno.h>
#include <stdlib.h>
#include <string.h>

static int
fault(const char *mode)
{
    const char *selected = getenv("XPERL_UV_ADOPT_FAULT");
    if (!selected) selected = getenv("XPERL_UV_SUBMIT_FAULT");
    return selected && strcmp(selected, mode) == 0;
}

void *__real_calloc(size_t, size_t);
void *
__wrap_calloc(size_t count, size_t size)
{
    if (fault("allocation")) {
        errno = ENOMEM;
        return NULL;
    }
    return __real_calloc(count, size);
}

void *__real_malloc(size_t);
void *
__wrap_malloc(size_t size)
{
    if (fault("buffer")) {
        errno = ENOMEM;
        return NULL;
    }
    return __real_malloc(size);
}

int __real_uv_pipe_init(uv_loop_t *, uv_pipe_t *, int);
int
__wrap_uv_pipe_init(uv_loop_t *loop, uv_pipe_t *handle, int ipc)
{
    return fault("init") ? UV_ENOMEM : __real_uv_pipe_init(loop, handle, ipc);
}

int __real_uv_tcp_init(uv_loop_t *, uv_tcp_t *);
int
__wrap_uv_tcp_init(uv_loop_t *loop, uv_tcp_t *handle)
{
    return fault("init") ? UV_ENOMEM : __real_uv_tcp_init(loop, handle);
}

int __real_uv_pipe_open(uv_pipe_t *, uv_file);
int
__wrap_uv_pipe_open(uv_pipe_t *handle, uv_file fd)
{
    return fault("open") ? UV_EINVAL : __real_uv_pipe_open(handle, fd);
}

int __real_uv_tcp_open(uv_tcp_t *, uv_os_sock_t);
int
__wrap_uv_tcp_open(uv_tcp_t *handle, uv_os_sock_t fd)
{
    return fault("open") ? UV_EINVAL : __real_uv_tcp_open(handle, fd);
}

static uv_shutdown_cb shutdown_callback;

static void
shutdown_failed(uv_shutdown_t *request, int status)
{
    uv_shutdown_cb callback = shutdown_callback;
    (void)status;
    shutdown_callback = NULL;
    callback(request, UV_EIO);
}

int __real_uv_shutdown(uv_shutdown_t *, uv_stream_t *, uv_shutdown_cb);
int
__wrap_uv_shutdown(uv_shutdown_t *request, uv_stream_t *stream, uv_shutdown_cb callback)
{
    const char *mode = getenv("XPERL_UV_SHUTDOWN_FAULT");
    int result;
    if (mode && strcmp(mode, "submit") == 0) return UV_ENOMEM;
    if (!mode || strcmp(mode, "callback") != 0)
        return __real_uv_shutdown(request, stream, callback);
    shutdown_callback = callback;
    result = __real_uv_shutdown(request, stream, shutdown_failed);
    if (result) shutdown_callback = NULL;
    return result;
}

int __real_uv_cancel(uv_req_t *);
int
__wrap_uv_cancel(uv_req_t *request)
{
    return getenv("XPERL_UV_WITHDRAW_FAULT") ? UV_EIO : __real_uv_cancel(request);
}
