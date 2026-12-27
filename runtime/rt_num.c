/* Numbers: checked integer arithmetic, Floats, equality and order, and showing numbers.
   Each mirrors the interpreter's Num, Compare and Prims, so a program prints the same
   built as run. */

#include "mori.h"
#include "rt_internal.h"

#include <inttypes.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static const char *kind_name(mv v) {
  if (mori_is_small(v)) return "an Int";
  if (v == MORI_UNIT) return "()";
  if (v == MORI_TRUE || v == MORI_FALSE) return "a Bool";
  switch ((enum mori_kind)MORI_BLOCK(v)->kind) {
  case MK_CON: return "a constructor";
  case MK_RECORD: return "a record";
  case MK_TUPLE: return "a tuple";
  case MK_LIST: return "a List";
  case MK_CLOSURE: return "a function";
  case MK_STRING: return "a String";
  case MK_BYTES: return "Bytes";
  case MK_FLOAT: return "a Float";
  case MK_WIDE: return "an Int";
  case MK_SIZED: return "a sized integer";
  case MK_RANGE: return "a Range";
  case MK_HANDLE: return "a capability";
  case MK_MAP: return "a Map";
  case MK_BIG: return "a BigInt";
  case MK_DECIMAL: return "a Decimal";
  case MK_REGEX: return "a Regex";
  case MK_LAYOUT: return "a binary layout";
  case MK_DURATION: return "a Duration";
  case MK_INSTANT: return "an Instant";
  case MK_REF: return "a Ref";
  case MK_TASK: return "a Task";
  case MK_MONITOR: return "a Monitor";
  }
  return "an unknown value";
}

_Noreturn void mori_wrong(const char *expected, mv v) {
  mori_crash(NULL, "internal error: expected %s, found %s", expected, kind_name(v));
}

static bool is_int(mv v) { return mori_is_small(v) || (mori_is_ptr(v) && MORI_BLOCK(v)->kind == MK_WIDE); }
static bool is_kind(mv v, enum mori_kind k) { return mori_is_ptr(v) && MORI_BLOCK(v)->kind == k; }

/* {1 Integers} */

_Noreturn static void overflow(const char *site) { mori_crash(site, "integer overflow"); }

void mori_crash_overflow(const char *site) { overflow(site); }
void mori_crash_shift(uint8_t which, int64_t count, const char *site) {
  mori_crash(site, "a shift by %" PRId64 " is out of bounds for an integer of %d bits", count,
             mori_int_width(which));
}
void mori_crash_division(const char *site) { mori_crash(site, "division by zero"); }

typedef enum { ADD, SUB, MUL, DIV, REM } op;

static int64_t int_op(op o, int64_t a, int64_t b, const char *site) {
  int64_t r;
  switch (o) {
  case ADD:
    if (__builtin_add_overflow(a, b, &r)) overflow(site);
    return r;
  case SUB:
    if (__builtin_sub_overflow(a, b, &r)) overflow(site);
    return r;
  case MUL:
    if (__builtin_mul_overflow(a, b, &r)) overflow(site);
    return r;
  case DIV:
    if (b == 0) mori_crash(site, "division by zero");
    if (a == INT64_MIN && b == -1) overflow(site);
    return a / b;
  case REM:
    if (b == 0) mori_crash(site, "division by zero");
    if (b == -1) return 0;
    return a % b;
  }
  return 0;
}

bool mori_sized_fits(uint8_t which, int64_t n) {
  return which == MS_U64 || mori_int_wrap(which, n) == n;
}

/* On what compiled code holds unboxed (mori.h), so the two agree. */
static int64_t sized_op(uint8_t which, op o, int64_t a, int64_t b, const char *site) {
  switch (o) {
  case ADD: return mori_sized_add(which, a, b, site);
  case SUB: return mori_sized_sub(which, a, b, site);
  case MUL: return mori_sized_mul(which, a, b, site);
  case DIV: return mori_sized_div(which, a, b, site);
  case REM: return mori_sized_rem(which, a, b, site);
  }
  return 0;
}

/* Time arithmetic, as Prims.arith has it (D0042): Durations add and subtract, a Duration
   scales by an Int, two Durations divide to an Int, an Instant moves by a Duration, and two
   Instants subtract to the Duration between them. */
