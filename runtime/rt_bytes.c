/* Bytes, and the sized integers' conversions. Bytes are laid out as a String is, with kind
   MK_BYTES, and never change once made. */

#include "mori.h"
#include "rt_internal.h"
#include "rt_simd.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

mv mori_p_bytes_length(mv b) { return mori_small((int64_t)mori_text_len(b)); }

/* A buffer for C to fill (D0120). mori_string_alloc leaves the bytes as they were. */
mv mori_p_bytes_zeroed(mv count, const char *site) {
  int64_t n = mori_int_value(count);
  if (n < 0) n = 0;
  if ((uint64_t)n > PTRDIFF_MAX - sizeof(mori_string) - 1) mori_crash(site, "out of memory");
  mv b = mori_string_alloc((size_t)n);
  memset(MORI_STRING(b)->data, 0, (size_t)n);
  MORI_BLOCK(b)->kind = MK_BYTES;
  return b;
}

mv mori_p_bytes_take(mv b, mv count) {
  int64_t k = mori_int_value(count), n = (int64_t)mori_text_len(b);
  if (k >= n) {
    mori_dup(b);
    return b;
  }
  return mori_bytes_new(mori_text(b), k < 0 ? 0 : (size_t)k);
}

#if MORI_SSE2
/* Nibbles past nine skip the gap between '9' and 'a'. */
static __m128i hex_digits(__m128i n) {
  __m128i letters = _mm_cmpgt_epi8(n, _mm_set1_epi8(9));
  __m128i gap = _mm_and_si128(letters, _mm_set1_epi8('a' - '0' - 10));
  return _mm_add_epi8(_mm_add_epi8(n, _mm_set1_epi8('0')), gap);
}
#endif

mv mori_bytes_to_hex_local(mv b, mori_short_string *local) {
  static const char digits[] = "0123456789abcdef";
  size_t n = mori_text_len(b), i = 0;
  mv s = mori_text_alloc(2 * n, local);
  MORI_BLOCK(s)->aux = MORI_ASCII;
  const uint8_t *bytes = (const uint8_t *)mori_text(b);
  char *out = MORI_STRING(s)->data;
#if MORI_NEON
  /* Interleave before the lookup so the digits can be stored as a pair of vectors. */
  uint8x16_t table = vld1q_u8((const uint8_t *)digits);
  for (; n - i >= 16; i += 16) {
    uint8x16_t v = vld1q_u8(bytes + i);
    uint8x16_t hi = vshrq_n_u8(v, 4);
    uint8x16_t lo = vandq_u8(v, vdupq_n_u8(15));
    vst1q_u8((uint8_t *)out + 2 * i, vqtbl1q_u8(table, vzip1q_u8(hi, lo)));
    vst1q_u8((uint8_t *)out + 2 * i + 16, vqtbl1q_u8(table, vzip2q_u8(hi, lo)));
  }
#elif MORI_SSE2
  __m128i mask = _mm_set1_epi8(15);
  for (; n - i >= 16; i += 16) {
    __m128i v = _mm_loadu_si128((const __m128i *)(bytes + i));
    __m128i hi = hex_digits(_mm_and_si128(_mm_srli_epi16(v, 4), mask));
    __m128i lo = hex_digits(_mm_and_si128(v, mask));
    _mm_storeu_si128((__m128i *)(out + 2 * i), _mm_unpacklo_epi8(hi, lo));
    _mm_storeu_si128((__m128i *)(out + 2 * i + 16), _mm_unpackhi_epi8(hi, lo));
  }
#endif
  for (; i < n; i++) {
    out[2 * i] = digits[bytes[i] >> 4];
    out[2 * i + 1] = digits[bytes[i] & 15];
  }
  return s;
}

mv mori_p_bytes_to_hex(mv b) { return mori_bytes_to_hex_local(b, NULL); }

static int hex_digit(char c) {
  if (c >= '0' && c <= '9') return c - '0';
  if (c >= 'a' && c <= 'f') return c - 'a' + 10;
  if (c >= 'A' && c <= 'F') return c - 'A' + 10;
  return -1;
}

