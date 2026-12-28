/* Copyright 2026 Josh Kennedy
   SPDX-License-Identifier: Apache-2.0 */

/* The scheduler (D0111, M18): processes on several threads, as the interpreter's Sched runs
   them on one.

   Each process runs on a stack of its own, and a few instructions of assembly switch from one
   to the next (D0107). There is a scheduler thread for each core, or MORI_THREADS of them, and
   each has its own queue of ready processes. A process runs until it waits or has made its
   slice of calls and loop steps, which generated code counts, and then lets the others run.
   The process that waits picks the next itself, the one in its thread's queue that became
   ready first, and switches straight to it. When there is nothing to run, the thread switches
   to its own stack, its home, and waits there: one thread at a time keeps time, waiting in the
   poller for the next timer or socket, and the others sleep until work comes.

   A process stays on the thread that made it ready, so a message and its answer pass between
   two processes on one thread without waking another. Other threads take only work to spare,
   as Go's scheduler does: the oldest entry of a queue that holds two or more, or an only entry
   that its thread will not run next, because the process before it was preempted at its
   slice's end, or because a thread that runs no process made it ready. A thread that runs out
   takes such work from the longest queue that has some, and only then is another woken for it,
   one at a time: until the thread woken has looked, no other is, and once it has found work
   it wakes the next if more is left. Waking a thread for every process made ready, which the
   thread then took, moved a message to another thread at nearly every hop.

   One lock guards what processes share: lives, timers and sockets. A process holds it only
   inside the runtime, never while its own code runs. A cast, a spawn, and an actor's wait for
   its next message, take none of it while they may (D0117, D0138): a mailbox has a lock of its
   own, as each thread's queue does, held for a few instructions. A switch carries the lock to
   a process that stopped holding it, and one that did not lets go of it as it arrives. A
   process sets `switching` before anything can make it ready without the lock, and the one
   switched to clears it once the stack is left: a thread runs a process only once its switch
   away is done. A thread marked switching never waits for the lock, so a thread holding the
   lock can wait for the mark to clear.

   A life that ends takes others with it, through its links and its supervisor, and the
   runtime ends them as the interpreter does, at once and in order. A process another thread
   is running cannot be ended under it, so the thread ending lives first stops the others at
   their next safe point: the end of a slice or a call into the runtime, where they wait for the
   lock. A stopped process whose life was ended leaves it there, before its own code runs
   again.

   An actor waiting between messages holds nothing on its stack, so it has none (D0138). The
   next actor to run that has none either goes on on the same stack, with no switch, in memory
   the processor still has in its caches. Only a process that waits inside its code keeps a
   stack, so a program maps as many as it has such processes, however many actors it spawns.

   An actor that declares MainThread is kept on the main thread, the program's own, with its
   C calls (D0115). Its ready processes wait in a queue of their own, which only that thread
   runs and no other takes from; it runs whichever of that queue's and its own became ready
   first. */

#define _GNU_SOURCE
#include "rt_proc.h"

#include <errno.h>
#include <pthread.h>
#include <sched.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <time.h>
#include <unistd.h>

/* {1 Sanitizers}

   AddressSanitizer must be told when the stack changes, or it takes the next stack for a wild
   overflow of the last. A stack it never comes back to is given no place to save its state,
   so it forgets it. A stack used again keeps the marks its old frames left, so they are
   cleared first. ThreadSanitizer keeps a record of each stack, a fiber, and must be told which
   one runs. */

#ifdef MORI_ASAN
void __sanitizer_start_switch_fiber(void **fake_stack_save, const void *bottom, size_t size);
void __sanitizer_finish_switch_fiber(void *fake_stack_save, const void **bottom_old,
                                     size_t *size_old);
void __asan_unpoison_memory_region(void const volatile *addr, size_t size);
#endif
#ifdef MORI_TSAN
void *__tsan_create_fiber(unsigned flags);
void __tsan_destroy_fiber(void *fiber);
void __tsan_switch_to_fiber(void *fiber, unsigned flags);
void __tsan_mutex_pre_lock(void *addr, unsigned flags);
void __tsan_mutex_post_lock(void *addr, unsigned flags, int recursion);
int __tsan_mutex_pre_unlock(void *addr, unsigned flags);
void __tsan_mutex_post_unlock(void *addr, unsigned flags);
#endif

/* {1 Switching stacks}

   mori_switch(save, to) saves the registers a C function must keep, stores the stack pointer
   in *save, and resumes the process whose stack pointer is `to`: it restores that process's
   registers and returns to where it called mori_switch. A fresh stack starts with a frame that
   returns into its entry: stack_entry for a process, home_entry for a thread's scheduler. */

void mori_switch(void **save, void *to);

#if defined(__APPLE__)
#define MORI_ASM_NAME "_mori_switch"
#define MORI_ASM_TYPE ""
#define MORI_ASM_SIZE ""
#else
#define MORI_ASM_NAME "mori_switch"
#define MORI_ASM_TYPE ".type mori_switch, @function\n"
#define MORI_ASM_SIZE ".size mori_switch, .-mori_switch\n"
#endif

#if defined(__x86_64__)
/* rbp, rbx and r12 to r15, pushed below the return address. */
__asm__(".text\n"
        ".globl " MORI_ASM_NAME "\n" MORI_ASM_TYPE ".p2align 4\n" MORI_ASM_NAME ":\n"
        "  pushq %rbp\n"
        "  pushq %rbx\n"
        "  pushq %r12\n"
        "  pushq %r13\n"
        "  pushq %r14\n"
        "  pushq %r15\n"
        "  movq %rsp, (%rdi)\n"
        "  movq %rsi, %rsp\n"
        "  popq %r15\n"
        "  popq %r14\n"
        "  popq %r13\n"
        "  popq %r12\n"
        "  popq %rbx\n"
        "  popq %rbp\n"
        "  ret\n" MORI_ASM_SIZE);
