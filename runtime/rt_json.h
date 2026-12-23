/* Shared by the JSON reader and the built-in Json conversions. */
#ifndef MORI_RT_JSON_H
#define MORI_RT_JSON_H

#include "rt_internal.h"

/* The order in stdlib/json.mori. A J_FLOAT in a conversion can hold its original
   digits instead of a Float. That form never escapes as a public json.Value. */
enum json_tag { J_NULL, J_BOOL, J_INT, J_FLOAT, J_STRING, J_ARRAY, J_OBJECT };

/* Json_record.layout adds a third field for a record layout or unit for
   the built-in String conversion. Other dictionaries have just the methods. */
static inline mv mori_json_layout(mv dict) {
  return MORI_BLOCK(dict)->n == 3 ? MORI_FIELDS(dict)[2] : 0;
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
