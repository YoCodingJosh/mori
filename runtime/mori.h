/* Copyright 2026 Josh Kennedy
   SPDX-License-Identifier: Apache-2.0 */

/* The runtime that `mori build`'s C links against (D0093, D0094).

   A value is one machine word, `mv`. Its low bits say what it is:

     ...1   an Int that fits in 63 bits, shifted left once
     ..00   a pointer to a block on the heap, or to a static one
     ..10   an immediate: Unit, false or true

   An Int that does not fit in 63 bits is a block of its own, as in the interpreter, so a
   value is in exactly one form and two equal Ints are equal words.

   A block starts with a header. Its count is the number of references to it; a static
   block, such as a string literal, has a count of 0 and is never counted or freed. Values
   never change where anyone else can see them, so a block whose count is 1 may be changed
   in place by whoever holds that one reference: that is how a list updated in a loop
   avoids a copy.

   Generated code owns the values it binds. The compiler inserts `mori_dup` where a value
   is used again later and `mori_drop` after its last use (Perceus), so nothing here
   collects garbage. */

#ifndef MORI_H
#define MORI_H

#include <setjmp.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>

typedef uint64_t mv;

/* {1 Blocks} */

enum mori_kind {
  MK_CON = 1,   /* a constructor's fields; `tag` is its place in its type. `aux` is MORI_DIGITS
                   on a json.Value's Float that keeps the number as it was written, as a string
                   after the Float, which no program sees (rt_json.h) */
  MK_RECORD,    /* a record's fields, in declaration order; `tag` says which hold doubles */
  MK_TUPLE,     /* a tuple's elements */
  MK_LIST,      /* a list's elements; `cap` is how many fit before it must grow, and `aux`
                   is MORI_FLAT when it is known that no element is a block, or says what
                   numbers it holds in place of values (mori_raw) */
  MK_CLOSURE,   /* fields[0] is the code, the rest are the values it captured */
  MK_STRING,    /* UTF-8 text; `aux` is MORI_ASCII when known to contain only ASCII */
  MK_BYTES,     /* bytes */
  MK_FLOAT,     /* a Float */
  MK_WIDE,      /* an Int that does not fit in 63 bits */
  MK_SIZED,     /* a sized integer such as UInt8; `aux` says which */
  MK_RANGE,     /* `aux` is 1 for `a..=b` and 0 for `a..<b` */
  MK_HANDLE,    /* a capability; `tag` says which */
  MK_MAP,       /* a map, in rt_map.c; `n` is its count of entries */
  MK_BIG,       /* a BigInt, laid out as mori_big; `n` is its count of limbs */
  MK_DECIMAL,   /* a Decimal, laid out as mori_big (rt_big.c, D0072) */
  MK_REGEX,     /* a regex's program, laid out as mori_regex; always static (rt_regex.c) */
  MK_LAYOUT,    /* a binary literal or pattern's static layout (rt_bytes.c) */
  MK_DURATION,  /* a Duration, in nanoseconds, laid out as mori_int64 (rt_time.c) */
  MK_INSTANT,   /* an Instant, in nanoseconds since its clock began, laid out the same way */
  MK_REF,       /* a Ref: shared, and the first member of its process (rt_proc.c) */
  MK_TASK,      /* a call's reply, which `await` waits for (rt_proc.c) */
  MK_MONITOR,   /* a Monitor, laid out as mori_monitor (rt_internal.h) */
};

typedef struct mori_block {
  int32_t rc;   /* references to it, or 0 for a static block */
  uint8_t kind; /* enum mori_kind */
  uint8_t aux;
  uint16_t tag; /* on a String, a possible map index plus one; on a Map, a capacity hint */
  uint32_t n;   /* how many values follow, for the kinds made of values */
  uint32_t cap; /* a list's capacity, or a string's in bytes once it has grown (rt_text.c) */
} mori_block;

#define MORI_BLOCK(v) ((mori_block *)(uintptr_t)(v))
#define MORI_FIELDS(v) ((mv *)(MORI_BLOCK(v) + 1))
#define MORI_VALUE(p) ((mv)(uintptr_t)(p))

/* A double kept in a value's place. */
static inline mv mori_double_bits(double d) {
  mv bits;
  memcpy(&bits, &d, sizeof bits);
  return bits;
}
static inline double mori_bits_double(mv bits) {
  double d;
  memcpy(&d, &bits, sizeof d);
  return d;
}

/* A record's field declared `Float` holds the Float's double (D0127). The record's `tag` has
   a bit for each such field, among the first 16, so that what walks a block's values without
   knowing its type can leave them out. Core's types tell compiled code which they are. */
#define MORI_DOUBLE_FIELDS 16
static inline uint32_t mori_double_fields(const mori_block *b) {
  return b->kind == MK_RECORD ? b->tag : 0;
}
/* How many of a constructor's, record's, tuple's or list's values a program sees: all but a
   json.Value's digits. */
#define MORI_DIGITS 1
static inline uint32_t mori_seen_fields(const mori_block *b) {
  return b->kind == MK_CON && b->aux == MORI_DIGITS ? 1 : b->n;
}
/* Whether bit [i] of [fields], from mori_double_fields, is set. */
static inline bool mori_holds_double(uint32_t fields, uint32_t i) {
  return i < MORI_DOUBLE_FIELDS && ((fields >> i) & 1);
}

typedef struct { mori_block h; size_t len; char data[]; } mori_string;
typedef struct { mori_block h; double d; } mori_float;
typedef struct { mori_block h; int64_t i; } mori_int64;
typedef struct { mori_block h; int64_t start, stop; } mori_range;

#define MORI_STRING(v) ((mori_string *)(uintptr_t)(v))

/* A BigInt, or a Decimal's units, which are worth units / 10^places: a sign and a magnitude
   in `n` limbs, least significant first, none of them a leading zero. */
typedef struct {
  mori_block h;
  int32_t places;
  int32_t negative;
  uint32_t limbs[];
} mori_big;

/* A regex literal, compiled by the compiler to a program for rt_regex.c's matcher (D0100).
   An instruction reads the byte `x` (R_BYTE) or a byte in set `x` (R_SET), goes on at `x`
   and then at `y` (R_SPLIT), goes to `x` (R_JUMP), notes the position in capture slot `x`
   (R_SAVE), goes on only where assertion `x` holds (R_CHECK), or ends a match (R_MATCH).
   R_LOOP and R_LOOP_LAZY start loop `x`, whose body follows and which leaves to `y`;
   R_LOOP_END ends loop `x`'s body, which starts at `y`. */
enum mori_rop {
  R_BYTE, R_SET, R_SPLIT, R_JUMP, R_SAVE, R_CHECK, R_LOOP, R_LOOP_LAZY, R_LOOP_END, R_MATCH
};
enum mori_rcheck { R_BOL, R_EOL, R_BOS, R_LEOL, R_BOW, R_EOW, R_NOT_BOUND };
typedef struct { int32_t op, x, y; } mori_rinst;
typedef struct {
  mori_block h;
  const mori_rinst *code;
  const uint8_t (*sets)[32]; /* 256 bits each, byte c at bit c % 8 of byte c / 8 */
  const char *const *names;  /* each capture group's name, in the order the groups open */
  const char *source;        /* as written: /pattern/flags */
  size_t source_len;
  uint32_t ninst, ngroups, nloops;
  /* The possible first bytes. With no filter a match may be empty. */
  int16_t first_a, first_b; /* one or two candidates, -1 for an unused slot */
  const char *first_set; /* larger sets, indexed by byte, or NULL */
} mori_regex;

/* A binary layout (D0030). A segment is an integer of 'width' bytes, all the
   remaining bytes, a fixed number of bytes, or as many as an earlier binding.
   'arg' is the integer to match, the byte count or the index of that binding. */
enum mori_segment_kind { B_INT, B_REST, B_COUNT, B_BOUND };
enum mori_segment_action { B_PUT, B_SKIP, B_BIND, B_EQUAL };
typedef struct {
  uint8_t kind, action, width;
  bool is_signed, big_endian;
  uint64_t arg;
} mori_segment;
typedef struct {
  mori_block h;
  const mori_segment *segments;
  uint32_t bindings;
} mori_layout;

/* The sized integers' `aux`, in the order lowering names them. */
enum mori_sized { MS_I8, MS_I16, MS_I32, MS_U8, MS_U16, MS_U32, MS_U64 };

/* The capabilities' `tag`. A Net narrowed by `only` has one field, its hosts; a Server is
   static (rt_http.c). */
