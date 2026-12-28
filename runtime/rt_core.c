/* Copyright 2026 Josh Kennedy
   SPDX-License-Identifier: Apache-2.0 */

/* Memory, crashes, globals and start-up.

   Blocks come from malloc, and each thread keeps the small ones it frees to give out again
   (D0133). Freeing one drops the values inside it, which may free
   more: a pending stack rather than recursion keeps a long chain of blocks from
   overflowing the C stack. A build with MORI_CHECK_LEAKS counts each process's live blocks,
   so it can say whether every one was freed (M13's gate), but for what a process that
   abandoned frames left (M17). Processes run on several threads (rt_sched.c), so those
   counts are atomic, and a shared block's last reference may go on any of them. */

#define _GNU_SOURCE
#include "mori.h"
#include "rt_internal.h"

#include <fcntl.h>
#include <pthread.h>
#include <signal.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#if defined(__APPLE__)
/* Darwin's <ucontext.h> also enables the deprecated context-switch API. We
   need just the type passed to a signal handler. */
#include <sys/ucontext.h>
#else
#include <ucontext.h>
#endif
#include <unistd.h>

/* {1 Allocating} */

#ifdef MORI_CHECK_LEAKS
/* Each block is preceded by its owner, in room that keeps malloc's alignment. Each owner's
   live blocks are counted: processes by number, in chunks that never move, so that any
   thread can count without a lock, and the runtime apart. */
#define OWNER_ROOM 16
#define CHUNK 4096
#define CHUNKS 4096
static int64_t *owned[CHUNKS], runtime_owned, shared_owned;

static int64_t *count_of(uint32_t owner) {
  if (owner == MORI_RUNTIME) return &runtime_owned;
  if (owner == MORI_SHARED) return &shared_owned;
  if (owner / CHUNK >= CHUNKS) mori_crash(NULL, "too many processes to count their blocks");
  int64_t **chunk = &owned[owner / CHUNK];
  int64_t *counts = __atomic_load_n(chunk, __ATOMIC_ACQUIRE);
  if (counts == NULL) {
    int64_t *fresh = calloc(CHUNK, sizeof *fresh);
    if (fresh == NULL) mori_crash(NULL, "out of memory");
    if (__atomic_compare_exchange_n(chunk, &counts, fresh, false, __ATOMIC_ACQ_REL,
                                    __ATOMIC_ACQUIRE))
      counts = fresh;
    else free(fresh);
  }
  return &counts[owner % CHUNK];
}

static void count(uint32_t owner, int64_t by) {
  __atomic_fetch_add(count_of(owner), by, __ATOMIC_RELAXED);
}

static uint32_t *owner_of(mori_block *b) { return (uint32_t *)((char *)b - OWNER_ROOM); }

void *mori_alloc(size_t size) {
  char *p = malloc(size + OWNER_ROOM);
  if (p == NULL) mori_crash(NULL, "out of memory");
  uint32_t owner = mori_owner;
  *(uint32_t *)p = owner;
  count(owner, 1);
  return p + OWNER_ROOM;
}

static void free_block(mori_block *b) {
  count(*owner_of(b), -1);
  free(owner_of(b));
}

mori_block *mori_grow_block(mori_block *b, size_t size) {
  char *p = realloc(owner_of(b), size + OWNER_ROOM);
  if (p == NULL) mori_crash(NULL, "out of memory");
  return (mori_block *)(p + OWNER_ROOM);
}

void mori_adopt(mori_block *b, uint32_t to) {
  uint32_t *owner = owner_of(b);
  count(*owner, -1);
  count(to, 1);
  *owner = to;
}

void mori_uncount(mori_block *b) {
  count(*owner_of(b), -1);
  *owner_of(b) = MORI_RUNTIME;
  b->rc = 0;
}

uint32_t mori_block_owner(const mori_block *b) { return *owner_of((mori_block *)b); }