#define FRAME_WORDS 8
#define FRAME_RETURN 6
#elif defined(__aarch64__)
/* x19 to x30 and d8 to d15, in 176 bytes so the stack stays aligned to 16. */
__asm__(".text\n"
        ".globl " MORI_ASM_NAME "\n" MORI_ASM_TYPE ".p2align 2\n" MORI_ASM_NAME ":\n"
        "  sub sp, sp, #176\n"
        "  stp x19, x20, [sp, #0]\n"
        "  stp x21, x22, [sp, #16]\n"
        "  stp x23, x24, [sp, #32]\n"
        "  stp x25, x26, [sp, #48]\n"
        "  stp x27, x28, [sp, #64]\n"
        "  stp x29, x30, [sp, #80]\n"
        "  stp d8, d9, [sp, #96]\n"
        "  stp d10, d11, [sp, #112]\n"
        "  stp d12, d13, [sp, #128]\n"
        "  stp d14, d15, [sp, #144]\n"
        "  mov x9, sp\n"
        "  str x9, [x0]\n"
        "  mov sp, x1\n"
        "  ldp x19, x20, [sp, #0]\n"
        "  ldp x21, x22, [sp, #16]\n"
        "  ldp x23, x24, [sp, #32]\n"
        "  ldp x25, x26, [sp, #48]\n"
        "  ldp x27, x28, [sp, #64]\n"
        "  ldp x29, x30, [sp, #80]\n"
        "  ldp d8, d9, [sp, #96]\n"
        "  ldp d10, d11, [sp, #112]\n"
        "  ldp d12, d13, [sp, #128]\n"
        "  ldp d14, d15, [sp, #144]\n"
        "  add sp, sp, #176\n"
        "  ret\n" MORI_ASM_SIZE);
#define FRAME_WORDS 22
#define FRAME_RETURN 11
#else
#error "mori's runtime switches stacks only on x86-64 and arm64"
#endif

/* {1 Threads} */

typedef struct {
  mori_proc *p;
  uint32_t gen;
  /* When it became ready, to choose between the first thread's queue and the kept one; the
     other threads' queues have no need of it. */
  uint64_t order;
  bool spare;     /* another thread may take it even when it is its queue's only entry */
} ready_task;

/* Ready processes, first in first out, under `lock`. `queued` is its length, which other
   threads read without the lock to choose a queue to take from. `ordered` says the main
   thread compares its entries' ages with another queue's. */
typedef struct {
  mori_spin lock;
  ready_task *tasks;
  uint32_t first, len, room;
  uint32_t queued;
  bool ordered;
} ring;

typedef struct mori_worker {
  uint32_t index;
  pthread_t thread;
  mori_stack *home; /* the stack its scheduler waits on */
  void *home_sp;
  ring ready;
  pthread_cond_t wake;
  struct mori_worker *next_sleeper;
  bool signalled; /* woken to look for work, and has not looked yet */
  bool holds;     /* holds the lock */
  bool executing; /* runs without the lock, outside the runtime or on a path that needs none */
  bool carrying;  /* the switch under way carries the lock */
  uint32_t waits; /* waits without the lock, to read the clock at only some of them */
  /* The process this thread is switching away from, which the one it arrives at marks as
     left. */
  mori_proc *left;
  /* The stack this thread is leaving for good, released once it has left. */
  mori_stack *zombie;
  void *zombie_sp;
  mori_stack *spare; /* a stack nobody uses, for the next process here that needs one */
  /* Where a switch that never comes back saves its stack pointer: not in a local, which
     AddressSanitizer may keep on a stack of its own that the switch frees. */
  void *discard;
} mori_worker;

/* What to do when the run's clock reaches `at`, for the life `gen` of `owner`, which waits for
   it: time out `task`, or settle `wait`, or make the owner ready when there is neither. */
typedef struct timer {
  struct timer *next;
  int64_t at;
  uint64_t id;
  mori_proc *owner;
  uint32_t gen;
  mv task;
  mori_wait *wait;
} timer;

static struct {
  pthread_mutex_t lock;
  mori_worker **workers;
  uint32_t count, wanted; /* atomic */
  int executing; /* how many threads run a process's own code: atomic */
  mori_proc *main;
  timer *timers; /* soonest first */
  bool stale_timers;
  uint64_t next_timer;
  mori_worker *sleepers; /* threads with nothing to run, waiting for work */
  uint32_t resting; /* threads at home with nothing to run, the timekeeper included: atomic */
  mori_worker *keeper;   /* the thread waiting for the next timer or socket, if one is */
  int64_t keeper_until;
  bool ending; /* the run ends: threads that stop never go on */
  ring pinned; /* processes kept on the main thread, the first thread's own */
  uint64_t order;     /* atomic */
  uint32_t searching; /* threads woken to look for work that have not looked yet: atomic */
  /* A thread stops the others, so none may go on without the lock: atomic. */
  bool halting;
  mori_worker *halter;
  int64_t soonest; /* when the soonest timer is due, or INT64_MAX: atomic */
} sched = {.lock = PTHREAD_MUTEX_INITIALIZER, .soonest = INT64_MAX};

/* The lock passes from the stack a switch leaves to the one it goes to, on the same thread.
   ThreadSanitizer keeps a mutex's owner per fiber, so it is told that the one lets go of the
   lock and the other takes it. */
#ifdef MORI_TSAN
static void hand_off(void) {
  __tsan_mutex_pre_unlock(&sched.lock, 0);
  __tsan_mutex_post_unlock(&sched.lock, 0);
}
static void take_over(void) {
  __tsan_mutex_pre_lock(&sched.lock, 0);
  __tsan_mutex_post_lock(&sched.lock, 0, 0);
}
#else
static void hand_off(void) {}
static void take_over(void) {}
#endif

/* How many threads to run: MORI_THREADS, or one for each core. */
static uint32_t threads_wanted(void) {
  const char *text = getenv("MORI_THREADS");
  if (text != NULL) {
    char *end;
    long n = strtol(text, &end, 10);
    if (*text != '\0' && *end == '\0' && n >= 1 && n <= 1024) return (uint32_t)n;
  }
  long cores = sysconf(_SC_NPROCESSORS_ONLN);
  return cores >= 1 && cores <= 1024 ? (uint32_t)cores : 1;
}

/* {1 The lock} */

bool mori_locked(void) { return mori_here()->worker->holds; }

static void take(mori_worker *w) {
  pthread_mutex_lock(&sched.lock);
  w->holds = true;
}

static void leave_ended(void);

void mori_lock(void) {
  mori_here_t *here = mori_here();
  mori_worker *w = here->worker;
  if (w->holds) mori_broken("the runtime's lock is taken twice");
  /* Not running its own code from here on, so a thread stopping the others need not wait. */
  if (w->executing) {
    w->executing = false;
    __atomic_fetch_sub(&sched.executing, 1, __ATOMIC_ACQ_REL);
  }
  take(w);
  /* A callback's process leaves an ended life once C returns, at its next safe point (D0121). */
  if (here->ended && here->callback == NULL) leave_ended();
}

bool mori_lock_once(void) {
  if (mori_locked()) return false;
  mori_lock();
  return true;
}

void mori_unlock_if(bool took) {
  if (took) mori_unlock();
}

/* The thread that stopped the others lets them go on as it lets go of the lock, unless the
   run ends. */
static void let_go(mori_worker *w) {
  if (sched.halter != w || sched.ending) return;
  sched.halter = NULL;
  __atomic_store_n(&sched.halting, false, __ATOMIC_RELEASE);
}

