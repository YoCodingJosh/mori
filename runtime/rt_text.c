/* Copyright 2026 Josh Kennedy
   SPDX-License-Identifier: Apache-2.0 */

/* Strings and bytes, standard input and output, the capabilities a program starts with,
   and random text. A String is UTF-8, and its length counts Unicode scalar values, as
   the interpreter's does. */

#include "mori.h"
#include "rt_internal.h"
#include "rt_simd.h"

#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#ifdef __APPLE__
#include <sys/random.h> /* getentropy, which glibc has in unistd.h */
#endif
#include <time.h>
#include <unistd.h>

/* {1 Strings} */

void mori_buffer_add(mori_buffer *b, const char *data, size_t len) {
  /* memcpy may not take an empty buffer's null pointer, even for no bytes. */
  if (len == 0) return;
  if (b->len + len > b->cap) {
    size_t cap = b->cap ? b->cap : 64;
    while (cap < b->len + len) cap *= 2;
    b->data = mori_grow(b->data, cap);
    b->cap = cap;
  }
  memcpy(b->data + b->len, data, len);
  b->len += len;
}

mv mori_buffer_string(mori_buffer *b) {
  mv s = mori_string_new(b->data ? b->data : "", b->len);
  free(b->data);
  *b = (mori_buffer){0};
  return s;
}

bool mori_strings_equal_long(mv a, mv b) { return mori_strings_equal(a, b); }

static bool scalar_start(char c) { return ((unsigned char)c & 0xC0) != 0x80; }

/* A string as Mori code writes it, quoted with escapes: what `debug` shows, so a list of
   strings prints as ["a", "b"]. */
mv mori_p_string_debug(mv s) {
  const char *t = mori_text(s);
  size_t n = mori_text_len(s);
  mori_buffer b = {0};
  mori_buffer_add(&b, "\"", 1);
  for (size_t i = 0; i < n; i++) {
    unsigned char c = (unsigned char)t[i];
    char hex[16];
    switch (c) {
    case '"': mori_buffer_add(&b, "\\\"", 2); break;
    case '\\': mori_buffer_add(&b, "\\\\", 2); break;
    case '\n': mori_buffer_add(&b, "\\n", 2); break;
    case '\t': mori_buffer_add(&b, "\\t", 2); break;
    case '\r': mori_buffer_add(&b, "\\r", 2); break;
    default:
      if (c < 0x20 || c == 0x7F)
        mori_buffer_add(&b, hex, (size_t)snprintf(hex, sizeof hex, "\\u{%x}", c));
      else
        mori_buffer_add(&b, (const char *)&t[i], 1);
    }
  }
  mori_buffer_add(&b, "\"", 1);
  return mori_buffer_string(&b);
}

mv mori_p_string_show(mv s) {
  mori_dup(s);
  return s;
}

/* The string [s], which nothing else holds, in a block with room for [len] bytes. The first
   time a string grows it gets just that, as most are built once; a string that grows again
   is likely being built in a loop, so its room doubles. `cap` is a string's room in bytes, or
   0 where it was never noted. */
static mv string_room(mv s, size_t len) {
  mori_block *b = MORI_BLOCK(s);
  if (b->cap >= len) return s;
  size_t room = b->cap != 0 && len < 2 * (size_t)b->cap ? 2 * (size_t)b->cap : len;
  b = mori_grow_block(b, sizeof(mori_string) + room + 1);
  b->cap = room <= UINT32_MAX ? (uint32_t)room : 0;
  return MORI_VALUE(b);
}

/* The pieces joined. Consumes the first, which grows in place when nothing else holds it, so
   building a string by adding to its end in a loop copies each byte a few times at most. No
   other piece can then be that same block, since it would hold it too. */
mv mori_p_string_concat(uint32_t n, const mv *parts) {
  size_t first = mori_text_len(parts[0]), len = first;
  for (uint32_t i = 1; i < n; i++) len += mori_text_len(parts[i]);
  mv s;
  if (mori_unique(parts[0])) {
    s = string_room(parts[0], len);
    MORI_BLOCK(s)->aux = 0; /* The appended pieces may contain multibyte text. */
    MORI_STRING(s)->len = len;
    MORI_STRING(s)->data[len] = '\0';
  } else {
    s = mori_string_alloc(len);
    memcpy(MORI_STRING(s)->data, mori_text(parts[0]), first);
    mori_drop(parts[0]);
  }
  char *at = MORI_STRING(s)->data + first;
  for (uint32_t i = 1; i < n; i++) {
    memcpy(at, mori_text(parts[i]), mori_text_len(parts[i]));
    at += mori_text_len(parts[i]);
  }
  return s;
}

