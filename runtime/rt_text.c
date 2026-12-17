/* Strings and bytes, standard input and output, the capabilities a program starts with,
   and random text. A String is UTF-8, and its length counts Unicode scalar values, as
   the interpreter's does. */

#include "mori.h"
#include "rt_internal.h"

#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

/* {1 Strings} */

void mori_buffer_add(mori_buffer *b, const char *data, size_t len) {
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

mv mori_p_string_concat(uint32_t n, const mv *parts) {
  size_t len = 0;
  for (uint32_t i = 0; i < n; i++) len += mori_text_len(parts[i]);
  mv s = mori_string_alloc(len);
  char *at = MORI_STRING(s)->data;
  for (uint32_t i = 0; i < n; i++) {
    memcpy(at, mori_text(parts[i]), mori_text_len(parts[i]));
    at += mori_text_len(parts[i]);
  }
  return s;
}

mv mori_p_string_length(mv s) {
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

static mv ascii_string(unsigned char c) {
  if (ascii[c].len == 0) {
    ascii[c].h = (mori_block){0, MK_STRING, 0, 0, 0, 0};
    ascii[c].data[0] = (char)c;
    ascii[c].len = 1;
  }
  return MORI_VALUE(&ascii[c]);
}

mv mori_p_string_chars(mv s) {
  const char *t = mori_text(s);
  size_t len = mori_text_len(s);
  uint32_t count = 0;
  for (size_t i = 0; i < len; i++) count += scalar_start(t[i]);
  mv xs = mori_list_new(count);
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
  if (len == 0) return mori_none();
  bool negative = false;
  if (t[0] == '-' || t[0] == '+') {
    negative = t[0] == '-';
    i = 1;
  }
  if (i == len) return mori_none();
  uint64_t magnitude = 0;
  for (; i < len; i++) {
    if (t[i] < '0' || t[i] > '9') return mori_none();
    if (magnitude > (UINT64_MAX - 9) / 10) return mori_none();
    magnitude = magnitude * 10 + (uint64_t)(t[i] - '0');
  }
  if (negative ? magnitude > (uint64_t)INT64_MAX + 1 : magnitude > (uint64_t)INT64_MAX)
    return mori_none();
  int64_t n = negative ? (int64_t)(0 - magnitude) : (int64_t)magnitude;
  return mori_some(mori_int(n));
}

mv mori_p_string_to_utf8(mv s) { return mori_bytes_new(mori_text(s), mori_text_len(s)); }

mv mori_p_bytes_to_list(mv b) {
  size_t len = mori_text_len(b);
  mv xs = mori_list_new((uint32_t)len);
  for (size_t i = 0; i < len; i++)
    MORI_FIELDS(xs)[i] = mori_sized_new(MS_U8, (unsigned char)mori_text(b)[i]);
  return xs;
}

mv mori_p_list_join(mv xs, mv sep) {
  uint32_t n = mori_length(xs);
  size_t len = 0, gap = mori_text_len(sep);
  for (uint32_t i = 0; i < n; i++) len += mori_text_len(MORI_FIELDS(xs)[i]) + (i ? gap : 0);
  mv s = mori_string_alloc(len);
  char *at = MORI_STRING(s)->data;
  for (uint32_t i = 0; i < n; i++) {
    if (i) {
      memcpy(at, mori_text(sep), gap);
      at += gap;
    }
    mv part = MORI_FIELDS(xs)[i];
    memcpy(at, mori_text(part), mori_text_len(part));
    at += mori_text_len(part);
  }
  return s;
}

/* {1 Standard input and output} */

static void print_line(mv s) {
  fwrite(mori_text(s), 1, mori_text_len(s), stdout);
  putchar('\n');
}

mv mori_p_script_print(mv s) {
  print_line(s);
  return MORI_UNIT;
}

mv mori_p_stdio_print(mv stdio, mv s) {
  (void)stdio;
  print_line(s);
  return MORI_UNIT;
}

/* Standard input's lines, without their line ends, as Rt.lines: a last line without a
   newline counts, and "\r\n" ends a line as "\n" does. */
mv mori_p_stdio_lines(mv stdio) {
  (void)stdio;
  size_t len = 0, cap = 4096;
  char *text = mori_grow(NULL, cap);
  size_t got;
  while ((got = fread(text + len, 1, cap - len, stdin)) > 0) {
    len += got;
    if (len == cap) text = mori_grow(text, cap *= 2);
  }
  mv lines = mori_list_new(0);
  size_t start = 0;
  while (start < len) {
    size_t stop = start;
    while (stop < len && text[stop] != '\n') stop++;
    size_t end = stop;
    if (end > start && text[end - 1] == '\r') end--;
    lines = mori_list_push(lines, mori_string_new(text + start, end - start));
    start = stop + 1;
  }
  free(text);
  return lines;
}

_Noreturn mv mori_p_main_failed(mv message) {
  fflush(stdout);
  fprintf(stderr, "error: %s\n", mori_text(message));
  exit(1);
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
  for (int i = 1; i < argc; i++) MORI_FIELDS(args)[i - 1] = mori_string_new(argv[i], strlen(argv[i]));
  MORI_FIELDS(env)[6] = args;
  return env;
}

/* {1 Random text}

   SplitMix64, seeded from the system's entropy. Only `Random.string` draws from it. */

static uint64_t random_state;

void mori_random_seed(void) {
  int fd = open("/dev/urandom", O_RDONLY);
  if (fd < 0 || read(fd, &random_state, sizeof random_state) != sizeof random_state)
    random_state = (uint64_t)time(NULL) ^ ((uint64_t)getpid() << 32);
  if (fd >= 0) close(fd);
}

static uint64_t next_random(void) {
  uint64_t z = (random_state += 0x9E3779B97F4A7C15ULL);
  z = (z ^ (z >> 30)) * 0xBF58476D1CE4E5B9ULL;
  z = (z ^ (z >> 27)) * 0x94D049BB133111EBULL;
  return z ^ (z >> 31);
}

static const char url_safe[] =
    "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_";

mv mori_p_random_string(mv random, mv length, mv alphabet) {
  (void)random;
  (void)alphabet;
  int64_t n = mori_int_value(length);
  if (n < 0) n = 0;
  mv s = mori_string_alloc((size_t)n);
  for (int64_t i = 0; i < n; i++) MORI_STRING(s)->data[i] = url_safe[next_random() % 64];
  return s;
}
