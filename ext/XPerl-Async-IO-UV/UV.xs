#ifdef WIN32
/* Include libuv's Windows headers before Perl's. Perl's Win32 headers
 * rename socket and descriptor functions, and libuv needs the system
 * declarations. Both use the lean Windows headers. */
#  define WIN32_LEAN_AND_MEAN
#  include <uv.h>
#endif
#define PERL_NO_GET_CONTEXT
/* Native records outlive their interpreter and are freed from owner-thread
 * cleanup. Keep the C runtime's allocator and descriptor functions instead
 * of XSUB.h's per-interpreter replacements on PERL_IMPLICIT_SYS builds. */
#define NO_XSLOCKS
#include "EXTERN.h"
#include "perl.h"
#include "XSUB.h"
#include "xperl_task_publish.h"
#ifdef USE_PERLIO
#  include "perliol.h"
#endif
#include <limits.h>
#include <errno.h>
#include <signal.h>
#ifdef WIN32
#  include <io.h>
/* These calls take Winsock handles here, not Perl's descriptors. */
#  undef getsockopt
#  undef getpeername
#  undef closesocket
#  undef recv
#  undef send
#  undef shutdown
#else
#  include <uv.h>
#  include <fcntl.h>
#  include <unistd.h>
#  include <sys/stat.h>
#  include <sys/socket.h>
#  include <pthread.h>
#  include <poll.h>
#  include "xperl_uv_pool.h"
#endif

/* Thread and process primitives. Unix uses POSIX threads with a key
 * destructor for owner-thread cleanup. Windows uses slim locks, condition
 * variables and a fiber-local slot, whose callback runs when the thread
 * exits. Windows has no fork, so its process ID never changes. */
#ifdef WIN32
typedef DWORD proof_pid_t;
typedef SRWLOCK proof_mutex_t;
typedef CONDITION_VARIABLE proof_cond_t;
typedef INIT_ONCE proof_once_t;
typedef DWORD proof_key_t;
#  define PROOF_MUTEX_INITIALIZER SRWLOCK_INIT
#  define PROOF_COND_INITIALIZER CONDITION_VARIABLE_INIT
#  define PROOF_ONCE_INIT INIT_ONCE_STATIC_INIT

static int
proof_mutex_init(proof_mutex_t *mutex)
{
    InitializeSRWLock(mutex);
    return 0;
}

static void
proof_mutex_destroy(proof_mutex_t *mutex)
{
    PERL_UNUSED_ARG(mutex);
}

static int
proof_mutex_lock(proof_mutex_t *mutex)
{
    AcquireSRWLockExclusive(mutex);
    return 0;
}

static int
proof_mutex_unlock(proof_mutex_t *mutex)
{
    ReleaseSRWLockExclusive(mutex);
    return 0;
}

static void
proof_cond_wait(proof_cond_t *condition, proof_mutex_t *mutex)
{
    if (!SleepConditionVariableSRW(condition, mutex, INFINITE, 0)) abort();
}

static void
proof_cond_broadcast(proof_cond_t *condition)
{
    WakeAllConditionVariable(condition);
}

typedef struct { void (*function)(void); } proof_once_call;

static BOOL CALLBACK
proof_once_trampoline(PINIT_ONCE once, PVOID parameter, PVOID *context)
{
    PERL_UNUSED_ARG(once);
    PERL_UNUSED_ARG(context);
    ((proof_once_call *)parameter)->function();
    return TRUE;
}

static int
proof_once(proof_once_t *once, void (*function)(void))
{
    proof_once_call call;
    call.function = function;
    return InitOnceExecuteOnce(once, proof_once_trampoline, &call, NULL)
        ? 0 : (int)GetLastError();
}

static void proof_thread_exit(void *pointer);

/* Windows calls fiber-local callbacks during process exit too, after
 * other threads have been terminated. Leave the native records to the
 * operating system then. Pinning the DLL keeps the callback loaded for
 * ordinary thread exits after its interpreters have gone. */
typedef BOOLEAN (NTAPI *proof_shutdown_query)(void);

static VOID NTAPI
proof_fls_exit(PVOID pointer)
{
    static proof_shutdown_query query;
    static int resolved;
    if (!resolved) {
        HMODULE ntdll = GetModuleHandleW(L"ntdll.dll");
        if (ntdll)
            query = (proof_shutdown_query)(void *)GetProcAddress(ntdll,
                "RtlDllShutdownInProgress");
        resolved = 1;
    }
    if (!pointer || (query && query())) return;
    proof_thread_exit(pointer);
}

static int
proof_key_create(proof_key_t *key)
{
    *key = FlsAlloc(proof_fls_exit);
    return *key == FLS_OUT_OF_INDEXES ? (int)GetLastError() : 0;
}

#  define proof_getspecific(key) FlsGetValue(key)

static int
proof_setspecific(proof_key_t key, void *value)
{
    return FlsSetValue(key, value) ? 0 : ENOMEM;
}

static proof_pid_t
proof_getpid(void)
{
    return GetCurrentProcessId();
}

static void
proof_pid_init(void)
{
}
#else
typedef pid_t proof_pid_t;
typedef pthread_mutex_t proof_mutex_t;
typedef pthread_cond_t proof_cond_t;
typedef pthread_once_t proof_once_t;
typedef pthread_key_t proof_key_t;
#  define PROOF_MUTEX_INITIALIZER PTHREAD_MUTEX_INITIALIZER
#  define PROOF_COND_INITIALIZER PTHREAD_COND_INITIALIZER
#  define PROOF_ONCE_INIT PTHREAD_ONCE_INIT
#  define proof_mutex_init(mutex) pthread_mutex_init(mutex, NULL)
#  define proof_mutex_destroy(mutex) pthread_mutex_destroy(mutex)
#  define proof_mutex_lock(mutex) pthread_mutex_lock(mutex)
#  define proof_mutex_unlock(mutex) pthread_mutex_unlock(mutex)
#  define proof_cond_wait(condition, mutex) pthread_cond_wait(condition, mutex)
#  define proof_cond_broadcast(condition) pthread_cond_broadcast(condition)
#  define proof_once(once, function) pthread_once(once, function)
#  define proof_getspecific(key) pthread_getspecific(key)
#  define proof_setspecific(key, value) pthread_setspecific(key, value)

static void proof_thread_exit(void *pointer);

static int
proof_key_create(proof_key_t *key)
{
    return pthread_key_create(key, proof_thread_exit);
}

/* glibc no longer caches getpid, and the fork checks below run on every
 * call. Keep the process ID here and refresh it in the child of a fork.
 * If the fork handler cannot be installed, ask the kernel each time. */
static volatile pid_t proof_cached_pid;
static bool proof_pid_cached;

static void
proof_pid_refresh(void)
{
    proof_cached_pid = getpid();
}

static void
proof_pid_init(void)
{
    proof_cached_pid = getpid();
    proof_pid_cached = pthread_atfork(NULL, NULL, proof_pid_refresh) == 0;
}

static pid_t
proof_getpid(void)
{
    return proof_pid_cached ? proof_cached_pid : getpid();
}
#endif
static proof_once_t proof_pid_once = PROOF_ONCE_INIT;

/* Descriptor identity. Unix compares device and inode numbers. Windows
 * sockets and pipes have neither, so Windows keys its indexes by the
 * caller's handle value and confirms a match by asking the kernel whether
 * two handles name the same object. Values alone are not enough because
 * a closed handle's value can be reused while our duplicate keeps the old
 * object alive.
 *
 * CompareObjectHandles arrived in Windows 10 1607. Without it a match
 * falls back to the caller's handle value at registration, so a socket
 * reached through two different caller handles goes unrecognized there. */
#ifdef WIN32
typedef UV proof_dev_t;
typedef UV proof_ino_t;

typedef BOOL (WINAPI *proof_compare_handles)(HANDLE, HANDLE);

static proof_compare_handles
proof_comparer(void)
{
    static proof_compare_handles compare;
    static int resolved;
    if (!resolved) {
        HMODULE kernel = GetModuleHandleW(L"kernelbase.dll");
        if (kernel)
            compare = (proof_compare_handles)(void *)GetProcAddress(kernel,
                "CompareObjectHandles");
        resolved = 1;
    }
    return compare;
}

/* Whether copy, our duplicate of the caller's handle registered, names
 * the same object as the caller's handle original. */
static bool
proof_same_object(HANDLE copy, HANDLE registered, HANDLE original)
{
    proof_compare_handles compare = proof_comparer();
    if (compare) return copy == original || compare(copy, original);
    return registered == original;
}

/* libuv polls a Windows socket with exclusive AFD requests, so each poll
 * handle's request cancels any other handle's request on that socket. Two
 * handles then resubmit and cancel each other without end, even from
 * separate loops. Watches and adopted streams therefore list each socket
 * they poll here, process-wide. A service shares one watch among its
 * subscriptions to a socket, and any other second poll is refused. */
typedef struct proof_polled proof_polled;
struct proof_polled {
    proof_polled *next;
    HANDLE copy, registered;    /* as for proof_same_object */
    const void *service;        /* the owning service */
    void *watch;                /* the owning watch, or NULL for a stream */
};

static proof_mutex_t proof_polled_lock = PROOF_MUTEX_INITIALIZER;
static proof_polled *proof_polled_list;

static proof_polled *
proof_poll_find(HANDLE original)
{
    proof_polled *entry;
    for (entry = proof_polled_list; entry; entry = entry->next)
        if (proof_same_object(entry->copy, entry->registered, original)) break;
    return entry;
}

/* Whether the caller's socket is polled: 0 if not, 1 if by this service
 * and 2 if by another. This service's watch is returned through watch. */
static int
proof_poll_busy(HANDLE original, const void *service, void **watch)
{
    proof_polled *entry;
    int busy;
    proof_mutex_lock(&proof_polled_lock);
    entry = proof_poll_find(original);
    busy = !entry ? 0 : entry->service == service ? 1 : 2;
    *watch = busy == 1 ? entry->watch : NULL;
    proof_mutex_unlock(&proof_polled_lock);
    return busy;
}

/* List a socket before its poll starts, unless another poll got there
 * first. */
static bool
proof_poll_claim(proof_polled *entry, HANDLE copy, HANDLE original,
                 const void *service, void *watch)
{
    bool claimed;
    proof_mutex_lock(&proof_polled_lock);
    claimed = !proof_poll_find(original);
    if (claimed) {
        entry->copy = copy;
        entry->registered = original;
        entry->service = service;
        entry->watch = watch;
        entry->next = proof_polled_list;
        proof_polled_list = entry;
    }
    proof_mutex_unlock(&proof_polled_lock);
    return claimed;
}

static void
proof_poll_release(proof_polled *entry)
{
    proof_polled **slot;
    proof_mutex_lock(&proof_polled_lock);
    for (slot = &proof_polled_list; *slot; slot = &(*slot)->next)
        if (*slot == entry) {
            *slot = entry->next;
            break;
        }
    proof_mutex_unlock(&proof_polled_lock);
}

/* Perl creates Winsock sockets as IFS handles, which are ordinary kernel
 * handles, so DuplicateHandle can copy them as it copies pipe handles.
 * Classify a handle as 1 for a socket, 2 for another pipe, or 0. */
static int
proof_handle_kind(HANDLE handle, int *socket_type)
{
    int length = sizeof(*socket_type);
    if (GetFileType(handle) != FILE_TYPE_PIPE) return 0;
    if (!getsockopt((SOCKET)handle, SOL_SOCKET, SO_TYPE, (char *)socket_type, &length))
        return 1;
    return 2;
}

static int
proof_duplicate_handle(HANDLE original, HANDLE *copy)
{
    HANDLE process = GetCurrentProcess();
    if (DuplicateHandle(process, original, process, copy, 0, FALSE, DUPLICATE_SAME_ACCESS))
        return 0;
    return uv_translate_sys_error((int)GetLastError());
}

static void
proof_close_handle(HANDLE handle, int socket)
{
    if (socket) closesocket((SOCKET)handle);
    else CloseHandle(handle);
}
#else
typedef dev_t proof_dev_t;
typedef ino_t proof_ino_t;
#endif

/* Readiness watches serve caller-owned handles without consuming bytes.
 * The separate completion-based stream experiment owns its descriptors
 * and buffers, with the bounded limits below. */
#define PROOF_BUFFER 65536
#define PROOF_STREAMS 16
#define PROOF_REQUESTS 128
#define PROOF_BYTES (16 * 1024 * 1024)
#define PROOF_WRITE_AUDIT 128

typedef struct proof_service proof_service;
typedef struct proof_owner proof_owner;
typedef struct proof_stream proof_stream;
typedef struct proof_request proof_request;
typedef struct proof_watch proof_watch;
typedef struct proof_interest proof_interest;
typedef struct proof_group proof_group;
typedef struct proof_process proof_process;

/* Group pending subscriptions by readiness mask so socket callbacks do
 * not walk every subscriber. Keep membership and admission order in the
 * snapshot while the driver delivers its rows in slices. */
enum { PROOF_MASKS = (UV_READABLE | UV_WRITABLE) + 1 };

/* The group links preserve admission order. hash_previous names the head
 * or predecessor's next field so cancellation can unlink an ID directly. */
struct proof_interest {
    proof_interest *next, *previous;
    proof_interest *hash_next, **hash_previous;
    proof_group *group;
    UV id;
    uint64_t order;
};

/* A pending group owns subscriptions admitted for the same mask. Moving
 * it to the ready list freezes that membership without visiting its rows.
 * Members stay in admission order until acknowledged or cancelled. */
struct proof_group {
    proof_interest *first, *last;
    proof_watch *watch;
    proof_group *ready_next, *ready_previous;
    int mask, status;
    bool ready, arm_error, same_batch_next;
};

struct proof_watch {
    proof_watch *next, **previous;
    proof_watch *hash_next, **hash_previous;
    proof_service *service;
    uv_poll_t handle;
    proof_group initial, *pending[PROOF_MASKS];
    size_t interest_count;
    uint64_t order;
    proof_dev_t device;
    proof_ino_t inode;
    int fd, socket, closing, armed;
#ifdef WIN32
    /* The duplicate socket. fd is 0 while it is open and -1 after. */
    HANDLE os_socket;
    proof_polled polled;
#endif
};

struct proof_request {
    proof_request *next;
    proof_stream *stream;
    union { uv_write_t write; uv_shutdown_t shutdown; } native;
    UV id;
    int kind, active, done, released, status, submitted;
    int cancel_called, cancel_status;
    size_t length, progress;
    uint64_t deadline;
    char *bytes;
};

struct proof_stream {
    proof_stream *next;
    proof_service *service;
    union {
        uv_tcp_t tcp;
        uv_pipe_t pipe;
#ifdef WIN32
        uv_poll_t poll;         /* an adopted socket, see proof_sock_ready */
#endif
    } handle;
    uv_stream_t *io;
    UV id;
    int closing, closed, end;
    proof_dev_t device;
    proof_ino_t inode;
    int mode, socket, write_closed, shutdown_status;
#ifdef WIN32
    HANDLE os_handle;       /* libuv's handle, for duplicate checks */
    SOCKET sock;            /* an adopted socket's duplicate */
    proof_polled polled;    /* its entry in the list of polled sockets */
    int sock_quiet;         /* the writer has seen unread input */
    int finish_pending, finish_status;  /* a write result for the next turn */
    size_t sent;            /* bytes the socket accepted for the writer */
    size_t send_limit;      /* the largest single send, see proof_sock_send */
#endif
    size_t used;
    char bytes[PROOF_BUFFER];
    proof_request *reader, *writer, *queued_writer, *shutdown;
};

