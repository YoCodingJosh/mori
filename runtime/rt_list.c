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

/* Room for at least `want` elements, in place when `xs` is unique. Consumes `xs`. */
static mv reserve(mv xs, uint32_t want) {
  mori_block *b = MORI_BLOCK(xs);
  if (mori_unique(xs)) {
    if (b->cap >= want) return xs;
    uint32_t cap = b->cap < 4 ? 4 : b->cap;
    while (cap < want) cap = cap > UINT32_MAX / 2 ? UINT32_MAX : cap * 2;
    b = mori_grow(b, sizeof(mori_block) + (size_t)cap * sizeof(mv));
    b->cap = cap;
    return MORI_VALUE(b);
  }
  mv copy = mori_list_alloc(want);
  MORI_BLOCK(copy)->n = b->n;
  bool flat = b->aux == MORI_FLAT;
  if (flat)
    memcpy(MORI_FIELDS(copy), MORI_FIELDS(xs), (size_t)b->n * sizeof(mv));
  else if (mori_copy_values(MORI_FIELDS(copy), MORI_FIELDS(xs), b->n))
    flat = true;
  else
    for (uint32_t i = 0; i < b->n; i++) mori_dup(MORI_FIELDS(xs)[i]);
  MORI_BLOCK(copy)->aux = flat ? MORI_FLAT : 0;
  mori_drop(xs);
  return copy;
}

mv mori_list_push(mv xs, mv x) {
  uint32_t n = mori_length(xs);
  xs = reserve(xs, n + 1);
  MORI_FIELDS(xs)[n] = x;
  MORI_BLOCK(xs)->n = n + 1;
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
  mv x = MORI_FIELDS(xs)[k];
  mori_dup(x);
  return x;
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
  mv x = MORI_FIELDS(xs)[k];
  mori_dup(x);
  return mori_some(x);
}

mv mori_p_list_length(mv xs) { return mori_small(mori_length(xs)); }

/* The elements, consumed. */
mv mori_p_list_of(uint32_t n, const mv *items) {
  mv xs = mori_list_alloc(n);
  mv flat = 1;
  for (uint32_t i = 0; i < n; i++) {
    MORI_FIELDS(xs)[i] = items[i];
    flat &= items[i] | (items[i] >> 1);
  }
  if (flat & 1) MORI_BLOCK(xs)->aux = MORI_FLAT;
  return xs;
}

/* `xs.append(x)` changes `var` self, so it gives the new list beside its result, `()`
   (D0029). Consumes `xs` and `x`. */
mv mori_p_list_append(mv xs, mv x) { return mori_tuple2(mori_list_push(xs, x), MORI_UNIT); }

/* A list as `show` writes it: each element by its `Show` dictionary's `debug`, the second of
   its methods (D0071), in brackets. */
mv mori_p_list_show(mv dict, mv xs) {
  mv debug = MORI_FIELDS(dict)[1];
  mori_buffer b = {0};
  mori_buffer_add(&b, "[", 1);
  for (uint32_t i = 0; i < mori_length(xs); i++) {
    if (i) mori_buffer_add(&b, ", ", 2);
    mv x = MORI_FIELDS(xs)[i];
    mori_dup(x);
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
    mv x = MORI_FIELDS(xs)[i];
    mori_dup(x);
    mv y = mori_apply1(f, x);
    MORI_FIELDS(out)[i] = y;
    MORI_BLOCK(out)->n = i + 1;
    flat &= y | (y >> 1);
  }
  if (flat & 1) MORI_BLOCK(out)->aux = MORI_FLAT;
  return out;
}

mv mori_p_list_count(mv xs, mv f) {
  int64_t count = 0;
  for (uint32_t i = 0; i < mori_length(xs); i++) {
    mv x = MORI_FIELDS(xs)[i];
    mori_dup(x);
    count += mori_apply1(f, x) == MORI_TRUE;
  }
  return mori_int(count);
}

/* Consumes `init`, as the accumulator passes from call to call. */
mv mori_p_list_fold(mv xs, mv init, mv f) {
  mv acc = init;
  for (uint32_t i = 0; i < mori_length(xs); i++) {
    mv x = MORI_FIELDS(xs)[i];
    mori_dup(x);
    acc = mori_apply2(f, acc, x);
  }
  return acc;
}

mv mori_p_list_enumerate(mv xs) {
  uint32_t n = mori_length(xs);
  mv out = mori_list_alloc(n);
  for (uint32_t i = 0; i < n; i++) {
    mv x = MORI_FIELDS(xs)[i];
    mori_dup(x);
    MORI_FIELDS(out)[i] = mori_tuple2(mori_small(i), x);
  }
  return out;
}