mv mori_p_string_length(mv s) {
  if (MORI_BLOCK(s)->aux == MORI_ASCII) return mori_int((int64_t)mori_text_len(s));
  int64_t n = 0;
  const char *t = mori_text(s);
  for (size_t i = 0; i < mori_text_len(s); i++) n += scalar_start(t[i]);
  return mori_int(n);
}

/* Each ASCII character as a static String, so the characters of text need no memory of their
   own and are never counted: words split into characters and compared one by one, as
   levenshtein does, then compare by address. */
static struct {
  mori_block h;
  size_t len;
  char data[2];
} ascii[128];

/* Made before any process runs, so no two threads make one at once. */
void mori_text_start(void) {
  for (unsigned c = 0; c < 128; c++) {
    ascii[c].h = (mori_block){0, MK_STRING, 0, 0, 0, 0};
    ascii[c].data[0] = (char)c;
    ascii[c].len = 1;
  }
}

static mv ascii_string(unsigned char c) { return MORI_VALUE(&ascii[c]); }

mv mori_p_string_chars(mv s) {
  const char *t = mori_text(s);
  size_t len = mori_text_len(s);
  size_t count = 0;
  for (size_t i = 0; i < len; i++) count += scalar_start(t[i]);
  if (count > UINT32_MAX) mori_crash(NULL, "out of memory");
  mv xs = mori_list_new((uint32_t)count);
  size_t start = 0;
  for (uint32_t k = 0; k < count; k++) {
    size_t stop = start + 1;
    while (stop < len && !scalar_start(t[stop])) stop++;
    unsigned char c = (unsigned char)t[start];
    MORI_FIELDS(xs)[k] = stop - start == 1 && c < 128 ? ascii_string(c) : mori_string_new(t + start, stop - start);
    start = stop;
  }
  return xs;
}

/* An optional sign, then digits that fit an Int, as Prims.parse_int. */
mv mori_p_string_to_int(mv s) {
  const char *t = mori_text(s);
  size_t len = mori_text_len(s), i = 0;
  if (len == 0) return MORI_NOTHING;
  bool negative = false;
  if (t[0] == '-' || t[0] == '+') {
    negative = t[0] == '-';
    i = 1;
  }
  if (i == len) return MORI_NOTHING;
  uint64_t magnitude = 0;
  for (; i < len; i++) {
    if (t[i] < '0' || t[i] > '9') return MORI_NOTHING;
    if (magnitude > (UINT64_MAX - 9) / 10) return MORI_NOTHING;
    magnitude = magnitude * 10 + (uint64_t)(t[i] - '0');
  }
  if (negative ? magnitude > (uint64_t)INT64_MAX + 1 : magnitude > (uint64_t)INT64_MAX)
    return MORI_NOTHING;
  int64_t n = negative ? (int64_t)(0 - magnitude) : (int64_t)magnitude;
  return mori_int(n);
}

mv mori_p_string_to_utf8(mv s) { return mori_bytes_new(mori_text(s), mori_text_len(s)); }

/* [s] itself when [from] to [to] is all of it, as most trims find, else a copy of that part. */
static mv substring(mv s, size_t from, size_t to) {
  if (from == 0 && to == mori_text_len(s)) {
    mori_dup(s);
    return s;
  }
  return mori_string_new(mori_text(s) + from, to - from);
}

/* OCaml's String.trim, which the interpreter calls, takes a form feed as space too. */
static bool trim_space(char c) { return c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '\f'; }
/* What `trim_end` and `trim_start` drop. */
static bool end_space(char c) { return c == ' ' || c == '\t' || c == '\n' || c == '\r'; }

mv mori_p_string_trim(mv s) {
  const char *t = mori_text(s);
  size_t from = 0, to = mori_text_len(s);
  while (from < to && trim_space(t[from])) from++;
  while (to > from && trim_space(t[to - 1])) to--;
  return substring(s, from, to);
}