struct proof_service {
    proof_service *tls_next;
    proof_service **tls_previous;
    proof_owner *owner;
    uv_loop_t loop;
    uv_timer_t timer;
#ifdef WIN32
    uv_idle_t deferred;     /* delivers adopted-socket results next turn */
#endif
    unsigned int references;
    proof_pid_t pid;
    proof_stream *streams;
    proof_request *requests;
    proof_watch *watches;
    proof_process *processes;
    size_t process_count, process_bytes;
    proof_watch **socket_index;
    proof_interest **interest_index;
    proof_group *ready_groups;
    size_t index_size, interest_count, extra_groups;
    size_t watch_count;
    size_t request_count, write_bytes, stream_count, retired;
    size_t cancelled_progress;
    struct {
        UV id;
        size_t progress;
        int known, status, submitted, cancel_called, cancel_status;
    } write_audit[PROOF_WRITE_AUDIT];
    size_t write_audit_next;
    int closing, native_closed, pause_exit;
};

/* The thread-local reference and each service keep this record alive.
 * Its lock protects service membership and both reference counts. */
struct proof_owner {
    proof_service *services;
    proof_mutex_t lock;
    unsigned int references;
    proof_pid_t pid;
};

#define MY_CXT_KEY "XPerl::Async::IO::UV::_context" XS_VERSION
typedef struct {
    void *owner;
    proof_service *service;
    UV next_id;
    int closed;
} my_cxt_t;
START_MY_CXT

static int proof_quiesce(proof_service *service);
static proof_key_t proof_thread_key;
static proof_once_t proof_thread_once = PROOF_ONCE_INIT;
static int proof_thread_error;
static proof_mutex_t proof_exit_lock = PROOF_MUTEX_INITIALIZER;
static proof_cond_t proof_exit_condition = PROOF_COND_INITIALIZER;
static int proof_exit_entered, proof_exit_released, proof_exit_finished;

static void
proof_release_owner(proof_owner *owner)
{
    unsigned int remaining;
    if (proof_mutex_lock(&owner->lock)) abort();
    assert(owner->references);
    remaining = --owner->references;
    if (proof_mutex_unlock(&owner->lock)) abort();
    if (!remaining) {
        assert(!owner->services);
        proof_mutex_destroy(&owner->lock);
        free(owner);
    }
}

static void
proof_release_reference(proof_service *service)
{
    proof_owner *owner = service->owner;
    unsigned int remaining;
    if (proof_mutex_lock(&owner->lock)) abort();
    assert(service->references);
    remaining = --service->references;
    if (proof_mutex_unlock(&owner->lock)) abort();
    if (!remaining) {
        assert(service->native_closed);
        free(service);
        proof_release_owner(owner);
    }
}

/* Transfer the list's native-cleanup reference to one shutdown caller.
 * The interpreter or thread keeps the owner record alive while
 * taking this lock. A caller taking the head must do so under the lock too:
 * another thread can otherwise remove and free it before we claim it. */
static proof_service *
proof_take_service(proof_owner *owner, proof_service *service)
{
    if (proof_mutex_lock(&owner->lock)) abort();
    if (!service) service = owner->services;
    if (service && service->tls_previous) {
        assert(service->owner == owner);
        *service->tls_previous = service->tls_next;
        if (service->tls_next)
            service->tls_next->tls_previous = service->tls_previous;
        service->tls_next = NULL;
        service->tls_previous = NULL;
    }
    else service = NULL;
    if (proof_mutex_unlock(&owner->lock)) abort();
    return service;
}

/* Interpreter teardown and thread exit can race. Either may claim final
 * cleanup. Only the claimant may drain and close the loop; the other path
 * releases its own reference. The pinned Linux backend permits this final
 * close after Perl execution has stopped. Live operations keep their thread
 * affinity, and close callbacks touch only native storage. */
static void
proof_thread_exit(void *pointer)
{
    proof_owner *owner = (proof_owner *)pointer;
    proof_service *service;
    if (owner->pid != proof_getpid()) return;
    while ((service = proof_take_service(owner, NULL))) {
        if (service->pause_exit) {
            proof_mutex_lock(&proof_exit_lock);
            proof_exit_entered = 1;
            while (!proof_exit_released)
                proof_cond_wait(&proof_exit_condition, &proof_exit_lock);
            proof_mutex_unlock(&proof_exit_lock);
        }
        if (proof_quiesce(service)) abort();
        {
            int paused = service->pause_exit;
            proof_release_reference(service);
            if (paused) {
                proof_mutex_lock(&proof_exit_lock);
                proof_exit_finished = 1;
                proof_mutex_unlock(&proof_exit_lock);
            }
        }
    }
    proof_release_owner(owner);
}

static void
proof_thread_key_init(void)
{
    proof_thread_error = proof_key_create(&proof_thread_key);
}

static int
proof_thread_contains(proof_service *service)
{
    proof_owner *owner = (proof_owner *)proof_getspecific(proof_thread_key);
    return owner && owner->pid == proof_getpid() && service->owner == owner;
}

static void
proof_thread_detach(proof_service *service)
{
    if (!proof_take_service(service->owner, service)) abort();
}

typedef enum {
    PROOF_ERROR_SYSTEM,
    PROOF_ERROR_LIBUV,
    PROOF_ERROR_FAILURE
} proof_error_domain;

/* Rejected adoption and submission have not transferred application data.
 * Shared service and watch setup cannot know the public operation's progress,
 * so its caller supplies that context when handling the failure. */
static void
proof_error(pTHX_ const char *operation, int error,
            proof_error_domain domain, bool progress_known, const char *detail)
{
    dSP;
    SV *exception;
    char name[128], message[256];
    const bool native = domain == PROOF_ERROR_LIBUV;
    ENTER;
    SAVETMPS;
    PUSHMARK(SP);
    XPUSHs(sv_2mortal(newSVpvs("XPerl::Exception")));
    XPUSHs(sv_2mortal(native ? newSVpvs("ERROR_ASYNC_IO_LIBUV")
        : domain == PROOF_ERROR_SYSTEM ? newSVpvs("ERROR_ASYNC_IO_SYSTEM_FAILURE")
        : newSVpvs("ERROR_ASYNC_IO_FAILURE")));
    XPUSHs(sv_2mortal(newSVpvs("operation")));
    XPUSHs(sv_2mortal(newSVpv(operation, 0)));
    XPUSHs(sv_2mortal(newSVpvs("message")));
    XPUSHs(sv_2mortal(newSVpv(detail ? detail : native
        ? uv_strerror_r(error, message, sizeof(message)) : strerror(error), 0)));
    XPUSHs(sv_2mortal(newSVpvs("errno")));
    XPUSHs(sv_2mortal(newSViv(native ? 0 : error)));
    XPUSHs(sv_2mortal(newSVpvs("transferred")));
    XPUSHs(sv_2mortal(newSVuv(0)));
    XPUSHs(sv_2mortal(newSVpvs("progress_known")));
    XPUSHs(sv_2mortal(newSVuv(progress_known ? 1 : 0)));
    if (native) {
        XPUSHs(sv_2mortal(newSVpvs("uv_status")));
        XPUSHs(sv_2mortal(newSViv(error)));
        XPUSHs(sv_2mortal(newSVpvs("uv_name")));
        XPUSHs(sv_2mortal(newSVpv(uv_err_name_r(error, name, sizeof(name)), 0)));
    }
    PUTBACK;
    call_pv("XPerl::Exception::_from_code", G_SCALAR);
    SPAGAIN;
    exception = SvREFCNT_inc(POPs);
    PUTBACK;
    FREETMPS;
    LEAVE;
    croak_sv(sv_2mortal(exception));
}

static void
proof_io_error(pTHX_ const char *operation, int error,
               proof_error_domain domain, bool progress_known)
{
    proof_error(aTHX_ operation, error, domain, progress_known, NULL);
}

static void
proof_failure(pTHX_ const char *operation, const char *message)
{
    proof_error(aTHX_ operation, 0, PROOF_ERROR_FAILURE, TRUE, message);
}

static void
proof_system_error(pTHX_ const char *operation, int error)
{
    proof_io_error(aTHX_ operation, error, PROOF_ERROR_SYSTEM, FALSE);
}

/* Limits include requests and storage awaiting physical retirement. A
 * rejected operation has not used either, even if older writes progressed. */
static void
proof_limit_error(pTHX_ const char *operation, const char *resource,
                  UV limit, UV used, UV requested)
{
    SV *exception = NULL;
    PERL_APPEND_ERROR_ASYNC_IO_LIMIT(&exception, operation, resource,
        limit, used, requested, 0, 0, 1);
    Perl_diag_throw_exception_slot(aTHX_ &exception);
}

static proof_owner *
proof_get_owner(pTHX)
{
    proof_owner *owner = (proof_owner *)proof_getspecific(proof_thread_key);
    int error;
    /* Never lock the parent's inherited owner record after fork. */
    if (owner && owner->pid == proof_getpid()) return owner;
    owner = (proof_owner *)calloc(1, sizeof(*owner));
    if (!owner) proof_system_error(aTHX_ "libuv owner allocation", ENOMEM);
    error = proof_mutex_init(&owner->lock);
    if (error) {
        free(owner);
        proof_system_error(aTHX_ "libuv owner initialization", error);
    }
    owner->references = 1;
    owner->pid = proof_getpid();
    error = proof_setspecific(proof_thread_key, owner);
    if (error) {
        proof_mutex_destroy(&owner->lock);
        free(owner);
        proof_system_error(aTHX_ "libuv owner registration", error);
    }
    return owner;
}

static int
proof_owned(pTHX)
{
    dMY_CXT;
#ifdef MULTIPLICITY
    return MY_CXT.owner == (void *)aTHX;
#else
    return 1;
#endif
}

static proof_service *
proof_get(pTHX)
{
    dMY_CXT;
    proof_service *service;
    proof_owner *owner;
    int error;
    if (!proof_owned(aTHX)) PERL_THROW_ERROR_ASYNC_LIBUV_INTERPRETER();
    if (MY_CXT.closed) PERL_THROW_ERROR_ASYNC_LIBUV_EXITING();
    service = MY_CXT.service;
    if (service) {
        if (service->pid != proof_getpid()) PERL_THROW_ERROR_ASYNC_LIBUV_FORKED();
        if (!proof_thread_contains(service))
            PERL_THROW_ERROR_ASYNC_LIBUV_THREAD();
        if (service->closing) PERL_THROW_ERROR_ASYNC_LIBUV_SERVICE_CLOSING();
        return service;
    }
    error = proof_once(&proof_thread_once, proof_thread_key_init);
    if (error || proof_thread_error)
        proof_system_error(aTHX_ "libuv owner cleanup initialization",
                           error ? error : proof_thread_error);
    owner = proof_get_owner(aTHX);
    service = (proof_service *)calloc(1, sizeof(*service));
    if (!service) proof_system_error(aTHX_ "libuv service allocation", ENOMEM);
    error = uv_loop_init(&service->loop);
    if (error) {
        free(service);
        proof_system_error(aTHX_ "libuv loop initialization", -error);
    }
    error = uv_timer_init(&service->loop, &service->timer);
    if (error) {
        uv_loop_close(&service->loop);
        free(service);
        proof_system_error(aTHX_ "libuv timer initialization", -error);
    }
#ifdef WIN32
    /* Handle initialization cannot fail on Windows. */
    (void)uv_idle_init(&service->loop, &service->deferred);
    service->deferred.data = service;
#endif
    service->references = 2;
    service->pid = proof_getpid();
    service->owner = owner;
    if (proof_mutex_lock(&owner->lock)) abort();
    ++owner->references;
    service->tls_next = owner->services;
    service->tls_previous = &owner->services;
    if (service->tls_next)
        service->tls_next->tls_previous = &service->tls_next;
    owner->services = service;
    if (proof_mutex_unlock(&owner->lock)) abort();
    MY_CXT.service = service;
    return service;
}

static proof_stream *
proof_find_stream(pTHX_ proof_service *service, UV id, const char *operation)
{
    proof_stream *stream;
    for (stream = service->streams; stream; stream = stream->next)
        if (stream->id == id && !stream->closing) return stream;
    proof_io_error(aTHX_ operation, EBADF, PROOF_ERROR_SYSTEM, TRUE);
    return NULL;
}

static proof_request *
proof_find_request(proof_service *service, UV id)
{
    proof_request *request;
    for (request = service->requests; request; request = request->next)
        if (request->id == id) return request;
    return NULL;
}

static void
proof_reap_stream(proof_stream *stream)
{
    proof_service *service = stream->service;
    proof_stream **slot;
    proof_request *request;
    if (!stream->closed) return;
    for (request = service->requests; request; request = request->next)
        if (request->stream == stream) return;
    for (slot = &service->streams; *slot != stream; slot = &(*slot)->next) {}
    *slot = stream->next;
    --service->stream_count;
    free(stream);
}

static void
proof_retire(proof_request *request)
{
    proof_stream *stream = request->stream;
    proof_service *service = stream->service;
    proof_request **slot;
    if (!request->released || request->active) return;
    if (request->kind == 2) {
        size_t index = service->write_audit_next++ % PROOF_WRITE_AUDIT;
        service->write_audit[index].id = request->id;
        service->write_audit[index].progress = request->progress;
        service->write_audit[index].known = request->done || !request->submitted;
        service->write_audit[index].status = request->status;
        service->write_audit[index].submitted = request->submitted;
        service->write_audit[index].cancel_called = request->cancel_called;
        service->write_audit[index].cancel_status = request->cancel_status;
    }
    for (slot = &service->requests; *slot != request; slot = &(*slot)->next) {}
    *slot = request->next;
    if (request->bytes) {
        service->write_bytes -= request->length;
        free(request->bytes);
    }
    --service->request_count;
    ++service->retired;
    free(request);
    proof_reap_stream(stream);
}

typedef struct {
    SV *backend, *token, *id;
    const char *token_key, *id_key;
    STRLEN token_length, id_length;
    HV *tokens, *requests, *errors;
    proof_request *request;
} proof_read_accept;

static bool
proof_map_matches(pTHX_ HV *map, const char *key, I32 length, UV expected)
{
    SV **entry = hv_fetch(map, key, length, 0);
    if (!entry) return FALSE;
    SV *value = *entry;
    return !SvMAGICAL(value) && SvIOK(value) && SvUV(value) == expected;
}

/* Input conversion may have cancelled the task or retired the service.
 * Refetch the request only after the task's publication storage is ready.
 * The facade maps distinguish a late completion from a reused run token. */
