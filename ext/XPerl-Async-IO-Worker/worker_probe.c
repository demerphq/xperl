#include <pthread.h>
#include <signal.h>
#include <unistd.h>
#include <fcntl.h>
#include <stdint.h>
#include <sys/types.h>
#include <time.h>
#ifdef XPERL_PROBE_RESOLVER
#include <sys/socket.h>
#include <netdb.h>
#endif

static void *worker(void *argument) { return argument; }
int main(void)
{
    pthread_t thread;
    pthread_attr_t attributes;
    sigset_t signals;
    int descriptors[2];
    char byte = 0;
    struct timespec now;
    ssize_t (*read_at)(int, void *, size_t, off_t) = pread;
    ssize_t (*write_at)(int, const void *, size_t, off_t) = pwrite;
    uint64_t identifier = 0;
    pthread_attr_init(&attributes);
    pthread_attr_setdetachstate(&attributes, PTHREAD_CREATE_DETACHED);
    sigfillset(&signals);
    pthread_sigmask(SIG_BLOCK, &signals, 0);
#ifdef XPERL_PROBE_SIGPIPE
    sigemptyset(&signals);
    sigaddset(&signals, SIGPIPE);
    sigpending(&signals);
    now.tv_sec = now.tv_nsec = 0;
    sigtimedwait(&signals, 0, &now);
#endif
#ifdef XPERL_PROBE_RESOLVER
    struct addrinfo hints = {0}, *answers = 0;
    struct sockaddr_storage storage;
    int status = getaddrinfo("127.0.0.1", "80", &hints, &answers);
    if (!status) freeaddrinfo(answers);
    if (status == EAI_SYSTEM) return 1;
    byte += (char)sizeof(storage);
#endif
    clock_gettime(CLOCK_MONOTONIC, &now);
    pipe(descriptors);
    fcntl(descriptors[0], F_SETFD, FD_CLOEXEC);
    return pthread_create(&thread, &attributes, worker, 0)
        + (int)read_at(-1, &byte, 1, 0) + (int)write_at(-1, &byte, 1, 0)
        + (int)identifier;
}
