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

/* `b` joins `to`'s heap. */
void mori_adopt(mori_block *b, uint32_t to);
/* `b` is static from now on: it is no longer counted, and never freed. */
void mori_uncount(mori_block *b);

/* `v`, in `to`'s heap: blocks the sender held alone move, and the rest are copied. A Task and
   a capability cross as they are. Consumes `v`. */
mv mori_move(mv v, uint32_t to);
/* A copy of `v` in `to`'s heap, which reads `v` without counting it. */
mv mori_copy(mv v, uint32_t to);
/* Makes `v` static, so any process may read it uncounted: what a constant computes. */
void mori_freeze(mv v);

/* Whether a leak check excuses what process `pid` left: it abandoned frames (rt_proc.c). */
bool mori_proc_excused(uint32_t pid);
/* Process `pid`'s name and number, as crash reports write them, into `out`. */
void mori_proc_label(uint32_t pid, char *out, size_t size);

/* A Monitor: its number, from 1, and its watcher's process (rt_proc.c). */
typedef struct {
  mori_block h;
  int64_t number;
  uint32_t watcher;
} mori_monitor;

/* A map's keys and values, each key followed by its value (rt_map.c). */
mv *mori_map_pairs(mv v);
/* A map with `v`'s entries, which are not counted again: the caller gives them their counts. */
mv mori_map_clone(mv v);

int mori_argc(void);
char **mori_argv(void);
void mori_random_seed(void);

/* A unary constructor takes ownership of its field. In Result, Ok is first. */
static inline mv mori_con1(uint16_t tag, mv x) {
  mv v = mori_make(MK_CON, tag, 1);
  MORI_FIELDS(v)[0] = x;
  return v;
}
static inline mv mori_ok(mv x) { return mori_con1(0, x); }
static inline mv mori_err(mv x) { return mori_con1(1, x); }

/* A string's text, or the text a crash shows for a value that should have been one. */
static inline const char *mori_text(mv s) { return MORI_STRING(s)->data; }
static inline size_t mori_text_len(mv s) { return MORI_STRING(s)->len; }

/* Says, as a crash, that a primitive met a value of a kind it does not take. The checker
   rules this out, so reaching it is a bug in the compiler. */
_Noreturn void mori_wrong(const char *expected, mv v);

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

/* Processes (rt_proc.c). A crash in an actor names it and what it was doing, then ends its life
   rather than the program: mori_crash_heading writes "crash in Name#n handling m: " and says
   whether it did, and mori_crashed ends the life, taking `text`, and returns only in the main
   process. */
bool mori_crash_heading(void);
void mori_crashed(char *text, size_t len);
void mori_procs_start(char *low, char *high);
bool mori_procs_finish(void);
bool mori_proc_guard(const char *at);
void mori_task_release(mori_block *b, void (*drop)(mv));
uint32_t mori_ref_number(mv r);
void mori_sleep(int64_t ns);
void mori_manual_sleep(mv clock, int64_t ns, const char *site);

/* A list of `n` elements, to be filled in by the caller. */
mv mori_list_new(uint32_t n);

/* Appends `x` to `xs`, which it consumes, growing it in place when it is unique. */
mv mori_list_push(mv xs, mv x);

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

/* Maps (rt_map.c): a hash that agrees with mori_compare_keys, a map's entries by position,
   and what equality, order and freeing need. */
uint64_t mori_hash(mv v);
mv mori_map_new(void);
uint32_t mori_map_length(mv m);
mv mori_map_key(mv m, uint32_t i);
mv mori_map_value(mv m, uint32_t i);
mv mori_map_find(mv m, mv k);
bool mori_map_equal(mv a, mv b);
int mori_map_compare(mv a, mv b, bool keys);
void mori_map_release(mori_block *b, void (*drop)(mv));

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
mv mori_show_float_value(double f);

#endif