static bool
proof_validate_read(pTHX_ void *data, SV *payload, bool success)
{
    dMY_CXT;
    proof_read_accept *read = (proof_read_accept *)data;
    HV *backend = MUTABLE_HV(SvRV(read->backend));
    UV id = SvUV(read->id), token = SvUV(read->token);
    proof_service *service = MY_CXT.service;
    proof_request *request;
    read->tokens = S_task_plain_map(aTHX_ backend, STR_WITH_LEN("tokens"));
    read->requests = S_task_plain_map(aTHX_ backend, STR_WITH_LEN("requests"));
    read->errors = S_task_plain_map(aTHX_ backend, STR_WITH_LEN("timeout_errors"));
    if (!read->tokens || !read->requests || !read->errors) return FALSE;
    S_task_prepare_deletes(aTHX_ read->tokens, 1);
    S_task_prepare_deletes(aTHX_ read->requests, 1);
    S_task_prepare_deletes(aTHX_ read->errors, 1);
    if (!proof_map_matches(aTHX_ read->tokens, read->token_key, read->token_length, id)
        || !proof_map_matches(aTHX_ read->requests, read->id_key, read->id_length, token))
        return FALSE;
    if (!proof_owned(aTHX) || MY_CXT.closed || !service
        || (PL_signals & PERL_SIGNALS_UNSAFE_FLAG)
        || service->pid != proof_getpid() || !proof_thread_contains(service)
        || service->closing)
        return FALSE;
    request = proof_find_request(service, id);
    if (!request || request->kind != 1 || request->active || !request->done
        || request->released || request->status || request->stream->reader != request
        || request->progress > request->stream->used)
        return FALSE;
    if (success && (!SvPOK(payload) || SvUTF8(payload)
        || SvCUR(payload) != request->progress
        || memNE(SvPVX(payload), request->stream->bytes, request->progress)))
        return FALSE;
    S_task_hold_delete_value(aTHX_ read->tokens, read->token_key, read->token_length);
    S_task_hold_delete_value(aTHX_ read->requests, read->id_key, read->id_length);
    S_task_hold_delete_value(aTHX_ read->errors, read->id_key, read->id_length);
    read->request = request;
    return TRUE;
}

static void
proof_commit_read(pTHX_ void *data, bool success)
{
    proof_read_accept *read = (proof_read_accept *)data;
    proof_request *request = read->request;
    proof_stream *stream = request->stream;
    if (success) {
        stream->used -= request->progress;
        memmove(stream->bytes, stream->bytes + request->progress, stream->used);
    }
    stream->reader = NULL;
    request->released = 1;
    proof_retire(request);
    (void)hv_delete(read->tokens, read->token_key, read->token_length, G_DISCARD);
    (void)hv_delete(read->requests, read->id_key, read->id_length, G_DISCARD);
    (void)hv_delete(read->errors, read->id_key, read->id_length, G_DISCARD);
}

static void proof_start_write(proof_request *request);
static void proof_start_shutdown(proof_request *request);
#ifdef WIN32
static void proof_sock_send(proof_stream *stream, int status, bool immediate);
static void proof_sock_rearm(proof_stream *stream);
static void proof_sock_defer(proof_stream *stream);
#endif

static void
proof_write_finished(proof_request *request, int status, size_t progress)
{
    proof_stream *stream = request->stream;
    proof_request *next = stream->queued_writer;
    proof_request *shutdown = stream->shutdown;
    request->progress = progress;
    request->status = status;
    request->active = 0;
    request->done = 1;
    if (request->released)
        stream->service->cancelled_progress = request->progress;
    stream->writer = request->released ? NULL : request;
    stream->queued_writer = NULL;
    proof_retire(request);
    if (next) proof_start_write(next);
    if (shutdown && !shutdown->submitted && !shutdown->done)
        proof_start_shutdown(shutdown);
}

static void
proof_written(uv_write_t *write, int status)
{
    proof_write_finished((proof_request *)write->data, status, uv_write_nwritten(write));
}

static void
proof_start_write(proof_request *request)
{
    proof_stream *stream = request->stream;
    uv_buf_t buffer;
    int error;
    if (stream->closing || stream->service->closing) {
        request->status = UV_ECANCELED;
        request->done = 1;
        return;
    }
    if (request->deadline && uv_hrtime() >= request->deadline) {
        request->status = UV_ETIMEDOUT;
        request->done = 1;
        return;
    }
#ifdef WIN32
    if (stream->socket) {
        int size = 0, size_length = sizeof(size);
        if (getsockopt(stream->sock, SOL_SOCKET, SO_SNDBUF, (char *)&size, &size_length)
            || size <= 0)
            size = 65536;
        stream->send_limit = (size_t)size;
        stream->writer = request;
        stream->sent = 0;
        stream->sock_quiet = 0;
        request->submitted = 1;
        request->active = 1;
        proof_sock_send(stream, 0, FALSE);
        proof_sock_rearm(stream);
        return;
    }
#endif
    stream->writer = request;
    request->native.write.data = request;
    buffer = uv_buf_init(request->bytes, (unsigned int)request->length);
    error = uv_write(&request->native.write, stream->io, &buffer, 1, proof_written);
    if (error) {
        stream->writer = NULL;
        request->status = error;
        request->done = 1;
    }
    else {
        request->submitted = 1;
        request->active = 1;
    }
}

static void
proof_shutdown_finished(proof_request *request, int status)
{
    proof_stream *stream = request->stream;
    stream->shutdown_status = status;
    if (stream->shutdown == request) stream->shutdown = NULL;
    request->status = status;
    request->active = 0;
    request->done = 1;
    proof_retire(request);
}

static void
proof_shutdown_done(uv_shutdown_t *shutdown, int status)
{
    proof_shutdown_finished((proof_request *)shutdown->data, status);
}

/* A successor may still be waiting for a cancelled write's callback.
 * Submit that accepted write before asking libuv to drain the output. */
static void
proof_start_shutdown(proof_request *request)
{
    proof_stream *stream = request->stream;
    int error;
    if (stream->closing || stream->service->closing) error = UV_ECANCELED;
    else if (request->deadline && uv_hrtime() >= request->deadline) error = UV_ETIMEDOUT;
#ifdef WIN32
    else if (stream->socket) {
        /* The next turn shuts the socket down once its writer finishes. */
        error = 0;
        proof_sock_defer(stream);
    }
#endif
    else {
        request->native.shutdown.data = request;
        error = uv_shutdown(&request->native.shutdown, stream->io, proof_shutdown_done);
    }
    if (error) {
        if (stream->shutdown == request) stream->shutdown = NULL;
        request->status = error;
        request->done = 1;
    }
    else {
        stream->write_closed = 1;
        request->submitted = 1;
        request->active = 1;
    }
}

#ifdef WIN32
/* Diagnostic tracing for the Windows port, enabled by XPERL_UV_TRACE.
 * It writes straight to the standard error handle so it needs no
 * interpreter and survives a process killed by a time limit. */
static int proof_trace_enabled = -1;

static void
proof_trace(const char *format, ...)
{
    char buffer[512];
    va_list arguments;
    DWORD written;
    int length, more;
    if (proof_trace_enabled < 0) {
        const char *value = getenv("XPERL_UV_TRACE");
        proof_trace_enabled = value && *value && *value != '0';
    }
    if (!proof_trace_enabled) return;
    length = _snprintf(buffer, sizeof(buffer) - 1, "uvtrace %llu ",
        (unsigned long long)GetTickCount64());
    /* The MSVC functions return -1 when they truncate, so keep what fits. */
    if (length < 0) length = sizeof(buffer) - 1;
    va_start(arguments, format);
    more = _vsnprintf(buffer + length, sizeof(buffer) - 1 - length, format, arguments);
    va_end(arguments);
    length = more < 0 || more > (int)sizeof(buffer) - 1 - length
        ? (int)sizeof(buffer) - 1 : length + more;
    buffer[length++] = '\n';
    WriteFile(GetStdHandle(STD_ERROR_HANDLE), buffer, (DWORD)length, &written, NULL);
}

static void
proof_trace_stream(const char *where, proof_stream *stream)
{
    proof_trace("%s stream=%lu events=%d sent=%lu finish=%d/%d used=%lu end=%d "
        "reader=%p writer=%p shutdown=%p",
        where, (unsigned long)stream->id, (int)stream->handle.poll.events,
        (unsigned long)stream->sent, stream->finish_pending, stream->finish_status,
        (unsigned long)stream->used, stream->end, (void *)stream->reader,
        (void *)stream->writer, (void *)stream->shutdown);
}

#  define PROOF_TRACE(arguments) proof_trace arguments
#  define PROOF_TRACE_STREAM(where, stream) \
    do { if ((stream)->socket) proof_trace_stream(where, stream); } while (0)
#else
#  define PROOF_TRACE(arguments) ((void)0)
#  define PROOF_TRACE_STREAM(where, stream) ((void)0)
#endif

static void
proof_alloc(uv_handle_t *handle, size_t suggested, uv_buf_t *buffer)
{
    proof_stream *stream = (proof_stream *)handle->data;
    PERL_UNUSED_ARG(suggested);
    buffer->base = stream->bytes + stream->used;
    buffer->len = sizeof(stream->bytes) - stream->used;
}

static void
proof_read_finished(proof_stream *stream, ssize_t count)
{
    proof_request *request = stream->reader;
    if (count > 0) stream->used += (size_t)count;
    else stream->end = (int)count;
    request->active = 0;
    request->done = 1;
    request->status = count < 0 && count != UV_EOF ? (int)count : 0;
    request->progress = stream->used < request->length ? stream->used : request->length;
}

static void
proof_read(uv_stream_t *handle, ssize_t count, const uv_buf_t *buffer)
{
    proof_stream *stream = (proof_stream *)handle->data;
    PERL_UNUSED_ARG(buffer);
    PROOF_TRACE(("read_cb stream=%lu count=%ld", (unsigned long)stream->id, (long)count));
    if (!count) return;
    uv_read_stop(handle);
    proof_read_finished(stream, count);
}
/* Start or stop a stream's read. The request's active flag is the state
 * an adopted Windows socket polls for, so only these functions set it. A
 * socket whose poll cannot start finishes the read before this returns. */
static int
proof_read_start(proof_stream *stream, proof_request *request)
{
    int error;
#ifdef WIN32
    if (stream->socket) {
        request->active = 1;
        proof_sock_rearm(stream);
        return 0;
    }
#endif
    error = uv_read_start(stream->io, proof_alloc, proof_read);
    if (!error) request->active = 1;
    return error;
}

static void
proof_read_stop(proof_stream *stream, proof_request *request)
{
    request->active = 0;
#ifdef WIN32
    if (stream->socket) {
        proof_sock_rearm(stream);
        return;
    }
#endif
    uv_read_stop(stream->io);
}

/* Cancel an active write. Its callback still reports the exact count. */
static int
proof_cancel_write(proof_request *request)
{
#ifdef WIN32
    proof_stream *stream = request->stream;
    if (stream->socket) {
        if (!stream->finish_pending) {
            stream->finish_pending = 1;
            stream->finish_status = UV_ECANCELED;
            proof_sock_defer(stream);
            proof_sock_rearm(stream);
        }
        return 0;
    }
#endif
    return uv_cancel((uv_req_t *)&request->native.write);
}

static void
proof_closed(uv_handle_t *handle)
{
    proof_stream *stream = (proof_stream *)handle->data;
    stream->closed = 1;
    PROOF_TRACE(("closed stream=%lu", (unsigned long)stream->id));
    proof_reap_stream(stream);
}

#ifdef WIN32
/* Adopted Windows sockets.
 *
 * Perl opens its sockets without WSA_FLAG_OVERLAPPED, and a duplicate
 * shares that synchronous socket object. libuv's TCP stream starts each
 * read with an overlapped zero-byte receive, which on such a socket waits
 * inside the call until input arrives. These streams instead poll for
 * readiness and call recv and send on the nonblocking socket, which
 * uv_poll_init_socket configures.
 *
 * Results follow the libuv stream rules the rest of this file relies on.
 * A read completes when input, EOF or an error arrives. A write sends what
 * it can at once and the rest as the socket becomes writable, and its
 * result is delivered no earlier than the next loop turn. Cancelling a
 * write stops sending at once and reports the bytes already accepted. A
 * shutdown runs on a later turn, after any active write finishes. */
static void
proof_sock_ready(uv_poll_t *handle, int status, int events)
{
    proof_stream *stream = (proof_stream *)handle->data;
    proof_request *reader = stream->reader;
    proof_request *writer = stream->writer;
    if (stream->closing) return;
    if (reader && reader->active && (status < 0 || (events & UV_READABLE))) {
        ssize_t count = status;
        if (!status) {
            int received = recv(stream->sock, stream->bytes + stream->used,
                (int)(sizeof(stream->bytes) - stream->used), 0);
            if (received != SOCKET_ERROR) count = received ? received : UV_EOF;
            else if (WSAGetLastError() == WSAEWOULDBLOCK) count = 0;
            else count = uv_translate_sys_error(WSAGetLastError());
        }
        PROOF_TRACE(("sock_read stream=%lu count=%ld", (unsigned long)stream->id, (long)count));
        if (count) {
            reader->active = 0;
            proof_read_finished(stream, count);
        }
    }
    if (writer && writer->active && !stream->finish_pending
        && (status < 0 || (events & (UV_WRITABLE | UV_READABLE)))) {
        /* A readable wakeup without a reader is unread input, the peer's
         * EOF or a reset. Sending reports a reset, and the other two stay
         * readable, so stop asking for them until the next write. */
        if (!status && !(events & UV_WRITABLE) && !(reader && reader->active))
            stream->sock_quiet = 1;
        proof_sock_send(stream, status, TRUE);
    }
    proof_sock_rearm(stream);
}

/* Send the writer's remaining bytes without blocking. A finished write
 * reports at once from a poll callback, or on the next turn otherwise.
 * Winsock accepts all of a send whenever its buffer is not yet full, so a
 * single call could hand the kernel megabytes that it then keeps sending
 * after the write is cancelled. Sending at most SO_SNDBUF bytes at a time
 * bounds that backlog as a Unix send buffer does. */
static void
proof_sock_send(proof_stream *stream, int status, bool immediate)
{
    proof_request *writer = stream->writer;
    while (!status && stream->sent < writer->length) {
        size_t remaining = writer->length - stream->sent;
        int sent;
        if (remaining > stream->send_limit) remaining = stream->send_limit;
        if (remaining > INT_MAX) remaining = INT_MAX;
        sent = send(stream->sock, writer->bytes + stream->sent, (int)remaining, 0);
        if (sent != SOCKET_ERROR) stream->sent += (size_t)sent;
        else if (WSAGetLastError() == WSAEWOULDBLOCK) return;
        else status = uv_translate_sys_error(WSAGetLastError());
    }
    PROOF_TRACE(("sock_write stream=%lu sent=%lu status=%d", (unsigned long)stream->id, (unsigned long)stream->sent, status));
    if (immediate) proof_write_finished(writer, status, stream->sent);
    else {
        stream->finish_pending = 1;
        stream->finish_status = status;
        proof_sock_defer(stream);
    }
}

static void
proof_sock_fail(proof_stream *stream, int error)
{
    proof_request *reader = stream->reader;
    if (reader && reader->active) {
        reader->active = 0;
        proof_read_finished(stream, error);
    }
    if (stream->writer && stream->writer->active && !stream->finish_pending) {
        stream->finish_pending = 1;
        stream->finish_status = error;
        proof_sock_defer(stream);
    }
}

/* Poll for what the active requests need, and schedule a shutdown once
 * no write remains in progress.
 *
 * libuv's Windows poll asks AFD about a reset only for UV_READABLE, so a
 * write also polls readable until it sees unread input or EOF. Without
 * that, a write to a peer that stopped reading would learn of a reset only
 * from the next writable wakeup.
 *
 * libuv can stop the poll by itself, after an error or when the socket
 * closes, and then clears the handle's events. Compare with those rather
 * than a saved copy, so that a stopped poll is started again. */
static void
proof_sock_rearm(proof_stream *stream)
{
    proof_request *writer = stream->writer;
    int writing = writer && writer->active;
    int events = 0, error = 0;
    if (stream->closing) return;
    if (stream->reader && stream->reader->active) events |= UV_READABLE;
    if (writing && !stream->finish_pending) {
        events |= UV_WRITABLE;
        if (!stream->sock_quiet) events |= UV_READABLE;
    }
    if (stream->shutdown && stream->shutdown->active && !writing) proof_sock_defer(stream);
    if (!events) {
        uv_poll_stop(&stream->handle.poll);
        return;
    }
    if (events == stream->handle.poll.events) return;
    error = uv_poll_start(&stream->handle.poll, events, proof_sock_ready);
    if (error) {
        uv_poll_stop(&stream->handle.poll);
        proof_sock_fail(stream, error);
    }
}