/* Lets go of the lock, and with `executes`, goes on to run a process's own code. */
static void unlock_to(bool executes) {
  mori_worker *w = mori_here()->worker;
  if (!w->holds) mori_broken("the runtime's lock is let go of but not held");
  /* Counted before the lock goes, so a thread that takes it next and stops the others waits
     for this one. */
  if (executes) {
    w->executing = true;
    __atomic_fetch_add(&sched.executing, 1, __ATOMIC_ACQ_REL);
  }
  let_go(w);
  w->holds = false;
  pthread_mutex_unlock(&sched.lock);
}

void mori_unlock(void) { unlock_to(mori_here()->proc != NULL); }

/* Waits on `w`'s condition, letting go of the lock meanwhile. */
static void sleep_on(mori_worker *w) {
  let_go(w);
  w->holds = false;
  pthread_cond_wait(&w->wake, &sched.lock);
  w->holds = true;
}

/* The others stop where they would next take the lock, and a path that needs none takes it
   from here on, so it stops there too. */
void mori_halt_others(bool ending) {
  if (ending) sched.ending = true;
  sched.halter = mori_here()->worker;
  __atomic_store_n(&sched.halting, true, __ATOMIC_SEQ_CST);
  while (__atomic_load_n(&sched.executing, __ATOMIC_ACQUIRE) > 0) {
    struct timespec pause = {.tv_sec = 0, .tv_nsec = 20000};
    nanosleep(&pause, NULL);
  }
}

void mori_spin_wait(mori_spin *l) {
  for (uint32_t spins = 0;; spins++) {
    if (spins >= 1000) {
      sched_yield();
      spins = 0;
    } else mori_relax();
    if (!__atomic_load_n(&l->held, __ATOMIC_RELAXED) &&
        !__atomic_exchange_n(&l->held, 1, __ATOMIC_ACQUIRE))
      return;
  }
}

void mori_crash_begin(void) {
  if (!mori_locked()) mori_lock();
  mori_proc *p = mori_here()->proc;
  if (p == NULL || p->kind == P_MAIN) mori_halt_others(true);
}

/* {1 Stacks} */

/* How many stacks nobody uses are kept for the next process, rather than unmapped. Each stack
   is two of the system's mappings, of which Linux allows 65530 by default, and 1 GiB of address
   space. */
#define POOL_MAX 64
/* Those, past the one each thread keeps, under a lock of their own. */
static struct {
  mori_spin lock;
  mori_stack *pool;
  uint32_t pooled;
} stacks;

static size_t page_size(void) { return (size_t)sysconf(_SC_PAGESIZE); }

#define STACK_RECORD ((sizeof(mori_stack) + 63) & ~(size_t)63)

/* Where frames end: the top of the stack. */
static char *stack_high(const mori_stack *s) { return (char *)s; }
#ifdef MORI_ASAN
static char *stack_low(const mori_stack *s) { return s->base + page_size(); }
#endif

static mori_stack *stack_of(mori_here_t *here) {
  return (mori_stack *)(void *)((char *)here - STACK_RECORD);
}

/* A region of MORI_REGION bytes aligned to its size: mapped twice as large, then trimmed. */
static mori_stack *map_stack(void) {
  size_t size = MORI_REGION, page = page_size();
  int flags = MAP_PRIVATE | MAP_ANONYMOUS | MAP_NORESERVE;
#ifdef MAP_STACK
  flags |= MAP_STACK;
#endif
  char *map = mmap(NULL, 2 * size, PROT_NONE, flags, -1, 0);
  if (map == MAP_FAILED) return NULL;
  char *base = (char *)(((uintptr_t)map + size - 1) & ~(uintptr_t)(size - 1));
  if (base > map) munmap(map, (size_t)(base - map));
  if (map + 2 * size > base + size) munmap(base + size, (size_t)(map + 2 * size - (base + size)));
  if (mprotect(base + page, size - page, PROT_READ | PROT_WRITE) != 0) {
    munmap(base, size);
    return NULL;
  }
  mori_here_t *here = (mori_here_t *)(void *)(base + size - MORI_HERE_SIZE);
  mori_stack *s = stack_of(here);
  s->base = base;
  s->here = here;
  return s;
}

/* Frames the stack still holds, from `used` up, keep their marks, which its next user would
   inherit. */
static void unmark(mori_stack *s, void *used) {
#ifdef MORI_ASAN
  if (used != NULL) __asan_unpoison_memory_region(used, (size_t)(stack_high(s) - (char *)used));
#else
  (void)s;
  (void)used;
#endif
}

static void forget_fiber(mori_stack *s) {
#ifdef MORI_TSAN
  if (s->fiber != NULL) __tsan_destroy_fiber(s->fiber);
#endif
  s->fiber = NULL;
}

static mori_worker *worker(void) { return mori_here()->worker; }

static void release_stack(mori_stack *s, void *used) {
  mori_worker *w = worker();
  unmark(s, used);
  forget_fiber(s);
  if (w->spare == NULL) {
    w->spare = s;
    return;
  }
  mori_spin_lock(&stacks.lock);
  bool kept = stacks.pooled < POOL_MAX;
  if (kept) {
    s->next = stacks.pool;
    stacks.pool = s;
    stacks.pooled++;
  }
  mori_spin_unlock(&stacks.lock);
  if (!kept) munmap(s->base, MORI_REGION);
}

/* A stack for a process: one nobody uses, or a new one. */
static mori_stack *any_stack(const mori_proc *p) {
  mori_worker *w = worker();
  mori_stack *s = w->spare;
  w->spare = NULL;
  if (s != NULL) return s;
  mori_spin_lock(&stacks.lock);
  s = stacks.pool;
  if (s != NULL) {
    stacks.pool = s->next;
    stacks.pooled--;
  }
  mori_spin_unlock(&stacks.lock);
  if (s == NULL) s = map_stack();
  if (s == NULL) {
    mv name = mori_p_ref_show(MORI_VALUE(&p->ref));
    mori_crash(NULL, "out of memory: no stack for %s", mori_text(name));
  }
  return s;
}

/* Starts `s` afresh: its first switch returns into `entry`. */
static void fresh_frame(mori_stack *s, void (*entry)(void), void **sp) {
  void **frame = (void **)(void *)stack_high(s) - FRAME_WORDS;
  memset(frame, 0, FRAME_WORDS * sizeof *frame);
  frame[FRAME_RETURN] = (void *)(uintptr_t)entry;
  *sp = frame;
  forget_fiber(s);
#ifdef MORI_TSAN
  s->fiber = __tsan_create_fiber(0);
#endif
}

static void stack_entry(void);

