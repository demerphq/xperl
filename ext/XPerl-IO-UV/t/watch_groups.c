#include <uv.h>
#include <errno.h>
#include <stdlib.h>

void *__real_calloc(size_t, size_t);
int __real_uv_poll_start(uv_poll_t *, int, uv_poll_cb);

void *
__wrap_calloc(size_t count, size_t size)
{
    static int calls;
    /* Adding a new mask on an existing watch allocates the subscription,
     * then the group. Fail the latter while the old observation is live. */
    if (getenv("XPERL_TEST_FAIL_WATCH_GROUP") && ++calls == 2) {
        errno = ENOMEM;
        return NULL;
    }
    return __real_calloc(count, size);
}

int
__wrap_uv_poll_start(uv_poll_t *handle, int events, uv_poll_cb callback)
{
    if (getenv("XPERL_TEST_FAIL_WATCH_REARM"))
        return UV_ENOMEM;
    return __real_uv_poll_start(handle, events, callback);
}
