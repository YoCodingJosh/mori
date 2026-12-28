/* Copyright 2026 Josh Kennedy
   SPDX-License-Identifier: Apache-2.0 */

/* std/json's reader, matching the syntax and error locations of Json_rt's Yojson.
   Except for flat records, parse and decode build a json.Value. Decode can keep
   the number's text so a Decimal, BigInt or UInt64 loses no digits (D0090).
   A failed read returns 0 and leaves an owned Err in the reader. */

#include "rt_json.h"
#include "rt_simd.h"

#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef struct {
  const char *s; /* NUL-terminated, and may also hold NUL inside */
  size_t pos, len, line, bol;
  bool exact;
  int half; /* the first escape for the second half of a surrogate pair, alone (D0170) */
  mv error;
} reader;

/* Yojson quotes the failing token plus up to 32 following bytes. Its end position
   includes one further byte of lookahead, and an EOF spans the preceding byte. */
static mv bad(reader *r, const char *message, size_t token) {
  char location[96];
  size_t start = r->pos - r->bol, left = r->len - r->pos;
  size_t n = left < token + 32 ? left : token + 32;
  if (!left && token) {
    snprintf(location, sizeof location, "Line %zu, bytes %td-%zu:\n", r->line,
             (ptrdiff_t)start - 1, start);
    message = "Unexpected end of input";
  } else if (!left) {
    snprintf(location, sizeof location, "Line %zu, byte %zu:\n", r->line, start);
  } else {
    snprintf(location, sizeof location, "Line %zu, bytes %zu-%zu:\n", r->line,
             start, start + n + (n < left));
  }
  mori_buffer buf = {0};
  mori_buffer_add(&buf, location, strlen(location));
  mori_buffer_add(&buf, message, strlen(message));
  if (left || !token) {
    mori_buffer_add(&buf, " '", 2);
    mori_buffer_add(&buf, r->s + r->pos, n);
    mori_buffer_add(&buf, "'", 1);
  }
  /* The bytes quoted can end inside a character. */
  r->error = mori_json_error(mori_text_from(buf.data, buf.len));
  free(buf.data);
  return 0;
}

static bool take(reader *r, char c) {
  if (r->s[r->pos] != c) return false;
  r->pos++;
  return true;
}

static bool word(reader *r, const char *s) {
  size_t n = strlen(s);
  if (n > r->len - r->pos || memcmp(r->s + r->pos, s, n)) return false;
  r->pos += n;
  return true;
}

static void advance(reader *r) {
  if (r->s[r->pos++] == '\n') {
    r->line++;
    r->bol = r->pos;
  }
}

/* The interpreter also accepts line and block comments, and unquoted field names. */
static bool space(reader *r) {
  while (r->pos < r->len) {
    char c = r->s[r->pos];
    if (c == ' ' || c == '\t' || c == '\r' || c == '\n') advance(r);
    else if (word(r, "//")) {
      while (r->pos < r->len && r->s[r->pos] != '\n') r->pos++;
    } else if (word(r, "/*")) {
      while (!word(r, "*/")) {
        if (r->pos == r->len) {
          bad(r, "Unterminated comment", 0);
          return false;
        }
        advance(r);
      }
    } else break;
  }
  return true;
}

static bool digit(char c) { return '0' <= c && c <= '9'; }

static bool initial(char c) {
  return c == '_' || ('a' <= c && c <= 'z') || ('A' <= c && c <= 'Z');
}

/* Four hex digits after the u, or -1 if this is not a complete escape. */
static int hex4(const char *s, size_t len) {
  if (len < 4) return -1;
  int x = 0;
  for (size_t i = 0; i < 4; i++) {
    char c = s[i];
    x *= 16;
    if (digit(c)) x += c - '0';
    else if ('a' <= c && c <= 'f') x += c - 'a' + 10;
    else if ('A' <= c && c <= 'F') x += c - 'A' + 10;
    else return -1;
  }
  return x;
}

static void utf8(mori_buffer *buf, int code) {
  char bytes[4];
  int n = code < 0x80 ? 1 : code < 0x800 ? 2 : code < 0x10000 ? 3 : 4;
  for (int i = n - 1; i > 0; i--) {
    bytes[i] = (char)(0x80 | (code & 63));
    code >>= 6;
  }
  bytes[0] = (char)((n == 1 ? 0 : n == 2 ? 0xc0 : n == 3 ? 0xe0 : 0xf0) | code);
  mori_buffer_add(buf, bytes, (size_t)n);
}