/* Makes `p` the process of its stack, which holds none of its frames yet. The runtime's call of
   an actor's code has no site, as the interpreter's does not. */
static void settle(mori_proc *p) {
  mori_here_t *here = p->own->stack->here;
  here->proc = p;
  here->ended = false;
  here->callback = NULL;
  here->owner = p->place;
  if (p->kind == P_MAIN) here->trace.depth = 0;
  else {
    here->trace.sites[0] = NULL;
    here->trace.depth = 1;
  }
}

/* Gives `p` a fresh stack whose first switch starts stack_entry. */
static void give_stack(mori_proc *p) {
  if (p->own->stack == NULL) p->own->stack = any_stack(p);
  fresh_frame(p->own->stack, stack_entry, &p->own->sp);
  settle(p);
}

/* {1 Choosing what runs} */

/* The ring operations; the caller holds `r`'s lock. */
static void ring_push(ring *r, mori_proc *p, uint32_t gen, bool spare) {
  if (p->queued) mori_broken("%s is made ready twice", p->name);
  p->queued = true;
  if (r->len == r->room) {
    uint32_t room = r->room ? 2 * r->room : 64;
    ready_task *tasks = malloc(room * sizeof *tasks);
    if (tasks == NULL) mori_crash(NULL, "out of memory");
    for (uint32_t i = 0; i < r->len; i++) tasks[i] = r->tasks[(r->first + i) % r->room];
    free(r->tasks);
    r->tasks = tasks;
    r->room = room;
    r->first = 0;
  }
  uint64_t order = r->ordered ? __atomic_fetch_add(&sched.order, 1, __ATOMIC_RELAXED) : 0;
  r->tasks[(r->first + r->len) % r->room] = (ready_task){p, gen, order, spare};
  __atomic_store_n(&r->queued, ++r->len, __ATOMIC_RELAXED);
}

static uint32_t gen_of(const mori_proc *p) { return __atomic_load_n(&p->gen, __ATOMIC_RELAXED); }

/* Drops the entries at the front of `r` whose life has ended since they became ready. Such an entry
   keeps its process's record, since the life's end left it to (close_life). */
static void ring_settle(ring *r) {
  while (r->len > 0 && r->tasks[r->first].gen != gen_of(r->tasks[r->first].p)) {
    mori_proc *p = r->tasks[r->first].p;
    r->first = (r->first + 1) % r->room;
    __atomic_store_n(&r->queued, --r->len, __ATOMIC_RELAXED);
    mori_proc_let_go(p);
  }
}

/* The oldest of `r`'s processes whose life has not ended since it became ready, or NULL. */
static mori_proc *ring_pop(ring *r) {
  ring_settle(r);
  if (r->len == 0) return NULL;
  mori_proc *p = r->tasks[r->first].p;
  r->first = (r->first + 1) % r->room;
  __atomic_store_n(&r->queued, --r->len, __ATOMIC_RELAXED);
  return p;
}

/* When the oldest of `r`'s entries became ready, or never when there is none. */
static uint64_t ring_age(ring *r) {
  ring_settle(r);
  return r->len > 0 ? r->tasks[r->first].order : UINT64_MAX;
}

static uint32_t queued(const ring *r) { return __atomic_load_n(&r->queued, __ATOMIC_RELAXED); }

static uint32_t thread_count(void) { return __atomic_load_n(&sched.count, __ATOMIC_ACQUIRE); }

static bool on_main_thread(const mori_worker *w) { return w->index == 0; }

/* Whether `w` has processes of its own waiting: its queue's, and the kept ones for the first
   thread. */
static bool has_waiting(const mori_worker *w) {
  return queued(&w->ready) > 0 || (on_main_thread(w) && queued(&sched.pinned) > 0);
}

/* The next of `w`'s own processes: the one that became ready first, of its queue's and, on the
   first thread, the kept ones'. */
static mori_proc *pop_ready(mori_worker *w) {
  mori_proc *p;
  if (on_main_thread(w) && queued(&sched.pinned) > 0) {
    mori_spin_lock(&sched.pinned.lock);
    mori_spin_lock(&w->ready.lock);
    ring *from = ring_age(&sched.pinned) < ring_age(&w->ready) ? &sched.pinned : &w->ready;
    p = ring_pop(from);
    mori_spin_unlock(&w->ready.lock);
    mori_spin_unlock(&sched.pinned.lock);
    return p;
  }
  if (queued(&w->ready) == 0) return NULL;
  mori_spin_lock(&w->ready.lock);
  p = ring_pop(&w->ready);
  mori_spin_unlock(&w->ready.lock);
  return p;
}

/* Notes that `w` was woken and will look for work. */
static void signal_worker(mori_worker *w) {
  if (w->signalled) return;
  w->signalled = true;
  __atomic_fetch_add(&sched.searching, 1, __ATOMIC_RELAXED);
}

/* Wakes `s`, which sleeps at home. */
static void wake_sleeper(mori_worker *s) {
  for (mori_worker **at = &sched.sleepers; *at != NULL; at = &(*at)->next_sleeper)
    if (*at == s) {
      *at = s->next_sleeper;
      break;
    }
  s->next_sleeper = NULL;
  signal_worker(s);
  pthread_cond_signal(&s->wake);
}

/* Wakes a thread to take work: one that sleeps, or the timekeeper. */
static void wake_one(void) {
  if (sched.sleepers != NULL) wake_sleeper(sched.sleepers);
  else if (sched.keeper != NULL) {
    signal_worker(sched.keeper);
    mori_poll_wake();
  }
}

/* Whether a resting thread should be woken for work to spare: none woken already has yet to
   look. Read without the lock first, and again with it. */
static bool wake_wanted(void) {
  return __atomic_load_n(&sched.resting, __ATOMIC_RELAXED) > 0 &&
         __atomic_load_n(&sched.searching, __ATOMIC_RELAXED) == 0;
}

static void wake_for_work(void) {
  if (wake_wanted()) wake_one();
}

/* Wakes the first thread, for a kept process: it may sleep, or keep time, or be running. */
static void wake_main_thread(void) {
  mori_worker *first = sched.workers[0];
  if (sched.keeper == first) mori_poll_wake();
  else
    for (mori_worker *s = sched.sleepers; s != NULL; s = s->next_sleeper)
      if (s == first) {
        wake_sleeper(first);
        break;
      }
}

/* Queues `p` in `r`, saying whether that leaves `r` with work to spare. */
static bool push(ring *r, mori_proc *p, uint32_t gen, bool spare) {
  mori_spin_lock(&r->lock);
  ring_push(r, p, gen, spare);
  bool more = r->len >= 2;
  mori_spin_unlock(&r->lock);
  return spare || more;
}

