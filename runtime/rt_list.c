/* Lists and ranges. A list is one block holding its elements, with room to grow. Updating
   or appending to a list whose count is 1 changes it in place, since no one else can see
   it; otherwise the list is copied first, so every value still never changes where it can
   be seen. A list's methods borrow it, except those that consume it to change it. */

#include "mori.h"
#include "rt_internal.h"

#include <inttypes.h>
#include <stdlib.h>
#include <string.h>

mv mori_list_new(uint32_t n) { return mori_list_alloc(n); }

/* Copy only the retained elements. A list with blocks can have a flat slice. */
static mv list_copy(mv xs, uint32_t start, uint32_t len, uint32_t capacity) {
  mv copy = mori_list_alloc(capacity);
  MORI_BLOCK(copy)->n = len;
  const mv *src = MORI_FIELDS(xs) + start;
  /* A raw list holds no block either, and its copy is raw too. */
  uint8_t aux = MORI_BLOCK(xs)->aux;
  if (aux != 0)
    memcpy(MORI_FIELDS(copy), src, (size_t)len * sizeof(mv));
  else if (mori_copy_values(MORI_FIELDS(copy), src, len))
    aux = MORI_FLAT;
  else
    for (uint32_t i = 0; i < len; i++) mori_dup(src[i]);
  MORI_BLOCK(copy)->aux = aux;
  return copy;
}

/* Room for at least `want` elements, in place when `xs` is unique. Consumes `xs`. */
static mv reserve(mv xs, uint32_t want) {
  mori_block *b = MORI_BLOCK(xs);
  if (mori_unique(xs)) {
    if (b->cap >= want) return xs;
    uint32_t cap = b->cap < 4 ? 4 : b->cap;
    while (cap < want) cap = cap > UINT32_MAX / 2 ? UINT32_MAX : cap * 2;
    b = mori_grow_block(b, sizeof(mori_block) + (size_t)cap * sizeof(mv));
    b->cap = cap;
    return MORI_VALUE(b);
  }
  mv copy = list_copy(xs, 0, b->n, want);
  mori_drop(xs);
  return copy;
}

/* `xs`, consumed, with one more place at its end, for the caller to fill. */
static mv lengthened(mv xs) {
  uint32_t n = mori_length(xs);
  if (n == UINT32_MAX) mori_crash(NULL, "out of memory");
  xs = reserve(xs, n + 1);
  MORI_BLOCK(xs)->n = n + 1;
  return xs;
}

/* An empty list becomes a raw one. */
mv mori_list_push_raw(mv xs, uint8_t aux, mv bits) {
  uint32_t n = mori_length(xs);
  xs = lengthened(xs);
  if (n == 0) MORI_BLOCK(xs)->aux = aux;
  MORI_FIELDS(xs)[n] = mori_raw(xs) ? bits : mori_raw_value(aux, bits);
  return xs;
}

mv mori_list_push(mv xs, mv x) {
  uint32_t n = mori_length(xs);
  /* Nearly every push is of something else to a list that is not empty. */
  if (MORI_UNLIKELY(n == 0 || mori_is_ptr(x))) {
    uint8_t aux = n == 0 ? mori_raw_kind(x) : MORI_BLOCK(xs)->aux;
    if (aux >= MORI_DOUBLES) return mori_list_push_raw(xs, aux, mori_raw_owned(x));
  }
  xs = lengthened(xs);
  if (n == 0) MORI_BLOCK(xs)->aux = MORI_FLAT;
  MORI_FIELDS(xs)[n] = x;
  mori_list_wrote(xs, x);
  return xs;
}

/* {1 Indexing} */

/* The element's position, or -1 when `i` is outside the list. */
static int64_t position(mv xs, mv i) {
  if (!mori_is_small(i)) return -1;
  int64_t k = mori_small_value(i);
  return k >= 0 && (uint64_t)k < mori_length(xs) ? k : -1;
}

