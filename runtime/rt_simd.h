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

/* Bytes before a, b or (optionally) a control character, or len if none.
   Only read complete blocks. The input needs no padding. */
static inline size_t mori_scan_until(const char *s, size_t len, uint8_t a, uint8_t b,
                                     bool controls) {
  size_t i = 0;
#if MORI_NEON
  for (; len - i >= 16; i += 16) {
    uint8x16_t x = vld1q_u8((const uint8_t *)s + i);
    uint8x16_t hit = vorrq_u8(vceqq_u8(x, vdupq_n_u8(a)), vceqq_u8(x, vdupq_n_u8(b)));
    if (controls) hit = vorrq_u8(hit, vcltq_u8(x, vdupq_n_u8(0x20)));
    /* Narrow pairs of 00/FF bytes to one nibble per byte, earliest in the low bits. */
    uint8x8_t pairs = vshrn_n_u16(vreinterpretq_u16_u8(hit), 4);
    uint64_t bits = vget_lane_u64(vreinterpret_u64_u8(pairs), 0);
    if (bits) return i + __builtin_ctzll(bits) / 4;
  }
#elif MORI_SSE2
  for (; len - i >= 16; i += 16) {
    __m128i x = _mm_loadu_si128((const __m128i *)(s + i));
    __m128i hit = _mm_or_si128(_mm_cmpeq_epi8(x, _mm_set1_epi8((char)a)),
                               _mm_cmpeq_epi8(x, _mm_set1_epi8((char)b)));
    if (controls) {
      __m128i high = _mm_and_si128(x, _mm_set1_epi8((char)0xe0));
      hit = _mm_or_si128(hit, _mm_cmpeq_epi8(high, _mm_setzero_si128()));
    }
    unsigned bits = (unsigned)_mm_movemask_epi8(hit);
    if (bits) return i + __builtin_ctz(bits);
  }
#endif
  for (; i < len; i++) {
    uint8_t c = (uint8_t)s[i];
    if (c == a || c == b || (controls && c < 0x20)) break;
  }
  return i;
}

/* The reader follows Yojson in accepting literal controls inside a string. */
static inline size_t mori_json_span(const char *s, size_t len, bool writing) {
  return mori_scan_until(s, len, '"', '\\', writing);
}

#endif
