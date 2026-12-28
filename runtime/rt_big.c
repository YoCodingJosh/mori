/* Copyright 2026 Josh Kennedy
   SPDX-License-Identifier: Apache-2.0 */

/* BigInts and Decimals (D0072), as the interpreter's Z and Decimal compute them.

   Both are a block of the layout `mori_big` (mori.h): a sign and a magnitude in 32-bit limbs,
   least significant first, with no leading zero limb, so zero has none and is never negative.
   A Decimal is `units / 10^places`, and keeps its places as written or as arithmetic gives
   them: `12.50` has 2.

   The arithmetic works on `big`s, magnitudes in arrays of their own, and makes a block only
   for the result. Division is Knuth's algorithm D, as Hacker's Delight writes it for 32-bit
   digits. Long numbers divide, show and are read by halves, so that nearly all the work is
   in multiplying (rt_limbs.c), which takes far less than the square of their length. */

#include "mori.h"
#include "rt_internal.h"

#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define BIG(v) ((mori_big *)(uintptr_t)(v))

/* {1 Signed magnitudes} */

typedef struct {
  uint32_t *d; /* n limbs, least significant first; malloc'd, freed by big_free */
  uint32_t n;
  bool neg;
} big;

static big big_alloc(uint32_t cap) {
  big r = {mori_grow(NULL, (size_t)(cap ? cap : 1) * sizeof(uint32_t)), 0, false};
  return r;
}

static void big_free(big *x) { free(x->d); }

static void trim(big *x) {
  while (x->n > 0 && x->d[x->n - 1] == 0) x->n--;
  if (x->n == 0) x->neg = false;
}

static big big_of(mv v) {
  mori_big *b = BIG(v);
  big r = big_alloc(b->h.n);
  memcpy(r.d, b->limbs, b->h.n * sizeof(uint32_t));
  r.n = b->h.n;
  r.neg = b->negative != 0;
  return r;
}

static big big_of_i64(int64_t v) {
  big r = big_alloc(2);
  uint64_t m = v < 0 ? (uint64_t)0 - (uint64_t)v : (uint64_t)v;
  r.d[0] = (uint32_t)m;
  r.d[1] = (uint32_t)(m >> 32);
  r.n = 2;
  r.neg = v < 0;
  trim(&r);
  return r;
}

static big big_copy(big x) {
  big r = big_alloc(x.n);
  memcpy(r.d, x.d, x.n * sizeof(uint32_t));
  r.n = x.n;
  r.neg = x.neg;
  return r;
}

static int mag_cmp(big a, big b) {
  if (a.n != b.n) return a.n < b.n ? -1 : 1;
  for (uint32_t i = a.n; i-- > 0;)
    if (a.d[i] != b.d[i]) return a.d[i] < b.d[i] ? -1 : 1;
  return 0;
}

static int big_cmp(big a, big b) {
  if (a.neg != b.neg) return a.neg ? -1 : 1;
  int c = mag_cmp(a, b);
  return a.neg ? -c : c;
}

/* |a| + |b|, or |a| - |b| when |a| >= |b|, with the sign [neg]. */
static big mag_add(big a, big b, bool neg) {
  uint32_t n = a.n > b.n ? a.n : b.n;
  big r = big_alloc(n + 1);
  uint64_t carry = 0;
  for (uint32_t i = 0; i < n; i++) {
    uint64_t s = carry + (i < a.n ? a.d[i] : 0) + (i < b.n ? b.d[i] : 0);
    r.d[i] = (uint32_t)s;
    carry = s >> 32;
  }
  r.d[n] = (uint32_t)carry;
  r.n = n + 1;
  r.neg = neg;
  trim(&r);
  return r;
}

static big mag_sub(big a, big b, bool neg) {
  big r = big_alloc(a.n);
  int64_t borrow = 0;
  for (uint32_t i = 0; i < a.n; i++) {
    int64_t s = (int64_t)a.d[i] - (i < b.n ? b.d[i] : 0) - borrow;
    borrow = s < 0;
    r.d[i] = (uint32_t)(s + (borrow << 32));
  }
  r.n = a.n;
  r.neg = neg;
  trim(&r);
  return r;
}