static mv time_arith(op o, mv a, mv b, const char *site) {
  int64_t x = mori_nanoseconds(a);
  if (is_kind(a, MK_DURATION) && is_kind(b, MK_DURATION)) {
    int64_t y = mori_nanoseconds(b);
    if (o == ADD || o == SUB) return mori_duration(int_op(o, x, y, site));
    if (o == DIV) return mori_int(int_op(DIV, x, y, site));
  } else if (is_kind(a, MK_DURATION) && is_int(b)) {
    if (o == MUL || o == DIV) return mori_duration(int_op(o, x, mori_int_value(b), site));
  } else if (is_kind(a, MK_INSTANT) && is_kind(b, MK_DURATION)) {
    if (o == ADD || o == SUB) return mori_instant(int_op(o, x, mori_nanoseconds(b), site));
  } else if (is_kind(a, MK_INSTANT) && is_kind(b, MK_INSTANT)) {
    if (o == SUB) return mori_duration(int_op(SUB, x, mori_nanoseconds(b), site));
  }
  mori_wrong("time arithmetic", a);
}

static mv arith(op o, mv a, mv b, const char *site) {
  if (is_int(a) && is_int(b)) return mori_int(int_op(o, mori_int_value(a), mori_int_value(b), site));
  if (is_kind(a, MK_FLOAT) && is_kind(b, MK_FLOAT)) {
    double x = mori_float_value(a), y = mori_float_value(b);
    switch (o) {
    case ADD: return mori_float_new(x + y);
    case SUB: return mori_float_new(x - y);
    case MUL: return mori_float_new(x * y);
    case DIV: return mori_float_new(x / y);
    case REM: return mori_float_new(fmod(x, y));
    }
  }
  if (is_kind(a, MK_SIZED) && is_kind(b, MK_SIZED)) {
    uint8_t which = MORI_BLOCK(a)->aux;
    int64_t x = ((mori_int64 *)(uintptr_t)a)->i, y = ((mori_int64 *)(uintptr_t)b)->i;
    return mori_sized_new(which, sized_op(which, o, x, y, site));
  }
  if ((is_kind(a, MK_DECIMAL) && is_kind(b, MK_DECIMAL)) || (is_kind(a, MK_BIG) && is_kind(b, MK_BIG)))
    return mori_number_arith((int)o, a, b, site);
  if (is_kind(a, MK_DURATION) || is_kind(a, MK_INSTANT)) return time_arith(o, a, b, site);
  mori_wrong("a number", a);
}

mv mori_add_slow(mv a, mv b, const char *site) { return arith(ADD, a, b, site); }
mv mori_sub_slow(mv a, mv b, const char *site) { return arith(SUB, a, b, site); }
mv mori_mul_slow(mv a, mv b, const char *site) { return arith(MUL, a, b, site); }

mv mori_div(mv a, mv b, const char *site) {
  if (a & b & 1) {
    int64_t y = mori_small_value(b);
    if (y != 0 && y != -1) return mori_small(mori_small_value(a) / y);
  }
  return arith(DIV, a, b, site);
}

mv mori_rem(mv a, mv b, const char *site) {
  if (a & b & 1) {
    int64_t y = mori_small_value(b);
    if (y != 0 && y != -1) return mori_small(mori_small_value(a) % y);
  }
  return arith(REM, a, b, site);
}

mv mori_neg(mv a, const char *site) {
  if (is_int(a)) {
    int64_t n = mori_int_value(a);
    if (n == INT64_MIN) overflow(site);
    return mori_int(-n);
  }
  if (is_kind(a, MK_FLOAT)) return mori_float_new(-mori_float_value(a));
  if (is_kind(a, MK_DECIMAL) || is_kind(a, MK_BIG)) return mori_number_neg(a);
  if (is_kind(a, MK_DURATION)) {
    int64_t n = mori_nanoseconds(a);
    if (n == INT64_MIN) overflow(site);
    return mori_duration(-n);
  }
  if (is_kind(a, MK_SIZED)) {
    uint8_t which = MORI_BLOCK(a)->aux;
    return mori_sized_new(which, mori_sized_neg(which, mori_unbox_sized(a), site));
  }
  mori_wrong("a number", a);
}