_Noreturn static void out_of_bounds(mv xs, mv i, const char *site) {
  mori_crash(site, "index %" PRId64 " is out of bounds for a list of length %" PRIu32,
             mori_int_value(i), mori_length(xs));
}

void mori_list_out_of_bounds(mv xs, int64_t k, const char *site) {
  mori_crash(site, "index %" PRId64 " is out of bounds for a list of length %" PRIu32, k,
             mori_length(xs));
}

mv mori_list_index(mv xs, mv i, const char *site) {
  int64_t k = position(xs, i);
  if (k < 0) out_of_bounds(xs, i, site);
  return mori_element(xs, k);
}

/* Consumes `xs` and `x`. */
mv mori_list_set_slow(mv xs, mv i, mv x, const char *site) {
  int64_t k = position(xs, i);
  if (k < 0) out_of_bounds(xs, i, site);
  if (!mori_unique(xs)) xs = reserve(xs, mori_length(xs));
  mori_list_put(xs, (uint32_t)k, x);
  return xs;
}

mv mori_p_list_get(mv xs, mv i) {
  int64_t k = position(xs, i);
  if (k < 0) return mori_none();
  return mori_some(mori_element(xs, k));
}

mv mori_p_list_length(mv xs) { return mori_small(mori_length(xs)); }

/* The elements, consumed. */
mv mori_p_list_of(uint32_t n, const mv *items) {
  mv xs = mori_list_alloc(n);
  if (n != 0 && mori_raw_kind(items[0]) != 0) {
    for (uint32_t i = 0; i < n; i++) mori_list_fill(xs, i, items[i]);
    return xs;
  }
  mv flat = 1;
  for (uint32_t i = 0; i < n; i++) {
    MORI_FIELDS(xs)[i] = items[i];
    flat &= items[i] | (items[i] >> 1);
  }
  if (flat & 1) MORI_BLOCK(xs)->aux = MORI_FLAT;
  return xs;
}
mv mori_list_of_doubles(uint32_t n, const double *items) {
  mv xs = mori_list_alloc(n);
  for (uint32_t i = 0; i < n; i++) MORI_FIELDS(xs)[i] = mori_double_bits(items[i]);
  MORI_BLOCK(xs)->aux = MORI_DOUBLES;
  return xs;
}
mv mori_list_of_sized(uint8_t which, uint32_t n, const int64_t *items) {
  mv xs = mori_list_alloc(n);
  for (uint32_t i = 0; i < n; i++) MORI_FIELDS(xs)[i] = (mv)items[i];
  MORI_BLOCK(xs)->aux = (uint8_t)MORI_SIZED_LIST(which);
  return xs;
}

/* A list as `show` writes it: each element by its `Show` dictionary's `debug`, the second of
   its methods (D0071), in brackets. */
mv mori_p_list_show(mv dict, mv xs) {
  mv debug = MORI_FIELDS(dict)[1];
  mori_buffer b = {0};
  mori_buffer_add(&b, "[", 1);
  for (uint32_t i = 0; i < mori_length(xs); i++) {
    if (i) mori_buffer_add(&b, ", ", 2);
    mv x = mori_element(xs, i);
    mv text = mori_apply1(debug, x);
    mori_buffer_text(&b, text);
    mori_drop(text);
  }
  mori_buffer_add(&b, "]", 1);
  return mori_buffer_string(&b);
}

mv mori_p_option_is_some(mv o) { return MORI_BOOL(MORI_BLOCK(o)->tag == 0); }

/* {1 Walking a list} */

mv mori_p_list_map(mv xs, mv f) {
  uint32_t n = mori_length(xs);
  mv out = mori_list_alloc(n);
  /* Filled as it goes, so a crash inside `f` leaves no element unset. */
  MORI_BLOCK(out)->n = 0;
  mv flat = 1;
  for (uint32_t i = 0; i < n; i++) {
    mv x = mori_element(xs, i);
    mv y = mori_apply1(f, x);
    flat &= y | (y >> 1);
    mori_list_fill(out, i, y);
    MORI_BLOCK(out)->n = i + 1;
  }
  if (flat & 1) MORI_BLOCK(out)->aux = MORI_FLAT;
  return out;
}