static big big_add(big a, big b) {
  if (a.neg == b.neg) return mag_add(a, b, a.neg);
  if (mag_cmp(a, b) >= 0) return mag_sub(a, b, a.neg);
  return mag_sub(b, a, b.neg);
}

static big big_neg(big a) {
  big r = big_copy(a);
  r.neg = r.n > 0 && !a.neg;
  return r;
}

static big big_sub(big a, big b) {
  b.neg = b.n > 0 && !b.neg;
  return big_add(a, b);
}

static big big_mul(big a, big b) {
  big r = big_alloc(a.n + b.n);
  mori_limbs_mul(r.d, a.d, a.n, b.d, b.n);
  r.n = a.n + b.n;
  r.neg = a.neg != b.neg;
  trim(&r);
  return r;
}

/* |a| times a small factor plus a small addend, in place. */
static void mag_mul_add(big *a, uint32_t factor, uint32_t addend) {
  uint64_t carry = addend;
  for (uint32_t i = 0; i < a->n; i++) {
    uint64_t t = (uint64_t)a->d[i] * factor + carry;
    a->d[i] = (uint32_t)t;
    carry = t >> 32;
  }
  if (carry) {
    a->d = mori_grow(a->d, (size_t)(a->n + 1) * sizeof(uint32_t));
    a->d[a->n++] = (uint32_t)carry;
  }
}

/* |a| divided by a small divisor in place; gives the remainder. */
static uint32_t mag_div_small(big *a, uint32_t divisor) {
  uint64_t rem = 0;
  for (uint32_t i = a->n; i-- > 0;) {
    uint64_t t = (rem << 32) | a->d[i];
    a->d[i] = (uint32_t)(t / divisor);
    rem = t % divisor;
  }
  bool neg = a->neg;
  trim(a);
  a->neg = neg && a->n > 0;
  return (uint32_t)rem;
}

/* q = u / v and r = u % v on magnitudes, u having m limbs and v n >= 2, m >= n, v's top limb
   not zero: Knuth's algorithm D, as Hacker's Delight's divmnu64. q has m - n + 1 limbs and r
   has n. */
static void divmnu(uint32_t *q, uint32_t *r, const uint32_t *u, const uint32_t *v, uint32_t m, uint32_t n) {
  const uint64_t b = (uint64_t)1 << 32;
  int s = __builtin_clz(v[n - 1]);
  uint32_t *vn = mori_grow(NULL, n * sizeof(uint32_t));
  uint32_t *un = mori_grow(NULL, (m + 1) * sizeof(uint32_t));
  for (uint32_t i = n - 1; i > 0; i--) vn[i] = (v[i] << s) | (uint32_t)((uint64_t)v[i - 1] >> (32 - s));
  vn[0] = v[0] << s;
  un[m] = (uint32_t)((uint64_t)u[m - 1] >> (32 - s));
  for (uint32_t i = m - 1; i > 0; i--) un[i] = (u[i] << s) | (uint32_t)((uint64_t)u[i - 1] >> (32 - s));
  un[0] = u[0] << s;
  for (int64_t j = (int64_t)m - n; j >= 0; j--) {
    uint64_t num = ((uint64_t)un[j + n] << 32) | un[j + n - 1];
    uint64_t qhat = num / vn[n - 1], rhat = num % vn[n - 1];
    while (qhat >= b || qhat * vn[n - 2] > ((rhat << 32) | un[j + n - 2])) {
      qhat--;
      rhat += vn[n - 1];
      if (rhat >= b) break;
    }
    int64_t k = 0, t;
    for (uint32_t i = 0; i < n; i++) {
      uint64_t p = qhat * vn[i];
      t = (int64_t)un[i + j] - k - (int64_t)(p & 0xFFFFFFFFu);
      un[i + j] = (uint32_t)t;
      k = (int64_t)(p >> 32) - (t >> 32);
    }
    t = (int64_t)un[j + n] - k;
    un[j + n] = (uint32_t)t;
    q[j] = (uint32_t)qhat;
    if (t < 0) {
      q[j]--;
      k = 0;
      for (uint32_t i = 0; i < n; i++) {
        t = (int64_t)un[i + j] + vn[i] + k;
        un[i + j] = (uint32_t)t;
        k = t >> 32;
      }
      un[j + n] += (uint32_t)k;
    }
  }
  for (uint32_t i = 0; i + 1 < n; i++) r[i] = (un[i] >> s) | (uint32_t)((uint64_t)un[i + 1] << (32 - s));
  r[n - 1] = un[n - 1] >> s;
  free(vn);
  free(un);
}

