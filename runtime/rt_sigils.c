/* Copyright 2026 Josh Kennedy
   SPDX-License-Identifier: Apache-2.0 */

/* The prelude's sigils (D0024). The parsers follow lib/types/sigils.ml, and the resulting
   records have Prims_sigils' layout, so values built here and by comptime code compare
   alike. A Url or any of the three errors holds a single String. */

#include "rt_json.h"

#include <stdio.h>

static mv one_string(mv s) {
  mv r = mori_make(MK_RECORD, 0, 1);
  MORI_FIELDS(r)[0] = s;
  return r;
}

/* Keep the entire input in errors, including embedded NULs. */
static mv invalid_part(mv text, const char *reason, const char *part, size_t len) {
  mori_buffer b = {0};
  mori_buffer_add(&b, "`", 1);
  mori_buffer_text(&b, text);
  mori_buffer_add(&b, "` ", 2);
  mori_buffer_add(&b, reason, strlen(reason));
  if (part) {
    mori_buffer_add(&b, " `", 2);
    mori_buffer_add(&b, part, len);
    mori_buffer_add(&b, "`", 1);
  }
  return mori_err(one_string(mori_buffer_string(&b)));
}

static mv invalid(mv text, const char *reason) { return invalid_part(text, reason, NULL, 0); }

static bool digit(char c) { return c >= '0' && c <= '9'; }
static bool letter(char c) { return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z'); }

static bool number(const char *s, size_t len, int64_t *out) {
  if (!len) return false;
  int64_t n = 0;
  for (size_t i = 0; i < len; i++) {
    if (!digit(s[i])) return false;
    int d = s[i] - '0';
    if (n > (INT64_MAX - d) / 10) return false;
    n = 10 * n + d;
  }
  *out = n;
  return true;
}

/* {1 Dates} */

mv mori_p_date_parse(mv text) {
  const char *s = mori_text(text);
  int64_t year, month, day;
  if (mori_text_len(text) != 10 || s[4] != '-' || s[7] != '-' ||
      !number(s, 4, &year) || !number(s + 5, 2, &month) || !number(s + 8, 2, &day))
    return invalid(text, "is not a date written `YYYY-MM-DD`");

  char reason[64];
  if (month < 1 || month > 12) {
    snprintf(reason, sizeof reason, "has no month %d", (int)month);
    return invalid(text, reason);
  }
  static const int days[] = {0, 31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31};
  bool leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0);
  if (day < 1 || day > days[month] + (month == 2 && leap)) {
    snprintf(reason, sizeof reason, "has no day %d in month %d", (int)day, (int)month);
    return invalid(text, reason);
  }
  mv date = mori_make(MK_RECORD, 0, 3);
  MORI_FIELDS(date)[0] = mori_small(year);
  MORI_FIELDS(date)[1] = mori_small(month);
  MORI_FIELDS(date)[2] = mori_small(day);
  return mori_ok(date);
}

/* {1 Versions} */

/* Both a pre-release and build metadata are nonempty sequences of identifiers. */
static bool identifiers(const char *start, const char *end) {
  bool empty = true;
  for (const char *p = start; p < end; p++) {
    if (*p == '.') {
      if (empty) return false;
      empty = true;
    } else {
      if (!digit(*p) && !letter(*p) && *p != '-') return false;
      empty = false;
    }
  }
  return !empty;
}

/* Pre(List[Identifier]) sorts before Release. A Number sorts before a Word. As in the
   interpreter, a numeric identifier that cannot fit in an Int is a Word. */
static mv prerelease(const char *start, const char *end) {
  if (start == end) return mori_nullary(1);
  mv ids = mori_list_new(0);
  while (start < end) {
    const char *p = ++start; /* Skip the '-' or '.'. */
    while (p < end && *p != '.') p++;
    int64_t n;
    mv id = number(start, p - start, &n) ? mori_con1(0, mori_int(n))
                                         : mori_con1(1, mori_string_new(start, p - start));
    ids = mori_list_push(ids, id);
    start = p;
  }
  return mori_con1(0, ids);
}

