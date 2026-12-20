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

/* The main process, an actor, or a job of the runtime's own (rt_internal.h). */
enum { P_MAIN, P_ACTOR, P_JOB };

typedef struct mori_proc {
  mori_block ref; /* its Ref, a static block, so the process outlives every Ref to it */
  uint32_t pid;
  uint32_t gen;      /* which life it is in */
  int kind;
  const char *name;  /* its actor's, its job's, or "main" */
  mv behavior;       /* an actor's tuple (Lower.behavior), or 0 */
  const mori_job *job; /* a job's, with what it is given */
  void *job_data;
  struct mori_socket *sockets; /* those its life holds (rt_poll.c) */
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
  /* Its life's ties (D0047): the links it has made or been given, newest first; the
     supervisor that restarts it, in that one's life; its own children, if it supervises; and
     the monitors on it, by number, oldest first. */
  struct tie *links;
  struct mori_proc *sup;
  uint32_t sup_gen;
  struct supervision *supervision;
  uint32_t *watched_by;
  uint32_t watchers, watch_room;
  mv reason;        /* how its last life ended, once one has */
  char *cause;      /* when a link ended its life: why, as its crash says */
  const char *cause_site; /* and where the link was made */
  bool made;        /* a supervisor's state is made by the process that starts it (D0084) */
  bool abandoned;   /* a life of it ended, or the run did, with frames on its stack */
  const char *start_site; /* where Supervisor.start was called, for a supervisor */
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
  uint32_t owner; /* the caller, in whose heap the value is */
  mv value; /* the result, or the CallError, once answered */
  int64_t deadline;
  mori_proc *callee;
  const char *message;
  waiter *waiters;
} mori_task;

#define TASK(v) ((mori_task *)(uintptr_t)(v))

/* What to do when the run's clock reaches `at`, for the life `gen` of `owner`, which waits for
   it: time out `task`, or settle `wait`, or wake the owner when there is neither. */