/* The quotient's limbs from which dividing by halves is faster. */
#define HALVES_MIN 128

static void divrem_long(big a, big b, big *q, big *r);

/* a / b truncated toward zero, and a % b with the dividend's sign, as Z.div_rem; b is not
   zero. */
static void big_divrem(big a, big b, big *q, big *r) {
  if (mag_cmp(a, b) < 0) {
    *q = big_alloc(1);
    *r = big_copy(a);
    return;
  }
  if (b.n == 1) {
    *q = big_copy(a);
    q->neg = false;
    uint32_t rem = mag_div_small(q, b.d[0]);
    q->neg = q->n > 0 && a.neg != b.neg;
    *r = big_of_i64(rem);
    r->neg = r->n > 0 && a.neg;
    return;
  }
  if (b.n >= HALVES_MIN && a.n - b.n >= HALVES_MIN) {
    divrem_long(a, b, q, r);
    return;
  }
  *q = big_alloc(a.n - b.n + 1);
  *r = big_alloc(b.n);
  divmnu(q->d, r->d, a.d, b.d, a.n, b.n);
  q->n = a.n - b.n + 1;
  r->n = b.n;
  q->neg = a.neg != b.neg;
  r->neg = a.neg;
  trim(q);
  trim(r);
}

/* {1 Division by halves}

   These work on numbers that are not negative. A part of one shares its limbs, so only what
   big_alloc made is freed. */

/* The limbs of [x] from [from] up to [to], without copying them. */
static big part(big x, uint32_t from, uint32_t to) {
  if (to > x.n) to = x.n;
  if (from > to) from = to;
  big r = {x.d + from, to - from, false};
  trim(&r);
  return r;
}

/* high * 2^(32 n) + low, for low below 2^(32 n). */
static big joined(big high, big low, uint32_t n) {
  big r = big_alloc(high.n + n);
  memcpy(r.d, low.d, low.n * sizeof(uint32_t));
  memset(r.d + low.n, 0, (size_t)(n - low.n) * sizeof(uint32_t));
  memcpy(r.d + n, high.d, high.n * sizeof(uint32_t));
  r.n = high.n + n;
  trim(&r);
  return r;
}

/* Puts [y] in [x]'s place. */
static void become(big *x, big y) {
  big_free(x);
  *x = y;
}

static void divrem_halves(big a, big b, big *q, big *r);

/* a / b and a % b, dividing by [b] without its low [k] limbs. That guesses a quotient at most a
   little too large, since [b]'s top bit is set. What is left is then below zero, and adding [b]
   back once or twice corrects both. */
static void divrem_by_top(big a, big b, uint32_t k, big *q, big *r) {
  big guess, rest;
  divrem_halves(part(a, k, a.n), part(b, k, b.n), &guess, &rest);
  big left = joined(rest, part(a, 0, k), k), over = big_mul(guess, part(b, 0, k));
  become(&left, big_sub(left, over));
  big_free(&rest);
  big_free(&over);
  if (left.neg) {
    big one = big_of_i64(1);
    while (left.neg) {
      become(&guess, big_sub(guess, one));
      become(&left, big_add(left, b));
    }
    big_free(&one);
  }
  *q = guess;
  *r = left;
}

