/* Memory, crashes, globals and start-up.

   Blocks come from malloc. Freeing one drops the values inside it, which may free
   more: a pending stack rather than recursion keeps a long chain of blocks from
   overflowing the C stack. A build with MORI_CHECK_LEAKS counts each process's live blocks,
   so it can say whether every one was freed (M13's gate), but for what a process that
   abandoned frames left (M17). */

#define _GNU_SOURCE
#include "mori.h"
#include "rt_internal.h"

#include <pthread.h>
#include <signal.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>

/* {1 Allocating} */

uint32_t mori_owner;

#ifdef MORI_CHECK_LEAKS
/* Each block is preceded by its owner, in room that keeps malloc's alignment. Each owner's
   live blocks are counted: processes by number, and the runtime apart. */
#define OWNER_ROOM 16
static int64_t *owned, runtime_owned;
static uint32_t owned_room;

static int64_t *count_of(uint32_t owner) {
  if (owner == MORI_RUNTIME) return &runtime_owned;
  if (owner >= owned_room) {
    uint32_t room = owned_room ? owned_room : 16;
    while (room <= owner) room *= 2;
    owned = realloc(owned, room * sizeof *owned);
    if (owned == NULL) mori_crash(NULL, "out of memory");
    memset(owned + owned_room, 0, (room - owned_room) * sizeof *owned);
    owned_room = room;
  }
  return &owned[owner];
}

static uint32_t *owner_of(mori_block *b) { return (uint32_t *)((char *)b - OWNER_ROOM); }

void *mori_alloc(size_t size) {
  char *p = malloc(size + OWNER_ROOM);
  if (p == NULL) mori_crash(NULL, "out of memory");
  *(uint32_t *)p = mori_owner;
  ++*count_of(mori_owner);
  return p + OWNER_ROOM;
}

static void free_block(mori_block *b) {
  --*count_of(*owner_of(b));
  free(owner_of(b));
}

mori_block *mori_grow_block(mori_block *b, size_t size) {
  char *p = realloc(owner_of(b), size + OWNER_ROOM);
  if (p == NULL) mori_crash(NULL, "out of memory");
  return (mori_block *)(p + OWNER_ROOM);
}

void mori_adopt(mori_block *b, uint32_t to) {
  uint32_t *owner = owner_of(b);
  --*count_of(*owner);
  ++*count_of(to);
  *owner = to;
}

void mori_uncount(mori_block *b) {
  --*count_of(*owner_of(b));
  *owner_of(b) = MORI_RUNTIME;
  b->rc = 0;
}

void mori_not_mine(const mori_block *b) {
  char counter[96], owner[96];
  mori_proc_label(mori_owner, counter, sizeof counter);
  mori_proc_label(*owner_of((mori_block *)b), owner, sizeof owner);
  fflush(stdout);
  fprintf(stderr, "mori: %s counted a block in %s's heap\n", counter, owner);
  exit(102);
}

/* The blocks never freed, but for those of processes that abandoned frames. */
static int64_t leaked(void) {
  int64_t n = runtime_owned;
  for (uint32_t pid = 0; pid < owned_room; pid++)
    if (owned[pid] != 0 && !mori_proc_excused(pid)) n += owned[pid];
  return n;
}
#else
void *mori_alloc(size_t size) {
  void *p = malloc(size);
  if (p == NULL) mori_crash(NULL, "out of memory");
  return p;
}

static void free_block(mori_block *b) { free(b); }

mori_block *mori_grow_block(mori_block *b, size_t size) {
  mori_block *q = realloc(b, size);
  if (q == NULL) mori_crash(NULL, "out of memory");
  return q;
}

void mori_adopt(mori_block *b, uint32_t to) {
  (void)b;
  (void)to;
}

void mori_uncount(mori_block *b) { b->rc = 0; }
#endif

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

/* A constructor with no fields is the same static block wherever it is made. */
#define NULLARY_STATIC 64
static mori_block nullary[NULLARY_STATIC];

mv mori_nullary(uint16_t tag) {
  if (tag < NULLARY_STATIC) {
    mori_block *b = &nullary[tag];
    if (b->kind == 0) {
      b->rc = 0;
      b->kind = MK_CON;
      b->tag = tag;
    }
    return MORI_VALUE(b);
  }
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
  memcpy(MORI_STRING(v)->data, data, len);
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
  for (uint32_t i = 0; i < b->n; i++) {
    MORI_FIELDS(c)[i] = MORI_FIELDS(v)[i];
    mori_dup(MORI_FIELDS(v)[i]);
  }
  return c;
}

mv mori_update(mv target, uint32_t index, mv value) {
  if (!mori_unique(target)) {
    mv copy = copy_fields(target);
    mori_drop(target);
    target = copy;
  }
  mori_drop(MORI_FIELDS(target)[index]);
  MORI_FIELDS(target)[index] = value;
  return target;
}

/* {1 Freeing} */

static mori_block **pending;
static size_t pending_len, pending_cap;
static bool freeing;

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
  if (b->rc > 1) b->rc--;
  else if (b->rc == 1) push_pending(b);
}