void mori_not_mine(const mori_block *b) {
  char counter[96], owner[96];
  mori_proc_label(mori_owner, counter, sizeof counter);
  mori_proc_label(*owner_of((mori_block *)b), owner, sizeof owner);
  mori_output_flush();
  fprintf(stderr, "mori: %s counted a block in %s's heap\n", counter, owner);
  exit(102);
}

/* The blocks never freed, but for those of processes that abandoned frames, and for shared
   blocks when any did, since their frames may have held them. The other threads have
   stopped by now. */
static int64_t leaked(bool abandoned) {
  int64_t n = runtime_owned + (abandoned ? 0 : shared_owned);
  for (uint32_t c = 0; c < CHUNKS; c++)
    if (owned[c] != NULL)
      for (uint32_t i = 0; i < CHUNK; i++)
        if (owned[c][i] != 0 && !mori_proc_excused(c * CHUNK + i)) n += owned[c][i];
  return n;
}
#else
/* Most blocks are small and soon dropped, and malloc and free took over half the time of a
   program that makes many. So a thread keeps the small blocks it frees, by size, and hands
   them out again before it asks malloc. It touches no other thread's, so it needs no lock.
   Every block is still malloc's, and one freed on another thread than made it, as a message
   is, stays with the thread that freed it; a thread that has KEPT_BYTES of a size gives the
   rest back, so none piles up where messages all go one way. With AddressSanitizer or
   ThreadSanitizer nothing is kept, so they see each block's life. */
#define SMALL 128
#define STEP 16
#define KEPT_BYTES (128 * 1024)
#if defined(MORI_ASAN) || defined(MORI_TSAN)
#define KEEP false
#else
#define KEEP true
#endif

typedef struct kept { struct kept *next; } kept;
static _Thread_local struct { kept *first; size_t bytes; } keeps[SMALL / STEP + 1];

/* A small size as malloc is asked for it, so that any block in a place fits all of it. */
static size_t rounded(size_t size) {
  return size <= SMALL ? (size + STEP - 1) / STEP * STEP : size;
}

void *mori_alloc(size_t size) {
  if (size <= SMALL) {
    kept *k = keeps[(size + STEP - 1) / STEP].first;
    if (MORI_LIKELY(k != NULL)) {
      keeps[(size + STEP - 1) / STEP].first = k->next;
      keeps[(size + STEP - 1) / STEP].bytes -= rounded(size);
      return k;
    }
  }
  void *p = malloc(rounded(size));
  if (p == NULL) mori_crash(NULL, "out of memory");
  return p;
}

/* The bytes that `b` is known to have, or 0 for a kind that is made too rarely to keep. */
static size_t room_of(const mori_block *b) {
  switch ((enum mori_kind)b->kind) {
  case MK_CON:
  case MK_RECORD:
  case MK_TUPLE:
  case MK_LIST:
  case MK_CLOSURE:
    return sizeof(mori_block) + (size_t)b->cap * sizeof(mv);
  case MK_STRING:
  case MK_BYTES: {
    /* A string that never grew has room for what it holds. */
    size_t len = ((const mori_string *)b)->len;
    return sizeof(mori_string) + (b->cap != 0 ? b->cap : len) + 1;
  }
  case MK_FLOAT:
    return sizeof(mori_float);
  case MK_WIDE:
  case MK_SIZED:
  case MK_DURATION:
  case MK_INSTANT:
    return sizeof(mori_int64);
  case MK_RANGE:
    return sizeof(mori_range);
  case MK_MAP:
  case MK_BIG:
  case MK_DECIMAL:
  case MK_HANDLE:
  case MK_REGEX:
  case MK_LAYOUT:
  case MK_REF:
  case MK_TASK:
  case MK_MONITOR:
    return 0;
  }
  return 0;
}