mv mori_p_string_trim_end(mv s) {
  const char *t = mori_text(s);
  size_t to = mori_text_len(s);
  while (to > 0 && end_space(t[to - 1])) to--;
  return substring(s, 0, to);
}

mv mori_p_string_trim_start(mv s) {
  const char *t = mori_text(s);
  size_t from = 0, len = mori_text_len(s);
  while (from < len && end_space(t[from])) from++;
  return substring(s, from, len);
}

/* ASCII letters only, as the interpreter's String.lowercase_ascii and its kin. */
static mv map_bytes(mv s, char (*f)(char), size_t limit) {
  size_t n = mori_text_len(s);
  mv r = mori_string_new(mori_text(s), n);
  char *d = MORI_STRING(r)->data;
  for (size_t i = 0; i < n && i < limit; i++) d[i] = f(d[i]);
  return r;
}
static char lower(char c) { return c >= 'A' && c <= 'Z' ? (char)(c + 32) : c; }
static char upper(char c) { return c >= 'a' && c <= 'z' ? (char)(c - 32) : c; }
mv mori_p_string_lower(mv s) { return map_bytes(s, lower, SIZE_MAX); }
mv mori_p_string_upper(mv s) { return map_bytes(s, upper, SIZE_MAX); }
mv mori_p_string_capitalized(mv s) { return map_bytes(s, upper, 1); }

/* The byte where scalar value [k] starts, counting from 0, or the length when there are no
   more than [k]. */
static size_t scalar_offset(mv s, int64_t k) {
  const char *t = mori_text(s);
  size_t len = mori_text_len(s);
  for (size_t i = 0; i < len; i++)
    if (scalar_start(t[i]) && k-- == 0) return i;
  return len;
}

mv mori_p_string_take(mv s, mv count) {
  int64_t k = mori_int_value(count);
  if (k <= 0) return mori_string_new("", 0);
  if ((uint64_t)k >= mori_text_len(s)) return mori_shared(s);
  return substring(s, 0, scalar_offset(s, k));
}

mv mori_p_string_drop(mv s, mv count) {
  int64_t k = mori_int_value(count);
  if (k <= 0) return mori_shared(s);
  size_t len = mori_text_len(s);
  return substring(s, (uint64_t)k >= len ? len : scalar_offset(s, k), len);
}

mv mori_p_string_drop_last(mv s, mv count) {
  int64_t k = mori_int_value(count);
  size_t end = mori_text_len(s);
  if (k <= 0) return mori_shared(s);
  if ((uint64_t)k >= end) return mori_string_new("", 0);
  /* Walk backward over just the suffix, then copy the retained prefix once. */
  while (end > 0 && k > 0)
    if (scalar_start(mori_text(s)[--end])) k--;
  return substring(s, 0, end);
}

static bool has_at(mv s, size_t at, mv part) {
  size_t n = mori_text_len(part);
  return at + n <= mori_text_len(s) && memcmp(mori_text(s) + at, mori_text(part), n) == 0;
}

mv mori_p_string_starts_with(mv s, mv prefix) { return MORI_BOOL(has_at(s, 0, prefix)); }

mv mori_p_string_ends_with(mv s, mv suffix) {
  size_t n = mori_text_len(s), m = mori_text_len(suffix);
  return MORI_BOOL(m <= n && has_at(s, n - m, suffix));
}

mv mori_p_string_repeat(mv s, mv count, const char *site) {
  size_t width = mori_text_len(s);
  int64_t n = mori_int_value(count);
  if (n <= 0 || !width) return substring(s, 0, 0);
  if (n == 1) return mori_shared(s);
  if ((uint64_t)n > (PTRDIFF_MAX - sizeof(mori_string) - 1) / width)
    mori_crash(site, "out of memory");
  size_t len = width * (size_t)n;
  mv out = mori_string_alloc(len);
  char *data = MORI_STRING(out)->data;
  memcpy(data, mori_text(s), width);
  for (size_t pos = width; pos < len;) {
    size_t chunk = pos < len - pos ? pos : len - pos;
    memcpy(data + pos, data, chunk);
    pos += chunk;
  }
  return out;
}

/* Find a nonempty separator, or return the length. Only search where the rest of the
   separator fits. Both the separator and the text can contain NUL. */
