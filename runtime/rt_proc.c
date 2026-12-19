/* Processes (D0041, M17): the program's main process and one per actor, as the interpreter's
   Proc, Sched and Life have them, on one thread.

   Each process runs on a stack of its own, so one that waits, for a message, a reply or time,
   keeps its place in whatever it was doing, and no function needs to know it might wait. The
   main process keeps the thread's stack (rt_core.c). An actor's life gets a stack mapped for it,
   with a guard page below, and a few instructions of assembly switch from one process to the
   next. The process that waits picks the next itself: the one that became ready first.

   A process runs until it waits or has made its slice of calls and loop steps, which generated
   code counts in mori_reductions, and then lets the others run. Each life of an actor has a
   number, its generation, and what an earlier life left behind, a wake-up or a timer, is
   dropped when it comes due.

   An actor's state and header are its process's, so one waiting for a message holds nothing on
   its stack. A handler has the state while it runs. When a life ends in the middle of a
   handler, by a crash, its frames are abandoned with what they hold: unwinding them would need
   every C frame to say what it owns. */

#define _GNU_SOURCE
#include "mori.h"
#include "rt_internal.h"

#include <errno.h>
#include <pthread.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <time.h>
#include <unistd.h>

/* {1 Sanitizers}

   AddressSanitizer must be told when the stack changes, or it takes the next stack for a
   wild overflow of the last. A stack it never comes back to is given no place to save its
   state, so it forgets it. LeakSanitizer does not look in mapped memory, so the stacks of the
   processes still waiting when the program ends are given to it as roots. Frames that will
   never run again need not keep what only their later code would use, so once any were
   abandoned the leak check cannot be trusted, and the run ends without it (rt_core.c). */

#ifdef MORI_ASAN
void __sanitizer_start_switch_fiber(void **fake_stack_save, const void *bottom, size_t size);
void __sanitizer_finish_switch_fiber(void *fake_stack_save, const void **bottom_old,
                                     size_t *size_old);
void __asan_unpoison_memory_region(void const volatile *addr, size_t size);
void __lsan_register_root_region(const void *p, size_t size);
#endif

/* Whether a life ended, or the run is ending, with frames on its stack. */
static bool abandoned_frames;

/* {1 Switching stacks}

   mori_switch(save, to) saves the registers a C function must keep, stores the stack pointer
   in *save, and resumes the process whose stack pointer is `to`: it restores that process's
   registers and returns to where it called mori_switch. A new stack starts with a frame that
   returns into proc_entry. */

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

/* {1 Processes} */

/* A message in a mailbox: its handler's name, its arguments as a tuple, or () when it has none,
   and the reply a call waits for. */
typedef struct envelope {
  struct envelope *next;
  const char *message;
  mv args;
  mv reply; /* a Task, or 0 for a cast */
} envelope;

typedef struct mori_proc {
  mori_block ref; /* its Ref, a static block, so the process outlives every Ref to it */
  uint32_t pid;
  uint32_t gen;      /* which life it is in */
  const char *name;  /* its actor's, or "main" */
  mv behavior;       /* its actor's tuple (Lower.behavior), or 0 for the main process */
  mv header;
  mv state;          /* 0 while a handler has it, and once the life ends */
  envelope *mail, *mail_last;
  envelope *handling; /* the message its handler is running for */
  bool alive;
  bool receiving; /* waits for a message, and will run when one comes */
  bool started;   /* its life has begun to run */
  bool idle;      /* between messages, so its stack holds nothing */
  /* Its stack: the mapping, guard page first, and the usable part. The main process's is the
     thread's, which it does not map. */
  char *map;
  size_t map_size;
  char *low, *high;
  void *sp; /* where it stopped, while another process runs */
  /* The calls it is inside, while another process runs (mori_calls). */
  const char **sites;
  uint32_t depth, cap;
} mori_proc;

#define PROC(v) ((mori_proc *)(uintptr_t)(v))

