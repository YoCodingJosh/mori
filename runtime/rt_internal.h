/* Copyright 2026 Josh Kennedy
   SPDX-License-Identifier: Apache-2.0 */

/* What the runtime's files share with each other but not with generated code. */

#ifndef MORI_RT_INTERNAL_H
#define MORI_RT_INTERNAL_H

#include "mori.h"

/* Whether AddressSanitizer is on, as gcc and clang each say it. */
#if defined(__SANITIZE_ADDRESS__)
#define MORI_ASAN 1
#elif defined(__has_feature)
#if __has_feature(address_sanitizer)
#define MORI_ASAN 1
#endif
#endif

void *mori_alloc(size_t size);
void *mori_grow(void *p, size_t size);
/* A list block with room for `size` bytes, where it was or moved. */
mori_block *mori_grow_block(mori_block *b, size_t size);

/* {1 Owners} (mori.h, rt_core.c, rt_move.c)

   Under MORI_CHECK_LEAKS a block's owner comes before it, and each owner's live blocks are
   counted. Elsewhere these do nothing. */

/* The owner a leak check writes for a block that processes share, whose count is atomic. */
#define MORI_SHARED (UINT32_MAX - 1)

/* `b` joins `to`'s heap. */
void mori_adopt(mori_block *b, uint32_t to);
/* `b`, in the running process's heap, is shared from now on, with one more reference: the
   one that goes to another process. */
void mori_make_shared(mori_block *b);
/* `b` is static from now on: it is no longer counted, and never freed. */
void mori_uncount(mori_block *b);
/* The process whose heap `b` is in, or MORI_RUNTIME when owners are not written. */
uint32_t mori_block_owner(const mori_block *b);

/* `v`, in `to`'s heap: blocks the sender held alone move, and the rest are copied, but for a
   long String or Bytes, which becomes shared. A Task and a capability cross as they are.
   Consumes `v`, which is in the running process's heap. */
mv mori_move(mv v, uint32_t to);
/* A copy of `v` in `to`'s heap, which reads `v` without counting it, whoever's heap it is in. */
mv mori_copy(mv v, uint32_t to);
/* Makes `v` static, so any process may read it uncounted: what a constant computes. */
void mori_freeze(mv v);

/* Whether a leak check excuses what is left in `heap`: its process abandoned frames (rt_proc.c). */
bool mori_proc_excused(uint32_t heap);
/* The name and number of `heap`'s process, as crash reports write them, into `out`. */
void mori_proc_label(uint32_t heap, char *out, size_t size);

/* A Monitor: its number, from 1, and its watcher's process (rt_proc.c). */
typedef struct {
  mori_block h;
  int64_t number;
  uint32_t watcher; /* its place in the table, and its number (rt_proc.c) */
  int64_t watcher_number;
} mori_monitor;

/* The words to walk, skipping the removed prefix but including placeholders for holes. */
mv *mori_map_pairs(mv v, uint32_t *n);
/* A map with `v`'s entries, which are not counted again: the caller gives them their counts. */
mv mori_map_clone(mv v);

int mori_argc(void);
char **mori_argv(void);
/* Makes the static one-character strings, before any process runs (rt_text.c). */
void mori_text_start(void);

/* A unary constructor takes ownership of its field. In Result, Ok is first. */
static inline mv mori_con1(uint16_t tag, mv x) {
  mv v = mori_make(MK_CON, tag, 1);
  MORI_FIELDS(v)[0] = x;
  return v;
}
static inline mv mori_ok(mv x) { return mori_con1(0, x); }
static inline mv mori_err(mv x) { return mori_con1(1, x); }

/* Set only when the producer already knows the scalar count equals the byte count. */
#define MORI_ASCII 1

/* A string's text, or the text a crash shows for a value that should have been one. */
static inline const char *mori_text(mv s) { return MORI_STRING(s)->data; }
static inline size_t mori_text_len(mv s) { return MORI_STRING(s)->len; }

/* A short result that cannot escape its frame can have a literal's count of zero. */
static inline mv mori_text_alloc(size_t len, mori_short_string *local) {
  if (!local || len >= sizeof local->data) return mori_string_alloc(len);
  local->h = (mori_block){0, MK_STRING, 0, 0, 0, 0};
  local->len = len;
  local->data[len] = 0;
  return MORI_VALUE(local);
}

/* Says, as a crash, that a primitive met a value of a kind it does not take. The checker
   rules this out, so reaching it is a bug in the compiler. */
