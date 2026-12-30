/* Copyright 2026 Josh Kennedy
   SPDX-License-Identifier: Apache-2.0 */

/* Sorting a list by keys already computed, one beside each element (D0137).

   Almost every key has a 64-bit number that orders as the keys do: a number itself, a string's
   first eight bytes, a tuple's first element. So the keys are read once, into numbers that sit
   beside the elements' positions, and the sort reads no other memory. Long lists are sorted by
   the numbers' bytes, or by a high prefix when that leaves only small groups to finish. Short
   lists are merged. Keys that differ but have one number are then sorted among themselves, by
   mori_compare. Every sort here keeps the order of equal keys, as the interpreter's
   List.stable_sort does. */

#include "rt_internal.h"

#include <stdlib.h>
#include <string.h>

#define INLINE static inline __attribute__((always_inline))

/* {1 A key's number} */

/* A signed number as an unsigned one that orders the same, and back. */
#define SIGN ((uint64_t)1 << 63)

/* A double's bits as a number that orders as mori_compare does (D0173): a sign and a magnitude made
   two's complement, with -0.0 as 0.0 and every NaN as the highest number. Going back gives the bits,
   except a zero's sign and which NaN it was. */
static uint64_t double_number(uint64_t bits) {
  if ((bits & ~SIGN) > 0x7FF0000000000000) return UINT64_MAX;
  if (bits == SIGN) bits = 0;
  return bits & SIGN ? ~bits : bits ^ SIGN;
}
static uint64_t number_double(uint64_t number) { return number & SIGN ? number ^ SIGN : ~number; }

/* What a raw or flat list with this [aux] holds at a place, as a number, and back. A flat list's
   values are small Ints, Bools or (), whose words order as they do. */
INLINE uint64_t word_number(uint8_t aux, uint64_t word) {
  if (aux == MORI_DOUBLES) return double_number(word);
  return aux == MORI_SIZED_LIST(MS_U64) ? word : word ^ SIGN;
}
INLINE uint64_t number_word(uint8_t aux, uint64_t number) {
  if (aux == MORI_DOUBLES) return number_double(number);
  return aux == MORI_SIZED_LIST(MS_U64) ? number : number ^ SIGN;
}

/* The first eight bytes of a text, the first byte highest, with zeros after a shorter one. */
static uint64_t text_number(mv text) {
  uint64_t number = 0;
  size_t n = mori_text_len(text);
  const unsigned char *bytes = (const unsigned char *)mori_text(text);
  for (size_t i = 0; i < 8; i++) number = number << 8 | (i < n ? bytes[i] : 0);
  return number;
}

/* The number of [key]. Clears [exact] when two keys that differ may have the same one. */
static uint64_t key_number(mv key, bool *exact) {
  if (mori_is_small(key)) return (uint64_t)mori_small_value(key) ^ SIGN;
  if (!mori_is_ptr(key)) return key ^ SIGN;
  const mori_block *b = MORI_BLOCK(key);
  switch ((enum mori_kind)b->kind) {
  case MK_WIDE:
    return (uint64_t)mori_int_value(key) ^ SIGN;
  case MK_FLOAT:
    return double_number(mori_double_bits(mori_unbox_float(key)));
  case MK_SIZED:
    return word_number(MORI_SIZED_LIST(b->aux), (uint64_t)mori_unbox_sized(key));
  case MK_DURATION:
  case MK_INSTANT:
    return (uint64_t)mori_nanoseconds(key) ^ SIGN;
  case MK_STRING:
  case MK_BYTES:
    *exact = false;
    return text_number(key);
  case MK_CON:
    if (b->n != 0) *exact = false;
    return b->tag;
  case MK_RECORD:
  case MK_TUPLE:
    if (b->n != 1) *exact = false;
    if (b->n == 0) return 0;
    if (mori_holds_double(mori_double_fields(b), 0)) return double_number(MORI_FIELDS(key)[0]);
    return key_number(MORI_FIELDS(key)[0], exact);
  case MK_LIST:
  case MK_CLOSURE:
  case MK_RANGE:
  case MK_HANDLE:
  case MK_MAP:
  case MK_BIG:
  case MK_DECIMAL:
  case MK_REGEX:
  case MK_LAYOUT:
  case MK_REF:
  case MK_TASK:
  case MK_MONITOR:
    break;
  }
  *exact = false;
  return 0;
}