/* [a ** n] on unboxed Ints, as mori_pow. */
int64_t mori_ipow(int64_t base, int64_t n, const char *site) {
  int64_t acc = 1;
  if (n < 0) mori_crash(site, "negative exponent %" PRId64, n);
  while (n != 0) {
    if (n & 1) acc = int_op(MUL, acc, base, site);
    n = (int64_t)((uint64_t)n >> 1);
    if (n != 0) base = int_op(MUL, base, base, site);
  }
  return acc;
}

/* Sized powers check every product in the base's type, including UInt64. */
int64_t mori_sized_ipow(uint8_t which, int64_t base, int64_t n, const char *site) {
  int64_t acc = 1;
  if (n < 0) mori_crash(site, "negative exponent %" PRId64, n);
  while (n != 0) {
    if (n & 1) acc = mori_sized_mul(which, acc, base, site);
    n >>= 1;
    if (n != 0) base = mori_sized_mul(which, base, base, site);
  }
  return acc;
}

mv mori_pow(mv a, mv b, const char *site) {
  if (!is_int(b)) mori_wrong("an Int", b);
  int64_t n = mori_int_value(b);
  if (is_int(a)) return mori_int(mori_ipow(mori_int_value(a), n, site));
  if (is_kind(a, MK_FLOAT)) return mori_float_new(pow(mori_float_value(a), (double)n));
  if (is_kind(a, MK_BIG) || is_kind(a, MK_DECIMAL)) return mori_number_pow(a, n, site);
  if (!is_kind(a, MK_SIZED)) mori_wrong("a number", a);
  uint8_t which = MORI_BLOCK(a)->aux;
  return mori_sized_new(which, mori_sized_ipow(which, mori_unbox_sized(a), n, site));
}

/* {1 Equality and order} */

/* IEEE 754's total order: the bits as a sign-magnitude integer, as Compare.total_float. */
static int total_float(double x, double y) {
  int64_t a, b;
  memcpy(&a, &x, sizeof a);
  memcpy(&b, &y, sizeof b);
  if (a < 0) a ^= INT64_MAX;
  if (b < 0) b ^= INT64_MAX;
  return (a > b) - (a < b);
}

bool mori_float_before_slow(double a, double b) { return total_float(a, b) < 0; }

static int compare_ints(int64_t a, int64_t b) { return (a > b) - (a < b); }

static int compare_text(mv a, mv b) {
  size_t n = mori_text_len(a), m = mori_text_len(b);
  int c = memcmp(mori_text(a), mori_text(b), n < m ? n : m);
  if (c != 0) return c < 0 ? -1 : 1;
  return compare_ints((int64_t)n, (int64_t)m);
}

static int compare(mv a, mv b, bool keys);

/* Two Floats: with [keys], two equal by `==` are the same. */
static int compare_floats(double p, double q, bool keys) {
  return keys && p == q ? 0 : total_float(p, q);
}

/* Two integers of the sized type [which]. */
static int compare_sized(uint8_t which, int64_t p, int64_t q) {
  if (which == MS_U64) return ((uint64_t)p > (uint64_t)q) - ((uint64_t)p < (uint64_t)q);
  return compare_ints(p, q);
}

/* Lexicographic over two lists of one kind of number, at least one of which is raw. */
static int compare_raw(mv a, mv b, bool keys) {
  uint32_t n = MORI_BLOCK(a)->n, m = MORI_BLOCK(b)->n;
  uint8_t aux = MORI_BLOCK(mori_raw(a) ? a : b)->aux;
  for (uint32_t i = 0; i < n && i < m; i++) {
    int c = aux == MORI_DOUBLES
                ? compare_floats(mori_float_at(a, i), mori_float_at(b, i), keys)
                : compare_sized(mori_raw_sized(aux), mori_sized_at(a, i), mori_sized_at(b, i));
    if (c != 0) return c;
  }
  return compare_ints(n, m);
}