_Noreturn void mori_wrong(const char *expected, mv v);

/* What the system's message for its error `e` says, as a clause: "connection refused". It comes
   from malloc, and is the caller's to free (rt_io.c). */
char *mori_system_reason(int e);

/* What the program has printed is sent before a process waits for input, a clock or a socket, and
   before every process waits (D0169). Sending can block, so not with the runtime's lock held
   (rt_text.c). */
bool mori_output_unsent(void);
void mori_output_send(void);
/* Makes a write to a closed socket fail with EPIPE, rather than end the program. One to standard
   output still ends it, unless the program was started with SIGPIPE ignored. */
void mori_ignore_sigpipe(void);
/* Sends all of it at once, as before a report on standard error. */
void mori_output_flush(void);
/* Ends a run that would exit with `code`: gives the code to exit with, and reports output that
   could not be written (D0176). */
int mori_output_finish(int code);

/* Time (rt_time.c): a Duration or an Instant made from nanoseconds, the nanoseconds either
   holds, a Duration's text, and the run's clock, in nanoseconds since mori_clock_start. */
mv mori_duration(int64_t ns);
mv mori_instant(int64_t ns);
int64_t mori_nanoseconds(mv v);
mv mori_duration_show(int64_t ns);
void mori_clock_start(void);
int64_t mori_run_clock(void);

/* Crashes with `text`, which the crash takes: it came from malloc and is `len` bytes long. */
_Noreturn void mori_crash_owned(const char *site, char *text, size_t len);

/* Callbacks from C (rt_callback.c, D0121). A crash in one jumps back to C rather than ending the
   process's life there, a wait in one crashes, and a yield does nothing. */
void mori_c_catch(const char *site, char *text, size_t len);
void mori_c_no_wait(const char *site);
bool mori_c_in_callback(void);

/* Processes (rt_proc.c). A crash in an actor names it and what it was doing, then ends its life
   rather than the program: mori_crash_heading writes "crash in Name#n handling m: " and says
   whether it did, and mori_crashed ends the life, taking `text`, and returns only in the main
   process. */
bool mori_crash_heading(void);
void mori_crashed(char *text, size_t len);

/* {1 Threads} (rt_sched.c, D0111)

   Processes run on several threads, and the runtime's lock guards everything processes share:
   mailboxes, lives, tasks, timers and sockets. A process holds it only inside the runtime,
   never while its own code runs, and switching to another process keeps it, so the process
   switched to goes on holding it. The functions in this file take it themselves unless they
   say they need it held. */
void mori_lock(void);
void mori_unlock(void);
/* Whether this thread holds the runtime's lock. */
bool mori_locked(void);
/* Takes the lock unless this thread holds it, and says whether it took it, for functions
   called both from the runtime and from a process's own code. */
bool mori_lock_once(void);
void mori_unlock_if(bool took);
/* Something new waits on the poller or the clock: a thread at home keeps time for it. */
void mori_sched_poke(void);
/* As a crash starts: takes the lock unless this thread holds it, and when the crash ends the
   program, stops the other threads first. */
void mori_crash_begin(void);
/* Lets the other processes run for a while, as one waiting for another's work does. */
void mori_pause(void);
typedef struct mori_proc mori_proc;
/* The running process, with its heap and life, or NULL with the main process's before any runs. */
mori_proc *mori_life(uint32_t *heap, uint32_t *gen);
/* Whether life `gen` of the process whose heap is `heap` has yet to end. */
bool mori_life_goes_on(uint32_t heap, uint32_t gen);
/* The main process's code: the program, then the end of the run (rt_core.c). */
_Noreturn void mori_main_process(void);
/* Gives the calling thread a stack for the signal that reports an overflow (rt_core.c). */
void mori_signal_stack(void);

/* {1 Jobs and waits} (rt_proc.c)

   A job is a process the runtime runs rather than an actor: a server accepting connections,
   or one request it answers (D0092). It runs `run(data)` once, in a heap of its own, and its
   life ends when that returns. A crash in it writes `heading(data)`'s text where an actor's
   name would go, then runs `crashed(data)` in the job before its life ends. However its life
   ends, `ended(data, in_c)` runs then, before the sockets it holds close, and is where what the
   job has is freed. A link may end it from another thread, with the lock held, so that must not
   wait. With `in_c`, C is calling the job's code, which runs on until C returns, so the values it
   was given must stay. */