static void free_block(mori_block *b) {
  size_t room = KEEP ? room_of(b) : 0;
  if (room != 0 && room <= SMALL) {
    size_t size = rounded(room), place = size / STEP;
    if (MORI_LIKELY(keeps[place].bytes < KEPT_BYTES)) {
      kept *k = (kept *)b;
      k->next = keeps[place].first;
      keeps[place].first = k;
      keeps[place].bytes += size;
      return;
    }
  }
  free(b);
}

mori_block *mori_grow_block(mori_block *b, size_t size) {
  mori_block *q = realloc(b, rounded(size));
  if (q == NULL) mori_crash(NULL, "out of memory");
  return q;
}

void mori_adopt(mori_block *b, uint32_t to) {
  (void)b;
  (void)to;
}

void mori_uncount(mori_block *b) { b->rc = 0; }

uint32_t mori_block_owner(const mori_block *b) {
  (void)b;
  return MORI_RUNTIME;
}
#endif

void mori_make_shared(mori_block *b) {
  mori_adopt(b, MORI_SHARED);
  b->rc = -(b->rc + 1);
}

void *mori_grow(void *p, size_t size) {
  void *q = realloc(p, size);
  if (q == NULL) mori_crash(NULL, "out of memory");
  return q;
}

static void init_header(mori_block *b, uint8_t kind, uint16_t tag, uint32_t n) {
  b->rc = 1;
  b->kind = kind;
  b->aux = 0;
  b->tag = tag;
  b->n = n;
  b->cap = n;
}

mv mori_make(uint8_t kind, uint16_t tag, uint32_t n) {
  mori_block *b = mori_alloc(sizeof(mori_block) + (size_t)n * sizeof(mv));
  init_header(b, kind, tag, n);
  return MORI_VALUE(b);
}

/* A constructor with no fields is the same static block wherever it is made. They are made
   before any process runs, so no two threads make one at once. */
#define NULLARY_STATIC 64
static mori_block nullary[NULLARY_STATIC];

static void make_nullary(void) {
  for (uint16_t tag = 0; tag < NULLARY_STATIC; tag++)
    nullary[tag] = (mori_block){0, MK_CON, 0, tag, 0, 0};
}

mv mori_nullary(uint16_t tag) {
  if (tag < NULLARY_STATIC) return MORI_VALUE(&nullary[tag]);
  return mori_make(MK_CON, tag, 0);
}

mv mori_int(int64_t n) {
  if (n >= MORI_SMALL_MIN && n <= MORI_SMALL_MAX) return mori_small(n);
  mori_int64 *b = mori_alloc(sizeof(mori_int64));
  init_header(&b->h, MK_WIDE, 0, 0);
  b->i = n;
  return MORI_VALUE(b);
}

int64_t mori_int_value(mv v) {
  if (mori_is_small(v)) return mori_small_value(v);
  return ((mori_int64 *)(uintptr_t)v)->i;
}

mv mori_float_new(double d) {
  mori_float *b = mori_alloc(sizeof(mori_float));
  init_header(&b->h, MK_FLOAT, 0, 0);
  b->d = d;
  return MORI_VALUE(b);
}

double mori_float_value(mv v) { return ((mori_float *)(uintptr_t)v)->d; }

mv mori_sized_new(uint8_t which, int64_t n) {
  mori_int64 *b = mori_alloc(sizeof(mori_int64));
  init_header(&b->h, MK_SIZED, 0, 0);
  b->h.aux = which;
  b->i = n;
  return MORI_VALUE(b);
}

mv mori_string_alloc(size_t len) {
  mori_string *s = mori_alloc(sizeof(mori_string) + len + 1);
  init_header(&s->h, MK_STRING, 0, 0);
  s->len = len;
  s->data[len] = '\0';
  return MORI_VALUE(s);
}

mv mori_string_new(const char *data, size_t len) {
  mv v = mori_string_alloc(len);
  if (len > 0) memcpy(MORI_STRING(v)->data, data, len); // empty data may be NULL
  return v;
}

mv mori_bytes_new(const char *data, size_t len) {
  mv v = mori_string_new(data, len);
  MORI_BLOCK(v)->kind = MK_BYTES;
  return v;
}