/* Lexicographic over the values after a block's header, a shorter prefix first. */
static int compare_fields(mv a, mv b, bool keys) {
  uint32_t n = mori_seen_fields(MORI_BLOCK(a)), m = mori_seen_fields(MORI_BLOCK(b));
  /* Two records of one type hold doubles in the same fields. */
  uint32_t doubles = mori_double_fields(MORI_BLOCK(a));
  for (uint32_t i = 0; i < n && i < m; i++) {
    mv x = MORI_FIELDS(a)[i], y = MORI_FIELDS(b)[i];
    int c = mori_holds_double(doubles, i)
                ? compare_floats(mori_bits_double(x), mori_bits_double(y), keys)
                : compare(x, y, keys);
    if (c != 0) return c;
  }
  return compare_ints(n, m);
}

/* As Compare.order: with [keys], two Floats equal by `==` are the same, so a map's index
   agrees with equality on 0.0 and -0.0. */
static int compare(mv a, mv b, bool keys) {
  /* Two small Ints order as their tagged words do. */
  if (a & b & 1) return compare_ints((int64_t)a, (int64_t)b);
  if (is_int(a) && is_int(b)) return compare_ints(mori_int_value(a), mori_int_value(b));
  if (!mori_is_ptr(a) || !mori_is_ptr(b)) {
    /* Unit, or Bools: false orders first, as OCaml's Bool.compare. */
    return compare_ints((int64_t)a, (int64_t)b);
  }
  mori_block *x = MORI_BLOCK(a), *y = MORI_BLOCK(b);
  switch ((enum mori_kind)x->kind) {
  case MK_CON:
    if (x->tag != y->tag) return compare_ints(x->tag, y->tag);
    return compare_fields(a, b, keys);
  case MK_LIST:
    if (mori_raw(a) || mori_raw(b)) return compare_raw(a, b, keys);
    return compare_fields(a, b, keys);
  case MK_RECORD:
  case MK_TUPLE:
    return compare_fields(a, b, keys);
  case MK_STRING:
  case MK_BYTES:
    return compare_text(a, b);
  case MK_FLOAT:
    return compare_floats(mori_float_value(a), mori_float_value(b), keys);
  case MK_SIZED:
    return compare_sized(x->aux, mori_unbox_sized(a), mori_unbox_sized(b));
  case MK_RANGE: {
    /* By the numbers they hold, so 1..=3 equals 1..<4 and every empty range is equal. */
    int64_t f1, l1, f2, l2;
    bool some1 = mori_range_ends(a, &f1, &l1), some2 = mori_range_ends(b, &f2, &l2);
    if (!some1 || !some2) return compare_ints(some1, some2);
    if (f1 != f2) return compare_ints(f1, f2);
    return compare_ints(l1, l2);
  }
  case MK_MAP:
    return mori_map_compare(a, b, keys);
  case MK_BIG:
  case MK_DECIMAL:
    return mori_number_compare(a, b);
  case MK_HANDLE:
    return compare_ints(x->tag, y->tag);
  case MK_DURATION:
  case MK_INSTANT:
  case MK_MONITOR:
    return compare_ints(mori_nanoseconds(a), mori_nanoseconds(b));
  case MK_REF:
    return compare_ints(mori_ref_number(a), mori_ref_number(b));
  case MK_TASK:
    /* Tasks have no order; this one only says whether they are the same. */
    return compare_ints((int64_t)(uintptr_t)a, (int64_t)(uintptr_t)b);
  case MK_WIDE:
  case MK_REGEX:
  case MK_LAYOUT:
  case MK_CLOSURE:
    break;
  }
  mori_wrong("values that compare", a);
}

int mori_compare(mv a, mv b) { return compare(a, b, false); }
int mori_compare_keys(mv a, mv b) { return compare(a, b, true); }