enum mori_handle { MH_FS, MH_NET, MH_CLOCK, MH_RANDOM, MH_STDIO, MH_VARS, MH_MANUAL, MH_SERVER, MH_SEEDED,
                   MH_COUNTER };

/* A ManualClock's state and the Clock it hands out (MH_MANUAL), which every reader shares:
   the time it has been moved to, in nanoseconds since its zero (rt_proc.c). */
typedef struct { mori_block h; int64_t now; } mori_manual;

/* {1 Immediates} */

#define MORI_UNIT ((mv)0x2)
#define MORI_FALSE ((mv)0x6)
#define MORI_TRUE ((mv)0xA)
#define MORI_MAP_GAP ((mv)0xE) /* private, never a Mori value */
#define MORI_BOOL(b) ((b) ? MORI_TRUE : MORI_FALSE)

#define MORI_SMALL_MIN (-((int64_t)1 << 62))
#define MORI_SMALL_MAX (((int64_t)1 << 62) - 1)

/* Branch hints for the paths generated code nearly always takes, so the compiler lays them
   out straight. */
#define MORI_LIKELY(c) __builtin_expect(!!(c), 1)
#define MORI_UNLIKELY(c) __builtin_expect(!!(c), 0)

static inline bool mori_is_ptr(mv v) { return (v & 3) == 0; }
static inline bool mori_is_small(mv v) { return (v & 1) != 0; }
static inline int64_t mori_small_value(mv v) { return (int64_t)v >> 1; }
static inline mv mori_small(int64_t n) { return ((uint64_t)n << 1) | 1; }

/* {1 Where a process is}

   Each process runs on a stack of its own, in a region of the address space aligned to its
   size, and the top of the region keeps what generated code needs of the process: what is
   left of its slice, the heap its new blocks go to, and the calls it is inside. Processes
   move between the scheduler's threads (rt_sched.c, D0111), so this is found from the stack
   pointer rather than kept in thread-local storage, whose address a C compiler may keep
   across a call that returns on another thread. */

#define MORI_RUNTIME UINT32_MAX

/* Call sites are static strings, numbered from the outermost call. The runtime's own
   call of main counts towards the limit but has no site. The extra slot is for the
   place that crashed, even when the trace is full (D0073). */
#define MORI_MAX_CALLS 1000000
typedef struct {
  unsigned depth;
  const char *sites[MORI_MAX_CALLS + 1];
} mori_trace;

#define MORI_REGION ((uintptr_t)1 << 30)

typedef struct mori_here {
  int32_t reductions;         /* left in the slice (rt_sched.c) */
  uint32_t owner;             /* the process whose heap new blocks go to, or MORI_RUNTIME */
  struct mori_proc *proc;     /* the process, or NULL on a scheduler thread's own stack */
  struct mori_worker *worker; /* the scheduler thread it runs on now */
  bool ended;                 /* another process ended this stack's life while it ran */
  struct mori_c_callback *callback; /* the callback from C it runs, innermost, or NULL */
  mori_trace trace;
} mori_here_t;

/* Rounded up, so that the stack below it stays aligned. */
#define MORI_HERE_SIZE ((sizeof(mori_here_t) + 63) & ~(size_t)63)

static inline mori_here_t *mori_here(void) {
  uintptr_t sp;
#if defined(__x86_64__)
  __asm__("movq %%rsp, %0" : "=r"(sp));
#elif defined(__aarch64__)
  __asm__("mov %0, sp" : "=r"(sp));
#else
#error "mori's runtime runs only on x86-64 and arm64"
#endif
  return (mori_here_t *)((sp | (MORI_REGION - 1)) + 1 - MORI_HERE_SIZE);
}

/* The process whose heap new blocks go to: the running one, or MORI_RUNTIME. */
#define mori_owner (mori_here()->owner)

/* {1 Counting}

   Each counted block is in the heap of one process, and only that process counts it, so its
   count needs no atomics (D0108). A block that processes share, a Task or a ManualClock, has
   a negative count instead, which any of them changes atomically: -1 is one reference
   (D0111). A static block's count is 0. A count's sign never changes while anyone holds the
   block, so reading a shared one as it changes still takes the right branch; under
   ThreadSanitizer the read is atomic, so that it says so too. A build with MORI_CHECK_LEAKS
   writes the owner before each block and checks it at every count of a block of one heap. */

#if defined(__SANITIZE_THREAD__)
#define MORI_TSAN 1
#elif defined(__has_feature)
#if __has_feature(thread_sanitizer)
#define MORI_TSAN 1
#endif
#endif

#ifdef MORI_TSAN
#define MORI_RC(b) __atomic_load_n(&(b)->rc, __ATOMIC_RELAXED)
#else
#define MORI_RC(b) ((b)->rc)
#endif

void mori_free(mori_block *b);
/* One reference fewer to a shared block, which the last frees. */
void mori_drop_shared(mori_block *b);

#ifdef MORI_CHECK_LEAKS
_Noreturn void mori_not_mine(const mori_block *b);
static inline void mori_check_owner(const mori_block *b) {
  uint32_t owner = ((const uint32_t *)b)[-4];
  uint32_t counter = mori_owner;
  if (MORI_UNLIKELY(owner != counter) && owner != MORI_RUNTIME && counter != MORI_RUNTIME)
    mori_not_mine(b);
}
#define MORI_CHECK_OWNER(b) mori_check_owner(b)
#else
#define MORI_CHECK_OWNER(b) ((void)0)
#endif

static inline void mori_dup(mv v) {
  if (mori_is_ptr(v)) {
    mori_block *b = MORI_BLOCK(v);
    int32_t rc = MORI_RC(b);
    if (MORI_LIKELY(rc > 0)) {
      MORI_CHECK_OWNER(b);
      b->rc = rc + 1;
    } else if (rc < 0) __atomic_fetch_sub(&b->rc, 1, __ATOMIC_RELAXED);
  }
}

static inline void mori_drop(mv v) {
  if (mori_is_ptr(v)) {
    mori_block *b = MORI_BLOCK(v);
    int32_t rc = MORI_RC(b);
    if (rc > 1) {
      MORI_CHECK_OWNER(b);
      b->rc = rc - 1;
    } else if (rc == 1) {
      MORI_CHECK_OWNER(b);
      mori_free(b);
    } else if (rc < 0) mori_drop_shared(b);
  }
}

/* Whether none of [n] values is a block, so copying or dropping them needs no counting, as
   for a list of Ints. A block's low bits are 00, so (v | v >> 1) has its low bit clear only
   for a block. Four values a step, in four chains, without a branch for each: gcc does not
   vectorize the plain loop at -O2. */
static inline bool mori_none_are_blocks(const mv *vs, uint32_t n) {
  mv a = 1, b = 1, c = 1, d = 1;
  uint32_t i = 0;
  for (; n - i >= 4; i += 4) {
    a &= vs[i] | (vs[i] >> 1);
    b &= vs[i + 1] | (vs[i + 1] >> 1);
    c &= vs[i + 2] | (vs[i + 2] >> 1);
    d &= vs[i + 3] | (vs[i + 3] >> 1);
  }
  for (; i < n; i++) a &= vs[i] | (vs[i] >> 1);
  return (a & b & c & d & 1) != 0;
}

/* Copies [n] values without counting them, and says whether none was a block, in one pass:
   when one was, the caller counts the copies. */
static inline bool mori_copy_values(mv *restrict to, const mv *restrict from, uint32_t n) {
  mv a = 1, b = 1;
  uint32_t i = 0;
  for (; n - i >= 2; i += 2) {
    mv x = from[i], y = from[i + 1];
    to[i] = x;
    to[i + 1] = y;
    a &= x | (x >> 1);
    b &= y | (y >> 1);
  }
  for (; i < n; i++) {
    to[i] = from[i];
    a &= from[i] | (from[i] >> 1);
  }
  return (a & b & 1) != 0;
}

/* [v] with a new reference, as a field read out of a block is when it is kept. */
static inline mv mori_shared(mv v) {
  mori_dup(v);
  return v;
}

/* Whether the caller holds the only reference, so it may change the block in place. A shared
   block never is. */
static inline bool mori_unique(mv v) { return MORI_RC(MORI_BLOCK(v)) == 1; }

/* {1 Making values} */