typedef struct {
  void (*run)(void *data);
  void (*heading)(void *data);
  void (*crashed)(void *data);
  void (*ended)(void *data, bool in_c);
} mori_job;
/* A job, numbered now, which runs once mori_job_go starts it, so that whoever made it can give
   it what it needs first. */
mori_proc *mori_job_new(const char *name, const mori_job *job, void *data);
void mori_job_go(mori_proc *p);
/* The running process, or NULL on a scheduler thread's own stack. */
mori_proc *mori_running(void);
/* Which heap is `p`'s. */
uint32_t mori_proc_heap(const mori_proc *p);
/* `p`'s record stays until as many have let go of it as keep it. Neither needs the lock, and a
   thread of the pool may let go too. */
void mori_proc_keep(mori_proc *p);
void mori_proc_let_go(mori_proc *p);

/* What the running process parks on until something settles it: the first outcome to come
   wins, and later ones are ignored. A wait lives on its process's stack. These need the
   runtime's lock held. */
enum { MORI_WAITING, MORI_READY, MORI_TIMED_OUT };
typedef struct mori_wait {
  mori_proc *p;
  uint32_t gen;
  int outcome;
} mori_wait;
void mori_wait_begin(mori_wait *w);
/* Settles `w`, waking its process, unless it is settled already or its life is over. */
void mori_wait_settle(mori_wait *w, int outcome);
/* Whether the life that waits on `w` goes on. */
bool mori_wait_alive(const mori_wait *w);
/* Parks until `w` is settled, or until the run's clock reaches `deadline`, when that is not
   negative; says which. */
int mori_wait_park(mori_wait *w, int64_t deadline);

/* For a thread that runs no process, a pool thread: the runtime's lock, and mori_wait_settle
   with it held. */
void mori_lock_outside(void);
void mori_unlock_outside(void);
void mori_wait_settle_outside(mori_wait *w, int outcome);

/* {1 The blocking pool} (rt_pool.c)

   Runs `run(data)` on a thread of the pool while the running process parks, until it returns
   or the run's clock reaches `deadline`, when that is not negative, and says which. `data` is
   malloc'd, and `run` touches no Mori value and takes none of the runtime's locks. Once the
   call is MORI_READY, `data` is the caller's again; once it is MORI_TIMED_OUT, the pool keeps
   it, and when `run` returns calls `discard(data)` and frees it. Needs the lock held. */
int mori_blocking(void (*run)(void *data), void (*discard)(void *data), void *data,
                  int64_t deadline);
/* Whether a call is on the pool, which will wake its process when it returns: so the run is
   not stuck while every process waits. Needs the lock held. */
bool mori_pool_busy(void);
/* Whether the running process is an actor kept on the main thread (D0115). */
bool mori_kept_on_main(void);

/* {1 Sockets} (rt_poll.c)

   A socket is held by the life of a process that opened or accepted it, whose end closes it.
   An operation that would block parks only its process, until the poller says the socket is
   ready (D0092). mori_sockets_end and the poller's functions need the runtime's lock held;
   the rest take it. */
typedef struct mori_socket mori_socket;
/* `fd`, made non-blocking, held by `holder`'s life. */
mori_socket *mori_socket_hold(int fd, mori_proc *holder);
int mori_socket_fd(const mori_socket *s);
bool mori_socket_closed(const mori_socket *s);
/* Closes `s`, waking a process waiting on it as ready, so its next operation finds it closed.
   Closing it again does nothing. Its record stays until mori_socket_free. */
void mori_socket_close(mori_socket *s);
void mori_socket_free(mori_socket *s);
/* Waits until `s` can be read, or written when `writing`, or until `deadline`, when that is
   not negative. */
int mori_socket_wait(mori_socket *s, bool writing, int64_t deadline);
/* Standard input. Both need the runtime lock. Wait for a readable descriptor
   or for a peer to refill the shared buffer. False if the poller cannot watch it. */
bool mori_input_wait(int fd);
void mori_input_wake(void);
/* Closes and frees each socket in the list `held`, as its life ends (rt_proc.c). */
void mori_sockets_end(mori_socket **held);
mori_socket **mori_proc_sockets(mori_proc *p);
/* Whether a process waits on a socket; wakes those whose sockets are ready, waiting up to
   `timeout` nanoseconds for one, or for ever when it is negative. A wait lets go of the lock
   while it blocks, and mori_poll_wake ends it early. */