static size_t next_separator(mv s, mv sep, size_t from) {
  const char *text = mori_text(s), *part = mori_text(sep);
  size_t len = mori_text_len(s), n = mori_text_len(sep);
  while (n <= len - from) {
    const char *hit = memchr(text + from, part[0], len - from - n + 1);
    if (!hit) break;
    size_t at = (size_t)(hit - text);
    if (n == 1 || memcmp(hit + 1, part + 1, n - 1) == 0) return at;
    from = at + 1;
  }
  return len;
}

mv mori_p_string_contains(mv s, mv part) {
  return MORI_BOOL(mori_text_len(part) == 0 || next_separator(s, part, 0) < mori_text_len(s));
}

mv mori_p_string_split(mv s, mv sep) {
  if (mori_text_len(sep) == 0) return mori_p_string_chars(s);
  mv parts = mori_list_new(0);
  size_t start = 0;
  for (;;) {
    size_t at = next_separator(s, sep, start);
    parts = mori_list_push(parts, substring(s, start, at));
    if (at == mori_text_len(s)) return parts;
    start = at + mori_text_len(sep);
  }
}

/* Write the spans directly, so a match costs no temporary string or list entry. */
mv mori_p_string_replace(mv s, mv target, mv replacement) {
  if (mori_text_len(target) == 0) return mori_shared(s);
  size_t len = mori_text_len(s), start = 0, at = next_separator(s, target, 0);
  if (at == len) return mori_shared(s);
  mori_buffer out = {0};
  do {
    mori_buffer_add(&out, mori_text(s) + start, at - start);
    mori_buffer_text(&out, replacement);
    start = at + mori_text_len(target);
    at = next_separator(s, target, start);
  } while (at != len);
  mori_buffer_add(&out, mori_text(s) + start, len - start);
  return mori_buffer_string(&out);
}

/* For both lines() and a loop directly over it. A final line consisting only
   of CR counts as the empty line after the last newline, which is omitted. */
static size_t line_limit(const char *text, size_t len) {
  if (len && text[len - 1] == '\r' && (len == 1 || text[len - 2] == '\n')) return len - 1;
  return len;
}

static size_t line_stop(const char *text, size_t start, size_t len) {
  const char *lf = memchr(text + start, '\n', len - start);
  return lf ? (size_t)(lf - text) : len;
}

static mv line_at(const char *text, size_t start, size_t stop, mori_short_string *local) {
  if (stop > start && text[stop - 1] == '\r') stop--;
  size_t len = stop - start;
  mv s = mori_text_alloc(len, local);
  memcpy(MORI_STRING(s)->data, text + start, len);
  return s;
}

int64_t mori_line_last(mv s) {
  return (int64_t)line_limit(mori_text(s), mori_text_len(s)) - 1;
}

int64_t mori_line_stop(mv s, int64_t start) {
  return (int64_t)line_stop(mori_text(s), (size_t)start, mori_text_len(s));
}

mv mori_line_at(mv s, int64_t start, int64_t stop, mori_short_string *local) {
  return line_at(mori_text(s), (size_t)start, (size_t)stop, local);
}

static mv lines_of(const char *text, size_t len) {
  mv lines = mori_list_new(0);
  size_t start = 0, limit = line_limit(text, len);
  while (start < limit) {
    size_t stop = line_stop(text, start, len);
    lines = mori_list_push(lines, line_at(text, start, stop, NULL));
    start = stop + 1;
  }
  return lines;
}

mv mori_p_string_lines(mv s) { return lines_of(mori_text(s), mori_text_len(s)); }

/* Digits, points, signs and exponents only, then all of it read as one number, as
   Prims.parse_float reads it with OCaml's float_of_string. */
mv mori_p_string_to_float(mv s) {
  const char *t = mori_text(s);
  size_t len = mori_text_len(s);
  if (len == 0) return MORI_NOTHING;
  for (size_t i = 0; i < len; i++) {
    char c = t[i];
    if (!((c >= '0' && c <= '9') || c == '.' || c == '-' || c == '+' || c == 'e' || c == 'E'))
      return MORI_NOTHING;
  }
  char *end;
  double d = strtod(t, &end);
  if (end != t + len) return MORI_NOTHING;
  return mori_float_new(d);
}