/* {1 The sorts}

   Each sorts numbers alone, or numbers with the positions of the elements they are for. Where
   equal numbers were given to keys that differ, a third way sorts by the keys themselves, which
   then stand in the numbers' places. */

typedef struct { uint64_t number; uint32_t at; } keyed;

enum items { NUMBERS, KEYED, KEYS };

INLINE uint64_t number_at(const void *xs, uint32_t i, enum items what) {
  return what == NUMBERS ? ((const uint64_t *)xs)[i] : ((const keyed *)xs)[i].number;
}
INLINE void put(void *to, uint32_t j, const void *from, uint32_t i, enum items what) {
  if (what == NUMBERS) ((uint64_t *)to)[j] = ((const uint64_t *)from)[i];
  else ((keyed *)to)[j] = ((const keyed *)from)[i];
}
INLINE size_t size_of(enum items what) { return what == NUMBERS ? sizeof(uint64_t) : sizeof(keyed); }
INLINE void *from(void *xs, uint32_t i, enum items what) { return (char *)xs + i * size_of(what); }

/* Whether item [i] of [xs] comes before item [j] of [ys]. */
INLINE bool before(const void *xs, uint32_t i, const void *ys, uint32_t j, enum items what) {
  uint64_t x = number_at(xs, i, what), y = number_at(ys, j, what);
  return what == KEYS ? mori_compare((mv)x, (mv)y) < 0 : x < y;
}

/* Merges the first [half] of [xs] with the rest, each in order. */
INLINE void merge(void *xs, void *tmp, uint32_t half, uint32_t n, enum items what) {
  if (!before(xs, half, xs, half - 1, what)) return;
  memcpy(tmp, xs, half * size_of(what));
  uint32_t i = 0, j = half, k = 0;
  while (i < half && j < n) {
    if (before(xs, j, tmp, i, what)) put(xs, k++, xs, j++, what);
    else put(xs, k++, tmp, i++, what);
  }
  memcpy(from(xs, k, what), from(tmp, i, what), (half - i) * size_of(what));
}

#define INSERTED 8

INLINE void insertion_sort(void *xs, uint32_t n, enum items what) {
  for (uint32_t i = 1; i < n; i++) {
    keyed x;
    put(&x, 0, xs, i, what);
    uint32_t j = i;
    for (; j > 0 && before(&x, 0, xs, j - 1, what); j--) put(xs, j, xs, j - 1, what);
    put(xs, j, &x, 0, what);
  }
}

#define MERGE_SORT(name, what)                                                                     \
  static void name(void *xs, void *tmp, uint32_t n) {                                              \
    if (n <= INSERTED) {                                                                           \
      insertion_sort(xs, n, what);                                                                 \
      return;                                                                                      \
    }                                                                                              \
    name(xs, tmp, n / 2);                                                                          \
    name(from(xs, n / 2, what), tmp, n - n / 2);                                                   \
    merge(xs, tmp, n / 2, n, what);                                                                \
  }
MERGE_SORT(merge_sort_numbers, NUMBERS)
MERGE_SORT(merge_sort_keyed, KEYED)
MERGE_SORT(merge_sort_keys, KEYS)

/* For words spread across their range, one pass by the high bits puts almost all of them
   in place. Counting 12-bit prefixes takes as much space as the eight byte counts below. For
   shorter lists clearing the counts costs too much, and for longer ones too many words
   share a prefix. All offsets fit in 16 bits. */
