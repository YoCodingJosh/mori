/* Copyright 2026 Josh Kennedy
   SPDX-License-Identifier: Apache-2.0 */

/* Processes (D0041, M17, M18): the program's main process and one per actor, as the
   interpreter's Proc and Life have them, and jobs, which the runtime runs for std/http. The
   scheduler in rt_sched.c runs them, on several threads.

   An actor's state and header are its process's, so one waiting for a message holds nothing on
   its stack. A handler has the state while it runs. When a life ends in the middle of a
   handler, by a crash, its frames are abandoned with what they hold: unwinding them would need
   every C frame to say what it owns.

   Everything here that processes share is guarded by the runtime's lock (rt_sched.c), which
   each function called from generated code takes, and lets go of before the process's own code
   runs again. A function that may end lives other threads are running stops those threads
   first. */

#define _GNU_SOURCE
#include "mori.h"
#include "rt_proc.h"

#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#if defined(MORI_COUNT_PROCS) && defined(__GLIBC__)
#include <malloc.h>
#endif

#ifdef MORI_ASAN
void __lsan_register_root_region(const void *p, size_t size);
#endif

/* Whether a life ended, or the run is ending, with frames on its stack. */
static bool abandoned_frames;

/* A call's reply (V.reply). Its waiters are woken newest first, as the interpreter's are. A
   Task is shared, so its count is atomic (D0111). */
enum { PENDING, REPLIED, FAILED };
typedef struct waiter {
  struct waiter *next;
  mori_proc *p;
  uint32_t gen;
} waiter;
typedef struct {
  mori_block h;
  int32_t answer;
  uint32_t owner;     /* the caller, in whose heap the value is */
  mori_proc *caller;  /* and its process */
  mv value;           /* the result, or the CallError, once answered */
  int64_t deadline;
  int64_t limit;      /* how long it may take, in nanoseconds */
  bool chosen;        /* whether the program chose the limit, with `within` (D0152) */
  const char *callee; /* its name, and its number: the call may outlast it */
  int64_t callee_number;
  const char *message;
  waiter *waiters;
  mori_block *orphan_next; /* in its caller's orphans, once its last reference went elsewhere */
} mori_task;

#define TASK(v) ((mori_task *)(uintptr_t)(v))

/* A process asleep on a manual clock until it reaches `until`. */
typedef struct sleeper {
  struct sleeper *next;
  mv clock;
  int64_t until;
  mori_proc *p;
  uint32_t gen;
} sleeper;

/* How long a call waits for its reply (D0087), unless it says. */
#define CALL_TIMEOUT INT64_C(5000000000)

/* The run's processes, and what ties them. */
static struct {
  sleeper *sleepers, *last_sleeper; /* in the order they slept */
  bool stuck;      /* the main process can never go on */
  bool main_ended; /* a link ended the main process's life, and so the run */
  struct monitor *monitors; /* by number, from 1 */
  uint32_t next_monitor, monitor_room;
  struct exit_note *exits, *last_exit; /* children's ends their supervisors have yet to act on */
  bool restarting;
  mv supervisor_behavior; /* what Supervisor.start makes, once one is made */
} run;

_Noreturn void mori_broken(const char *fmt, ...) {
  va_list args;
  va_start(args, fmt);
  mori_output_flush();
  fputs("mori: internal error in the runtime: ", stderr);
  vfprintf(stderr, fmt, args);
  fputc('\n', stderr);
  va_end(args);
  abort();
}

#define broken mori_broken

void *mori_record(size_t size) {
  void *p = calloc(1, size);
  if (p == NULL) mori_crash(NULL, "out of memory");
  return p;
}

#define record mori_record

static mori_proc *running(void) { return mori_running(); }

/* The processes by place, the main one's 0, in chunks that never move, each twice as large as the
   one before, so that one thread reads them while another adds to them. The place of a process
   whose record is freed goes to the next one made, so the table grows with how many there are at
   once. A number, which is what a program sees, goes to one process only. */
#define FIRST_CHUNK 16
static struct {
  mori_spin lock;
  mori_proc **chunks[28];
  uint32_t count;  /* the places that have been used: atomic */
  uint32_t vacant; /* the last place given back, or 0. A vacant place holds the next, marked */
  uint32_t kept;   /* how many records there are */
  int64_t made;    /* how many there have been */
} procs;

static mori_proc **slot_of(uint32_t place) {
  uint32_t at = place + FIRST_CHUNK;
  int chunk = __builtin_clz(FIRST_CHUNK) - __builtin_clz(at);
  return &procs.chunks[chunk][at - ((uint32_t)FIRST_CHUNK << chunk)];
}

static uint32_t proc_count(void) { return __atomic_load_n(&procs.count, __ATOMIC_ACQUIRE); }

/* What is in a vacant place: an odd number, which no record's address is. */
static mori_proc *vacancy(uint32_t next) { return (mori_proc *)((uintptr_t)next << 1 | 1); }
static bool is_vacant(const mori_proc *p) { return ((uintptr_t)p & 1) != 0; }

/* The process at `place`, of those that have been used, or NULL when it is vacant. */
static mori_proc *process_at(uint32_t place) {
  mori_proc *p = *slot_of(place);
  return is_vacant(p) ? NULL : p;
}

/* The number a program knows `p` by, from 0 for the main process. */
static int64_t number_of(const mori_proc *p) {
  return (int64_t)((uint64_t)p->ref.cap << 32 | p->ref.n);
}

/* It, as printf's %lld takes it. */
#define NUMBER(p) ((long long)number_of(p))

/* A place for `p`, with procs.lock held. */
static void take_place(mori_proc *p) {
  if (procs.vacant != 0) {
    p->place = procs.vacant;
    procs.vacant = (uint32_t)((uintptr_t)*slot_of(p->place) >> 1);
    *slot_of(p->place) = p;
    return;
  }
  p->place = procs.count;
  uint32_t at = p->place + FIRST_CHUNK;
  if ((at & (at - 1)) == 0) {
    int chunk = __builtin_clz(FIRST_CHUNK) - __builtin_clz(at);
    procs.chunks[chunk] = record(at * sizeof *procs.chunks[chunk]);
  }
  *slot_of(p->place) = p;
  __atomic_store_n(&procs.count, p->place + 1, __ATOMIC_RELEASE);
}

/* A process with no life yet, kept by whoever makes it. Its number is the next, whichever thread
   asks. */
static mori_proc *new_proc(const char *name) {
  mori_proc *p = record(sizeof *p);
  p->own = record(sizeof *p->own);
  p->ref.kind = MK_REF;
  p->ref.rc = -1;
  p->kind = P_ACTOR;
  p->name = name;
  p->own->header = MORI_UNIT;
  mori_spin_lock(&procs.lock);
  take_place(p);
  uint64_t number = (uint64_t)procs.made++;
  p->ref.n = (uint32_t)number;
  p->ref.cap = (uint32_t)(number >> 32);
  procs.kept++;
  mori_spin_unlock(&procs.lock);
  return p;
}

uint32_t mori_proc_heap(const mori_proc *p) { return p->place; }

void mori_proc_keep(mori_proc *p) { __atomic_fetch_sub(&p->ref.rc, 1, __ATOMIC_RELAXED); }

void mori_proc_let_go(mori_proc *p) { mori_drop_shared(&p->ref); }

