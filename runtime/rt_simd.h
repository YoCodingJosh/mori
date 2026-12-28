/* Copyright 2026 Josh Kennedy
   SPDX-License-Identifier: Apache-2.0 */

/* Use only instructions guaranteed by the C compiler's target. Build with
   -DMORI_NO_SIMD to run the portable paths on the same inputs. */
#ifndef MORI_RT_SIMD_H
#define MORI_RT_SIMD_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#if !defined(MORI_NO_SIMD) && defined(__aarch64__) && defined(__ARM_NEON) && !defined(__AARCH64EB__)
#include <arm_neon.h>
#define MORI_NEON 1
#else
#define MORI_NEON 0
#endif

#if !defined(MORI_NO_SIMD) && defined(__SSE2__)
#include <emmintrin.h>
#define MORI_SSE2 1
#else
#define MORI_SSE2 0
#endif

/* Bytes before a or b, or len if neither occurs. When writing JSON, also
   stop on controls and copy to out. The writer reserves len bytes, so a
   complete vector can be stored before testing it. The escape overwrites
   any extra bytes. Every high byte in the input will be copied verbatim. */
static inline size_t mori_scan_until(const char *s, size_t len, uint8_t a, uint8_t b,
                                     char *out, bool *ascii) {
  size_t i = 0;
#if MORI_NEON
  uint8x16_t seen = vdupq_n_u8(0);
  uint64_t bits = 0;
  for (; len - i >= 16; i += 16) {
    uint8x16_t x = vld1q_u8((const uint8_t *)s + i);
    uint8x16_t hit = vorrq_u8(vceqq_u8(x, vdupq_n_u8(a)), vceqq_u8(x, vdupq_n_u8(b)));
    if (out) {
      hit = vorrq_u8(hit, vcltq_u8(x, vdupq_n_u8(0x20)));
      seen = vorrq_u8(seen, x);
      vst1q_u8((uint8_t *)out + i, x);
    }
    /* Narrow pairs of 00/FF bytes to one nibble per byte, earliest in the low bits. */
    uint8x8_t pairs = vshrn_n_u16(vreinterpretq_u16_u8(hit), 4);
    bits = vget_lane_u64(vreinterpret_u64_u8(pairs), 0);
    if (bits) break;
  }
  if (out && vmaxvq_u8(seen) >= 128) *ascii = false;
  if (bits) return i + __builtin_ctzll(bits) / 4;
#elif MORI_SSE2
  __m128i seen = _mm_setzero_si128();
  unsigned bits = 0;
  for (; len - i >= 16; i += 16) {
    __m128i x = _mm_loadu_si128((const __m128i *)(s + i));
    __m128i hit = _mm_or_si128(_mm_cmpeq_epi8(x, _mm_set1_epi8((char)a)),
                               _mm_cmpeq_epi8(x, _mm_set1_epi8((char)b)));
    if (out) {
      __m128i high = _mm_and_si128(x, _mm_set1_epi8((char)0xe0));
      hit = _mm_or_si128(hit, _mm_cmpeq_epi8(high, _mm_setzero_si128()));
      seen = _mm_or_si128(seen, x);
      _mm_storeu_si128((__m128i *)(out + i), x);
    }
    bits = (unsigned)_mm_movemask_epi8(hit);
    if (bits) break;
  }
  if (out && _mm_movemask_epi8(seen)) *ascii = false;
  if (bits) return i + __builtin_ctz(bits);
#endif
  for (; i < len; i++) {
    uint8_t c = (uint8_t)s[i];
    if (c == a || c == b || (out && c < 0x20)) break;
    if (out) {
      out[i] = s[i];
      if (c >= 128) *ascii = false;
    }
  }
  return i;
}

/* The reader follows Yojson in accepting literal controls inside a string. */
static inline size_t mori_json_span(const char *s, size_t len) {
  return mori_scan_until(s, len, '"', '\\', NULL, NULL);
}

static inline size_t mori_json_copy(char *out, const char *s, size_t len, bool *ascii) {
  return mori_scan_until(s, len, '"', '\\', out, ascii);
}

#endif
