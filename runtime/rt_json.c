/* std/json and the ToJson, FromJson and JsonKey dictionaries (D0071, D0074, D0076, D0153). A
   dictionary holds a closure translating to json.Value or one translating from it, and
   JsonKey's a pair, to and from a member name. Conversions back give a Result whose error records the path to the bad field. */

#include "rt_json.h"
#include "rt_simd.h"

#include <errno.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static mv formatted(const char *fmt, ...) {
  va_list args;
  va_start(args, fmt);
  int n = vsnprintf(NULL, 0, fmt, args);
  va_end(args);
  if (n < 0) mori_crash(NULL, "out of memory");
  mv s = mori_string_alloc((size_t)n);
  va_start(args, fmt);
  vsnprintf(MORI_STRING(s)->data, (size_t)n + 1, fmt, args);
  va_end(args);
  return s;
}

static mv joined(mv a, const char *sep, mv b) {
  mori_buffer buf = {0};
  mori_buffer_text(&buf, a);
  mori_buffer_add(&buf, sep, strlen(sep));
  mori_buffer_text(&buf, b);
  return mori_buffer_string(&buf);
}

static mv error_value(mv path, mv message) {
  mv e = mori_make(MK_CON, 0, 2);
  MORI_FIELDS(e)[0] = path;
  MORI_FIELDS(e)[1] = message;
  return e;
}

static mv error_at(mv path, mv message) { return mori_err(error_value(path, message)); }

mv mori_p_json_invalid(mv message) {
  return error_value(mori_string_new("", 0), mori_shared(message));
}

mv mori_json_error(mv message) { return error_at(mori_string_new("", 0), message); }

mv mori_json_expected(const char *what, mv value) {
  static const char *const kinds[] = {
    "null", "a boolean", "an integer", "a number", "a string", "an array", "an object"
  };
  return mori_json_error(formatted("expected %s, found %s", what, kinds[MORI_BLOCK(value)->tag]));
}

mv mori_p_json_error_show(mv e) {
  mv path = MORI_FIELDS(e)[0], message = MORI_FIELDS(e)[1];
  return mori_text_len(path) ? joined(path, ": ", message) : mori_shared(message);
}

/* Both consume their Result. */
static mv inside(mv name, mv failed) {
  mv error = MORI_FIELDS(failed)[0];
  mv old = MORI_FIELDS(error)[0];
  mv path = mori_text_len(old) ? joined(name, ".", old) : mori_shared(name);
  mv result = error_at(path, mori_shared(MORI_FIELDS(error)[1]));
  mori_drop(failed);
  return result;
}

static mv take_ok(mv result) {
  mv v = mori_shared(MORI_FIELDS(result)[0]);
  mori_drop(result);
  return v;
}

static mv to_json(mv dict, mv value) {
  return mori_apply1(MORI_FIELDS(dict)[0], mori_shared(value));
}

mv mori_p_json_from_value(mv dict, mv value) {
  return mori_apply1(MORI_FIELDS(dict)[0], mori_shared(value));
}

mv mori_p_json_decode(mv dict, mv text) {
  mv layout = mori_json_layout(dict);
  if (layout && layout != MORI_UNIT) {
    mv direct = mori_json_try_record(text, layout);
    if (direct) return direct;
  }
  mv parsed = mori_json_read(text, true);
  if (MORI_BLOCK(parsed)->tag) return parsed;
  return mori_apply1(MORI_FIELDS(dict)[0], take_ok(parsed));
}

/* {1 Compact JSON} */

/* Write into the result block so even a large string needs no final copy. */
typedef struct {
  mori_string *s;
  size_t used, cap;
  bool ascii;
} writer;

static void grow(writer *w, size_t extra) {
  size_t limit = PTRDIFF_MAX - sizeof(mori_string) - 1;
  if (extra > limit - w->used) mori_crash(NULL, "out of memory");
  size_t need = w->used + extra;
  /* Leave some room for escapes on the first large append. Repeated growth
     (many members or dense escapes) doubles the allocation. */
  size_t cap = w->cap ? 2 * w->cap : 64;
  if (cap < need) cap = need + need / 16;
  if (cap > limit) cap = need;
  if (w->s && w->s->h.rc != 0) {
    w->s = (mori_string *)mori_grow_block(&w->s->h, sizeof(mori_string) + cap + 1);
  } else {
    /* A temporary result can outgrow its frame buffer as escapes expand. */
    mori_string *s = MORI_STRING(mori_string_alloc(cap));
    if (w->used) memcpy(s->data, w->s->data, w->used);
    w->s = s;
  }
  w->cap = cap;
}