/* How many bytes follow `c`, a byte past ASCII, in a character that it starts, and between what the
   first of them lies. Zero when no character starts so. */
static inline size_t utf8_rest(unsigned char c, unsigned char *lo, unsigned char *hi) {
  *lo = c == 0xE0 ? 0xA0 : c == 0xF0 ? 0x90 : 0x80;
  *hi = c == 0xED ? 0x9F : c == 0xF4 ? 0x8F : 0xBF;
  return c < 0xC2 ? 0 : c < 0xE0 ? 1 : c < 0xF0 ? 2 : c < 0xF5 ? 3 : 0;
}

/* Whether [t] is well-formed UTF-8: no overlong form, no surrogate, nothing past U+10FFFF. */
static bool valid_utf8(const unsigned char *t, size_t len) {
  size_t i = 0;
  /* Skip only an ASCII prefix. Repeating the check at every scalar slows down text
     with few ASCII bytes. The first mixed block goes through the full checks below. */
#if MORI_NEON
  while (len - i >= 16 && vmaxvq_u8(vld1q_u8(t + i)) < 0x80) i += 16;
#elif MORI_SSE2
  while (len - i >= 16 && !_mm_movemask_epi8(_mm_loadu_si128((const __m128i *)(t + i)))) i += 16;
#endif
  while (i < len) {
    unsigned char c = t[i];
    if (c < 0x80) { i++; continue; }
    unsigned char lo, hi;
    size_t n = utf8_rest(c, &lo, &hi);
    if (n == 0 || i + n >= len) return false;
    if (t[i + 1] < lo || t[i + 1] > hi) return false;
    for (size_t k = 2; k <= n; k++)
      if (t[i + k] < 0x80 || t[i + k] > 0xBF) return false;
    i += n + 1;
  }
  return true;
}

bool mori_valid_utf8(const char *t, size_t len) { return valid_utf8((const unsigned char *)t, len); }

/* The String that text from outside the program makes (D0170). U+FFFD stands for each start of a
   character that breaks off, and for each byte that starts none, as Utf8.repaired has it. */
mv mori_text_from(const char *data, size_t len) {
  if (mori_valid_utf8(data, len)) return mori_string_new(data, len);
  const unsigned char *t = (const unsigned char *)data;
  mori_buffer b = {0};
  for (size_t i = 0; i < len;) {
    unsigned char lo = 0, hi = 0;
    size_t n = 1, rest = t[i] < 0x80 ? 0 : utf8_rest(t[i], &lo, &hi);
    bool whole = t[i] < 0x80;
    if (rest > 0) {
      while (n <= rest && i + n < len && t[i + n] >= lo && t[i + n] <= hi) {
        n++;
        lo = 0x80;
        hi = 0xBF;
      }
      whole = n > rest;
    }
    if (whole) mori_buffer_add(&b, data + i, n);
    else mori_buffer_add(&b, "\xEF\xBF\xBD", 3);
    i += n;
  }
  return mori_buffer_string(&b);
}

mv mori_p_string_from_utf8_replacing(mv b) { return mori_text_from(mori_text(b), mori_text_len(b)); }

mv mori_p_string_from_utf8(mv b) {
  if (!valid_utf8((const unsigned char *)mori_text(b), mori_text_len(b))) return MORI_NOTHING;
  return mori_string_new(mori_text(b), mori_text_len(b));
}

mv mori_p_bytes_to_list(mv b) {
  size_t len = mori_text_len(b);
  if (len > UINT32_MAX) mori_crash(NULL, "out of memory");
  mv xs = mori_list_new((uint32_t)len);
  const unsigned char *bytes = (const unsigned char *)mori_text(b);
  for (size_t i = 0; i < len; i++) MORI_FIELDS(xs)[i] = bytes[i];
  MORI_BLOCK(xs)->aux = MORI_SIZED_LIST(MS_U8);
  return xs;
}

/* Short parts and separators are common. Copy their ends with fixed-size
   loads and stores. Where the two copies overlap they write the same bytes. */
static inline void join_copy(char *dst, const char *src, size_t n) {
  if (n >= 8) memcpy(dst, src, n);
  else if (n >= 4) {
    memcpy(dst, src, 4);
    memcpy(dst + n - 4, src + n - 4, 4);
  } else if (n >= 2) {
    memcpy(dst, src, 2);
    memcpy(dst + n - 2, src + n - 2, 2);
  } else if (n) *dst = *src;
}