bool mori_poll_waiting(void);
void mori_poll(int64_t timeout);
void mori_poll_wake(void);
/* Starts the run with the main process: it never returns. */
_Noreturn void mori_procs_start(void);
/* Stops the other threads for the end of the run, and frees what the processes hold. */
bool mori_procs_finish(void);
/* Frees a Task's contents, as its last reference goes, unless its reply is in a heap other
   than the running process's: then that process frees it, and this says true. */
bool mori_task_release(mori_block *b, void (*drop)(mv));
/* Frees the process whose record begins with `b`, once nothing keeps it. */
void mori_proc_release(mori_block *b, void (*drop)(mv));
int64_t mori_ref_number(mv r);
#ifdef MORI_CHECK_LEAKS
/* How many processes that ended themselves are still kept, once the run's values are gone. */
int64_t mori_procs_kept(void);
#endif
void mori_sleep(int64_t ns);
void mori_manual_sleep(mv clock, int64_t ns, const char *site);

/* A list of `n` elements, to be filled in by the caller. */
mv mori_list_new(uint32_t n);

/* Appends `x` to `xs`, which it consumes, growing it in place when it is unique. */
/* Element [i] of a list being filled in order from 0, given up by the caller. */
static inline void mori_list_fill(mv xs, uint32_t i, mv x) {
  if (mori_is_ptr(x)) {
    if (i == 0) MORI_BLOCK(xs)->aux = mori_raw_kind(x);
    if (mori_raw(xs)) x = mori_raw_owned(x);
  }
  MORI_FIELDS(xs)[i] = x;
}

/* Iteration, membership and equality all use the same inclusive bounds. Only a
   nonempty exclusive range has a predecessor to compute at its upper end. */
static inline bool mori_range_ends(mv v, int64_t *first, int64_t *last) {
  const mori_range *r = (const mori_range *)(uintptr_t)v;
  *first = r->start;
  *last = r->stop;
  if (r->h.aux) return *first <= *last;
  if (*first >= *last) return false;
  (*last)--;
  return true;
}

/* Text built a piece at a time, then made a String. */
typedef struct { char *data; size_t len, cap; } mori_buffer;
void mori_buffer_add(mori_buffer *b, const char *data, size_t len);
static inline void mori_buffer_text(mori_buffer *b, mv s) { mori_buffer_add(b, mori_text(s), mori_text_len(s)); }
mv mori_buffer_string(mori_buffer *b);

/* Maps (rt_map.c): a hash that agrees with mori_compare, a map's entries in order,
   and what equality, order and freeing need. */
uint64_t mori_hash(mv v);

/* A word's hash, from this run's seed, and what draws the seed, before any other thread starts
   (rt_map.c, D0166). */
uint64_t mori_hash_word(uint64_t x);
void mori_map_start(void);

/* Fills `out` from the system's entropy (rt_text.c). */
void mori_entropy(void *out, size_t n);

/* Whether text is UTF-8, and a String of text from outside the program, which may not be (D0170). */
bool mori_valid_utf8(const char *t, size_t len);
mv mori_text_from(const char *data, size_t len);
mv mori_map_new(void);
uint32_t mori_map_length(mv m);
/* Start cursor at zero. Each call borrows the next key/value pair, or NULL at the end. */
const mv *mori_map_next(mv m, uint32_t *cursor);
mv mori_map_find(mv m, mv k);
bool mori_map_equal(mv a, mv b);
int mori_map_compare(mv a, mv b);
void mori_map_freeze(mori_map *m);
void mori_map_release(mori_block *b, void (*drop)(mv));

/* r = a * b, for magnitudes of [an] and [bn] 32-bit limbs, least significant first (rt_limbs.c).
   [r] has room for an + bn and is neither of them. */
void mori_limbs_mul(uint32_t *r, const uint32_t *a, size_t an, const uint32_t *b, size_t bn);

/* BigInts and Decimals (rt_big.c), for the general arithmetic, order and hashing. `op` is
   0 to 4 for `+ - * / %`. */
mv mori_number_arith(int op, mv a, mv b, const char *site);
mv mori_number_neg(mv a);
mv mori_number_pow(mv a, int64_t n, const char *site);
int mori_number_compare(mv a, mv b);
uint64_t mori_number_hash(mv v);
mv mori_number_show(mv v);
mv mori_number_parse(const char *t, size_t n, uint8_t kind, int shift);
bool mori_sized_fits(uint8_t which, int64_t n);

/* Text for an Int or a Float, as `show` writes it. */
mv mori_show_int(mv n);

#endif
