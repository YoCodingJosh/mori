/* Copyright 2026 Josh Kennedy
   SPDX-License-Identifier: Apache-2.0 */

/* Multiplying long magnitudes, for BigInts and Decimals (rt_big.c). A magnitude is an array of
   32-bit limbs, least significant first.

   Short ones multiply as by hand, which takes the product of their lengths. Long ones multiply as
   polynomials: the 16-bit halves of the limbs are coefficients, and a number theoretic transform,
   a Fourier transform in the integers modulo a prime, turns the product of two polynomials into
   that of their values, one by one. That takes n log n steps for n limbs.

   The prime is P = 2^64 - 2^32 + 1. It has roots of unity of every order up to 2^32, and
   2^64 = 2^32 - 1 modulo P, so a 128-bit product reduces without dividing. */

#include "mori.h"
#include "rt_internal.h"

#include <stdlib.h>
#include <string.h>

__extension__ typedef unsigned __int128 u128;

#define P 0xFFFFFFFF00000001ull
#define EPS 0xFFFFFFFFull /* 2^64 mod P */

/* From this many limbs in the shorter one, transforms are faster. */
#define TRANSFORM_MIN 400

/* The most limbs of either one that a transform takes, which bounds its memory to 400 MB. */
#define TRANSFORM_MAX ((size_t)1 << 22)

/* Each takes and gives numbers below P. */
static inline uint64_t add_mod(uint64_t a, uint64_t b) {
  uint64_t r = a + b;
  return r < a || r >= P ? r - P : r;
}

static inline uint64_t sub_mod(uint64_t a, uint64_t b) { return a >= b ? a - b : a - b + P; }

static inline uint64_t mul_mod(uint64_t a, uint64_t b) {
  u128 x = (u128)a * b;
  uint64_t lo = (uint64_t)x, hi = (uint64_t)(x >> 64);
  /* x = lo + 2^64 (hi mod 2^32) + 2^96 (hi / 2^32), and 2^96 = -1 modulo P. */
  uint64_t t = lo - (hi >> 32);
  if (lo < hi >> 32) t -= EPS;
  uint64_t u = (hi & EPS) * EPS, r = t + u;
  if (r < u) r += EPS;
  return r >= P ? r - P : r;
}

static uint64_t pow_mod(uint64_t a, uint64_t n) {
  uint64_t r = 1;
  for (; n != 0; n >>= 1, a = mul_mod(a, a))
    if (n & 1) r = mul_mod(r, a);
  return r;
}

/* The roots every step of a transform of `size` needs: w[half + j] is the j'th power of a root of
   order 2 * half, for each half a power of two below `size`. */
static uint64_t *roots(size_t size) {
  uint64_t *w = mori_grow(NULL, size * sizeof(uint64_t));
  size_t half = size / 2;
  uint64_t root = pow_mod(7, (P - 1) / size); /* 7 generates every number but 0 */
  w[half] = 1;
  for (size_t j = 1; j < half; j++) w[half + j] = mul_mod(w[half + j - 1], root);
  for (size_t i = half; i-- > 1;) w[i] = w[2 * i];
  return w;
}

/* The transform of `x`, in place, whose values come out in bit-reversed order. */
static void transform(uint64_t *x, size_t size, const uint64_t *w) {
  for (size_t half = size / 2; half > 0; half /= 2)
    for (size_t at = 0; at < size; at += 2 * half)
      for (size_t j = 0; j < half; j++) {
        uint64_t a = x[at + j], b = x[at + half + j];
        x[at + j] = add_mod(a, b);
        x[at + half + j] = mul_mod(sub_mod(a, b), w[half + j]);
      }
}

/* The inverse of `transform`, from that order, but for a factor of `size`. */
static void restore(uint64_t *x, size_t size, const uint64_t *w) {
  for (size_t half = 1; half < size; half *= 2)
    for (size_t at = 0; at < size; at += 2 * half) {
      uint64_t a = x[at], b = x[at + half];
      x[at] = add_mod(a, b);
      x[at + half] = sub_mod(a, b);
      for (size_t j = 1; j < half; j++) {
        /* The inverse of the root's j'th power is minus its (half - j)'th. */
        a = x[at + j];
        b = mul_mod(x[at + half + j], w[2 * half - j]);
        x[at + j] = sub_mod(a, b);
        x[at + half + j] = add_mod(a, b);
      }
    }
}