/* A single-byte escape, or zero for Unicode and invalid escapes. */
static char simple_escape(char c) {
  switch (c) {
  case '"': case '\\': case '/': return c;
  case 'b': return '\b';
  case 'f': return '\f';
  case 'n': return '\n';
  case 'r': return '\r';
  case 't': return '\t';
  default: return 0;
  }
}

/* The backslash has been read. A high surrogate consumes a second escape. */
static bool escape(reader *r, mori_buffer *buf) {
  char c = r->s[r->pos];
  if (c == 'u') {
    int code = hex4(r->s + r->pos + 1, r->len - r->pos - 1);
    if (code < 0) {
      bad(r, "Invalid escape sequence", 1);
      return false;
    }
    r->pos += 5;
    if (code >= 0xd800 && code <= 0xdbff) {
      const char *next = r->s + r->pos;
      size_t left = r->len - r->pos;
      int low = left >= 6 && next[0] == '\\' && next[1] == 'u' ? hex4(next + 2, left - 2) : -1;
      if (low < 0) {
        bad(r, "Missing escape sequence representing low surrogate for code point beyond U+FFFF", 1);
        return false;
      }
      if (low < 0xdc00 || low > 0xdfff) {
        bad(r, "Invalid low surrogate for code point beyond U+FFFF", 6);
        return false;
      }
      r->pos += 6;
      code = 0x10000 + ((code - 0xd800) << 10) + low - 0xdc00;
    } else if (code >= 0xdc00 && code <= 0xdfff && r->half == 0) {
      /* Reported once the rest is read, as the interpreter does: a mistake in the syntax comes
         first. */
      r->half = code;
    }
    utf8(buf, code);
    return true;
  }
  c = simple_escape(c);
  if (!c) {
    bad(r, "Invalid escape sequence", 1);
    return false;
  }
  mori_buffer_add(buf, &c, 1);
  r->pos++;
  return true;
}

static mv read_string(reader *r) {
  mori_buffer buf = {0};
  for (;;) {
    size_t start = r->pos;
    size_t n = mori_json_span(r->s + start, r->len - start);
    r->pos += n;
    /* Most keys and values need no unescaping or temporary buffer. */
    if (take(r, '"')) {
      if (!buf.data) return mori_string_new(r->s + start, n);
      mori_buffer_add(&buf, r->s + start, n);
      return mori_buffer_string(&buf);
    }
    if (!take(r, '\\')) {
      free(buf.data);
      return bad(r, "Unexpected end of input", 1);
    }
    mori_buffer_add(&buf, r->s + start, n);
    if (!escape(r, &buf)) {
      free(buf.data);
      return 0;
    }
  }
}

static mv read_key(reader *r) {
  if (take(r, '"')) return read_string(r);
  if (!initial(r->s[r->pos])) return bad(r, "Expected string or identifier but found", 1);
  size_t start = r->pos++;
  while (initial(r->s[r->pos]) || digit(r->s[r->pos])) r->pos++;
  return mori_string_new(r->s + start, r->pos - start);
}

/* Scan the JSON number grammar first. libc also accepts other forms, such as hex,
   and consumes a trailing point without a digit. */
enum number_kind { INVALID_NUMBER, INTEGER, REAL };

static enum number_kind number_token(reader *r, int64_t *value) {
  size_t start = r->pos;
  bool integer = false;
  if (!word(r, "NaN") && !word(r, "Infinity") && !word(r, "-Infinity")) {
    take(r, '-');
    if (!digit(r->s[r->pos])) {
      r->pos = start;
      return INVALID_NUMBER;
    }
    if (!take(r, '0')) {
      while (digit(r->s[r->pos])) r->pos++;
    }
    integer = true;
    if (r->s[r->pos] == '.' && digit(r->s[r->pos + 1])) {
      integer = false;
      r->pos++;
      while (digit(r->s[r->pos])) r->pos++;
    }
    size_t e = r->pos;
    if (take(r, 'e') || take(r, 'E')) {
      if (!take(r, '-')) take(r, '+');
      if (digit(r->s[r->pos])) {
        integer = false;
        while (digit(r->s[r->pos])) r->pos++;
      } else r->pos = e;
    }
  }
  if (integer) {
    errno = 0;
    *value = strtoll(r->s + start, NULL, 10);
    if (!errno) return INTEGER;
  }
  return REAL;
}

static mv read_number(reader *r) {
  size_t start = r->pos;
  int64_t n;
  switch (number_token(r, &n)) {
  case INVALID_NUMBER: return bad(r, "Invalid token", 1);
  case INTEGER: return mori_con1(J_INT, mori_int(n));
  case REAL: break;
  }
  const char *text = r->s + start;
  if (r->exact) return mori_json_digits(mori_string_new(text, r->pos - start));
  return mori_con1(J_FLOAT, mori_float_new(strtod(text, NULL)));
}