/* A call's reply (V.reply). Its waiters are woken newest first, as the interpreter's are. */
enum { PENDING, REPLIED, FAILED };
typedef struct waiter {
  struct waiter *next;
  mori_proc *p;
  uint32_t gen;
} waiter;
typedef struct {
  mori_block h;
  int32_t answer;
  mv value; /* the result, or the CallError, once answered */
  int64_t deadline;
  mori_proc *callee;
  const char *message;
  waiter *waiters;
} mori_task;

#define TASK(v) ((mori_task *)(uintptr_t)(v))

/* What to do when the run's clock reaches `at`, for the life `gen` of `owner`, which waits for
   it: time out `task`, or wake the owner when there is none. */
typedef struct timer {
  struct timer *next;
  int64_t at;
  uint64_t id;
  mori_proc *owner;
  uint32_t gen;
  mv task;
} timer;

/* A process asleep on a manual clock until it reaches `until`. */
typedef struct sleeper {
  struct sleeper *next;
  mv clock;
  int64_t until;
  mori_proc *p;
  uint32_t gen;
} sleeper;

typedef struct {
  mori_proc *p;
  uint32_t gen;
} ready_task;

/* How many calls and loop steps a process makes before it lets the others run (Proc.slice). */
#define SLICE 2000

/* How long a call waits for its reply (D0087). */
#define CALL_TIMEOUT INT64_C(5000000000)

/* An actor's stack. Only the pages it touches take memory. */
#define ACTOR_STACK ((size_t)256 << 20)

int32_t mori_reductions = SLICE;

/* The run's processes and what they wait for. */
static struct {
  mori_proc **procs; /* by number; the main process is 0 */
  uint32_t count, cap;
  mori_proc *running;
  ready_task *ready; /* a ring, first in first out */
  uint32_t first, len, room;
  timer *timers; /* soonest first */
  uint64_t next_timer;
  sleeper *sleepers, *last_sleeper; /* in the order they slept */
  /* The stack of a life that ended while it ran, freed once another process runs. */
  char *zombie, *zombie_high;
  size_t zombie_size;
  void *zombie_sp;
  bool stuck; /* the main process can never go on */
} run;

/* A broken invariant of the runtime's own, which no program can cause. */
_Noreturn static void broken(const char *fmt, ...) {
  va_list args;
  va_start(args, fmt);
  fflush(stdout);
  fputs("mori: internal error in the runtime: ", stderr);
  vfprintf(stderr, fmt, args);
  fputc('\n', stderr);
  va_end(args);
  abort();
}

/* The runtime's own records are not blocks, so they are not counted. */
static void *record(size_t size) {
  void *p = calloc(1, size);
  if (p == NULL) mori_crash(NULL, "out of memory");
  return p;
}

static mori_proc *new_proc(const char *name) {
  if (run.count == run.cap) {
    run.cap = run.cap ? 2 * run.cap : 16;
    run.procs = realloc(run.procs, run.cap * sizeof *run.procs);
    if (run.procs == NULL) mori_crash(NULL, "out of memory");
  }
  mori_proc *p = record(sizeof *p);
  p->ref.kind = MK_REF;
  p->pid = run.count;
  p->name = name;
  p->header = MORI_UNIT;
  run.procs[run.count++] = p;
  return p;
}

/* {1 The calls each process is inside} */

static void save_calls(mori_proc *p) {
  uint32_t depth = mori_calls.depth;
  if (depth > p->cap) {
    p->cap = depth > 2 * p->cap ? depth : 2 * p->cap;
    p->sites = realloc(p->sites, p->cap * sizeof *p->sites);
    if (p->sites == NULL) mori_crash(NULL, "out of memory");
  }
  if (depth > 0) memcpy(p->sites, mori_calls.sites, depth * sizeof *p->sites);
  p->depth = depth;
}

static void load_calls(mori_proc *p) {
  if (p->depth > 0) memcpy(mori_calls.sites, p->sites, p->depth * sizeof *p->sites);
  mori_calls.depth = p->depth;
}

/* {1 Stacks} */

static void proc_entry(void);

static size_t page_size(void) { return (size_t)sysconf(_SC_PAGESIZE); }