/* Queues `p` for the thread `w`, which calls this holding the lock, or for the first thread
   when no scheduler thread does; a process kept on the main thread goes to the kept queue.
   `spare` says the thread will not run it next. Wakes a thread for it if it is work to
   spare. */
static void enqueue(mori_worker *w, mori_proc *p, uint32_t gen, bool spare) {
  if (gen_of(p) != gen) return; /* what it waited for came after its life had ended */
  if (p->pinned) {
    push(&sched.pinned, p, gen, false);
    if (w == NULL || !on_main_thread(w)) wake_main_thread();
  } else if (push(&(w != NULL ? w : sched.workers[0])->ready, p, gen, spare || w == NULL))
    wake_for_work();
}

void mori_ready(mori_proc *p, uint32_t gen) { enqueue(worker(), p, gen, false); }

/* Waking a thread takes the lock, which only work to spare needs. */
void mori_ready_unlocked(mori_proc *p, uint32_t gen) {
  if (push(&worker()->ready, p, gen, false) && wake_wanted()) {
    mori_lock();
    wake_for_work();
    mori_unlock();
  }
}

/* Whether `o`'s queue, whose lock the caller holds, has work to spare for another thread. */
static bool can_spare(mori_worker *o) {
  ring_settle(&o->ready);
  return o->ready.len >= 2 || (o->ready.len == 1 && o->ready.tasks[o->ready.first].spare);
}

/* The oldest entry of `o`'s queue, if it can spare it. */
static mori_proc *take_from(mori_worker *o) {
  mori_spin_lock(&o->ready.lock);
  mori_proc *p = can_spare(o) ? ring_pop(&o->ready) : NULL;
  mori_spin_unlock(&o->ready.lock);
  return p;
}

/* Work another thread's queue can spare: the oldest entry of the longest queue, as the
   queues' lengths say without their locks, and with `thorough`, of any queue that can spare
   one when that cannot. The kept processes are never taken. */
static mori_proc *steal(mori_worker *w, bool thorough) {
  uint32_t count = thread_count();
  mori_worker *longest = NULL;
  for (uint32_t i = 0; i < count; i++) {
    mori_worker *o = sched.workers[i];
    uint32_t n = queued(&o->ready);
    if (o != w && n > 0 && (longest == NULL || n > queued(&longest->ready))) longest = o;
  }
  if (longest == NULL) return NULL;
  mori_proc *p = take_from(longest);
  for (uint32_t i = 0; p == NULL && thorough && i < count; i++) {
    mori_worker *o = sched.workers[i];
    if (o != w && o != longest && queued(&o->ready) > 0) p = take_from(o);
  }
  return p;
}

/* Whether any thread but `w` has work to spare. */
static bool any_spare(mori_worker *w) {
  uint32_t count = thread_count();
  for (uint32_t i = 0; i < count; i++) {
    mori_worker *o = sched.workers[i];
    if (o == w || queued(&o->ready) == 0) continue;
    mori_spin_lock(&o->ready.lock);
    bool spare = can_spare(o);
    mori_spin_unlock(&o->ready.lock);
    if (spare) return true;
  }
  return false;
}

/* How many times a thread with nothing left to run looks at the queues before it rests: a few
   microseconds of looking, less than it takes to sleep and be woken. */
#define LOOKS 200

/* Work for `w`, which has none and does not hold the lock, if some turns up while it looks. A
   program that spawns many short-lived processes, or sends to many actors, makes work to spare
   a little at a time, and a thread that slept after each would be woken for the next. One
   thread at a time looks, and while it does none is woken (wake_wanted). */
static mori_proc *look_around(mori_worker *w) {
  uint32_t none = 0;
  if (!__atomic_compare_exchange_n(&sched.searching, &none, 1, false, __ATOMIC_RELAXED,
                                   __ATOMIC_RELAXED))
    return NULL;
  mori_proc *p = NULL;
  for (uint32_t i = 0; i < LOOKS && p == NULL && !__atomic_load_n(&sched.halting, __ATOMIC_ACQUIRE);
       i++) {
    mori_relax();
    p = pop_ready(w);
    if (p == NULL) p = steal(w, false);
  }
  __atomic_fetch_sub(&sched.searching, 1, __ATOMIC_RELAXED);
  if (p != NULL && wake_wanted() && any_spare(w)) {
    uint32_t gen = gen_of(p);
    mori_lock();
    wake_for_work();
    /* A thread that stopped this one here may have ended the life it was to run. */
    if (gen_of(p) != gen) {
      mori_proc_let_go(p);
      p = NULL;
    }
    /* It is no process now, but goes on to run `p` without taking the lock. */
    unlock_to(true);
  }
  return p;
}

/* {1 Timers} */

static void free_timer(timer *t) {
  mori_proc *p = t->owner;
  if (t->task != 0) mori_drop(t->task);
  if (--p->timers == 0 && p->timed) {
    p->timed = false;
    mori_proc_let_go(p);
  }
  free(t);
}

/* Says when the soonest timer is due, for paths that look without the lock. */
static void note_soonest(void) {
  __atomic_store_n(&sched.soonest, sched.timers != NULL ? sched.timers->at : INT64_MAX,
                   __ATOMIC_RELAXED);
}

static void fire(timer *t) {
  if (t->task != 0) mori_task_timed_out(t->task);
  else if (t->wait != NULL) mori_wait_settle(t->wait, MORI_TIMED_OUT);
  else mori_ready(t->owner, t->gen);
}

/* Only a change of generation can invalidate a timer. A short job that finishes with no
   timers must not make the next scheduling choice visit every sleeping process. */
void mori_timers_end(mori_proc *p) {
  if (p->timers == 0) return;
  sched.stale_timers = true;
  if (!p->timed) mori_proc_keep(p);
  p->timed = true;
}

static void drop_stale_timers(void) {
  for (timer **t = &sched.timers; *t != NULL;) {
    timer *x = *t;
    if (x->gen != gen_of(x->owner)) {
      *t = x->next;
      free_timer(x);
    } else t = &x->next;
  }
  sched.stale_timers = false;
}

/* Drop obsolete timers before touching their waits, which may have lived on a stack the
   process has given up. Then fire each due timer, soonest first (Proc.expire). */
static void expire(void) {
  if (sched.timers == NULL) return;
  if (sched.stale_timers) drop_stale_timers();
  int64_t now = mori_run_clock();
  while (sched.timers != NULL && sched.timers->at <= now) {
    timer *x = sched.timers;
    sched.timers = x->next;
    fire(x);
    free_timer(x);
  }
  note_soonest();
}

/* A timer for the running process, after those due no later. One sooner than the timekeeper
   waits for wakes it, and with no timekeeper, a sleeping thread becomes one. */