/* a / b and a % b, for [b] whose top bit is set, and a quotient of no more limbs than [b]. */
static void divrem_halves(big a, big b, big *q, big *r) {
  if (a.n < b.n + HALVES_MIN) {
    big_divrem(a, b, q, r);
    return;
  }
  uint32_t m = a.n - b.n, k = m / 2;
  /* A quotient of [m] limbs needs little more than as many of [b]'s. Dividing by the rest at each
     halving would take the product of their lengths. */
  if (b.n >= m + HALVES_MIN) {
    divrem_by_top(a, b, b.n - m, q, r);
    return;
  }
  /* The quotient's high half, then its low half from what that leaves. */
  big high, low, left;
  divrem_by_top(part(a, k, a.n), b, k, &high, &left);
  become(&left, joined(left, part(a, 0, k), k));
  divrem_by_top(left, b, k, &low, r);
  big_free(&left);
  /* The low half is below 2^(32 k), as what was left is below [b]. */
  *q = joined(high, low, k);
  big_free(&high);
  big_free(&low);
}

/* |a| shifted left by [s] < 32 bits. */
static big shifted_left(big a, int s) {
  big r = big_copy(a);
  r.neg = false;
  mag_mul_add(&r, (uint32_t)1 << s, 0);
  return r;
}

/* big_divrem for a long quotient and divisor. [a] is divided in pieces as long as [b], from the
   top, as by hand, with each piece a digit. */
static void divrem_long(big a, big b, big *q, big *r) {
  /* Both times a power of two, so that [b]'s top bit is set: the quotient is the same. */
  int s = __builtin_clz(b.d[b.n - 1]);
  big x = shifted_left(a, s), y = shifted_left(b, s);
  uint32_t n = y.n, pieces = (x.n - 1) / n + 1;
  big quotient = big_alloc(pieces * n), left = big_alloc(1);
  memset(quotient.d, 0, (size_t)pieces * n * sizeof(uint32_t));
  for (uint32_t i = pieces; i-- > 0;) {
    big digit, rest;
    become(&left, joined(left, part(x, i * n, (i + 1) * n), n));
    divrem_halves(left, y, &digit, &rest);
    become(&left, rest);
    memcpy(quotient.d + i * n, digit.d, digit.n * sizeof(uint32_t));
    big_free(&digit);
  }
  mag_div_small(&left, (uint32_t)1 << s);
  big_free(&x);
  big_free(&y);
  quotient.n = pieces * n;
  quotient.neg = a.neg != b.neg;
  left.neg = a.neg;
  trim(&quotient);
  trim(&left);
  *q = quotient;
  *r = left;
}

/* {1 Powers of ten} */

/* Text of more digits than this is read and written by halves. */
#define DIGITS_MIN 1152
/* As many halvings as any text could need. */
#define LEVELS 52

/* 10^(DIGITS_MIN * 2^i) for each i below [n], each the square of the one before. */
typedef struct {
  big at[LEVELS];
  int n;
} tens;

static big big_scale(big a, int64_t k);

static void tens_add(tens *t) {
  if (t->n == 0) {
    big one = big_of_i64(1);
    t->at[0] = big_scale(one, DIGITS_MIN);
    big_free(&one);
  } else {
    t->at[t->n] = big_mul(t->at[t->n - 1], t->at[t->n - 1]);
  }
  t->n++;
}

static void tens_free(tens *t) {
  for (int i = 0; i < t->n; i++) big_free(&t->at[i]);
}

/* |a| * 10^k, keeping a's sign. */
static big big_scale(big a, int64_t k) {
  big r = big_copy(a);
  if (k >= 2 * DIGITS_MIN) {
    tens t = {.n = 0};
    for (int64_t units = k / DIGITS_MIN; units != 0 && r.n > 0; units >>= 1) {
      tens_add(&t);
      if (units & 1) become(&r, big_mul(r, t.at[t.n - 1]));
    }
    tens_free(&t);
    k %= DIGITS_MIN;
  }
  bool neg = r.neg;
  for (; k >= 9; k -= 9) mag_mul_add(&r, 1000000000u, 0);
  static const uint32_t small[] = {1, 10, 100, 1000, 10000, 100000, 1000000, 10000000, 100000000};
  if (k > 0) mag_mul_add(&r, small[k], 0);
  r.neg = neg;
  trim(&r);
  return r;
}