static inline void reserve(writer *w, size_t extra) {
  if (extra > w->cap - w->used) grow(w, extra);
}

static inline void put(writer *w, char c) {
  reserve(w, 1);
  w->s->data[w->used++] = c;
}

static void append(writer *w, const char *data, size_t len) {
  reserve(w, len);
  memcpy(w->s->data + w->used, data, len);
  w->used += len;
}

static mv finish(writer *w) {
  w->s->len = w->used;
  w->s->data[w->used] = 0;
  if (w->ascii) w->s->h.aux = MORI_ASCII;
  return MORI_VALUE(w->s);
}

/* Each escape adds either one or five bytes. Keep enough room to copy
   the rest of the input verbatim and to write the closing quote. */
static void quote(writer *w, mv s) {
  static const char digits[] = "0123456789abcdef";
  static const char escapes[32] = {
    ['\b'] = 'b', ['\f'] = 'f', ['\n'] = 'n', ['\r'] = 'r', ['\t'] = 't'
  };
  const char *data = mori_text(s);
  size_t len = mori_text_len(s), i = 0;
  reserve(w, len + 2);
  w->s->data[w->used++] = '"';
  while (i < len) {
    size_t n = mori_json_copy(w->s->data + w->used, data + i, len - i, &w->ascii);
    w->used += n;
    i += n;
    if (i == len) break;
    do {
      unsigned char c = (unsigned char)data[i++];
      char code = c < 32 ? escapes[c] : (char)c;
      reserve(w, len - i + (code ? 3 : 7));
      char *out = w->s->data + w->used;
      out[0] = '\\';
      if (code) {
        out[1] = code;
        w->used += 2;
      } else {
        memcpy(out + 1, "u00", 3);
        out[4] = digits[c >> 4];
        out[5] = digits[c & 15];
        w->used += 6;
      }
    } while (i < len && ((unsigned char)data[i] < 32 || data[i] == '"' || data[i] == '\\'));
  }
  w->s->data[w->used++] = '"';
}

static void encode(writer *w, mv value);

/* HTTP posts string maps directly. A json.Value object already wraps its values. */
static void object(writer *w, mv map, bool strings) {
  put(w, '{');
  uint32_t cursor = 0;
  for (uint32_t i = 0; i < mori_map_length(map); i++) {
    const mv *pair = mori_map_next(map, &cursor);
    if (i) put(w, ',');
    quote(w, pair[0]);
    put(w, ':');
    if (strings) quote(w, pair[1]);
    else encode(w, pair[1]);
  }
  put(w, '}');
}

mv mori_json_string_map(mv map) {
  writer w = {.ascii = true};
  object(&w, map, true);
  return finish(&w);
}

static void encode(writer *w, mv value) {
  switch ((enum json_tag)MORI_BLOCK(value)->tag) {
  case J_NULL:
    append(w, "null", 4);
    break;
  case J_BOOL: case J_INT: case J_FLOAT: {
    mv digits = mori_json_digits_of(value);
    mv text = digits ? mori_shared(digits) : mori_p_show(MORI_FIELDS(value)[0]);
    append(w, mori_text(text), mori_text_len(text));
    mori_drop(text);
    break;
  }
  case J_STRING:
    quote(w, MORI_FIELDS(value)[0]);
    break;
  case J_ARRAY: {
    mv items = MORI_FIELDS(value)[0];
    put(w, '[');
    for (uint32_t i = 0; i < mori_length(items); i++) {
      if (i) put(w, ',');
      encode(w, MORI_FIELDS(items)[i]);
    }
    put(w, ']');
    break;
  }
  case J_OBJECT:
    object(w, MORI_FIELDS(value)[0], false);
    break;
  }
}