static timer *new_timer(int64_t at) {
  mori_proc *p = mori_here()->proc;
  timer *t = mori_record(sizeof *t);
  t->at = at;
  t->id = ++sched.next_timer;
  t->owner = p;
  t->gen = p->gen;
  timer **place = &sched.timers;
  while (*place != NULL && (*place)->at <= at) place = &(*place)->next;
  t->next = *place;
  *place = t;
  p->timers++;
  note_soonest();
  if (sched.keeper != NULL) {
    if (at < sched.keeper_until) mori_poll_wake();
  } else if (sched.sleepers != NULL) wake_one();
  return t;
}

uint64_t mori_timer_task(int64_t at, mv task) {
  timer *t = new_timer(at);
  t->task = task;
  return t->id;
}

uint64_t mori_timer_wake(int64_t at) { return new_timer(at)->id; }

void mori_timer_cancel(uint64_t id) {
  for (timer **t = &sched.timers; *t != NULL; t = &(*t)->next)
    if ((*t)->id == id) {
      timer *x = *t;
      *t = x->next;
      free_timer(x);
      note_soonest();
      return;
    }
}

void mori_timers_free(void) {
  while (sched.timers != NULL) {
    timer *t = sched.timers;
    sched.timers = t->next;
    free_timer(t);
  }
  note_soonest();
}

/* A socket now waits, or a process sleeps: with no timekeeper, a sleeping thread becomes
   one, and a timekeeper that waits only for a timer now waits in the poller too. */
void mori_sched_poke(void) {
  if (sched.keeper != NULL) mori_poll_wake();
  else if (sched.sleepers != NULL) wake_one();
}

/* {1 Switching} */

/* Wakes, without waiting, the processes whose timers are due or whose sockets are ready, so
   that they take their turns among the others (Sched.drive). A run whose main process a link
   ended ends here, once the lives it took with it have ended. */
static void wake_due(void) {
  if (mori_main_ended()) {
    mori_halt_others(true);
    mori_main_linked();
  }
  expire();
  if (mori_poll_waiting()) mori_poll(0);
}

static mori_proc *next_to_run(mori_worker *w) {
  wake_due();
  mori_proc *p = pop_ready(w);
  return p != NULL ? p : steal(w, true);
}

static void free_zombie(mori_worker *w) {
  if (w->zombie == NULL) return;
  release_stack(w->zombie, w->zombie_sp);
  w->zombie = NULL;
}

/* Waits until the thread that left `next` is done switching away from it, and says whether it
   has a stack. A thread whose own process is switching waits so only while it holds the lock,
   as one at a time does, so the waits cannot go round in a circle. */
static bool prepare(mori_proc *next) {
  while (__atomic_load_n(&next->switching, __ATOMIC_ACQUIRE)) mori_relax();
  return next->own->stack != NULL;
}

/* In the process, or the home, just switched to, on the thread that switched to it. Marks the
   process this thread left as left, or releases the stack it left for good, then takes the lock
   or lets go of it, as `locked` says this one wants. */
static void arrive(bool locked) {
  mori_here_t *here = mori_here();
  mori_worker *w = here->worker;
  if (w->carrying) {
    w->carrying = false;
    take_over();
  }
  mori_proc *left = w->left;
  if (left != NULL) {
    w->left = NULL;
    mori_end_switch(left);
  }
  free_zombie(w);
  if (locked && !w->holds) mori_lock();
  if (w->holds && !locked) mori_unlock();
  here->reductions = MORI_SLICE;
  mori_proc *p = here->proc;
  if (p != NULL && p->own->stack != NULL && p->own->stack->here == here) {
    here->owner = p->place;
    mori_proc_arrived(p);
  } else if (p == NULL) here->owner = MORI_RUNTIME;
}

static void stack_entry(void) {
#ifdef MORI_ASAN
  __sanitizer_finish_switch_fiber(NULL, NULL, NULL);
#endif
  arrive(true);
  mori_proc_run(mori_here()->proc);
}

/* Switches from where this thread runs, saving its place in `save`, or nowhere when nothing
   will come back to it, to `next`, or to the thread's home when that is NULL. A process that
   will come back is marked as switching until the switch is done, and comes back, on
   whichever thread switches to it, holding the lock if it held it here; the home always
   does. */
static void switch_out(void **save, mori_proc *next) {
  mori_here_t *here = mori_here();
  mori_worker *w = here->worker;
  mori_proc *me = here->proc;
  bool locked = me == NULL || w->holds;
  if (next != NULL && !prepare(next)) give_stack(next);
  if (me != NULL && me->own->stack != NULL && me->own->stack->here == here) {
    __atomic_store_n(&me->on, NULL, __ATOMIC_RELAXED);
    if (save != NULL) {
      mori_begin_switch(me);
      w->left = me;
    }
  }
  mori_stack *to_stack;
  void *to;
  if (next != NULL) {
    next->queued = false;
    __atomic_store_n(&next->on, w, __ATOMIC_RELAXED);
    to_stack = next->own->stack;
    to = next->own->sp;
  } else {
    to_stack = w->home;
    to = w->home_sp;
  }
  to_stack->here->worker = w;
  void **into = save != NULL ? save : &w->discard;
  w->carrying = w->holds;
  if (w->carrying) hand_off();
#ifdef MORI_TSAN
  __tsan_switch_to_fiber(to_stack->fiber, 0);
#endif
#ifdef MORI_ASAN
  void *fake = NULL;
  __sanitizer_start_switch_fiber(save != NULL ? &fake : NULL, stack_low(to_stack),
                                 (size_t)(stack_high(to_stack) - stack_low(to_stack)));
  mori_switch(into, to);
  __sanitizer_finish_switch_fiber(fake, NULL, NULL);
#else
  mori_switch(into, to);
#endif
  arrive(locked);
}

/* Leaves this stack for good, for `next` or the thread's home. */
_Noreturn static void abandon_stack(mori_here_t *here, mori_proc *next) {
  mori_worker *w = here->worker;
  w->zombie = stack_of(here);
  w->zombie_sp = __builtin_frame_address(0); /* the deepest frame that ran on it */
  switch_out(NULL, next);
  __builtin_unreachable();
}

_Noreturn void mori_leave_life(void) {
  mori_here_t *here = mori_here();
  mori_proc *me = here->proc;
  if (!here->ended) mori_broken("%s leaves a life that has not ended", me->name);
  /* Its supervisor may have given the process a new life, which runs on another thread and
     changes the process without the lock. So from here on this stack is no process's. */
  here->proc = NULL;
  here->owner = MORI_RUNTIME;
  mori_proc_let_go(me);
  abandon_stack(here, next_to_run(here->worker));
}