/* A fresh stack for `p`'s new life, whose first switch to it starts proc_entry. The runtime's
   call of the actor's code has no site, as the interpreter's does not. */
static void new_stack(mori_proc *p) {
  size_t page = page_size();
  int flags = MAP_PRIVATE | MAP_ANONYMOUS | MAP_NORESERVE;
#ifdef MAP_STACK
  flags |= MAP_STACK;
#endif
  char *map = mmap(NULL, ACTOR_STACK, PROT_READ | PROT_WRITE, flags, -1, 0);
  if (map == MAP_FAILED) mori_crash(NULL, "out of memory: no stack for %s#%u", p->name, p->pid);
  if (mprotect(map, page, PROT_NONE) != 0) {
    munmap(map, ACTOR_STACK);
    mori_crash(NULL, "out of memory: no stack for %s#%u", p->name, p->pid);
  }
  p->map = map;
  p->map_size = ACTOR_STACK;
  p->low = map + page;
  p->high = map + ACTOR_STACK;
  void **frame = (void **)p->high - FRAME_WORDS;
  memset(frame, 0, FRAME_WORDS * sizeof *frame);
  frame[FRAME_RETURN] = (void *)(uintptr_t)proc_entry;
  p->sp = frame;
  if (p->cap == 0) {
    p->cap = 16;
    p->sites = realloc(p->sites, p->cap * sizeof *p->sites);
    if (p->sites == NULL) mori_crash(NULL, "out of memory");
  }
  p->sites[0] = NULL;
  p->depth = 1;
}

static void unmap(char *map, size_t size, char *used, char *high) {
#ifdef MORI_ASAN
  /* Frames the stack still held keep their marks, which a stack mapped here later would
     inherit. */
  if (used != NULL) __asan_unpoison_memory_region(used, (size_t)(high - used));
#else
  (void)used;
  (void)high;
#endif
  munmap(map, size);
}

/* `p`'s life has ended, and its stack goes: now, or once another process runs if it is the
   one running. */
static void drop_stack(mori_proc *p) {
  if (p->map == NULL) return;
  if (p == run.running) {
    if (run.zombie != NULL) broken("two lives ended while running");
    run.zombie = p->map;
    run.zombie_size = p->map_size;
    run.zombie_high = p->high;
  } else unmap(p->map, p->map_size, p->sp, p->high);
  p->map = NULL;
  p->low = p->high = NULL;
  p->sp = NULL;
}

static void free_zombie(void) {
  if (run.zombie == NULL) return;
  unmap(run.zombie, run.zombie_size, run.zombie_sp, run.zombie_high);
  run.zombie = NULL;
}

/* {1 Choosing what runs} */

static void push_ready(mori_proc *p, uint32_t gen) {
  if (run.len == run.room) {
    uint32_t room = run.room ? 2 * run.room : 64;
    ready_task *ring = malloc(room * sizeof *ring);
    if (ring == NULL) mori_crash(NULL, "out of memory");
    for (uint32_t i = 0; i < run.len; i++) ring[i] = run.ready[(run.first + i) % run.room];
    free(run.ready);
    run.ready = ring;
    run.room = room;
    run.first = 0;
  }
  run.ready[(run.first + run.len) % run.room] = (ready_task){p, gen};
  run.len++;
}

/* Wakes life `gen` of `p`: it runs once those ready before it have. */
static void wake(mori_proc *p, uint32_t gen) { push_ready(p, gen); }

static void answer(mv task, int kind, mv value);
static mv call_error_timeout(void);

static void free_timer(timer *t) {
  if (t->task != 0) mori_drop(t->task);
  free(t);
}

static void fire(timer *t) {
  if (t->task != 0) answer(t->task, FAILED, call_error_timeout());
  else wake(t->owner, t->gen);
}

/* Fires each timer whose time has come, soonest first, after dropping those whose process
   has gone on to another life (Sched.expire). */
