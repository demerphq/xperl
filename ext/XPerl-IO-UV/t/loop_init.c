#include <uv.h>
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/resource.h>
#include <sys/wait.h>
#include <unistd.h>

static int notifications;

static void
received(uv_signal_t *handle, int signum)
{
    if (signum != SIGUSR1) abort();
    ++notifications;
    uv_signal_stop(handle);
    uv_close((uv_handle_t *)handle, NULL);
}

static void
check_child(pid_t child)
{
    int status;
    if (child < 0) abort();
    for (int attempt = 0; attempt < 500; ++attempt) {
        pid_t done = waitpid(child, &status, WNOHANG);
        if (done == child) {
            if (!WIFEXITED(status) || WEXITSTATUS(status) != 0) abort();
            return;
        }
        if (done < 0 && errno != EINTR) abort();
        usleep(10000);
    }
    kill(child, SIGKILL);
    waitpid(child, &status, 0);
    abort();
}

int
main(void)
{
    struct rlimit limit;
    int descriptors[128], count = 0, extra;
    uv_loop_t loop = {0};
    uv_signal_t watcher;
    pid_t child;

    alarm(20);
    if (getrlimit(RLIMIT_NOFILE, &limit) || limit.rlim_cur < 32) return 77;
    if (limit.rlim_cur > 128) limit.rlim_cur = 128;
    if (setrlimit(RLIMIT_NOFILE, &limit)) return 77;
    while ((extra = open("/dev/null", O_RDONLY)) >= 0)
        descriptors[count++] = extra;
    if (errno != EMFILE || count < 4) return 2;
    close(descriptors[--count]);

    /* Epoll can open, but loop setup needs more descriptors. Neither
     * failed attempt may retain the one available descriptor. */
    for (int attempt = 0; attempt < 2; ++attempt) {
        int status = uv_loop_init(&loop);
        if (status != UV_EMFILE) {
            fprintf(stderr, "expected UV_EMFILE, got %s\n", uv_strerror(status));
            return 3;
        }
        extra = open("/dev/null", O_RDONLY);
        if (extra < 0) return 4;
        close(extra);
    }

    /* Fork must be safe after failed first-loop initialization. */
    child = fork();
    if (child == 0) _exit(0);
    check_child(child);
    while (count) close(descriptors[--count]);

    if (uv_loop_init(&loop) || uv_signal_init(&loop, &watcher)
        || uv_signal_start(&watcher, received, SIGUSR1)) return 5;

    /* A child with live signal watchers needs a working signal lock. */
    child = fork();
    if (child == 0) {
        alarm(10);
        if (uv_loop_fork(&loop) || kill(getpid(), SIGUSR1)) _exit(6);
        uv_run(&loop, UV_RUN_DEFAULT);
        if (notifications != 1 || uv_loop_close(&loop)) _exit(7);
        uv_library_shutdown();
        _exit(0);
    }
    check_child(child);
    if (kill(getpid(), SIGUSR1)) return 8;
    uv_run(&loop, UV_RUN_DEFAULT);
    if (notifications != 1 || uv_loop_close(&loop)) return 9;
    uv_library_shutdown();
    puts("loop initialization recovers and signal delivery survives fork");
    return 0;
}