typedef struct timer {
  struct timer *next;
  int64_t at;
  uint64_t id;
  mori_proc *owner;
  uint32_t gen;
  mv task;
  mori_wait *wait;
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
  bool main_ended; /* a link ended the main process's life, and so the run */
  struct monitor *monitors; /* by number, from 1 */
  uint32_t next_monitor, monitor_room;
  struct exit_note *exits, *last_exit; /* children's ends their supervisors have yet to act on */
  bool restarting;
  mv supervisor_behavior; /* what Supervisor.start makes, once one is made */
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
  p->kind = P_ACTOR;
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
  /* A process whose life ended while it ran goes on running on that life's stack until it
     waits, and a life its supervisor gave it meanwhile has a stack of its own. */
  if (p == run.running && run.zombie == NULL) {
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
  else if (t->wait != NULL) mori_wait_settle(t->wait, MORI_TIMED_OUT);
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

/* A timer for the running process, after those due no later. */
static timer *new_timer(int64_t at) {
  timer *t = record(sizeof *t);
  t->at = at;
  t->id = ++run.next_timer;
  t->owner = run.running;
  t->gen = run.running->gen;
  timer **place = &run.timers;
  while (*place != NULL && (*place)->at <= at) place = &(*place)->next;
  t->next = *place;
  *place = t;
  return t;
}

/* A timer that holds `task`, or wakes the running process when `task` is 0. */
static uint64_t add_timer(int64_t at, mv task) {
  timer *t = new_timer(at);
  t->task = task;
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
_Noreturn static void main_linked(void);

static mori_proc *next_ready(void) {
  if (run.main_ended) main_linked();
  for (;;) {
    expire();
    /* A process whose socket is ready takes its turn among the others (Sched.drive). */
    if (mori_poll_waiting()) mori_poll(0);
    while (run.len > 0) {
      ready_task t = run.ready[run.first];
      run.first = (run.first + 1) % run.room;
      run.len--;
      if (t.gen == t.p->gen) return t.p;
    }
    if (mori_poll_waiting()) {
      int64_t wait = -1;
      if (run.timers != NULL) {
        wait = run.timers->at - mori_run_clock();
        if (wait < 0) wait = 0;
      }
      mori_poll(wait);
      continue;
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
  mori_owner = run.running->pid;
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

/* The running process has made its slice of calls and loop steps: it lets the others run, if
   any are ready, those whose time has come included (Rt.yield_slice). */
void mori_yield(void) {
  mori_reductions = SLICE;
  expire();
  if (mori_poll_waiting()) mori_poll(0);
  if (run.len == 0) return;
  wake(run.running, run.running->gen);
  suspend();
}

/* {1 Waits} */

mori_proc *mori_running(void) { return run.running; }
uint32_t mori_proc_pid(const mori_proc *p) { return p->pid; }
mori_socket **mori_proc_sockets(mori_proc *p) { return &p->sockets; }

void mori_wait_begin(mori_wait *w) {
  w->p = run.running;
  w->gen = run.running->gen;
  w->outcome = MORI_WAITING;
}

void mori_wait_settle(mori_wait *w, int outcome) {
  if (w->outcome != MORI_WAITING || w->p->gen != w->gen) return;
  w->outcome = outcome;
  wake(w->p, w->gen);
}

int mori_wait_park(mori_wait *w, int64_t deadline) {
  uint64_t id = 0;
  if (deadline >= 0 && w->outcome == MORI_WAITING) {
    timer *t = new_timer(deadline);
    t->wait = w;
    id = t->id;
  }
  while (w->outcome == MORI_WAITING) suspend();
  if (id != 0) cancel_timer(id);
  return w->outcome;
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
  t->owner = run.running->pid;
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
  t->value = mori_move(value, t->owner);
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

/* The answer, for the running process: a Task may have been sent on from the caller. */
static mv answer_of(mori_task *t) {
  uint32_t me = run.running->pid;
  return t->owner == me ? mori_shared(t->value) : mori_copy(t->value, me);
}

/* The call's result, or a crash at `site` saying which call failed and why. Consumes the task. */
static mv result_of(mv task, const char *site) {
  mori_task *t = TASK(task);
  if (t->answer == REPLIED) {
    mv v = answer_of(t);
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

static void free_envelopes(envelope *e) {
  while (e != NULL) {
    envelope *next = e->next;
    free_envelope(e);
    e = next;
  }
}

/* Counts as `p` until the caller puts back the owner it returns: the runtime frees what a
   process held in that process's heap, whichever process it runs in. */
static uint32_t in_heap_of(mori_proc *p) {
  uint32_t was = mori_owner;
  mori_owner = p->pid;
  return was;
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

/* {1 Lives}

   A life ends when a handler crashes, when a link ends it, or when its supervisor restarts it
   beside a crashed sibling. When it ends, the call it was handling fails, its links end their
   other ends with the same reason, a supervisor's children end with it, and its monitors send
   `down`. An actor that has ended for good fails the calls left in its mailbox too; a
   supervised one keeps them for the life its supervisor starts at once. A supervisor's work
   happens in the process whose crash set it off, and restarts that one crash causes in turn
   wait until those before them are done (Life). */

typedef struct tie {
  struct tie *next;
  mori_proc *other;
  uint32_t gen;     /* the other end's life */
  const char *site; /* where `link` was called, or NULL for a supervisor's */
} tie;

/* std/supervisor's Strategy, by its constructors' tags. */
enum { ONE_FOR_ONE, ONE_FOR_ALL, REST_FOR_ONE };

typedef struct supervision {
  int strategy;
  mori_proc **children; /* in the order Supervisor.start listed them, each once */
  uint32_t count;
  uint32_t restarts; /* how many its life has made */
  int64_t *recent;   /* when it made the latest ones, on the run's clock, oldest first */
  uint32_t nrecent, room;
} supervision;

/* The end of `child`'s life `gen`, which the life `sup_gen` of its supervisor has yet to act
   on. */
typedef struct exit_note {
  struct exit_note *next;
  mori_proc *sup;
  uint32_t sup_gen;
  mori_proc *child;
  uint32_t gen;
  mv reason;
} exit_note;

/* A monitor: the life that asked for `down`, and the process it watches, or NULL once that
   has ended or the monitor is cancelled. */
typedef struct monitor {
  mori_proc *watcher;
  uint32_t watcher_gen;
  mori_proc *watched;
  bool active;
} monitor;

#define MONITOR(v) ((mori_monitor *)(uintptr_t)(v))

/* The message the runtime sends when a monitored actor ends (D0047). */
static const char DOWN[] = "down(_:reason:)";

/* A supervisor restarts at most 3 times within 5 seconds of the run's clock (D0047). */
#define WINDOW INT64_C(5000000000)
static const char TOO_MANY[] = "more than 3 restarts within 5s";

/* Whether `p`'s stack holds frames of its life: it has started, and is not between messages. */
static bool holds_frames(mori_proc *p) {
  return p->kind != P_MAIN && p->alive && p->started && !p->idle;
}

/* Whether link `l` still reaches the life it was made with. */
static bool live_link(const tie *l) { return l->other->gen == l->gen && l->other->alive; }

static bool supervised(const mori_proc *c) {
  return c->sup != NULL && c->sup->gen == c->sup_gen && c->sup->alive;
}

static void free_supervision(supervision *sv) {
  if (sv == NULL) return;
  free(sv->children);
  free(sv->recent);
  free(sv);
}

static void add_link(mori_proc *p, mori_proc *other, const char *site) {
  tie *l = record(sizeof *l);
  l->other = other;
  l->gen = other->gen;
  l->site = site;
  l->next = p->links;
  p->links = l;
}

static void free_links(tie *l) {
  while (l != NULL) {
    tie *next = l->next;
    free(l);
    l = next;
  }
}

static mv monitor_value(uint32_t number, uint32_t watcher) {
  mori_monitor *m = mori_alloc(sizeof *m);
  m->h = (mori_block){1, MK_MONITOR, 0, 0, 0, 0};
  m->number = number;
  m->watcher = watcher;
  return MORI_VALUE(m);
}

/* Fires monitor `id` with `reason`, unless it was cancelled or its watcher's life is over. */
static void down(mv reason, uint32_t id) {
  monitor *m = &run.monitors[id];
  if (!m->active) return;
  m->active = false;
  m->watched = NULL;
  if (m->watcher->gen == m->watcher_gen && m->watcher->alive) {
    envelope *e = record(sizeof *e);
    e->message = DOWN;
    e->args = mori_move(mori_tuple2(monitor_value(id, m->watcher->pid), mori_shared(reason)),
                        m->watcher->pid);
    e->reply = 0;
    deliver(m->watcher, e);
  }
}

/* Why a link ends the other end's life, as the crash it causes says: malloc'd text. */
static char *linked_text(mori_proc *from, mv reason) {
  mori_buffer b = {0};
  char head[128];
  int len = snprintf(head, sizeof head, "linked to %s#%u, which ", from->name, from->pid);
  mori_buffer_add(&b, head, (size_t)len);
  reason_text(&b, reason);
  mori_buffer_add(&b, "", 1);
  return b.data;
}

static void end_life(mori_proc *p, mv reason);
static void child_ended(mori_proc *sup, mori_proc *child, mv reason);

/* A link to `from`, made at `site`, ends `q`'s life with `from`'s reason. */
static void linked_end(mori_proc *q, mori_proc *from, const char *site, mv reason) {
  char *why = linked_text(from, reason);
  if (MORI_BLOCK(reason)->tag == 0 && q->behavior != 0) {
    fflush(stdout);
    fprintf(stderr, "crash in %s#%u: %s", q->name, q->pid, why);
    if (site != NULL) fprintf(stderr, "\n  at %s", site);
    fputc('\n', stderr);
    fflush(stderr);
  }
  free(q->cause);
  q->cause = why;
  q->cause_site = site;
  end_life(q, reason);
}

/* Ends `p`'s life with `reason`, which it borrows: the call it was handling fails, and unless
   `keep`, so do those in its mailbox. Then its links end their other ends, a supervisor's
   children end with it, and its monitors fire, oldest first. The main program's end is the
   run's, which stops every actor without signals, so its links carry nothing (Life.close). */
static void close_life(mori_proc *p, mv reason, bool keep) {
  if (holds_frames(p)) abandoned_frames = p->abandoned = true;
  tie *links = p->links;
  if (p->kind == P_MAIN) {
    free_links(links);
    links = NULL;
  }
  uint32_t *watched = p->watched_by;
  uint32_t watchers = p->watchers;
  supervision *sv = p->supervision;
  uint32_t gen = p->gen;
  p->alive = false;
  p->gen = gen + 1;
  p->links = NULL;
  p->watched_by = NULL;
  p->watchers = p->watch_room = 0;
  p->sup = NULL;
  p->supervision = NULL;
  p->receiving = false;
  if (p->reason != 0) mori_drop(p->reason);
  p->reason = mori_copy(reason, MORI_RUNTIME);
  envelope *handling = p->handling, *mail = keep ? NULL : p->mail;
  mv state = p->state;
  p->handling = NULL;
  if (!keep) p->mail = p->mail_last = NULL;
  p->state = 0;
  if (handling != NULL) fail_call(reason, handling);
  for (envelope *e = mail; e != NULL; e = e->next) fail_call(reason, e);
  uint32_t was = in_heap_of(p);
  if (handling != NULL) free_envelope(handling);
  free_envelopes(mail);
  if (state != 0) mori_drop(state);
  mori_owner = was;
  mori_sockets_end(&p->sockets);
  drop_stack(p);
  if (p->pid == 0) run.main_ended = true;
  for (tie *l = links, *next; l != NULL; l = next) {
    next = l->next;
    if (live_link(l)) linked_end(l->other, p, l->site, reason);
    free(l);
  }
  if (sv != NULL) {
    for (uint32_t i = 0; i < sv->count; i++) {
      mori_proc *c = sv->children[i];
      if (c->alive && c->sup == p && c->sup_gen == gen) linked_end(c, p, NULL, reason);
    }
    free_supervision(sv);
  }
  for (uint32_t i = 0; i < watchers; i++) down(reason, watched[i]);
  free(watched);
}

/* `p`'s life ends with `reason`, which it borrows. A supervisor still in the life `p` was
   given to restarts it; otherwise it has ended for good. */
static void end_life(mori_proc *p, mv reason) {
  mori_proc *sup = p->sup;
  if (supervised(p)) {
    close_life(p, reason, true);
    child_ended(sup, p, reason);
  } else close_life(p, reason, false);
}

/* A child its supervisor will not restart: the calls waiting for its next life fail. */
static void give_up(mori_proc *child, mv reason) {
  envelope *mail = child->mail;
  child->mail = child->mail_last = NULL;
  for (envelope *e = mail; e != NULL; e = e->next) fail_call(reason, e);
  uint32_t was = in_heap_of(child);
  free_envelopes(mail);
  mori_owner = was;
}

/* Counts a restart, and says whether it is within the limit: no more than 3 in 5 seconds of
   the run's clock. */
static bool note_restart(supervision *sv) {
  int64_t now = mori_run_clock();
  uint32_t kept = 0;
  for (uint32_t i = 0; i < sv->nrecent; i++)
    if (now - sv->recent[i] < WINDOW) sv->recent[kept++] = sv->recent[i];
  if (kept == sv->room) {
    sv->room = sv->room ? 2 * sv->room : 4;
    sv->recent = realloc(sv->recent, sv->room * sizeof *sv->recent);
    if (sv->recent == NULL) mori_crash(NULL, "out of memory");
  }
  sv->recent[kept++] = now;
  sv->nrecent = kept;
  bool within = kept <= 3;
  if (within) sv->restarts++;
  return within;
}

static void start_life(mori_proc *p);
static char *supervise(mori_proc *me, int strategy, mv children);

/* Says, as a crash report, that `c` crashed as it started. */
static void crashed_starting(mori_proc *c, char *text) {
  fflush(stdout);
  fprintf(stderr, "crash in %s#%u starting: %s\n", c->name, c->pid, text);
  if (c->start_site != NULL) fprintf(stderr, "  at %s\n", c->start_site);
  fflush(stderr);
  mv why = crashed(text_value(text));
  free(text);
  end_life(c, why);
  mori_drop(why);
}

/* Starts `c`'s next life under `sup`, with the mailbox its last one left. A supervisor's own
   life takes its children again as it starts, here. */
static void restart(mori_proc *sup, mori_proc *c) {
  if (c->alive) return;
  if (c->kind != P_ACTOR) broken("only an actor has a supervisor");
  free(c->cause);
  c->cause = NULL;
  c->alive = true;
  c->sup = sup;
  c->sup_gen = sup->gen;
  if (c->made) {
    char *error = supervise(c, MORI_BLOCK(MORI_FIELDS(c->header)[0])->tag,
                            MORI_FIELDS(c->header)[1]);
    if (error != NULL) {
      crashed_starting(c, error);
      return;
    }
  }
  start_life(c);
}

/* The children a supervisor restarts when `child` crashes, in the order it lists them. */
static mori_proc **chosen(supervision *sv, mori_proc *child, uint32_t *n) {
  uint32_t from = 0, count = 1;
  if (sv->strategy == ONE_FOR_ALL) count = sv->count;
  else if (sv->strategy == REST_FOR_ONE) {
    while (from < sv->count && sv->children[from] != child) from++;
    count = sv->count - from;
  }
  mori_proc **again = record((count ? count : 1) * sizeof *again);
  if (sv->strategy == ONE_FOR_ONE) again[0] = child;
  else memcpy(again, sv->children + from, count * sizeof *again);
  *n = count;
  return again;
}

/* Whether `sup`'s own supervisor has yet to act on its end, and may restart it. */
static bool restarts_later(mori_proc *sup) {
  for (exit_note *e = run.exits; e != NULL; e = e->next)
    if (e->child == sup) return true;
  return false;
}

/* What `sup`'s strategy makes of a child's end, unless a restart already started a new life
   for it: it restarts the child and the siblings its strategy names, or crashes when that
   would be more than 3 restarts within 5 seconds (Life.restart_for). */
static void restart_for(exit_note *e) {
  mori_proc *sup = e->sup, *child = e->child;
  supervision *sv = sup->supervision;
  if (!child->alive && sv != NULL && child->gen == e->gen && sup->gen == e->sup_gen &&
      sup->alive) {
    if (note_restart(sv)) {
      uint32_t n;
      mori_proc **again = chosen(sv, child, &n);
      for (uint32_t i = 0; i < n; i++)
        if (again[i] != child && again[i]->alive) close_life(again[i], stopped(), true);
      /* Stopping a sibling can end the supervisor, through a link to it. Then only a restart of
         the supervisor, whose next life takes its children again, gives them another. */
      if (sup->gen == e->sup_gen && sup->alive)
        for (uint32_t i = 0; i < n; i++) restart(sup, again[i]);
      else if (!restarts_later(sup))
        for (uint32_t i = 0; i < n; i++) give_up(again[i], again[i] == child ? e->reason : stopped());
      free(again);
    } else {
      give_up(child, e->reason);
      fflush(stdout);
      fprintf(stderr, "crash in %s#%u: %s\n", sup->name, sup->pid, TOO_MANY);
      fflush(stderr);
      mv why = crashed(text_value(TOO_MANY));
      end_life(sup, why);
      mori_drop(why);
    }
  } else if (!child->alive && child->gen == e->gen) give_up(child, e->reason);
}

/* `child`, in `sup`'s care, ended with `reason`, and waits for `sup` to restart it. */
static void child_ended(mori_proc *sup, mori_proc *child, mv reason) {
  exit_note *e = record(sizeof *e);
  e->sup = sup;
  e->sup_gen = sup->gen;
  e->child = child;
  e->gen = child->gen;
  e->reason = mori_shared(reason);
  if (run.last_exit != NULL) run.last_exit->next = e;
  else run.exits = e;
  run.last_exit = e;
  if (run.restarting) return;
  run.restarting = true;
  while (run.exits != NULL) {
    exit_note *x = run.exits;
    run.exits = x->next;
    if (run.exits == NULL) run.last_exit = NULL;
    restart_for(x);
    mori_drop(x->reason);
    free(x);
  }
  run.restarting = false;
}

/* Makes `me` a supervisor of the actors `children` names, by `strategy` (D0047). A child that
   has already ended is restarted at once. Every child is checked before any is taken, so a
   mistake leaves the others as they were. Gives why it cannot, as malloc'd text, or NULL. */
static char *supervise(mori_proc *me, int strategy, mv children) {
  uint32_t n = MORI_BLOCK(children)->n;
  for (uint32_t i = 0; i < n; i++) {
    mori_proc *c = PROC(MORI_FIELDS(children)[i]);
    if (supervised(c) && c->sup != me) {
      char *text;
      if (asprintf(&text, "%s#%u already has a supervisor, %s#%u", c->name, c->pid, c->sup->name,
                   c->sup->pid) < 0)
        text = NULL;
      return text;
    }
  }
  supervision *sv = record(sizeof *sv);
  sv->strategy = strategy;
  sv->children = record((n ? n : 1) * sizeof *sv->children);
  for (uint32_t i = 0; i < n; i++) {
    mori_proc *c = PROC(MORI_FIELDS(children)[i]);
    bool seen = false;
    for (uint32_t j = 0; j < sv->count; j++) seen = seen || sv->children[j] == c;
    if (!seen) sv->children[sv->count++] = c;
  }
  free_supervision(me->supervision);
  me->supervision = sv;
  for (uint32_t i = 0; i < sv->count; i++) {
    mori_proc *c = sv->children[i];
    if (c->alive) {
      c->sup = me;
      c->sup_gen = me->gen;
    } else if (note_restart(sv)) restart(me, c);
    else return strdup(TOO_MANY);
  }
  return NULL;
}

/* The behavior tuple's fields: the actor's name, whether it takes `down`, its initializer,
   then each handler's message and code (Lower.behavior). */
enum { B_NAME, B_TAKES_DOWN, B_INIT, B_HANDLERS };

static mv find_handler(mori_proc *p, const char *message) {
  mv b = p->behavior;
  for (uint32_t i = B_HANDLERS; i + 1 < MORI_BLOCK(b)->n; i += 2)
    if (strcmp(mori_text(MORI_FIELDS(b)[i]), message) == 0) return MORI_FIELDS(b)[i + 1];
  return 0;
}

static mv handler_of(mori_proc *p, const char *message) {
  mv code = find_handler(p, message);
  if (code == 0) broken("`%s` has no handler `%s`", p->name, message);
  return code;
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

/* An actor's process: its state, unless it is made already, then each message in turn, each
   to completion (Life.serve). */
_Noreturn static void serve(mori_proc *p) {
  if (p->made) p->state = MORI_UNIT;
  else p->state = mori_apply1(MORI_FIELDS(p->behavior)[B_INIT], mori_shared(p->header));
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

/* A job's process: it runs the job, and its life ends when the job does. */
_Noreturn static void run_job(mori_proc *p) {
  p->job->run(p->job_data);
  p->idle = true;
  if (p->alive) end_life(p, stopped());
  leave();
}

static void proc_entry(void) {
#ifdef MORI_ASAN
  __sanitizer_finish_switch_fiber(NULL, NULL, NULL);
#endif
  arrived();
  run.running->started = true;
  if (run.running->kind == P_JOB) run_job(run.running);
  serve(run.running);
}

mori_proc *mori_job_start(const char *name, const mori_job *job, void *data) {
  mori_proc *p = new_proc(name);
  p->kind = P_JOB;
  p->job = job;
  p->job_data = data;
  start_life(p);
  return p;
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
  if (p == NULL || p->kind == P_MAIN) return false;
  if (p->kind == P_JOB) p->job->heading(p->job_data);
  else if (p->handling != NULL)
    fprintf(stderr, "crash in %s#%u handling %s: ", p->name, p->pid, p->handling->message);
  else fprintf(stderr, "crash in %s#%u starting: ", p->name, p->pid);
  return true;
}

/* An actor's handler or a job crashed: its life ends, unless something ended it already while
   it ran, and it runs no more. A job has its say first. */
void mori_crashed(char *text, size_t len) {
  mori_proc *p = run.running;
  if (p == NULL || p->kind == P_MAIN) return;
  mv why = crashed(mori_string_new(text, len));
  free(text);
  if (p->kind == P_JOB && p->alive) p->job->crashed(p->job_data);
  if (p->alive) end_life(p, why);
  mori_drop(why);
  leave();
}

/* A link ended the main process's life, and so the run: it crashes where the link was made. */
_Noreturn static void main_linked(void) {
  mori_proc *main = run.procs[0];
  fflush(stdout);
  fprintf(stderr, "crash: %s\n", main->cause != NULL ? main->cause : "linked to an actor");
  if (main->cause_site != NULL) fprintf(stderr, "  at %s\n", main->cause_site);
  fflush(stderr);
  _exit(101);
}

/* {1 Spawning and sending} */

mv mori_p_spawn(mv behavior, mv header) {
  mori_proc *p = new_proc(mori_text(MORI_FIELDS(behavior)[B_NAME]));
  p->behavior = mori_shared(behavior);
  p->header = mori_move(header, p->pid);
  start_life(p);
  return MORI_VALUE(&p->ref);
}

static envelope *envelope_of(mori_proc *to, mv message, mv args, mv reply) {
  envelope *e = record(sizeof *e);
  e->message = mori_text(message);
  e->args = mori_move(args, to->pid);
  e->reply = reply;
  return e;
}

/* A cast to an actor that has ended is dropped (D0081). */
mv mori_p_cast(mv target, mv message, mv args) {
  mori_proc *p = PROC(target);
  if (p->alive) deliver(p, envelope_of(p, message, args, 0));
  else mori_drop(args);
  return MORI_UNIT;
}

/* A call's task. One to an actor that has ended fails at once with Ended(Stopped). */
static mv send_call(mv target, mv message, mv args) {
  mori_proc *p = PROC(target);
  mv task = new_task(p, mori_text(message));
  if (p->alive) deliver(p, envelope_of(p, message, args, mori_shared(task)));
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
  mv v = t->answer == REPLIED ? mori_ok(answer_of(t)) : mori_err(answer_of(t));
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

/* {1 Links, monitors and supervisors} */

/* Ties the running process's life to that of the actor `target` names (D0047). `place` is where,
   as a link's crash report says it. Linking to an actor that has ended crashes at once. */
mv mori_p_link(mv target, mv place, const char *site) {
  mori_proc *me = run.running, *p = PROC(target);
  if (!p->alive) {
    mori_buffer b = {0};
    char head[160];
    int len = snprintf(head, sizeof head, "cannot link to %s#%u, which has already ended: ",
                       p->name, p->pid);
    mori_buffer_add(&b, head, (size_t)len);
    reason_text(&b, p->reason);
    mori_crash_owned(site, b.data, b.len);
  }
  if (p != me) {
    add_link(me, p, mori_text(place));
    add_link(p, me, mori_text(place));
  }
  return target;
}

/* Asks for `down` when the actor `target` names ends, and gives the monitor. The running
   process must be an actor that handles `down` as the runtime sends it. One that has already
   ended is reported at once. */
mv mori_p_monitor(mv target, const char *site) {
  mori_proc *me = run.running;
  if (me->behavior == 0)
    mori_crash(site, "the main program takes no messages, so it cannot monitor an actor");
  if (MORI_FIELDS(me->behavior)[B_TAKES_DOWN] != MORI_TRUE) {
    if (find_handler(me, DOWN) != 0)
      mori_crash(site,
                 "%s's `down` does not take a `Monitor` and an `ExitReason`, so it cannot "
                 "monitor an actor",
                 me->name);
    mori_crash(site, "%s has no `down` handler, so it cannot monitor an actor", me->name);
  }
  if (run.next_monitor == 0) run.next_monitor = 1;
  uint32_t id = run.next_monitor++;
  if (id >= run.monitor_room) {
    run.monitor_room = run.monitor_room ? 2 * run.monitor_room : 16;
    run.monitors = realloc(run.monitors, run.monitor_room * sizeof *run.monitors);
    if (run.monitors == NULL) mori_crash(NULL, "out of memory");
  }
  monitor *m = &run.monitors[id];
  *m = (monitor){me, me->gen, NULL, true};
  mori_proc *p = PROC(target);
  if (p->alive) {
    m->watched = p;
    if (p->watchers == p->watch_room) {
      p->watch_room = p->watch_room ? 2 * p->watch_room : 4;
      p->watched_by = realloc(p->watched_by, p->watch_room * sizeof *p->watched_by);
      if (p->watched_by == NULL) mori_crash(NULL, "out of memory");
    }
    p->watched_by[p->watchers++] = id;
  } else down(p->reason, id);
  return monitor_value(id, me->pid);
}

/* Whether `e` is the `down` of monitor `id`. */
static bool is_down(const envelope *e, uint32_t id) {
  if (strcmp(e->message, DOWN) != 0 || !mori_is_ptr(e->args)) return false;
  mv sent = MORI_FIELDS(e->args)[0];
  return mori_is_ptr(sent) && MORI_BLOCK(sent)->kind == MK_MONITOR && MONITOR(sent)->number == id;
}

/* Cancels a monitor, and takes back the `down` it sent if its watcher has not handled it yet,
   whichever process cancels it. */
mv mori_p_demonitor(mv mon) {
  uint32_t id = (uint32_t)MONITOR(mon)->number;
  monitor *m = &run.monitors[id];
  if (m->active) {
    m->active = false;
    mori_proc *p = m->watched;
    if (p != NULL) {
      uint32_t kept = 0;
      for (uint32_t i = 0; i < p->watchers; i++)
        if (p->watched_by[i] != id) p->watched_by[kept++] = p->watched_by[i];
      p->watchers = kept;
    }
    m->watched = NULL;
  }
  mori_proc *w = run.procs[MONITOR(mon)->watcher];
  w->mail_last = NULL;
  for (envelope **e = &w->mail; *e != NULL;) {
    envelope *x = *e;
    if (is_down(x, id)) {
      *e = x->next;
      uint32_t was = in_heap_of(w);
      free_envelope(x);
      mori_owner = was;
    } else {
      w->mail_last = x;
      e = &x->next;
    }
  }
  return MORI_UNIT;
}

/* Numbered from 1 in the order the run made them. */
mv mori_p_monitor_show(mv m) {
  char text[32];
  int len = snprintf(text, sizeof text, "Monitor#%lld", (long long)MONITOR(m)->number);
  return mori_string_new(text, (size_t)len);
}

/* A supervisor's one handler counts its life's restarts. */
static mv supervisor_restarts(mv self, mv state, mv header, mv args) {
  (void)self;
  mori_drop(header);
  mori_drop(args);
  supervision *sv = run.running->supervision;
  if (sv == NULL) broken("the running process supervises nothing");
  return mori_tuple2(state, mori_int(sv->restarts));
}

/* What Supervisor.start makes: its state is the runtime's, made by the process that starts it,
   so it has no initializer (D0084). */
static mv supervisor_behavior(void) {
  if (run.supervisor_behavior == 0) {
    mv b = mori_make(MK_TUPLE, 0, B_HANDLERS + 2);
    MORI_FIELDS(b)[B_NAME] = text_value("Supervisor");
    MORI_FIELDS(b)[B_TAKES_DOWN] = MORI_FALSE;
    MORI_FIELDS(b)[B_INIT] = MORI_UNIT;
    MORI_FIELDS(b)[B_HANDLERS] = text_value("restarts()");
    MORI_FIELDS(b)[B_HANDLERS + 1] = mori_closure((void *)(uintptr_t)supervisor_restarts, 0);
    /* Every supervisor reads it, as every actor of a kind reads its behavior constant. */
    mori_freeze(b);
    run.supervisor_behavior = b;
  }
  return run.supervisor_behavior;
}

/* Starts a supervisor of the actors `children` names, by `strategy`, and gives its Ref once it
   has taken them, so a child that crashes from then on is restarted in place. Each of its lives
   takes them as it starts, in the process that starts it. */
mv mori_p_supervisor_start(mv strategy, mv children, const char *site) {
  mv b = supervisor_behavior();
  mori_proc *p = new_proc(mori_text(MORI_FIELDS(b)[B_NAME]));
  p->behavior = mori_shared(b);
  p->header = mori_move(mori_tuple2(mori_shared(strategy), mori_shared(children)), p->pid);
  p->start_site = site;
  p->made = true;
  p->alive = true;
  char *error = supervise(p, MORI_BLOCK(strategy)->tag, children);
  if (error != NULL) {
    mv why = crashed(text_value(error));
    close_life(p, why, false);
    mori_drop(why);
    mori_crash_owned(site, error, strlen(error));
  }
  start_life(p);
  return MORI_VALUE(&p->ref);
}

/* `spawn Supervisor()` makes a supervisor of nothing. */
mv mori_p_supervisor_init(const char *site) {
  mv none = mori_list_new(0);
  char *error = supervise(run.running, ONE_FOR_ONE, none);
  mori_drop(none);
  if (error != NULL) mori_crash_owned(site, error, strlen(error));
  return MORI_UNIT;
}

mv mori_p_supervisor_restarts(mv state) {
  (void)state;
  supervision *sv = run.running->supervision;
  if (sv == NULL) broken("the running process supervises nothing");
  return mori_int(sv->restarts);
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
  main->kind = P_MAIN;
  main->alive = true;
  main->low = low;
  main->high = high;
  run.running = main;
}

/* What the processes hold when the main process returns, which ends the run. Each process's
   own values go, but not those on the stack of one in the middle of a handler. Says whether
   any life's frames were abandoned, there or before. */
bool mori_procs_finish(void) {
  mori_owner = MORI_RUNTIME;
  for (uint32_t i = 0; i < run.count; i++) {
    mori_proc *p = run.procs[i];
    if (holds_frames(p)) abandoned_frames = p->abandoned = true;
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
    if (p->reason != 0) mori_drop(p->reason);
    p->mail = p->handling = NULL;
    p->state = 0;
    p->header = MORI_UNIT;
    p->behavior = 0;
    p->reason = 0;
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

bool mori_proc_excused(uint32_t pid) { return pid < run.count && run.procs[pid]->abandoned; }

void mori_proc_label(uint32_t pid, char *out, size_t size) {
  if (pid == MORI_RUNTIME) snprintf(out, size, "the runtime");
  else if (pid >= run.count) snprintf(out, size, "process %u", pid);
  else if (pid == 0) snprintf(out, size, "the main program");
  else snprintf(out, size, "%s#%u", run.procs[pid]->name, pid);
}

/* Whether `at` is in the guard page of the running process's stack. */
bool mori_proc_guard(const char *at) {
  mori_proc *p = run.running;
  return p != NULL && p->map != NULL && at >= p->map && at < p->low;
}