mv mori_p_list_count(mv xs, mv f) {
  int64_t count = 0;
  for (uint32_t i = 0; i < mori_length(xs); i++) {
    mv x = mori_element(xs, i);
    count += mori_apply1(f, x) == MORI_TRUE;
  }
  return mori_int(count);
}

/* Consumes `init`, as the accumulator passes from call to call. */
mv mori_p_list_fold(mv xs, mv init, mv f) {
  mv acc = init;
  for (uint32_t i = 0; i < mori_length(xs); i++) {
    mv x = mori_element(xs, i);
    acc = mori_apply2(f, acc, x);
  }
  return acc;
}

mv mori_p_list_enumerate(mv xs) {
  uint32_t n = mori_length(xs);
  mv out = mori_list_alloc(n);
  for (uint32_t i = 0; i < n; i++) {
    mv x = mori_element(xs, i);
    MORI_FIELDS(out)[i] = mori_tuple2(mori_small(i), x);
  }
  return out;
}

/* Where [x] first is in [xs], or -1. */
static int64_t index_of(mv xs, mv x) {
  uint32_t n = mori_length(xs);
  if (mori_doubles(xs)) {
    double d = n != 0 ? mori_unbox_float(x) : 0.0;
    for (uint32_t i = 0; i < n; i++)
      if (mori_double_at(xs, i) == d) return i;
    return -1;
  }
  if (mori_raw(xs)) {
    mv bits = n != 0 ? (mv)mori_unbox_sized(x) : 0;
    for (uint32_t i = 0; i < n; i++)
      if (MORI_FIELDS(xs)[i] == bits) return i;
    return -1;
  }
  for (uint32_t i = 0; i < n; i++)
    if (mori_equal(MORI_FIELDS(xs)[i], x)) return i;
  return -1;
}

mv mori_p_list_index_of(mv dict, mv xs, mv x) {
  (void)dict;
  int64_t i = index_of(xs, x);
  return i < 0 ? mori_none() : mori_some(mori_small(i));
}

mv mori_p_list_sum_int(mv xs, const char *site) {
  mv total = mori_small(0);
  for (uint32_t i = 0; i < mori_length(xs); i++) {
    mv next = mori_add(total, MORI_FIELDS(xs)[i], site);
    mori_drop(total);
    total = next;
  }
  return total;
}

mv mori_p_list_sum_float(mv xs) {
  double total = 0.0;
  for (uint32_t i = 0; i < mori_length(xs); i++) total += mori_float_at(xs, i);
  return mori_float_new(total);
}

/* {1 Ranges} */

static mv range_new(mv a, mv b, bool inclusive) {
  mori_range *r = mori_alloc(sizeof(mori_range));
  r->h = (mori_block){1, MK_RANGE, inclusive, 0, 0, 0};
  r->start = mori_int_value(a);
  r->stop = mori_int_value(b);
  return MORI_VALUE(r);
}

mv mori_p_range_exclusive(mv a, mv b) { return range_new(a, b, false); }
mv mori_p_range_inclusive(mv a, mv b) { return range_new(a, b, true); }

/* An empty list with room for each element of the list or range `c`. A full-width range has
   2^64 of them, so its distance is checked before adding one. */
mv mori_list_room_for(mv c, const char *site) {
  uint32_t count;
  if (MORI_BLOCK(c)->kind == MK_RANGE) {
    int64_t first, last;
    if (!mori_range_ends(c, &first, &last)) return mori_list_alloc(0);
    uint64_t distance = (uint64_t)last - (uint64_t)first;
    if (distance >= UINT32_MAX) mori_crash(site, "out of memory");
    count = (uint32_t)distance + 1;
  } else {
    count = mori_length(c);
  }
  mv out = mori_list_alloc(count);
  MORI_BLOCK(out)->n = 0;
  return out;
}

