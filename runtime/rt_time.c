/* Copyright 2026 Josh Kennedy
   SPDX-License-Identifier: Apache-2.0 */

/* Time (D0042): Durations, Instants and the clocks that read them, as the interpreter's
   Prims and Sched have them.

   A Duration and an Instant are nanoseconds, each a block of its own kind laid out as a
   wide Int is (mori_int64). An Int that a Duration divides into is unboxed from them as from
   a wide Int, so `elapsed / every` reads both counts directly (Emit's unboxed `/`). An
   Instant counts from when its clock began: the start of the run for the program's own
   clock, which reads the system's monotonic clock. */

#define _GNU_SOURCE
#include "mori.h"
#include "rt_internal.h"

#include <errno.h>
#include <inttypes.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

static mv time_block(uint8_t kind, int64_t ns) {
  mori_int64 *b = mori_alloc(sizeof(mori_int64));
  b->h.rc = 1;
  b->h.kind = kind;
  b->h.aux = 0;
  b->h.tag = 0;
  b->h.n = 0;
  b->h.cap = 0;
  b->i = ns;
  return MORI_VALUE(b);
}

mv mori_duration(int64_t ns) { return time_block(MK_DURATION, ns); }
mv mori_instant(int64_t ns) { return time_block(MK_INSTANT, ns); }
int64_t mori_nanoseconds(mv v) { return ((const mori_int64 *)(uintptr_t)v)->i; }

/* {1 Showing} */

/* In the largest unit that holds it exactly, as Prims.duration_text writes it: 1500ms, 2m. */
mv mori_duration_show(int64_t ns) {
  static const struct { int64_t size; const char *name; } units[] = {
      {INT64_C(3600000000000), "h"}, {INT64_C(60000000000), "m"}, {INT64_C(1000000000), "s"},
      {INT64_C(1000000), "ms"},      {INT64_C(1000), "us"},
  };
  char text[40];
  int len;
  if (ns == 0) return mori_string_new("0s", 2);
  for (size_t i = 0; i < sizeof units / sizeof units[0]; i++)
    if (ns % units[i].size == 0) {
      len = snprintf(text, sizeof text, "%" PRId64 "%s", ns / units[i].size, units[i].name);
      return mori_string_new(text, (size_t)len);
    }
  len = snprintf(text, sizeof text, "%" PRId64 "ns", ns);
  return mori_string_new(text, (size_t)len);
}

/* {1 Reading a Duration} */

/* An amount in a unit as Lbasic.nanoseconds converts a literal's: exactly when it is a whole
   number, else through a Float, rounded half away from zero. False when it does not fit
   (D0179). */
static bool nanoseconds(const char *amount, int64_t size, bool whole, int64_t *ns) {
  if (whole) {
    errno = 0;
    char *end;
    long long n = strtoll(amount, &end, 10);
    if (errno == 0 && *end == '\0') {
      if (n > INT64_MAX / size) return false;
      *ns = (int64_t)n * size;
      return true;
    }
  }
  double r = round(strtod(amount, NULL) * (double)size);
  if (!(r >= -9223372036854775808.0 && r < 9223372036854775808.0)) return false;
  *ns = (int64_t)r;
  return true;
}

static bool digit(char c) { return c >= '0' && c <= '9'; }

/* A duration as a literal writes it, and nothing else: digits, maybe a fraction, then one
   of the units (Prims_caps.read_duration). Underscores between digits are dropped. */
mv mori_p_string_to_duration(mv s) {
  const char *text = mori_text(s);
  size_t len = mori_text_len(s), i = 0;
  char amount[64];
  size_t n = 0;
  bool point = false;
  if (len == 0 || !digit(text[0])) return MORI_NOTHING;
  for (; i < len; i++) {
    char c = text[i];
    if (digit(c) || c == '_') {
      if (c != '_') {
        if (n + 1 >= sizeof amount) return MORI_NOTHING;
        amount[n++] = c;
      }
    } else if (c == '.' && !point && i + 1 < len && digit(text[i + 1])) {
      point = true;
      amount[n++] = '.';
    } else break;
  }
  amount[n] = '\0';
  static const struct { const char *name; int64_t size; } units[] = {
      {"ns", 1},
      {"us", INT64_C(1000)},
      {"ms", INT64_C(1000000)},
      {"s", INT64_C(1000000000)},
      {"m", INT64_C(60000000000)},
      {"h", INT64_C(3600000000000)},
  };
  for (size_t u = 0; u < sizeof units / sizeof units[0]; u++) {
    size_t ulen = strlen(units[u].name);
    if (len - i == ulen && memcmp(text + i, units[u].name, ulen) == 0) {
      int64_t ns;
      bool fits = nanoseconds(amount, units[u].size, !point, &ns);
      return fits ? mori_duration(ns) : MORI_NOTHING;
    }
  }
  return MORI_NOTHING;
}

/* {1 Clocks} */

static struct timespec started;

void mori_clock_start(void) { clock_gettime(CLOCK_MONOTONIC, &started); }

/* The run's clock: nanoseconds since the run began. */
int64_t mori_run_clock(void) {
  struct timespec now;
  clock_gettime(CLOCK_MONOTONIC, &now);
  return (int64_t)(now.tv_sec - started.tv_sec) * 1000000000 + (now.tv_nsec - started.tv_nsec);
}

/* A ManualClock's Clock reads the time the actor moved it to (rt_proc.c). */
static bool manual(mv clock) { return MORI_BLOCK(clock)->tag == MH_MANUAL; }

mv mori_p_clock_now(mv clock) {
  if (manual(clock))
    return mori_instant(__atomic_load_n(&((mori_manual *)(uintptr_t)clock)->now, __ATOMIC_RELAXED));
  return mori_instant(mori_run_clock());
}

/* Only the sleeping process waits; the others run meanwhile. */
mv mori_p_clock_sleep(mv clock, mv duration, const char *site) {
  int64_t ns = mori_nanoseconds(duration);
  if (ns > 0 || manual(clock)) mori_c_no_wait(site);
  if (manual(clock)) mori_manual_sleep(clock, ns, site);
  else mori_sleep(ns);
  return MORI_UNIT;
}