mv mori_p_version_parse(mv text) {
  const char *s = mori_text(text), *end = s + mori_text_len(text);
  const char *build = memchr(s, '+', end - s);
  if (!build) build = end;
  const char *pre = memchr(s, '-', build - s);
  if (!pre) pre = build;
  if ((build < end && !identifiers(build + 1, end)) ||
      (pre < build && !identifiers(pre + 1, build))) goto malformed;

  const char *zero = NULL;
  size_t len = 0;
  int64_t parts[3];
  bool overflow = false;
  for (int i = 0; i < 3; i++) {
    const char *start = s;
    while (s < pre && digit(*s)) s++;
    if (s == start) goto malformed;
    if (!zero && s - start > 1 && *start == '0') {
      zero = start;
      len = s - start;
    }
    if (!number(start, s - start, &parts[i])) overflow = true;
    if (i < 2 && (s == pre || *s++ != '.')) goto malformed;
  }
  if (s != pre) goto malformed;
  if (zero) return invalid_part(text, "has a leading zero in", zero, len);
  if (overflow) return invalid(text, "has a number too large for an `Int`");

  mv version = mori_make(MK_RECORD, 0, 5);
  for (int i = 0; i < 3; i++) MORI_FIELDS(version)[i] = mori_int(parts[i]);
  MORI_FIELDS(version)[3] = prerelease(pre, build);
  /* The full text breaks ties, including versions differing only in build metadata. */
  MORI_FIELDS(version)[4] = mori_shared(text);
  return mori_ok(version);
malformed:
  return invalid(text, "is not a version written `MAJOR.MINOR.PATCH`");
}

/* {1 URLs} */

mv mori_p_url_parse(mv text) {
  const char *s = mori_text(text), *end = s + mori_text_len(text);
  for (const char *p = s; p < end; p++)
    if (*p == ' ' || *p == '\t' || *p == '\n') return invalid(text, "has a space in it");
  if (s == end || !letter(*s)) return invalid(text, "has no scheme");
  while (s < end && (letter(*s) || digit(*s) || *s == '+' || *s == '-' || *s == '.')) s++;
  if (s == end || *s++ != ':') return invalid(text, "has no scheme");
  if (end - s >= 2 && s[0] == '/' && s[1] == '/') {
    /* Only the last colon after a closing bracket can start a port. */
    s += 2;
    const char *p = s, *colon = NULL;
    while (p < end && *p != '/' && *p != '?' && *p != '#') {
      if (*p == ']') colon = NULL;
      if (*p == ':') colon = p;
      p++;
    }
    if (p == s || colon == s) return invalid(text, "has no host");
    int64_t port;
    if (colon && (p - colon > 6 || !number(colon + 1, p - colon - 1, &port) || port > 65535))
      return invalid(text, "has no valid port");
  }
  return mori_ok(one_string(mori_shared(text)));
}

/* {1 Checked literals, Show and Json} */

static mv literal(mv result) {
  if (MORI_BLOCK(result)->tag != 0) mori_wrong("an accepted sigil literal", result);
  mv value = mori_shared(MORI_FIELDS(result)[0]);
  mori_drop(result);
  return value;
}

mv mori_p_date_literal(mv text) { return literal(mori_p_date_parse(text)); }
mv mori_p_version_literal(mv text) { return literal(mori_p_version_parse(text)); }
mv mori_p_url_literal(mv text) { return literal(mori_p_url_parse(text)); }

mv mori_p_sigil_show(mv value) {
  mv *fields = MORI_FIELDS(value);
  switch (MORI_BLOCK(value)->n) {
  case 1: return mori_shared(fields[0]);
  case 5: return mori_shared(fields[4]);
  case 3: {
    char date[40];
    int n = snprintf(date, sizeof date, "%04d-%02d-%02d", (int)mori_int_value(fields[0]),
                     (int)mori_int_value(fields[1]), (int)mori_int_value(fields[2]));
    return mori_string_new(date, (size_t)n);
  }
  default: mori_wrong("a Url, Version or Date", value);
  }
}

mv mori_p_sigil_to_json(mv value) { return mori_con1(J_STRING, mori_p_sigil_show(value)); }

static mv from_json(mv value, mv (*parse)(mv)) {
  if (MORI_BLOCK(value)->tag != J_STRING) return mori_json_expected("a string", value);
  mv result = parse(MORI_FIELDS(value)[0]);
  if (MORI_BLOCK(result)->tag == 0) return result;
  mv message = mori_p_sigil_show(MORI_FIELDS(result)[0]);
  mori_drop(result);
  return mori_json_error(message);
}

mv mori_p_date_from_json(mv value) { return from_json(value, mori_p_date_parse); }
mv mori_p_version_from_json(mv value) { return from_json(value, mori_p_version_parse); }
mv mori_p_url_from_json(mv value) { return from_json(value, mori_p_url_parse); }