/* As libuv does when closing a stream, report an unfinished write or
 * shutdown as cancelled. A finished write keeps its result. */
static void
proof_sock_cancel(proof_stream *stream)
{
    proof_request *writer = stream->writer;
    if (writer && writer->active) {
        int status = stream->finish_pending ? stream->finish_status : UV_ECANCELED;
        stream->finish_pending = 0;
        proof_write_finished(writer, status, stream->sent);
    }
    if (stream->shutdown && stream->shutdown->active)
        proof_shutdown_finished(stream->shutdown, UV_ECANCELED);
}

static void
proof_sock_deferred(uv_idle_t *idle)
{
    proof_service *service = (proof_service *)idle->data;
    proof_stream *stream;
    uv_idle_stop(idle);
    for (stream = service->streams; stream; stream = stream->next) {
        proof_request *request;
        if (!stream->socket) continue;
        if (stream->closing) {
            proof_sock_cancel(stream);
            continue;
        }
        if (stream->finish_pending) {
            stream->finish_pending = 0;
            proof_write_finished(stream->writer, stream->finish_status, stream->sent);
        }
        request = stream->shutdown;
        if (request && request->active && !(stream->writer && stream->writer->active)) {
            int status = shutdown(stream->sock, SD_SEND) == SOCKET_ERROR
                ? uv_translate_sys_error(WSAGetLastError()) : 0;
            PROOF_TRACE(("sock_shutdown stream=%lu status=%d", (unsigned long)stream->id, status));
            proof_shutdown_finished(request, status);
        }
        proof_sock_rearm(stream);
    }
}

static void
proof_sock_defer(proof_stream *stream)
{
    uv_idle_start(&stream->service->deferred, proof_sock_deferred);
}

static void
proof_sock_closed(uv_handle_t *handle)
{
    proof_stream *stream = (proof_stream *)handle->data;
    proof_sock_cancel(stream);
    if (stream->sock != INVALID_SOCKET) closesocket(stream->sock);
    proof_closed(handle);
}
#endif

static void
proof_close_stream(proof_stream *stream)
{
    proof_request *reader = stream->reader;
    if (stream->closing) return;
    stream->closing = 1;
    if (reader && reader->active) {
        proof_read_stop(stream, reader);
        reader->done = 1;
        reader->status = UV_ECANCELED;
    }
#ifdef WIN32
    if (stream->socket) {
        /* Close the duplicate at once, as libuv closes a Unix stream's
         * descriptor, once uv_close has cancelled the AFD polls. libuv's
         * slow poll, for sockets without an AFD provider, has no peer
         * socket and may be selecting on ours on a helper thread until the
         * close callback, so that path closes it there. The close callback
         * can take more than one loop turn, so report the writer on the
         * next turn as an open stream would. */
        proof_poll_release(&stream->polled);
        uv_close((uv_handle_t *)&stream->handle.poll, proof_sock_closed);
        if (stream->handle.poll.peer_socket) {
            closesocket(stream->sock);
            stream->sock = INVALID_SOCKET;
        }
        if (!stream->service->closing) proof_sock_defer(stream);
        return;
    }
#endif
    uv_close((uv_handle_t *)stream->io, proof_closed);
}

/* Dropping an owner schedules close without entering Perl or pumping the
 * loop. Requests and close callbacks keep their native storage alive.
 * Shutdown owns global cleanup, and a stale wrapper must not create a new
 * service or touch an inherited loop in a forked child. */
static void
proof_drop_stream_owner(pTHX_ SV *object)
{
    dMY_CXT;
    proof_service *service;
    proof_stream *stream;
    HV *fields;
    SV **slot;
    MAGIC *magic;
    UV id;

    if (PL_dirty || MY_CXT.closed || !proof_owned(aTHX)) return;
    service = MY_CXT.service;
    if (!service || service->pid != proof_getpid()
        || !proof_thread_contains(service) || service->closing) return;
    if (!SvROK(object) || SvTYPE(SvRV(object)) != SVt_PVHV) return;
    fields = MUTABLE_HV(SvRV(object));
    if (SvMAGICAL(fields)) {
        for (magic = SvMAGIC(fields); magic; magic = magic->mg_moremagic)
            if (magic->mg_type != PERL_MAGIC_backref
                && !(magic->mg_type == PERL_MAGIC_ext && !magic->mg_virtual))
                return;
    }
    slot = hv_fetchs(fields, "id", 0);
    if (!slot || SvMAGICAL(*slot) || !SvIOK(*slot)) return;
    id = SvUV(*slot);
    for (stream = service->streams; stream; stream = stream->next) {
        if (stream->id == id && !stream->closing) {
            proof_close_stream(stream);
            return;
        }
    }
}

static void
proof_timer(uv_timer_t *timer)
{
    PERL_UNUSED_ARG(timer);
}

#ifdef WIN32
/* The longest native wait between checks for Perl's emulated signals. */
#  define PROOF_WAIT_SLICE 50
#  define PROOF_MESSAGES (QS_POSTMESSAGE | QS_TIMER | QS_SENDMESSAGE)

/* Records that a wait slice ended on its own timer. */
static void
proof_slice_timer(uv_timer_t *timer)
{
    *(bool *)timer->data = TRUE;
}

/* Whether a harvest would find work, as _ready reports it. */
static bool
proof_service_ready(proof_service *service)
{
    proof_request *request;
    if (service->ready_groups) return TRUE;
    for (request = service->requests; request; request = request->next)
        if (request->done && !request->released) return TRUE;
    return FALSE;
}
#endif

static uint64_t
proof_mix(uint64_t value)
{
    value ^= value >> 30;
    value *= UINT64_C(0xbf58476d1ce4e5b9);
    value ^= value >> 27;
    value *= UINT64_C(0x94d049bb133111eb);
    return value ^ (value >> 31);
}

static size_t
proof_socket_bucket(proof_service *service, proof_dev_t device, proof_ino_t inode)
{
    return (size_t)proof_mix((uint64_t)inode ^ proof_mix((uint64_t)device))
        & (service->index_size - 1);
}

static size_t
proof_interest_bucket(proof_service *service, UV id)
{
    return (size_t)proof_mix((uint64_t)id) & (service->index_size - 1);
}

static void
proof_index_socket(proof_service *service, proof_watch *watch)
{
    proof_watch **slot = &service->socket_index[
        proof_socket_bucket(service, watch->device, watch->inode)];
    watch->hash_next = *slot;
    watch->hash_previous = slot;
    if (*slot) (*slot)->hash_previous = &watch->hash_next;
    *slot = watch;
}

static void
proof_index_interest(proof_service *service, proof_interest *interest)
{
    proof_interest **slot = &service->interest_index[proof_interest_bucket(service, interest->id)];
    interest->hash_next = *slot;
    interest->hash_previous = slot;
    if (*slot) (*slot)->hash_previous = &interest->hash_next;
    *slot = interest;
}

/* These C-only indexes belong to the native service, including during
 * owner-thread cleanup after its interpreter has gone away. Grow both
 * tables before publishing a subscription, so allocation failure leaves
 * every existing watch and interest intact. */
static int
proof_reserve_indexes(proof_service *service)
{
    size_t old_size = service->index_size;
    size_t size;
    proof_watch **sockets, **old_sockets;
    proof_interest **interests, **old_interests;
    if (old_size && service->interest_count < old_size - old_size / 4) return 1;
    size = old_size ? old_size * 2 : 64;
    if (size < old_size || size > SIZE_MAX / sizeof(*interests)) return 0;
    sockets = (proof_watch **)calloc(size, sizeof(*sockets));
    interests = (proof_interest **)calloc(size, sizeof(*interests));
    if (!sockets || !interests) {
        free(sockets);
        free(interests);
        return 0;
    }
    old_sockets = service->socket_index;
    old_interests = service->interest_index;
    service->socket_index = sockets;
    service->interest_index = interests;
    service->index_size = size;
    for (size_t bucket = 0; bucket < old_size; ++bucket) {
        proof_watch *watch = old_sockets[bucket];
        proof_interest *interest = old_interests[bucket];
        while (watch) {
            proof_watch *next = watch->hash_next;
            proof_index_socket(service, watch);
            watch = next;
        }
        while (interest) {
            proof_interest *next = interest->hash_next;
            proof_index_interest(service, interest);
            interest = next;
        }
    }
    free(old_sockets);
    free(old_interests);
    return 1;
}

static proof_interest *
proof_find_interest(proof_service *service, UV id)
{
    proof_interest *interest;
    if (!service->index_size) return NULL;
    for (interest = service->interest_index[proof_interest_bucket(service, id)];
         interest; interest = interest->hash_next)
        if (interest->id == id) return interest;
    return NULL;
}

/* Groups from one callback are adjacent. Each callback prepends its
 * observation, as the old per-interest ready list did. A mask of zero
 * can be registered privately and is notified only on error. */
static void
proof_groups_ready(proof_watch *watch, int status, int events, bool arm_error)
{
    proof_service *service = watch->service;
    bool same_batch = FALSE;
    for (int mask = 0; mask < PROOF_MASKS; ++mask) {
        proof_group *group = watch->pending[mask];
        if (!group || (!status && !(events & mask))) continue;
        watch->pending[mask] = NULL;
        group->ready = TRUE;
        group->status = status;
        group->arm_error = arm_error;
        group->same_batch_next = same_batch;
        group->ready_next = service->ready_groups;
        if (group->ready_next) group->ready_next->ready_previous = group;
        service->ready_groups = group;
        same_batch = TRUE;
    }
}

static void
proof_remove_interest(proof_interest *interest)
{
    proof_group *group = interest->group;
    proof_watch *watch = group->watch;
    proof_service *service = watch->service;
    if (interest->previous) interest->previous->next = interest->next;
    else group->first = interest->next;
    if (interest->next) interest->next->previous = interest->previous;
    else group->last = interest->previous;
    *interest->hash_previous = interest->hash_next;
    if (interest->hash_next) interest->hash_next->hash_previous = interest->hash_previous;
    --watch->interest_count;
    --service->interest_count;
    free(interest);
    if (group->first) return;

    if (!group->ready) {
        watch->pending[group->mask] = NULL;
    } else {
        proof_group *previous = group->ready_previous;
        proof_group *next = group->ready_next;
        if (previous) {
            previous->ready_next = next;
            /* Removing the last member of a group must keep separate
             * callbacks separate when they become neighbors. */
            previous->same_batch_next &= group->same_batch_next;
        } else {
            service->ready_groups = next;
        }
        if (next) next->ready_previous = previous;
    }
    if (group == &watch->initial) memset(group, 0, sizeof(*group));
    else {
        --service->extra_groups;
        free(group);
    }
}

/* Interleaved mask groups from the same callback must be returned in
 * admission order. IDs identify subscriptions and need not be ordered. */
static proof_interest *
proof_take_oldest(proof_interest **cursors, int count)
{
    if (count == 1) {
        proof_interest *interest = cursors[0];
        if (interest) cursors[0] = interest->next;
        return interest;
    }
    int oldest = -1;
    for (int i = 0; i < count; ++i)
        if (cursors[i] && (oldest < 0 || cursors[i]->order < cursors[oldest]->order))
            oldest = i;
    if (oldest < 0) return NULL;
    proof_interest *interest = cursors[oldest];
    cursors[oldest] = interest->next;
    return interest;
}

static void
proof_renumber_pending(proof_watch *watch)
{
    proof_interest *cursors[PROOF_MASKS], *interest;
    int count = 0;
    for (int i = 0; i < PROOF_MASKS; ++i)
        if (watch->pending[i]) cursors[count++] = watch->pending[i]->first;
    watch->order = 0;
    while ((interest = proof_take_oldest(cursors, count)))
        interest->order = ++watch->order;
}

static void
proof_watch_closed(uv_handle_t *handle)
{
    proof_watch *watch = (proof_watch *)handle->data;
    proof_service *service = watch->service;
    *watch->previous = watch->next;
    if (watch->next) watch->next->previous = watch->previous;
#ifdef WIN32
    /* libuv cancels its pending Windows poll through this socket while
     * closing, so the duplicate lives until the close callback. */
    closesocket((SOCKET)watch->os_socket);
    watch->fd = -1;
#endif
    assert(watch->fd == -1 && !watch->interest_count);
    --service->watch_count;
    free(watch);
}

static void
proof_unwatch(proof_watch *watch)
{
    if (watch->closing) return;
    watch->closing = 1;
    if (watch->hash_previous) {
        *watch->hash_previous = watch->hash_next;
        if (watch->hash_next) watch->hash_next->hash_previous = watch->hash_previous;
        watch->hash_previous = NULL;
    }
#ifdef WIN32
    proof_poll_release(&watch->polled);
#endif
    uv_close((uv_handle_t *)&watch->handle, proof_watch_closed);
#ifndef WIN32
    /* On the bundled Linux backend, uv_close unregisters this poll fd
     * before returning. Close our duplicate now so the peer can observe
     * EOF before the close callback frees the watch. */
    close(watch->fd);
    watch->fd = -1;
#endif
}

static void proof_watch_ready(uv_poll_t *, int, int);

static void
proof_watch_rearm(proof_watch *watch)
{
    int events = 0;
    for (int mask = 1; mask < PROOF_MASKS; ++mask)
        if (watch->pending[mask]) events |= mask;
    int error;
    if (events == watch->armed) return;
    error = events ? uv_poll_start(&watch->handle, events, proof_watch_ready)
                   : uv_poll_stop(&watch->handle);
    watch->armed = error ? 0 : events;
    if (error) {
        uv_poll_stop(&watch->handle);
        proof_groups_ready(watch, error, 0, TRUE);
    }
}

static void
proof_release_watch(proof_service *service, UV id)
{
    proof_interest *interest = proof_find_interest(service, id);
    proof_watch *watch;
    int pending;
    if (!interest) return;
    watch = interest->group->watch;
    pending = !interest->group->ready;
    proof_remove_interest(interest);
    if (!watch->interest_count) proof_unwatch(watch);
    else if (pending) proof_watch_rearm(watch);
}

static int
proof_withdraw(proof_request *request)
{
    proof_stream *stream = request->stream;
    if (request->kind == 1 && request->active) {
        proof_read_stop(stream, request);
        request->done = 1;
        request->status = UV_ECANCELED;
    }
    else if (request->kind == 2 && stream->queued_writer == request) {
        stream->queued_writer = NULL;
        request->done = 1;
        request->status = UV_ECANCELED;
    }
    else if (request->kind == 3 && !request->submitted) {
        if (stream->shutdown == request) stream->shutdown = NULL;
        request->done = 1;
        request->status = UV_ECANCELED;
    }
    else if (request->kind == 2 && request->active) {
        /* Closing the stream has already cancelled the write, and libuv
         * refuses a second cancellation. The result arrives on the next
         * turn either way. */
        if (stream->closing) return 0;
        request->cancel_called = 1;
        request->cancel_status = proof_cancel_write(request);
        return request->cancel_status;
    }
    return 0;
}

static void
proof_watch_ready(uv_poll_t *handle, int status, int events)
{
    proof_watch *watch = (proof_watch *)handle->data;
    proof_groups_ready(watch, status, events, FALSE);
    proof_watch_rearm(watch);
}

#include "process_native.h"

/* Stream callbacks retire outstanding writes. Owned children are killed
 * and reaped before their process handles and this loop are destroyed. */