mv mori_json_encode_local(mv dict, mv value, mori_short_string *local) {
  writer w = {.ascii = true};
  if (local) {
    w.s = MORI_STRING(mori_text_alloc(0, local));
    w.cap = sizeof local->data - 1;
  }
  if (mori_json_layout(dict) == MORI_UNIT) {
    quote(&w, value);
  } else {
    mv json = to_json(dict, value);
    encode(&w, json);
    mori_drop(json);
  }
  return finish(&w);
}

mv mori_p_json_encode(mv dict, mv value) { return mori_json_encode_local(dict, value, NULL); }

/* {1 Built-in conversions} */

mv mori_p_bool_to_json(mv b) { return mori_con1(J_BOOL, b); }

mv mori_p_bool_from_json(mv v) {
  if (MORI_BLOCK(v)->tag != J_BOOL) return mori_json_expected("a boolean", v);
  return mori_ok(MORI_FIELDS(v)[0]);
}

mv mori_p_string_to_json(mv s) { return mori_con1(J_STRING, mori_shared(s)); }

mv mori_p_string_from_json(mv v) {
  if (MORI_BLOCK(v)->tag != J_STRING) return mori_json_expected("a string", v);
  return mori_ok(mori_shared(MORI_FIELDS(v)[0]));
}

mv mori_p_string_from_json_key(mv s) { return mori_ok(mori_shared(s)); }

mv mori_p_int_to_json(mv n) { return mori_con1(J_INT, mori_shared(n)); }
mv mori_p_float_to_json(mv f) { return mori_con1(J_FLOAT, mori_shared(f)); }

mv mori_p_float_from_json(mv v) {
  if (MORI_BLOCK(v)->tag == J_INT) return mori_ok(mori_p_int_to_float(MORI_FIELDS(v)[0]));
  if (MORI_BLOCK(v)->tag != J_FLOAT) return mori_json_expected("a number", v);
  return mori_ok(mori_shared(MORI_FIELDS(v)[0]));
}

mv mori_json_digits(mv text) {
  mv v = mori_make(MK_CON, J_FLOAT, 2);
  MORI_BLOCK(v)->aux = MORI_DIGITS;
  MORI_FIELDS(v)[0] = mori_float_new(strtod(mori_text(text), NULL));
  MORI_FIELDS(v)[1] = text;
  return v;
}

mv mori_p_json_number(mv text) { return mori_json_digits(mori_shared(text)); }

/* A Float has too few digits for an exact number. */
mv mori_p_number_to_json(mv v) { return mori_json_digits(mori_p_show(v)); }

mv mori_p_option_to_json(mv dict, mv o) {
  return MORI_BLOCK(o)->tag ? mori_nullary(J_NULL) : to_json(dict, MORI_FIELDS(o)[0]);
}

mv mori_p_option_from_json(mv dict, mv v) {
  if (MORI_BLOCK(v)->tag == J_NULL) return mori_ok(mori_none());
  mv result = mori_p_json_from_value(dict, v);
  return MORI_BLOCK(result)->tag ? result : mori_ok(mori_some(take_ok(result)));
}

/* A list and a tuple are both arrays. A tuple supplies a dictionary per position
   (none for unit), a list one dictionary shared by its elements. */
static mv array_to_json(bool tuple, uint32_t n, const mv *dicts, mv xs) {
  mv items = mori_list_new(n);
  for (uint32_t i = 0; i < n; i++) {
    /* A tuple has no elements but values; a list may be raw. */
    mv x = tuple ? mori_shared(MORI_FIELDS(xs)[i]) : mori_element(xs, i);
    MORI_FIELDS(items)[i] = to_json(dicts[tuple ? i : 0], x);
    mori_drop(x);
  }
  return mori_con1(J_ARRAY, items);
}

static mv array_from_json(bool tuple, uint32_t arity, const mv *dicts, mv v) {
  if (MORI_BLOCK(v)->tag != J_ARRAY) return mori_json_expected("an array", v);
  mv items = MORI_FIELDS(v)[0];
  uint32_t n = mori_length(items);
  if (tuple && n != arity)
    return mori_json_error(formatted("expected %u elements, found %u", arity, n));
  if (tuple && !n) return mori_ok(MORI_UNIT);
  mv xs = mori_make(tuple ? MK_TUPLE : MK_LIST, 0, n);
  for (uint32_t i = 0; i < n; i++) {
    mv result = mori_p_json_from_value(dicts[tuple ? i : 0], MORI_FIELDS(items)[i]);
    if (MORI_BLOCK(result)->tag) {
      MORI_BLOCK(xs)->n = i; /* Only drop the fields already filled. */
      mori_drop(xs);
      mv index = formatted("[%u]", i);
      mv failed = inside(index, result);
      mori_drop(index);
      return failed;
    }
    if (tuple) MORI_FIELDS(xs)[i] = take_ok(result);
    else mori_list_fill(xs, i, take_ok(result));
  }
  return mori_ok(xs);
}