mv mori_make(uint8_t kind, uint16_t tag, uint32_t n);
mv mori_nullary(uint16_t tag);
mv mori_int(int64_t n);
int64_t mori_int_value(mv v);
mv mori_float_new(double d);
double mori_float_value(mv v);
mv mori_sized_new(uint8_t which, int64_t n);
mv mori_string_new(const char *data, size_t len);
mv mori_string_alloc(size_t len);
mv mori_bytes_new(const char *data, size_t len);
mv mori_list_alloc(uint32_t n);
mv mori_tuple2(mv a, mv b);
mv mori_some(mv v);
mv mori_none(void);

/* A primitive that gives an Option gives what is in it, with a reference of its own, or
   MORI_NOTHING, which is no value, so the compiled code need not make a block that it would only
   take apart (D0135). mori_option makes the block where one is needed. */
#define MORI_NOTHING ((mv)0)
static inline mv mori_option(mv found) {
  return found == MORI_NOTHING ? mori_none() : mori_some(found);
}

/* A record, tuple or constructor with one field changed. Consumes `target` and `value`. */
mv mori_update(mv target, uint32_t index, mv value);

/* `container` without its reference to `held`, which was read from its place [k], when the
   container is the caller's alone and nothing but the two holds `held` (lib/native/vacate.ml,
   D0128). The caller stores to that place before anything looks at it. */
static inline mv mori_vacate(mv container, uint64_t k, mv held) {
  if (mori_unique(container) && k < MORI_BLOCK(container)->n &&
      MORI_FIELDS(container)[k] == held && mori_is_ptr(held) && MORI_RC(MORI_BLOCK(held)) == 2) {
    MORI_FIELDS(container)[k] = MORI_UNIT;
    MORI_BLOCK(held)->rc = 1;
  }
  return container;
}

/* {1 Reuse}

   Perceus's reuse (lib/native/reuse.ml, D0096). A block that a match takes apart, and that
   nothing else holds, keeps its memory as a token, and the next block built takes it. A
   token is that memory or 0. The fields the match read were read without a count: they now
   belong to the variables that read them, so only the other fields are dropped. */

static inline void mori_drop_fields_except(mv x, uint64_t read) {
  uint32_t n = MORI_BLOCK(x)->n;
  read |= mori_double_fields(MORI_BLOCK(x));
  for (uint32_t i = 0; i < n; i++)
    if (i >= 64 || !((read >> i) & 1)) mori_drop(MORI_FIELDS(x)[i]);
}
/* One reference fewer to a block that is not the caller's alone. */
static inline void mori_release_shared(mv x) {
  mori_block *b = MORI_BLOCK(x);
  int32_t rc = MORI_RC(b);
  if (rc > 1) b->rc = rc - 1;
  else if (rc < 0) mori_drop_shared(b);
}
void mori_token_free(mv token);
/* mori_make, in the token's memory when it has room for [n] fields. */
static inline mv mori_reuse(mv token, uint8_t kind, uint16_t tag, uint32_t n) {
  if (MORI_LIKELY(token != 0)) {
    mori_block *b = MORI_BLOCK(token);
    if (MORI_LIKELY(b->cap >= n)) {
      b->kind = kind;
      b->aux = 0;
      b->tag = tag;
      b->n = n;
      return token;
    }
    mori_token_free(token);
  }
  return mori_make(kind, tag, n);
}

/* {1 Crashing}

   A crash prints its message and the calls it happened inside, then ends the program
   with status 101, as `mori run` does. `site` reads "file.mori:3:5 in fn(_:)". */

_Noreturn void mori_crash(const char *site, const char *fmt, ...);
_Noreturn void mori_panic(mv message, const char *site);

/* The calls the running process is inside (mori_here_t). A function finds them once, as it
   starts, and passes them to each of its calls' mori_enter and mori_leave: found at every
   call, they made fibonacci's body too big for gcc to inline its recursion into itself, and
   it ran 75% slower. They live on the process's stack, so they stay put when it moves to
   another thread. */
#define mori_calls (mori_here()->trace)

static inline unsigned mori_enter(mori_trace *calls, const char *site) {
  unsigned depth = calls->depth;
  if (MORI_UNLIKELY(depth == MORI_MAX_CALLS))
    mori_crash(site, "the stack overflowed: more than %d calls inside one another", MORI_MAX_CALLS);
  calls->sites[depth] = site;
  calls->depth = depth + 1;
  return depth;
}

static inline void mori_leave(mori_trace *calls, unsigned depth) { calls->depth = depth; }

/* {1 Reductions}

   A program that spawns actors counts each call and loop step, as the interpreter does: a
   process that has made its slice of them lets the others run (rt_sched.c). */

void mori_yield(void);

static inline mv mori_tick(void) {
  mori_here_t *here = mori_here();
  if (MORI_UNLIKELY(--here->reductions <= 0)) mori_yield();
  return MORI_UNIT;
}

/* {1 Batched Float searches}

   A sum of Float searches runs eight of them at a time (Emit.float_search) where that is faster.
   A build is for plain x86-64, so whether the processor has AVX2 is asked as the program runs
   (D0139). Without it, or on another processor, clang splits the vectors of the portable kernel
   well, but gcc took 3.7 times as long with it as with the scalar loop, unless built for
   AVX-512, which holds one whole. For tests, MORI_SIMD keeps gcc's portable kernel,
   MORI_NO_AVX2 leaves out the other, and MORI_NO_SIMD leaves out both. */
#if !defined(MORI_NO_SIMD) && !defined(MORI_NO_AVX2) && defined(__GNUC__) && \
    defined(__x86_64__) && !defined(__AVX512F__)
#define MORI_AVX2_SEARCH 1
#else
#define MORI_AVX2_SEARCH 0
#endif
#if !defined(MORI_NO_SIMD) && \
    (defined(__clang__) || (defined(__GNUC__) && (defined(__AVX512F__) || defined(MORI_SIMD))))
#define MORI_WIDE_SEARCH 1
#else
#define MORI_WIDE_SEARCH 0
#endif

