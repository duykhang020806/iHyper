// SPDX-License-Identifier: GPL-3.0-or-later

// Guest pthread pool isolation regressions: thread-local cwd / I/O policy / credentials,
// blocked thread-directed SIGPIPE, distinct sequential thread IDs, per-thread CPU baselines,
// and fork/suspend safety across host pthread reuse.
#include <assert.h>
#include <errno.h>
#include <mach/mach.h>
#include <pthread.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

extern int __pthread_chdir(const char* path);

static void* set_tls_overrides(void* arg) {
  (void)arg;
  assert(__pthread_chdir("/tmp") == 0);
  assert(setiopolicy_np(IOPOL_TYPE_DISK, IOPOL_SCOPE_THREAD, IOPOL_THROTTLE) == 0);
  assert(getiopolicy_np(IOPOL_TYPE_DISK, IOPOL_SCOPE_THREAD) == IOPOL_THROTTLE);
  // Exercise pthread_setugid_np when running as root; ignore EPERM otherwise.
  if (geteuid() == 0) {
    assert(pthread_setugid_np(501, 501) == 0);
    assert(geteuid() == 501 && getegid() == 501);
  }
  return NULL;
}

struct TlsCheck {
  char cwd[256];
  int iopol;
  uid_t euid;
};

static void* check_tls_clean(void* arg) {
  struct TlsCheck* out = (struct TlsCheck*)arg;
  assert(getcwd(out->cwd, sizeof out->cwd) != NULL);
  out->iopol = getiopolicy_np(IOPOL_TYPE_DISK, IOPOL_SCOPE_THREAD);
  out->euid = geteuid();
  return NULL;
}

static void* leave_pending_sigpipe(void* arg) {
  (void)arg;
  sigset_t set;
  sigemptyset(&set);
  sigaddset(&set, SIGPIPE);
  assert(pthread_sigmask(SIG_BLOCK, &set, NULL) == 0);
  int p[2];
  assert(pipe(p) == 0);
  close(p[0]);
  char c = 'x';
  ssize_t r = write(p[1], &c, 1);
  assert(r == -1 && errno == EPIPE);
  close(p[1]);
  // Exit with SIGPIPE still blocked and pending on this thread.
  return NULL;
}

static void* expect_no_sigpipe(void* arg) {
  int* ran = (int*)arg;
  sigset_t set;
  sigemptyset(&set);
  sigaddset(&set, SIGPIPE);
  assert(pthread_sigmask(SIG_UNBLOCK, &set, NULL) == 0);
  *ran = 1;
  return NULL;
}

struct IdResult {
  uint64_t tid;
  uint64_t info_tid;
};

static void* capture_id(void* arg) {
  struct IdResult* r = (struct IdResult*)arg;
  assert(pthread_threadid_np(NULL, &r->tid) == 0);
  thread_identifier_info_data_t info;
  mach_msg_type_number_t cnt = THREAD_IDENTIFIER_INFO_COUNT;
  assert(thread_info(mach_thread_self(), THREAD_IDENTIFIER_INFO, (thread_info_t)&info, &cnt) ==
         KERN_SUCCESS);
  r->info_tid = info.thread_id;
  return NULL;
}

static void* burn_cpu(void* arg) {
  (void)arg;
  struct timespec t0, now;
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &t0);
  volatile uint64_t acc = 0;
  for (int rounds = 0; rounds < 200; ++rounds) {
    for (int i = 0; i < 200000; ++i) acc += (uint64_t)i * 3u;
    clock_gettime(CLOCK_THREAD_CPUTIME_ID, &now);
    int64_t ms = (now.tv_sec - t0.tv_sec) * 1000LL + (now.tv_nsec - t0.tv_nsec) / 1000000LL;
    if (ms >= 40) break;
  }
  return (void*)(uintptr_t)acc;
}

struct CpuSample {
  uint64_t basic_us;
  uint64_t clock_us;
};