/* The process numbered `number` that had `place`, kept for the caller, or NULL once it is gone. */
static mori_proc *find(uint32_t place, int64_t number) {
  mori_spin_lock(&procs.lock);
  mori_proc *p = process_at(place);
  if (p != NULL && number_of(p) == number) {
    /* Whoever let go of it last may be about to take it out of the table. */
    int32_t rc = __atomic_load_n(&p->ref.rc, __ATOMIC_RELAXED);
    while (rc != 0 && !__atomic_compare_exchange_n(&p->ref.rc, &rc, rc - 1, true, __ATOMIC_RELAXED,
                                                   __ATOMIC_RELAXED)) {}
    if (rc == 0) p = NULL;
  } else p = NULL;
  mori_spin_unlock(&procs.lock);
  return p;
}

/* Test builds can ask what the runtime keeps, through a C function that a program declares
   (bench/http-churn.mori). */
#ifdef MORI_COUNT_PROCS
enum { COUNT_RECORDS, COUNT_LIVE, COUNT_TABLE, COUNT_HEAP, COUNT_RSS };

/* The process records there are, those of them alive, or the places in the table; or in bytes, what
   malloc has given out and the memory the system says is in use, each -1 where it cannot tell. */
long mori_count(int what);
long mori_count(int what) {
  bool took = mori_lock_once();
  long n = -1;
  mori_spin_lock(&procs.lock);
  if (what == COUNT_RECORDS) n = procs.kept;
  else if (what == COUNT_LIVE) {
    n = 0;
    for (uint32_t i = 0; i < procs.count; i++) {
      const mori_proc *p = process_at(i);
      n += p != NULL && __atomic_load_n(&p->alive, __ATOMIC_RELAXED);
    }
  } else if (what == COUNT_TABLE) {
    n = 0;
    for (int i = 0; i < 28 && procs.chunks[i] != NULL; i++) n += (long)FIRST_CHUNK << i;
  } else if (what == COUNT_HEAP) {
#ifdef __GLIBC__
    struct mallinfo2 m = mallinfo2();
    n = (long)(m.uordblks + m.hblkhd);
#endif
  } else if (what == COUNT_RSS) {
    FILE *f = fopen("/proc/self/statm", "r");
    long pages;
    if (f != NULL) {
      if (fscanf(f, "%*d %ld", &pages) == 1) n = pages * sysconf(_SC_PAGESIZE);
      fclose(f);
    }
  }
  mori_spin_unlock(&procs.lock);
  mori_unlock_if(took);
  return n;
}
#endif

mori_socket **mori_proc_sockets(mori_proc *p) { return &p->own->sockets; }

mori_proc *mori_life(uint32_t *heap, uint32_t *gen) {
  mori_proc *p = running();
  *heap = p != NULL ? p->place : 0;
  *gen = p != NULL ? p->gen : 0;
  return p;
}

bool mori_life_goes_on(uint32_t heap, uint32_t gen) {
  mori_lock();
  mori_spin_lock(&procs.lock);
  mori_proc *p = heap < procs.count ? process_at(heap) : NULL;
  bool on = false;
  if (p != NULL) {
    mori_spin_lock(&p->mail_lock);
    on = p->gen == gen && p->alive;
    mori_spin_unlock(&p->mail_lock);
  }
  mori_spin_unlock(&procs.lock);
  mori_unlock();
  return on;
}

/* {1 Values} */

static mv text_value(const char *text) { return mori_string_new(text, strlen(text)); }

/* ExitReason is Crashed(String) | Stopped | Finished, and CallError is Timeout |
   Ended(ExitReason). */
static mv crashed(mv why) { return mori_con1(0, why); }
static mv stopped(void) { return mori_nullary(1); }
static mv finished(void) { return mori_nullary(2); }
static mv call_error_timeout(void) { return mori_nullary(0); }
static mv call_error_ended(mv reason) { return mori_con1(1, reason); }

/* An ExitReason or a CallError as the prelude's Show writes it, added to `b`. */
static void reason_text(mori_buffer *b, mv reason) {
  if (MORI_BLOCK(reason)->tag == 0) {
    mori_buffer_add(b, "crashed: ", 9);
    mori_buffer_text(b, MORI_FIELDS(reason)[0]);
  } else if (MORI_BLOCK(reason)->tag == 1) mori_buffer_add(b, "stopped", 7);
  else mori_buffer_add(b, "finished", 8);
}

static void call_error_text(mori_buffer *b, mv error) {
  if (MORI_BLOCK(error)->tag == 0) mori_buffer_add(b, "timed out", 9);
  else reason_text(b, MORI_FIELDS(error)[0]);
}

mv mori_p_ref_show(mv r) {
  char text[96];
  int len = snprintf(text, sizeof text, "%s#%lld", PROC(r)->name, NUMBER(PROC(r)));
  return mori_string_new(text, (size_t)len);
}

int64_t mori_ref_number(mv r) { return number_of(PROC(r)); }

/* {1 Replies} */

/* `ns` nanoseconds from now on the run's clock, or the last moment there is. */
static int64_t from_now(int64_t ns) {
  int64_t at;
  return __builtin_add_overflow(mori_run_clock(), ns, &at) ? INT64_MAX : at;
}

static mv new_task(mori_proc *callee, const char *message, mv limit) {
  mori_proc *me = running();
  mori_task *t = mori_alloc(sizeof *t);
  t->h = (mori_block){-1, MK_TASK, 0, 0, 0, 0};
  t->answer = PENDING;
  t->owner = me->place;
  t->caller = me;
  mori_proc_keep(me);
  t->value = 0;
  t->chosen = limit != MORI_UNIT;
  t->limit = t->chosen ? mori_nanoseconds(limit) : CALL_TIMEOUT;
  t->deadline = from_now(t->limit);
  t->callee = callee->name;
  t->callee_number = number_of(callee);
  t->message = message;
  t->waiters = NULL;
  t->orphan_next = NULL;
  return MORI_VALUE(t);
}

/* Frees the tasks whose last references went in other processes, in `p`'s heap. They no longer keep
   `p`, since they are its own. */
static void free_orphans_by(mori_proc *p, void (*drop)(mv)) {
  if (__atomic_load_n(&p->orphans, __ATOMIC_RELAXED) == NULL) return;
  mori_block *b = __atomic_exchange_n(&p->orphans, NULL, __ATOMIC_ACQUIRE);
  while (b != NULL) {
    mori_task *t = (mori_task *)b;
    b = t->orphan_next;
    drop(t->value);
    mori_token_free(MORI_VALUE(t));
  }
}

static void free_orphans(mori_proc *p) { free_orphans_by(p, mori_drop); }

void mori_proc_arrived(mori_proc *p) { free_orphans(p); }

/* A waiter whose life has ended keeps its process, since the life's end left it to (close_life). */
static void free_waiter(waiter *w) {
  if (__atomic_load_n(&w->p->gen, __ATOMIC_RELAXED) != w->gen) mori_proc_let_go(w->p);
  free(w);
}

/* A reply is in its caller's heap, which only the caller counts, so a task whose last
   reference goes in another process is left for the caller to free: it is pushed on the
   caller's orphans, without the lock, which the one dropping it may not hold. The task keeps
   its caller until it is freed or there. */
bool mori_task_release(mori_block *b, void (*drop)(mv)) {
  mori_task *t = (mori_task *)b;
  mori_proc *p = t->caller;
  for (waiter *w = t->waiters, *next; w != NULL; w = next) {
    next = w->next;
    free_waiter(w);
  }
  t->waiters = NULL;
  if (t->value == 0 || running() == p || !mori_is_ptr(t->value) ||
      MORI_RC(MORI_BLOCK(t->value)) <= 0) {
    if (t->value != 0) drop(t->value);
    mori_proc_let_go(p);
    return false;
  }
  mori_block *head = __atomic_load_n(&p->orphans, __ATOMIC_RELAXED);
  do t->orphan_next = head;
  while (!__atomic_compare_exchange_n(&p->orphans, &head, b, true, __ATOMIC_RELEASE,
                                      __ATOMIC_RELAXED));
  mori_proc_let_go(p);
  return true;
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
    mori_ready(w->p, w->gen);
    free_waiter(w);
    w = next;
  }
}