mv mori_p_tuple_to_json(uint32_t n, const mv *args) {
  return array_to_json(true, n - 1, args, args[n - 1]);
}

mv mori_p_tuple_from_json(uint32_t n, const mv *args) {
  return array_from_json(true, n - 1, args, args[n - 1]);
}

mv mori_p_list_to_json(mv dict, mv xs) {
  return array_to_json(false, mori_length(xs), &dict, xs);
}

mv mori_p_list_from_json(mv dict, mv v) { return array_from_json(false, 0, &dict, v); }

/* The key dictionary translates to and from member names (D0076). */
static mv key_from_member(mv dict, mv name) {
  return mori_apply1(MORI_FIELDS(dict)[1], mori_shared(name));
}

mv mori_p_map_to_json(mv kd, mv vd, mv map) {
  mv fields = mori_map_new();
  uint32_t cursor = 0;
  const mv *pair;
  while ((pair = mori_map_next(map, &cursor))) {
    mv name = to_json(kd, pair[0]);
    fields = mori_p_map_set(fields, name, to_json(vd, pair[1]));
  }
  return mori_con1(J_OBJECT, fields);
}

mv mori_p_map_from_json(mv kd, mv vd, mv v) {
  if (MORI_BLOCK(v)->tag != J_OBJECT) return mori_json_expected("an object", v);
  mv fields = MORI_FIELDS(v)[0], map = mori_map_new(), names = mori_map_new();
  uint32_t cursor = 0;
  const mv *pair;
  while ((pair = mori_map_next(fields, &cursor))) {
    mv name = pair[0];
    mv result = key_from_member(kd, name);
    if (!MORI_BLOCK(result)->tag) {
      mv key = take_ok(result);
      /* A second spelling of the same integer key cannot overwrite the first (D0090). */
      mv first = mori_map_find(names, key);
      if (first) {
        result = mori_json_error(formatted("expected each key once, found the same key as \"%s\"",
                                           mori_text(first)));
      } else {
        names = mori_p_map_set(names, mori_shared(key), mori_shared(name));
        result = mori_p_json_from_value(vd, pair[1]);
        if (!MORI_BLOCK(result)->tag) {
          map = mori_p_map_set(map, key, take_ok(result));
          continue;
        }
      }
      mori_drop(key);
    }
    mori_drop(names);
    mori_drop(map);
    return inside(name, result);
  }
  mori_drop(names);
  return mori_ok(map);
}

/* {1 Exact numbers and integer member names} */

mv mori_p_decimal_from_json(mv v) {
  if (MORI_BLOCK(v)->tag == J_INT) return mori_ok(mori_p_int_to_decimal(MORI_FIELDS(v)[0]));
  if (MORI_BLOCK(v)->tag != J_FLOAT) return mori_json_expected("a number", v);
  mv digits = mori_json_digits_of(v);
  mv text = digits ? mori_shared(digits) : mori_p_show(MORI_FIELDS(v)[0]);
  const char *s = mori_text(text);
  size_t n = strcspn(s, "eE");
  long shift = s[n] ? strtol(s + n + 1, NULL, 10) : 0;
  mv result;
  if (shift < -1000 || shift > 1000) {
    result = mori_json_error(formatted(
        "expected a Decimal, found a number whose exponent is outside -1000 to 1000"));
  } else {
    mv d = mori_number_parse(s, n, MK_DECIMAL, (int)shift);
    result = d ? mori_ok(d) : mori_json_error(formatted("expected a finite number, found %s", s));
  }
  mori_drop(text);
  return result;
}

static bool integer_text(mv text) {
  const char *s = mori_text(text);
  size_t i = s[0] == '-';
  if (i == mori_text_len(text)) return false;
  for (; i < mori_text_len(text); i++) if (s[i] < '0' || s[i] > '9') return false;
  return true;
}