static mv read_value(reader *r);

static mv read_collection(reader *r, bool object) {
  mv items = object ? mori_map_new() : mori_list_new(0);
  char close = object ? '}' : ']';
  if (!space(r)) goto failed;
  if (!take(r, close)) {
    for (;;) {
      mv key = 0;
      if (object) {
        key = read_key(r);
        if (!key) goto failed;
        if (!space(r) || !take(r, ':')) {
          mori_drop(key);
          if (!r->error) bad(r, "Expected ':' but found", 1);
          goto failed;
        }
      }
      mv value = !object || space(r) ? read_value(r) : 0;
      if (!value) {
        if (key) mori_drop(key);
        goto failed;
      }
      items = object ? mori_p_map_set(items, key, value) : mori_list_push(items, value);
      if (!space(r)) goto failed;
      if (take(r, close)) break;
      if (!take(r, ',')) {
        bad(r, object ? "Expected ',' or '}' but found" : "Expected ',' or ']' but found", 1);
        goto failed;
      }
      if (!space(r)) goto failed;
    }
  }
  return mori_con1(object ? J_OBJECT : J_ARRAY, items);
failed:
  mori_drop(items);
  return 0;
}

static mv read_value(reader *r) {
  if (take(r, '{')) return read_collection(r, true);
  if (take(r, '[')) return read_collection(r, false);
  if (take(r, '"')) {
    mv s = read_string(r);
    return s ? mori_con1(J_STRING, s) : 0;
  }
  if (word(r, "null")) return mori_nullary(J_NULL);
  if (word(r, "true")) return mori_con1(J_BOOL, MORI_TRUE);
  if (word(r, "false")) return mori_con1(J_BOOL, MORI_FALSE);
  return read_number(r);
}

mv mori_json_read(mv text, bool exact) {
  reader r = {.s = mori_text(text), .len = mori_text_len(text), .line = 1, .exact = exact};
  if (!space(&r)) return r.error;
  if (r.pos == r.len) return mori_json_error(mori_string_new("Blank input data", 16));
  mv value = read_value(&r);
  if (!value) return r.error;
  if (space(&r) && r.pos == r.len) {
    if (r.half == 0) return mori_ok(value);
    mori_drop(value);
    char why[64];
    int n = snprintf(why, sizeof why, "\\u%04x is half of a character, without its other half",
                     (unsigned)r.half);
    return mori_json_error(mori_string_new(why, (size_t)n));
  }
  mori_drop(value);
  if (!r.error) bad(&r, "Junk after end of JSON value:", 0);
  return r.error;
}

mv mori_p_json_parse(mv text) { return mori_json_read(text, false); }

/* {1 Derived records}

   The common case is an object in declaration order, as produced by encode.
   Accept only a complete match. Anything else, including duplicate or unknown
   keys, goes through the original reader from byte zero. It checks syntax before
   types, keeps the last value of each key, and reports the original locations. */

/* The delimiter check rejects a fraction, exponent or extra digits after 0.
   Leave very large numbers to read_number, which checks the signed limits. */
static mv record_int(reader *r) {
  bool negative = take(r, '-');
  if (!digit(r->s[r->pos])) return 0;
  if (take(r, '0')) return mori_small(0);
  size_t start = r->pos;
  uint64_t n = 0;
  do {
    n = n * 10 + (r->s[r->pos++] - '0');
  } while (digit(r->s[r->pos]));
  if (r->pos - start > 18) return 0;
  return mori_small(negative ? -(int64_t)n : (int64_t)n);
}

/* Unescape short strings without allocating a growable buffer. For long
   strings with escapes or Unicode escapes, let read_string do all the work. */
static mv record_string(reader *r, mori_short_string *local) {
  size_t start = r->pos;
  char scratch[256];
  char *buf = local ? local->data : scratch;
  size_t capacity = local ? sizeof local->data - 1 : sizeof scratch;
  size_t used = 0;
  for (;;) {
    const char *s = r->s + r->pos;
    size_t n = mori_json_span(s, r->len - r->pos);
    r->pos += n;
    if (take(r, '"')) {
      if (!local && !used) return mori_string_new(s, n);
      if (n > capacity - used) break;
      if (n) memcpy(buf + used, s, n);
      if (!local) return mori_string_new(buf, used + n);
      local->h = (mori_block){0, MK_STRING, 0, 0, 0, 0};
      local->len = used + n;
      buf[used + n] = 0;
      return MORI_VALUE(local);
    }
    if (!take(r, '\\') || n >= capacity - used) break;
    char c = simple_escape(r->s[r->pos]);
    if (!c) break;
    r->pos++;
    memcpy(buf + used, s, n);
    used += n;
    buf[used++] = c;
  }
  if (local) return 0;
  r->pos = start;
  return read_string(r);
}

