#ifndef _GNU_SOURCE
#  define _GNU_SOURCE
#endif
#include <dlfcn.h>
#include <errno.h>
#include <locale.h>
#include <stdlib.h>

locale_t
duplocale(locale_t source)
{
    if (source == LC_GLOBAL_LOCALE && getenv("PERL_TEST_FAIL_DUPLOCALE")) {
        errno = ENOMEM;
        return (locale_t)0;
    }

    locale_t (*dup)(locale_t) = (locale_t (*)(locale_t))
                                dlsym(RTLD_NEXT, "duplocale");
    if (!dup)
        abort();
    return dup(source);
}