mv mori_list_join_local(mv xs, mv sep, mori_short_string *local) {
  uint32_t n = mori_length(xs);
  if (!n) return mori_text_alloc(0, local);
  if (n == 1) return mori_shared(MORI_FIELDS(xs)[0]);
  size_t gap = mori_text_len(sep), len;
  if (__builtin_mul_overflow(n - 1, gap, &len)) mori_crash(NULL, "out of memory");
  for (uint32_t i = 0; i < n; i++)
    if (__builtin_add_overflow(len, mori_text_len(MORI_FIELDS(xs)[i]), &len))
      mori_crash(NULL, "out of memory");
  if (len > PTRDIFF_MAX - sizeof(mori_string) - 1) mori_crash(NULL, "out of memory");
  mv s = mori_text_alloc(len, local);
  char *at = MORI_STRING(s)->data;
  for (uint32_t i = 0; i < n; i++) {
    if (i) {
      join_copy(at, mori_text(sep), gap);
      at += gap;
    }
    mv part = MORI_FIELDS(xs)[i];
    join_copy(at, mori_text(part), mori_text_len(part));
    at += mori_text_len(part);
  }
  return s;
}

mv mori_p_list_join(mv xs, mv sep) { return mori_list_join_local(xs, sep, NULL); }

/* {1 Standard output} */

/* Whether something printed may still be in stdout's buffer: atomic. */
static bool unsent;

bool mori_output_unsent(void) { return __atomic_load_n(&unsent, __ATOMIC_RELAXED); }

/* Why the first write that failed did, as an `errno`, or 0: atomic. The program goes on, as it does
   not know, and its end reports it. */
static int failure;

/* Whether the runtime made the program ignore SIGPIPE, which it had not: atomic. */
static bool ignoring_sigpipe;

void mori_ignore_sigpipe(void) {
  if (signal(SIGPIPE, SIG_IGN) == SIG_DFL)
    __atomic_store_n(&ignoring_sigpipe, true, __ATOMIC_RELAXED);
}

/* Call it before anything else can change the `errno` of the write that failed. */
static void note_failure(void) {
  if (errno == EPIPE && __atomic_load_n(&ignoring_sigpipe, __ATOMIC_RELAXED)) {
    signal(SIGPIPE, SIG_DFL);
    raise(SIGPIPE);
  }
  int none = 0;
  __atomic_compare_exchange_n(&failure, &none, errno, false, __ATOMIC_RELAXED, __ATOMIC_RELAXED);
}

void mori_output_flush(void) {
  if (fflush(stdout) != 0) note_failure();
}

void mori_output_send(void) {
  if (__atomic_exchange_n(&unsent, false, __ATOMIC_RELAXED)) mori_output_flush();
}

/* C the program calls may have printed too, and then only the stream knows that it failed. */
int mori_output_finish(int code) {
  mori_output_flush();
  int why = __atomic_load_n(&failure, __ATOMIC_RELAXED);
  if (why == 0 && !ferror(stdout)) return code;
  fprintf(stderr, "error: cannot write to standard output%s%s\n", why ? ": " : "",
          why ? strerror(why) : "");
  fflush(stderr);
  return code ? code : 1;
}

/* `s`, and then a newline if it is a line, at a time: processes on other threads print theirs
   before or after it. Whether it was written, or is in the buffer. */
static bool print_to(FILE *file, mv s, bool line) {
  size_t len = mori_text_len(s);
  flockfile(file);
  bool written = fwrite(mori_text(s), 1, len, file) == len;
  if (line && putc('\n', file) == EOF) written = false;
  funlockfile(file);
  return written;
}

/* The mark is set after the text is in the buffer, so whoever clears it sends the text. */
static void print_out(mv s, bool line) {
  if (!print_to(stdout, s, line)) note_failure();
  if (!mori_output_unsent()) __atomic_store_n(&unsent, true, __ATOMIC_RELAXED);
}

mv mori_p_script_print(mv s) {
  print_out(s, true);
  return MORI_UNIT;
}

