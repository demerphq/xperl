#include <uv.h>
#include <fcntl.h>
#include <unistd.h>
#include <sys/socket.h>
#include <stdlib.h>
#include <stdio.h>

static int fail_resize, failures, notifications;
struct observation { int expected; };

static void *
resize(void *pointer, size_t size)
{
    if (fail_resize) {
        fail_resize = 0;
        ++failures;
        return NULL;
    }
    return realloc(pointer, size);
}

static void
ready(uv_poll_t *handle, int status, int events)
{
    struct observation *observation = handle->data;
    if (status || events != observation->expected) abort();
    ++notifications;
    uv_poll_stop(handle);
}

int
main(void)
{
    uv_loop_t loop;
    uv_poll_t first, second, abandoned;
    struct observation input = { UV_READABLE }, output = { UV_WRITABLE };
    int a[2], b[2], high, extra, status;
    if (uv_replace_allocator(malloc, resize, calloc, free) || uv_loop_init(&loop)) return 2;
    if (pipe(a) || socketpair(AF_UNIX, SOCK_STREAM, 0, b)) return 2;
    if (uv_poll_init(&loop, &first, a[0]) || uv_poll_start(&first, UV_READABLE, ready)) return 2;
    first.data = &input;

    /* Force growth after an existing watch has allocated the old table.
     * A failed realloc must leave that table and its watch usable. */
    high = fcntl(b[0], F_DUPFD_CLOEXEC, loop.nwatchers + 8);
    if (high < 0 || uv_poll_init(&loop, &second, high)) return 2;
    fail_resize = 1;
    status = uv_poll_start(&second, UV_READABLE, ready);
    if (status != UV_ENOMEM || failures != 1 || uv_is_active((uv_handle_t *)&second)) {
        fprintf(stderr, "expected allocation failure, got %d after %d failures\n", status, failures);
        return 1;
    }
    second.data = &output;
    if (uv_poll_start(&second, UV_WRITABLE, ready)) return 2;
    extra = fcntl(b[0], F_DUPFD_CLOEXEC, loop.nwatchers + 8);
    if (extra < 0 || uv_poll_init(&loop, &abandoned, extra)) return 2;
    fail_resize = 1;
    if (uv_poll_start(&abandoned, UV_READABLE, ready) != UV_ENOMEM
        || uv_is_active((uv_handle_t *)&abandoned) || failures != 2) return 5;
    uv_close((uv_handle_t *)&abandoned, NULL);
    close(extra);
    if (write(a[1], "a", 1) != 1 || write(b[1], "b", 1) != 1) return 2;
    for (int attempt = 0; attempt < 10 && notifications != 2; ++attempt)
        uv_run(&loop, UV_RUN_NOWAIT);
    if (notifications != 2) return 3;
    uv_close((uv_handle_t *)&first, NULL);
    uv_close((uv_handle_t *)&second, NULL);
    close(high);
    close(a[0]);
    close(a[1]);
    close(b[0]);
    close(b[1]);
    uv_run(&loop, UV_RUN_NOWAIT);
    if (uv_loop_close(&loop)) return 4;
    puts("poll allocation failure preserves watches and permits retry");
    return 0;
}
