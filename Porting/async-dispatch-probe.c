#define PERL_NO_GET_CONTEXT
#include "EXTERN.h"
#include "perl.h"
#include "XSUB.h"
#include "uv.h"
#include <stdint.h>
#include <time.h>
#include <stdlib.h>

static _Thread_local int enabled;
static _Thread_local uint64_t calls, elapsed, longest;

int __real_uv_run(uv_loop_t *, uv_run_mode);

__attribute__((visibility("hidden")))
int
__wrap_uv_run(uv_loop_t *loop, uv_run_mode mode)
{
    struct timespec start, stop;
    uint64_t ns;
    int result;
    if (!enabled) return __real_uv_run(loop, mode);
    if (clock_gettime(CLOCK_MONOTONIC, &start)) abort();
    result = __real_uv_run(loop, mode);
    if (clock_gettime(CLOCK_MONOTONIC, &stop)) abort();
    ns = (uint64_t)(stop.tv_sec - start.tv_sec) * 1000000000
        + stop.tv_nsec - start.tv_nsec;
    ++calls;
    elapsed += ns;
    if (ns > longest) longest = ns;
    return result;
}

XS_EXTERNAL(xperl_async_dispatch_snapshot);
XS_EXTERNAL(xperl_async_dispatch_snapshot)
{
    dXSARGS;
    AV *row;
    if (items != 1) XSRETURN_UNDEF;
    enabled = SvTRUE(ST(0));
    if (enabled) calls = elapsed = longest = 0;
    row = newAV();
    ST(0) = sv_2mortal(newRV_noinc((SV *)row));
    av_push(row, newSVuv(calls));
    av_push(row, newSVnv((NV)elapsed / 1e9));
    av_push(row, newSVnv((NV)longest / 1e9));
    XSRETURN(1);
}
