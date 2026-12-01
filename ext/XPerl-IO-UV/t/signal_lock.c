#include <uv.h>
#include <errno.h>
#include <pthread.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>

static int late;
static int start_thread[2], initializer_has_lock[2], release_initializer[2];
static pthread_mutex_t host_lock = PTHREAD_MUTEX_INITIALIZER;
static pid_t parent_pid;

static void send_byte(int fd) {
  char byte = 'x';
  if (write(fd, &byte, 1) != 1) abort();
}
static void receive_byte(int fd) {
  char byte;
  if (read(fd, &byte, 1) != 1) abort();
}

static void host_prepare(void) {
  send_byte(start_thread[1]);
  if (late) receive_byte(initializer_has_lock[0]);
  else {
    if (pthread_mutex_lock(&host_lock)) abort();
    if (pthread_mutex_unlock(&host_lock)) abort();
  }
}
int __real_sigaction(int sig, const struct sigaction *act, struct sigaction *old);
int __wrap_sigaction(int sig, const struct sigaction *act, struct sigaction *old) {
  if (late && getpid() == parent_pid && sig == SIGUSR1 && act
      && act->sa_handler != SIG_DFL && act->sa_handler != SIG_IGN) {
    /* uv_signal_start holds the signal tree lock, before inserting the handle. */
    send_byte(initializer_has_lock[1]);
    receive_byte(release_initializer[0]);
  }
  return __real_sigaction(sig, act, old);
}
static void caught(uv_signal_t *h, int sig) {
  if (sig != SIGUSR2) abort();
  uv_signal_stop(h);
  uv_close((uv_handle_t *)h, NULL);
}
static void *contend(void *unused) {
  uv_loop_t loop = {0};
  uv_signal_t sig;
  (void) unused;
  if (uv_loop_init(&loop) || uv_signal_init(&loop, &sig)) abort();
  for (int attempt = 0; attempt < 5000; ++attempt) {
    if (uv_signal_start(&sig, caught, SIGUSR2) || uv_signal_stop(&sig))
      abort();
  }
  uv_close((uv_handle_t *)&sig, NULL);
  uv_run(&loop, UV_RUN_DEFAULT);
  if (uv_loop_close(&loop)) abort();
  return NULL;
}
static void *worker(void *unused) {
  uv_loop_t loop = {0};
  uv_signal_t sig;
  (void) unused;
  if (!late) {
    if (pthread_mutex_lock(&host_lock)) abort();
    send_byte(initializer_has_lock[1]);
  }
  receive_byte(start_thread[0]);
  if (uv_loop_init(&loop)) abort();
  if (late) {
    if (uv_signal_init(&loop, &sig) || uv_signal_start(&sig, caught, SIGUSR1)) abort();
    uv_close((uv_handle_t *)&sig, NULL);
    uv_run(&loop, UV_RUN_DEFAULT);
  } else if (pthread_mutex_unlock(&host_lock)) abort();
  if (uv_loop_close(&loop)) abort();
  return NULL;
}
static int exercise(int argc, char **argv) {
  uv_loop_t warm = {0};
  pthread_t thread;
  int status;
  if (argc != 2) return 2;
  if (!strcmp(argv[1], "contended")) {
    pthread_t threads[6];
    for (int index = 0; index < 6; ++index)
      if (pthread_create(&threads[index], NULL, contend, NULL)) abort();
    for (int index = 0; index < 6; ++index)
      if (pthread_join(threads[index], NULL)) abort();
    uv_library_shutdown();
    puts("concurrent signal registration completed");
    return 0;
  }
  late = !strcmp(argv[1], "late");
  if (late) {
#if !defined(__GLIBC__) || !defined(__GLIBC_PREREQ)
    return 77;
#elif !__GLIBC_PREREQ(2,36)
    return 77;
#endif
  }
  parent_pid = getpid();
  if (pipe(start_thread) || pipe(initializer_has_lock) || pipe(release_initializer)) return 3;
  if (pthread_atfork(host_prepare, NULL, NULL)) abort();
  if (!late && uv_loop_init(&warm)) abort();
  if (pthread_create(&thread, NULL, worker, NULL)) abort();
  if (!late) receive_byte(initializer_has_lock[0]);
  pid_t child = fork();
  if (child < 0) abort();
  if (child == 0) {
    alarm(3);
    if (late) {
      uv_loop_t loop = {0};
      uv_signal_t sig;
      if (uv_loop_init(&loop) || uv_signal_init(&loop, &sig)
          || uv_signal_start(&sig, caught, SIGUSR2) || kill(getpid(), SIGUSR2))
        _exit(4);
      uv_run(&loop, UV_RUN_DEFAULT);
      if (uv_loop_close(&loop)) _exit(5);
    }
    _exit(0);
  }
  if (waitpid(child, &status, 0) != child) abort();
  if (late) send_byte(release_initializer[1]);
  if (pthread_join(thread, NULL)) abort();
  if (!late && uv_loop_close(&warm)) abort();
  if (!WIFEXITED(status) || WEXITSTATUS(status)) {
    fprintf(stderr, "child status=%d\n", status);
    return 6;
  }
  puts(late ? "late fork hook: child signal watch completed" : "host prepare: parent loop initialization completed");
  return 0;
}

static volatile sig_atomic_t group_id;
static volatile sig_atomic_t timed_out;

static void limit_reached(int signum) {
  (void) signum;
  timed_out = 1;
  kill(-group_id, SIGKILL);
}

int main(int argc, char **argv) {
  /* Signal registration blocks SIGALRM while holding its lock. Supervise
   * the whole process group so a deadlocked probe cannot hold TAP open. */
  struct sigaction action = {0};
  int status;
  pid_t child = fork();
  if (child == -1) return 8;
  if (!child) {
    if (setpgid(0, 0)) _exit(8);
    int result = exercise(argc, argv);
    fflush(stdout);
    _exit(result);
  }
  if (setpgid(child, child) == -1 && errno != EACCES && errno != ESRCH)
    abort();
  group_id = child;
  action.sa_handler = limit_reached;
  sigemptyset(&action.sa_mask);
  if (sigaction(SIGALRM, &action, NULL)) abort();
  alarm(7);
  pid_t waited;
  do { waited = waitpid(child, &status, 0); } while (waited < 0 && errno == EINTR);
  alarm(0);
  if (waited != child) abort();
  if (timed_out) {
    fputs("fork locking probe timed out\n", stderr);
    return 9;
  }
  if (!WIFEXITED(status) || WEXITSTATUS(status)) {
    kill(-child, SIGKILL);
    return WIFEXITED(status) ? WEXITSTATUS(status) : 10;
  }
  return 0;
}