static int
proof_quiesce(proof_service *service)
{
    proof_stream *stream;
    proof_request *request;
    proof_watch *watch;
    int error;
    if (service->closing) return UV_EBUSY;
    service->closing = 1;
    while (service->ready_groups)
        proof_remove_interest(service->ready_groups->first);
    for (watch = service->watches; watch; watch = watch->next) {
        for (int mask = 0; mask < PROOF_MASKS; ++mask)
            while (watch->pending[mask])
                proof_remove_interest(watch->pending[mask]->first);
        proof_unwatch(watch);
    }
    for (stream = service->streams; stream; stream = stream->next)
        proof_close_stream(stream);
    proof_process_shutdown(service);
    uv_timer_stop(&service->timer);
    uv_close((uv_handle_t *)&service->timer, NULL);
#ifdef WIN32
    uv_close((uv_handle_t *)&service->deferred, NULL);
#endif
    PROOF_TRACE(("quiesce begin"));
    uv_run(&service->loop, UV_RUN_DEFAULT);
    PROOF_TRACE(("quiesce end"));
    assert(!service->processes && !service->process_count && !service->process_bytes);
    error = uv_loop_close(&service->loop);
    if (error) return error;
    while ((request = service->requests)) {
        request->released = 1;
        proof_retire(request);
    }
    while ((stream = service->streams)) {
        service->streams = stream->next;
        free(stream);
    }
    service->native_closed = 1;
    assert(!service->interest_count && !service->ready_groups && !service->extra_groups);
    free(service->socket_index);
    free(service->interest_index);
    service->socket_index = NULL;
    service->interest_index = NULL;
    service->index_size = 0;
    return 0;
}

static void
proof_shutdown(pTHX_ void *unused)
{
    dMY_CXT;
    proof_service *service;
    PERL_UNUSED_ARG(unused);
    if (!proof_owned(aTHX)) return;
    MY_CXT.closed = 1;
    service = MY_CXT.service;
    MY_CXT.service = NULL;
    if (!service || service->pid != proof_getpid()) return;
    if (proof_take_service(service->owner, service)) {
        if (proof_quiesce(service)) abort();
        proof_release_reference(service);
    }
    proof_release_reference(service);
}

#ifdef WIN32
/* Adopt a Windows socket or pipe. Perl's descriptors wrap kernel handles,
 * so the stream owns a duplicate handle. A socket goes to libuv directly.
 * A pipe needs a C runtime descriptor, which then owns the duplicate.
 * Libuv's Windows pipe handle uses named-pipe operations, so a Unix-domain
 * socket cannot use it. Returns false only when optional capacity is full. */
static bool
proof_adopt_windows(pTHX_ proof_service *service, UV id, int fd,
                    int pipe_stream, int capacity_optional, int expected_fd)
{
    proof_stream *stream, *other;
    HANDLE original = (HANDLE)_get_osfhandle(fd);
    HANDLE duplicate;
    int kind, socket_type = 0, file, error;
    if (original == INVALID_HANDLE_VALUE || (expected_fd >= 0 && fd != expected_fd))
        proof_io_error(aTHX_ "adopt", EBADF, PROOF_ERROR_SYSTEM, TRUE);
    kind = proof_handle_kind(original, &socket_type);
    if (pipe_stream) {
        if (kind != 2) proof_failure(aTHX_ "adopt", "Pipe adoption requires a pipe");
    }
    else {
        struct sockaddr_storage address;
        int address_length = sizeof(address);
        if (kind != 1)
            proof_io_error(aTHX_ "adopt", ENOTSOCK, PROOF_ERROR_SYSTEM, TRUE);
        if (socket_type != SOCK_STREAM)
            proof_io_error(aTHX_ "adopt", EPROTOTYPE, PROOF_ERROR_SYSTEM, TRUE);
        /* Perl's wrapper takes the descriptor and converts the Winsock
         * error to errno, so the failure matches the Linux report. */
        if (win32_getpeername((SOCKET)fd, (struct sockaddr *)&address, &address_length))
            proof_io_error(aTHX_ "adopt", errno, PROOF_ERROR_SYSTEM, TRUE);
        if (address.ss_family != AF_INET && address.ss_family != AF_INET6)
            proof_io_error(aTHX_ "adopt", EAFNOSUPPORT, PROOF_ERROR_SYSTEM, TRUE);
    }
    /* A closing stream's handle may already be closed and its value reused. */
    for (other = service->streams; other; other = other->next)
        if (!other->closing && proof_same_object(other->os_handle,
                (HANDLE)(uintptr_t)other->inode, original))
            proof_failure(aTHX_ "adopt", "The endpoint is already adopted");
    if (kind == 1) {
        void *watch;
        int busy = proof_poll_busy(original, service, &watch);
        if (busy)
            proof_failure(aTHX_ "adopt", busy == 2 ? "The socket is polled by another interpreter"
                : watch ? "The socket is watched for readiness" : "The endpoint is already adopted");
    }
    if (service->stream_count >= PROOF_STREAMS) {
        if (capacity_optional) return FALSE;
        proof_limit_error(aTHX_ "adopt", "streams", PROOF_STREAMS, service->stream_count, 1);
    }
    stream = (proof_stream *)calloc(1, sizeof(*stream));
    if (!stream) proof_io_error(aTHX_ "adopt", ENOMEM, PROOF_ERROR_SYSTEM, TRUE);
    error = proof_duplicate_handle(original, &duplicate);
    if (error) {
        free(stream);
        proof_io_error(aTHX_ "adopt", error, PROOF_ERROR_LIBUV, TRUE);
    }
    stream->service = service;
    stream->id = id;
    stream->inode = (UV)(uintptr_t)original;
    stream->socket = kind == 1;
    if (pipe_stream) {
        error = uv_pipe_init(&service->loop, &stream->handle.pipe, 0);
        stream->io = (uv_stream_t *)&stream->handle.pipe;
    }
    else {
        /* Perl's sockets are synchronous, so overlapped reads would wait
         * inside libuv. Poll for readiness and transfer without blocking. */
        if (!proof_poll_claim(&stream->polled, duplicate, original, service, NULL)) {
            closesocket((SOCKET)duplicate);
            free(stream);
            proof_failure(aTHX_ "adopt", "The socket is polled by another interpreter");
        }
        error = uv_poll_init_socket(&service->loop, &stream->handle.poll, (SOCKET)duplicate);
        stream->sock = (SOCKET)duplicate;
        if (error) proof_poll_release(&stream->polled);
    }
    if (error) {
        proof_close_handle(duplicate, stream->socket);
        free(stream);
        proof_io_error(aTHX_ "adopt", error, PROOF_ERROR_LIBUV, TRUE);
    }
    ((uv_handle_t *)&stream->handle)->data = stream;
    stream->next = service->streams;
    service->streams = stream;
    ++service->stream_count;
    if (pipe_stream) {
        file = _open_osfhandle((intptr_t)duplicate, _O_BINARY | _O_NOINHERIT);
        if (file < 0) {
            CloseHandle(duplicate);
            proof_close_stream(stream);
            proof_io_error(aTHX_ "adopt", errno, PROOF_ERROR_SYSTEM, TRUE);
        }
        error = uv_pipe_open(&stream->handle.pipe, file);
        /* libuv duplicates standard descriptors 0 to 2 instead of owning
         * them, so close ours after a successful open. */
        if (error || file <= 2) _close(file);
    }
    if (error) {
        proof_close_stream(stream);
        proof_io_error(aTHX_ "adopt", error, PROOF_ERROR_LIBUV, TRUE);
    }
    if (pipe_stream) {
        uv_os_fd_t owned;
        stream->os_handle = uv_fileno((uv_handle_t *)stream->io, &owned) ? duplicate : owned;
    }
    else stream->os_handle = duplicate;
    PROOF_TRACE(("adopt stream=%lu fd=%d original=%p handle=%p pipe=%d", (unsigned long)id, fd, (void *)original, (void *)stream->os_handle, pipe_stream));
    PROOF_TRACE_STREAM("adopt", stream);
    return TRUE;
}
#endif

#ifndef WIN32
/* libuv's thread pool for XPerl's other extensions, described in
 * xperl_uv_pool.h. Each user gets a private loop that only accounts for
 * its submissions. A loop released with work still running cannot close,
 * because libuv cannot cancel started work and still touches the loop when
 * that work returns. Such loops wait on a process-wide list, reachable
 * rather than leaked, and later calls retire them once their work is done.
 * Loops inherited by a forked child belong to the parent's pool and are
 * never touched. */
typedef struct proof_pool_loop {
    uv_loop_t loop;
    pid_t pid;
    struct proof_pool_loop *next;
} proof_pool_loop;

typedef struct {
    uv_work_t request;
    void (*work)(void *);
    void *argument;
} proof_pool_job;

static proof_mutex_t proof_pool_lock = PROOF_MUTEX_INITIALIZER;
static proof_pool_loop *proof_pool_abandoned;
static unsigned int proof_pool_size;
static pid_t proof_pool_size_pid;

/* libuv reads UV_THREADPOOL_SIZE once, when the first job starts its
 * threads, and again in a forked child. Apply its rules to the same
 * variable, once per process. */
static unsigned int
proof_pool_threads(void)
{
    char buffer[16];
    size_t length = sizeof(buffer);
    unsigned int threads = 4;
    pid_t pid = proof_getpid();
    if (proof_mutex_lock(&proof_pool_lock)) abort();
    if (proof_pool_size && proof_pool_size_pid == pid) {
        threads = proof_pool_size;
        if (proof_mutex_unlock(&proof_pool_lock)) abort();
        return threads;
    }
    if (uv_os_getenv("UV_THREADPOOL_SIZE", buffer, &length) == 0)
        threads = (unsigned int)atoi(buffer);
    if (threads == 0)
        threads = 1;
    if (threads > 1024)
        threads = 1024;
    proof_pool_size = threads;
    proof_pool_size_pid = pid;
    if (proof_mutex_unlock(&proof_pool_lock)) abort();
    return threads;
}

static int
proof_pool_close(proof_pool_loop *pool_loop)
{
    uv_run(&pool_loop->loop, UV_RUN_NOWAIT);
    if (uv_loop_close(&pool_loop->loop))
        return 0;
    free(pool_loop);
    return 1;
}

/* Each caller takes the whole list, so no loop runs on two threads. */
static void
proof_pool_sweep(void)
{
    pid_t pid = proof_getpid();
    proof_pool_loop *pending, *kept = NULL, *last = NULL;
    if (proof_mutex_lock(&proof_pool_lock)) abort();
    pending = proof_pool_abandoned;
    proof_pool_abandoned = NULL;
    if (proof_mutex_unlock(&proof_pool_lock)) abort();
    while (pending) {
        proof_pool_loop *pool_loop = pending;
        pending = pool_loop->next;
        if (pool_loop->pid == pid && proof_pool_close(pool_loop))
            continue;
        pool_loop->next = kept;
        kept = pool_loop;
        if (!last) last = pool_loop;
    }
    if (!kept) return;
    if (proof_mutex_lock(&proof_pool_lock)) abort();
    last->next = proof_pool_abandoned;
    proof_pool_abandoned = kept;
    if (proof_mutex_unlock(&proof_pool_lock)) abort();
}

static void *
proof_pool_loop_new(int *error)
{
    proof_pool_loop *pool_loop;
    int result;
    proof_pool_sweep();
    pool_loop = (proof_pool_loop *)calloc(1, sizeof(*pool_loop));
    if (!pool_loop) {
        *error = ENOMEM;
        return NULL;
    }
    result = uv_loop_init(&pool_loop->loop);
    if (result) {
        free(pool_loop);
        *error = -result;
        return NULL;
    }
    pool_loop->pid = proof_getpid();
    return pool_loop;
}

static void
proof_pool_run(uv_work_t *request)
{
    proof_pool_job *job = (proof_pool_job *)request;
    job->work(job->argument);
}

static void
proof_pool_done(uv_work_t *request, int status)
{
    PERL_UNUSED_ARG(status);
    free(request);
}

static int
proof_pool_submit(void *loop, void (*work)(void *), void *argument)
{
    proof_pool_loop *pool_loop = (proof_pool_loop *)loop;
    proof_pool_job *job = (proof_pool_job *)malloc(sizeof(*job));
    sigset_t all_signals, previous_mask;
    int result;
    if (!job)
        return ENOMEM;
    job->work = work;
    job->argument = argument;
    /* The first submission in a process starts libuv's threads, and they
     * inherit this thread's signal mask. A Perl signal handler must never
     * run on one, since it would have no interpreter. */
    sigfillset(&all_signals);
    result = pthread_sigmask(SIG_BLOCK, &all_signals, &previous_mask);
    if (result) {
        free(job);
        return result;
    }
    result = uv_queue_work(&pool_loop->loop, &job->request, proof_pool_run, proof_pool_done);
    pthread_sigmask(SIG_SETMASK, &previous_mask, NULL);
    if (result) {
        free(job);
        return -result;
    }
    return 0;
}

static void
proof_pool_collect(void *loop)
{
    uv_run(&((proof_pool_loop *)loop)->loop, UV_RUN_NOWAIT);
}

static void
proof_pool_release(void *loop)
{
    proof_pool_loop *pool_loop = (proof_pool_loop *)loop;
    if (!pool_loop || pool_loop->pid != proof_getpid())
        return;
    if (!proof_pool_close(pool_loop)) {
        if (proof_mutex_lock(&proof_pool_lock)) abort();
        pool_loop->next = proof_pool_abandoned;
        proof_pool_abandoned = pool_loop;
        if (proof_mutex_unlock(&proof_pool_lock)) abort();
    }
    proof_pool_sweep();
}

static const struct xperl_uv_pool proof_pool_table = {
    XPERL_UV_POOL_VERSION,
    proof_pool_threads,
    proof_pool_loop_new,
    proof_pool_submit,
    proof_pool_collect,
    proof_pool_release,
};
#endif

MODULE = XPerl::Async::IO::UV PACKAGE = XPerl::Async::IO::UV
PROTOTYPES: DISABLE

void
_handle_valid(record)
    SV *record
  PPCODE:
#if defined(USE_PERLIO) && defined(PERL_PRESERVE_IVUV)
    HV *fields;
    SV **handle_slot, **fd_slot, **device_slot, **inode_slot;
    SV *handle, *target, *numbers[3];
    GV *gv = NULL;
    IO *io;
    PerlIO *fp, *layer;
    int fd;
    Size_t i;

    /* Keep unusual handles and identity values on the Perl path. Decide
     * before invoking a layer or fetching magic, so fallback keeps its
     * callback order. Plain handles need no temporary stat result list. */
    if ((PL_signals & PERL_SIGNALS_UNSAFE_FLAG)
        || sizeof(PL_statcache.st_dev) > sizeof(UV)
        || sizeof(PL_statcache.st_ino) > sizeof(UV)
        || SvMAGICAL(record) || !SvROK(record)
        || SvTYPE(SvRV(record)) != SVt_PVHV || SvOBJECT(SvRV(record))
        || SvMAGICAL(SvRV(record)) || SvREADONLY(SvRV(record)))
        XSRETURN_UNDEF;
    fields = MUTABLE_HV(SvRV(record));
    handle_slot = hv_fetchs(fields, "handle", 0);
    fd_slot = hv_fetchs(fields, "fd", 0);
    device_slot = hv_fetchs(fields, "device", 0);
    inode_slot = hv_fetchs(fields, "inode", 0);
    if (!handle_slot || !fd_slot || !device_slot || !inode_slot)
        XSRETURN_UNDEF;
    numbers[0] = *fd_slot;
    numbers[1] = *device_slot;
    numbers[2] = *inode_slot;
    for (i = 0; i < C_ARRAY_LENGTH(numbers); ++i) {
        SV *value = numbers[i];
        if (SvMAGICAL(value) || SvROK(value) || !SvIOK(value)
            || (!SvIsUV(value) && SvIVX(value) < 0))
            XSRETURN_UNDEF;
    }
    if (SvUV(numbers[0]) > INT_MAX) XSRETURN_UNDEF;
    handle = *handle_slot;
    if (SvMAGICAL(handle) || !SvROK(handle) || SvAMAGIC(handle)) XSRETURN_UNDEF;
    target = SvRV(handle);
    if (SvMAGICAL(target) && !S_task_identity_magic_only(aTHX_ target)) XSRETURN_UNDEF;
    if (isGV_with_GP(target)) {
        gv = MUTABLE_GV(target);
        if (gv == PL_defgv) XSRETURN_UNDEF;
        io = GvIOp(gv);
    }
    else if (SvTYPE(target) == SVt_PVIO) io = MUTABLE_IO(target);
    else XSRETURN_UNDEF;
    if (io && SvMAGICAL(io) && !S_task_identity_magic_only(aTHX_ MUTABLE_SV(io))) XSRETURN_UNDEF;
    if (io && IoDIRP(io)) XSRETURN_UNDEF;
    if (!io || !(fp = IoIFP(io))) XSRETURN_NO;
    for (layer = fp; PerlIOValid(layer); layer = PerlIONext(layer)) {
        const PerlIO_funcs *table = PerlIOBase(layer)->tab;
        if (table != &PerlIO_unix && table != &PerlIO_perlio) XSRETURN_UNDEF;
    }
    fd = PerlIO_fileno(fp);
    if (fd != (int)SvUV(numbers[0])) XSRETURN_NO;

    /* Match stat(handle), including its cache for subsequent file tests.
     * A descriptor mismatch above leaves the previous cache alone. */
    PL_laststype = OP_STAT;
    PL_statgv = gv ? gv : (GV *)io;
    SvPVCLEAR(PL_statname);
    PL_laststatval = PerlLIO_fstat(fd, &PL_statcache);
    if (PL_laststatval < 0) XSRETURN_NO;
    /* A signed st_dev may be negative, as macOS reports for sockets. The
     * stored copy came from stat() and converts to the same UV. */
    if ((NV)PL_statcache.st_ino < 0) XSRETURN_NO;
    if ((UV)PL_statcache.st_dev == SvUV(numbers[1])
        && (UV)PL_statcache.st_ino == SvUV(numbers[2])) XSRETURN_YES;
    XSRETURN_NO;
#else
    PERL_UNUSED_ARG(record);
    XSRETURN_UNDEF;
#endif

bool
_available()
  CODE:
    RETVAL = TRUE;
  OUTPUT: RETVAL

bool
_identity_supported()
  CODE:
    /* Windows reports no device or inode for sockets, so a saved stat
     * identity cannot distinguish them. */
#if defined(PERL_PRESERVE_IVUV) && !defined(WIN32)
    RETVAL = sizeof(((struct stat *)0)->st_dev) <= sizeof(UV)
        && sizeof(((struct stat *)0)->st_ino) <= sizeof(UV);
#else
    RETVAL = FALSE;
#endif
  OUTPUT: RETVAL

const char *
_libuv_version()
  CODE:
    RETVAL = uv_version_string();
  OUTPUT: RETVAL

BOOT:
    proof_once(&proof_pid_once, proof_pid_init);
#ifdef WIN32
    {
        /* As with -z nodelete on Linux, owner-thread cleanup can run after
         * the interpreter that loaded us has gone, so keep the DLL loaded. */
        HMODULE module;
        if (!GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS
                | GET_MODULE_HANDLE_EX_FLAG_PIN, (LPCWSTR)(void *)&proof_fls_exit, &module))
            proof_io_error(aTHX_ "libuv module pinning",
                uv_translate_sys_error((int)GetLastError()), PROOF_ERROR_LIBUV, FALSE);
    }
#endif
    if (UV_VERSION_HEX != 0x013500 || uv_version() != UV_VERSION_HEX)
        PERL_THROW_ERROR_ASYNC_LIBUV_VERSION();
    MY_CXT_INIT;
    MY_CXT.service = NULL;
    MY_CXT.next_id = 0;
    MY_CXT.closed = 0;
#ifdef MULTIPLICITY
    MY_CXT.owner = (void *)aTHX;
#endif
    Perl_call_atexit(aTHX_ proof_shutdown, NULL);
#ifndef WIN32
    (void)hv_stores(PL_modglobal, XPERL_UV_POOL_KEY, newSViv(PTR2IV(&proof_pool_table)));
#endif

void
CLONE(...)
  CODE:
#ifdef USE_ITHREADS
    if (!proof_owned(aTHX)) {
        MY_CXT_CLONE;
        MY_CXT.owner = (void *)aTHX;
        MY_CXT.service = NULL;
        MY_CXT.next_id = 0;
        MY_CXT.closed = 0;
    }
#endif

UV
_next_id()
  CODE:
    dMY_CXT;
    (void)proof_get(aTHX);
    if (MY_CXT.next_id == UV_MAX) PERL_THROW_ERROR_ASYNC_LIBUV_IDS_EXHAUSTED();
    RETVAL = ++MY_CXT.next_id;
  OUTPUT: RETVAL

bool
_adopt(id, fd, pipe_stream = 0, handle = &PL_sv_undef, capacity_optional = 0, expected_fd = -1, expected_device = 0, expected_inode = 0)
    UV id
    int fd
    int pipe_stream
    SV *handle
    int capacity_optional
    int expected_fd
    UV expected_device
    UV expected_inode
  CODE:
    proof_service *service;
#ifndef WIN32
    proof_stream *stream;
    proof_stream *other;
    struct stat info;
    struct sockaddr_storage address;
    socklen_t address_length = sizeof(address);
    int socket_type;
    socklen_t type_length = sizeof(socket_type);
    int mode;
    int duplicate, error;
#endif
    /* Resolve the live handle before looking up the native service. Perl
     * callbacks can close the handle, reuse its descriptor or reset the
     * service. Retain the IO while asking its layer for the descriptor. */
    if (SvOK(handle)) {
        IO *io = sv_2io(handle);
        if (io) (void)sv_2mortal(SvREFCNT_inc(MUTABLE_SV(io)));
        if (io && SvTIED_mg(MUTABLE_SV(io), PERL_MAGIC_tiedscalar))
            croak_xs_usage(cv, "id, descriptor, pipe flag, untied filehandle");
        PerlIO *fp = io ? IoIFP(io) : NULL;
        if (!fp) proof_io_error(aTHX_ "adopt", EBADF, PROOF_ERROR_SYSTEM, TRUE);
        fd = PerlIO_fileno(fp);
        if (IoIFP(io) != fp || fd < 0
            || SvTIED_mg(MUTABLE_SV(io), PERL_MAGIC_tiedscalar))
            proof_io_error(aTHX_ "adopt", EBADF, PROOF_ERROR_SYSTEM, TRUE);
    }
    service = proof_get(aTHX);
#ifdef WIN32
    PERL_UNUSED_VAR(expected_device);
    PERL_UNUSED_VAR(expected_inode);
    RETVAL = proof_adopt_windows(aTHX_ service, id, fd, pipe_stream,
        capacity_optional, expected_fd);
#else
    if (fstat(fd, &info) < 0 || (mode = fcntl(fd, F_GETFL)) < 0)
        proof_io_error(aTHX_ "adopt", errno, PROOF_ERROR_SYSTEM, TRUE);
    /* A layer can briefly return another socket, then report the original
     * on the next check. Compare the resolved endpoint before duplicating. */
    if (expected_fd >= 0 && (fd != expected_fd
        || (UV)info.st_dev != expected_device || (UV)info.st_ino != expected_inode))
        proof_io_error(aTHX_ "adopt", EBADF, PROOF_ERROR_SYSTEM, TRUE);
    mode &= O_ACCMODE;
    if (pipe_stream) {
        if (!S_ISFIFO(info.st_mode))
            proof_failure(aTHX_ "adopt", "Pipe adoption requires a FIFO");
    }
    else {
        if (getsockopt(fd, SOL_SOCKET, SO_TYPE, &socket_type, &type_length) < 0)
            proof_io_error(aTHX_ "adopt", errno, PROOF_ERROR_SYSTEM, TRUE);
        if (socket_type != SOCK_STREAM)
            proof_io_error(aTHX_ "adopt", EPROTOTYPE, PROOF_ERROR_SYSTEM, TRUE);
        if (getpeername(fd, (struct sockaddr *)&address, &address_length) < 0)
            proof_io_error(aTHX_ "adopt", errno, PROOF_ERROR_SYSTEM, TRUE);
        /* Unix-domain sockets use libuv's pipe stream handle. Select it
         * from the connected socket's address family. */
        if (address.ss_family == AF_UNIX) pipe_stream = 1;
        else if (address.ss_family != AF_INET && address.ss_family != AF_INET6)
            proof_io_error(aTHX_ "adopt", EAFNOSUPPORT, PROOF_ERROR_SYSTEM, TRUE);
    }
    for (other = service->streams; other; other = other->next)
        if (!other->closed && other->device == info.st_dev && other->inode == info.st_ino
            && other->mode == mode)
            proof_failure(aTHX_ "adopt", "The endpoint is already adopted");
    if (service->stream_count >= PROOF_STREAMS) {
        /* Automatic selection can keep the readiness transport. Check here,
         * after handle callbacks may have filled the final native slot. */
        if (capacity_optional) XSRETURN_NO;
        proof_limit_error(aTHX_ "adopt", "streams", PROOF_STREAMS, service->stream_count, 1);
    }
    stream = (proof_stream *)calloc(1, sizeof(*stream));
    if (!stream) proof_io_error(aTHX_ "adopt", ENOMEM, PROOF_ERROR_SYSTEM, TRUE);
    duplicate = fcntl(fd, F_DUPFD_CLOEXEC, STDERR_FILENO + 1);
    if (duplicate < 0) {
        error = errno;
        free(stream);
        proof_io_error(aTHX_ "adopt", error, PROOF_ERROR_SYSTEM, TRUE);
    }
    stream->service = service;
    stream->id = id;
    stream->device = info.st_dev;
    stream->inode = info.st_ino;
    stream->mode = mode;
    stream->socket = S_ISSOCK(info.st_mode);
    if (pipe_stream) {
        error = uv_pipe_init(&service->loop, &stream->handle.pipe, 0);
        stream->io = (uv_stream_t *)&stream->handle.pipe;
    }
    else {
        error = uv_tcp_init(&service->loop, &stream->handle.tcp);
        stream->io = (uv_stream_t *)&stream->handle.tcp;
    }
    if (error) {
        close(duplicate);
        free(stream);
        proof_io_error(aTHX_ "adopt", error, PROOF_ERROR_LIBUV, TRUE);
    }
    stream->io->data = stream;
    stream->next = service->streams;
    service->streams = stream;
    ++service->stream_count;
    error = pipe_stream ? uv_pipe_open(&stream->handle.pipe, duplicate)
                        : uv_tcp_open(&stream->handle.tcp, duplicate);
    if (error) {
        close(duplicate);
        proof_close_stream(stream);
        proof_io_error(aTHX_ "adopt", error, PROOF_ERROR_LIBUV, TRUE);
    }
    RETVAL = TRUE;
#endif
  OUTPUT: RETVAL

void
_submit(id, stream_id, kind, value, budget = -1)
    UV id
    UV stream_id
    int kind
    SV *value
    NV budget
  CODE:
    proof_service *service;
    proof_stream *stream;
    proof_request *request;
    STRLEN length = 0;
    const char *bytes = NULL;
    uint64_t now = uv_hrtime();
    int error;
    const char *operation;
    PROOF_TRACE(("submit request=%lu stream=%lu kind=%d budget=%g", (unsigned long)id, (unsigned long)stream_id, kind, (double)budget));
    if (!(budget >= -1 && budget - budget == 0)) PERL_THROW_ERROR_ASYNC_LIBUV_DEADLINE_INVALID();
    if (kind != 1 && kind != 2 && kind != 3) PERL_THROW_ERROR_ASYNC_LIBUV_OPERATION_UNKNOWN();
    operation = kind == 1 ? "read" : kind == 2 ? "write" : "shutdown";
    if (kind == 1) length = SvUV(value);
    else if (kind == 2) bytes = SvPVbyte(value, length);
    service = proof_get(aTHX);
    stream = proof_find_stream(aTHX_ service, stream_id, operation);
    if (proof_find_request(service, id)) PERL_THROW_ERROR_ASYNC_LIBUV_ID_DUPLICATE();
    if (service->request_count >= PROOF_REQUESTS)
        proof_limit_error(aTHX_ operation, "requests",
            PROOF_REQUESTS, service->request_count, 1);
    if (kind == 1) {
        if (length > PROOF_BUFFER)
            proof_failure(aTHX_ "read", "The native read exceeds its buffer size");
        if (stream->reader)
            proof_failure(aTHX_ "read", "Another reader operation is active");
    }
    else if (kind == 2) {
        if (stream->shutdown || stream->write_closed)
            proof_io_error(aTHX_ "write", UV_EPIPE, PROOF_ERROR_LIBUV, TRUE);
        if (length > PROOF_BYTES - service->write_bytes)
            proof_limit_error(aTHX_ "write", "write bytes",
                PROOF_BYTES, service->write_bytes, length);
        if (stream->queued_writer)
            proof_failure(aTHX_ "write", "Another writer operation is active");
        if (stream->writer && !stream->writer->released)
            proof_failure(aTHX_ "write", "Another writer operation is active");
    }
    else {
        if (!stream->socket)
            proof_io_error(aTHX_ "shutdown", UV_ENOTSUP, PROOF_ERROR_LIBUV, TRUE);
        if (stream->shutdown)
            proof_io_error(aTHX_ "shutdown", UV_EALREADY, PROOF_ERROR_LIBUV, TRUE);
    }
    request = (proof_request *)calloc(1, sizeof(*request));
    if (!request) proof_io_error(aTHX_ operation,
        ENOMEM, PROOF_ERROR_SYSTEM, TRUE);
    if (kind == 2) {
        request->bytes = (char *)malloc(length ? length : 1);
        if (!request->bytes) {
            free(request);
            proof_io_error(aTHX_ "write", ENOMEM, PROOF_ERROR_SYSTEM, TRUE);
        }
        memcpy(request->bytes, bytes, length);
        service->write_bytes += length;
    }
    request->id = id;
    request->stream = stream;
    request->kind = kind;
    request->length = length;
    if (budget >= 0) {
        /* Keep the full scheduler deadline. Saturate this native guard
         * when it lies beyond the monotonic clock's integer range. */
        NV limit = (NV)((UINT64_MAX - now) / 1000000000);
        request->deadline = budget < limit
            ? now + (uint64_t)(budget * 1000000000) : UINT64_MAX;
    }
    request->next = service->requests;
    service->requests = request;
    ++service->request_count;
    if (kind == 1) {
        stream->reader = request;
        if (stream->used || stream->end || !length) {
            request->done = 1;
            request->progress = stream->used < length ? stream->used : length;
            request->status = stream->used || stream->end == UV_EOF ? 0 : stream->end;
        }
        else {
            error = proof_read_start(stream, request);
            PROOF_TRACE(("read_start request=%lu error=%d", (unsigned long)id, error));
            PROOF_TRACE_STREAM("read_start", stream);
            if (error) { request->done = 1; request->status = error; }
        }
    }
    else if (kind == 2) {
        if (stream->writer) stream->queued_writer = request;
        else proof_start_write(request);
    }
    else if (stream->write_closed) {
        request->done = 1;
        request->status = stream->shutdown_status;
    }
    else {
        stream->shutdown = request;
        if (!stream->queued_writer) proof_start_shutdown(request);
    }