static bool big_is_zero(big a) { return a.n == 0; }
static bool big_is_even(big a) { return a.n == 0 || (a.d[0] & 1) == 0; }

/* Writes the last [len] decimal digits of [a], which is not negative, with zeros in front where it
   has fewer. */
static void write_short(big a, char *s, size_t len) {
  big t = big_copy(a);
  while (len > 0) {
    uint32_t chunk = mag_div_small(&t, 1000000000u);
    for (int i = 0; i < 9 && len > 0; i++) {
      s[--len] = (char)('0' + chunk % 10);
      chunk /= 10;
    }
  }
  big_free(&t);
}

/* The same for DIGITS_MIN * 2^level digits, when [a] has no more. */
static void write_halves(big a, char *s, int level, const tens *t) {
  size_t len = (size_t)DIGITS_MIN << level;
  if (level == 0 || a.n == 0) {
    write_short(a, s, len);
    return;
  }
  big high, low;
  big_divrem(a, t->at[level - 1], &high, &low);
  write_halves(high, s, level - 1, t);
  write_halves(low, s + len / 2, level - 1, t);
  big_free(&high);
  big_free(&low);
}

/* The decimal digits of |a|, most significant first, as a NUL-ended string to free. */
static char *digits(big a) {
  a.neg = false;
  tens t = {.n = 0};
  int level = 0;
  /* 32 bits make under 9.64 digits. */
  size_t len = (size_t)a.n * 241 / 25 + 1;
  if (len > DIGITS_MIN) {
    while ((size_t)DIGITS_MIN << level < len) {
      tens_add(&t);
      level++;
    }
    /* The top power may be past [a], which then has fewer digits. */
    while (level > 0 && mag_cmp(a, t.at[level - 1]) < 0) level--;
    len = (size_t)DIGITS_MIN << level;
  }
  char *s = mori_grow(NULL, len + 1);
  if (len < DIGITS_MIN) write_short(a, s, len);
  else write_halves(a, s, level, &t);
  tens_free(&t);
  size_t zeros = 0;
  while (zeros + 1 < len && s[zeros] == '0') zeros++;
  memmove(s, s + zeros, len - zeros);
  s[len - zeros] = '\0';
  return s;
}

/* A magnitude from ASCII digits. [t] has powers for halving them. */
static big read_digits(const char *s, size_t n, tens *t) {
  if (n <= DIGITS_MIN) {
    big r = big_alloc(1);
    for (size_t i = 0; i < n;) {
      uint32_t chunk = 0, scale = 1;
      do {
        chunk = chunk * 10 + (uint32_t)(s[i] - '0');
        scale *= 10;
        i++;
      } while (i % 9 != 0 && i < n);
      mag_mul_add(&r, scale, chunk);
    }
    trim(&r);
    return r;
  }
  int level = 0;
  while ((size_t)DIGITS_MIN << (level + 1) < n) level++;
  while (t->n <= level) tens_add(t);
  size_t below = (size_t)DIGITS_MIN << level;
  big high = read_digits(s, n - below, t), low = read_digits(s + n - below, below, t);
  become(&high, big_mul(high, t->at[level]));
  become(&high, big_add(high, low));
  big_free(&low);
  return high;
}

static big of_digits(const char *s, size_t n) {
  tens t = {.n = 0};
  big r = read_digits(s, n, &t);
  tens_free(&t);
  return r;
}

/* {1 Blocks} */

static mv make(big x, uint8_t kind, int32_t places) {
  mori_big *b = mori_alloc(sizeof(mori_big) + (size_t)x.n * sizeof(uint32_t));
  b->h = (mori_block){1, kind, 0, 0, x.n, x.n};
  b->places = places;
  b->negative = x.neg;
  memcpy(b->limbs, x.d, x.n * sizeof(uint32_t));
  big_free(&x);
  return MORI_VALUE(b);
}

static mv make_big(big x) { return make(x, MK_BIG, 0); }
static mv make_decimal(big units, int32_t places) { return make(units, MK_DECIMAL, places); }

static int32_t places_of(mv v) { return BIG(v)->places; }