bool mori_called_from_c(const mori_proc *p) {
  return p->own->stack != NULL && p->own->stack->here->callback != NULL;
}

/* A process stopped at a safe point whose life another one ended meanwhile. */
static void leave_ended(void) { mori_leave_life(); }

void mori_suspend(void) {
  mori_here_t *here = mori_here();
  if (here->ended) mori_leave_life();
  mori_proc *me = here->proc;
  mori_proc *next = next_to_run(here->worker);
  if (next == me) {
    me->queued = false;
    mori_end_switch(me);
    return;
  }
  switch_out(&me->own->sp, next);
}

/* The running actor has set `switching`, and from here on any thread may run it. Until this
   one has another process, its code runs as the home's does, as no process. Due timers and ready
   sockets wait for a thread that holds the lock. */
void mori_give_way(void) {
  mori_here_t *here = mori_here();
  if (here->ended) mori_leave_life();
  mori_worker *w = here->worker;
  mori_proc *me = here->proc;
  mori_stack *mine = me->own->stack;
  me->own->stack = NULL;
  me->own->sp = NULL;
  __atomic_store_n(&me->on, NULL, __ATOMIC_RELAXED);
  here->proc = NULL;
  here->owner = MORI_RUNTIME;
  mori_end_switch(me);
  mori_proc *next;
  if (w->holds) next = next_to_run(w);
  else {
    next = pop_ready(w);
    if (next == NULL) next = steal(w, false);
    if (next == NULL) next = look_around(w);
  }
  if (next == NULL || prepare(next) || next->kind != P_ACTOR) abandon_stack(here, next);
  next->own->stack = mine;
  next->queued = false;
  __atomic_store_n(&next->on, w, __ATOMIC_RELAXED);
  settle(next);
  here->reductions = MORI_SLICE;
  mori_proc_arrived(next);
}

bool mori_sending(void) {
  return !worker()->holds && !__atomic_load_n(&sched.halting, __ATOMIC_ACQUIRE);
}

/* A due timer waits for at most this many waits without the lock on a thread, a few
   microseconds of them, before one of them reads the clock and takes the lock to fire it. */
#define WAITS_PER_CLOCK 64

static bool can_skip_poll(bool at_slice_end) {
  if (!mori_sending() || mori_main_ended() || mori_poll_waiting()) return false;
  int64_t soonest = __atomic_load_n(&sched.soonest, __ATOMIC_RELAXED);
  if (soonest == INT64_MAX || (!at_slice_end && ++worker()->waits % WAITS_PER_CLOCK != 0))
    return true;
  return mori_run_clock() < soonest;
}

bool mori_waiting(void) { return can_skip_poll(false); }

/* The running process has made its slice of calls and loop steps: it lets the others in its
   thread's queue run, if any are ready, those whose time has come included (Rt.yield_slice).
   It is a safe point, where a thread ending lives waits for it. A callback from C does not
   yield, since C's frames are on the process's stack (D0121). */
void mori_yield(void) {
  mori_here_t *here = mori_here();
  /* Independent workers often have nobody to yield to. Use the same atomic
     hints as mori_waiting, but check the clock for timers on every slice.
     A halt must still see us stop, and an ended callback must leave its life. */
  if (mori_c_in_callback() ||
      (!here->ended && !has_waiting(here->worker) && can_skip_poll(true))) {
    here->reductions = MORI_SLICE;
    return;
  }
  mori_lock();
  here->reductions = MORI_SLICE;
  wake_due();
  mori_worker *w = here->worker;
  if (has_waiting(w)) {
    mori_begin_switch(here->proc);
    enqueue(w, here->proc, here->proc->gen, true);
    mori_suspend();
  }
  mori_unlock();
}

void mori_pause(void) {
  mori_c_no_wait(NULL);
  mori_lock();
  mori_proc *me = mori_here()->proc;
  if (me != NULL) {
    mori_begin_switch(me);
    enqueue(worker(), me, me->gen, true);
    mori_suspend();
  }
  mori_unlock();
  sched_yield();
}

static void start_threads(void);

/* Whether every thread there will be has started. */
static bool threads_started(void) {
  return thread_count() >= __atomic_load_n(&sched.wanted, __ATOMIC_RELAXED);
}

void mori_start_life(mori_proc *p) {
  if (!threads_started()) start_threads();
  mori_ready(p, p->gen);
}

bool mori_spawning(void) { return threads_started() && mori_sending(); }

bool mori_drop_stack(mori_proc *p) {
  mori_stack *s = p->own->stack;
  if (s == NULL) return false;
  p->own->stack = NULL;
  /* A thread running on the stack goes on until it leaves it, and lets go of it then; a life its
     supervisor gives the process meanwhile has a stack of its own. */
  bool runs = __atomic_load_n(&p->on, __ATOMIC_RELAXED) != NULL;
  if (runs) {
    s->here->ended = true;
    __atomic_store_n(&p->on, NULL, __ATOMIC_RELAXED);
  } else release_stack(s, p->own->sp);
  p->own->sp = NULL;
  return runs;
}

/* {1 Waits} */

mori_proc *mori_running(void) { return mori_here()->proc; }

void mori_wait_begin(mori_wait *w) {
  mori_c_no_wait(NULL);
  mori_proc *p = mori_here()->proc;
  w->p = p;
  w->gen = p->gen;
  w->outcome = MORI_WAITING;
}

bool mori_wait_alive(const mori_wait *w) { return gen_of(w->p) == w->gen; }

void mori_wait_settle(mori_wait *w, int outcome) {
  if (w->outcome != MORI_WAITING || w->p->gen != w->gen) return;
  w->outcome = outcome;
  mori_ready(w->p, w->gen);
}

int mori_wait_park(mori_wait *w, int64_t deadline) {
  uint64_t id = 0;
  if (deadline >= 0 && w->outcome == MORI_WAITING) {
    timer *t = new_timer(deadline);
    t->wait = w;
    id = t->id;
  }
  while (w->outcome == MORI_WAITING) mori_suspend();
  if (id != 0) mori_timer_cancel(id);
  return w->outcome;
}

/* {1 Threads that run no process}

   A thread of the blocking pool (rt_pool.c) takes the lock as itself: it has no process's
   record to keep, and never runs Mori code, so a thread stopping the others need not wait
   for it. The process it readies goes to the first thread's queue, for a resting thread to
   take, or to the kept queue. */

bool mori_kept_on_main(void) {
  mori_proc *p = mori_here()->proc;
  return p != NULL && p->pinned;
}

void mori_lock_outside(void) { pthread_mutex_lock(&sched.lock); }

void mori_unlock_outside(void) { pthread_mutex_unlock(&sched.lock); }

