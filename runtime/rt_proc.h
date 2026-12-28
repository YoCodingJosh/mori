/* Copyright 2026 Josh Kennedy
   SPDX-License-Identifier: Apache-2.0 */

/* What a process is, shared by the actors (rt_proc.c) and the scheduler that runs them
   (rt_sched.c). Generated code sees neither. */

#ifndef MORI_RT_PROC_H
#define MORI_RT_PROC_H

#include "rt_internal.h"

/* A message in a mailbox: its handler's name, its arguments as a tuple, or () when it has none,
   and the reply a call waits for. */
typedef struct envelope {
  struct envelope *next;
  const char *message;
  mv args;
  mv reply; /* a Task, or 0 for a cast */
} envelope;

/* A stack: a region of MORI_REGION bytes, aligned to its size, with a guard page at the bottom
   and, at the top, the process's mori_here_t, with this record below it. Frames go between.
   Only the pages a process touches take memory. */
typedef struct mori_stack {
  struct mori_stack *next; /* in the pool of stacks nobody uses */
  char *base;
  mori_here_t *here;
  void *fiber; /* ThreadSanitizer's record of it */
} mori_stack;

/* The main process, an actor, or a job of the runtime's own (rt_internal.h). */
enum { P_MAIN, P_ACTOR, P_JOB };

/* {1 Spinning}

   A lock any thread holds for a few instructions: a process's mailbox, a thread's queue of
   ready processes. A thread that waits for one long, because the holder's thread is not
   running, lets the system run another. */

typedef struct {
  int held;
} mori_spin;

static inline void mori_relax(void) {
#if defined(__x86_64__)
  __builtin_ia32_pause();
#elif defined(__aarch64__)
  __asm__ __volatile__("yield");
#endif
}

void mori_spin_wait(mori_spin *l);

static inline void mori_spin_lock(mori_spin *l) {
  if (__atomic_exchange_n(&l->held, 1, __ATOMIC_ACQUIRE)) mori_spin_wait(l);
}

static inline void mori_spin_unlock(mori_spin *l) {
  __atomic_store_n(&l->held, 0, __ATOMIC_RELEASE);
}

/* What a process has while it may still run: freed once an actor finishes (D0168) or a job is
   done, since neither has another life. */
typedef struct mori_own {
  mv behavior;         /* an actor's tuple (Lower.behavior), or 0 */
  const mori_job *job; /* a job's, with what it is given */
  void *job_data;
  struct mori_socket *sockets; /* those its life holds (rt_poll.c) */
  mv header;
  mv state; /* 0 while a handler has it, and once the life ends */
  /* Its mailbox, and whether it waits for a message, which senders on other threads change
     under mail_lock. */
  envelope *mail, *mail_last;
  envelope *handling; /* the message its handler is running for */
  bool receiving; /* waits for a message, and will run when one comes: atomic */
  bool started;   /* its life has begun to run */
  bool inited;    /* its life has its state, so a fresh stack goes straight to its mail */
  bool idle;      /* between messages, so its stack holds nothing */
  bool awaiting;  /* among those waiting for a call's reply */
  bool finishing; /* its life ends once its handler returns (D0168) */
  bool made;      /* a supervisor's state is made by the process that starts it (D0084) */
  /* Its stack, while it has one: from when it first runs, but for an actor between messages,
     which goes on on another when it next runs (rt_sched.c). */
  mori_stack *stack;
  void *sp; /* where it stopped, while it is not running */
  /* Its life's ties (D0047): the links it has made or been given, newest first; the
     supervisor that restarts it, in that one's life; its own children, if it supervises; and
     the monitors on it, by number, oldest first. */
  struct tie *links;
  uint32_t nlinks, link_room;
  struct mori_proc *sup;
  uint32_t sup_gen;
  struct supervision *supervision;
  uint32_t *watched_by;
  uint32_t watchers, watch_room;
  mv reason;              /* how its last life ended, once one has */
  char *cause;            /* when a link ended its life: why, as its crash says */
  const char *cause_site; /* and where the link was made */
  const char *start_site; /* where Supervisor.start was called, for a supervisor */
} mori_own;

/* A process. This much of it stays while anything can name it (D0177), so it is kept small.

   Its Ref is a shared block, whose count says how many keep the record: each Ref a program has,
   its life, and whatever of the runtime's can outlast that life: a sleeper, a link's end, a
   supervisor's list, a monitor's watcher, a call's caller and a blocking C call. Three more come and
   go with every message or call, so they count only once the life has ended before them, which
   close_life sees to: its timers, its place among those waiting for a reply, and its entry in a
   queue of ready processes. */