#define PREFIX_BITS 12
#define PREFIXES (1u << PREFIX_BITS)
static bool sort_by_prefix(uint64_t *restrict xs, uint64_t *restrict tmp, uint32_t n) {
  if (n < PREFIXES / 4 || n > PREFIXES * 2) return false;
  /* Avoid even clearing the counts for the common case of small positive numbers. */
  uint64_t changes = (xs[0] ^ xs[1]) | (xs[0] ^ xs[2]) | (xs[0] ^ xs[3]);
  if ((changes >> (64 - PREFIX_BITS)) == 0) return false;

  uint16_t start[PREFIXES] = {0};
  /* Test four old counts together. Each is below 16 exactly when their
     bitwise OR is, even if several of the words share a prefix. */
  uint32_t at = 0;
  for (; at + 4 <= n; at += 4) {
    uint32_t seen = 0;
    for (unsigned j = 0; j < 4; j++) seen |= start[xs[at + j] >> (64 - PREFIX_BITS)]++;
    if (seen >= 16) return false;
  }
  for (; at < n; at++)
    if (start[xs[at] >> (64 - PREFIX_BITS)]++ >= 16) return false;

  /* Add four counts at once. Multiplication by 1 + 2^16 + 2^32 + 2^48 puts the
     four running sums in the four 16-bit fields. Even the whole list fits in a
     field, so no sum carries into the next one. Shift to get the starting offsets. */
  const uint64_t ones = UINT64_C(0x0001000100010001);
  uint64_t sum = 0;
  for (uint32_t i = 0; i < PREFIXES; i += 4) {
    uint64_t counts = 0;
    for (unsigned j = 0; j < 4; j++) counts |= (uint64_t)start[i + j] << (16 * j);
    uint64_t sums = counts * ones;
    uint64_t offsets = (sums << 16) + sum * ones;
    sum += sums >> 48;
    uint16_t group[4];
    for (unsigned j = 0; j < 4; j++) group[j] = (uint16_t)(offsets >> (16 * j));
    memcpy(start + i, group, sizeof group);
  }
  for (uint32_t i = 0; i < n; i++) tmp[start[xs[i] >> (64 - PREFIX_BITS)]++] = xs[i];

  /* Keep the two greatest words aside. Together with the next word, two comparisons
     give the word to insert and the new greatest two. Prefixes of up to three words
     need no shifts. No insertion can cross a prefix boundary. */
  uint64_t high = tmp[0] > tmp[1] ? tmp[0] : tmp[1];
  uint64_t mid = tmp[0] > tmp[1] ? tmp[1] : tmp[0];
  for (uint32_t i = 2; i < n; i++) {
    uint64_t x = tmp[i], smaller = x < high ? x : high;
    high = x < high ? high : x;
    uint64_t low = smaller < mid ? smaller : mid;
    mid = smaller < mid ? mid : smaller;
    uint32_t j = i - 2;
    while (j > 0 && xs[j - 1] > low) {
      xs[j] = xs[j - 1];
      j--;
    }
    xs[j] = low;
  }
  xs[n - 2] = mid;
  xs[n - 1] = high;
  return true;
}

/* Sorts by each byte of the numbers in turn, the lowest first. A byte that is the same in all of
   them takes no pass, so numbers below 65,536 take two. */
INLINE void sort_by_bytes(void *xs, void *tmp, uint32_t n, enum items what) {
  if (what == NUMBERS && sort_by_prefix(xs, tmp, n)) return;
  uint32_t starts[8][256];
  memset(starts, 0, sizeof starts);
  for (uint32_t i = 0; i < n; i++) {
    uint64_t number = number_at(xs, i, what);
    for (int byte = 0; byte < 8; byte++) starts[byte][number >> (8 * byte) & 255]++;
  }
  void *a = xs, *b = tmp;
  for (int byte = 0; byte < 8; byte++) {
    uint32_t *start = starts[byte];
    if (start[number_at(xs, 0, what) >> (8 * byte) & 255] == n) continue;
    uint32_t sum = 0;
    for (int value = 0; value < 256; value++) {
      uint32_t count = start[value];
      start[value] = sum;
      sum += count;
    }
    for (uint32_t i = 0; i < n; i++)
      put(b, start[number_at(a, i, what) >> (8 * byte) & 255]++, a, i, what);
    void *sorted = b;
    b = a;
    a = sorted;
  }
  if (a != xs) memcpy(xs, a, n * size_of(what));
}

/* Below this many, merging is faster than counting bytes. */
#define BY_BYTES 64

INLINE void sort_numbers(void *xs, void *tmp, uint32_t n, enum items what) {
  /* How many are in order already, and in the opposite order with no two equal. */
  uint32_t up = 1, down = 1;
  while (up < n && !before(xs, up, xs, up - 1, what)) up++;
  while (down < n && before(xs, down, xs, down - 1, what)) down++;
  if (up == n) return;
  if (down == n) {
    for (uint32_t i = 0, j = n - 1; i < j; i++, j--) {
      keyed x;
      put(&x, 0, xs, i, what);
      put(xs, i, xs, j, what);
      put(xs, j, &x, 0, what);
    }
    return;
  }
  /* A list in order with more added at its end needs only those sorted. */
  uint32_t first = up >= n / 2 ? up : 0, rest = n - first;
  void *unsorted = from(xs, first, what);
  if (rest >= BY_BYTES) sort_by_bytes(unsorted, tmp, rest, what);
  else if (what == NUMBERS) merge_sort_numbers(unsorted, tmp, rest);
  else merge_sort_keyed(unsorted, tmp, rest);
  if (first != 0) merge(xs, tmp, first, n, what);
}