void mori_wait_settle_outside(mori_wait *w, int outcome) {
  if (w->outcome != MORI_WAITING || w->p->gen != w->gen) return;
  w->outcome = outcome;
  enqueue(NULL, w->p, w->gen, true);
}

/* {1 Home}

   A thread's scheduler waits here, on a stack of its own, when no process is ready. One thread
   keeps time: it waits in the poller for the next timer or socket. The others sleep until a
   process is made ready. When nothing can happen any more, the main process, which can only
   be asleep on a manual clock then, crashes where it sleeps. */

static bool any_ready(void) {
  for (uint32_t i = 0; i < sched.count; i++)
    if (queued(&sched.workers[i]->ready) > 0) return true;
  return queued(&sched.pinned) > 0;
}

static void count_resting(int by) {
  __atomic_fetch_add(&sched.resting, (uint32_t)by, __ATOMIC_RELAXED);
}

static void rest(mori_worker *w) {
  if (sched.ending)
    for (;;) sleep_on(w);
  /* With nothing left running, what was printed could wait here for long. Then this looks again
     for something to run, since the lock was let go. */
  if (mori_output_unsent() &&
      __atomic_load_n(&sched.resting, __ATOMIC_RELAXED) + 1 == sched.count) {
    mori_unlock();
    mori_output_send();
    mori_lock();
    return;
  }
  bool sockets = mori_poll_waiting();
  if (sched.keeper == NULL && (sockets || sched.timers != NULL)) {
    sched.keeper = w;
    count_resting(1);
    int64_t timeout = -1;
    sched.keeper_until = INT64_MAX;
    if (sched.timers != NULL) {
      sched.keeper_until = sched.timers->at;
      timeout = sched.timers->at - mori_run_clock();
      if (timeout < 0) timeout = 0;
    }
    mori_poll(timeout);
    count_resting(-1);
    sched.keeper = NULL;
    return;
  }
  uint32_t resting = __atomic_load_n(&sched.resting, __ATOMIC_RELAXED);
  if (sched.keeper == NULL && !sockets && sched.timers == NULL && resting + 1 == sched.count &&
      !any_ready() && !mori_pool_busy()) {
    if (mori_main_stuck()) {
      mori_ready(sched.main, sched.main->gen);
      return;
    }
    mori_broken("every process waits, and the main process on no clock");
  }
  count_resting(1);
  w->next_sleeper = sched.sleepers;
  sched.sleepers = w;
  sleep_on(w);
  /* A waker takes it off the list; a thread that wakes by itself does so here. */
  for (mori_worker **s = &sched.sleepers; *s != NULL; s = &(*s)->next_sleeper)
    if (*s == w) {
      *s = w->next_sleeper;
      break;
    }
  w->next_sleeper = NULL;
  count_resting(-1);
}

static void home_entry(void) {
#ifdef MORI_ASAN
  __sanitizer_finish_switch_fiber(NULL, NULL, NULL);
#endif
  arrive(true);
  mori_worker *w = mori_here()->worker;
  for (;;) {
    mori_proc *p = next_to_run(w);
    bool woken = w->signalled;
    if (woken) {
      w->signalled = false;
      __atomic_fetch_sub(&sched.searching, 1, __ATOMIC_RELAXED);
    }
    if (p == NULL) {
      rest(w);
      continue;
    }
    if (woken && any_spare(w)) wake_for_work();
    /* Whoever rests next keeps time; with every thread busy, the slices' ends do. */
    if (sched.keeper == NULL && sched.sleepers != NULL &&
        (sched.timers != NULL || mori_poll_waiting()))
      wake_one();
    switch_out(&w->home_sp, p);
  }
}

/* Leaves the stack the thread started on for its home, for good, holding the lock. */
_Noreturn static void go_home(mori_worker *w) {
  mori_here_t *here = w->home->here;
  here->worker = w;
  here->proc = NULL;
  here->owner = MORI_RUNTIME;
  fresh_frame(w->home, home_entry, &w->home_sp);
  w->carrying = true;
  hand_off();
#ifdef MORI_TSAN
  __tsan_switch_to_fiber(w->home->fiber, 0);
#endif
#ifdef MORI_ASAN
  __sanitizer_start_switch_fiber(NULL, stack_low(w->home),
                                 (size_t)(stack_high(w->home) - stack_low(w->home)));
#endif
  mori_switch(&w->discard, w->home_sp);
  __builtin_unreachable();
}

static mori_worker *new_worker(void) {
  mori_worker *w = calloc(1, sizeof *w);
  if (w == NULL) return NULL;
  w->index = sched.count;
  w->home = map_stack();
  if (w->home == NULL) {
    free(w);
    return NULL;
  }
  pthread_cond_init(&w->wake, NULL);
  w->ready.ordered = on_main_thread(w);
  sched.pinned.ordered = true;
  sched.workers[sched.count] = w;
  __atomic_store_n(&sched.count, sched.count + 1, __ATOMIC_RELEASE);
  return w;
}

static void *thread_entry(void *arg) {
  mori_worker *w = arg;
  mori_signal_stack();
  take(w);
  go_home(w);
}

/* The threads beyond this one, once a second process starts. A thread the system will not
   give is done without. */
static void start_threads(void) {
  while (sched.count < sched.wanted) {
    mori_worker *w = new_worker();
    if (w == NULL || pthread_create(&w->thread, NULL, thread_entry, w) != 0) {
      if (w != NULL) __atomic_store_n(&sched.count, sched.count - 1, __ATOMIC_RELEASE);
      __atomic_store_n(&sched.wanted, sched.count, __ATOMIC_RELAXED);
      return;
    }
  }
}

/* Before any stack of the runtime's runs, a crash cannot say where it happened. */
_Noreturn static void no_room(void) {
  fputs("crash: out of memory: no stack for the main process\n", stderr);
  _exit(101);
}

_Noreturn void mori_sched_start(mori_proc *main) {
  sched.wanted = threads_wanted();
  sched.workers = calloc(sched.wanted, sizeof *sched.workers);
  if (sched.workers == NULL) no_room();
  sched.main = main;
  mori_signal_stack();
  mori_worker *w = new_worker();
  if (w == NULL) no_room();
  w->thread = pthread_self();
  take(w);
  main->own->stack = map_stack();
  if (main->own->stack == NULL) no_room();
  give_stack(main);
  enqueue(w, main, main->gen, false);
  go_home(w);
}

bool mori_stack_used(const mori_proc *p, void **from, size_t *size) {
  if (p->own->stack == NULL || p->own->sp == NULL || p->on != NULL) return false;
  *from = p->own->sp;
  *size = (size_t)(stack_high(p->own->stack) - (char *)p->own->sp);
  return true;
}