static mv range_list(mv r, mv f, const char *site) {
  int64_t first, last;
  mv out = mori_list_room_for(r, site);
  if (!mori_range_ends(r, &first, &last)) return out;
  uint32_t count = MORI_BLOCK(out)->cap;
  mv flat = 1;
  for (uint32_t i = 0; i < count; i++) {
    mv x = mori_int(first + i);
    mv y = f == MORI_UNIT ? x : mori_apply1(f, x);
    flat &= y | (y >> 1);
    mori_list_fill(out, i, y);
    MORI_BLOCK(out)->n = i + 1;
  }
  if (flat & 1) MORI_BLOCK(out)->aux = MORI_FLAT;
  return out;
}

mv mori_p_range_map(mv r, mv f, const char *site) { return range_list(r, f, site); }

mv mori_p_range_to_list(mv r, const char *site) { return range_list(r, MORI_UNIT, site); }

mv mori_p_range_contains(mv r, mv n) {
  int64_t first, last, k = mori_int_value(n);
  return MORI_BOOL(mori_range_ends(r, &first, &last) && k >= first && k <= last);
}

/* {1 Loops} */

mv mori_iter_empty(mv c) {
  switch ((enum mori_kind)MORI_BLOCK(c)->kind) {
  case MK_LIST: return MORI_BOOL(mori_length(c) == 0);
  case MK_RANGE: {
    int64_t first, last;
    return MORI_BOOL(!mori_range_ends(c, &first, &last));
  }
  default: mori_wrong("a list or a range", c);
  }
}

mv mori_iter_first(mv c) {
  if (MORI_BLOCK(c)->kind == MK_RANGE) return mori_int(((mori_range *)(uintptr_t)c)->start);
  return mori_small(0);
}

mv mori_iter_last(mv c) {
  if (MORI_BLOCK(c)->kind == MK_RANGE) {
    int64_t first, last;
    mori_range_ends(c, &first, &last);
    return mori_int(last);
  }
  return mori_small((int64_t)mori_length(c) - 1);
}

mv mori_iter_at(mv c, mv i) {
  if (MORI_BLOCK(c)->kind == MK_RANGE) {
    mori_dup(i);
    return i;
  }
  return mori_element(c, mori_small_value(i));
}

/* {1 More of a list's methods}

   Each borrows its list and its block, and gives back a list of its own. A list made of a
   flat list's elements is flat too, and one of a raw list's is raw. */

static mv inherit_flat(mv from, mv to) {
  if (MORI_BLOCK(from)->aux != 0) MORI_BLOCK(to)->aux = MORI_BLOCK(from)->aux;
  return to;
}
/* What [xs] holds at [k], counted again if it is a value, for a list that inherits. */
static mv held(mv xs, uint32_t k) {
  mv x = MORI_FIELDS(xs)[k];
  if (!mori_raw(xs)) mori_dup(x);
  return x;
}

/* Elements [from] to [from + count] of [xs], counted again. */
static mv slice(mv xs, uint32_t from, uint32_t count) {
  if (count == mori_length(xs)) return mori_shared(xs);
  return list_copy(xs, from, count, count);
}

/* [count] clamped to the list's length, as Prim.clamp. */
static uint32_t clamp(mv xs, mv count) {
  int64_t k = mori_int_value(count);
  uint32_t n = mori_length(xs);
  return k < 0 ? 0 : (uint64_t)k > n ? n : (uint32_t)k;
}

mv mori_p_list_take(mv xs, mv count) { return slice(xs, 0, clamp(xs, count)); }

mv mori_p_list_drop(mv xs, mv count) {
  uint32_t k = clamp(xs, count);
  return slice(xs, k, mori_length(xs) - k);
}

