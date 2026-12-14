/* The libuv thread pool as other XPerl extensions see it.
 *
 * libuv is linked statically into XPerl::Async::IO::UV. A second copy in
 * another extension would start a second process-wide pool, so the UV
 * extension publishes this table in PL_modglobal under XPERL_UV_POOL_KEY
 * when it boots with libuv. The value is an IV holding the table's
 * address. The table is static and lives as long as the process, since
 * the UV extension is never unloaded.
 *
 * A pool loop is private to its user, not the driver's event loop. It
 * exists only so that libuv can account for submitted work. libuv loops
 * are not thread safe, so the user must keep calls on one loop from
 * overlapping, but may make them from any thread of the process that
 * created it, including from work running on the pool. Work functions run
 * on pool threads with every signal blocked. They must not call Perl.
 *
 * This interface is internal to XPerl's own extensions and has no
 * compatibility guarantees. Users check the version before using it. */
#ifndef XPERL_UV_POOL_H
#define XPERL_UV_POOL_H

#define XPERL_UV_POOL_KEY "XPerl::Async::IO::UV::pool"
#define XPERL_UV_POOL_VERSION 1

struct xperl_uv_pool {
    int version;

    /* The number of pool threads libuv starts in this process. */
    unsigned int (*threads)(void);

    /* Returns a new loop, or NULL with a positive errno in *error. */
    void *(*loop_new)(int *error);

    /* Queues work(argument) on the pool. Returns 0 or a positive errno.
     * Started work cannot be cancelled, so work must dispose of its own
     * resources when its submitter has gone. */
    int (*submit)(void *loop, void (*work)(void *), void *argument);

    /* Retires finished submissions without waiting. */
    void (*collect)(void *loop);

    /* Gives the loop back. It is closed at once when no submission is
     * outstanding. Otherwise it is kept, reachable, until a later call
     * from the same process finds its work finished. It is never touched
     * from a forked child. */
    void (*release)(void *loop);
};

#endif