mv mori_p_stdio_print(mv stdio, mv s) {
  (void)stdio;
  print_out(s, true);
  return MORI_UNIT;
}

mv mori_p_stdio_write(mv stdio, mv s) {
  (void)stdio;
  print_out(s, false);
  return MORI_UNIT;
}

/* What was printed before goes first, so the two are in order where both go to one place. */
mv mori_p_stdio_print_error(mv stdio, mv s) {
  (void)stdio;
  mori_output_send();
  print_to(stderr, s, true);
  fflush(stderr);
  return MORI_UNIT;
}

_Noreturn mv mori_p_main_failed(mv message) {
  mori_output_flush();
  fprintf(stderr, "error: %s\n", mori_text(message));
  exit(mori_output_finish(1));
}

/* {1 Capabilities}

   A program's `env` holds one of each, and its arguments. The capabilities are static: a
   handle has nothing in it but which one it is. */

static mori_block handles[] = {
    {0, MK_HANDLE, 0, MH_FS, 0, 0},     {0, MK_HANDLE, 0, MH_NET, 0, 0},
    {0, MK_HANDLE, 0, MH_CLOCK, 0, 0},  {0, MK_HANDLE, 0, MH_RANDOM, 0, 0},
    {0, MK_HANDLE, 0, MH_STDIO, 0, 0},  {0, MK_HANDLE, 0, MH_VARS, 0, 0},
};

mv mori_p_script_stdin(void) { return MORI_VALUE(&handles[MH_STDIO]); }

/* `Env`'s fields, in the prelude's order: fs, net, clock, random, stdio, vars, args. */
mv mori_p_script_env(void) {
  mv env = mori_make(MK_RECORD, 0, 7);
  for (int i = 0; i < 6; i++) MORI_FIELDS(env)[i] = MORI_VALUE(&handles[i]);
  int argc = mori_argc();
  char **argv = mori_argv();
  mv args = mori_list_new(argc > 1 ? (uint32_t)(argc - 1) : 0);
  for (int i = 1; i < argc; i++) MORI_FIELDS(args)[i - 1] = mori_text_from(argv[i], strlen(argv[i]));
  MORI_FIELDS(env)[6] = args;
  return env;
}

/* {1 Random values}

   `env.random` draws the system's own random bytes, so nobody can work out a token from the ones
   before it (D0169). `Random.seeded` is SplitMix64, as the interpreter's Splitmix is, and gives the
   same values as it does. */

/* `n` bytes, at most 256, from the system call, and where that is refused, from the device. */
static bool system_entropy(void *out, size_t n) {
  if (getentropy(out, n) == 0) return true;
  int fd = open("/dev/urandom", O_RDONLY);
  bool got = fd >= 0 && read(fd, out, n) == (ssize_t)n;
  if (fd >= 0) close(fd);
  return got;
}

/* The seed of the maps' hashes, which at worst comes from the time. */
void mori_entropy(void *out, size_t n) {
  if (system_entropy(out, n)) return;
  struct timespec now;
  clock_gettime(CLOCK_REALTIME, &now);
  uint64_t z = (uint64_t)now.tv_sec * 1000000000 + (uint64_t)now.tv_nsec;
  z ^= (uint64_t)getpid() << 40;
  for (size_t i = 0; i < n; i++) {
    z = z * 6364136223846793005ULL + 1442695040888963407ULL;
    ((unsigned char *)out)[i] = (unsigned char)(z >> 56);
  }
}

/* 64 random bits. Each thread reads the system's a block at a time, since a read is a system call.
   A program that cannot get them stops, rather than go on with a token that someone could guess. */
static uint64_t secure_bits(const char *site) {
  static _Thread_local uint64_t block[32];
  static _Thread_local size_t left;
  if (left == 0) {
    if (!system_entropy(block, sizeof block)) mori_crash(site, "the system gave no random bytes");
    left = sizeof block / sizeof *block;
  }
  return block[--left];
}

/* A seeded source, which every process that has it shares. So its count is atomic, and its state is
   one word that a draw adds to. */
typedef struct { mori_block h; uint64_t state; } seeded;

mv mori_p_random_seeded(mv seed) {
  seeded *r = mori_alloc(sizeof *r);
  r->h = (mori_block){-1, MK_HANDLE, 0, MH_SEEDED, 0, 0};
  r->state = (uint64_t)mori_int_value(seed);
  return MORI_VALUE(r);
}