static mv outside(const char *type) {
  return mori_json_error(formatted("expected %s, found a number outside it", type));
}

/* All integer types use the same checks for a member name as for a JSON number.
   A UInt64 can use the top bit, so only narrow it once the sign has been checked. */
enum { AS_INT = -1, AS_BIG = -2 };

static mv integer(int which, const char *type, int64_t n) {
  if (which == AS_INT) return mori_ok(mori_int(n));
  if (!mori_sized_fits((uint8_t)which, n)) return outside(type);
  return mori_ok(mori_sized_new((uint8_t)which, n));
}

static mv integer_digits(int which, const char *type, mv text) {
  const char *s = mori_text(text);
  if (which == AS_BIG) return mori_ok(mori_number_parse(s, mori_text_len(text), MK_BIG, 0));
  errno = 0;
  if (which == MS_U64) {
    uint64_t n = strtoull(s, NULL, 10);
    if (errno || (s[0] == '-' && n != 0)) return outside(type);
    return integer(which, type, (int64_t)n);
  }
  int64_t n = strtoll(s, NULL, 10);
  return errno ? outside(type) : integer(which, type, n);
}

static mv integer_from_json(int which, const char *type, mv v) {
  if (MORI_BLOCK(v)->tag == J_INT) {
    mv x = MORI_FIELDS(v)[0];
    if (which == AS_BIG) return mori_ok(mori_p_int_to_big_int(x));
    int64_t n = mori_int_value(x);
    if (which == MS_U64 && n < 0) return outside(type);
    return integer(which, type, n);
  }
  if (MORI_BLOCK(v)->tag == J_FLOAT) {
    mv digits = mori_json_digits_of(v);
    if (digits && integer_text(digits)) return integer_digits(which, type, digits);
  }
  return mori_json_expected("an integer", v);
}

static mv integer_key(int which, const char *type, mv text) {
  if (!integer_text(text))
    return mori_json_error(formatted("expected an integer as the member's name"));
  return integer_digits(which, type, text);
}

#define INTEGER_JSON(name, type, which)                                               \
  mv mori_p_##name##_from_json(mv v) { return integer_from_json(which, type, v); }    \
  mv mori_p_##name##_from_json_key(mv s) { return integer_key(which, type, s); }

INTEGER_JSON(int, "Int", AS_INT)
INTEGER_JSON(int8, "Int8", MS_I8)
INTEGER_JSON(int16, "Int16", MS_I16)
INTEGER_JSON(int32, "Int32", MS_I32)
INTEGER_JSON(int64, "Int64", AS_INT)
INTEGER_JSON(uint8, "UInt8", MS_U8)
INTEGER_JSON(uint16, "UInt16", MS_U16)
INTEGER_JSON(uint32, "UInt32", MS_U32)
INTEGER_JSON(uint64, "UInt64", MS_U64)
INTEGER_JSON(bigint, "BigInt", AS_BIG)

/* {1 Derives}

   Core.Derive passes a "make" closure after each set of converters. It packs the
   converted fields in declaration order. The native layout is already that order,
   so fill the block directly, even when the arity is unknown to the C compiler. */

mv mori_p_json_object(uint32_t n, const mv *kvs) {
  return mori_con1(J_OBJECT, mori_p_map_of(n, kvs));
}

mv mori_p_json_record(mv v, mv fields, mv make) {
  (void)make;
  if (MORI_BLOCK(v)->tag != J_OBJECT) return mori_json_expected("an object", v);
  mv map = MORI_FIELDS(v)[0];
  /* For each field its name, whether it is declared `Float`, and its converter. */
  uint32_t n = MORI_BLOCK(fields)->n / 3, doubles = 0;
  for (uint32_t i = 0; i < n && i < MORI_DOUBLE_FIELDS; i++)
    if (MORI_FIELDS(fields)[3 * i + 1] == MORI_TRUE) doubles |= 1u << i;
  mv record = mori_make(MK_RECORD, (uint16_t)doubles, n);
  for (uint32_t i = 0; i < n; i++) {
    mv name = MORI_FIELDS(fields)[3 * i], convert = MORI_FIELDS(fields)[3 * i + 2];
    mv field = mori_map_find(map, name);
    mv result = field ? mori_apply1(convert, mori_shared(field))
                      : mori_json_error(mori_string_new("missing", 7));
    if (MORI_BLOCK(result)->tag) {
      MORI_BLOCK(record)->n = i;
      mori_drop(record);
      return inside(name, result);
    }
    mv value = take_ok(result);
    MORI_FIELDS(record)[i] = mori_holds_double(doubles, i)
                                 ? mori_double_bits(mori_unbox_float_owned(value))
                                 : value;
  }
  return mori_ok(record);
}