static bool punctuation(reader *r, char c) {
  return take(r, c) || (space(r) && take(r, c));
}

/* Field names in the layout are quoted. An escaped spelling takes the full
   reader, which compares the unescaped names. */
static bool key_matches(const reader *r, mv field) {
  size_t len = mori_text_len(field) - 1;
  return len <= r->len - r->pos && !memcmp(r->s + r->pos, mori_text(field) + 1, len);
}

static inline mv try_record(mv text, mv layout, mori_json_space *local) {
  reader r = {.s = mori_text(text), .len = mori_text_len(text), .line = 1, .exact = true};
  uint32_t n = MORI_BLOCK(layout)->n;
  mv record;
  uint32_t i = 0, strings = 0, seen = 0;
  if (local) {
    if (n > MORI_DOUBLE_FIELDS) return 0;
    local->record = (mori_block){0, MK_RECORD, 0, 0, n, n};
    record = MORI_VALUE(&local->record);
  } else record = mori_make(MK_RECORD, 0, n);
  if (!punctuation(&r, '{')) goto fallback;
  for (; i < n; i++) {
    if (i && !punctuation(&r, ',')) goto fallback;
    if (r.s[r.pos] != '"' && !space(&r)) goto fallback;
    uint32_t at = i;
    if (!key_matches(&r, MORI_FIELDS(layout)[at])) {
      /* Bound the search for reordered keys. Larger objects already have
         a hash index in the general reader. */
      if (n > 32) goto fallback;
      for (at = 0; at < n && !key_matches(&r, MORI_FIELDS(layout)[at]); at++) {}
      if (at == n) goto fallback;
    }
    uint32_t bit = n <= 32 ? 1u << at : 0;
    if (seen & bit) goto fallback;
    mv field = MORI_FIELDS(layout)[at];
    const char *spec = mori_text(field);
    r.pos += mori_text_len(field) - 1;
    if (!punctuation(&r, ':')) goto fallback;
    if ((unsigned char)r.s[r.pos] <= ' ' && !space(&r)) goto fallback;
    mv x;
    switch (spec[0]) {
    case 'i':
      x = record_int(&r);
      if (!x) goto fallback;
      break;
    case 's':
      if (!take(&r, '"')) goto fallback;
      if (local && strings == sizeof local->strings / sizeof *local->strings) goto fallback;
      x = record_string(&r, local ? &local->strings[strings++] : NULL);
      if (!x) goto fallback;
      break;
    case 'b':
      if (word(&r, "true")) x = MORI_TRUE;
      else if (word(&r, "false")) x = MORI_FALSE;
      else goto fallback;
      break;
    case 'd':
    case 'f': {
      if (local && spec[0] == 'f') goto fallback;
      /* Match from_json: -0 goes through Int, -0.0 keeps its sign. */
      const char *start = r.s + r.pos;
      int64_t integer;
      enum number_kind kind = number_token(&r, &integer);
      if (kind == INVALID_NUMBER) goto fallback;
      double value = kind == INTEGER ? (double)integer : strtod(start, NULL);
      if (spec[0] == 'd') {
        MORI_BLOCK(record)->tag |= 1u << at;
        x = mori_double_bits(value);
      } else x = mori_float_new(value);
      break;
    }
    default: goto fallback;
    }
    MORI_FIELDS(record)[at] = x;
    seen |= bit;
  }
  if (!punctuation(&r, '}') || (r.pos != r.len && (!space(&r) || r.pos != r.len))) goto fallback;
  if (r.half != 0) goto fallback;
  if (!local) return mori_ok(record);
  local->result = (mori_block){0, MK_CON, 0, 0, 1, 1};
  local->value = record;
  return MORI_VALUE(&local->result);
fallback:
  if (!local) {
    if (n > 32) MORI_BLOCK(record)->n = i;
    else for (uint32_t j = 0; j < n; j++)
      if (!(seen & (1u << j))) MORI_FIELDS(record)[j] = MORI_UNIT;
    mori_drop(record);
  }
  if (r.error) mori_drop(r.error);
  return 0;
}

mv mori_json_try_record(mv text, mv layout) { return try_record(text, layout, NULL); }

mv mori_json_decode_local(mv dict, mv text, mori_json_space *local) {
  mv layout = mori_json_layout(dict);
  if (layout && layout != MORI_UNIT) {
    mv result = try_record(text, layout, local);
    if (result) return result;
  }
  return mori_p_json_decode(dict, text);
}