/* [v]'s units with [n] >= its places, the same value. */
static big widen(mv v, int32_t n) {
  big u = big_of(v);
  if (n == places_of(v)) return u;
  big w = big_scale(u, n - places_of(v));
  big_free(&u);
  return w;
}

/* {1 Text} */

/* The text with its places, as Decimal.to_string: `12.50`, `-0.5`, `2`. Zeros go in front
   of digits fewer than the places, so there is a digit before the point. */
static mv text_of(mv v) {
  mori_big *b = BIG(v);
  big u = big_of(v);
  char *ds = digits(u);
  big_free(&u);
  size_t len = strlen(ds), places = b->h.kind == MK_DECIMAL ? (size_t)b->places : 0;
  mori_buffer out = {0};
  if (b->negative) mori_buffer_add(&out, "-", 1);
  if (places == 0) {
    mori_buffer_add(&out, ds, len);
  } else {
    mori_buffer padded = {0};
    for (size_t i = len; i < places + 1; i++) mori_buffer_add(&padded, "0", 1);
    mori_buffer_add(&padded, ds, len);
    size_t cut = padded.len - places;
    mori_buffer_add(&out, padded.data, cut);
    mori_buffer_add(&out, ".", 1);
    mori_buffer_add(&out, padded.data + cut, places);
    free(padded.data);
  }
  free(ds);
  return mori_buffer_string(&out);
}

mv mori_number_show(mv v) { return text_of(v); }

/* Reads `-12.50` or `7`, keeping the places written, as Decimal.of_string; 0 when
   the text is not a number. A Decimal's JSON exponent shifts the point (D0090). */
mv mori_number_parse(const char *t, size_t n, uint8_t kind, int shift) {
  char *clean = mori_grow(NULL, n + 1);
  size_t len = 0;
  for (size_t i = 0; i < n; i++)
    if (t[i] != '_') clean[len++] = t[i];
  size_t i = 0;
  bool negative = false;
  if (len > 0 && (clean[0] == '-' || clean[0] == '+')) {
    negative = clean[0] == '-';
    i = 1;
  }
  size_t whole = i;
  while (i < len && clean[i] >= '0' && clean[i] <= '9') i++;
  size_t whole_len = i - whole;
  size_t frac = i, frac_len = 0;
  bool point = kind == MK_DECIMAL && i < len && clean[i] == '.';
  if (point) {
    frac = ++i;
    while (i < len && clean[i] >= '0' && clean[i] <= '9') i++;
    frac_len = i - frac;
  }
  mv r = 0;
  if (i == len && whole_len > 0 && (!point || frac_len > 0)) {
    if (point) memmove(clean + whole + whole_len, clean + frac, frac_len);
    big u = of_digits(clean + whole, whole_len + frac_len);
    u.neg = negative && u.n > 0;
    int64_t places = (int64_t)frac_len - shift;
    if (places < 0) {
      big scaled = big_scale(u, -places);
      big_free(&u);
      u = scaled;
      places = 0;
    }
    if (places > INT32_MAX) mori_crash(NULL, "out of memory");
    r = make(u, kind, (int32_t)places);
  }
  free(clean);
  return r;
}

/* {1 Arithmetic} */

static mv decimal_add(mv a, mv b, bool subtract) {
  int32_t n = places_of(a) > places_of(b) ? places_of(a) : places_of(b);
  big x = widen(a, n), y = widen(b, n);
  big r = subtract ? big_sub(x, y) : big_add(x, y);
  big_free(&x);
  big_free(&y);
  return make_decimal(r, n);
}

static mv decimal_mul(mv a, mv b, const char *site) {
  if (places_of(a) > INT32_MAX - places_of(b)) mori_crash(site, "out of memory");
  big x = big_of(a), y = big_of(b);
  big r = big_mul(x, y);
  big_free(&x);
  big_free(&y);
  return make_decimal(r, places_of(a) + places_of(b));
}