mv mori_p_list_drop_last(mv xs, mv count) {
  return slice(xs, 0, mori_length(xs) - clamp(xs, count));
}

mv mori_p_list_reversed(mv xs) {
  uint32_t n = mori_length(xs);
  mv out = mori_list_alloc(n);
  for (uint32_t i = 0; i < n; i++) MORI_FIELDS(out)[i] = held(xs, n - 1 - i);
  return inherit_flat(xs, out);
}

mv mori_p_list_last(mv xs) {
  uint32_t n = mori_length(xs);
  if (n == 0) return mori_none();
  return mori_some(mori_element(xs, n - 1));
}

/* Whether [f] says true of element [i]. */
static bool holds(mv f, mv xs, uint32_t i) {
  mv x = mori_element(xs, i);
  return mori_apply1(f, x) == MORI_TRUE;
}

mv mori_p_list_filter(mv xs, mv f) {
  mv out = mori_list_new(0);
  for (uint32_t i = 0; i < mori_length(xs); i++)
    if (holds(f, xs, i)) {
      out = mori_list_push(out, mori_element(xs, i));
    }
  return inherit_flat(xs, out);
}

mv mori_p_list_filter_map(mv xs, mv f) {
  mv out = mori_list_new(0);
  for (uint32_t i = 0; i < mori_length(xs); i++) {
    mv x = mori_element(xs, i);
    mv o = mori_apply1(f, x);
    /* Some is tag 0 and holds the value; None is a static block. */
    if (MORI_BLOCK(o)->tag == 0) out = mori_list_push(out, mori_shared(MORI_FIELDS(o)[0]));
    mori_drop(o);
  }
  return out;
}

mv mori_p_list_find(mv xs, mv f) {
  for (uint32_t i = 0; i < mori_length(xs); i++)
    if (holds(f, xs, i)) return mori_some(mori_element(xs, i));
  return mori_none();
}

mv mori_p_list_all(mv xs, mv f) {
  for (uint32_t i = 0; i < mori_length(xs); i++)
    if (!holds(f, xs, i)) return MORI_FALSE;
  return MORI_TRUE;
}

mv mori_p_list_any(mv xs, mv f) {
  for (uint32_t i = 0; i < mori_length(xs); i++)
    if (holds(f, xs, i)) return MORI_TRUE;
  return MORI_FALSE;
}

mv mori_p_list_zip(mv xs, mv ys) {
  uint32_t n = mori_length(xs) < mori_length(ys) ? mori_length(xs) : mori_length(ys);
  mv out = mori_list_alloc(n);
  for (uint32_t i = 0; i < n; i++)
    MORI_FIELDS(out)[i] = mori_tuple2(mori_element(xs, i), mori_element(ys, i));
  return out;
}

mv mori_p_list_contains(mv dict, mv xs, mv x) {
  (void)dict;
  return MORI_BOOL(index_of(xs, x) >= 0);
}

/* A sized integer as an integer that orders, signed, as it does: a UInt64's top bit is flipped. */
static mv sized_key(uint8_t which, int64_t n) {
  return which == MS_U64 ? (mv)n ^ ((mv)1 << 63) : (mv)n;
}

