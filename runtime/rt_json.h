/* Shared by the JSON reader and the built-in Json conversions. */
#ifndef MORI_RT_JSON_H
#define MORI_RT_JSON_H

#include "rt_internal.h"

/* The order in stdlib/json.mori. A J_FLOAT can hold its original digits after the Float, for
   the conversions. A program that matches one gets the Float, as from `parse`, and comparing
   and hashing leave the digits out (mori_seen_fields). */
enum json_tag { J_NULL, J_BOOL, J_INT, J_FLOAT, J_STRING, J_ARRAY, J_OBJECT };

/* A number as [text], which it consumes, wrote it. */
mv mori_json_digits(mv text);

/* The digits of a J_FLOAT, borrowed, or 0 when it has only its Float. */
static inline mv mori_json_digits_of(mv v) {
  return MORI_BLOCK(v)->aux == MORI_DIGITS ? MORI_FIELDS(v)[1] : 0;
}

/* A `ToJson` or `FromJson` dictionary holds one method (D0153). Json_record.layout adds a
   second field: a record's layout to `FromJson`'s, or unit to the built-in String's. */
static inline mv mori_json_layout(mv dict) {
  return MORI_BLOCK(dict)->n == 2 ? MORI_FIELDS(dict)[1] : 0;
}

/* `decode` keeps the original digits, `parse` produces public json.Values. */
mv mori_json_read(mv text, bool exact);

/* An owned Ok(record) on a complete match, or 0 to use the general reader. */
mv mori_json_try_record(mv text, mv layout);

/* An HTTP request body from a map of strings to strings. */
mv mori_json_string_map(mv map);

/* Err(json.Error(...)). The first consumes its message, the second borrows its value. */
mv mori_json_error(mv message);
mv mori_json_expected(const char *what, mv value);

#endif