static void release(mori_block *b) {
  switch ((enum mori_kind)b->kind) {
  case MK_LIST:
    /* A long list of Ints is common, and a pass that finds no block is cheap. */
    if (b->aux == MORI_FLAT || mori_none_are_blocks((mv *)(b + 1), b->n)) break;
    for (uint32_t i = 0; i < b->n; i++) drop_inner(((mv *)(b + 1))[i]);
    break;
  case MK_CON:
  case MK_RECORD:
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
    mori_task_release(b, drop_inner);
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
  case MK_REF:
  case MK_MONITOR:
    break;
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

/* {1 Crashing} */

mori_trace mori_calls;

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
   the interpreter's Trace writes them. */
_Noreturn void mori_crash_owned(const char *site, char *text, size_t len) {
  fflush(stdout);
  if (!mori_crash_heading()) fputs("crash: ", stderr);
  for (size_t i = 0; i < len; i++) {
    fputc(text[i], stderr);
    if (text[i] == '\n') fputs("  ", stderr);
  }
  fputc('\n', stderr);
  print_trace(site);
  fflush(stderr);
  mori_crashed(text, len);
  _exit(101);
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

enum { WAITING = 0, COMPUTING = 1, READY = 2 };

/* As the interpreter's Eval.force: a constant whose value reads itself has none. Its value is
   static once computed, so every process reads it without counting it (rt_move.c). */
mv mori_global_force(mori_global *g, mv (*init)(void), const char *name) {
  if (g->state == COMPUTING)
    mori_crash(NULL, "`%s` is read while its value is being computed", name);
  g->state = COMPUTING;
  g->value = init();
  mori_freeze(g->value);
  g->state = READY;
  return g->value;
}

void mori_global_release(mori_global *g) {
  if (g->state == READY) mori_drop(g->value);
  g->state = WAITING;
}

/* {1 Running}

   The program runs on a thread of its own with a large stack, so recursion goes as deep
   as the interpreter lets it before crashing (D0073). The lowest page of the stack is
   unmapped: touching it raises a signal, whose handler runs on a stack of its own and
   reports the overflow as a crash rather than a segmentation fault. */

#define STACK_SIZE ((size_t)1 << 30)

static char *guard_low, *guard_high;
static char *main_low, *main_high; /* the main process's stack, when the runtime made it */
static int saved_argc;
static char **saved_argv;
static mv (*program_main)(void);
static void (*program_release)(void);

int mori_argc(void) { return saved_argc; }
char **mori_argv(void) { return saved_argv; }

/* AddressSanitizer marks the stack before a call that does not return, and warns that it
   cannot when that call is made on the signal stack; this handler leaves it nothing to
   mark. */
#if defined(__has_attribute)
#if __has_attribute(no_sanitize_address)
__attribute__((no_sanitize_address))
#endif
#endif
static void on_fault(int sig, siginfo_t *info, void *context) {
  (void)context;
  char *at = info->si_addr;
  if ((at >= guard_low && at < guard_high) || mori_proc_guard(at)) {
    static const char message[] = "crash: the stack overflowed\n";
    fflush(stdout);
    if (write(2, message, sizeof message - 1) < 0) _exit(101);
    _exit(101);
  }
  signal(sig, SIG_DFL);
  raise(sig);
}

static void catch_overflow(void) {
  static char alternate[1 << 16];
  stack_t ss = {.ss_sp = alternate, .ss_size = sizeof alternate, .ss_flags = 0};
  sigaltstack(&ss, NULL);
  struct sigaction sa;
  memset(&sa, 0, sizeof sa);
  sa.sa_sigaction = on_fault;
  sa.sa_flags = SA_SIGINFO | SA_ONSTACK;
  sigemptyset(&sa.sa_mask);
  sigaction(SIGSEGV, &sa, NULL);
  sigaction(SIGBUS, &sa, NULL);
}

/* Ends the run once the main process returns. When an actor's frames were abandoned, by a
   crash or because the run ended in the middle of a handler, what only their later code would
   have used need not have been kept, so AddressSanitizer's leak check, which runs at exit, is
   skipped. */
static void finish(void) {
  fflush(stdout);
  bool abandoned = mori_procs_finish();
#ifdef MORI_CHECK_LEAKS
  program_release();
  int64_t never_freed = leaked();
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
    _exit(0);
  }
#else
  (void)abandoned;
#endif
}

static void *run(void *unused) {
  (void)unused;
  catch_overflow();
  char here;
  mori_procs_start(main_low != NULL ? main_low : &here - ((size_t)8 << 20),
                   main_high != NULL ? main_high : &here);
  mori_drop(program_main());
  finish();
  exit(0);
}

void mori_start(int argc, char **argv, mv (*main)(void), void (*release_globals)(void)) {
  saved_argc = argc;
  saved_argv = argv;
  program_main = main;
  program_release = release_globals;
  mori_random_seed();
  mori_clock_start();
  size_t page = (size_t)sysconf(_SC_PAGESIZE);
  char *stack = mmap(NULL, STACK_SIZE, PROT_READ | PROT_WRITE,
                     MAP_PRIVATE | MAP_ANONYMOUS | MAP_NORESERVE, -1, 0);
  pthread_attr_t attr;
  pthread_t thread;
  if (stack != MAP_FAILED && mprotect(stack, page, PROT_NONE) == 0 &&
      pthread_attr_init(&attr) == 0 && pthread_attr_setstack(&attr, stack, STACK_SIZE) == 0) {
    /* Set before the thread starts, which reads them. */
    guard_low = stack;
    guard_high = stack + page;
    main_low = guard_high;
    main_high = stack + STACK_SIZE;
    if (pthread_create(&thread, &attr, run, NULL) == 0) {
      pthread_join(thread, NULL);
      exit(0);
    }
    guard_low = guard_high = main_low = main_high = NULL;
  }
  /* Without a stack of its own the program still runs, on the main thread's. */
  run(NULL);
}