/* The first of the largest or the smallest, as Prims' folds keep it. */
static mv extreme(mv xs, int sign) {
  uint32_t n = mori_length(xs);
  if (n == 0) return mori_none();
  if (mori_doubles(xs)) {
    double best = mori_double_at(xs, 0);
    for (uint32_t i = 1; i < n; i++) {
      double d = mori_double_at(xs, i);
      if (sign > 0 ? mori_float_before(best, d) : mori_float_before(d, best)) best = d;
    }
    return mori_some(mori_float_new(best));
  }
  if (mori_raw(xs)) {
    /* As signed numbers, whose order sized_key gives them. */
    uint8_t aux = MORI_BLOCK(xs)->aux, which = mori_raw_sized(aux);
    mv best = MORI_FIELDS(xs)[0];
    for (uint32_t i = 1; i < n; i++) {
      mv x = MORI_FIELDS(xs)[i];
      int64_t p = (int64_t)sized_key(which, (int64_t)x), q = (int64_t)sized_key(which, (int64_t)best);
      if (sign > 0 ? p > q : p < q) best = x;
    }
    return mori_some(mori_raw_value(aux, best));
  }
  mv best = MORI_FIELDS(xs)[0];
  /* A flat list whose first element is an Int holds only tagged Ints. Their signed
     words keep the same order, so the compiler can vectorize the reduction. */
  if (MORI_BLOCK(xs)->aux == MORI_FLAT && mori_is_small(best)) {
    int64_t value = (int64_t)best;
    for (uint32_t i = 1; i < n; i++) {
      int64_t x = (int64_t)MORI_FIELDS(xs)[i];
      if (sign > 0 ? x > value : x < value) value = x;
    }
    return mori_some((mv)value);
  }
  for (uint32_t i = 1; i < n; i++)
    if (mori_compare(MORI_FIELDS(xs)[i], best) * sign > 0) best = MORI_FIELDS(xs)[i];
  return mori_some(mori_shared(best));
}

mv mori_p_list_max(mv dict, mv xs) {
  (void)dict;
  return extreme(xs, 1);
}

mv mori_p_list_min(mv dict, mv xs) {
  (void)dict;
  return extreme(xs, -1);
}

mv mori_p_list_flatten(mv xss) {
  mv out = mori_list_new(0);
  for (uint32_t i = 0; i < mori_length(xss); i++) {
    mv xs = MORI_FIELDS(xss)[i];
    for (uint32_t j = 0; j < mori_length(xs); j++) out = mori_list_push(out, mori_element(xs, j));
  }
  return out;
}

/* `xs.remove(at: i)` changes `var` self, so it gives the list without element [i] beside that
   element (D0029). Consumes `xs`, which nothing else holding is changed in place. */
mv mori_p_list_remove_at(mv xs, mv i, const char *site) {
  int64_t k = position(xs, i);
  if (k < 0) out_of_bounds(xs, i, site);
  uint32_t n = mori_length(xs);
  mv removed = mori_element(xs, k);
  if (mori_unique(xs)) {
    if (!mori_raw(xs)) mori_drop(MORI_FIELDS(xs)[k]);
    memmove(&MORI_FIELDS(xs)[k], &MORI_FIELDS(xs)[k + 1], (size_t)(n - 1 - (uint32_t)k) * sizeof(mv));
    MORI_BLOCK(xs)->n = n - 1;
    return mori_tuple2(xs, removed);
  }
  mv rest = mori_list_alloc(n - 1);
  for (uint32_t j = 0, at = 0; j < n; j++)
    if (j != (uint32_t)k) MORI_FIELDS(rest)[at++] = held(xs, j);
  inherit_flat(xs, rest);
  mori_drop(xs);
  return mori_tuple2(rest, removed);
}

/* {1 Sorting} */

/* An element's key and position. The key sits beside the position so that comparing two
   reads no other memory. */
typedef struct { mv key; uint32_t at; } keyed;

/* A Float key as an integer that orders as `<` does: its bits, as a sign and a magnitude. */
static mv float_key(double d) {
  int64_t bits = (int64_t)mori_double_bits(d);
  return (mv)(bits < 0 ? bits ^ INT64_MAX : bits);
}

/* Whether [b]'s key comes before [a]'s. With [small], every key is a small Int, whose tagged
   words order as the Ints do, or a float_key or sized_key. */
static inline __attribute__((always_inline)) bool before(mv b, mv a, bool small) {
  return small ? (int64_t)b < (int64_t)a : mori_compare(b, a) < 0;
}

#define SORT_RUN 8

/* Merge sort by key: stable, as the interpreter's List.stable_sort. Short runs are sorted by
   insertion, and two halves already in order are left alone. Inlined into a sort for small
   Ints and one for the rest. */
