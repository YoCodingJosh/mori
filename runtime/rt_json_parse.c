/* std/json's reader, matching the syntax and error locations of Json_rt's Yojson.
   Both parse and decode build a json.Value. Only decode can retain a number's text
   for its eventual type, so a Decimal, BigInt or UInt64 loses no digits (D0090).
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
  r->error = mori_json_error(mori_buffer_string(&buf));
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

/* The backslash has been read. A high surrogate consumes a second escape. */
static bool escape(reader *r, mori_buffer *buf) {
  char c = r->s[r->pos];
  switch (c) {
  case '"': case '\\': case '/': break;
  case 'b': c = '\b'; break;
  case 'f': c = '\f'; break;
  case 'n': c = '\n'; break;
  case 'r': c = '\r'; break;
  case 't': c = '\t'; break;
  case 'u': {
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
    }
    utf8(buf, code);
    return true;
  }
  default:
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
    size_t n = mori_json_span(r->s + start, r->len - start, false);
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
static mv read_number(reader *r) {
  size_t start = r->pos;
  bool integer = false;
  if (!word(r, "NaN") && !word(r, "Infinity") && !word(r, "-Infinity")) {
    take(r, '-');
    if (!digit(r->s[r->pos])) {
      r->pos = start;
      return bad(r, "Invalid token", 1);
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
  const char *text = r->s + start;
  if (integer) {
    errno = 0;
    int64_t n = strtoll(text, NULL, 10);
    if (!errno) return mori_con1(J_INT, mori_int(n));
  }
  mv number = r->exact ? mori_string_new(text, r->pos - start) : mori_float_new(strtod(text, NULL));
  return mori_con1(J_FLOAT, number);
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
  if (space(&r) && r.pos == r.len) return mori_ok(value);
  mori_drop(value);
  if (!r.error) bad(&r, "Junk after end of JSON value:", 0);
  return r.error;
}

mv mori_p_json_parse(mv text) { return mori_json_read(text, false); }