/* n / d rounded to an integer, half to even, as Decimal.round_div. */
static big round_div(big n, big d) {
  big q, r;
  big_divrem(n, d, &q, &r);
  big twice = mag_add(r, r, false);
  big dm = big_copy(d);
  dm.neg = false;
  int c = mag_cmp(twice, dm);
  big_free(&twice);
  big_free(&dm);
  big_free(&r);
  if (c < 0 || (c == 0 && big_is_even(q))) return q;
  big one = big_of_i64((n.neg != d.neg) ? -1 : 1);
  big result = big_add(q, one);
  big_free(&one);
  big_free(&q);
  return result;
}

/* [d] with exactly [n] places, rounded half to even. */
static mv decimal_round(mv d, int32_t n) {
  if (n >= places_of(d)) return make_decimal(widen(d, n), n);
  big u = big_of(d), one = big_of_i64(1);
  big ten = big_scale(one, places_of(d) - n);
  big r = round_div(u, ten);
  big_free(&u);
  big_free(&one);
  big_free(&ten);
  return make_decimal(r, n);
}

#define MAX_PLACES 20

/* a / b: the larger count of places, or more if the exact quotient needs them, up to 20;
   past that, rounded half to even (D0072). b is not zero. */
static mv decimal_div(mv a, mv b) {
  int32_t least = places_of(a) > places_of(b) ? places_of(a) : places_of(b);
  int32_t limit = least > MAX_PLACES ? least : MAX_PLACES;
  big au = big_of(a), bu = big_of(b);
  big d = big_scale(bu, places_of(a));
  for (int64_t p = least; p <= limit; p++) {
    big n = big_scale(au, (int64_t)p + places_of(b));
    big q, r;
    big_divrem(n, d, &q, &r);
    big_free(&n);
    bool exact = big_is_zero(r);
    big_free(&r);
    if (exact) {
      big_free(&au);
      big_free(&bu);
      big_free(&d);
      return make_decimal(q, (int32_t)p);
    }
    big_free(&q);
  }
  big n = big_scale(au, (int64_t)limit + places_of(b));
  big q = round_div(n, d);
  big_free(&n);
  big_free(&au);
  big_free(&bu);
  big_free(&d);
  return make_decimal(q, limit);
}

static mv decimal_rem(mv a, mv b) {
  int32_t n = places_of(a) > places_of(b) ? places_of(a) : places_of(b);
  big x = widen(a, n), y = widen(b, n), q, r;
  big_divrem(x, y, &q, &r);
  big_free(&x);
  big_free(&y);
  big_free(&q);
  return make_decimal(r, n);
}

static bool is_zero(mv v) { return BIG(v)->h.n == 0; }

/* `+ - * / %` on two Decimals or two BigInts, for the runtime's general arithmetic. */
mv mori_number_arith(int op, mv a, mv b, const char *site) {
  bool decimal = MORI_BLOCK(a)->kind == MK_DECIMAL;
  if ((op == 3 || op == 4) && is_zero(b)) mori_crash(site, "division by zero");
  if (decimal) switch (op) {
    case 0: return decimal_add(a, b, false);
    case 1: return decimal_add(a, b, true);
    case 2: return decimal_mul(a, b, site);
    case 3: return decimal_div(a, b);
    default: return decimal_rem(a, b);
    }
  big x = big_of(a), y = big_of(b), r;
  switch (op) {
  case 0: r = big_add(x, y); break;
  case 1: r = big_sub(x, y); break;
  case 2: r = big_mul(x, y); break;
  default: {
    big q, m;
    big_divrem(x, y, &q, &m);
    if (op == 3) {
      big_free(&m);
      r = q;
    } else {
      big_free(&q);
      r = m;
    }
  }
  }
  big_free(&x);
  big_free(&y);
  return make_big(r);
}

mv mori_number_neg(mv a) {
  big x = big_of(a);
  big r = big_neg(x);
  big_free(&x);
  return make(r, MORI_BLOCK(a)->kind, places_of(a));
}

