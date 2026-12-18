/* Bytes, and the sized integers' conversions. Bytes are laid out as a String is, with kind
   MK_BYTES, and never change once made. */

#include "mori.h"
#include "rt_internal.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

mv mori_p_bytes_length(mv b) { return mori_small((int64_t)mori_text_len(b)); }

mv mori_p_bytes_take(mv b, mv count) {
  int64_t k = mori_int_value(count), n = (int64_t)mori_text_len(b);
  if (k >= n) {
    mori_dup(b);
    return b;
  }
  return mori_bytes_new(mori_text(b), k < 0 ? 0 : (size_t)k);
}

mv mori_p_bytes_to_hex(mv b) {
  static const char digits[] = "0123456789abcdef";
  size_t n = mori_text_len(b);
  mv s = mori_string_alloc(2 * n);
  for (size_t i = 0; i < n; i++) {
    unsigned char c = (unsigned char)mori_text(b)[i];
    MORI_STRING(s)->data[2 * i] = digits[c >> 4];
    MORI_STRING(s)->data[2 * i + 1] = digits[c & 15];
  }
  return s;
}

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