/* A nullary constructor is a string. Otherwise, the name is the object's sole
   key and its value is the field, or an array for two fields or more (D0074). */
mv mori_p_json_variant(mv name, mv parts) {
  uint32_t n = MORI_BLOCK(parts)->n;
  if (!n) return mori_p_string_to_json(name);
  mv body;
  if (n == 1) body = mori_shared(MORI_FIELDS(parts)[0]);
  else {
    mv items = mori_list_new(n);
    for (uint32_t i = 0; i < n; i++) MORI_FIELDS(items)[i] = mori_shared(MORI_FIELDS(parts)[i]);
    body = mori_con1(J_ARRAY, items);
  }
  return mori_con1(J_OBJECT, mori_p_map_set(mori_map_new(), mori_shared(name), body));
}

static mv read_variant(uint16_t tag, mv converters, mv body) {
  uint32_t n = MORI_BLOCK(converters)->n;
  if (!body) {
    if (n) return mori_json_error(formatted("its fields are missing"));
    return mori_ok(mori_nullary(tag));
  }
  if (!n) return mori_json_error(formatted("takes no fields, so it is written as a string"));
  if (n > 1) {
    if (MORI_BLOCK(body)->tag != J_ARRAY) return mori_json_expected("an array of fields", body);
    body = MORI_FIELDS(body)[0];
    if (mori_length(body) != n)
      return mori_json_error(formatted("expected %u fields, found %u", n, mori_length(body)));
  }
  mv variant = mori_make(MK_CON, tag, n);
  for (uint32_t i = 0; i < n; i++) {
    mv part = n == 1 ? body : MORI_FIELDS(body)[i];
    mv result = mori_apply1(MORI_FIELDS(converters)[i], mori_shared(part));
    if (MORI_BLOCK(result)->tag) {
      MORI_BLOCK(variant)->n = i;
      mori_drop(variant);
      if (n == 1) return result;
      mv index = formatted("%u", i);
      mv failed = inside(index, result);
      mori_drop(index);
      return failed;
    }
    MORI_FIELDS(variant)[i] = take_ok(result);
  }
  return mori_ok(variant);
}

mv mori_p_json_variant_of(mv v, mv specs) {
  mv name, body = 0;
  if (MORI_BLOCK(v)->tag == J_STRING) name = MORI_FIELDS(v)[0];
  else if (MORI_BLOCK(v)->tag == J_OBJECT && mori_map_length(MORI_FIELDS(v)[0]) == 1) {
    uint32_t cursor = 0;
    const mv *pair = mori_map_next(MORI_FIELDS(v)[0], &cursor);
    name = pair[0];
    body = pair[1];
  } else return mori_json_expected("a string or an object with one key", v);

  /* Each spec holds (name, converters, make) at its constructor's tag. */
  for (uint32_t i = 0; i < MORI_BLOCK(specs)->n; i++) {
    mv spec = MORI_FIELDS(specs)[i];
    if (mori_strings_equal(name, MORI_FIELDS(spec)[0])) {
      mv result = read_variant((uint16_t)i, MORI_FIELDS(spec)[1], body);
      return MORI_BLOCK(result)->tag ? inside(name, result) : result;
    }
  }
  mori_buffer message = {0};
  mori_buffer_add(&message, "`", 1);
  mori_buffer_text(&message, name);
  mori_buffer_add(&message, "` is not one of ", 16);
  for (uint32_t i = 0; i < MORI_BLOCK(specs)->n; i++) {
    if (i) mori_buffer_add(&message, ", ", 2);
    mori_buffer_text(&message, MORI_FIELDS(MORI_FIELDS(specs)[i])[0]);
  }
  return mori_json_error(mori_buffer_string(&message));
}