mv mori_list_alloc(uint32_t n) { return mori_make(MK_LIST, 0, n); }

mv mori_tuple2(mv a, mv b) {
  mv t = mori_make(MK_TUPLE, 0, 2);
  MORI_FIELDS(t)[0] = a;
  MORI_FIELDS(t)[1] = b;
  return t;
}

/* Option's and Result's constructors, by their place in the prelude's declarations. */
mv mori_some(mv v) { return mori_con1(0, v); }

mv mori_none(void) { return mori_nullary(1); }

mv mori_closure(void *code, uint32_t captured) {
  mv c = mori_make(MK_CLOSURE, 0, captured + 1);
  MORI_FIELDS(c)[0] = MORI_VALUE(code);
  return c;
}

/* A block of values copied, each counted once more, so the copy and the original share
   them. */
static mv copy_fields(mv v) {
  mori_block *b = MORI_BLOCK(v);
  mv c = mori_make(b->kind, b->tag, b->n);
  MORI_BLOCK(c)->aux = b->aux;
  uint32_t doubles = mori_double_fields(b);
  for (uint32_t i = 0; i < b->n; i++) {
    MORI_FIELDS(c)[i] = MORI_FIELDS(v)[i];
    if (!mori_holds_double(doubles, i)) mori_dup(MORI_FIELDS(v)[i]);
  }
  return c;
}

/* `target`, consumed, as a block that nothing else holds. */
static mv owned_fields(mv target) {
  if (mori_unique(target)) return target;
  mv copy = copy_fields(target);
  mori_drop(target);
  return copy;
}

mv mori_update_double_slow(mv target, uint32_t index, double d) {
  target = owned_fields(target);
  MORI_FIELDS(target)[index] = mori_double_bits(d);
  return target;
}

mv mori_update(mv target, uint32_t index, mv value) {
  target = owned_fields(target);
  mori_drop(MORI_FIELDS(target)[index]);
  MORI_FIELDS(target)[index] = value;
  return target;
}

/* {1 Freeing}

   The pending stack is the thread's: freeing never waits, so it never moves to another
   thread in the middle. */

static _Thread_local mori_block **pending;
static _Thread_local size_t pending_len, pending_cap;
static _Thread_local bool freeing;

static void push_pending(mori_block *b) {
  if (pending_len == pending_cap) {
    pending_cap = pending_cap ? pending_cap * 2 : 256;
    pending = realloc(pending, pending_cap * sizeof *pending);
    if (pending == NULL) mori_crash(NULL, "out of memory");
  }
  pending[pending_len++] = b;
}

/* Drops a value inside a block being freed, deferring any block that reaches zero. */
static void drop_inner(mv v) {
  if (!mori_is_ptr(v)) return;
  mori_block *b = MORI_BLOCK(v);
  int32_t rc = MORI_RC(b);
  if (rc > 1) b->rc = rc - 1;
  else if (rc == 1) push_pending(b);
  else if (rc < 0) mori_drop_shared(b);
}