void mori_task_timed_out(mv task) { answer(task, FAILED, call_error_timeout()); }

/* Waits until `task` has its answer, or its deadline passes. */
static void await_task(mv task) {
  mori_c_no_wait(NULL);
  mori_task *t = TASK(task);
  if (t->answer != PENDING) return;
  mori_proc *me = running();
  uint64_t deadline = mori_timer_task(t->deadline, mori_shared(task));
  waiter *w = record(sizeof *w);
  w->p = me;
  w->gen = me->gen;
  w->next = t->waiters;
  t->waiters = w;
  me->own->awaiting = true;
  mori_suspend();
  me->own->awaiting = false;
  mori_timer_cancel(deadline);
  if (t->answer == PENDING) broken("woken before the reply");
}

/* The answer, for the running process: a Task may have been sent on from the caller. */
static mv answer_of(mori_task *t) {
  mori_proc *me = running();
  return t->caller == me ? mori_shared(t->value) : mori_copy(t->value, me->place);
}

static void add(mori_buffer *b, const char *text) { mori_buffer_add(b, text, strlen(text)); }

/* What a crash says when the call `t` failed (Sched.failure). A limit the program did not choose is
   explained, since nothing in the program shows it. */
static void failure_text(mori_buffer *b, mori_task *t) {
  char number[24];
  add(b, "the call to ");
  add(b, t->callee);
  snprintf(number, sizeof number, "#%lld", (long long)t->callee_number);
  add(b, number);
  add(b, "'s ");
  add(b, t->message);
  if (MORI_BLOCK(t->value)->tag == 0) {
    add(b, " timed out after ");
    mv limit = mori_duration_show(t->limit);
    mori_buffer_text(b, limit);
    mori_drop(limit);
    if (!t->chosen) add(b, "; `within` after a call sets another limit");
  } else {
    add(b, " failed: ");
    call_error_text(b, t->value);
  }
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
  failure_text(&b, t);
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
  mori_owner = p->place;
  return was;
}

/* Puts `e` in `p`'s mailbox, whose lock the caller holds. Says whether `p` waited for it, and
   is no longer waiting: the caller makes it ready. */
static bool post(mori_proc *p, envelope *e) {
  e->next = NULL;
  if (p->own->mail_last != NULL) p->own->mail_last->next = e;
  else p->own->mail = e;
  p->own->mail_last = e;
  if (!__atomic_load_n(&p->own->receiving, __ATOMIC_RELAXED)) return false;
  __atomic_store_n(&p->own->receiving, false, __ATOMIC_RELAXED);
  return true;
}

static void deliver(mori_proc *p, envelope *e) {
  mori_spin_lock(&p->mail_lock);
  bool wake = post(p, e);
  uint32_t gen = p->gen;
  mori_spin_unlock(&p->mail_lock);
  if (wake) mori_ready(p, gen);
}

/* The first message of `p`'s mailbox, whose lock the caller holds, or NULL. */
static envelope *take_mail(mori_proc *p) {
  envelope *e = p->own->mail;
  if (e == NULL) return NULL;
  p->own->mail = e->next;
  if (p->own->mail == NULL) p->own->mail_last = NULL;
  return e;
}

/* The first of `p`'s messages, or NULL once `p` waits for one: then it is marked as
   switching away, before a sender can see that it waits. */
static envelope *take_or_wait(mori_proc *p) {
  mori_spin_lock(&p->mail_lock);
  envelope *e = take_mail(p);
  if (e == NULL) {
    mori_begin_switch(p);
    __atomic_store_n(&p->own->receiving, true, __ATOMIC_RELAXED);
  }
  mori_spin_unlock(&p->mail_lock);
  return e;
}

/* `p`'s next message, or NULL once it waits for one and the stack is another actor's, or its
   own again. It waits without the lock while it may (D0117), and `locked` says whether this has
   the lock. */
static envelope *receive(mori_proc *p, bool *locked) {
  p->own->idle = true;
  if (!*locked && !mori_waiting()) {
    mori_lock();
    *locked = true;
  }
  envelope *e = take_or_wait(p);
  if (e != NULL) p->own->idle = false;
  else mori_give_way();
  return e;
}

/* A call waiting in `e` fails because the actor ended with `reason`. */
static void fail_call(mv reason, envelope *e) {
  if (e->reply != 0) answer(e->reply, FAILED, call_error_ended(mori_shared(reason)));
}

/* {1 Lives}

   A life ends when a handler crashes or finishes, when a link ends it, or when its supervisor
   restarts it beside a crashed sibling. When it ends, the call it was handling fails, its links
   end their other ends with the same reason, a supervisor's children end with it, and its
   monitors send `down`. An actor that has ended for good fails the calls left in its mailbox too; a
   supervised one keeps them for the life its supervisor starts at once. A supervisor's work
   happens in the process whose crash set it off, and restarts that one crash causes in turn
   wait until those before them are done (Life).

   An actor that finishes never lives again (D0168): its links carry nothing, and its supervisor
   lets it go. */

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
  mori_proc **children; /* in the order Supervisor.start listed them, each once, and
                           Supervisor.add added them */
  uint32_t count, child_room;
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
  return p->kind != P_MAIN && p->alive && p->own->started && !p->own->idle;
}

/* Whether link `l` still reaches the life it was made with. */
static bool live_link(const tie *l) { return l->other->gen == l->gen && l->other->alive; }

static bool supervised(const mori_proc *c) {
  if (c->finished) return false;
  const mori_proc *sup = c->own->sup;
  return sup != NULL && sup->gen == c->own->sup_gen && sup->alive;
}

static void free_supervision(supervision *sv) {
  if (sv == NULL) return;
  for (uint32_t i = 0; i < sv->count; i++) mori_proc_let_go(sv->children[i]);
  free(sv->children);
  free(sv->recent);
  free(sv);
}

static void free_link(tie *l) {
  mori_proc_let_go(l->other);
  free(l);
}

/* The lives at the other ends come and go, so once `p`'s links fill their room, those to lives
   that are over go. Doubling the room keeps the cost of each link the same however many there
   are. */
static void add_link(mori_proc *p, mori_proc *other, const char *site) {
  if (p->own->nlinks >= p->own->link_room) {
    p->own->nlinks = 0;
    for (tie **at = &p->own->links; *at != NULL;) {
      tie *l = *at;
      if (live_link(l)) {
        p->own->nlinks++;
        at = &l->next;
      } else {
        *at = l->next;
        free_link(l);
      }
    }
    p->own->link_room = p->own->nlinks < 4 ? 8 : 2 * p->own->nlinks;
  }
  p->own->nlinks++;
  tie *l = record(sizeof *l);
  l->other = other;
  mori_proc_keep(other);
  l->gen = other->gen;
  l->site = site;
  l->next = p->own->links;
  p->own->links = l;
}

static void free_links(tie *l) {
  while (l != NULL) {
    tie *next = l->next;
    free_link(l);
    l = next;
  }
}

static mv monitor_value(uint32_t number, const mori_proc *watcher) {
  mori_monitor *m = mori_alloc(sizeof *m);
  m->h = (mori_block){1, MK_MONITOR, 0, 0, 0, 0};
  m->number = number;
  m->watcher = watcher->place;
  m->watcher_number = number_of(watcher);
  return MORI_VALUE(m);
}

/* Monitor `m` sends no `down` any more, or has just sent it. */
static void deactivate(monitor *m) {
  if (!m->active) return;
  m->active = false;
  m->watched = NULL;
  mori_proc_let_go(m->watcher);
}

