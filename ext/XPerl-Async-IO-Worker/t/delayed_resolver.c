#ifndef _GNU_SOURCE
# define _GNU_SOURCE
#endif
#include <dlfcn.h>
#include <errno.h>
#include <netdb.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

int xperl_delayed_resolver_probe(void) { return 1; }

int
getaddrinfo(const char *host, const char *service, const struct addrinfo *hints,
            struct addrinfo **answers)
{
    typedef int (*resolver)(const char *, const char *, const struct addrinfo *, struct addrinfo **);
    resolver next;
    void *symbol = dlsym(RTLD_NEXT, "getaddrinfo");
    int result;
    char byte = 'r';
    ssize_t count;
    if (!symbol) return EAI_SYSTEM;
    memcpy(&next, &symbol, sizeof next);
    if (!host || strcmp(host, "xperl-delayed-resolver.invalid"))
        return next(host, service, hints, answers);

    /* Hold a real allocated answer across interpreter destruction. No
     * external DNS server or resolver timeout controls this test. */
    result = next("127.0.0.1", service, hints, answers);
    if (result) return result;
    do { count = write(atoi(getenv("XPERL_RESOLVER_READY_FD")), &byte, 1); }
    while (count < 0 && errno == EINTR);
    if (count == 1) {
        do { count = read(atoi(getenv("XPERL_WORKER_RELEASE_FD")), &byte, 1); }
        while (count < 0 && errno == EINTR);
    }
    if (count == 1) return 0;
    freeaddrinfo(*answers);
    *answers = NULL;
    return EAI_SYSTEM;
}