bool mori_equal(mv a, mv b) {
  if (mori_is_small(a) || mori_is_small(b)) return a == b;
  if (!mori_is_ptr(a) || !mori_is_ptr(b)) return a == b;
  mori_block *x = MORI_BLOCK(a), *y = MORI_BLOCK(b);
  /* Text first, as the commonest blocks compared: a string is equal to itself, and to a
     string of other bytes only when their lengths agree. */
  if (x->kind == MK_STRING && y->kind == MK_STRING) {
    size_t n = mori_text_len(a);
    return x == y || (n == mori_text_len(b) && memcmp(mori_text(a), mori_text(b), n) == 0);
  }
  switch ((enum mori_kind)x->kind) {
  case MK_LIST:
    if (mori_raw(a) || mori_raw(b)) {
      if (x->n != y->n) return false;
      bool doubles = mori_doubles(a) || mori_doubles(b);
      for (uint32_t i = 0; i < x->n; i++)
        if (doubles ? mori_float_at(a, i) != mori_float_at(b, i)
                    : mori_sized_at(a, i) != mori_sized_at(b, i))
          return false;
      return true;
    }
    /* fall through */
  case MK_CON:
    if (x->tag != y->tag) return false;
    /* fall through */
  case MK_RECORD:
  case MK_TUPLE: {
    uint32_t n = mori_seen_fields(x);
    if (n != mori_seen_fields(y)) return false;
    uint32_t doubles = mori_double_fields(x);
    for (uint32_t i = 0; i < n; i++) {
      mv p = MORI_FIELDS(a)[i], q = MORI_FIELDS(b)[i];
      if (mori_holds_double(doubles, i) ? mori_bits_double(p) != mori_bits_double(q)
                                        : !mori_equal(p, q))
        return false;
    }
    return true;
  }
  case MK_STRING:
  case MK_BYTES:
    return mori_text_len(a) == mori_text_len(b) &&
           memcmp(mori_text(a), mori_text(b), mori_text_len(a)) == 0;
  case MK_FLOAT:
    return mori_float_value(a) == mori_float_value(b);
  case MK_MAP:
    return mori_map_equal(a, b);
  case MK_BIG:
  case MK_DECIMAL:
    return mori_number_compare(a, b) == 0;
  case MK_WIDE:
  case MK_SIZED:
  case MK_RANGE:
  case MK_HANDLE:
  case MK_REGEX:
  case MK_LAYOUT:
  case MK_CLOSURE:
  case MK_DURATION:
  case MK_INSTANT:
  case MK_REF:
  case MK_TASK:
  case MK_MONITOR:
    return mori_compare(a, b) == 0;
  }
  return false;
}

/* {1 Showing} */

mv mori_show_i(int64_t n) {
  char text[32];
  int len = snprintf(text, sizeof text, "%" PRId64, n);
  return mori_string_new(text, (size_t)len);
}

mv mori_show_int(mv n) { return mori_show_i(mori_int_value(n)); }

mv mori_show_sized(uint8_t which, int64_t n) {
  if (which != MS_U64) return mori_show_i(n);
  char text[32];
  int len = snprintf(text, sizeof text, "%" PRIu64, (uint64_t)n);
  return mori_string_new(text, (size_t)len);
}

/* The shortest text that reads back as the same Float, with a point (D0017), as
   Num.float_text writes it. */
mv mori_show_float_value(double f) {
  char text[64];
  int len;
  if (isnan(f)) return mori_string_new("NaN", 3);
  if (f == floor(f) && fabs(f) < 1e16) len = snprintf(text, sizeof text, "%.1f", f);
  else if (isinf(f)) return f > 0 ? mori_string_new("Infinity", 8) : mori_string_new("-Infinity", 9);
  else {
    for (int p = 1;; p++) {
      len = snprintf(text, sizeof text, "%.*g", p, f);
      if (p >= 17 || strtod(text, NULL) == f) break;
    }
  }
  return mori_string_new(text, (size_t)len);
}

/* A built-in type's `show`, as Prims.show writes it. */
mv mori_p_show(mv v) {
  char text[64];
  int len;
  if (is_int(v)) return mori_show_int(v);
  if (v == MORI_UNIT) return mori_string_new("()", 2);
  if (v == MORI_TRUE) return mori_string_new("true", 4);
  if (v == MORI_FALSE) return mori_string_new("false", 5);
  switch ((enum mori_kind)MORI_BLOCK(v)->kind) {
  case MK_FLOAT: return mori_show_float_value(mori_float_value(v));
  case MK_SIZED: return mori_show_sized(MORI_BLOCK(v)->aux, mori_unbox_sized(v));
  case MK_RANGE: {
    mori_range *r = (mori_range *)(uintptr_t)v;
    len = snprintf(text, sizeof text, "%" PRId64 "%s%" PRId64, r->start, r->h.aux ? "..=" : "..<", r->stop);
    return mori_string_new(text, (size_t)len);
  }
  case MK_STRING:
    mori_dup(v);
    return v;
  case MK_BIG:
  case MK_DECIMAL:
    return mori_number_show(v);
  case MK_DURATION:
    return mori_duration_show(mori_nanoseconds(v));
  default: mori_wrong("a value with a built-in Show", v);
  }
}