#ifdef __AVX2__
#define MORI_HAS_AVX2 true
#else
#define MORI_HAS_AVX2 (__builtin_cpu_supports("avx2") != 0)
#endif
#if MORI_AVX2_SEARCH && MORI_WIDE_SEARCH
#define MORI_CAN_SEARCH true
#define MORI_SEARCH(name, in, counts) \
  (MORI_HAS_AVX2 ? name##_avx2(in, counts) : name##_wide(in, counts))
#elif MORI_AVX2_SEARCH
#define MORI_CAN_SEARCH MORI_HAS_AVX2
#define MORI_SEARCH(name, in, counts) name##_avx2(in, counts)
#else
#define MORI_CAN_SEARCH true
#define MORI_SEARCH(name, in, counts) name##_wide(in, counts)
#endif

/* A bounded run of pure arithmetic has no observable work between ticks.
   Charge the exact number before using the result, yielding at each boundary. */
static inline void mori_ticks(int32_t ticks) {
  mori_here_t *here = mori_here();
  while (MORI_UNLIKELY(ticks >= here->reductions)) {
    ticks -= here->reductions;
    mori_yield();
  }
  here->reductions -= ticks;
}

/* {1 Globals}

   A constant or a protocol's dictionary is computed the first time it is read, as the
   interpreter does, and its cell keeps it until the program ends. */

typedef struct { mv value; uint64_t state; } mori_global;

mv mori_global_force(mori_global *g, mv (*init)(void), const char *name);

/* A global's state is READY only once its value is static, and read as the threads it was
   computed on wrote it. */
static inline mv mori_global_get(mori_global *g, mv (*init)(void), const char *name) {
  if (__atomic_load_n(&g->state, __ATOMIC_ACQUIRE) == 2) return g->value;
  return mori_global_force(g, init, name);
}

void mori_global_release(mori_global *g);

/* {1 Closures}

   A closure's code takes the closure itself, which it reads its captured values from,
   then the arguments, which it owns. The caller keeps the closure. */

typedef mv (*mori_fn0)(mv);
typedef mv (*mori_fn1)(mv, mv);
typedef mv (*mori_fn2)(mv, mv, mv);
typedef mv (*mori_fn3)(mv, mv, mv, mv);
typedef mv (*mori_fn4)(mv, mv, mv, mv, mv);

#define MORI_CODE(f) ((void *)(uintptr_t)MORI_FIELDS(f)[0])

mv mori_closure(void *code, uint32_t captured);

static inline mv mori_apply0(mv f) { return ((mori_fn0)MORI_CODE(f))(f); }
static inline mv mori_apply1(mv f, mv a) { return ((mori_fn1)MORI_CODE(f))(f, a); }
static inline mv mori_apply2(mv f, mv a, mv b) { return ((mori_fn2)MORI_CODE(f))(f, a, b); }
static inline mv mori_apply3(mv f, mv a, mv b, mv c) {
  return ((mori_fn3)MORI_CODE(f))(f, a, b, c);
}
static inline mv mori_apply4(mv f, mv a, mv b, mv c, mv d) {
  return ((mori_fn4)MORI_CODE(f))(f, a, b, c, d);
}

/* {1 Integers}

   Each operation checks that its result fits, and crashes with "integer overflow" if not.
   The inline paths take two small Ints; the rest go to the `_slow` versions, which also
   handle wide Ints, sized integers and Floats. */

mv mori_add_slow(mv a, mv b, const char *site);
mv mori_sub_slow(mv a, mv b, const char *site);
mv mori_mul_slow(mv a, mv b, const char *site);
mv mori_div(mv a, mv b, const char *site);
mv mori_rem(mv a, mv b, const char *site);
mv mori_pow(mv a, mv b, const char *site);
mv mori_neg(mv a, const char *site);

static inline mv mori_add(mv a, mv b, const char *site) {
  int64_t r;
  /* (2x+1) + 2y is 2(x+y)+1, which overflows 64 bits exactly when x+y leaves 63. */
  if ((a & b & 1) && !__builtin_add_overflow((int64_t)a, (int64_t)(b - 1), &r)) return (mv)r;
  return mori_add_slow(a, b, site);
}

static inline mv mori_sub(mv a, mv b, const char *site) {
  int64_t r;
  if ((a & b & 1) && !__builtin_sub_overflow((int64_t)a, (int64_t)(b - 1), &r)) return (mv)r;
  return mori_sub_slow(a, b, site);
}

static inline mv mori_mul(mv a, mv b, const char *site) {
  int64_t r;
  /* x * 2y is 2xy, even, so setting the low bit tags it. */
  if ((a & b & 1) && !__builtin_mul_overflow((int64_t)a >> 1, (int64_t)(b - 1), &r))
    return (mv)r | 1;
  return mori_mul_slow(a, b, site);
}

/* {1 Equality and order}

   Structural, as the interpreter's Compare: constructors by their tag, then their fields;
   records, tuples and lists field by field. Floats equal by IEEE 754's `==`, and order by
   number, with -0.0 and 0.0 equal and every NaN last (D0173). */

bool mori_equal(mv a, mv b);
int mori_compare(mv a, mv b);

/* Two strings, as `==` compares them: the same block, or the same bytes. A character of
   ASCII is one static block (rt_text.c), so two of them are equal only as the same block. */
static inline bool mori_strings_equal(mv a, mv b) {
  const mori_string *x = (const mori_string *)MORI_BLOCK(a), *y = (const mori_string *)MORI_BLOCK(b);
  /* Lengths first: whether two characters are equal is then a compare without a branch,
     which matters as their equality is a coin toss. */
  if (x->len != y->len) return false;
  if (MORI_LIKELY(x->len == 1)) return x->data[0] == y->data[0];
  return a == b || memcmp(x->data, y->data, x->len) == 0;
}
static inline bool mori_both_strings(mv a, mv b) {
  return mori_is_ptr(a) && mori_is_ptr(b) && MORI_BLOCK(a)->kind == MK_STRING &&
         MORI_BLOCK(b)->kind == MK_STRING;
}
static inline mv mori_eq(mv a, mv b) {
  if (a & b & 1) return MORI_BOOL(a == b);
  if (mori_both_strings(a, b)) return MORI_BOOL(mori_strings_equal(a, b));
  return MORI_BOOL(mori_equal(a, b));
}
static inline mv mori_ne(mv a, mv b) {
  if (a & b & 1) return MORI_BOOL(a != b);
  if (mori_both_strings(a, b)) return MORI_BOOL(!mori_strings_equal(a, b));
  return MORI_BOOL(!mori_equal(a, b));
}
/* The operators on two Floats are IEEE 754's, and false when either is a NaN, so none is the opposite
   of another (D0173). */
static inline bool mori_both_floats(mv a, mv b) {
  return mori_is_ptr(a) && mori_is_ptr(b) && MORI_BLOCK(a)->kind == MK_FLOAT &&
         MORI_BLOCK(b)->kind == MK_FLOAT;
}
static inline mv mori_lt(mv a, mv b) {
  if (a & b & 1) return MORI_BOOL((int64_t)a < (int64_t)b);
  if (mori_both_floats(a, b))
    return MORI_BOOL(((const mori_float *)MORI_BLOCK(a))->d < ((const mori_float *)MORI_BLOCK(b))->d);
  return MORI_BOOL(mori_compare(a, b) < 0);
}
static inline mv mori_le(mv a, mv b) {
  if (a & b & 1) return MORI_BOOL((int64_t)a <= (int64_t)b);
  if (mori_both_floats(a, b))
    return MORI_BOOL(((const mori_float *)MORI_BLOCK(a))->d <= ((const mori_float *)MORI_BLOCK(b))->d);
  return MORI_BOOL(mori_compare(a, b) <= 0);
}
static inline mv mori_gt(mv a, mv b) {
  if (a & b & 1) return MORI_BOOL((int64_t)a > (int64_t)b);
  if (mori_both_floats(a, b))
    return MORI_BOOL(((const mori_float *)MORI_BLOCK(a))->d > ((const mori_float *)MORI_BLOCK(b))->d);
  return MORI_BOOL(mori_compare(a, b) > 0);
}
static inline mv mori_ge(mv a, mv b) {
  if (a & b & 1) return MORI_BOOL((int64_t)a >= (int64_t)b);
  if (mori_both_floats(a, b))
    return MORI_BOOL(((const mori_float *)MORI_BLOCK(a))->d >= ((const mori_float *)MORI_BLOCK(b))->d);
  return MORI_BOOL(mori_compare(a, b) >= 0);
}
static inline mv mori_not(mv a) { return a == MORI_TRUE ? MORI_FALSE : MORI_TRUE; }

/* `min` and `max`, which order by structure as `Ord` always does, so their dictionary goes
   unread. The smaller or larger comes back as a new reference; two small Ints need none. */
mv mori_p_min(mv dict, mv a, mv b);
mv mori_p_max(mv dict, mv a, mv b);
static inline mv mori_min(mv dict, mv a, mv b) {
  if (a & b & 1) return (int64_t)b < (int64_t)a ? b : a;
  return mori_p_min(dict, a, b);
}
static inline mv mori_max(mv dict, mv a, mv b) {
  if (a & b & 1) return (int64_t)b > (int64_t)a ? b : a;
  return mori_p_max(dict, a, b);
}

/* {1 Integers' bits}

   What wraps, and the bits of an integer (D0129), on its 64 bits: an Int, or a sized integer as
   mori_sized_new takes it. [which] is its type, or MS_INT for an Int, which an Int64 is too.
   Compiled code gives a constant for it, so only the one case is left. */

#define MS_INT 7

static inline int mori_int_width(uint8_t which) {
  switch (which) {
  case MS_I8: case MS_U8: return 8;
  case MS_I16: case MS_U16: return 16;
  case MS_I32: case MS_U32: return 32;
  default: return 64;
  }
}
/* The low bits of [n] that the type holds, read with its sign. */
static inline int64_t mori_int_wrap(uint8_t which, int64_t n) {
  switch (which) {
  case MS_I8: return (int8_t)n;
  case MS_I16: return (int16_t)n;
  case MS_I32: return (int32_t)n;
  case MS_U8: return (uint8_t)n;
  case MS_U16: return (uint16_t)n;
  case MS_U32: return (uint32_t)n;
  default: return n;
  }
}
static inline bool mori_int_unsigned(uint8_t which) { return which >= MS_U8 && which <= MS_U64; }

static inline int64_t mori_wrapping_add(uint8_t which, int64_t a, int64_t b) {
  return mori_int_wrap(which, (int64_t)((uint64_t)a + (uint64_t)b));
}
static inline int64_t mori_wrapping_sub(uint8_t which, int64_t a, int64_t b) {
  return mori_int_wrap(which, (int64_t)((uint64_t)a - (uint64_t)b));
}
static inline int64_t mori_wrapping_mul(uint8_t which, int64_t a, int64_t b) {
  return mori_int_wrap(which, (int64_t)((uint64_t)a * (uint64_t)b));
}
static inline int64_t mori_bit_not(uint8_t which, int64_t a) { return mori_int_wrap(which, ~a); }

/* C leaves a shift by its operand's width or more undefined, so one crashes in both tiers. */
_Noreturn __attribute__((cold)) void mori_crash_shift(uint8_t which, int64_t count, const char *site);
static inline void mori_shift_check(uint8_t which, int64_t count, const char *site) {
  if (MORI_UNLIKELY((uint64_t)count >= (uint64_t)mori_int_width(which)))
    mori_crash_shift(which, count, site);
}
static inline int64_t mori_shl(uint8_t which, int64_t a, int64_t count, const char *site) {
  mori_shift_check(which, count, site);
  return mori_int_wrap(which, (int64_t)((uint64_t)a << count));
}
static inline int64_t mori_shr(uint8_t which, int64_t a, int64_t count, const char *site) {
  mori_shift_check(which, count, site);
  return mori_int_unsigned(which) ? (int64_t)((uint64_t)a >> count) : a >> count;
}

/* An Int as a sized integer, which crashes when it does not fit, as overflow does. */
_Noreturn __attribute__((cold)) void mori_crash_overflow(const char *site);
static inline int64_t mori_sized_from(uint8_t which, int64_t n, const char *site) {
  bool fits = which == MS_U64 ? n >= 0 : mori_int_wrap(which, n) == n;
  if (MORI_UNLIKELY(!fits)) mori_crash_overflow(site);
  return n;
}
/* And back: only a UInt64 past Int's largest does not fit. */
static inline int64_t mori_sized_to_int(uint8_t which, int64_t n, const char *site) {
  if (MORI_UNLIKELY(which == MS_U64 && n < 0)) mori_crash_overflow(site);
  return n;
}
/* A UInt64 past Int's largest is halved, converted and doubled, as Prims_bytes does. */
static inline double mori_sized_to_float(uint8_t which, int64_t n) {
  return which == MS_U64 && n < 0 ? (double)((uint64_t)n >> 1) * 2.0 : (double)n;
}

/* {1 Unboxed Ints}

   A variable that the compiler knows holds an `Int` is a plain int64_t (lib/native/rep.ml,
   D0095). These are its operations, checked as the tagged ones are, and its way in and out
   of a Mori value: tagged when it fits in 63 bits, else a block of its own. */

_Noreturn __attribute__((cold)) void mori_crash_division(const char *site);

static inline mv mori_box_int(int64_t n) {
  if (MORI_LIKELY(n >= MORI_SMALL_MIN && n <= MORI_SMALL_MAX)) return mori_small(n);
  return mori_int(n);
}
/* An Int's value, read without taking the reference. */
static inline int64_t mori_unbox_int(mv v) {
  if (MORI_LIKELY(mori_is_small(v))) return mori_small_value(v);
  return ((const mori_int64 *)(uintptr_t)v)->i;
}
/* An Int's value, giving up the reference. */
static inline int64_t mori_unbox_int_owned(mv v) {
  int64_t n = mori_unbox_int(v);
  mori_drop(v);
  return n;
}

static inline int64_t mori_iadd(int64_t a, int64_t b, const char *site) {
  int64_t r;
  if (__builtin_add_overflow(a, b, &r)) mori_crash_overflow(site);
  return r;
}
static inline int64_t mori_isub(int64_t a, int64_t b, const char *site) {
  int64_t r;
  if (__builtin_sub_overflow(a, b, &r)) mori_crash_overflow(site);
  return r;
}
static inline int64_t mori_imul(int64_t a, int64_t b, const char *site) {
  int64_t r;
  if (__builtin_mul_overflow(a, b, &r)) mori_crash_overflow(site);
  return r;
}
/* Division truncates, as the interpreter's does. */
static inline int64_t mori_idiv(int64_t a, int64_t b, const char *site) {
  if (b == 0) mori_crash_division(site);
  if (a == INT64_MIN && b == -1) mori_crash_overflow(site);
  return a / b;
}
static inline int64_t mori_irem(int64_t a, int64_t b, const char *site) {
  if (b == 0) mori_crash_division(site);
  if (b == -1) return 0;
  return a % b;
}
static inline int64_t mori_ineg(int64_t a, const char *site) {
  if (a == INT64_MIN) mori_crash_overflow(site);
  return -a;
}
int64_t mori_ipow(int64_t a, int64_t n, const char *site);
/* `min` and `max` keep the first of two equal values, as the interpreter's do. */
static inline int64_t mori_imin(int64_t a, int64_t b) { return b < a ? b : a; }
static inline int64_t mori_imax(int64_t a, int64_t b) { return b > a ? b : a; }
mv mori_show_i(int64_t n);

/* {1 Unboxed sized integers}

   A variable that the program computes with as a sized integer is its 64 bits (lib/native/rep.ml,
   D0130), as mori_sized_new takes them: a UInt64 past Int's largest is negative. [which] is its
   type, a constant in compiled code, so only that type's case is left. Each operation is checked
   in the C type of that width, whose overflow a processor reports itself. */

static inline int64_t mori_unbox_sized(mv v) { return ((const mori_int64 *)(uintptr_t)v)->i; }
static inline int64_t mori_unbox_sized_owned(mv v) {
  int64_t n = mori_unbox_sized(v);
  mori_drop(v);
  return n;
}

#define MORI_SIZED_CASE(which, type, overflows) \
  case which: { \
    type r; \
    if (MORI_UNLIKELY(overflows((type)a, (type)b, &r))) mori_crash_overflow(site); \
    return (int64_t)r; \
  }
#define MORI_SIZED_CHECKED(name, overflows) \
  static inline int64_t name(uint8_t which, int64_t a, int64_t b, const char *site) { \
    switch (which) { \
    MORI_SIZED_CASE(MS_I8, int8_t, overflows) \
    MORI_SIZED_CASE(MS_I16, int16_t, overflows) \
    MORI_SIZED_CASE(MS_I32, int32_t, overflows) \
    MORI_SIZED_CASE(MS_U8, uint8_t, overflows) \
    MORI_SIZED_CASE(MS_U16, uint16_t, overflows) \
    MORI_SIZED_CASE(MS_U32, uint32_t, overflows) \
    default: \
    MORI_SIZED_CASE(MS_U64, uint64_t, overflows) \
    } \
  }
MORI_SIZED_CHECKED(mori_sized_add, __builtin_add_overflow)
MORI_SIZED_CHECKED(mori_sized_sub, __builtin_sub_overflow)
MORI_SIZED_CHECKED(mori_sized_mul, __builtin_mul_overflow)

/* A quotient fits its type, but for the smallest signed number's by -1. */
static inline int64_t mori_sized_div(uint8_t which, int64_t a, int64_t b, const char *site) {
  if (MORI_UNLIKELY(b == 0)) mori_crash_division(site);
  if (which == MS_U64) return (int64_t)((uint64_t)a / (uint64_t)b);
  if (mori_int_unsigned(which)) return (int64_t)((uint32_t)a / (uint32_t)b);
  int64_t r = a / b;
  if (MORI_UNLIKELY(mori_int_wrap(which, r) != r)) mori_crash_overflow(site);
  return r;
}
static inline int64_t mori_sized_rem(uint8_t which, int64_t a, int64_t b, const char *site) {
  if (MORI_UNLIKELY(b == 0)) mori_crash_division(site);
  if (which == MS_U64) return (int64_t)((uint64_t)a % (uint64_t)b);
  if (mori_int_unsigned(which)) return (int64_t)((uint32_t)a % (uint32_t)b);
  return a % b;
}
static inline int64_t mori_sized_neg(uint8_t which, int64_t a, const char *site) {
  return mori_sized_sub(which, 0, a, site);
}
int64_t mori_sized_ipow(uint8_t which, int64_t a, int64_t n, const char *site);
/* Whether [a] orders before [b]. */
static inline bool mori_sized_before(uint8_t which, int64_t a, int64_t b) {
  return which == MS_U64 ? (uint64_t)a < (uint64_t)b : a < b;
}
static inline int64_t mori_sized_min(uint8_t which, int64_t a, int64_t b) {
  return mori_sized_before(which, b, a) ? b : a;
}
static inline int64_t mori_sized_max(uint8_t which, int64_t a, int64_t b) {
  return mori_sized_before(which, a, b) ? b : a;
}
mv mori_show_sized(uint8_t which, int64_t n);

/* {1 Unboxed Floats}

   A variable that the program computes with as a `Float` is a plain double (lib/native/rep.ml,
   D0123), and arithmetic on it is C's. */

static inline double mori_unbox_float(mv v) { return ((const mori_float *)(uintptr_t)v)->d; }
/* A Float's value, giving up the reference. */
static inline double mori_unbox_float_owned(mv v) {
  double d = mori_unbox_float(v);
  mori_drop(v);
  return d;
}
/* Whether [a] comes before [b] in the order that `min`, `max` and sorting use, as mori_compare has it
   (D0173). `<` is C's own. */
static inline bool mori_float_before(double a, double b) { return a < b || (b != b && a == a); }
static inline double mori_fmin(double a, double b) { return mori_float_before(b, a) ? b : a; }
static inline double mori_fmax(double a, double b) { return mori_float_before(a, b) ? b : a; }
mv mori_show_float_value(double d);

/* Puts [d] in [slot], a Float's place in a block that nothing else holds: in the old Float's
   own block when nothing else holds that either, which spares making one and freeing one. */
static inline void mori_put_float(mv *slot, double d) {
  mv old = *slot;
  if (MORI_LIKELY(mori_unique(old))) {
    ((mori_float *)(uintptr_t)old)->d = d;
    return;
  }
  *slot = mori_float_new(d);
  mori_drop(old);
}
/* mori_update with a double. Consumes `target`. */
static inline mv mori_update_float(mv target, uint32_t index, double d) {
  if (MORI_UNLIKELY(!mori_unique(target))) return mori_update(target, index, mori_float_new(d));
  mori_put_float(&MORI_FIELDS(target)[index], d);
  return target;
}

/* Field [index] of a record, which holds a double. A build that checks for leaks also checks
   that the record was made with one there. */
static inline double mori_double_field(mv record, uint32_t index) {
#ifdef MORI_CHECK_LEAKS
  if (!mori_holds_double(mori_double_fields(MORI_BLOCK(record)), index))
    mori_crash(NULL, "internal error: field %u holds no double", index);
#endif
  return mori_bits_double(MORI_FIELDS(record)[index]);
}
mv mori_update_double_slow(mv target, uint32_t index, double d);
/* mori_update of such a field. Consumes `target`. */
static inline mv mori_update_double(mv target, uint32_t index, double d) {
#ifdef MORI_CHECK_LEAKS
  (void)mori_double_field(target, index);
#endif
  if (MORI_UNLIKELY(!mori_unique(target))) return mori_update_double_slow(target, index, d);
  MORI_FIELDS(target)[index] = mori_double_bits(d);
  return target;
}

/* {1 Lists, ranges and loops} */

static inline uint32_t mori_length(mv xs) { return MORI_BLOCK(xs)->n; }

/* A list whose `aux` is MORI_FLAT holds no block, as a list of Ints nearly always does, so
   copying it counts nothing, freeing it drops nothing, and writing into it drops nothing.
   A list starts unknown, 0. Copying it learns whether it is flat, as the copy scans its
   elements anyway; anything that writes a block into a list makes it unknown again. */
#define MORI_FLAT 1

/* A list whose `aux` is MORI_DOUBLES is a list of Floats that holds their bits in place of
   blocks (D0126), so reading and writing one touches no other memory. Whatever makes a list
   of Floats marks it so where it can, by its first element, but may leave it a list of
   blocks: what reads a list whose elements may be Floats asks which it is. Such a list
   holds no block, so copying and freeing it is as for a flat one. */
#define MORI_DOUBLES 2
static inline bool mori_doubles(mv xs) { return MORI_BLOCK(xs)->aux == MORI_DOUBLES; }

/* A list of sized integers holds their 64 bits in the same way (D0131), with its `aux` saying
   which type they are: [which] is an MS_ constant. Such a list and one of doubles are raw. */
#define MORI_SIZED_LIST(which) (MORI_DOUBLES + 1 + (which))
static inline bool mori_raw(mv xs) { return MORI_BLOCK(xs)->aux >= MORI_DOUBLES; }
static inline uint8_t mori_raw_sized(uint8_t aux) { return (uint8_t)(aux - MORI_SIZED_LIST(0)); }

/* The `aux` of a raw list that holds values such as [x], or 0 when lists hold them as they are. */
static inline uint8_t mori_raw_kind(mv x) {
  if (!mori_is_ptr(x)) return 0;
  const mori_block *b = MORI_BLOCK(x);
  if (b->kind == MK_FLOAT) return MORI_DOUBLES;
  return b->kind == MK_SIZED ? (uint8_t)MORI_SIZED_LIST(b->aux) : 0;
}
/* What a raw list holds for [x], a Float or a sized integer, given up. */
static inline mv mori_raw_owned(mv x) {
  mv bits = MORI_BLOCK(x)->kind == MK_FLOAT ? mori_double_bits(mori_unbox_float(x))
                                            : (mv)mori_unbox_sized(x);
  mori_drop(x);
  return bits;
}
/* And back: the value for what a raw list with this [aux] holds. */
static inline mv mori_raw_value(uint8_t aux, mv bits) {
  if (aux == MORI_DOUBLES) return mori_float_new(mori_bits_double(bits));
  return mori_sized_new(mori_raw_sized(aux), (int64_t)bits);
}
/* Element [k] of a list of doubles. */
static inline double mori_double_at(mv xs, int64_t k) { return mori_bits_double(MORI_FIELDS(xs)[k]); }
/* Element [k] of a list of Floats, however it holds them. */
static inline double mori_float_at(mv xs, int64_t k) {
  return MORI_LIKELY(mori_doubles(xs)) ? mori_double_at(xs, k) : mori_unbox_float(MORI_FIELDS(xs)[k]);
}
/* The same of a list of sized integers. */
static inline int64_t mori_sized_at(mv xs, int64_t k) {
  mv x = MORI_FIELDS(xs)[k];
  return MORI_LIKELY(mori_raw(xs)) ? (int64_t)x : mori_unbox_sized(x);
}
/* Element [k] of any list, as a value with a reference of its own. */
static inline mv mori_element(mv xs, int64_t k) {
  if (MORI_UNLIKELY(mori_raw(xs))) return mori_raw_value(MORI_BLOCK(xs)->aux, MORI_FIELDS(xs)[k]);
  return mori_shared(MORI_FIELDS(xs)[k]);
}

static inline void mori_list_wrote(mv xs, mv x) {
  if (mori_is_ptr(x)) MORI_BLOCK(xs)->aux = 0;
}
/* Puts [x] at [k] of a unique list in place, dropping what was there. */
static inline void mori_list_put(mv xs, uint32_t k, mv x) {
  if (MORI_LIKELY(MORI_BLOCK(xs)->aux == MORI_FLAT)) {
    MORI_FIELDS(xs)[k] = x;
    mori_list_wrote(xs, x);
  } else if (mori_raw(xs)) {
    MORI_FIELDS(xs)[k] = mori_raw_owned(x);
  } else {
    mv old = MORI_FIELDS(xs)[k];
    MORI_FIELDS(xs)[k] = x;
    mori_drop(old);
  }
}

/* The memory of element [k] of [xs], for the block about to be stored there, or 0 unless the
   list and the element are the program's alone (Reuse, D0134). What the element held is
   dropped, and () stands in its place until the store. */
static inline mv mori_list_take_room(mv xs, int64_t k) {
  mori_block *b = MORI_BLOCK(xs);
  if (MORI_UNLIKELY(b->aux != 0 || (uint64_t)k >= b->n || !mori_unique(xs))) return 0;
  mv old = MORI_FIELDS(xs)[k];
  if (!mori_is_ptr(old) || !mori_unique(old) || MORI_BLOCK(old)->kind > MK_TUPLE) return 0;
  mori_drop_fields_except(old, 0);
  MORI_FIELDS(xs)[k] = MORI_UNIT;
  return old;
}

/* `xs` with `x` at its end, consuming both: in place when nothing else holds `xs`, which grows
   by doubling. */
mv mori_list_push(mv xs, mv x);
/* A counted loop that appends its counter, up to the ordinary final iteration. */
mv mori_list_append_range(mv xs, int64_t *counter, int64_t last);
/* The same of what a raw list with this [aux] holds. */
mv mori_list_push_raw(mv xs, uint8_t aux, mv bits);

/* Walk gives a numeric filter one slot per input, so the count before this
   element is always in bounds. Advance only for a match. The length stays
   local to the loop until mori_list_filter_end publishes the result. */
static inline int64_t mori_list_filter_put(mv xs, int64_t n, mv bits, mv keep) {
#ifdef MORI_CHECK_LEAKS
  if (!mori_unique(xs) || (uint64_t)n >= MORI_BLOCK(xs)->cap)
    mori_crash(NULL, "internal error: invalid filter output");
#endif
  MORI_FIELDS(xs)[n] = bits;
  return n + (keep == MORI_TRUE);
}

/* Walk gives map and sorted_by a private output with one slot per input.
   Only the caller's loop can see it until all the slots are filled. */
static inline mv mori_list_fill_number(mv xs, uint8_t aux, mv bits) {
  mori_block *b = MORI_BLOCK(xs);
#ifdef MORI_CHECK_LEAKS
  if (!mori_unique(xs) || b->n >= b->cap ||
      (b->n && b->aux != aux && !(aux == MORI_FLAT && !b->aux)))
    mori_crash(NULL, "internal error: invalid preallocated list");
#endif
  if (aux == MORI_FLAT) {
    /* An Int list stays flat only up to its first wide integer. */
    if (!b->n) b->aux = MORI_FLAT;
    mori_list_wrote(xs, bits);
  } else b->aux = aux;
  MORI_FIELDS(xs)[b->n++] = bits;
  return xs;
}

/* The same for generated code, which mostly appends in a loop to a list with room: only its
   length and the new place are then written. A list with an element already knows what it is:
   a raw one is never given anything but a number of its type, which is a block. */
static inline mv mori_list_appended(mv xs, mv x) {
  mori_block *b = MORI_BLOCK(xs);
  uint32_t n = b->n;
  if (MORI_LIKELY(n != 0 && n < b->cap && !mori_is_ptr(x) && mori_unique(xs))) {
    MORI_FIELDS(xs)[n] = x;
    b->n = n + 1;
    return xs;
  }
  return mori_list_push(xs, x);
}
static inline mv mori_list_appended_raw(mv xs, uint8_t aux, mv bits) {
  mori_block *b = MORI_BLOCK(xs);
  uint32_t n = b->n;
  if (MORI_LIKELY(n < b->cap && b->aux == aux && mori_unique(xs))) {
    MORI_FIELDS(xs)[n] = bits;
    b->n = n + 1;
    return xs;
  }
  return mori_list_push_raw(xs, aux, bits);
}
static inline mv mori_list_appended_float(mv xs, double d) {
  return mori_list_appended_raw(xs, MORI_DOUBLES, mori_double_bits(d));
}
static inline mv mori_list_appended_sized(uint8_t which, mv xs, int64_t n) {
  return mori_list_appended_raw(xs, (uint8_t)MORI_SIZED_LIST(which), (mv)n);
}

mv mori_list_index(mv xs, mv i, const char *site);

static inline mv mori_list_index_fast(mv xs, mv i, const char *site) {
  if (mori_is_small(i)) {
    int64_t k = mori_small_value(i);
    if (k >= 0 && (uint64_t)k < MORI_BLOCK(xs)->n) return mori_element(xs, k);
  }
  return mori_list_index(xs, i, site);
}

/* `xs[i]` without counting the element, for a caller that looks at it only while it holds
   `xs`, which it knows is not raw (lib/native/borrow.ml). */
static inline mv mori_list_index_borrow(mv xs, mv i, const char *site) {
  if (mori_is_small(i)) {
    int64_t k = mori_small_value(i);
    if (k >= 0 && (uint64_t)k < MORI_BLOCK(xs)->n) return MORI_FIELDS(xs)[k];
  }
  /* Out of bounds, as every index too wide to be small is: this crashes. */
  return mori_list_index(xs, i, site);
}

/* `xs[i] = x`, consuming `xs` and `x`: in place when nothing else holds `xs`. */
mv mori_list_set_slow(mv xs, mv i, mv x, const char *site);
_Noreturn void mori_list_out_of_bounds(mv xs, int64_t k, const char *site);

/* The same three with an unboxed index, and a read of an element known to be an Int. A
   negative index is a huge unsigned one, so one compare checks both ends. */
static inline void mori_list_check(mv xs, int64_t k, const char *site) {
  if (MORI_UNLIKELY((uint64_t)k >= MORI_BLOCK(xs)->n)) mori_list_out_of_bounds(xs, k, site);
}
static inline mv mori_list_index_any(mv xs, int64_t k, const char *site) {
  mori_list_check(xs, k, site);
  return mori_element(xs, k);
}
static inline double mori_list_index_float(mv xs, int64_t k, const char *site) {
  mori_list_check(xs, k, site);
  return mori_float_at(xs, k);
}
static inline int64_t mori_list_index_sized(mv xs, int64_t k, const char *site) {
  mori_list_check(xs, k, site);
  return mori_sized_at(xs, k);
}
/* The place of index [k] in [xs], or -1 when it is outside. */
static inline int64_t mori_list_place(mv xs, int64_t k) {
  return (uint64_t)k < mori_length(xs) ? k : -1;
}
/* For a list known not to be raw. */
static inline mv mori_list_index_i(mv xs, int64_t k, const char *site) {
  mori_list_check(xs, k, site);
  mv x = MORI_FIELDS(xs)[k];
  mori_dup(x);
  return x;
}
static inline mv mori_list_index_borrow_i(mv xs, int64_t k, const char *site) {
  mori_list_check(xs, k, site);
  return MORI_FIELDS(xs)[k];
}
static inline int64_t mori_list_index_int(mv xs, int64_t k, const char *site) {
  mori_list_check(xs, k, site);
  return mori_unbox_int(MORI_FIELDS(xs)[k]);
}
/* mori_vacate of a list's element. A number's bits are no reference, whatever they are. */
static inline mv mori_list_vacate(mv xs, int64_t k, mv held) {
  return mori_raw(xs) ? xs : mori_vacate(xs, (uint64_t)k, held);
}
static inline mv mori_list_set(mv xs, mv i, mv x, const char *site) {
  if (mori_is_small(i) && mori_unique(xs)) {
    int64_t k = mori_small_value(i);
    if (k >= 0 && (uint64_t)k < MORI_BLOCK(xs)->n) {
      mori_list_put(xs, (uint32_t)k, x);
      return xs;
    }
  }
  return mori_list_set_slow(xs, i, x, site);
}
static inline mv mori_list_set_i(mv xs, int64_t k, mv x, const char *site) {
  mori_list_check(xs, k, site);
  if (MORI_LIKELY(mori_unique(xs))) {
    mori_list_put(xs, (uint32_t)k, x);
    return xs;
  }
  return mori_list_set_slow(xs, mori_small(k), x, site);
}

/* Whether [v] is a block of this [kind] and [tag] that is the caller's alone: one comparison, as a
   block's header starts with all three. */
static inline bool mori_own_form(mv v, uint8_t kind, uint16_t tag) {
  const mori_block own = {.rc = 1, .kind = kind, .tag = tag};
  uint64_t start;
  _Static_assert(offsetof(mori_block, n) == sizeof start, "a header starts with what is compared");
  memcpy(&start, &own, sizeof start);
  return mori_is_ptr(v) && __atomic_load_n((const uint64_t *)(uintptr_t)v, __ATOMIC_RELAXED) == start;
}
/* The record at [k] in [xs], where another like it may be written over it field by field, or 0
   when anything else holds the list or the record (D0136). */
static inline mv mori_list_own_element(mv xs, int64_t k, uint8_t kind, uint16_t tag) {
  mv old = MORI_FIELDS(xs)[k];
  return MORI_LIKELY(mori_unique(xs) && mori_own_form(old, kind, tag)) ? old : 0;
}
/* Field [i] of a block the caller may change, set to [x], which it consumes. */
static inline void mori_replace_field(mv block, uint32_t i, mv x) {
  mv old = MORI_FIELDS(block)[i];
  MORI_FIELDS(block)[i] = x;
  mori_drop(old);
}

/* `xs[k] = d` with a double. Consumes `xs`. */
static inline mv mori_list_set_float(mv xs, int64_t k, double d, const char *site) {
  mori_list_check(xs, k, site);
  if (MORI_UNLIKELY(!mori_unique(xs)))
    return mori_list_set_slow(xs, mori_small(k), mori_float_new(d), site);
  if (MORI_LIKELY(mori_doubles(xs))) MORI_FIELDS(xs)[k] = mori_double_bits(d);
  else mori_put_float(&MORI_FIELDS(xs)[k], d);
  return xs;
}
/* The same with a sized integer. */
static inline mv mori_list_set_sized(uint8_t which, mv xs, int64_t k, int64_t n, const char *site) {
  mori_list_check(xs, k, site);
  if (MORI_LIKELY(mori_raw(xs) && mori_unique(xs))) {
    MORI_FIELDS(xs)[k] = (mv)n;
    return xs;
  }
  return mori_list_set_slow(xs, mori_small(k), mori_sized_new(which, n), site);
}

/* A loop's fast copy (Bounds, D0097): run when one check, made as the loop starts, shows
   that every index it uses is inside its list, so its reads and writes check nothing. */

/* Whether [lo + off] through [hi + off], with lo <= hi, are all indexes of the list [xs]. */
static inline bool mori_span(int64_t lo, int64_t hi, int64_t off, mv xs) {
  int64_t a, b;
  if (__builtin_add_overflow(lo, off, &a) || __builtin_add_overflow(hi, off, &b)) return false;
  return a >= 0 && b < (int64_t)MORI_BLOCK(xs)->n;
}
/* Element [k] of [xs], known not to be raw, with a reference of its own. */
static inline mv mori_list_at(mv xs, int64_t k) {
  mv x = MORI_FIELDS(xs)[k];
  mori_dup(x);
  return x;
}
/* Whether an Int fits in a tagged word. */
static inline bool mori_fits(int64_t n) { return n >= MORI_SMALL_MIN && n <= MORI_SMALL_MAX; }

/* Bounds has checked that xs is unique and flat, and that mask fits it.
   A constant stride makes the products monotone, so checking both endpoints
   suffices. On overflow leave the original loop to report the first bad step.
   Issue four independent stores at a time, in order even if indices repeat.
   The original loop handles the last one to four steps and the exit. */
static inline int64_t mori_list_store_masked(mv xs, int64_t i, int64_t last,
                                              int64_t stride, uint64_t mask) {
  int64_t product;
  if (!mori_fits(i) || !mori_fits(last) ||
      __builtin_mul_overflow(i, stride, &product) ||
      __builtin_mul_overflow(last, stride, &product)) return i;
  uint64_t step = (uint64_t)stride, pos = (uint64_t)i * step, value = mori_small(i);
  for (; last - i >= 4; i += 4, pos += 4 * step, value += 8)
    for (uint64_t j = 0; j < 4; j++)
      MORI_FIELDS(xs)[(pos + j * step) & mask] = value + 2 * j;
  return i;
}

/* Whether two strings of one length longer than a byte are equal. `const` tells gcc that it
   reads no memory, so a loop that calls it can still keep its values in registers. What it
   reads never changes while the strings are held, as no string is changed once it is made;
   mori_strings_equal_in_loop keeps gcc from moving the call to where they may not be. */
__attribute__((const)) bool mori_strings_equal_long(mv a, mv b);
/* Whether two strings are equal, for a loop's fast copy (D0097): those of one length longer
   than a byte by mori_strings_equal_long, the rest without a call or a branch. An empty
   string's first byte is its NUL. */
static inline bool mori_strings_equal_in_loop(mv a, mv b) {
  const mori_string *x = (const mori_string *)MORI_BLOCK(a), *y = (const mori_string *)MORI_BLOCK(b);
  if (MORI_UNLIKELY((x->len == y->len) & (x->len > 1))) {
    bool same = mori_strings_equal_long(a, b);
    /* A use gcc cannot move, right after the call: gcc may sink a const call down to its
       result's use, past a drop that frees one of the strings, and this leaves it no room. */
    __asm__("" : "+r"(same));
    return same;
  }
  return (x->len == y->len) & (x->data[0] == y->data[0]);
}

/* {1 C functions}

   A C function an `extern` block declares (D0054) is called through a wrapper the program's
   C defines, which converts each argument to its C type and the result back. A C integer
   type is a sized integer, or an Int where the C type is 64 bits and signed (D0104). A
   pointer from `bytes.ptr()` is the bytes themselves; one that C gave is its address, held
   as an Int. */

#define MORI_C_QUOTE_(x) #x
#define MORI_C_QUOTE(x) MORI_C_QUOTE_(x)
/* The symbol of the C function [name] as the platform's assembler spells it: `_name` on
   macOS. The program declares each C function under a name of its own bound to the symbol,
   so a declaration that differs from a header's, or a name a header uses, does not clash. */
#define MORI_C_SYMBOL(name) MORI_C_QUOTE(__USER_LABEL_PREFIX__) name

static inline int64_t mori_c_integer(mv v) {
  if (!mori_is_small(v) && MORI_BLOCK(v)->kind == MK_SIZED) return ((mori_int64 *)(uintptr_t)v)->i;
  return mori_int_value(v);
}

static inline void *mori_c_pointer(mv v) {
  if (!mori_is_small(v) && (MORI_BLOCK(v)->kind == MK_BYTES || MORI_BLOCK(v)->kind == MK_STRING))
    return ((mori_string *)(uintptr_t)v)->data;
  return (void *)(intptr_t)mori_int_value(v);
}


/* A Bytes block C may write for a `var` parameter (D0120), from [b], which the wrapper owns: [b]
   itself when that is the only reference, as reuse writes in place (D0096), and otherwise a
   copy, releasing [b]. The call gives it back as what C wrote. */
static inline mv mori_c_writable(mv b) {
  if (mori_unique(b)) return b;
  mori_string *s = (mori_string *)(uintptr_t)b;
  mv copy = mori_bytes_new(s->data, s->len);
  mori_drop(b);
  return copy;
}

static inline mv mori_c_long(long n) {
  return sizeof(long) == 8 ? mori_int((int64_t)n) : mori_sized_new(MS_I32, (int64_t)n);
}
static inline mv mori_c_ulong(unsigned long n) {
  return mori_sized_new(sizeof(unsigned long) == 8 ? MS_U64 : MS_U32, (int64_t)n);
}
static inline mv mori_c_size(size_t n) {
  return mori_sized_new(sizeof(size_t) == 8 ? MS_U64 : MS_U32, (int64_t)n);
}
static inline mv mori_c_address(void *p) { return mori_int((int64_t)(intptr_t)p); }

/* A `blocking fn` (D0114): its wrapper puts the arguments in a record from mori_c_call_new,
   and `run(call)` calls the C function with them and keeps its result there. The process
   parks while a thread of the blocking pool runs it, but in an actor kept on the main thread,
   which runs it there (D0115). The wrapper frees the record with mori_c_call_free. */
void *mori_c_call_new(size_t size);
void mori_c_blocking(void (*run)(void *call), void *call);
void mori_c_call_free(void *call);

/* Callbacks (D0121). A C function that takes Mori functions passes C a trampoline for each,
   whose call runs the function it was given during the call. The wrapper puts the call's
   frame on its thread's chain (rt_callback.c), where a trampoline finds it by the wrapper's
   id, so a call of the same C function inside the callback hides the outer one's. A crash in
   a callback jumps back to its trampoline, which gives C a zeroed result, as each later
   callback of the call does; the process crashes once C returns. */
typedef struct mori_c_frame {
  struct mori_c_frame *up;
  const void *id;  /* the wrapper's */
  const mv *fns;   /* the functions given, which the caller holds */
  bool crashed;
  const char *site; /* the crash, which the process has when C returns */
  char *text;
  size_t len;
  unsigned depth;
} mori_c_frame;

typedef struct mori_c_callback {
  struct mori_c_callback *up;
  mori_c_frame *frame;
  unsigned depth; /* the calls the process was inside when C called back */
  jmp_buf jump;
} mori_c_callback;

void mori_c_enter(mori_c_frame *f, const void *id, const mv *fns);
void mori_c_leave(mori_c_frame *f);
mori_c_frame *mori_c_frame_of(const void *id);
void mori_c_callback_enter(mori_c_callback *cb, mori_c_frame *f);
void mori_c_callback_leave(mori_c_callback *cb);

/* A `for` loop steps an Int through its collection's positions: a list's indexes, a map's
   entries, or a range's own numbers, from first to last without stepping past the last,
   which may be Int's largest. */
mv mori_iter_empty(mv c);
mv mori_iter_first(mv c);
mv mori_iter_last(mv c);
mv mori_iter_at(mv c, mv i);
static inline mv mori_iter_succ(mv i) {
  if (mori_is_small(i) && i != mori_small(MORI_SMALL_MAX)) return i + 2;
  return mori_int(mori_int_value(i) + 1);
}

/* {1 Running} */

void mori_start(int argc, char **argv, mv (*main)(void), void (*release_globals)(void));

#include "prims.h"

#endif
