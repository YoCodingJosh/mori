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
mv mori_p_float_to_fixed(mv f, mv places);
mv mori_p_int_to_float(mv n);
mv mori_p_min(mv dict, mv a, mv b);
mv mori_p_max(mv dict, mv a, mv b);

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
mv mori_p_random_string(mv random, mv length, mv alphabet);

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
mv mori_p_range_map(mv r, mv f);
mv mori_p_range_contains(mv r, mv n);

#endif