/* Fires monitor `id` with `reason`, unless it was cancelled or its watcher's life is over. */
static void down(mv reason, uint32_t id) {
  monitor *m = &run.monitors[id];
  if (!m->active) return;
  if (m->watcher->gen == m->watcher_gen && m->watcher->alive) {
    envelope *e = record(sizeof *e);
    e->message = DOWN;
    e->args = mori_move(mori_tuple2(monitor_value(id, m->watcher), mori_shared(reason)),
                        m->watcher->place);
    e->reply = 0;
    deliver(m->watcher, e);
  }
  deactivate(m);
}

/* Why a link ends the other end's life, as the crash it causes says: malloc'd text. */
static char *linked_text(mori_proc *from, mv reason) {
  mori_buffer b = {0};
  char head[128];
  int len = snprintf(head, sizeof head, "linked to %s#%lld, which ", from->name,
                     NUMBER(from));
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
  if (MORI_BLOCK(reason)->tag == 0 && q->kind != P_MAIN) {
    mori_output_flush();
    if (q->kind == P_JOB) q->own->job->heading(q->own->job_data);
    else fprintf(stderr, "crash in %s#%lld: ", q->name, NUMBER(q));
    fputs(why, stderr);
    if (site != NULL) fprintf(stderr, "\n  at %s", site);
    fputc('\n', stderr);
    fflush(stderr);
  }
  free(q->own->cause);
  q->own->cause = why;
  q->own->cause_site = site;
  end_life(q, reason);
}

/* Gives `p` a life, which keeps its record until it ends. */
static void enliven(mori_proc *p) {
  mori_spin_lock(&p->mail_lock);
  if (!p->alive) mori_proc_keep(p);
  p->alive = true;
  mori_spin_unlock(&p->mail_lock);
}

/* Frees what `p` has for a life, since it will have no other. Whatever finds `p` later looks
   first at `alive` or `gen`, or at `finished`. */
static void free_own(mori_proc *p) {
  uint32_t was = in_heap_of(p);
  mori_drop(p->own->header);
  mori_owner = MORI_RUNTIME;
  if (p->own->behavior != 0) mori_drop(p->own->behavior);
  if (p->own->reason != 0) mori_drop(p->own->reason);
  mori_owner = was;
  free(p->own->cause);
  free(p->own);
  p->own = NULL;
}

/* Nothing keeps the process, so it has no life, and nothing can give it one: what is left of it
   goes, and its place is another's to take. An actor that crashed still has what a supervisor
   would have started it again with. This may run on a thread of the pool, which is no process. */
void mori_proc_release(mori_block *b, void (*drop)(mv)) {
  mori_proc *p = (mori_proc *)b;
  if (p->alive) broken("a living process is let go of");
  if (p->own != NULL) {
    if (p->own->mail != NULL) broken("a process that is gone has messages");
    drop(p->own->header);
    if (p->own->behavior != 0) drop(p->own->behavior);
    if (p->own->reason != 0) drop(p->own->reason);
    free(p->own->cause);
    free(p->own);
    p->own = NULL;
  }
  free_orphans_by(p, drop);
#ifdef MORI_CHECK_LEAKS
  /* What its frames held is excused by its place, which no other takes (mori_proc_excused). */
  if (p->abandoned) return;
#endif
  mori_spin_lock(&procs.lock);
  *slot_of(p->place) = vacancy(procs.vacant);
  procs.vacant = p->place;
  procs.kept--;
  mori_spin_unlock(&procs.lock);
  free(p);
}

/* Ends `p`'s life with `reason`, which it borrows: the call it was handling fails, and unless
   `keep`, so do those in its mailbox. Then its links end their other ends, unless it finished,
   a supervisor's children end with it, and its monitors fire, oldest first. The main program's
   end is the run's, which stops every actor without signals, so its links carry nothing
   (Life.close). */
static void close_life(mori_proc *p, mv reason, bool keep) {
  if (holds_frames(p)) abandoned_frames = p->abandoned = true;
  tie *links = p->own->links;
  if (p->kind == P_MAIN || p->finished) {
    free_links(links);
    links = NULL;
  }
  uint32_t *watched = p->own->watched_by;
  uint32_t watchers = p->own->watchers;
  supervision *sv = p->own->supervision;
  uint32_t gen = p->gen;
  mori_spin_lock(&p->mail_lock);
  p->alive = false;
  __atomic_store_n(&p->gen, gen + 1, __ATOMIC_RELAXED);
  __atomic_store_n(&p->own->receiving, false, __ATOMIC_RELAXED);
  envelope *mail = keep ? NULL : p->own->mail;
  if (!keep) p->own->mail = p->own->mail_last = NULL;
  mori_spin_unlock(&p->mail_lock);
  mori_timers_end(p);
  /* An entry in a queue, or among a call's waiters, is dropped by whoever finds it there, and keeps
     the record until then. A reply that wakes a waiter takes it out and queues the process, so there
     is one or the other. */
  if (p->queued || p->own->awaiting) mori_proc_keep(p);
  p->queued = false;
  p->own->awaiting = false;
  p->own->links = NULL;
  p->own->nlinks = p->own->link_room = 0;
  p->own->watched_by = NULL;
  p->own->watchers = p->own->watch_room = 0;
  p->own->sup = NULL;
  p->own->supervision = NULL;
  if (p->own->reason != 0) mori_drop(p->own->reason);
  p->own->reason = mori_copy(reason, MORI_RUNTIME);
  envelope *handling = p->own->handling;
  mv state = p->own->state;
  p->own->handling = NULL;
  p->own->state = 0;
  if (handling != NULL) fail_call(reason, handling);
  for (envelope *e = mail; e != NULL; e = e->next) fail_call(reason, e);
  uint32_t was = in_heap_of(p);
  if (handling != NULL) free_envelope(handling);
  free_envelopes(mail);
  if (state != 0) mori_drop(state);
  free_orphans(p);
  if (p->kind == P_JOB) p->own->job->ended(p->own->job_data, mori_called_from_c(p));
  mori_owner = was;
  mori_sockets_end(&p->own->sockets);
  bool runs = mori_drop_stack(p);
  if (p->place == 0) __atomic_store_n(&run.main_ended, true, __ATOMIC_RELEASE);
  for (tie *l = links, *next; l != NULL; l = next) {
    next = l->next;
    if (live_link(l)) linked_end(l->other, p, l->site, reason);
    free_link(l);
  }
  if (sv != NULL) {
    for (uint32_t i = 0; i < sv->count; i++) {
      mori_proc *c = sv->children[i];
      if (c->alive && c->own->sup == p && c->own->sup_gen == gen) linked_end(c, p, NULL, reason);
    }
    free_supervision(sv);
  }
  for (uint32_t i = 0; i < watchers; i++) down(reason, watched[i]);
  free(watched);
  if (p->finished || p->kind == P_JOB) free_own(p);
  if (!runs) mori_proc_let_go(p);
}

/* `p`'s life ends with `reason`, which it borrows. A supervisor still in the life `p` was
   given to restarts it; otherwise, or when it finished, it has ended for good. */
static void end_life(mori_proc *p, mv reason) {
  mori_proc *sup = p->own->sup;
  if (supervised(p) && !p->finished) {
    /* Its end may end the supervisor too, through a link. */
    mori_proc_keep(p);
    mori_proc_keep(sup);
    close_life(p, reason, true);
    child_ended(sup, p, reason);
    mori_proc_let_go(sup);
    mori_proc_let_go(p);
  } else close_life(p, reason, false);
}