static void expire(void) {
  if (run.timers == NULL) return;
  for (timer **t = &run.timers; *t != NULL;) {
    timer *x = *t;
    if (x->gen != x->owner->gen) {
      *t = x->next;
      free_timer(x);
    } else t = &x->next;
  }
  int64_t now = mori_run_clock();
  while (run.timers != NULL && run.timers->at <= now) {
    timer *x = run.timers;
    run.timers = x->next;
    fire(x);
    free_timer(x);
  }
}

/* A timer for the running process, after those due no later. It holds `task`. */
static uint64_t add_timer(int64_t at, mv task) {
  timer *t = record(sizeof *t);
  t->at = at;
  t->id = ++run.next_timer;
  t->owner = run.running;
  t->gen = run.running->gen;
  t->task = task;
  timer **place = &run.timers;
  while (*place != NULL && (*place)->at <= at) place = &(*place)->next;
  t->next = *place;
  *place = t;
  return t->id;
}

/* Cancels timer `id`, if it has not fired. */
static void cancel_timer(uint64_t id) {
  for (timer **t = &run.timers; *t != NULL; t = &(*t)->next)
    if ((*t)->id == id) {
      timer *x = *t;
      *t = x->next;
      free_timer(x);
      return;
    }
}

static void sleep_until(int64_t at) {
  int64_t wait = at - mori_run_clock();
  if (wait <= 0) return;
  struct timespec span = {.tv_sec = wait / 1000000000, .tv_nsec = wait % 1000000000};
  while (nanosleep(&span, &span) != 0 && errno == EINTR) {
  }
}

static bool main_sleeps_on_manual_clock(void) {
  for (sleeper *z = run.sleepers; z != NULL; z = z->next)
    if (z->p->pid == 0) return true;
  return false;
}

/* The process to run next: the one that became ready first, once the timers due have fired.
   When none is ready, the run's clock moves on to the next timer. When no timer is left
   either, nothing can happen any more, and the main process, which can only be asleep on a
   manual clock then, crashes where it sleeps (Sched.drive). */
static mori_proc *next_ready(void) {
  for (;;) {
    expire();
    while (run.len > 0) {
      ready_task t = run.ready[run.first];
      run.first = (run.first + 1) % run.room;
      run.len--;
      if (t.gen == t.p->gen) return t.p;
    }
    if (run.timers != NULL) {
      sleep_until(run.timers->at);
      continue;
    }
    if (main_sleeps_on_manual_clock()) {
      run.stuck = true;
      return run.procs[0];
    }
    broken("every process waits, and the main process on no clock");
  }
}

/* In the process just switched to. */
static void arrived(void) {
  free_zombie();
  load_calls(run.running);
  mori_reductions = SLICE;
}

static void switch_to(mori_proc *next) {
  mori_proc *me = run.running;
  save_calls(me);
  run.running = next;
#ifdef MORI_ASAN
  void *fake = NULL;
  __sanitizer_start_switch_fiber(&fake, next->low, (size_t)(next->high - next->low));
  mori_switch(&me->sp, next->sp);
  __sanitizer_finish_switch_fiber(fake, NULL, NULL);
#else
  mori_switch(&me->sp, next->sp);
#endif
  arrived();
}

/* Lets the others run until something wakes the running process. */
static void suspend(void) {
  mori_proc *next = next_ready();
  if (next != run.running) switch_to(next);
}

/* Leaves the running process's ended life for good. */
_Noreturn static void leave(void) {
  mori_proc *next = next_ready();
  run.running = next;
#ifdef MORI_ASAN
  __sanitizer_start_switch_fiber(NULL, next->low, (size_t)(next->high - next->low));
#endif
  mori_switch(&run.zombie_sp, next->sp);
  __builtin_unreachable();
}

void mori_yield(void) {
  mori_reductions = SLICE;
  if (run.len == 0) return;
  wake(run.running, run.running->gen);
  suspend();
}

/* {1 Values} */

static mv text_value(const char *text) { return mori_string_new(text, strlen(text)); }