/* The values of the polynomial whose coefficients are `a`'s 16-bit halves. */
static uint64_t *values(const uint32_t *a, size_t n, size_t size, const uint64_t *w) {
  uint64_t *x = mori_grow(NULL, size * sizeof(uint64_t));
  for (size_t i = 0; i < n; i++) {
    x[2 * i] = a[i] & 0xFFFF;
    x[2 * i + 1] = a[i] >> 16;
  }
  memset(x + 2 * n, 0, (size - 2 * n) * sizeof(uint64_t));
  transform(x, size, w);
  return x;
}

/* Adds a * b to `r`, which has room for the sum. */
static void add_by_transform(uint32_t *r, const uint32_t *a, size_t an, const uint32_t *b, size_t bn) {
  size_t size = 1;
  while (size < 2 * (an + bn)) size *= 2;
  uint64_t *w = roots(size), *x = values(a, an, size, w);
  if (a == b && an == bn) {
    for (size_t i = 0; i < size; i++) x[i] = mul_mod(x[i], x[i]);
  } else {
    uint64_t *y = values(b, bn, size, w);
    for (size_t i = 0; i < size; i++) x[i] = mul_mod(x[i], y[i]);
    free(y);
  }
  restore(x, size, w);
  free(w);
  /* A coefficient is a sum of at most 2 * TRANSFORM_MAX products below 2^32, so below 2^55: it is
     less than P, and adding the carry cannot overflow. */
  uint64_t scale = pow_mod(size, P - 2), carry = 0;
  for (size_t i = 0; i < an + bn; i++) {
    uint64_t low = mul_mod(x[2 * i], scale) + (r[i] & 0xFFFF) + carry;
    uint64_t high = mul_mod(x[2 * i + 1], scale) + (r[i] >> 16) + (low >> 16);
    r[i] = (uint32_t)(low & 0xFFFF) | (uint32_t)(high << 16);
    carry = high >> 16;
  }
  free(x);
  for (uint32_t *more = r + an + bn; carry != 0; more++) {
    carry += *more;
    *more = (uint32_t)carry;
    carry >>= 32;
  }
}

/* The same, as by hand. */
static void add_by_hand(uint32_t *r, const uint32_t *a, size_t an, const uint32_t *b, size_t bn) {
  for (size_t i = 0; i < an; i++) {
    uint64_t carry = 0;
    for (size_t j = 0; j < bn; j++) {
      uint64_t t = (uint64_t)a[i] * b[j] + r[i + j] + carry;
      r[i + j] = (uint32_t)t;
      carry = t >> 32;
    }
    for (uint32_t *more = r + i + bn; carry != 0; more++) {
      carry += *more;
      *more = (uint32_t)carry;
      carry >>= 32;
    }
  }
}

void mori_limbs_mul(uint32_t *r, const uint32_t *a, size_t an, const uint32_t *b, size_t bn) {
  memset(r, 0, (an + bn) * sizeof(uint32_t));
  if (an < bn) {
    const uint32_t *c = a;
    size_t cn = an;
    a = b, an = bn, b = c, bn = cn;
  }
  if (bn < TRANSFORM_MIN) {
    add_by_hand(r, a, an, b, bn);
    return;
  }
  /* A number much longer than the other is multiplied in pieces of about the other's length, and
     two beyond the most that a transform takes, piece by piece. */
  size_t piece = bn < TRANSFORM_MAX ? bn : TRANSFORM_MAX;
  if (an < 2 * bn && an <= TRANSFORM_MAX) piece = an;
  for (size_t i = 0; i < an; i += piece)
    for (size_t j = 0; j < bn; j += piece) {
      size_t m = an - i < piece ? an - i : piece, n = bn - j < piece ? bn - j : piece;
      if (m < TRANSFORM_MIN || n < TRANSFORM_MIN) add_by_hand(r + i + j, a + i, m, b + j, n);
      else add_by_transform(r + i + j, a + i, m, b + j, n);
    }
}