/* A child its supervisor will not restart: the calls waiting for its next life fail. */
static void give_up(mori_proc *child, mv reason) {
  if (child->finished) return;
  mori_spin_lock(&child->mail_lock);
  envelope *mail = child->own->mail;
  child->own->mail = child->own->mail_last = NULL;
  mori_spin_unlock(&child->mail_lock);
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
  mori_halt_others(false);
  mori_output_flush();
  fprintf(stderr, "crash in %s#%lld starting: %s\n", c->name, NUMBER(c), text);
  if (c->own->start_site != NULL) fprintf(stderr, "  at %s\n", c->own->start_site);
  fflush(stderr);
  mv why = crashed(text_value(text));
  free(text);
  end_life(c, why);
  mori_drop(why);
}

/* Starts `c`'s next life under `sup`, with the mailbox its last one left. A supervisor's own
   life takes its children again as it starts, here. */
static void restart(mori_proc *sup, mori_proc *c) {
  if (c->alive || c->finished) return;
  if (c->kind != P_ACTOR) broken("only an actor has a supervisor");
  free(c->own->cause);
  c->own->cause = NULL;
  enliven(c);
  c->own->sup = sup;
  c->own->sup_gen = sup->gen;
  if (c->own->made) {
    char *error = supervise(c, MORI_BLOCK(MORI_FIELDS(c->own->header)[0])->tag,
                            MORI_FIELDS(c->own->header)[1]);
    if (error != NULL) {
      crashed_starting(c, error);
      return;
    }
  }
  start_life(c);
}

/* The children a supervisor restarts when `child` crashes, in the order it lists them. They are kept
   for the caller, since the list may go before it is done with them. */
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
  for (uint32_t i = 0; i < count; i++) mori_proc_keep(again[i]);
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
  supervision *sv = sup->own->supervision;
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
        for (uint32_t i = 0; i < n; i++)
          give_up(again[i], again[i] == child ? e->reason : stopped());
      for (uint32_t i = 0; i < n; i++) mori_proc_let_go(again[i]);
      free(again);
    } else {
      give_up(child, e->reason);
      mori_output_flush();
      fprintf(stderr, "crash in %s#%lld: %s\n", sup->name, NUMBER(sup), TOO_MANY);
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
  mori_proc_keep(sup);
  mori_proc_keep(child);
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
    mori_proc_let_go(x->child);
    mori_proc_let_go(x->sup);
    mori_drop(x->reason);
    free(x);
  }
  run.restarting = false;
}

/* Puts `c`, which is among `me`'s children, in its care. Says whether that kept to the limit on
   restarts. */
static bool adopt(mori_proc *me, mori_proc *c) {
  if (c->alive) {
    c->own->sup = me;
    c->own->sup_gen = me->gen;
  } else if (note_restart(me->own->supervision)) restart(me, c);
  else return false;
  return true;
}

/* Puts `c` last among `sv`'s children, after dropping those that have finished if there is no more
   room. */
static void add_child(supervision *sv, mori_proc *c) {
  if (sv->count == sv->child_room) {
    uint32_t kept = 0;
    for (uint32_t i = 0; i < sv->count; i++)
      if (!sv->children[i]->finished) sv->children[kept++] = sv->children[i];
      else mori_proc_let_go(sv->children[i]);
    sv->count = kept;
    sv->child_room = kept < 4 ? 8 : 2 * kept;
    sv->children = realloc(sv->children, sv->child_room * sizeof *sv->children);
    if (sv->children == NULL) mori_crash(NULL, "out of memory");
  }
  mori_proc_keep(c);
  sv->children[sv->count++] = c;
}

/* Makes `me` a supervisor of the actors `children` names, by `strategy` (D0047). A child that
   has already crashed or stopped is restarted at once, and one that has finished is passed over
   (D0168). Every child is checked before any is taken, so a
   mistake leaves the others as they were. Gives why it cannot, as malloc'd text, or NULL. */
static char *supervise(mori_proc *me, int strategy, mv children) {
  uint32_t n = MORI_BLOCK(children)->n;
  for (uint32_t i = 0; i < n; i++) {
    mori_proc *c = PROC(MORI_FIELDS(children)[i]);
    if (supervised(c) && c->own->sup != me) {
      char *text;
      if (asprintf(&text, "%s#%lld already has a supervisor, %s#%lld", c->name, NUMBER(c),
                   c->own->sup->name, NUMBER(c->own->sup)) < 0)
        text = NULL;
      return text;
    }
  }
  supervision *sv = record(sizeof *sv);
  sv->strategy = strategy;
  sv->child_room = n ? n : 1;
  sv->children = record(sv->child_room * sizeof *sv->children);
  for (uint32_t i = 0; i < n; i++) {
    mori_proc *c = PROC(MORI_FIELDS(children)[i]);
    bool seen = c->finished;
    for (uint32_t j = 0; j < sv->count; j++) seen = seen || sv->children[j] == c;
    if (seen) continue;
    mori_proc_keep(c);
    sv->children[sv->count++] = c;
  }
  free_supervision(me->own->supervision);
  me->own->supervision = sv;
  for (uint32_t i = 0; i < sv->count; i++)
    if (!adopt(me, sv->children[i])) return strdup(TOO_MANY);
  return NULL;
}

/* The behavior tuple's fields: the actor's name, whether it takes `down`, whether it is kept
   on the main thread, its initializer, then each handler's message and code
   (Lower.behavior). */
enum { B_NAME, B_TAKES_DOWN, B_MAIN_THREAD, B_INIT, B_HANDLERS };