static void release(mori_block *b) {
  switch ((enum mori_kind)b->kind) {
  case MK_LIST:
    /* A long list of Ints is common, and a pass that finds no block is cheap. */
    if (b->aux != 0 || mori_none_are_blocks((mv *)(b + 1), b->n)) break;
    for (uint32_t i = 0; i < b->n; i++) drop_inner(((mv *)(b + 1))[i]);
    break;
  case MK_RECORD:
    for (uint32_t i = 0; i < b->n; i++)
      if (!mori_holds_double(b->tag, i)) drop_inner(((mv *)(b + 1))[i]);
    break;
  case MK_CON:
  case MK_TUPLE:
    for (uint32_t i = 0; i < b->n; i++) drop_inner(((mv *)(b + 1))[i]);
    break;
  case MK_CLOSURE:
    /* The first field is the code. */
    for (uint32_t i = 1; i < b->n; i++) drop_inner(((mv *)(b + 1))[i]);
    break;
  case MK_HANDLE:
    /* A narrowed Net's hosts. */
    for (uint32_t i = 0; i < b->n; i++) drop_inner(((mv *)(b + 1))[i]);
    break;
  case MK_MAP:
    mori_map_release(b, drop_inner);
    break;
  case MK_TASK:
    /* A reply in another process's heap is freed there (rt_proc.c). */
    if (mori_task_release(b, drop_inner)) return;
    break;
  case MK_STRING:
  case MK_BYTES:
  case MK_FLOAT:
  case MK_WIDE:
  case MK_SIZED:
  case MK_RANGE:
  case MK_BIG:
  case MK_DECIMAL:
  case MK_REGEX:
  case MK_LAYOUT:
  case MK_DURATION:
  case MK_INSTANT:
  case MK_MONITOR:
    break;
  case MK_REF:
    mori_proc_release(b, drop_inner);
    return;
  }
  free_block(b);
}

/* A reset block's memory that no block took: its fields are gone already. */
void mori_token_free(mv token) {
  if (token == 0) return;
  free_block(MORI_BLOCK(token));
}

void mori_free(mori_block *b) {
  if (freeing) {
    push_pending(b);
    return;
  }
  freeing = true;
  release(b);
  while (pending_len > 0) release(pending[--pending_len]);
  freeing = false;
}

void mori_drop_shared(mori_block *b) {
  if (__atomic_add_fetch(&b->rc, 1, __ATOMIC_ACQ_REL) == 0) mori_free(b);
}

/* {1 Crashing} */

typedef struct {
  const char *site;
  unsigned times;
} trace_line;

static void print_line(trace_line line) {
  fprintf(stderr, "  at %s", line.site);
  if (line.times > 1) fprintf(stderr, " (%u times)", line.times);
  fputc('\n', stderr);
}

/* As in the interpreter's Trace: count consecutive repetitions first, then shorten
   traces longer than 24 lines to their first 16 and last 4. Keep just those ends even
   when a million calls alternate between two functions. Emit interns identical sites. */
static void print_trace(const char *site) {
  trace_line first[24], last[4];
  unsigned n = 0, i = mori_calls.depth;
  if (site != NULL) mori_calls.sites[i++] = site;
  while (i > 0) {
    const char *at = mori_calls.sites[--i];
    if (at == NULL) continue;
    unsigned start = i;
    while (i > 0 && mori_calls.sites[i - 1] == at) i--;
    trace_line line = {at, start - i + 1};
    if (n < 24) first[n] = line;
    last[n % 4] = line;
    n++;
  }
  for (unsigned j = 0; j < (n > 24 ? 16 : n); j++) print_line(first[j]);
  if (n > 24) {
    fprintf(stderr, "  ... %u more calls\n", n - 20);
    for (unsigned j = n - 4; j < n; j++) print_line(last[j % 4]);
  }
}

/* Prints a crash and ends the program where it stands, or in an actor ends the actor's life
   (rt_proc.c). Nothing it holds is freed, and the C compiler need not keep alive what only
   code after the crash would have used, so no leak check may run: _exit skips the
   sanitizer's, which runs at exit. A message's later lines are indented under its first, as
   the interpreter's Trace writes them. A crash takes the runtime's lock, so that two crashes
   print one after the other, and one that ends the program stops the other threads first
   (rt_sched.c). In a callback from C, the crash waits for C to return (rt_callback.c). */
_Noreturn void mori_crash_owned(const char *site, char *text, size_t len) {
  mori_c_catch(site, text, len);
  mori_crash_begin();
  mori_output_flush();
  if (!mori_crash_heading()) fputs("crash: ", stderr);
  for (size_t i = 0; i < len; i++) {
    fputc(text[i], stderr);
    if (text[i] == '\n') fputs("  ", stderr);
  }
  fputc('\n', stderr);
  print_trace(site);
  fflush(stderr);
  mori_crashed(text, len);
  _exit(mori_output_finish(101));
}