/* {1 Integers' conversions and bits (D0129)}

   An Int64 is an Int at run time, and the other sized integers are MK_SIZED blocks whose `aux`
   says which. What each does to the 64 bits is in mori.h, which compiled code uses on integers
   it holds unboxed. */

typedef struct { uint8_t which; int64_t n; } integer;

static integer integer_of(mv v) {
  if (is_kind(v, MK_SIZED)) return (integer){MORI_BLOCK(v)->aux, ((mori_int64 *)(uintptr_t)v)->i};
  return (integer){MS_INT, mori_int_value(v)};
}
static mv integer_value(uint8_t which, int64_t n) {
  return which == MS_INT ? mori_int(n) : mori_sized_new(which, n);
}

mv mori_p_sized_to_int(mv v, const char *site) {
  integer a = integer_of(v);
  return mori_int(mori_sized_to_int(a.which, a.n, site));
}
mv mori_p_sized_to_float(mv v) {
  integer a = integer_of(v);
  return mori_float_new(mori_sized_to_float(a.which, a.n));
}

#define FROM(name, which) \
  mv mori_p_##name##_from(mv n, const char *site) { \
    return mori_sized_new(which, mori_sized_from(which, mori_int_value(n), site)); \
  }
FROM(int8, MS_I8)
FROM(int16, MS_I16)
FROM(int32, MS_I32)
FROM(uint8, MS_U8)
FROM(uint16, MS_U16)
FROM(uint32, MS_U32)
FROM(uint64, MS_U64)
mv mori_p_int64_from(mv n, const char *site) {
  (void)site;
  return mori_shared(n);
}

mv mori_p_wrapping_add(mv x, mv y) {
  integer a = integer_of(x), b = integer_of(y);
  return integer_value(a.which, mori_wrapping_add(a.which, a.n, b.n));
}
mv mori_p_wrapping_sub(mv x, mv y) {
  integer a = integer_of(x), b = integer_of(y);
  return integer_value(a.which, mori_wrapping_sub(a.which, a.n, b.n));
}
mv mori_p_wrapping_mul(mv x, mv y) {
  integer a = integer_of(x), b = integer_of(y);
  return integer_value(a.which, mori_wrapping_mul(a.which, a.n, b.n));
}
mv mori_p_bit_and(mv x, mv y) {
  integer a = integer_of(x), b = integer_of(y);
  return integer_value(a.which, a.n & b.n);
}
mv mori_p_bit_or(mv x, mv y) {
  integer a = integer_of(x), b = integer_of(y);
  return integer_value(a.which, a.n | b.n);
}
mv mori_p_bit_xor(mv x, mv y) {
  integer a = integer_of(x), b = integer_of(y);
  return integer_value(a.which, a.n ^ b.n);
}
mv mori_p_bit_not(mv x) {
  integer a = integer_of(x);
  return integer_value(a.which, mori_bit_not(a.which, a.n));
}
mv mori_p_shl(mv x, mv count, const char *site) {
  integer a = integer_of(x);
  return integer_value(a.which, mori_shl(a.which, a.n, mori_int_value(count), site));
}
mv mori_p_shr(mv x, mv count, const char *site) {
  integer a = integer_of(x);
  return integer_value(a.which, mori_shr(a.which, a.n, mori_int_value(count), site));
}

/* {1 C integer types}

   Each is a sized integer as wide as the platform's C type (D0054), or an Int where that is
   64 bits and signed, as an Int64 is. `from` crashes when the number does not fit, as
   overflow does; `to_int()` is mori_p_sized_to_int. */

static mv c_integer(mv n, uint8_t which, const char *site) {
  return mori_sized_new(which, mori_sized_from(which, mori_int_value(n), site));
}

