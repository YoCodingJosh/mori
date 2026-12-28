/* Copyright 2026 Josh Kennedy
   SPDX-License-Identifier: Apache-2.0 */

/* The blocking pool (D0113, M18). Some C calls may wait for long, as a name lookup waits on the
   network: run on a scheduler thread, one would hold up every process queued there. So they
   run on threads of their own, as BEAM's dirty schedulers run its blocking calls, while the
   process that made the call parks and the schedulers run the rest.

   A pool thread runs plain C only: it never touches a Mori value or runs a process. The pool
   starts a thread whenever a call comes and every thread is busy, up to POOL_MAX, and an idle
   thread waits for the next call. A call's record is on the heap, not on its process's stack,
   since the process may stop waiting first, when its deadline passes or its life ends; then
   whichever of the two finishes last frees it. */

#include "rt_internal.h"

#include <pthread.h>
#include <stdlib.h>

#define POOL_MAX 64

/* Calls not yet finished, which will wake a process: needs the runtime's lock. */
static uint32_t in_flight;

bool mori_pool_busy(void) { return in_flight > 0; }

typedef struct call {
  struct call *next;
  void (*run)(void *data);
  void (*discard)(void *data);
  void *data;
  /* The rest needs the runtime's lock. */
  mori_wait wait;
  bool waiting; /* its process still waits for it */
  bool done;    /* `run` has returned */
} call;

/* The pool's own lock guards its queue and counts. It is taken inside the runtime's lock,
   never around it. */
static struct {
  pthread_mutex_t lock;
  pthread_cond_t work;
  call *first, *last;
  uint32_t queued, threads, idle;
} pool = {.lock = PTHREAD_MUTEX_INITIALIZER, .work = PTHREAD_COND_INITIALIZER};

static void free_call(call *c) {
  mori_proc_let_go(c->wait.p);
  free(c);
}

static void forget(call *c) {
  c->discard(c->data);
  free(c->data);
  free_call(c);
}

/* With the runtime's lock held: wakes the process, or frees the call if nothing waits. */
static void finished(call *c) {
  c->done = true;
  in_flight--;
  if (c->waiting && mori_wait_alive(&c->wait)) mori_wait_settle_outside(&c->wait, MORI_READY);
  else forget(c);
}

static void *pool_thread(void *unused) {
  (void)unused;
  pthread_mutex_lock(&pool.lock);
  for (;;) {
    while (pool.first == NULL) {
      pool.idle++;
      pthread_cond_wait(&pool.work, &pool.lock);
      pool.idle--;
    }
    call *c = pool.first;
    pool.first = c->next;
    if (pool.first == NULL) pool.last = NULL;
    pool.queued--;
    pthread_mutex_unlock(&pool.lock);
    c->run(c->data);
    mori_lock_outside();
    finished(c);
    mori_unlock_outside();
    pthread_mutex_lock(&pool.lock);
  }
  return NULL;
}

/* Queues `c` for a pool thread, starting one if every thread is busy; says whether a thread
   will run it. */
static bool queue(call *c) {
  pthread_mutex_lock(&pool.lock);
  if (pool.last != NULL) pool.last->next = c;
  else pool.first = c;
  pool.last = c;
  pool.queued++;
  if (pool.queued > pool.idle && pool.threads < POOL_MAX) {
    pthread_t thread;
    pthread_attr_t attr;
    pthread_attr_init(&attr);
    pthread_attr_setdetachstate(&attr, PTHREAD_CREATE_DETACHED);
    if (pthread_create(&thread, &attr, pool_thread, NULL) == 0) pool.threads++;
    pthread_attr_destroy(&attr);
  }
  bool runs = pool.threads > 0;
  if (runs) pthread_cond_signal(&pool.work);
  else {
    pool.first = pool.last = NULL;
    pool.queued = 0;
  }
  pthread_mutex_unlock(&pool.lock);
  return runs;
}

/* {1 Blocking C functions} (D0114) */

void *mori_c_call_new(size_t size) {
  void *call = calloc(1, size);
  if (call == NULL) mori_crash(NULL, "out of memory");
  return call;
}

void mori_c_call_free(void *call) { free(call); }

/* A C call's record holds C values only: there is nothing to free but the record. */
static void nothing_to_discard(void *call) { (void)call; }

void mori_c_blocking(void (*run)(void *call), void *call) {
  if (mori_kept_on_main()) {
    run(call);
    return;
  }
  mori_lock();
  mori_blocking(run, nothing_to_discard, call, -1);
  mori_unlock();
}

int mori_blocking(void (*run)(void *data), void (*discard)(void *data), void *data,
                  int64_t deadline) {
  call *c = calloc(1, sizeof *c);
  if (c == NULL) mori_crash(NULL, "out of memory");
  c->run = run;
  c->discard = discard;
  c->data = data;
  c->waiting = true;
  mori_wait_begin(&c->wait);
  mori_proc_keep(c->wait.p);
  in_flight++;
  if (!queue(c)) {
    in_flight--;
    /* No thread could start: the call runs here, holding up this thread only. */
    free_call(c);
    mori_unlock();
    run(data);
    mori_lock();
    return MORI_READY;
  }
  int outcome = mori_wait_park(&c->wait, deadline);
  c->waiting = false;
  if (outcome == MORI_READY) free_call(c);
  else if (c->done) forget(c);
  return outcome;
}