/* Two hex digits a byte, in either case, with any whitespace between bytes. */
mv mori_p_bytes_from_hex(mv text) {
  const char *t = mori_text(text);
  size_t n = mori_text_len(text), len = 0;
  char *out = mori_grow(NULL, n / 2 + 1);
  for (size_t i = 0; i < n;) {
    char c = t[i];
    if (c == ' ' || c == '\t' || c == '\n' || c == '\r') {
      i++;
      continue;
    }
    int hi = hex_digit(c), lo = i + 1 < n ? hex_digit(t[i + 1]) : -1;
    if (hi < 0 || lo < 0) {
      free(out);
      return mori_none();
    }
    out[len++] = (char)(hi * 16 + lo);
    i += 2;
  }
  mv b = mori_bytes_new(out, len);
  free(out);
  return mori_some(b);
}

/* Bytes show as the literal that builds them, `<<1, 2>>` (D0082). */
mv mori_p_bytes_show(mv b) {
  mori_buffer buf = {0};
  mori_buffer_add(&buf, "<<", 2);
  for (size_t i = 0; i < mori_text_len(b); i++) {
    char digits[8];
    if (i) mori_buffer_add(&buf, ", ", 2);
    int len = snprintf(digits, sizeof digits, "%u", (unsigned)(unsigned char)mori_text(b)[i]);
    mori_buffer_add(&buf, digits, (size_t)len);
  }
  mori_buffer_add(&buf, ">>", 2);
  return mori_buffer_string(&buf);
}

/* {1 Sized integers}

   An Int64 is an Int at run time; the others are MK_SIZED blocks whose `aux` says which. */

static bool is_sized(mv v) { return mori_is_ptr(v) && MORI_BLOCK(v)->kind == MK_SIZED; }
static int64_t raw(mv v) { return is_sized(v) ? ((mori_int64 *)(uintptr_t)v)->i : mori_int_value(v); }

/* A UInt64 past Int's largest is halved, converted and doubled, as Prims_bytes does. */
mv mori_p_sized_to_float(mv v) {
  int64_t n = raw(v);
  if (is_sized(v) && MORI_BLOCK(v)->aux == MS_U64 && n < 0)
    return mori_float_new((double)((uint64_t)n >> 1) * 2.0);
  return mori_float_new((double)n);
}

/* Keeps the low bits of [n] that type [which] holds, with its sign, as Num.wrap. */
static int64_t wrap(uint8_t which, int64_t n) {
  static const int bits[] = {8, 16, 32, 8, 16, 32, 64};
  int b = bits[which];
  if (b == 64) return n;
  uint64_t low = (uint64_t)n & ((UINT64_C(1) << b) - 1);
  if (which <= MS_I32 && (low >> (b - 1)) & 1) return (int64_t)(low - (UINT64_C(1) << b));
  return (int64_t)low;
}

mv mori_p_sized_wrapping_add(mv a, mv b) {
  int64_t n = (int64_t)((uint64_t)raw(a) + (uint64_t)raw(b));
  if (!is_sized(a)) return mori_int(n);
  uint8_t which = MORI_BLOCK(a)->aux;
  return mori_sized_new(which, wrap(which, n));
}

/* {1 Binary literals and patterns (D0030)}

   Each layout is static. The compiler has already read the segment kinds, integer
   literals, and references to preceding bindings (Emit.binary_block). */

/* Check the sign and magnitude before taking the low bits. A positive UInt64 and
   a negative Int can have identical bits, and a BigInt may have more than 64. */
static uint64_t segment_bits(mv value, const mori_segment *s, const char *site) {
  bool negative;
  uint64_t magnitude;
  if (mori_is_ptr(value) && MORI_BLOCK(value)->kind == MK_BIG) {
    const mori_big *b = (const mori_big *)(uintptr_t)value;
    if (b->h.n > 2) goto overflow;
    negative = b->negative;
    magnitude = b->h.n ? b->limbs[0] : 0;
    if (b->h.n == 2) magnitude |= (uint64_t)b->limbs[1] << 32;
  } else {
    int64_t n = raw(value);
    negative = n < 0 && !(is_sized(value) && MORI_BLOCK(value)->aux == MS_U64);
    magnitude = negative ? 0 - (uint64_t)n : (uint64_t)n;
  }
  unsigned bits = 8 * s->width;
  if (s->is_signed) {
    uint64_t half = UINT64_C(1) << (bits - 1);
    if (negative ? magnitude > half : magnitude >= half) goto overflow;
  } else if (negative || (bits < 64 && magnitude >= (UINT64_C(1) << bits))) {
    goto overflow;
  }
  return negative ? 0 - magnitude : magnitude;

overflow:
  mori_crash(site, "%s does not fit in %s%u%s segment", mori_text(mori_p_show(value)),
             s->is_signed ? "an i" : "a u", 8u * s->width,
             s->width == 1 ? "" : s->big_endian ? "be" : "le");
}