bool
_publish_read(backend, task, token, id, bytes)
    SV *backend
    SV *task
    UV token
    UV id
    SV *bytes
  CODE:
    task = sv_mortalcopy(task);
    backend = sv_mortalcopy(backend);
    if (!SvROK(backend) || SvTYPE(SvRV(backend)) != SVt_PVHV
        || (SvMAGICAL(SvRV(backend))
            && !S_task_identity_magic_only(aTHX_ SvRV(backend))))
        croak_xs_usage(cv, "backend, task, token, request id, bytes");
    proof_read_accept read;
    Zero(&read, 1, proof_read_accept);
    read.backend = backend;
    read.token = sv_2mortal(S_task_new_identity(aTHX_ token));
    read.id = sv_2mortal(S_task_new_identity(aTHX_ id));
    read.token_key = SvPV(read.token, read.token_length);
    read.id_key = SvPV(read.id, read.id_length);
    task_io_publication io = {backend, read.token, &read,
                              proof_validate_read, proof_commit_read};
    RETVAL = S_task_publish(aTHX_ cv, task, 2, bytes, NULL, &io, NULL, FALSE);
  OUTPUT: RETVAL

void
_release(id, delivered)
    UV id
    int delivered
  CODE:
    proof_service *service = proof_get(aTHX);
    proof_request *request = proof_find_request(service, id);
    PERL_UNUSED_ARG(delivered);
    proof_release_watch(service, id);
    if (request && !request->released) {
        proof_stream *stream = request->stream;
        request->released = 1;
        if (request->kind == 1) {
            PROOF_TRACE(("release_read request=%lu active=%d done=%d", (unsigned long)id, request->active, request->done));
            if (request->active) proof_read_stop(stream, request);
            request->active = 0;
            stream->reader = NULL;
            PROOF_TRACE_STREAM("release_read", stream);
            /* Only publication of a successful task can consume input. */
        }
        else if (request->kind == 3) {
            if (!request->submitted && stream->shutdown == request)
                stream->shutdown = NULL;
        }
        else if (stream->queued_writer == request) stream->queued_writer = NULL;
        else if (request->active) {
            request->cancel_called = 1;
            request->cancel_status = proof_cancel_write(request);
        }
        else if (stream->writer == request) stream->writer = NULL;
        proof_retire(request);
    }

void
_withdraw(id)
    UV id
  CODE:
    proof_service *service = proof_get(aTHX);
    proof_request *request = proof_find_request(service, id);
    if (request) {
        int error = proof_withdraw(request);
        if (error) proof_io_error(aTHX_ "write", error, PROOF_ERROR_LIBUV, FALSE);
    }
    proof_release_watch(service, id);

void
_watch(id, fd, interest)
    UV id
    int fd
    int interest
  CODE:
    proof_service *service = proof_get(aTHX);
    proof_watch *watch = NULL;
    proof_interest *subscription;
    proof_group *group;
    int error, events = 0;