_Noreturn void mori_crash(const char *site, const char *fmt, ...) {
  /* A bad key or an out-of-range BigInt can be longer than any fixed buffer. */
  va_list args;
  va_start(args, fmt);
  char *text;
  int len = vasprintf(&text, fmt, args);
  va_end(args);
  if (len < 0) {
    static char unformatted[] = "out of memory";
    text = unformatted;
    len = sizeof unformatted - 1;
  }
  mori_crash_owned(site, text, (size_t)len);
}

_Noreturn void mori_panic(mv message, const char *site) {
  const mori_string *s = MORI_STRING(message);
  char *text = malloc(s->len + 1);
  if (text == NULL) mori_crash(site, "out of memory");
  memcpy(text, s->data, s->len);
  mori_crash_owned(site, text, s->len);
}

/* {1 Globals} */

/* A global's state: WAITING, READY, or, while a process computes it, that process's number
   plus COMPUTING, with the life it is in above. */
enum { WAITING = 0, READY = 2, COMPUTING = 3 };

/* As the interpreter's Eval.force: a constant whose value reads itself has none. Its value is
   static once computed, so every process reads it without counting it (rt_move.c). One
   process computes it while any other that reads it waits, letting the rest run, unless the
   life computing it has ended, by a crash, which leaves it without a value. */
mv mori_global_force(mori_global *g, mv (*init)(void), const char *name) {
  uint64_t state = __atomic_load_n(&g->state, __ATOMIC_ACQUIRE);
  if (state == READY) return g->value;
  /* The process is kept while its name is in the state, so no other can have the same one. */
  uint32_t heap, gen;
  mori_proc *me = mori_life(&heap, &gen);
  if (me != NULL) mori_proc_keep(me);
  uint64_t mine = (uint64_t)gen << 32 | (heap + COMPUTING);
  for (;;) {
    state = WAITING;
    if (__atomic_compare_exchange_n(&g->state, &state, mine, false, __ATOMIC_ACQ_REL,
                                    __ATOMIC_ACQUIRE))
      break;
    if (state == READY) {
      if (me != NULL) mori_proc_let_go(me);
      return g->value;
    }
    uint32_t by = (uint32_t)state - COMPUTING, by_gen = (uint32_t)(state >> 32);
    if (state == mine || !mori_life_goes_on(by, by_gen)) {
      /* It may have ended since it was done. */
      if (__atomic_load_n(&g->state, __ATOMIC_ACQUIRE) == READY) continue;
      if (me != NULL) mori_proc_let_go(me);
      mori_crash(NULL, "`%s` is read while its value is being computed", name);
    }
    mori_pause();
  }
  mv v = init();
  mori_freeze(v);
  g->value = v;
  __atomic_store_n(&g->state, READY, __ATOMIC_RELEASE);
  if (me != NULL) mori_proc_let_go(me);
  return v;
}

void mori_global_release(mori_global *g) {
  if (g->state == READY) mori_drop(g->value);
  g->state = WAITING;
}

/* {1 Running}

   Every process runs on a stack of its own, the main one included, in a region of 1 GiB, so
   recursion goes as deep as the interpreter lets it before crashing (D0073, rt_sched.c). The
   lowest page of each region is unmapped: touching it raises a signal, whose handler runs on
   a stack of the thread's own and reports the overflow as a crash rather than a segmentation
   fault. */

static int saved_argc;
static char **saved_argv;
static mv (*program_main)(void);
static void (*program_release)(void);

int mori_argc(void) { return saved_argc; }
char **mori_argv(void) { return saved_argv; }