static void* sample_fresh_cpu(void* arg) {
  struct CpuSample* out = (struct CpuSample*)arg;
  thread_basic_info_data_t bi;
  mach_msg_type_number_t cnt = THREAD_BASIC_INFO_COUNT;
  assert(thread_info(mach_thread_self(), THREAD_BASIC_INFO, (thread_info_t)&bi, &cnt) ==
         KERN_SUCCESS);
  out->basic_us = (uint64_t)bi.user_time.seconds * 1000000ULL + (uint64_t)bi.user_time.microseconds +
                  (uint64_t)bi.system_time.seconds * 1000000ULL +
                  (uint64_t)bi.system_time.microseconds;
  struct timespec ts;
  assert(clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts) == 0);
  out->clock_us = (uint64_t)ts.tv_sec * 1000000ULL + (uint64_t)ts.tv_nsec / 1000ULL;
  return NULL;
}

static void* noop_thread(void* arg) { return arg; }

static void* fork_from_reused_worker(void* arg) {
  (void)arg;
  uint64_t parent_tid = 0;
  assert(pthread_threadid_np(NULL, &parent_tid) == 0 && parent_tid != 0);
  int fds[2];
  assert(pipe(fds) == 0);
  pid_t pid = fork();
  assert(pid >= 0);
  if (pid == 0) {
    close(fds[0]);
    uint64_t child_tid = 0;
    assert(pthread_threadid_np(NULL, &child_tid) == 0 && child_tid != 0);
    assert(child_tid != parent_tid);
    thread_identifier_info_data_t id_info;
    mach_msg_type_number_t id_cnt = THREAD_IDENTIFIER_INFO_COUNT;
    assert(thread_info(mach_thread_self(), THREAD_IDENTIFIER_INFO, (thread_info_t)&id_info,
                       &id_cnt) == KERN_SUCCESS);
    assert(id_info.thread_id == child_tid);

    // Child's Linux CPU counters start fresh; verify baselines were cleared on fork so CPU
    // usage advances well beyond the 1-tick floor.
    burn_cpu(NULL);
    struct CpuSample cs = {0, 0};
    sample_fresh_cpu(&cs);
    assert(cs.basic_us >= 15000ULL);
    assert(cs.clock_us >= 15000ULL);

    // Spawn two sequential threads in the child (so the second reuses the first's pooled host)
    // and report the reused ID back to the parent to verify process-qualified uniqueness.
    pthread_t ct1, ct2;
    struct IdResult cr1 = {0, 0}, cr2 = {0, 0};
    assert(pthread_create(&ct1, NULL, capture_id, &cr1) == 0);
    assert(pthread_join(ct1, NULL) == 0);
    assert(pthread_create(&ct2, NULL, capture_id, &cr2) == 0);
    assert(pthread_join(ct2, NULL) == 0);
    assert(cr1.tid != 0 && cr1.tid == cr1.info_tid && cr1.tid != child_tid);
    assert(cr2.tid != 0 && cr2.tid == cr2.info_tid && cr2.tid != cr1.tid && cr2.tid != child_tid);
    assert(write(fds[1], &cr2.tid, sizeof cr2.tid) == (ssize_t)sizeof cr2.tid);
    close(fds[1]);
    _exit(0);
  }
  close(fds[1]);
  pthread_t pt1, pt2;
  struct IdResult pr1 = {0, 0}, pr2 = {0, 0};
  assert(pthread_create(&pt1, NULL, capture_id, &pr1) == 0);
  assert(pthread_join(pt1, NULL) == 0);
  assert(pthread_create(&pt2, NULL, capture_id, &pr2) == 0);
  assert(pthread_join(pt2, NULL) == 0);
  uint64_t child_worker_tid = 0;
  assert(read(fds[0], &child_worker_tid, sizeof child_worker_tid) ==
         (ssize_t)sizeof child_worker_tid);
  close(fds[0]);
  int st = 0;
  assert(waitpid(pid, &st, 0) == pid && WIFEXITED(st) && WEXITSTATUS(st) == 0);
  assert(child_worker_tid != pr1.tid && child_worker_tid != pr2.tid &&
         child_worker_tid != parent_tid);
  return NULL;
}