static mv find_handler(mori_proc *p, const char *message) {
  mv b = p->own->behavior;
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

/* After an actor's own code: whether it needs the lock, which it then takes. The lock is a safe
   point, where another process may end the actor's life. Without it, nothing can until the
   next one. */
static bool lock_after_code(bool needed) {
  bool locked = needed || !mori_sending();
  if (locked) mori_lock();
  return locked;
}

/* A new life's state, unless it is made already. */
static void make_state(mori_proc *p, bool *locked) {
  if (p->own->made) p->own->state = MORI_UNIT;
  else {
    mv init = MORI_FIELDS(p->own->behavior)[B_INIT], header = mori_shared(p->own->header);
    if (*locked) mori_unlock();
    mv state = mori_apply1(init, header);
    *locked = lock_after_code(false);
    p->own->state = state;
  }
  p->own->inited = true;
}

/* Runs `p`'s handler for the message `e`, to completion, and answers it. A life ended where it
   takes the lock still has the message, so its call fails. */
static void handle(mori_proc *p, envelope *e, bool *locked) {
  p->own->handling = e;
  mv code = handler_of(p, e->message);
  mv state = p->own->state, args = e->args, header = mori_shared(p->own->header), result;
  p->own->state = 0;
  e->args = MORI_UNIT;
  if (*locked) mori_unlock();
  mv pair = mori_apply3(code, state, header, args);
  take_pair(pair, &state, &result);
  *locked = lock_after_code(e->reply != 0 || p->own->finishing);
  p->own->state = state;
  p->own->handling = NULL;
  if (p->own->finishing) {
    /* Before the reply, so whoever has it never finds the actor alive. No other life ends with
       this one, so the other threads can go on. */
    p->finished = p->own->idle = true;
    end_life(p, finished());
  }
  answer(e->reply, REPLIED, result);
  free_envelope(e);
}

/* The actors that run on this stack, one after another (Life.serve). Each makes its state when
   its life begins, handles its messages in turn, and gives way to the next when it has none
   (D0138). */
_Noreturn static void serve(void) {
  bool locked = true;
  for (;;) {
    mori_proc *p = running();
    p->own->started = true;
    if (!p->own->inited) make_state(p, &locked);
    envelope *e = receive(p, &locked);
    /* Without a message the stack is another actor's by now, and `p` may be gone. */
    if (e == NULL) continue;
    handle(p, e, &locked);
    if (p->finished) mori_leave_life();
  }
}

/* Whether the end of a life that crashed can end others, through a link or a supervisor. */
static bool has_ties(const mori_proc *p) {
  return p->own->links != NULL || supervised(p) || p->own->supervision != NULL;
}

/* A job's process: it runs the job, and has finished when the job is done (D0178). No other life ends
   with this one, so the other threads go on. */
_Noreturn static void run_job(mori_proc *p) {
  mori_unlock();
  p->own->job->run(p->own->job_data);
  mori_lock();
  p->own->idle = true;
  if (p->alive) {
    p->finished = true;
    end_life(p, finished());
  }
  mori_leave_life();
}

_Noreturn void mori_proc_run(mori_proc *p) {
  p->own->started = true;
  switch (p->kind) {
  case P_MAIN:
    mori_unlock();
    mori_main_process();
  case P_JOB:
    run_job(p);
  default:
    serve();
  }
}

mori_proc *mori_job_new(const char *name, const mori_job *job, void *data) {
  bool took = mori_lock_once();
  mori_proc *p = new_proc(name);
  p->kind = P_JOB;
  p->own->job = job;
  p->own->job_data = data;
  mori_unlock_if(took);
  return p;
}

void mori_job_go(mori_proc *p) {
  bool took = mori_lock_once();
  start_life(p);
  mori_proc_let_go(p); /* its life keeps it now */
  mori_unlock_if(took);
}

static void begin_life(mori_proc *p) {
  enliven(p);
  p->own->started = false;
  p->own->idle = false;
  p->own->finishing = false;
  p->own->inited = false;
}

/* Starts a life of `p`, which runs once those ready before it have. */
static void start_life(mori_proc *p) {
  begin_life(p);
  mori_start_life(p);
}

/* {1 Crashes} */

bool mori_crash_heading(void) {
  mori_proc *p = running();
  if (p == NULL || p->kind == P_MAIN) return false;
  if (p->kind == P_JOB) p->own->job->heading(p->own->job_data);
  else if (p->own->handling != NULL)
    fprintf(stderr, "crash in %s#%lld handling %s: ", p->name, NUMBER(p),
            p->own->handling->message);
  else fprintf(stderr, "crash in %s#%lld starting: ", p->name, NUMBER(p));
  return true;
}

/* An actor's handler or a job crashed: its life ends, unless something ended it already while
   it ran, and it runs no more. A job has its say first, as its own code. The lock is held, and
   the other threads stop before the lives this one is tied to end. */
void mori_crashed(char *text, size_t len) {
  mori_proc *p = running();
  if (p == NULL || p->kind == P_MAIN) return;
  mv why = crashed(mori_string_new(text, len));
  free(text);
  if (p->kind == P_JOB && p->alive) {
    mori_unlock();
    p->own->job->crashed(p->own->job_data);
    mori_lock();
  }
  if (p->alive) {
    if (has_ties(p)) mori_halt_others(false);
    end_life(p, why);
  }
  mori_drop(why);
  mori_leave_life();
}

bool mori_main_ended(void) { return __atomic_load_n(&run.main_ended, __ATOMIC_ACQUIRE); }

/* A link ended the main process's life, and so the run: it crashes where the link was made. */
_Noreturn void mori_main_linked(void) {
  mori_proc *main = process_at(0);
  mori_output_flush();
  const char *cause = main->own->cause;
  fprintf(stderr, "crash: %s\n", cause != NULL ? cause : "linked to an actor");
  if (main->own->cause_site != NULL) fprintf(stderr, "  at %s\n", main->own->cause_site);
  fflush(stderr);
  _exit(mori_output_finish(101));
}

/* {1 Spawning and sending} */

/* A spawn needs no lock while no thread stops the others, as a cast does not: nothing knows of
   the process before it is ready (D0138). */
mv mori_p_spawn(mv behavior, mv header) {
  mori_proc *p = new_proc(mori_text(MORI_FIELDS(behavior)[B_NAME]));
  p->own->behavior = mori_shared(behavior);
  p->pinned = MORI_FIELDS(behavior)[B_MAIN_THREAD] == MORI_TRUE;
  p->own->header = mori_move(header, p->place);
  if (!p->pinned && mori_spawning()) {
    begin_life(p);
    mori_ready_unlocked(p, p->gen);
  } else {
    mori_lock();
    start_life(p);
    mori_unlock();
  }
  return MORI_VALUE(&p->ref);
}

static envelope *envelope_of(mori_proc *to, mv message, mv args, mv reply) {
  envelope *e = record(sizeof *e);
  e->message = mori_text(message);
  e->args = mori_move(args, to->place);
  e->reply = reply;
  return e;
}

/* A cast to an actor that has ended is dropped (D0081). One to an actor that is not kept on
   the main thread takes only the actor's mailbox lock while it may (D0117): its arguments move
   to the actor's heap before the sender knows the actor is alive, and are freed there if it
   is not. */
mv mori_p_cast(mv target, mv message, mv args) {
  mori_proc *p = PROC(target);
  if (!p->pinned && mori_sending()) {
    envelope *e = envelope_of(p, message, args, 0);
    mori_spin_lock(&p->mail_lock);
    bool alive = p->alive, wake = alive && post(p, e);
    uint32_t gen = p->gen;
    mori_spin_unlock(&p->mail_lock);
    if (wake) mori_ready_unlocked(p, gen);
    if (!alive) {
      uint32_t was = in_heap_of(p);
      free_envelope(e);
      mori_owner = was;
    }
    return MORI_UNIT;
  }
  mori_lock();
  if (p->alive) deliver(p, envelope_of(p, message, args, 0));
  else mori_drop(args);
  mori_unlock();
  return MORI_UNIT;
}

/* Ends the running actor's life once its handler returns (D0168). */
mv mori_p_finish(void) {
  running()->own->finishing = true;
  return MORI_UNIT;
}

/* Why a call to `p`, which has ended, fails: with Stopped, unless it finished. */
static mv gone(const mori_proc *p) { return p->finished ? finished() : stopped(); }

/* A call's task. One to an actor that has ended fails at once. */
static mv send_call(mv target, mv message, mv args, mv limit) {
  mori_proc *p = PROC(target);
  mv task = new_task(p, mori_text(message), limit);
  if (p->alive) deliver(p, envelope_of(p, message, args, mori_shared(task)));
  else {
    mori_drop(args);
    TASK(task)->answer = FAILED;
    TASK(task)->value = call_error_ended(gone(p));
  }
  return task;
}

mv mori_p_call(mv target, mv message, mv args, mv limit, const char *site) {
  mori_c_no_wait(site);
  mori_lock();
  mv task = send_call(target, message, args, limit);
  await_task(task);
  mv v = result_of(task, site);
  mori_unlock();
  return v;
}

mv mori_p_try_call(mv target, mv message, mv args, mv limit) {
  mori_lock();
  mv task = send_call(target, message, args, limit);
  await_task(task);
  mori_task *t = TASK(task);
  mv v = t->answer == REPLIED ? mori_ok(answer_of(t)) : mori_err(answer_of(t));
  mori_drop(task);
  mori_unlock();
  return v;
}

mv mori_p_async(mv target, mv message, mv args, mv limit) {
  mori_lock();
  mv task = send_call(target, message, args, limit);
  mori_unlock();
  return task;
}

mv mori_p_task_await(mv task, const char *site) {
  mori_c_no_wait(site);
  mori_lock();
  await_task(task);
  mv v = result_of(mori_shared(task), site);
  mori_unlock();
  return v;
}

/* In the tasks' order, whatever order their replies came in. */
mv mori_p_task_await_all(mv tasks, const char *site) {
  mori_c_no_wait(site);
  uint32_t n = MORI_BLOCK(tasks)->n;
  mv results = mori_list_new(n);
  mori_lock();
  for (uint32_t i = 0; i < n; i++) {
    mv task = MORI_FIELDS(tasks)[i];
    await_task(task);
    mori_list_fill(results, i, result_of(mori_shared(task), site));
  }
  mori_unlock();
  return results;
}

/* {1 Links, monitors and supervisors} */

/* Ties the running process's life to that of the actor `target` names (D0047). `place` is where,
   as a link's crash report says it. Linking to an actor that has crashed or stopped crashes at
   once. One that has finished leaves nothing to link to. */
mv mori_p_link(mv target, mv place, const char *site) {
  mori_lock();
  mori_proc *me = running(), *p = PROC(target);
  if (p->finished) {
    mori_unlock();
    return mori_shared(target);
  }
  if (!p->alive) {
    mori_buffer b = {0};
    char head[160];
    int len = snprintf(head, sizeof head, "cannot link to %s#%lld, which has already ended: ",
                       p->name, NUMBER(p));
    mori_buffer_add(&b, head, (size_t)len);
    reason_text(&b, p->own->reason);
    mori_crash_owned(site, b.data, b.len);
  }
  if (p != me) {
    add_link(me, p, mori_text(place));
    add_link(p, me, mori_text(place));
  }
  mori_unlock();
  return mori_shared(target);
}

/* Forgets the monitors on `p` whose watchers' lives are over. */
static void drop_past_watchers(mori_proc *p) {
  uint32_t kept = 0;
  for (uint32_t i = 0; i < p->own->watchers; i++) {
    monitor *m = &run.monitors[p->own->watched_by[i]];
    if (m->watcher->gen == m->watcher_gen) p->own->watched_by[kept++] = p->own->watched_by[i];
    else deactivate(m);
  }
  p->own->watchers = kept;
}

/* Asks for `down` when the actor `target` names ends, and gives the monitor. The running
   process must be an actor that handles `down` as the runtime sends it. One that has already
   ended is reported at once. */
mv mori_p_monitor(mv target, const char *site) {
  mori_lock();
  mori_proc *me = running();
  if (me->own->behavior == 0)
    mori_crash(site, "the main program takes no messages, so it cannot monitor an actor");
  if (MORI_FIELDS(me->own->behavior)[B_TAKES_DOWN] != MORI_TRUE) {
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
  mori_proc_keep(me);
  mori_proc *p = PROC(target);
  if (p->alive) {
    m->watched = p;
    if (p->own->watchers == p->own->watch_room) {
      /* The lives that watch it come and go too, so those that are over make room first. */
      drop_past_watchers(p);
      p->own->watch_room = p->own->watchers < 2 ? 4 : 2 * p->own->watchers;
      p->own->watched_by =
          realloc(p->own->watched_by, p->own->watch_room * sizeof *p->own->watched_by);
      if (p->own->watched_by == NULL) mori_crash(NULL, "out of memory");
    }
    p->own->watched_by[p->own->watchers++] = id;
  } else down(p->finished ? finished() : p->own->reason, id);
  mv made = monitor_value(id, me);
  mori_unlock();
  return made;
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
  mori_lock();
  uint32_t id = (uint32_t)MONITOR(mon)->number;
  monitor *m = &run.monitors[id];
  if (m->active) {
    mori_proc *p = m->watched;
    if (p != NULL) {
      uint32_t kept = 0;
      for (uint32_t i = 0; i < p->own->watchers; i++)
        if (p->own->watched_by[i] != id) p->own->watched_by[kept++] = p->own->watched_by[i];
      p->own->watchers = kept;
    }
    deactivate(m);
  }
  mori_proc *w = find(MONITOR(mon)->watcher, MONITOR(mon)->watcher_number);
  if (w == NULL || w->own == NULL) {
    if (w != NULL) mori_proc_let_go(w);
    mori_unlock();
    return MORI_UNIT;
  }
  envelope *taken = NULL;
  mori_spin_lock(&w->mail_lock);
  w->own->mail_last = NULL;
  for (envelope **e = &w->own->mail; *e != NULL;) {
    envelope *x = *e;
    if (is_down(x, id)) {
      *e = x->next;
      x->next = taken;
      taken = x;
    } else {
      w->own->mail_last = x;
      e = &x->next;
    }
  }
  mori_spin_unlock(&w->mail_lock);
  uint32_t was = in_heap_of(w);
  free_envelopes(taken);
  mori_owner = was;
  mori_proc_let_go(w);
  mori_unlock();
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
  mori_lock();
  supervision *sv = running()->own->supervision;
  if (sv == NULL) broken("the running process supervises nothing");
  uint32_t restarts = sv->restarts;
  mori_unlock();
  return mori_tuple2(state, mori_int(restarts));
}

/* What Supervisor.start makes: its state is the runtime's, made by the process that starts it,
   so it has no initializer (D0084). */
static mv supervisor_behavior(void) {
  if (run.supervisor_behavior == 0) {
    mv b = mori_make(MK_TUPLE, 0, B_HANDLERS + 2);
    MORI_FIELDS(b)[B_NAME] = text_value("Supervisor");
    MORI_FIELDS(b)[B_TAKES_DOWN] = MORI_FALSE;
    MORI_FIELDS(b)[B_MAIN_THREAD] = MORI_FALSE;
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
  mori_lock();
  mv b = supervisor_behavior();
  mori_proc *p = new_proc(mori_text(MORI_FIELDS(b)[B_NAME]));
  p->own->behavior = mori_shared(b);
  p->own->header = mori_move(mori_tuple2(mori_shared(strategy), mori_shared(children)), p->place);
  p->own->start_site = site;
  p->own->made = true;
  enliven(p);
  char *error = supervise(p, MORI_BLOCK(strategy)->tag, children);
  if (error != NULL) {
    /* The children it took already may be running on the other threads. */
    mori_halt_others(false);
    mv why = crashed(text_value(error));
    close_life(p, why, false);
    mori_drop(why);
    mori_proc_let_go(p);
    mori_crash_owned(site, error, strlen(error));
  }
  start_life(p);
  mori_unlock();
  return MORI_VALUE(&p->ref);
}

/* What `spawn Supervisor()` makes, a supervisor of nothing, unless Supervisor.add was called
   before it ran. */
static void supervise_nothing(mori_proc *p) {
  if (p->own->supervision != NULL) return;
  mv none = mori_list_new(0);
  free(supervise(p, ONE_FOR_ONE, none));
  mori_drop(none);
}

/* Puts the actor `child` names last among the children of the supervisor `to` names, from the
   caller's process (D0168). One that has crashed already is restarted at once, and one that has
   finished is passed over. */
mv mori_p_supervisor_add(mv child, mv to, const char *site) {
  mori_lock();
  mori_proc *c = PROC(child), *sup = PROC(to);
  if (!sup->alive) {
    mori_buffer b = {0};
    char head[160];
    int len = snprintf(head, sizeof head, "cannot add a child to %s#%lld, which has already ended: ",
                       sup->name, NUMBER(sup));
    mori_buffer_add(&b, head, (size_t)len);
    reason_text(&b, sup->own->reason);
    mori_crash_owned(site, b.data, b.len);
  }
  supervise_nothing(sup);
  if (supervised(c) && c->own->sup != sup)
    mori_crash(site, "%s#%lld already has a supervisor, %s#%lld", c->name, NUMBER(c),
               c->own->sup->name, NUMBER(c->own->sup));
  if (!c->finished && !supervised(c)) {
    for (mori_proc *p = sup; p != NULL; p = supervised(p) ? p->own->sup : NULL)
      if (p == c)
        mori_crash(site, "%s#%lld cannot be in its own care, through %s#%lld", c->name,
                   NUMBER(c), sup->name, NUMBER(sup));
    add_child(sup->own->supervision, c);
    if (!adopt(sup, c)) mori_crash(site, "%s", TOO_MANY);
  }
  mori_unlock();
  return mori_shared(child);
}

/* `spawn Supervisor()` makes a supervisor of nothing. */
mv mori_p_supervisor_init(void) {
  mori_lock();
  supervise_nothing(running());
  mori_unlock();
  return MORI_UNIT;
}

mv mori_p_supervisor_restarts(mv state) {
  (void)state;
  mori_lock();
  supervision *sv = running()->own->supervision;
  if (sv == NULL) broken("the running process supervises nothing");
  uint32_t restarts = sv->restarts;
  mori_unlock();
  return mori_int(restarts);
}

/* {1 Time} */

/* Waits `ns` nanoseconds on the run's clock, while the others run. */
void mori_sleep(int64_t ns) {
  if (ns <= 0) return;
  mori_output_send();
  mori_lock();
  mori_timer_wake(mori_run_clock() + ns);
  mori_suspend();
  mori_unlock();
}

static int64_t add_checked(int64_t a, int64_t b, const char *site) {
  int64_t r;
  if (__builtin_add_overflow(a, b, &r)) mori_crash(site, "integer overflow");
  return r;
}

/* A manual clock's time, which its owner moves while others read it. */
static int64_t manual_now(const mori_manual *m) { return __atomic_load_n(&m->now, __ATOMIC_RELAXED); }

static void free_sleeper(sleeper *z) {
  mori_proc_let_go(z->p);
  mori_drop(z->clock);
  free(z);
}

/* Waits until the manual clock reaches `ns` past where it is now, which only another process
   can make it do. */
void mori_manual_sleep(mv clock, int64_t ns, const char *site) {
  mori_manual *m = (mori_manual *)(uintptr_t)clock;
  mori_lock();
  int64_t until = add_checked(m->now, ns > 0 ? ns : 0, site);
  if (m->now >= until) {
    mori_unlock();
    return;
  }
  mori_proc *me = running();
  sleeper *z = record(sizeof *z);
  z->clock = mori_shared(clock);
  z->until = until;
  z->p = me;
  mori_proc_keep(me);
  z->gen = me->gen;
  if (run.last_sleeper != NULL) run.last_sleeper->next = z;
  else run.sleepers = z;
  run.last_sleeper = z;
  mori_suspend();
  if (run.stuck && me->place == 0)
    mori_crash(site, "this sleep never ends: it waits for a manual clock to move, and every "
                     "process that could move it is waiting too");
  mori_unlock();
}

/* A manual clock starts at its zero, and moves only when `advance` moves it. Every process
   that has it shares it, so its count is atomic. */
mv mori_p_manual_clock_init(void) {
  mori_manual *m = mori_alloc(sizeof *m);
  m->h = (mori_block){-1, MK_HANDLE, 0, MH_MANUAL, 0, 0};
  m->now = 0;
  return MORI_VALUE(m);
}

mv mori_p_manual_clock_now(mv clock) {
  return mori_instant(manual_now((mori_manual *)(uintptr_t)clock));
}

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
  mori_lock();
  int64_t now = add_checked(m->now, ns, site);
  __atomic_store_n(&m->now, now, __ATOMIC_RELAXED);
  sleeper **z = &run.sleepers;
  run.last_sleeper = NULL;
  while (*z != NULL) {
    sleeper *x = *z;
    if (x->clock == clock && x->until <= now) {
      *z = x->next;
      mori_ready(x->p, x->gen);
      free_sleeper(x);
    } else {
      run.last_sleeper = x;
      z = &x->next;
    }
  }
  mori_unlock();
  return mori_instant(now);
}

/* Whether nothing can happen any more but the main process's sleep on a manual clock, which
   then crashes where it sleeps. */
bool mori_main_stuck(void) {
  for (sleeper *z = run.sleepers; z != NULL; z = z->next)
    if (z->p->place == 0) {
      run.stuck = true;
      return true;
    }
  return false;
}

/* {1 Starting and finishing} */

_Noreturn void mori_procs_start(void) {
  mori_proc *main = new_proc("main");
  main->kind = P_MAIN;
  enliven(main);
  mori_sched_start(main);
}

/* What the processes hold when the main process returns, which ends the run, once the other
   threads have stopped for good. Each process's own values go, but not those on the stack of
   one in the middle of a handler. Says whether any life's frames were abandoned, there or
   before. */
bool mori_procs_finish(void) {
  if (!mori_locked()) mori_lock();
  mori_halt_others(true);
  mori_owner = MORI_RUNTIME;
  for (uint32_t i = 0; i < proc_count(); i++) {
    mori_proc *p = process_at(i);
    if (p == NULL || p->own == NULL) continue;
    if (holds_frames(p)) abandoned_frames = p->abandoned = true;
#ifdef MORI_ASAN
    void *from;
    size_t size;
    if (mori_stack_used(p, &from, &size)) __lsan_register_root_region(from, size);
#endif
#ifdef MORI_CHECK_LEAKS
    mori_proc_keep(p);
    for (envelope *e = p->own->mail, *next; e != NULL; e = next) {
      next = e->next;
      free_envelope(e);
    }
    if (p->own->handling != NULL) free_envelope(p->own->handling);
    if (p->own->state != 0) mori_drop(p->own->state);
    mori_drop(p->own->header);
    if (p->own->behavior != 0) mori_drop(p->own->behavior);
    if (p->own->reason != 0) mori_drop(p->own->reason);
    p->own->mail = p->own->handling = NULL;
    p->own->state = 0;
    p->own->header = MORI_UNIT;
    p->own->behavior = 0;
    p->own->reason = 0;
    free_links(p->own->links);
    free_supervision(p->own->supervision);
    p->own->links = NULL;
    p->own->supervision = NULL;
    mori_proc_let_go(p);
#endif
  }
#ifdef MORI_CHECK_LEAKS
  mori_timers_free();
  while (run.sleepers != NULL) {
    sleeper *z = run.sleepers;
    run.sleepers = z->next;
    free_sleeper(z);
  }
  /* Last, since what the processes held may have held tasks. */
  for (uint32_t i = 0; i < proc_count(); i++) {
    mori_proc *p = process_at(i);
    if (p != NULL) free_orphans(p);
  }
  for (uint32_t id = 1; id < run.next_monitor; id++) deactivate(&run.monitors[id]);
#endif
  return abandoned_frames;
}

bool mori_proc_excused(uint32_t heap) {
  mori_proc *p = heap < proc_count() ? process_at(heap) : NULL;
  return p != NULL && p->abandoned;
}

#ifdef MORI_CHECK_LEAKS
int64_t mori_procs_kept(void) {
  int64_t n = 0;
  for (uint32_t i = 0; i < proc_count(); i++) {
    const mori_proc *p = process_at(i);
    n += p != NULL && p->finished;
  }
  return n;
}
#endif

void mori_proc_label(uint32_t heap, char *out, size_t size) {
  const mori_proc *p = heap < proc_count() ? process_at(heap) : NULL;
  if (heap == MORI_RUNTIME) snprintf(out, size, "the runtime");
  else if (heap == MORI_SHARED) snprintf(out, size, "the shared heap");
  else if (heap == 0) snprintf(out, size, "the main program");
  else if (p == NULL) snprintf(out, size, "a process that is gone");
  else snprintf(out, size, "%s#%lld", p->name, NUMBER(p));
}