/* A Decimal power keeps the places of the corresponding repeated multiplication. */
mv mori_number_pow(mv a, int64_t n, const char *site) {
  uint8_t kind = MORI_BLOCK(a)->kind;
  if (n < 0 || n > 1000000)
    mori_crash(site, "%s power %" PRId64 " is out of range", kind == MK_BIG ? "BigInt" : "Decimal", n);
  int64_t places = n * places_of(a);
  big base = big_of(a), acc = big_of_i64(1);
  /* A larger power would take minutes and gigabytes, so it ends here, as it does interpreted. */
  uint64_t bits = base.n == 0 ? 0 : (uint64_t)base.n * 32 - (uint32_t)__builtin_clz(base.d[base.n - 1]);
  if (places > INT32_MAX || (double)bits * (double)n > 0x1p36) {
    big_free(&base);
    big_free(&acc);
    mori_crash(site, "out of memory");
  }
  while (n != 0) {
    if (n & 1) {
      big t = big_mul(acc, base);
      big_free(&acc);
      acc = t;
    }
    n >>= 1;
    if (n != 0) {
      big t = big_mul(base, base);
      big_free(&base);
      base = t;
    }
  }
  big_free(&base);
  return make(acc, kind, (int32_t)places);
}

/* {1 Equality, order and hashing} */

/* By value, so 0d equals 0.00d. */
int mori_number_compare(mv a, mv b) {
  if (MORI_BLOCK(a)->kind == MK_BIG) {
    big x = big_of(a), y = big_of(b);
    int c = big_cmp(x, y);
    big_free(&x);
    big_free(&y);
    return c;
  }
  int32_t n = places_of(a) > places_of(b) ? places_of(a) : places_of(b);
  big x = widen(a, n), y = widen(b, n);
  int c = big_cmp(x, y);
  big_free(&x);
  big_free(&y);
  return c;
}

/* A Decimal hashes without the places its value does not need, so equal ones hash alike. */
uint64_t mori_number_hash(mv v) {
  big u = big_of(v);
  int32_t places = places_of(v);
  while (places > 0 && u.n > 0) {
    big t = big_copy(u);
    if (mag_div_small(&t, 10) != 0) {
      big_free(&t);
      break;
    }
    big_free(&u);
    u = t;
    places--;
  }
  if (u.n == 0) places = 0;
  uint64_t h = mori_hash_word((uint64_t)places ^ ((uint64_t)u.neg << 40));
  for (uint32_t i = 0; i < u.n; i++) h = mori_hash_word(h ^ u.d[i]);
  big_free(&u);
  return h;
}

/* {1 The prelude's methods} */

mv mori_p_int_to_decimal(mv n) { return make_decimal(big_of_i64(mori_int_value(n)), 0); }
mv mori_p_int_to_big_int(mv n) { return make_big(big_of_i64(mori_int_value(n))); }
mv mori_p_decimal_places(mv d) { return mori_int(places_of(d)); }

mv mori_p_decimal_to_fixed(mv d, mv places, const char *site) {
  int64_t n = mori_int_value(places);
  if (n < 0) n = 0;
  if (n > INT32_MAX / 2) mori_crash(site, "out of memory");
  mv r = decimal_round(d, (int32_t)n);
  mv s = text_of(r);
  mori_drop(r);
  return s;
}

/* `String.to_decimal()` reads the text without the spaces around it. */
mv mori_p_string_to_decimal(mv s) {
  const char *t = mori_text(s);
  size_t from = 0, to = mori_text_len(s);
  while (from < to && (t[from] == ' ' || t[from] == '\t' || t[from] == '\n' || t[from] == '\r' || t[from] == '\f')) from++;
  while (to > from && (t[to - 1] == ' ' || t[to - 1] == '\t' || t[to - 1] == '\n' || t[to - 1] == '\r' || t[to - 1] == '\f')) to--;
  mv d = mori_number_parse(t + from, to - from, MK_DECIMAL, 0);
  return d == 0 ? MORI_NOTHING : d;
}

mv mori_p_list_sum_decimal(mv xs) {
  mv total = make_decimal(big_alloc(1), 0);
  for (uint32_t i = 0; i < mori_length(xs); i++) {
    mv next = decimal_add(total, MORI_FIELDS(xs)[i], false);
    mori_drop(total);
    total = next;
  }
  return total;
}