int main(void) {
  // 1. Thread-local cwd, I/O policy, and assumed credentials do not leak across reuse.
  assert(chdir("/") == 0);
  uid_t proc_euid = geteuid();
  for (int i = 0; i < 4; ++i) {
    pthread_t t1, t2;
    struct TlsCheck chk;
    memset(&chk, 0, sizeof chk);
    assert(pthread_create(&t1, NULL, set_tls_overrides, NULL) == 0);
    assert(pthread_join(t1, NULL) == 0);
    assert(pthread_create(&t2, NULL, check_tls_clean, &chk) == 0);
    assert(pthread_join(t2, NULL) == 0);
    assert(strcmp(chk.cwd, "/") == 0);
    assert(chk.iopol == IOPOL_DEFAULT);
    assert(chk.euid == proc_euid);
  }
  puts("ok tls isolation across pooled reuse");

  // 2. Pending thread-directed SIGPIPE does not kill the next unblocked guest pthread.
  for (int i = 0; i < 8; ++i) {
    pthread_t t1, t2;
    int ran = 0;
    assert(pthread_create(&t1, NULL, leave_pending_sigpipe, NULL) == 0);
    assert(pthread_join(t1, NULL) == 0);
    assert(pthread_create(&t2, NULL, expect_no_sigpipe, &ran) == 0);
    assert(pthread_join(t2, NULL) == 0);
    assert(ran == 1);
  }
  puts("ok blocked SIGPIPE not delivered to reused thread");

  // 3. Sequential pooled pthreads receive distinct thread IDs matching THREAD_IDENTIFIER_INFO.
  uint64_t prev_tid = 0;
  for (int i = 0; i < 16; ++i) {
    pthread_t t;
    struct IdResult r = {0, 0};
    assert(pthread_create(&t, NULL, capture_id, &r) == 0);
    assert(pthread_join(t, NULL) == 0);
    assert(r.tid != 0 && r.tid == r.info_tid);
    assert(r.tid != prev_tid);
    prev_tid = r.tid;
  }
  puts("ok distinct sequential thread IDs");

  // 4. Fresh logical thread after a CPU-heavy thread starts with a fresh CPU baseline.
  {
    pthread_t heavy, fresh;
    struct CpuSample s = {0, 0};
    assert(pthread_create(&heavy, NULL, burn_cpu, NULL) == 0);
    assert(pthread_join(heavy, NULL) == 0);
    assert(pthread_create(&fresh, NULL, sample_fresh_cpu, &s) == 0);
    assert(pthread_join(fresh, NULL) == 0);
    assert(s.basic_us < 20000ULL);
    assert(s.clock_us < 20000ULL);
  }
  puts("ok per-thread CPU accounting baseline");

  // 5. Fork with parked idle threads in pool succeeds and child can spawn/join cleanly.
  for (int i = 0; i < 4; ++i) {
    pthread_t t;
    assert(pthread_create(&t, NULL, noop_thread, NULL) == 0);
    assert(pthread_join(t, NULL) == 0);
  }
  pid_t pid = fork();
  assert(pid >= 0);
  if (pid == 0) {
    for (int i = 0; i < 8; ++i) {
      pthread_t t;
      assert(pthread_create(&t, NULL, noop_thread, NULL) == 0);
      assert(pthread_join(t, NULL) == 0);
    }
    _exit(0);
  }
  int st = 0;
  assert(waitpid(pid, &st, 0) == pid && WIFEXITED(st) && WEXITSTATUS(st) == 0);
  puts("ok fork with idle thread pool");

  // 5b. Fork from a CPU-heavy reused pthread resets child ID and CPU baselines.
  {
    pthread_t heavy, forker;
    assert(pthread_create(&heavy, NULL, burn_cpu, NULL) == 0);
    assert(pthread_join(heavy, NULL) == 0);
    assert(pthread_create(&forker, NULL, fork_from_reused_worker, NULL) == 0);
    assert(pthread_join(forker, NULL) == 0);
  }
  puts("ok fork from reused pthread resets ID and CPU baselines");

  // 6. Concurrent thread_suspend racing with thread exit does not corrupt the next pooled thread.
  for (int i = 0; i < 32; ++i) {
    pthread_t t;
    assert(pthread_create(&t, NULL, noop_thread, NULL) == 0);
    mach_port_t mp = pthread_mach_thread_np(t);
    if (mp != MACH_PORT_NULL) {
      kern_return_t kr = thread_suspend(mp);
      if (kr == KERN_SUCCESS) (void)thread_resume(mp);
    }
    assert(pthread_join(t, NULL) == 0);
  }
  // Confirm a subsequent thread starts and joins normally (not stuck suspended).
  {
    pthread_t t;
    assert(pthread_create(&t, NULL, noop_thread, NULL) == 0);
    assert(pthread_join(t, NULL) == 0);
  }
  puts("ok suspend race across pooled exit");
  puts("done");
  return 0;
}