/* Sorts each run of elements whose keys have one number by the keys. */
static void sort_ties(keyed *xs, keyed *tmp, uint32_t n, mv keys) {
  for (uint32_t i = 0; i < n;) {
    uint32_t end = i + 1;
    while (end < n && xs[end].number == xs[i].number) end++;
    if (end - i > 1) {
      for (uint32_t j = i; j < end; j++) xs[j].number = MORI_FIELDS(keys)[xs[j].at];
      merge_sort_keys(xs + i, tmp, end - i);
    }
    i = end;
  }
}

/* {1 A list} */

/* What short lists are sorted in, so they take no memory. */
#define ROOM 32

/* Gives the zeros among [n] sorted doubles their signs back, in the order [xs] has them. Their
   numbers are the same, so they lie together. */
static void restore_zeros(uint64_t *sorted, const mv *xs, uint32_t n) {
  uint32_t to = 0;
  while (to < n && sorted[to] << 1 != 0) to++;
  for (uint32_t i = 0; i < n; i++)
    if (xs[i] << 1 == 0) sorted[to++] = xs[i];
}

/* [xs], whose keys are its own elements, each a word: only the words need to move. */
static mv sorted_words(mv xs, uint32_t n) {
  uint8_t aux = MORI_BLOCK(xs)->aux;
  mv out = mori_list_alloc(n);
  uint64_t *numbers = (uint64_t *)MORI_FIELDS(out), room[ROOM];
  uint64_t *tmp = n <= ROOM ? room : mori_grow(NULL, n * sizeof *tmp);
  bool signed_zero = false;
  if (aux == MORI_SIZED_LIST(MS_U64)) memcpy(numbers, MORI_FIELDS(xs), n * sizeof *numbers);
  else {
    for (uint32_t i = 0; i < n; i++) {
      numbers[i] = word_number(aux, MORI_FIELDS(xs)[i]);
      signed_zero |= MORI_FIELDS(xs)[i] == SIGN;
    }
  }
  sort_numbers(numbers, tmp, n, NUMBERS);
  if (aux != MORI_SIZED_LIST(MS_U64))
    for (uint32_t i = 0; i < n; i++) numbers[i] = number_word(aux, numbers[i]);
  if (aux == MORI_DOUBLES && signed_zero) restore_zeros(numbers, MORI_FIELDS(xs), n);
  if (tmp != room) free(tmp);
  MORI_BLOCK(out)->aux = aux;
  return out;
}

mv mori_p_list_sorted_by_keys(mv xs, mv keys) {
  uint32_t n = mori_length(xs);
  if (n < 2) return mori_shared(xs);
  uint8_t aux = MORI_BLOCK(keys)->aux;
  if (aux != 0 && aux == MORI_BLOCK(xs)->aux &&
      (xs == keys || memcmp(MORI_FIELDS(xs), MORI_FIELDS(keys), n * sizeof(mv)) == 0))
    return sorted_words(xs, n);

  keyed room[2 * ROOM];
  keyed *items = n <= ROOM ? room : mori_grow(NULL, 2 * (size_t)n * sizeof *items), *tmp = items + n;
  bool exact = true;
  for (uint32_t i = 0; i < n; i++) {
    mv key = MORI_FIELDS(keys)[i];
    items[i] = (keyed){aux != 0 ? word_number(aux, key) : key_number(key, &exact), i};
  }
  sort_numbers(items, tmp, n, KEYED);
  if (!exact) sort_ties(items, tmp, n, keys);

  mv out = mori_list_alloc(n);
  bool raw = mori_raw(xs);
  for (uint32_t i = 0; i < n; i++) {
    mv x = MORI_FIELDS(xs)[items[i].at];
    if (!raw) mori_dup(x);
    MORI_FIELDS(out)[i] = x;
  }
  if (items != room) free(items);
  MORI_BLOCK(out)->aux = MORI_BLOCK(xs)->aux;
  return out;
}

mv mori_p_list_sorted_by(mv dict, mv xs, mv key) {
  (void)dict;
  mv keys = mori_p_list_map(xs, key);
  mv out = mori_p_list_sorted_by_keys(xs, keys);
  mori_drop(keys);
  return out;
}