/* ExitReason is Crashed(String) | Stopped, and CallError is Timeout | Ended(ExitReason). */
static mv crashed(mv why) { return mori_con1(0, why); }
static mv stopped(void) { return mori_nullary(1); }
static mv call_error_timeout(void) { return mori_nullary(0); }
static mv call_error_ended(mv reason) { return mori_con1(1, reason); }

/* An ExitReason or a CallError as the prelude's Show writes it, added to `b`. */
static void reason_text(mori_buffer *b, mv reason) {
  if (MORI_BLOCK(reason)->tag == 0) {
    mori_buffer_add(b, "crashed: ", 9);
    mori_buffer_text(b, MORI_FIELDS(reason)[0]);
  } else mori_buffer_add(b, "stopped", 7);
}

static void call_error_text(mori_buffer *b, mv error) {
  if (MORI_BLOCK(error)->tag == 0) mori_buffer_add(b, "timed out", 9);
  else reason_text(b, MORI_FIELDS(error)[0]);
}

mv mori_p_ref_show(mv r) {
  char text[96];
  int len = snprintf(text, sizeof text, "%s#%u", PROC(r)->name, PROC(r)->pid);
  return mori_string_new(text, (size_t)len);
}

uint32_t mori_ref_number(mv r) { return PROC(r)->pid; }

/* {1 Replies} */

static mv new_task(mori_proc *callee, const char *message) {
  mori_task *t = mori_alloc(sizeof *t);
  t->h = (mori_block){1, MK_TASK, 0, 0, 0, 0};
  t->answer = PENDING;
  t->value = 0;
  t->deadline = mori_run_clock() + CALL_TIMEOUT;
  t->callee = callee;
  t->message = message;
  t->waiters = NULL;
  return MORI_VALUE(t);
}

void mori_task_release(mori_block *b, void (*drop)(mv)) {
  mori_task *t = (mori_task *)b;
  if (t->value != 0) drop(t->value);
  for (waiter *w = t->waiters, *next; w != NULL; w = next) {
    next = w->next;
    free(w);
  }
}

/* Gives a call its answer, unless it has one already. One that comes once the deadline has
   passed is dropped, and the call times out (Sched.answer, D0087). Consumes `value`. */
static void answer(mv task, int kind, mv value) {
  if (task == 0) {
    mori_drop(value);
    return;
  }
  mori_task *t = TASK(task);
  if (t->answer != PENDING) {
    mori_drop(value);
    return;
  }
  if (mori_run_clock() >= t->deadline) {
    mori_drop(value);
    kind = FAILED;
    value = call_error_timeout();
  }
  t->answer = kind;
  t->value = value;
  waiter *w = t->waiters;
  t->waiters = NULL;
  while (w != NULL) {
    waiter *next = w->next;
    wake(w->p, w->gen);
    free(w);
    w = next;
  }
}

/* Waits until `task` has its answer, or its deadline passes. */
static void await_task(mv task) {
  mori_task *t = TASK(task);
  if (t->answer != PENDING) return;
  mori_proc *me = run.running;
  uint64_t deadline = add_timer(t->deadline, mori_shared(task));
  waiter *w = record(sizeof *w);
  w->p = me;
  w->gen = me->gen;
  w->next = t->waiters;
  t->waiters = w;
  suspend();
  cancel_timer(deadline);
  if (t->answer == PENDING) broken("woken before the reply");
}

/* The call's result, or a crash at `site` saying which call failed and why. Consumes the task. */
static mv result_of(mv task, const char *site) {
  mori_task *t = TASK(task);
  if (t->answer == REPLIED) {
    mv v = mori_shared(t->value);
    mori_drop(task);
    return v;
  }
  mori_buffer b = {0};
  char head[160];
  int len = snprintf(head, sizeof head, "the call to %s#%u's %s failed: ", t->callee->name,
                     t->callee->pid, t->message);
  mori_buffer_add(&b, head, (size_t)len);
  call_error_text(&b, t->value);
  mori_drop(task);
  mori_crash_owned(site, b.data, b.len);
}

/* {1 Mailboxes} */

static void free_envelope(envelope *e) {
  mori_drop(e->args);
  if (e->reply != 0) mori_drop(e->reply);
  free(e);
}