#ifdef WIN32
    /* libuv polls only sockets on Windows. Pipes have no readiness
     * notification there. */
    HANDLE original = (HANDLE)_get_osfhandle(fd);
    int socket_type, busy;
    void *shared;
    if (original == INVALID_HANDLE_VALUE)
        proof_system_error(aTHX_ "libuv watch identification", EBADF);
    if (proof_handle_kind(original, &socket_type) != 1)
        proof_io_error(aTHX_ "libuv watch identification", UV_ENOTSOCK,
            PROOF_ERROR_LIBUV, FALSE);
    if (proof_find_interest(service, id)) PERL_THROW_ERROR_ASYNC_LIBUV_ID_DUPLICATE();
    if (!proof_reserve_indexes(service))
        proof_system_error(aTHX_ "libuv watch index allocation", ENOMEM);
    /* Share this service's watch of the socket, whichever caller handle
     * reached it. A subscription without interest never polls, so it may
     * sit beside this service's adopted stream on an unlisted watch. Any
     * other second poll of the socket would conflict. */
    busy = proof_poll_busy(original, service, &shared);
    watch = (proof_watch *)shared;
    if (busy && !watch && (busy == 2 || (interest & 3)))
        proof_error(aTHX_ "libuv watch identification", 0, PROOF_ERROR_FAILURE, FALSE,
            "The socket is polled by an adopted stream or another interpreter");
    subscription = (proof_interest *)calloc(1, sizeof(*subscription));
    if (!subscription)
        proof_system_error(aTHX_ "libuv subscription allocation", ENOMEM);
    if (!watch) {
        watch = (proof_watch *)calloc(1, sizeof(*watch));
        if (!watch) {
            free(subscription);
            proof_system_error(aTHX_ "libuv watch allocation", ENOMEM);
        }
        error = proof_duplicate_handle(original, &watch->os_socket);
        if (error) {
            free(subscription);
            free(watch);
            proof_io_error(aTHX_ "libuv watch duplication", error, PROOF_ERROR_LIBUV, FALSE);
        }
        watch->service = service;
        watch->socket = 1;
        watch->inode = (UV)(uintptr_t)original;
        if (!busy && !proof_poll_claim(&watch->polled, watch->os_socket, original, service, watch)) {
            closesocket((SOCKET)watch->os_socket);
            free(subscription);
            free(watch);
            proof_error(aTHX_ "libuv watch identification", 0, PROOF_ERROR_FAILURE, FALSE,
                "The socket is polled by another interpreter");
        }
        error = uv_poll_init_socket(&service->loop, &watch->handle,
            (uv_os_sock_t)watch->os_socket);
        if (error) {
            proof_poll_release(&watch->polled);
            closesocket((SOCKET)watch->os_socket);
            free(subscription);
            free(watch);
            proof_io_error(aTHX_ "libuv poll initialization", error, PROOF_ERROR_LIBUV, FALSE);
        }
#else
    struct stat identity;
    if (fstat(fd, &identity))
        proof_system_error(aTHX_ "libuv watch identification", errno);
    if (proof_find_interest(service, id)) PERL_THROW_ERROR_ASYNC_LIBUV_ID_DUPLICATE();
    if (!proof_reserve_indexes(service))
        proof_system_error(aTHX_ "libuv watch index allocation", ENOMEM);
    /* libuv requires one poll handle per socket. Each subscription keeps
     * its own one-shot interest, including subscriptions through dup fds.
     * Separate FIFO opens need not share an open file description. */
    if (S_ISSOCK(identity.st_mode)) {
        for (watch = service->socket_index[proof_socket_bucket(service, identity.st_dev, identity.st_ino)];
             watch; watch = watch->hash_next)
            if (watch->device == identity.st_dev && watch->inode == identity.st_ino) break;
    }
    subscription = (proof_interest *)calloc(1, sizeof(*subscription));
    if (!subscription)
        proof_system_error(aTHX_ "libuv subscription allocation", ENOMEM);
    if (!watch) {
        watch = (proof_watch *)calloc(1, sizeof(*watch));
        if (!watch) {
            free(subscription);
            proof_system_error(aTHX_ "libuv watch allocation", ENOMEM);
        }
        watch->fd = fcntl(fd, F_DUPFD_CLOEXEC, STDERR_FILENO + 1);
        if (watch->fd < 0) {
            error = errno;
            free(subscription);
            free(watch);
            proof_system_error(aTHX_ "libuv watch duplication", error);
        }
        watch->service = service;
        watch->socket = S_ISSOCK(identity.st_mode);
        watch->device = identity.st_dev;
        watch->inode = identity.st_ino;
        error = uv_poll_init(&service->loop, &watch->handle, watch->fd);
        if (error) {
            close(watch->fd);
            free(subscription);
            free(watch);
            proof_system_error(aTHX_ "libuv poll initialization", -error);
        }
#endif
        watch->handle.data = watch;
        watch->next = service->watches;
        watch->previous = &service->watches;
        if (watch->next) watch->next->previous = &watch->next;
        service->watches = watch;
        if (watch->socket) proof_index_socket(service, watch);
        ++service->watch_count;
    }
    if (interest & 1) events |= UV_READABLE;
    if (interest & 2) events |= UV_WRITABLE;
    group = watch->pending[events];
    if (!group) {
        /* Ordinary one-subscriber watches need no group allocation. */
        if (!watch->initial.first) group = &watch->initial;
        else {
            group = (proof_group *)calloc(1, sizeof(*group));
            if (!group) {
                free(subscription);
                proof_system_error(aTHX_ "libuv watch group allocation", ENOMEM);
            }
            ++service->extra_groups;
        }
        group->watch = watch;
        group->mask = events;
        watch->pending[events] = group;
    }
    if (watch->order == UINT64_MAX) proof_renumber_pending(watch);
    subscription->id = id;
    subscription->order = ++watch->order;
    subscription->group = group;
    subscription->previous = group->last;
    if (group->last) group->last->next = subscription;
    else group->first = subscription;
    group->last = subscription;
    ++watch->interest_count;
    proof_index_interest(service, subscription);
    ++service->interest_count;
    proof_watch_rearm(watch);

bool
_usable()
  CODE:
    dMY_CXT;
    RETVAL = proof_owned(aTHX) && !MY_CXT.closed
        && !(PL_signals & PERL_SIGNALS_UNSAFE_FLAG)
        && (!MY_CXT.service || (MY_CXT.service->pid == proof_getpid()
            && proof_thread_contains(MY_CXT.service) && !MY_CXT.service->closing));
  OUTPUT: RETVAL

int
_has_service()
  CODE:
    dMY_CXT;
    RETVAL = proof_owned(aTHX) && !MY_CXT.closed && MY_CXT.service
        && !(PL_signals & PERL_SIGNALS_UNSAFE_FLAG)
        && MY_CXT.service->pid == proof_getpid() && proof_thread_contains(MY_CXT.service);
  OUTPUT: RETVAL

SV *
_observe_write(id)
    UV id
  CODE:
    proof_service *service = proof_get(aTHX);
    proof_request *request = proof_find_request(service, id);
    AV *row;
    int known, status, submitted, cancel_called, cancel_status;
    size_t progress, index;
    if (!id) XSRETURN_UNDEF;
    if (request) {
        if (request->kind != 2) PERL_THROW_ERROR_ASYNC_LIBUV_OBSERVE_KIND();
        known = request->done || (!request->submitted && request->released);
        status = request->status;
        submitted = request->submitted;
        progress = request->progress;
        cancel_called = request->cancel_called;
        cancel_status = request->cancel_status;
    }
    else {
        for (index = 0; index < PROOF_WRITE_AUDIT; ++index)
            if (service->write_audit[index].id == id) break;
        if (index == PROOF_WRITE_AUDIT) XSRETURN_UNDEF;
        known = service->write_audit[index].known;
        status = service->write_audit[index].status;
        submitted = service->write_audit[index].submitted;
        progress = service->write_audit[index].progress;
        cancel_called = service->write_audit[index].cancel_called;
        cancel_status = service->write_audit[index].cancel_status;
    }
    row = MUTABLE_AV(sv_2mortal(MUTABLE_SV(newAV())));
    av_push(row, newSViv(known));
    av_push(row, known ? newSVuv(progress) : newSV(0));
    av_push(row, newSViv(status));
    av_push(row, newSViv(submitted));
    av_push(row, cancel_called ? newSViv(cancel_status) : newSV(0));
    RETVAL = newRV_inc(MUTABLE_SV(row));
  OUTPUT: RETVAL

int
_pending()
  CODE:
    proof_service *service = proof_get(aTHX);
    proof_stream *stream;
    RETVAL = service->request_count || service->watch_count || service->process_count;
    for (stream = service->streams; stream; stream = stream->next)
        if (stream->closing && !stream->closed) RETVAL = 1;
  OUTPUT: RETVAL

void
_pump(seconds)
    NV seconds
  CODE:
    proof_service *service = proof_get(aTHX);
    if (!(seconds >= 0 && seconds <= 0.01)) PERL_THROW_ERROR_ASYNC_LIBUV_PUMP_WAIT();
    PROOF_TRACE(("pump seconds=%g", (double)seconds));
    if (seconds > 0) {
        uint64_t milliseconds = (uint64_t)(seconds * 1000 + 0.999999);
        uv_timer_start(&service->timer, proof_timer, milliseconds, 0);
        uv_run(&service->loop, UV_RUN_ONCE);
        uv_timer_stop(&service->timer);
    }
    else uv_run(&service->loop, UV_RUN_NOWAIT);

bool
_pump_unless_writing()
  CODE:
    proof_service *service = proof_get(aTHX);
    proof_request *request;
    proof_process *process;
    RETVAL = TRUE;
    for (request = service->requests; request; request = request->next)
        if (request->kind == 2 && !request->done) { RETVAL = FALSE; break; }
    for (process = service->processes; process; process = process->next)
        if (process->length[0] && !process->done[0]) { RETVAL = FALSE; break; }
    /* Keep the check and pump in one native call. A Perl signal handler
     * could otherwise submit a write between them. */
    if (RETVAL) uv_run(&service->loop, UV_RUN_NOWAIT);
  OUTPUT: RETVAL

int
_wait_events(seconds, epoch = 0, until = -1, idle = 0)
    NV seconds
    UV epoch
    NV until
    int idle
  CODE:
#ifdef WIN32
    /* Windows libuv has no notification descriptor to wait on, so the
     * wait runs the loop in bounded slices. Callbacks only record native
     * results, and Windows has no SIGPIPE to guard. Perl emulates alarm
     * and kill with thread messages, which it dispatches only while it
     * sleeps or every few thousand ops. Between slices, a new message is
     * dispatched here and the wait returns EINTR, as a signal interrupts
     * ppoll on Unix. As in Perl's own sleep, dispatching can run a signal
     * handler, which may throw. No native work is in progress by then. */
    proof_service *service = idle ? NULL : proof_get(aTHX);
    int milliseconds, native_timeout, changed = 0;
    SV *scheduler;
    if (!(seconds == -1 || (seconds >= 0 && seconds <= NV_MAX)))
        PERL_THROW_ERROR_ASYNC_LIBUV_WAIT_INVALID();
    if (until >= 0) {
        NV remaining, now;
        dSP;
        int count;
        ENTER;
        SAVETMPS;
        PUSHMARK(SP);
        PUTBACK;
        count = call_pv("XPerl::Task::_now", G_SCALAR);
        SPAGAIN;
        now = count == 1 ? POPn : until;
        PUTBACK;
        FREETMPS;
        LEAVE;
        remaining = until - now;
        if (remaining < 0) remaining = 0;
        if (seconds < 0 || remaining < seconds) seconds = remaining;
    }
    milliseconds = seconds == -1 ? -1
        : seconds >= INT_MAX / 1000.0 ? INT_MAX
        : (int)(seconds * 1000 + 0.999999);
    native_timeout = idle ? -1 : uv_backend_timeout(&service->loop);
    if (native_timeout >= 0 && (milliseconds < 0 || native_timeout < milliseconds))
        milliseconds = native_timeout;
    scheduler = get_sv("XPerl::Task::SCHEDULER", 0);
    if (scheduler && SvROK(scheduler) && SvTYPE(SvRV(scheduler)) == SVt_PVHV) {
        const struct xperl_sched_data * const data
            = Perl_task_scheduler_data(aTHX_ MUTABLE_HV(SvRV(scheduler)));
        SV * const current = data ? SD_GET(data, epoch) : NULL;
        changed = !current || !SvIOK(current) || SvUV(current) != epoch;
    }
    changed |= PL_sig_pending != 0;
    RETVAL = 0;
    PROOF_TRACE(("wait_events seconds=%g until=%g idle=%d ms=%d native=%d changed=%d", (double)seconds, (double)until, idle, milliseconds, native_timeout, changed));
    if (changed || !milliseconds) {
        /* Return at once, as the Unix path does without polling. */
    }
    else if (idle) {
        DWORD result = MsgWaitForMultipleObjects(0, NULL, FALSE,
            milliseconds < 0 ? INFINITE : (DWORD)milliseconds, PROOF_MESSAGES);
        PROOF_TRACE(("idle wait result=%lu", (unsigned long)result));
        if (result == WAIT_OBJECT_0) {
            win32_async_check(aTHX);
            RETVAL = -EINTR;
        }
    }
    else {
        ULONGLONG start = GetTickCount64();
        PROOF_TRACE(("wait begin ms=%d native=%d", milliseconds, native_timeout));
        for (;;) {
            uint64_t slice = PROOF_WAIT_SLICE;
            bool expired = FALSE;
            if (milliseconds > 0) {
                ULONGLONG elapsed = GetTickCount64() - start;
                if (elapsed >= (ULONGLONG)milliseconds) break;
                if ((ULONGLONG)milliseconds - elapsed < slice)
                    slice = (uint64_t)((ULONGLONG)milliseconds - elapsed);
            }
            service->timer.data = &expired;
            uv_timer_start(&service->timer, proof_slice_timer, slice, 0);
            {
                int more = uv_run(&service->loop, UV_RUN_ONCE);
                PROOF_TRACE(("wait slice=%llu more=%d expired=%d ready=%d", (unsigned long long)slice, more, (int)expired, (int)proof_service_ready(service)));
            }
            uv_timer_stop(&service->timer);
            service->timer.data = NULL;
            {
                proof_stream *traced;
                for (traced = service->streams; traced; traced = traced->next)
                    PROOF_TRACE_STREAM("wait", traced);
            }

            /* Stop once another handle's callback has run, as a readable
             * loop descriptor ends the Unix wait. The slice timer can
             * expire in the same iteration, so check for results too. */
            if (!expired || proof_service_ready(service)) break;
            if (LOWORD(GetQueueStatus(PROOF_MESSAGES))) {
                win32_async_check(aTHX);
                RETVAL = -EINTR;
                break;
            }
            if (PL_sig_pending) {
                RETVAL = -EINTR;
                break;
            }
        }
    }
#else
    proof_service *service = idle ? NULL : proof_get(aTHX);
    struct pollfd descriptor;
    struct timespec duration, *timeout;
    sigset_t blocked, previous;
    int milliseconds, native_timeout, result, mask_error, changed = 0;
    SV *scheduler;
    if (!(seconds == -1 || (seconds >= 0 && seconds <= NV_MAX)))
        PERL_THROW_ERROR_ASYNC_LIBUV_WAIT_INVALID();
    if (until >= 0) {
        struct timespec now;
        NV remaining;
        if (clock_gettime(CLOCK_MONOTONIC, &now)) PERL_THROW_ERROR_ASYNC_CLOCK_UNAVAILABLE();
        remaining = until - ((NV)now.tv_sec + now.tv_nsec / 1000000000.0);
        if (remaining < 0) remaining = 0;
        if (seconds < 0 || remaining < seconds) seconds = remaining;
    }
    milliseconds = seconds == -1 ? -1
        : seconds >= INT_MAX / 1000.0 ? INT_MAX
        : (int)(seconds * 1000 + 0.999999);
    native_timeout = idle ? -1 : uv_backend_timeout(&service->loop);
    if (native_timeout >= 0 && (milliseconds < 0 || native_timeout < milliseconds))
        milliseconds = native_timeout;
    descriptor.fd = idle ? -1 : uv_backend_fd(&service->loop);
    descriptor.events = POLLIN;
    descriptor.revents = 0;
    timeout = NULL;
    if (idle && seconds >= 0) {
        /* Timers need neither a libuv loop nor its millisecond rounding. */
        NV bounded = seconds < INT_MAX / 1000.0 ? seconds : INT_MAX / 1000.0;
        duration.tv_sec = (time_t)bounded;
        duration.tv_nsec = (long)((bounded - duration.tv_sec) * 1000000000.0);
        timeout = &duration;
    }
    else if (milliseconds >= 0) {
        duration.tv_sec = milliseconds / 1000;
        duration.tv_nsec = (milliseconds % 1000) * 1000000L;
        timeout = &duration;
    }
    /* Block signals while checking the sleep decision, then restore the
     * caller's mask atomically with the wait. A deferred Perl handler may
     * already have changed the runnable queue or added an earlier timer.
     * libuv retries EINTR internally, so wait on its notification fd and
     * return to Perl on interruption instead. No callbacks run here. */
    scheduler = get_sv("XPerl::Task::SCHEDULER", 0);
    if (scheduler && SvROK(scheduler) && SvTYPE(SvRV(scheduler)) == SVt_PVHV) {
        const struct xperl_sched_data * const data
            = Perl_task_scheduler_data(aTHX_ MUTABLE_HV(SvRV(scheduler)));
        SV * const current = data ? SD_GET(data, epoch) : NULL;
        changed = !current || !SvIOK(current) || SvUV(current) != epoch;
    }
    sigfillset(&blocked);
    mask_error = pthread_sigmask(SIG_BLOCK, &blocked, &previous);
    RETVAL = -mask_error;
    if (!mask_error) {
        changed |= PL_sig_pending != 0;
        result = changed ? 0 : ppoll(idle ? NULL : &descriptor,
                                    idle ? 0 : 1, timeout, &previous);
        RETVAL = result < 0 ? -errno : 0;
        mask_error = pthread_sigmask(SIG_SETMASK, &previous, NULL);
        if (mask_error) RETVAL = -mask_error;
    }
#endif
  OUTPUT: RETVAL

int
_ready()
  CODE:
    proof_service *service = proof_get(aTHX);
    proof_request *request;
    RETVAL = service->ready_groups != NULL;
    for (request = service->requests; request; request = request->next)
        if (request->done && !request->released) { RETVAL = 1; break; }
  OUTPUT: RETVAL

SV *
_events()
  CODE:
    proof_service *service = proof_get(aTHX);
    proof_request *request;
    proof_interest *interest;
    AV *rows = MUTABLE_AV(sv_2mortal(MUTABLE_SV(newAV())));
    for (request = service->requests; request; request = request->next) {
        AV *row;
        if (!request->done || request->released) continue;
        row = MUTABLE_AV(sv_2mortal(MUTABLE_SV(newAV())));
        av_push(rows, newRV_inc(MUTABLE_SV(row)));
        av_push(row, newSVuv(request->id));
        av_push(row, newSViv(request->status));
        if (request->kind == 1 && !request->status) {
            SV *bytes = newSVpvn(request->stream->bytes, request->progress);
            av_push(row, bytes);
            SvTAINTED_on(bytes);
            av_push(row, newSVpvs("publish"));
        }
        else {
            av_push(row, newSVuv(request->kind == 3 && !request->status ? 1 : request->progress));
            if (request->status) {
                char name[128], message[256];
                av_push(row, request->kind == 1 ? newSVpvs("read_error")
                    : request->kind == 2 ? newSVpvs("write_error") : newSVpvs("shutdown_error"));
                av_push(row, newSVpv(uv_err_name_r(request->status, name, sizeof(name)), 0));
                av_push(row, newSVpv(uv_strerror_r(request->status, message, sizeof(message)), 0));
            }
        }
    }
    proof_group *group = service->ready_groups;
    while (group) {
        proof_interest *cursors[PROOF_MASKS];
        int count = 0;
        bool more;
        do {
            assert(count < PROOF_MASKS);
            cursors[count++] = group->first;
            more = group->same_batch_next;
            group = group->ready_next;
        } while (more);
        while ((interest = proof_take_oldest(cursors, count))) {
            AV *row = MUTABLE_AV(sv_2mortal(MUTABLE_SV(newAV())));
            av_push(rows, newRV_inc(MUTABLE_SV(row)));
            av_push(row, newSVuv(interest->id));
            av_push(row, newSViv(interest->group->status));
            av_push(row, newSV(0));
            av_push(row, interest->group->arm_error ? newSVpvs("watch_error") : newSVpvs("ready"));
        }
    }
    RETVAL = newRV_inc(MUTABLE_SV(rows));
  OUTPUT: RETVAL

SV *
_stats()
  CODE:
    proof_service *service = proof_get(aTHX);
    proof_request *request;
    proof_stream *stream;
    AV *values = MUTABLE_AV(sv_2mortal(MUTABLE_SV(newAV())));
    size_t active = 0, buffered = 0;
    for (request = service->requests; request; request = request->next)
        active += request->active != 0;
    for (stream = service->streams; stream; stream = stream->next)
        buffered += stream->used;
    av_push(values, newSVuv(service->request_count));
    av_push(values, newSVuv(active));
    av_push(values, newSVuv(service->write_bytes));
    av_push(values, newSVuv(buffered));
    av_push(values, newSVuv(service->retired));
    av_push(values, newSVuv(service->cancelled_progress));
    av_push(values, newSVuv(service->watch_count));
    av_push(values, newSVuv(service->interest_count));
    av_push(values, newSVuv(service->index_size));
    av_push(values, newSVuv(service->watch_count * sizeof(proof_watch)
        + service->interest_count * sizeof(proof_interest)
        + service->extra_groups * sizeof(proof_group)
        + service->index_size * (sizeof(proof_watch *) + sizeof(proof_interest *))));
    av_push(values, newSVuv(service->stream_count));
    RETVAL = newRV_inc(MUTABLE_SV(values));
  OUTPUT: RETVAL

void
_close(stream_id)
    UV stream_id
  CODE:
    proof_service *service = proof_get(aTHX);
    proof_close_stream(proof_find_stream(aTHX_ service, stream_id, "close"));

void
_reset()
  CODE:
    dMY_CXT;
    SV *running = get_sv("XPerl::Task::SCHEDULER", 0);
    if (running && SvOK(running)) PERL_THROW_ERROR_ASYNC_LIBUV_RESET_RUNNING();
    proof_service *service = proof_get(aTHX);
    int error = proof_quiesce(service);
    if (error) PERL_THROW_ERROR_ASYNC_LIBUV_BUSY(uv_strerror(error));
    proof_thread_detach(service);
    MY_CXT.service = NULL;
    proof_release_reference(service);
    proof_release_reference(service);

int
_process_start(id, argv, input, output_limit, error_limit)
    UV id
    SV *argv
    SV *input
    UV output_limit
    UV error_limit
  CODE:
    proof_service *service = proof_get(aTHX);
    AV *arguments;
    char **values;
    STRLEN input_length, total = 0;
    SV *input_copy = sv_2mortal(newSVsv(input));
    const char *input_bytes = SvPVbyte(input_copy, input_length);
    if (!SvROK(argv) || SvTYPE(SvRV(argv)) != SVt_PVAV
        || av_count(MUTABLE_AV(SvRV(argv))) < 1
        || av_count(MUTABLE_AV(SvRV(argv))) > 256
        || input_length > PROOF_BYTES || output_limit > PROOF_BYTES || error_limit > PROOF_BYTES
        || input_length + output_limit + error_limit > PROOF_BYTES
        || proof_process_find(service, id))
        XSRETURN_IV(UV_EINVAL);
    arguments = MUTABLE_AV(SvRV(argv));
    ENTER;
    Newxz(values, av_count(arguments) + 1, char *);
    SAVEFREEPV((char *)values);
    for (SSize_t i = 0; i <= av_top_index(arguments); ++i) {
        SV **slot = av_fetch(arguments, i, 0);
        SV *copy;
        STRLEN length;
        if (!slot) proof_failure(aTHX_ "process", "Missing process argument");
        copy = sv_2mortal(newSVsv(*slot));
        if (!SvOK(copy) || SvROK(copy))
            proof_failure(aTHX_ "process", "Invalid process argument");
        values[i] = SvPVbyte(copy, length);
        total += length + 1;
        if (total > 1024 * 1024 || memchr(values[i], 0, length) || (!i && !length))
            proof_failure(aTHX_ "process", "Invalid process argument bytes");
    }
    RETVAL = proof_process_spawn(service, id, values, input_bytes, input_length,
        (size_t)output_limit, (size_t)error_limit);
    LEAVE;
  OUTPUT: RETVAL

int
_process_notification(id)
    UV id
  CODE:
    proof_process *process = proof_process_find(proof_get(aTHX), id);
    RETVAL = process ? process->notify[0] : -1;
  OUTPUT: RETVAL

SV *
_process_result(id)
    UV id
  CODE:
    proof_process *process = proof_process_find(proof_get(aTHX), id);
    if (!process || !proof_process_terminal(process)) XSRETURN_UNDEF;
    AV *row = MUTABLE_AV(sv_2mortal(MUTABLE_SV(newAV())));
    av_push(row, newSViv(process->error));
    av_push(row, newSViv(process->overflow));
    av_push(row, newSVuv(process->requested));
    av_push(row, newSViv((IV)process->exit_status));
    av_push(row, newSViv(process->term_signal));
    av_push(row, newSVpvn(process->bytes[1], process->used[1]));
    av_push(row, newSVpvn(process->bytes[2], process->used[2]));
    RETVAL = newRV_inc(MUTABLE_SV(row));
  OUTPUT: RETVAL

void
_process_release(id)
    UV id
  CODE:
    proof_process *process = proof_process_find(proof_get(aTHX), id);
    if (process) proof_process_release(process);

UV
_process_count()
  CODE:
    RETVAL = proof_get(aTHX)->process_count;
  OUTPUT: RETVAL

bool
_process_available()
  CODE:
#ifdef PROOF_PROCESS_UNAVAILABLE
    RETVAL = FALSE;
#else
    RETVAL = TRUE;
#endif
  OUTPUT: RETVAL

bool
_process_isolated()
  CODE:
#ifdef PROOF_PROCESS_PIDFD
    RETVAL = !proof_process_clone3_missing;
#else
    RETVAL = FALSE;
#endif
  OUTPUT: RETVAL

void
_test_pause_owner_exit()
  CODE:
    proof_service *service = proof_get(aTHX);
    proof_mutex_lock(&proof_exit_lock);
    proof_exit_entered = proof_exit_released = proof_exit_finished = 0;
    service->pause_exit = 1;
    proof_mutex_unlock(&proof_exit_lock);

int
_test_owner_exit_state()
  CODE:
    proof_mutex_lock(&proof_exit_lock);
    RETVAL = proof_exit_finished ? 2 : proof_exit_entered;
    proof_mutex_unlock(&proof_exit_lock);
  OUTPUT: RETVAL

void
_test_release_owner_exit()
  CODE:
    proof_mutex_lock(&proof_exit_lock);
    proof_exit_released = 1;
    proof_cond_broadcast(&proof_exit_condition);
    proof_mutex_unlock(&proof_exit_lock);

MODULE = XPerl::Async::IO::UV PACKAGE = XPerl::Task::Backend::Libuv::Stream

void
DESTROY(...)
  PPCODE:
    int saved_errno = errno;
    if (items == 1) proof_drop_stream_owner(aTHX_ ST(0));
    errno = saved_errno;
    XSRETURN_EMPTY;