/* The stack pointer where the fault happened. */
static uintptr_t fault_sp(void *context) {
  ucontext_t *uc = context;
#if defined(__APPLE__) && defined(__x86_64__)
  return (uintptr_t)uc->uc_mcontext->__ss.__rsp;
#elif defined(__APPLE__) && defined(__aarch64__)
  return (uintptr_t)uc->uc_mcontext->__ss.__sp;
#elif defined(__x86_64__)
  return (uintptr_t)uc->uc_mcontext.gregs[REG_RSP];
#else
  return (uintptr_t)uc->uc_mcontext.sp;
#endif
}

/* AddressSanitizer marks the stack before a call that does not return, and warns that it
   cannot when that call is made on the signal stack; this handler leaves it nothing to
   mark. A fault in the lowest page of the region the stack pointer is in is an overflow. */
#if defined(__has_attribute)
#if __has_attribute(no_sanitize_address)
__attribute__((no_sanitize_address))
#endif
#endif
static void on_fault(int sig, siginfo_t *info, void *context) {
  uintptr_t at = (uintptr_t)info->si_addr, region = fault_sp(context) & ~(MORI_REGION - 1);
  if (at >= region && at - region < (uintptr_t)sysconf(_SC_PAGESIZE)) {
    static const char message[] = "crash: the stack overflowed\n";
    mori_output_flush();
    if (write(2, message, sizeof message - 1) < 0) _exit(101);
    _exit(101);
  }
  signal(sig, SIG_DFL);
  raise(sig);
}

/* Mapped rather than allocated: only the system keeps it, and a leak check would take it for a
   block nothing holds. */
void mori_signal_stack(void) {
  size_t size = 1 << 16;
  void *stack = mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
  if (stack == MAP_FAILED) return;
  stack_t ss = {.ss_sp = stack, .ss_size = size, .ss_flags = 0};
  sigaltstack(&ss, NULL);
}

static void catch_overflow(void) {
  struct sigaction sa;
  memset(&sa, 0, sizeof sa);
  sa.sa_sigaction = on_fault;
  sa.sa_flags = SA_SIGINFO | SA_ONSTACK;
  sigemptyset(&sa.sa_mask);
  sigaction(SIGSEGV, &sa, NULL);
  sigaction(SIGBUS, &sa, NULL);
}

/* Ends the run once the main process returns, and gives the code to exit with, with the other threads stopped. When an
   actor's frames were abandoned, by a crash or because the run ended in the middle of a
   handler, what only their later code would have used need not have been kept, so
   AddressSanitizer's leak check, which runs at exit, is skipped. */
static int finish(void) {
  mori_output_flush();
  bool abandoned = mori_procs_finish();
  int code = mori_output_finish(0);
#ifdef MORI_CHECK_LEAKS
  program_release();
  int64_t never_freed = leaked(abandoned) + (abandoned ? 0 : mori_procs_kept());
  if (never_freed != 0) {
    fprintf(stderr, "mori: %lld blocks were never freed\n", (long long)never_freed);
    exit(102);
  }
#else
  (void)program_release;
#endif
#ifdef MORI_ASAN
  if (abandoned) {
    fflush(NULL);
    _exit(code);
  }
#else
  (void)abandoned;
#endif
  return code;
}

_Noreturn void mori_main_process(void) {
  mori_drop(program_main());
  exit(finish());
}

/* A closed standard stream leaves its descriptor to the next file opened, which would then get what
   is printed. So one that is closed is held, open the wrong way round, and using it still fails. */
static void hold_closed_streams(void) {
  for (int fd = 0; fd < 3; fd++)
    if (fcntl(fd, F_GETFD) == -1 && open("/dev/null", fd == 0 ? O_WRONLY : O_RDONLY) == -1) return;
}

void mori_start(int argc, char **argv, mv (*main)(void), void (*release_globals)(void)) {
  saved_argc = argc;
  saved_argv = argv;
  program_main = main;
  program_release = release_globals;
  hold_closed_streams();
  make_nullary();
  mori_text_start();
  mori_map_start();
  mori_clock_start();
  catch_overflow();
  mori_procs_start();
}