mv mori_p_cint_from(mv n, const char *site) { return c_integer(n, MS_I32, site); }
mv mori_p_cuint_from(mv n, const char *site) { return c_integer(n, MS_U32, site); }
mv mori_p_clong_from(mv n, const char *site) {
  if (sizeof(long) == 8) return mori_shared(n);
  return c_integer(n, MS_I32, site);
}
mv mori_p_culong_from(mv n, const char *site) {
  return c_integer(n, sizeof(unsigned long) == 8 ? MS_U64 : MS_U32, site);
}
mv mori_p_csize_from(mv n, const char *site) {
  return c_integer(n, sizeof(size_t) == 8 ? MS_U64 : MS_U32, site);
}

/* A CFloat is a Float that a C `float` holds exactly (D0119). Rounding to one goes to the
   nearest, and a number at or past the midpoint between `float`'s largest and the next power
   of two becomes an infinity, as IEEE's conversion does; the test keeps C's cast in range. */
mv mori_p_cfloat_from(mv x) {
  double d = mori_float_value(x);
  if (fabs(d) >= 0x1.ffffffp127) return mori_float_new(copysign(INFINITY, d));
  return mori_float_new((double)(float)d);
}
mv mori_p_cfloat_to_float(mv x) { return mori_shared(x); }

/* The C library's, called from here so that no compiler works one out for a constant. */
double mori_sin(double x) { return sin(x); }
double mori_cos(double x) { return cos(x); }
double mori_tan(double x) { return tan(x); }
double mori_exp(double x) { return exp(x); }
double mori_ln(double x) { return log(x); }
double mori_log2(double x) { return log2(x); }
double mori_log10(double x) { return log10(x); }
double mori_atan2(double y, double x) { return atan2(y, x); }

#define ON_FLOAT(name, f) \
  mv mori_p_float_##name(mv x) { return mori_float_new(f(mori_float_value(x))); }
ON_FLOAT(sqrt, sqrt)
ON_FLOAT(floor, floor)
ON_FLOAT(ceil, ceil)
ON_FLOAT(round, rint)
ON_FLOAT(abs, fabs)
ON_FLOAT(sin, sin)
ON_FLOAT(cos, cos)
ON_FLOAT(tan, tan)
ON_FLOAT(exp, exp)
ON_FLOAT(ln, log)
ON_FLOAT(log2, log2)
ON_FLOAT(log10, log10)

mv mori_p_float_atan2(mv y, mv x) {
  return mori_float_new(atan2(mori_float_value(y), mori_float_value(x)));
}

/* C's cast drops the fraction, and is defined only for a number that fits. */
int64_t mori_float_to_int(double x, const char *site) {
  if (!(x >= -0x1p63 && x < 0x1p63))
    mori_crash(site, "%s does not fit in an Int", mori_text(mori_show_float_value(x)));
  return (int64_t)x;
}
mv mori_p_float_to_int(mv x, const char *site) {
  return mori_int(mori_float_to_int(mori_float_value(x), site));
}
mv mori_p_int_to_float(mv n) { return mori_float_new((double)mori_int_value(n)); }

/* C's `%.*f` rounds the exact binary value to nearest, ties to even, as the interpreter's
   Printf does. */
mv mori_p_float_to_fixed(mv f, mv places, const char *site) {
  int64_t p = mori_int_value(places);
  if (p < 0) p = 0;
  /* printf takes an int, and text that long could not be allocated anyway. */
  if (p > INT32_MAX / 2) mori_crash(site, "out of memory");
  double d = mori_float_value(f);
  /* C has its own names for what is not a number. */
  if (!isfinite(d)) return mori_show_float_value(d);
  int len = snprintf(NULL, 0, "%.*f", (int)p, d);
  if (len < 0) mori_crash(site, "out of memory");
  mv s = mori_string_alloc((size_t)len);
  snprintf(MORI_STRING(s)->data, (size_t)len + 1, "%.*f", (int)p, d);
  return s;
}

mv mori_p_min(mv dict, mv a, mv b) {
  (void)dict;
  if (mori_compare(b, a) < 0) {
    mori_dup(b);
    return b;
  }
  mori_dup(a);
  return a;
}

mv mori_p_max(mv dict, mv a, mv b) {
  (void)dict;
  if (mori_compare(b, a) > 0) {
    mori_dup(b);
    return b;
  }
  mori_dup(a);
  return a;
}
