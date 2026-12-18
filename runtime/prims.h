/* The primitives generated code calls, one for each entry in lib/native/prim_table.ml.
   A primitive borrows its arguments unless the table says it consumes them, and gives
   back a value of its own. One that can crash takes its call's site last. A unit test
   checks that every C function the table names is declared here or in mori.h. */

#ifndef MORI_PRIMS_H
#define MORI_PRIMS_H

#include "mori.h"

/* Numbers and showing them (rt_num.c). */
mv mori_p_show(mv v);
mv mori_p_sized_to_int(mv v, const char *site);
mv mori_p_float_sqrt(mv f);
mv mori_p_float_to_fixed(mv f, mv places, const char *site);
mv mori_p_int_to_float(mv n);

/* Text, input and output, and capabilities (rt_text.c). */
mv mori_p_string_show(mv s);
mv mori_p_string_debug(mv s);
mv mori_p_string_concat(uint32_t n, const mv *parts);
mv mori_p_string_length(mv s);
mv mori_p_string_chars(mv s);
mv mori_p_string_to_int(mv s);
mv mori_p_string_to_utf8(mv s);
mv mori_p_bytes_to_list(mv b);
mv mori_p_list_join(mv xs, mv sep);
mv mori_p_script_print(mv s);
mv mori_p_script_env(void);
mv mori_p_script_stdin(void);
mv mori_p_stdio_print(mv stdio, mv s);
mv mori_p_stdio_lines(mv stdio);
_Noreturn mv mori_p_main_failed(mv message);
mv mori_p_random_string(mv random, mv length, mv alphabet, const char *site);
mv mori_p_string_trim(mv s);
mv mori_p_string_trim_end(mv s);
mv mori_p_string_lower(mv s);
mv mori_p_string_upper(mv s);
mv mori_p_string_capitalized(mv s);
mv mori_p_string_take(mv s, mv count);
mv mori_p_string_drop_last(mv s, mv count);
mv mori_p_string_starts_with(mv s, mv prefix);
mv mori_p_string_ends_with(mv s, mv suffix);
mv mori_p_string_repeat(mv s, mv count, const char *site);
mv mori_p_string_split(mv s, mv sep);
mv mori_p_string_replace(mv s, mv target, mv replacement);
mv mori_p_string_lines(mv s);
mv mori_p_string_to_float(mv s);
mv mori_p_string_from_utf8(mv b);
mv mori_p_stdio_read_all(mv stdio);
mv mori_p_dbg(mv dict, mv value, mv where);
mv mori_p_tuple_show(uint32_t n, const mv *args);

/* Bytes and sized integers (rt_bytes.c). */
mv mori_p_bytes_length(mv b);
mv mori_p_bytes_take(mv b, mv count);
mv mori_p_bytes_to_hex(mv b);
mv mori_p_bytes_from_hex(mv text);
mv mori_p_bytes_show(mv b);
mv mori_p_sized_to_float(mv v);
mv mori_p_sized_wrapping_add(mv a, mv b);

/* Lists and ranges (rt_list.c). */
mv mori_p_list_of(uint32_t n, const mv *items);
mv mori_p_list_get(mv xs, mv i);
mv mori_p_list_show(mv dict, mv xs);
mv mori_p_option_is_some(mv o);
mv mori_p_list_length(mv xs);
mv mori_p_list_append(mv xs, mv x);
mv mori_p_list_map(mv xs, mv f);
mv mori_p_list_count(mv xs, mv f);
mv mori_p_list_fold(mv xs, mv init, mv f);
mv mori_p_list_enumerate(mv xs);
mv mori_p_list_index_of(mv dict, mv xs, mv x);
mv mori_p_list_sum_int(mv xs, const char *site);
mv mori_p_list_sum_float(mv xs);
mv mori_p_range_exclusive(mv a, mv b);
mv mori_p_range_inclusive(mv a, mv b);
mv mori_p_range_map(mv r, mv f, const char *site);
mv mori_p_range_contains(mv r, mv n);
mv mori_p_list_take(mv xs, mv count);
mv mori_p_list_drop(mv xs, mv count);
mv mori_p_list_drop_last(mv xs, mv count);
mv mori_p_list_reversed(mv xs);
mv mori_p_list_last(mv xs);
mv mori_p_list_appended(mv xs, mv x);
mv mori_p_list_filter(mv xs, mv f);
mv mori_p_list_filter_map(mv xs, mv f);
mv mori_p_list_find(mv xs, mv f);
mv mori_p_list_all(mv xs, mv f);
mv mori_p_list_any(mv xs, mv f);
mv mori_p_list_zip(mv xs, mv ys);
mv mori_p_list_contains(mv dict, mv xs, mv x);
mv mori_p_list_max(mv dict, mv xs);
mv mori_p_list_min(mv dict, mv xs);
mv mori_p_list_flatten(mv xss);
mv mori_p_list_remove_at(mv xs, mv i, const char *site);
mv mori_p_list_sorted_by(mv dict, mv xs, mv key);
mv mori_p_range_filter(mv r, mv f);
mv mori_p_range_fold(mv r, mv init, mv f);
mv mori_p_range_to_list(mv r, const char *site);

/* BigInts and Decimals (rt_big.c). */
mv mori_p_int_to_decimal(mv n);
mv mori_p_int_to_big_int(mv n);
mv mori_p_decimal_places(mv d);
mv mori_p_decimal_to_fixed(mv d, mv places, const char *site);
mv mori_p_string_to_decimal(mv s);
mv mori_p_list_sum_decimal(mv xs);

/* Maps (rt_map.c). */
mv mori_p_map_of(uint32_t n, const mv *kvs);
mv mori_p_map_index(mv m, mv k, const char *site);
mv mori_p_map_set(mv m, mv k, mv x);
mv mori_p_map_from_list(mv pairs);
mv mori_p_map_length(mv m);
mv mori_p_map_get(mv m, mv k);
mv mori_p_map_keys(mv m);
mv mori_p_map_values(mv m);
mv mori_p_map_entries(mv m);
mv mori_p_map_remove(mv m, mv k);
mv mori_p_map_show(mv kdict, mv vdict, mv m);
mv mori_p_list_group_by(mv dict, mv xs, mv key);

#endif