struct mori_proc {
  mori_block ref; /* its Ref, whose `n` and `cap` are its number (rt_proc.c) */
  uint32_t place; /* in the table of processes. It names the process's heap too. Another process
                     has it once this one's record is freed */
  uint32_t gen; /* which life it is in */
  uint32_t timers; /* timers still on the scheduler's list, under the runtime's lock */
  /* Its life sets `alive` and `gen` under this lock, so a sender holding it sees both as they
     are, and may use `own` if it is alive. */
  mori_spin mail_lock;
  uint8_t kind;
  bool alive;
  bool finished;  /* it ended itself, and never lives again */
  bool pinned;    /* an actor kept on the main thread, with its C calls (D0115) */
  bool abandoned; /* a life of it ended, or the run did, with frames on its stack */
  bool queued;    /* its life is in a queue of ready processes, or was taken from one to run */
  bool timed;     /* its timers keep it, since a life that set some has ended */
  /* Its thread is switching away from it, and no other thread may run it until that is
     done: atomic. A process sets it before anything can make it ready without the lock. */
  bool switching;
  const char *name;       /* its actor's, its job's, or "main" */
  struct mori_worker *on; /* the thread running it, if one is: atomic */
  /* Tasks whose last reference went in another process while their replies were in its heap,
     for it to free (rt_proc.c). */
  struct mori_block *orphans;
  mori_own *own; /* NULL once it can have no other life */
};

/* About 80 bytes with malloc's own, for each actor that has finished and still has a Ref. */
_Static_assert(sizeof(mori_proc) <= 72, "a finished process keeps a small record");

#define PROC(v) ((mori_proc *)(uintptr_t)(v))

/* A broken invariant of the runtime's own, which no program can cause. */
_Noreturn void mori_broken(const char *fmt, ...);
/* A runtime record, zeroed: not a block, so not counted. */
void *mori_record(size_t size);

/* {1 The scheduler} (rt_sched.c)

   Each process runs on a stack of its own, and a few instructions of assembly switch from one
   to the next. A process that waits picks the next ready one itself; when none is, it goes to
   the thread's own stack, where the scheduler waits for a timer or a socket. */

/* How many calls and loop steps a process makes before it lets the others run (Proc.slice). */
#define MORI_SLICE 2000

/* Starts the run on this thread: `main` runs on a stack of its own, as each thread's scheduler
   does. The other threads start once a second process does. */
_Noreturn void mori_sched_start(mori_proc *main);
/* Life `gen` of `p` runs once those ready before it have. */
void mori_ready(mori_proc *p, uint32_t gen);
/* Lets the others run until something makes the running process ready. */
void mori_suspend(void);
/* The running actor waits for its next message, and gives up its stack, which holds nothing it
   needs: it has set `switching` and can be found by whoever sends to it. Returns with another
   actor running on the stack, or the same one again, holding the lock if this one did. */
void mori_give_way(void);

/* {2 Without the lock}

   A cast, and an actor's wait for its next message, run without the runtime's lock while
   no thread stops the others (D0117). mori_sending says a process may send so; mori_waiting
   says it may also wait so, since no timer is due, no socket waits and the run goes on. */
bool mori_sending(void);
bool mori_waiting(void);
/* Whether a process may start a life of another so, which takes the lock until every scheduler
   thread runs. */
bool mori_spawning(void);
/* As mori_ready, without the lock, for a process that is not kept on the main thread. */
void mori_ready_unlocked(mori_proc *p, uint32_t gen);

static inline void mori_begin_switch(mori_proc *p) {
  __atomic_store_n(&p->switching, true, __ATOMIC_RELAXED);
}

static inline void mori_end_switch(mori_proc *p) {
  __atomic_store_n(&p->switching, false, __ATOMIC_RELEASE);
}
/* Leaves the running process's ended life for good, which no longer keeps its record. */
_Noreturn void mori_leave_life(void);
/* Stops every thread but this one, at its next safe point: a slice's end or a call into the
   runtime, where it waits for the lock this thread holds. Once it is stopped, no process's own
   code runs anywhere else until this thread lets go of the lock. With `ending`, the threads
   never go on, since the run ends. */
void mori_halt_others(bool ending);
/* Whether C is calling `p`'s code (D0121). The lock is held, and `p` is stopped or running this. */
bool mori_called_from_c(const mori_proc *p);
/* Starts a life of `p`, which gets a stack when it first runs, and with the first of them the
   other threads. */
void mori_start_life(mori_proc *p);
/* `p`'s life has ended, and its stack goes: now, or once another process runs if a thread is
   running `p`. Says whether one is: mori_leave_life then lets go of `p` for its life. */
bool mori_drop_stack(mori_proc *p);

/* Timers on the run's clock, for the running process's life. One holds a task, which times
   out when it fires; the other makes the process ready. Cancelling one that has fired does
   nothing. */
uint64_t mori_timer_task(int64_t at, mv task);
uint64_t mori_timer_wake(int64_t at);
void mori_timer_cancel(uint64_t id);
/* The process changed generation, so its outstanding timers have gone stale. */
void mori_timers_end(mori_proc *p);
/* Frees every timer, as the run ends with leak checks on. */
void mori_timers_free(void);
/* The part of `p`'s stack its frames hold, from where it stopped, when it has a stack and no
   thread runs it. */
bool mori_stack_used(const mori_proc *p, void **from, size_t *size);

/* What rt_proc.c gives the scheduler: what a fresh stack runs, what a process does each time it
   arrives on a thread, what a timed-out task does, and what the run does once nothing can
   happen: whether the main process waits on a manual clock, which then crashes where it
   sleeps, and the end of a run whose main process a link ended. */
_Noreturn void mori_proc_run(mori_proc *p);
void mori_proc_arrived(mori_proc *p);
void mori_task_timed_out(mv task);
bool mori_main_stuck(void);
bool mori_main_ended(void);
_Noreturn void mori_main_linked(void);

#endif