static inline __attribute__((always_inline)) void merge(keyed *xs, keyed *tmp, uint32_t half,
                                                        uint32_t n, bool small) {
  if (!before(xs[half].key, xs[half - 1].key, small)) return;
  memcpy(tmp, xs, half * sizeof *xs);
  uint32_t i = 0, j = half, k = 0;
  while (i < half && j < n) xs[k++] = before(xs[j].key, tmp[i].key, small) ? xs[j++] : tmp[i++];
  memcpy(&xs[k], &tmp[i], (half - i) * sizeof *xs);
}
static inline __attribute__((always_inline)) void insertion_sort(keyed *xs, uint32_t n, bool small) {
  for (uint32_t i = 1; i < n; i++) {
    keyed x = xs[i];
    uint32_t j = i;
    for (; j > 0 && before(x.key, xs[j - 1].key, small); j--) xs[j] = xs[j - 1];
    xs[j] = x;
  }
}
static void sort_small(keyed *xs, keyed *tmp, uint32_t n) {
  if (n <= SORT_RUN) {
    insertion_sort(xs, n, true);
    return;
  }
  sort_small(xs, tmp, n / 2);
  sort_small(xs + n / 2, tmp, n - n / 2);
  merge(xs, tmp, n / 2, n, true);
}
static void sort_any(keyed *xs, keyed *tmp, uint32_t n) {
  if (n <= SORT_RUN) {
    insertion_sort(xs, n, false);
    return;
  }
  sort_any(xs, tmp, n / 2);
  sort_any(xs + n / 2, tmp, n - n / 2);
  merge(xs, tmp, n / 2, n, false);
}

mv mori_p_list_sorted_by(mv dict, mv xs, mv key) {
  (void)dict;
  uint32_t n = mori_length(xs);
  keyed *ks = mori_grow(NULL, (n ? n : 1) * sizeof *ks);
  mv small = 1;
  for (uint32_t i = 0; i < n; i++) {
    mv k = mori_apply1(key, mori_element(xs, i));
    /* All keys have one type, so one number in a block means the rest are, and none is left to
       drop. */
    uint8_t aux = mori_raw_kind(k);
    if (aux != 0) {
      mv bits = mori_raw_owned(k);
      ks[i] = (keyed){aux == MORI_DOUBLES ? float_key(mori_bits_double(bits))
                                          : sized_key(mori_raw_sized(aux), (int64_t)bits),
                      i};
      continue;
    }
    ks[i] = (keyed){k, i};
    small &= k;
  }
  keyed *tmp = mori_grow(NULL, (n / 2 + 1) * sizeof *tmp);
  if (small & 1) sort_small(ks, tmp, n);
  else sort_any(ks, tmp, n);
  mv out = mori_list_alloc(n);
  for (uint32_t i = 0; i < n; i++) MORI_FIELDS(out)[i] = held(xs, ks[i].at);
  if (!(small & 1))
    for (uint32_t i = 0; i < n; i++) mori_drop(ks[i].key);
  free(ks);
  free(tmp);
  return inherit_flat(xs, out);
}

/* {1 More of a range's methods} */

mv mori_p_range_filter(mv r, mv f) {
  int64_t first, last;
  mv out = mori_list_new(0);
  if (!mori_range_ends(r, &first, &last)) return out;
  for (int64_t n = first;; n++) {
    if (mori_apply1(f, mori_int(n)) == MORI_TRUE) out = mori_list_push(out, mori_int(n));
    if (n == last) break;
  }
  return out;
}

/* Consumes `init`, as the accumulator passes from call to call. */
mv mori_p_range_fold(mv r, mv init, mv f) {
  int64_t first, last;
  mv acc = init;
  if (!mori_range_ends(r, &first, &last)) return acc;
  for (int64_t n = first;; n++) {
    acc = mori_apply2(f, acc, mori_int(n));
    if (n == last) break;
  }
  return acc;
}