static void deliver(mori_proc *p, envelope *e) {
  e->next = NULL;
  if (p->mail_last != NULL) p->mail_last->next = e;
  else p->mail = e;
  p->mail_last = e;
  if (p->receiving) {
    p->receiving = false;
    wake(p, p->gen);
  }
}

static envelope *receive(mori_proc *p) {
  p->idle = true;
  while (p->mail == NULL) {
    p->receiving = true;
    suspend();
  }
  p->idle = false;
  envelope *e = p->mail;
  p->mail = e->next;
  if (p->mail == NULL) p->mail_last = NULL;
  return e;
}

/* A call waiting in `e` fails because the actor ended with `reason`. */
static void fail_call(mv reason, envelope *e) {
  if (e->reply != 0) answer(e->reply, FAILED, call_error_ended(mori_shared(reason)));
}

/* {1 Lives} */

/* Whether `p`'s stack holds frames of its life: it has started, and is not between messages. */
static bool holds_frames(mori_proc *p) {
  return p->behavior != 0 && p->alive && p->started && !p->idle;
}

/* `p`'s life ends with `reason`: the call it was handling fails, and so do those in its mailbox.
   What the life held goes with it (Life.close). Consumes `reason`. */
static void end_life(mori_proc *p, mv reason) {
  if (holds_frames(p)) abandoned_frames = true;
  p->alive = false;
  p->gen++;
  p->receiving = false;
  if (p->handling != NULL) {
    fail_call(reason, p->handling);
    free_envelope(p->handling);
    p->handling = NULL;
  }
  for (envelope *e = p->mail, *next; e != NULL; e = next) {
    next = e->next;
    fail_call(reason, e);
    free_envelope(e);
  }
  p->mail = p->mail_last = NULL;
  if (p->state != 0) mori_drop(p->state);
  p->state = 0;
  mori_drop(reason);
  drop_stack(p);
}

/* The behavior tuple's fields: the actor's name, whether it takes `down`, its initializer,
   then each handler's message and code (Lower.behavior). */
enum { B_NAME, B_TAKES_DOWN, B_INIT, B_HANDLERS };

static mv handler_of(mori_proc *p, const char *message) {
  mv b = p->behavior;
  for (uint32_t i = B_HANDLERS; i + 1 < MORI_BLOCK(b)->n; i += 2)
    if (strcmp(mori_text(MORI_FIELDS(b)[i]), message) == 0) return MORI_FIELDS(b)[i + 1];
  broken("`%s` has no handler `%s`", p->name, message);
}

/* A pair's two values, taking the pair. */
static void take_pair(mv pair, mv *first, mv *second) {
  *first = MORI_FIELDS(pair)[0];
  *second = MORI_FIELDS(pair)[1];
  if (mori_unique(pair)) mori_token_free(pair);
  else {
    mori_dup(*first);
    mori_dup(*second);
    mori_drop(pair);
  }
}

/* An actor's process: its state, then each message in turn, each to completion (Life.serve). */
_Noreturn static void serve(mori_proc *p) {
  p->state = mori_apply1(MORI_FIELDS(p->behavior)[B_INIT], mori_shared(p->header));
  for (;;) {
    envelope *e = receive(p);
    p->handling = e;
    mv code = handler_of(p, e->message);
    mv state = p->state, args = e->args, result;
    p->state = 0;
    e->args = MORI_UNIT;
    mv pair = mori_apply3(code, state, mori_shared(p->header), args);
    take_pair(pair, &p->state, &result);
    p->handling = NULL;
    answer(e->reply, REPLIED, result);
    free_envelope(e);
  }
}

static void proc_entry(void) {
#ifdef MORI_ASAN
  __sanitizer_finish_switch_fiber(NULL, NULL, NULL);
#endif
  arrived();
  run.running->started = true;
  serve(run.running);
}

/* Starts a life of `p`, which runs once those ready before it have. */
static void start_life(mori_proc *p) {
  p->alive = true;
  p->started = false;
  p->idle = false;
  new_stack(p);
  wake(p, p->gen);
}