/* Offset of byte i, counting from the least significant. */
static unsigned byte_at(const mori_segment *s, unsigned i) {
  return s->big_endian ? s->width - 1 - i : i;
}

mv mori_p_bytes_build(uint32_t n, const mv *args, const char *site) {
  const mori_layout *layout = (const mori_layout *)(uintptr_t)args[0];
  mori_buffer b = {0};
  for (uint32_t i = 1; i < n; i++) {
    const mori_segment *s = &layout->segments[i - 1];
    if (s->kind == B_INT) {
      uint64_t bits = segment_bits(args[i], s, site);
      char bytes[8];
      for (unsigned j = 0; j < s->width; j++)
        bytes[byte_at(s, j)] = (char)(bits >> (8 * j));
      mori_buffer_add(&b, bytes, s->width);
    } else {
      mori_buffer_text(&b, args[i]);
    }
  }
  mv result = mori_buffer_string(&b);
  MORI_BLOCK(result)->kind = MK_BYTES;
  return result;
}

static mv bind_integer(const mori_segment *s, uint64_t bits) {
  if (s->is_signed && s->width == 8) return mori_int((int64_t)bits);
  static const uint8_t signed_types[] = {[1] = MS_I8, [2] = MS_I16, [4] = MS_I32};
  static const uint8_t unsigned_types[] = {[1] = MS_U8, [2] = MS_U16, [4] = MS_U32, [8] = MS_U64};
  uint8_t type = (s->is_signed ? signed_types : unsigned_types)[s->width];
  return mori_sized_new(type, (int64_t)bits);
}

mv mori_p_bytes_match(mv bytes, mv spec) {
  const mori_layout *layout = (const mori_layout *)(uintptr_t)spec;
  const char *p = mori_text(bytes);
  size_t left = mori_text_len(bytes);
  mv tuple = mori_make(MK_TUPLE, 0, layout->bindings);
  mv *fields = MORI_FIELDS(tuple);
  uint32_t bound = 0;
  for (uint32_t i = 0; i < layout->h.n; i++) {
    const mori_segment *s = &layout->segments[i];
    uint64_t width = s->width;
    switch ((enum mori_segment_kind)s->kind) {
    case B_INT: break;
    case B_REST: width = left; break;
    case B_COUNT: width = s->arg; break;
    case B_BOUND: width = (uint64_t)raw(fields[s->arg]); break;
    }
    /* Negative lengths and UInt64s past Int.max both exceed the remaining input. */
    if (width > left) goto mismatch;
    if (s->kind == B_INT && s->action != B_SKIP) {
      uint64_t bits = 0;
      for (unsigned j = 0; j < s->width; j++)
        bits |= (uint64_t)(uint8_t)p[byte_at(s, j)] << (8 * j);
      unsigned size = 8 * s->width;
      if (s->is_signed && size < 64 && (bits >> (size - 1))) bits |= UINT64_MAX << size;
      if (s->action == B_EQUAL && bits != s->arg) goto mismatch;
      if (s->action == B_BIND) fields[bound++] = bind_integer(s, bits);
    } else if (s->action == B_BIND) {
      fields[bound++] = mori_bytes_new(p, width);
    }
    p += width;
    left -= width;
  }
  if (left == 0) return mori_some(tuple);

mismatch:
  /* Only the fields bound before the first mismatch hold references. */
  MORI_BLOCK(tuple)->n = bound;
  mori_drop(tuple);
  return mori_none();
}