mv mori_p_list_index_of(mv dict, mv xs, mv x) {
  (void)dict;
  for (uint32_t i = 0; i < mori_length(xs); i++)
    if (mori_equal(MORI_FIELDS(xs)[i], x)) return mori_some(mori_small(i));
  return mori_none();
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
  for (uint32_t i = 0; i < mori_length(xs); i++) total += mori_float_value(MORI_FIELDS(xs)[i]);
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

/* The first and last numbers, or false when the range holds none. */
static bool range_ends(mv v, int64_t *first, int64_t *last) {
  mori_range *r = (mori_range *)(uintptr_t)v;
  *first = r->start;
  if (r->h.aux) {
    *last = r->stop;
    return r->start <= r->stop;
  }
  *last = r->stop - 1;
  return r->start < r->stop;
}

mv mori_p_range_map(mv r, mv f) {
  int64_t first, last;
  if (!range_ends(r, &first, &last)) return mori_list_alloc(0);
  uint64_t count = (uint64_t)last - (uint64_t)first + 1;
  if (count == 0 || count > UINT32_MAX) mori_crash(NULL, "out of memory");
  mv out = mori_list_alloc((uint32_t)count);
  MORI_BLOCK(out)->n = 0;
  mv flat = 1;
  for (uint64_t i = 0; i < count; i++) {
    mv y = mori_apply1(f, mori_int(first + (int64_t)i));
    MORI_FIELDS(out)[i] = y;
    MORI_BLOCK(out)->n = (uint32_t)(i + 1);
    flat &= y | (y >> 1);
  }
  if (flat & 1) MORI_BLOCK(out)->aux = MORI_FLAT;
  return out;
}

mv mori_p_range_contains(mv r, mv n) {
  int64_t first, last, k = mori_int_value(n);
  return MORI_BOOL(range_ends(r, &first, &last) && k >= first && k <= last);
}

/* {1 Loops} */

mv mori_iter_empty(mv c) {
  switch ((enum mori_kind)MORI_BLOCK(c)->kind) {
  case MK_LIST: return MORI_BOOL(mori_length(c) == 0);
  case MK_RANGE: {
    int64_t first, last;
    return MORI_BOOL(!range_ends(c, &first, &last));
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
    range_ends(c, &first, &last);
    return mori_int(last);
  }
  return mori_small((int64_t)mori_length(c) - 1);
}

mv mori_iter_at(mv c, mv i) {
  if (MORI_BLOCK(c)->kind == MK_RANGE) {
    mori_dup(i);
    return i;
  }
  mv x = MORI_FIELDS(c)[mori_small_value(i)];
  mori_dup(x);
  return x;
}

/* {1 More of a list's methods}

   Each borrows its list and its block, and gives back a list of its own. A list made of a
   flat list's elements is flat too. */

static mv inherit_flat(mv from, mv to) {
  if (MORI_BLOCK(from)->aux == MORI_FLAT) MORI_BLOCK(to)->aux = MORI_FLAT;
  return to;
}

/* Elements [from] to [from + count] of [xs], counted again. */
static mv slice(mv xs, uint32_t from, uint32_t count) {
  mv out = mori_list_alloc(count);
  for (uint32_t i = 0; i < count; i++) {
    mv x = MORI_FIELDS(xs)[from + i];
    mori_dup(x);
    MORI_FIELDS(out)[i] = x;
  }
  return inherit_flat(xs, out);
}

/* [count] clamped to the list's length, as Prims.clamp. */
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
  for (uint32_t i = 0; i < n; i++) {
    mv x = MORI_FIELDS(xs)[n - 1 - i];
    mori_dup(x);
    MORI_FIELDS(out)[i] = x;
  }
  return inherit_flat(xs, out);
}

mv mori_p_list_last(mv xs) {
  uint32_t n = mori_length(xs);
  if (n == 0) return mori_none();
  mv x = MORI_FIELDS(xs)[n - 1];
  mori_dup(x);
  return mori_some(x);
}

/* Consumes `xs` and `x`, so a list nothing else holds grows in place. */
mv mori_p_list_appended(mv xs, mv x) { return mori_list_push(xs, x); }

/* Whether [f] says true of element [i]. */
static bool holds(mv f, mv xs, uint32_t i) {
  mv x = MORI_FIELDS(xs)[i];
  mori_dup(x);
  return mori_apply1(f, x) == MORI_TRUE;
}

mv mori_p_list_filter(mv xs, mv f) {
  mv out = mori_list_new(0);
  for (uint32_t i = 0; i < mori_length(xs); i++)
    if (holds(f, xs, i)) {
      mv x = MORI_FIELDS(xs)[i];
      mori_dup(x);
      out = mori_list_push(out, x);
    }
  return inherit_flat(xs, out);
}

mv mori_p_list_filter_map(mv xs, mv f) {
  mv out = mori_list_new(0);
  for (uint32_t i = 0; i < mori_length(xs); i++) {
    mv x = MORI_FIELDS(xs)[i];
    mori_dup(x);
    mv o = mori_apply1(f, x);
    /* Some is tag 0 and holds the value; None is a static block. */
    if (MORI_BLOCK(o)->tag == 0) out = mori_list_push(out, mori_shared(MORI_FIELDS(o)[0]));
    mori_drop(o);
  }
  return out;
}

mv mori_p_list_find(mv xs, mv f) {
  for (uint32_t i = 0; i < mori_length(xs); i++)
    if (holds(f, xs, i)) return mori_some(mori_shared(MORI_FIELDS(xs)[i]));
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
    MORI_FIELDS(out)[i] = mori_tuple2(mori_shared(MORI_FIELDS(xs)[i]), mori_shared(MORI_FIELDS(ys)[i]));
  return out;
}

mv mori_p_list_contains(mv dict, mv xs, mv x) {
  (void)dict;
  for (uint32_t i = 0; i < mori_length(xs); i++)
    if (mori_equal(MORI_FIELDS(xs)[i], x)) return MORI_TRUE;
  return MORI_FALSE;
}

/* The first of the largest or the smallest, as Prims' folds keep it. */
static mv extreme(mv xs, int sign) {
  uint32_t n = mori_length(xs);
  if (n == 0) return mori_none();
  mv best = MORI_FIELDS(xs)[0];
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
    for (uint32_t j = 0; j < mori_length(xs); j++) out = mori_list_push(out, mori_shared(MORI_FIELDS(xs)[j]));
  }
  return out;
}