/* {1 Crashes} */

bool mori_crash_heading(void) {
  mori_proc *p = run.running;
  if (p == NULL || p->behavior == 0) return false;
  if (p->handling != NULL)
    fprintf(stderr, "crash in %s#%u handling %s: ", p->name, p->pid, p->handling->message);
  else fprintf(stderr, "crash in %s#%u starting: ", p->name, p->pid);
  return true;
}

void mori_crashed(char *text, size_t len) {
  mori_proc *p = run.running;
  if (p == NULL || p->behavior == 0) return;
  mv why = mori_string_new(text, len);
  free(text);
  end_life(p, crashed(why));
  leave();
}

/* {1 Spawning and sending} */

mv mori_p_spawn(mv behavior, mv header) {
  mori_proc *p = new_proc(mori_text(MORI_FIELDS(behavior)[B_NAME]));
  p->behavior = mori_shared(behavior);
  p->header = header;
  start_life(p);
  return MORI_VALUE(&p->ref);
}

static envelope *envelope_of(mv message, mv args, mv reply) {
  envelope *e = record(sizeof *e);
  e->message = mori_text(message);
  e->args = args;
  e->reply = reply;
  return e;
}

/* A cast to an actor that has ended is dropped (D0081). */
mv mori_p_cast(mv target, mv message, mv args) {
  mori_proc *p = PROC(target);
  if (p->alive) deliver(p, envelope_of(message, args, 0));
  else mori_drop(args);
  return MORI_UNIT;
}

/* A call's task. One to an actor that has ended fails at once with Ended(Stopped). */
static mv send_call(mv target, mv message, mv args) {
  mori_proc *p = PROC(target);
  mv task = new_task(p, mori_text(message));
  if (p->alive) deliver(p, envelope_of(message, args, mori_shared(task)));
  else {
    mori_drop(args);
    TASK(task)->answer = FAILED;
    TASK(task)->value = call_error_ended(stopped());
  }
  return task;
}

mv mori_p_call(mv target, mv message, mv args, const char *site) {
  mv task = send_call(target, message, args);
  await_task(task);
  return result_of(task, site);
}

mv mori_p_try_call(mv target, mv message, mv args) {
  mv task = send_call(target, message, args);
  await_task(task);
  mori_task *t = TASK(task);
  mv v = t->answer == REPLIED ? mori_ok(mori_shared(t->value)) : mori_err(mori_shared(t->value));
  mori_drop(task);
  return v;
}

mv mori_p_async(mv target, mv message, mv args) { return send_call(target, message, args); }

mv mori_p_task_await(mv task, const char *site) {
  await_task(task);
  return result_of(mori_shared(task), site);
}

/* In the tasks' order, whatever order their replies came in. */
mv mori_p_task_await_all(mv tasks, const char *site) {
  uint32_t n = MORI_BLOCK(tasks)->n;
  mv results = mori_list_new(n);
  for (uint32_t i = 0; i < n; i++) {
    mv task = MORI_FIELDS(tasks)[i];
    await_task(task);
    MORI_FIELDS(results)[i] = result_of(mori_shared(task), site);
  }
  return results;
}

/* {1 Time} */

/* Waits `ns` nanoseconds on the run's clock, while the others run. */
void mori_sleep(int64_t ns) {
  if (ns <= 0) return;
  add_timer(mori_run_clock() + ns, 0);
  suspend();
}

static int64_t add_checked(int64_t a, int64_t b, const char *site) {
  int64_t r;
  if (__builtin_add_overflow(a, b, &r)) mori_crash(site, "integer overflow");
  return r;
}

/* Waits until the manual clock reaches `ns` past where it is now, which only another process
   can make it do. */