/* What numbers a stream's elements, counting from 0. The processes that share a stream share this. */
typedef struct { mori_block h; int64_t next; } counter;

mv mori_p_counter(void) {
  counter *c = mori_alloc(sizeof *c);
  c->h = (mori_block){-1, MK_HANDLE, 0, MH_COUNTER, 0, 0};
  c->next = 0;
  return MORI_VALUE(c);
}

mv mori_p_counter_next(mv v) {
  counter *c = (counter *)(uintptr_t)v;
  return mori_int(__atomic_fetch_add(&c->next, 1, __ATOMIC_RELAXED));
}

static uint64_t random_bits(mv random, const char *site) {
  if (MORI_BLOCK(random)->tag != MH_SEEDED) return secure_bits(site);
  seeded *r = (seeded *)(uintptr_t)random;
  uint64_t z = __atomic_add_fetch(&r->state, 0x9E3779B97F4A7C15ULL, __ATOMIC_RELAXED);
  z = (z ^ (z >> 30)) * 0xBF58476D1CE4E5B9ULL;
  z = (z ^ (z >> 27)) * 0x94D049BB133111EBULL;
  return z ^ (z >> 31);
}

/* As the interpreter's `random_int` draws it: cut to as many bits as the range's size has, and drawn
   again while it is past the end, so that no number is likelier than another. */
mv mori_p_random_int(mv random, mv range, const char *site) {
  int64_t first, last;
  if (!mori_range_ends(range, &first, &last))
    mori_crash(site, "there is no number to draw from an empty range");
  uint64_t most = (uint64_t)last - (uint64_t)first, mask = most, n;
  for (int by = 1; by < 64; by *= 2) mask |= mask >> by;
  do n = random_bits(random, site) & mask;
  while (n > most);
  return mori_int((int64_t)((uint64_t)first + n));
}

/* A Float holds 53 bits. */
mv mori_p_random_float(mv random, const char *site) {
  return mori_float_new((double)(random_bits(random, site) >> 11) * 0x1p-53);
}

static const char url_safe[] =
    "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_";

mv mori_p_random_string(mv random, mv length, mv alphabet, const char *site) {
  (void)alphabet;
  int64_t n = mori_int_value(length);
  if (n < 0) n = 0;
  if ((uint64_t)n > PTRDIFF_MAX - sizeof(mori_string) - 1) mori_crash(site, "out of memory");
  mv s = mori_string_alloc((size_t)n);
  /* A character takes 6 bits, so each draw makes ten. */
  uint64_t bits = 0;
  for (int64_t i = 0; i < n; i++, bits >>= 6) {
    if (i % 10 == 0) bits = random_bits(random, site);
    MORI_STRING(s)->data[i] = url_safe[bits & 63];
  }
  return s;
}

/* {1 Showing values}

   A `Show` dictionary is (show, debug) (D0071); a value inside another shows by `debug`. */

static mv debug_text(mv dict, mv x) {
  mori_dup(x);
  return mori_apply1(MORI_FIELDS(dict)[1], x);
}

/* `dbg(value)` writes `[FILE:LINE] EXPR = VALUE` to standard error and gives the value back. */
mv mori_p_dbg(mv dict, mv value, mv where) {
  mori_output_flush();
  mv text = debug_text(dict, value);
  fprintf(stderr, "%s = %s\n", mori_text(where), mori_text(text));
  fflush(stderr);
  mori_drop(text);
  mori_dup(value);
  return value;
}

/* A tuple's `show`: each element's dictionary, then the tuple, as `(1, "a")`. The tuple of
   none is `()`. */
mv mori_p_tuple_show(uint32_t n, const mv *args) {
  uint32_t count = n - 1;
  mv t = args[count];
  mori_buffer b = {0};
  mori_buffer_add(&b, "(", 1);
  for (uint32_t i = 0; i < count; i++) {
    if (i) mori_buffer_add(&b, ", ", 2);
    mv text = debug_text(args[i], MORI_FIELDS(t)[i]);
    mori_buffer_text(&b, text);
    mori_drop(text);
  }
  mori_buffer_add(&b, ")", 1);
  return mori_buffer_string(&b);
}