/* `xs.remove(at: i)` changes `var` self, so it gives the list without element [i] beside that
   element (D0029). Consumes `xs`, which nothing else holding is changed in place. */
mv mori_p_list_remove_at(mv xs, mv i, const char *site) {
  int64_t k = position(xs, i);
  if (k < 0) out_of_bounds(xs, i, site);
  uint32_t n = mori_length(xs);
  mv removed = MORI_FIELDS(xs)[k];
  if (mori_unique(xs)) {
    memmove(&MORI_FIELDS(xs)[k], &MORI_FIELDS(xs)[k + 1], (size_t)(n - 1 - (uint32_t)k) * sizeof(mv));
    MORI_BLOCK(xs)->n = n - 1;
    return mori_tuple2(xs, removed);
  }
  mv rest = mori_list_alloc(n - 1);
  for (uint32_t j = 0, at = 0; j < n; j++)
    if (j != (uint32_t)k) MORI_FIELDS(rest)[at++] = mori_shared(MORI_FIELDS(xs)[j]);
  inherit_flat(xs, rest);
  mori_dup(removed);
  mori_drop(xs);
  return mori_tuple2(rest, removed);
}

/* {1 Sorting} */

/* Merge sort of positions by their keys: stable, as the interpreter's List.stable_sort. */
static void merge_sort(uint32_t *at, uint32_t *tmp, uint32_t n, const mv *keys) {
  if (n < 2) return;
  uint32_t half = n / 2;
  merge_sort(at, tmp, half, keys);
  merge_sort(at + half, tmp, n - half, keys);
  uint32_t i = 0, j = half, k = 0;
  while (i < half && j < n) tmp[k++] = mori_compare(keys[at[j]], keys[at[i]]) < 0 ? at[j++] : at[i++];
  while (i < half) tmp[k++] = at[i++];
  while (j < n) tmp[k++] = at[j++];
  memcpy(at, tmp, n * sizeof *at);
}

mv mori_p_list_sorted_by(mv dict, mv xs, mv key) {
  (void)dict;
  uint32_t n = mori_length(xs);
  mv *keys = mori_grow(NULL, (n ? n : 1) * sizeof(mv));
  uint32_t *at = mori_grow(NULL, (n ? n : 1) * sizeof *at), *tmp = mori_grow(NULL, (n ? n : 1) * sizeof *tmp);
  for (uint32_t i = 0; i < n; i++) {
    keys[i] = mori_apply1(key, mori_shared(MORI_FIELDS(xs)[i]));
    at[i] = i;
  }
  merge_sort(at, tmp, n, keys);
  mv out = mori_list_alloc(n);
  for (uint32_t i = 0; i < n; i++) MORI_FIELDS(out)[i] = mori_shared(MORI_FIELDS(xs)[at[i]]);
  for (uint32_t i = 0; i < n; i++) mori_drop(keys[i]);
  free(keys);
  free(at);
  free(tmp);
  return inherit_flat(xs, out);
}

/* {1 More of a range's methods} */

mv mori_p_range_filter(mv r, mv f) {
  int64_t first, last;
  mv out = mori_list_new(0);
  if (!range_ends(r, &first, &last)) return out;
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
  if (!range_ends(r, &first, &last)) return acc;
  for (int64_t n = first;; n++) {
    acc = mori_apply2(f, acc, mori_int(n));
    if (n == last) break;
  }
  return acc;
}

mv mori_p_range_to_list(mv r) {
  int64_t first, last;
  if (!range_ends(r, &first, &last)) return mori_list_alloc(0);
  uint64_t count = (uint64_t)last - (uint64_t)first + 1;
  if (count == 0 || count > UINT32_MAX) mori_crash(NULL, "out of memory");
  mv out = mori_list_alloc((uint32_t)count);
  for (uint64_t i = 0; i < count; i++) MORI_FIELDS(out)[i] = mori_int(first + (int64_t)i);
  return out;
}