void mori_manual_sleep(mv clock, int64_t ns, const char *site) {
  mori_manual *m = (mori_manual *)(uintptr_t)clock;
  int64_t until = add_checked(m->now, ns > 0 ? ns : 0, site);
  if (m->now >= until) return;
  sleeper *z = record(sizeof *z);
  z->clock = mori_shared(clock);
  z->until = until;
  z->p = run.running;
  z->gen = run.running->gen;
  if (run.last_sleeper != NULL) run.last_sleeper->next = z;
  else run.sleepers = z;
  run.last_sleeper = z;
  suspend();
  if (run.stuck && run.running->pid == 0)
    mori_crash(site, "this sleep never ends: it waits for a manual clock to move, and every "
                     "process that could move it is waiting too");
}

/* A manual clock starts at its zero, and moves only when `advance` moves it. */
mv mori_p_manual_clock_init(void) {
  mori_manual *m = mori_alloc(sizeof *m);
  m->h = (mori_block){1, MK_HANDLE, 0, MH_MANUAL, 0, 0};
  m->now = 0;
  return MORI_VALUE(m);
}

mv mori_p_manual_clock_now(mv clock) { return mori_instant(((mori_manual *)(uintptr_t)clock)->now); }

mv mori_p_manual_clock_clock(mv clock) { return mori_shared(clock); }

/* Moves the clock on, and wakes the processes asleep on it until a time it has now reached, in
   the order they slept (Sched.advanced). */
mv mori_p_manual_clock_advance(mv clock, mv step, const char *site) {
  mori_manual *m = (mori_manual *)(uintptr_t)clock;
  int64_t ns = mori_nanoseconds(step);
  if (ns < 0) {
    mv shown = mori_duration_show(ns);
    mori_crash(site, "a manual clock cannot go back, so it cannot advance by %s", mori_text(shown));
  }
  m->now = add_checked(m->now, ns, site);
  sleeper **z = &run.sleepers;
  run.last_sleeper = NULL;
  while (*z != NULL) {
    sleeper *x = *z;
    if (x->clock == clock && x->until <= m->now) {
      *z = x->next;
      wake(x->p, x->gen);
      mori_drop(x->clock);
      free(x);
    } else {
      run.last_sleeper = x;
      z = &x->next;
    }
  }
  return mori_instant(m->now);
}

/* {1 Starting and finishing} */

/* The main process runs on the thread's stack, from `low` to `high`. */
void mori_procs_start(char *low, char *high) {
  mori_proc *main = new_proc("main");
  main->alive = true;
  main->low = low;
  main->high = high;
  run.running = main;
}

/* What the processes hold when the main process returns, which ends the run. Each process's
   own values go, but not those on the stack of one in the middle of a handler. Says whether
   any life's frames were abandoned, there or before. */
bool mori_procs_finish(void) {
  for (uint32_t i = 0; i < run.count; i++) {
    mori_proc *p = run.procs[i];
    if (holds_frames(p)) abandoned_frames = true;
#ifdef MORI_ASAN
    if (p->map != NULL && p != run.running)
      __lsan_register_root_region(p->sp, (size_t)(p->high - (char *)p->sp));
#endif
#ifdef MORI_CHECK_LEAKS
    for (envelope *e = p->mail, *next; e != NULL; e = next) {
      next = e->next;
      free_envelope(e);
    }
    if (p->handling != NULL) free_envelope(p->handling);
    if (p->state != 0) mori_drop(p->state);
    mori_drop(p->header);
    if (p->behavior != 0) mori_drop(p->behavior);
    p->mail = p->handling = NULL;
    p->state = 0;
    p->header = MORI_UNIT;
    p->behavior = 0;
#endif
  }
#ifdef MORI_CHECK_LEAKS
  while (run.timers != NULL) {
    timer *t = run.timers;
    run.timers = t->next;
    free_timer(t);
  }
  while (run.sleepers != NULL) {
    sleeper *z = run.sleepers;
    run.sleepers = z->next;
    mori_drop(z->clock);
    free(z);
  }
#endif
  return abandoned_frames;
}

/* Whether `at` is in the guard page of the running process's stack. */
bool mori_proc_guard(const char *at) {
  mori_proc *p = run.running;
  return p != NULL && p->map != NULL && at >= p->map && at < p->low;
}
