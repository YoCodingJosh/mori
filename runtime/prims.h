/* Copyright 2026 Josh Kennedy
   SPDX-License-Identifier: Apache-2.0 */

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
mv mori_p_cint_from(mv n, const char *site);
mv mori_p_cuint_from(mv n, const char *site);
mv mori_p_clong_from(mv n, const char *site);
mv mori_p_culong_from(mv n, const char *site);
mv mori_p_csize_from(mv n, const char *site);
mv mori_p_cfloat_from(mv x);
mv mori_p_cfloat_to_float(mv x);
mv mori_p_float_sqrt(mv f);
mv mori_p_float_floor(mv x);
mv mori_p_float_ceil(mv x);
mv mori_p_float_round(mv x);
mv mori_p_float_abs(mv x);
mv mori_p_float_sin(mv x);
mv mori_p_float_cos(mv x);
mv mori_p_float_tan(mv x);
mv mori_p_float_exp(mv x);
mv mori_p_float_ln(mv x);
mv mori_p_float_log2(mv x);
mv mori_p_float_log10(mv x);
mv mori_p_float_atan2(mv y, mv x);
mv mori_p_float_to_int(mv x, const char *site);
int64_t mori_float_to_int(double x, const char *site);
double mori_sin(double x);
double mori_cos(double x);
double mori_tan(double x);
double mori_exp(double x);
double mori_ln(double x);
double mori_log2(double x);
double mori_log10(double x);
double mori_atan2(double y, double x);
mv mori_p_float_to_fixed(mv f, mv places, const char *site);
mv mori_p_int_to_float(mv n);

/* Time (rt_time.c). */
mv mori_p_string_to_duration(mv s);
mv mori_p_clock_now(mv clock);
mv mori_p_clock_sleep(mv clock, mv duration, const char *site);

/* Actors (rt_proc.c). A send takes its message's name and its arguments as a tuple, or ()
   when there are none. */
mv mori_p_spawn(mv behavior, mv header);
mv mori_p_cast(mv target, mv message, mv args);
/* `limit` is a Duration, or () for the usual one. */
mv mori_p_call(mv target, mv message, mv args, mv limit, const char *site);
mv mori_p_try_call(mv target, mv message, mv args, mv limit);
mv mori_p_async(mv target, mv message, mv args, mv limit);
mv mori_p_task_await(mv task, const char *site);
mv mori_p_task_await_all(mv tasks, const char *site);
mv mori_p_ref_show(mv r);
mv mori_p_finish(void);
mv mori_p_link(mv target, mv place, const char *site);
mv mori_p_monitor(mv target, const char *site);
mv mori_p_demonitor(mv m);
mv mori_p_monitor_show(mv m);
mv mori_p_supervisor_start(mv strategy, mv children, const char *site);
mv mori_p_supervisor_add(mv child, mv sup, const char *site);
mv mori_p_supervisor_init(void);
mv mori_p_supervisor_restarts(mv state);
mv mori_p_manual_clock_init(void);
mv mori_p_manual_clock_now(mv clock);
mv mori_p_manual_clock_advance(mv clock, mv step, const char *site);
mv mori_p_manual_clock_clock(mv clock);

/* Text, input and output, and capabilities (rt_text.c). */
mv mori_p_string_show(mv s);
mv mori_p_string_debug(mv s);
mv mori_p_string_concat(uint32_t n, const mv *parts);
mv mori_p_string_length(mv s);
mv mori_p_string_chars(mv s);
mv mori_p_string_to_int(mv s);
mv mori_p_string_to_utf8(mv s);
mv mori_p_bytes_to_list(mv b);
/* A pointer to [b]'s first byte, for C (D0054), is [b] itself, so the bytes last while it
   does; a C call reads its address. */
static inline mv mori_p_bytes_ptr(mv b) { return mori_shared(b); }
static inline mv mori_p_ptr_is_null(mv p) { return MORI_BOOL(mori_c_pointer(p) == NULL); }
mv mori_p_list_join(mv xs, mv sep);
mv mori_p_script_print(mv s);
mv mori_p_script_env(void);
mv mori_p_script_stdin(void);
mv mori_p_stdio_print(mv stdio, mv s);
mv mori_p_stdio_write(mv stdio, mv s);
mv mori_p_stdio_print_error(mv stdio, mv s);
mv mori_p_stdio_read_line(mv stdio);
mv mori_p_counter(void);
mv mori_p_counter_next(mv counter);
_Noreturn mv mori_p_main_failed(mv message);
mv mori_p_random_string(mv random, mv length, mv alphabet, const char *site);
mv mori_p_random_seeded(mv seed);
mv mori_p_random_int(mv random, mv range, const char *site);
mv mori_p_random_float(mv random, const char *site);
mv mori_p_string_trim(mv s);
mv mori_p_string_trim_end(mv s);
mv mori_p_string_trim_start(mv s);
mv mori_p_string_drop(mv s, mv count);
mv mori_p_string_contains(mv s, mv part);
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
mv mori_p_string_from_utf8_replacing(mv b);
mv mori_p_stdio_read_all(mv stdio);
mv mori_p_dbg(mv dict, mv value, mv where);
mv mori_p_tuple_show(uint32_t n, const mv *args);

/* Environment variables and directory handles (rt_io.c). */
mv mori_p_vars_get(mv vars, mv name);
mv mori_p_fs_dir(mv fs, mv path);
mv mori_p_dir_read_only(mv dir);
mv mori_p_dir_read(mv dir, mv name);
mv mori_p_dir_create(mv dir);
mv mori_p_dir_write(mv dir, mv name, mv text);
mv mori_p_dir_append(mv dir, mv name, mv text);
mv mori_p_dir_read_bytes(mv dir, mv name);
mv mori_p_dir_list(mv dir, mv name);

/* Prelude types with sigils (rt_sigils.c). */
mv mori_p_url_literal(mv text);
mv mori_p_version_literal(mv text);
mv mori_p_date_literal(mv text);
mv mori_p_url_parse(mv text);
mv mori_p_version_parse(mv text);
mv mori_p_date_parse(mv text);
mv mori_p_sigil_show(mv value);
mv mori_p_sigil_to_json(mv value);
mv mori_p_url_from_json(mv value);
mv mori_p_version_from_json(mv value);
mv mori_p_date_from_json(mv value);

/* A temporary string that stays within one call frame. */
typedef struct { mori_block h; size_t len; char data[128]; } mori_short_string;
mv mori_list_join_local(mv xs, mv sep, mori_short_string *local);

/* A loop over Bytes.to_list() has the same size limit as a materialized
   list. Its index is in bounds, even when reading the original UTF-8. */
static inline int64_t mori_byte_last(mv bytes) {
  size_t len = MORI_STRING(bytes)->len;
  if (MORI_UNLIKELY(len > UINT32_MAX)) mori_crash(NULL, "out of memory");
  return (int64_t)len - 1;
}

static inline int64_t mori_byte_at(mv bytes, int64_t i) {
  return (unsigned char)MORI_STRING(bytes)->data[i];
}

/* Bytes and sized integers (rt_bytes.c). */
mv mori_p_bytes_build(uint32_t n, const mv *args, const char *site);
mv mori_p_bytes_match(mv bytes, mv layout);
mv mori_p_bytes_length(mv b);
mv mori_p_bytes_take(mv b, mv count);
mv mori_p_bytes_zeroed(mv count, const char *site);
mv mori_p_bytes_to_hex(mv b);
mv mori_bytes_to_hex_local(mv b, mori_short_string *local);
mv mori_p_bytes_from_hex(mv text);
mv mori_p_bytes_show(mv b);
mv mori_p_sized_to_float(mv v);
mv mori_p_int8_from(mv n, const char *site);
mv mori_p_int16_from(mv n, const char *site);
mv mori_p_int32_from(mv n, const char *site);
mv mori_p_int64_from(mv n, const char *site);
mv mori_p_uint8_from(mv n, const char *site);
mv mori_p_uint16_from(mv n, const char *site);
mv mori_p_uint32_from(mv n, const char *site);
mv mori_p_uint64_from(mv n, const char *site);
mv mori_p_wrapping_add(mv a, mv b);
mv mori_p_wrapping_sub(mv a, mv b);
mv mori_p_wrapping_mul(mv a, mv b);
mv mori_p_bit_and(mv a, mv b);
mv mori_p_bit_or(mv a, mv b);
mv mori_p_bit_xor(mv a, mv b);
mv mori_p_bit_not(mv a);
mv mori_p_shl(mv a, mv count, const char *site);
mv mori_p_shr(mv a, mv count, const char *site);

/* Lists and ranges (rt_list.c). */
mv mori_p_list_of(uint32_t n, const mv *items);
mv mori_list_of_doubles(uint32_t n, const double *items);
mv mori_list_room_for(mv c, const char *site);
mv mori_list_filter_end(mv xs, int64_t count, uint8_t aux);
mv mori_list_of_sized(uint8_t which, uint32_t n, const int64_t *items);
mv mori_p_list_get(mv xs, mv i);
mv mori_p_list_show(mv dict, mv xs);
mv mori_p_option_is_some(mv o);
mv mori_p_list_length(mv xs);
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
mv mori_p_list_sorted_by_keys(mv xs, mv keys);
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

/* Regexes and matches (rt_regex.c). */
mv mori_p_regex_show(mv r);
mv mori_p_regex_matches(mv text, mv r);
mv mori_p_regex_find(mv r, mv text);
mv mori_p_regex_find_all(mv r, mv text);
mv mori_p_regex_match_pattern(mv r, mv text, mv optional);
mv mori_p_match_text(mv match);
mv mori_p_match_start(mv match);
mv mori_p_match_capture(mv match, mv name);
mv mori_p_match_optional_capture(mv match, mv name);
mv mori_p_string_scan(mv text, mv r);
mv mori_p_string_replace_matches(mv text, mv r, mv f);

/* Maps (rt_map.c). */
typedef struct {
  mori_block h;      /* n: the entries; cap: room for entries before the arrays grow */
  mv *pairs;         /* 2 * cap values: each key, then its value */
  uint64_t *hashes;  /* cap hashes, omitted while all keys are small Ints */
  void *slots;       /* nslots positions plus one, 0 for an empty slot */
  union {
    struct {
      uint32_t nslots; /* with slots, a power of two at least twice cap */
      uint8_t shift;   /* shift a hash by this much, or 0 to use the key as the slot */
      bool narrow;     /* slots hold uint16_t instead of uint32_t */
      uint16_t step_change; /* change in update_step, only for narrow slots */
    };
    int64_t stride;  /* without slots, zero for ordered keys with varying steps */
  };
  uint32_t used;     /* positions including gaps; h.n counts only live entries */
  uint32_t head;     /* words before pairs[2 * head] no longer belong to the map */
  union {
    int64_t first;   /* with a fixed stride, the key at position zero, even if removed */
    struct {
      int32_t last_update;  /* with slots, position plus one, 0 to start, negative to wait */
      uint32_t update_step; /* distance between updated positions, wrapping at used */
    };
    struct {
      bool descending;
      uint8_t searches;
    } ordered;
  };
} mori_map;

mv mori_p_map_of(uint32_t n, const mv *kvs);
mv mori_p_map_index(mv m, mv k, const char *site);
mv mori_p_map_set(mv m, mv k, mv x);

void mori_map_reserve_loop(mv v, int64_t first, int64_t last);

/* Append an owned pair once the caller has checked capacity and uniqueness. */
static inline uint32_t mori_map_append(mori_map *m, mv k, mv x) {
  uint32_t i = m->used++;
  m->h.n++;
  m->pairs[2 * i] = k;
  m->pairs[2 * i + 1] = x;
  return i;
}

/* i is an existing position or one past the last. Use unsigned arithmetic
   because the next key can overflow. It cannot wrap to another small Int:
   the distance between any two small Ints and the stride both fit in int64_t. */
static inline bool mori_map_key_at(const mori_map *m, uint32_t i, int64_t key) {
  return (uint64_t)key == (uint64_t)m->first + i * (uint64_t)m->stride;
}

/* An immediate key can stay in the unused value word of a gap. This keeps
   the original sort order searchable without keeping a reference alive. */
static inline int64_t mori_map_order_key(const mori_map *m, uint32_t i) {
  const mv *pair = m->pairs + 2 * i;
  return mori_small_value(pair[0] == MORI_MAP_GAP ? pair[1] : pair[0]);
}

static inline bool mori_map_extends(const mori_map *m, int64_t key) {
  if (m->stride) return mori_map_key_at(m, m->used, key);
  int64_t last = mori_map_order_key(m, m->used - 1);
  return m->ordered.descending ? key < last : key > last;
}

/* Only a key extending the sequence can append without a lookup. Indexed
   maps can update a small key in place even when the array is full. */
mv mori_map_put_i(mv v, int64_t key, mv x);
static inline mv mori_map_set_i(mv v, int64_t key, mv x) {
  mori_map *m = (mori_map *)(uintptr_t)v;
  if (mori_fits(key) && mori_unique(v)) {
    if (m->slots) return mori_map_put_i(v, key, x);
    if (m->used < m->h.cap && mori_map_extends(m, key)) {
      mori_map_append(m, mori_small(key), x);
      return v;
    }
  }
  return mori_p_map_set(v, mori_box_int(key), x);
}

mv mori_p_map_from_list(mv dict, mv pairs);
mv mori_p_map_length(mv m);
mv mori_p_map_get(mv m, mv k);

/* A hint can come from another map or predate removal or compaction.
   Validate the live range and the key itself. A zero tag (no hint) becomes
   UINT32_MAX, outside every map. */
static inline mv *mori_map_string_entry(mv v, mv k) {
  mori_map *m = (mori_map *)(uintptr_t)v;
  uint32_t i = (uint32_t)MORI_BLOCK(k)->tag - 1;
  if (i < m->head || i >= m->used) return NULL;
  mv *pair = &m->pairs[2 * i];
  if (pair[0] == k) return pair;
  return pair[0] != MORI_MAP_GAP && mori_strings_equal(pair[0], k) ? pair : NULL;
}

static inline mv mori_map_get_s(mv v, mv k) {
  mv *pair = mori_map_string_entry(v, k);
  return pair ? mori_shared(pair[1]) : mori_p_map_get(v, k);
}

static inline mv mori_map_index_s(mv v, mv k, const char *site) {
  mv *pair = mori_map_string_entry(v, k);
  return pair ? mori_shared(pair[1]) : mori_p_map_index(v, k, site);
}

mv mori_map_put_s(mv v, mv k, mv x);
static inline mv mori_map_set_s(mv v, mv k, mv x) {
  mv *pair = mori_map_string_entry(v, k);
  if (!pair || !mori_unique(v)) return mori_map_put_s(v, k, x);
  mori_drop(pair[0]);
  mori_drop(pair[1]);
  pair[0] = k;
  pair[1] = x;
  return v;
}

mv mori_p_map_keys(mv m);
mv mori_p_map_values(mv m);
mv mori_p_map_entries(mv m);
/* Lower emits prepare and take together. A shared map needs a copy only on a hit.
   Keep the removed value unwrapped until the program actually needs an Option. */
mv mori_map_prepare_shared(mv m, mv k);
static inline mv mori_map_prepare(mv m, mv k) {
  return mori_unique(m) ? m : mori_map_prepare_shared(m, k);
}
mv mori_map_take(mv m, mv k);

static inline mv mori_map_prepare_i(mv m, int64_t key) {
  if (mori_unique(m)) return m;
  mv k = mori_box_int(key);
  mv v = mori_map_prepare_shared(m, k);
  mori_drop(k);
  return v;
}

int64_t mori_map_find_ordered(mori_map *m, int64_t key);

/* A wide key cannot occur in a direct map. For other steps than one,
   check the stored key to reject an inexact quotient as well as a gap. */
static inline int64_t mori_map_find_i(mori_map *m, int64_t key) {
  if (m->stride == 1) {
    uint64_t i = (uint64_t)key - (uint64_t)m->first;
    return i >= m->head && i < m->used && m->pairs[2 * i] != MORI_MAP_GAP ? (int64_t)i : -1;
  }
  if (!mori_fits(key)) return -1;
  if (!m->stride) return mori_map_find_ordered(m, key);
  uint64_t i = (uint64_t)((key - m->first) / m->stride);
  return i >= m->head && i < m->used && m->pairs[2 * i] == mori_small(key) ? (int64_t)i : -1;
}

void mori_map_compact(mori_map *m);

/* Transfer the value out. Leave no references in a gap. Keep an immediate
   key there for ordered searches, including after a change of stride. */
static inline mv mori_map_remove_at(mori_map *m, uint32_t at) {
#ifdef MORI_CHECK_LEAKS
  if (!mori_unique(MORI_VALUE(m))) mori_crash(NULL, "internal error: removing from a shared map");
#endif
  mv removed = m->pairs[2 * at + 1];
  m->h.tag = 0;
  if (m->slots) mori_drop(m->pairs[2 * at]); /* direct keys are immediate */
  if (at == m->head) m->head++;
  else {
    m->pairs[2 * at + 1] = m->slots ? MORI_MAP_GAP : m->pairs[2 * at];
    m->pairs[2 * at] = MORI_MAP_GAP;
  }
  m->h.n--;
  if (!m->h.n && !m->slots) {
    m->head = m->used = 0;
    m->stride = 1;
    m->first = 0;
  } else if (m->used > 2 * m->h.n + 32) mori_map_compact(m);
  return removed;
}

static inline mv mori_map_take_i(mv v, int64_t key) {
  mori_map *m = (mori_map *)(uintptr_t)v;
  if (!m->slots) {
    /* Draining in insertion order needs no division, whatever the stride. */
    if (m->head < m->used && mori_fits(key) && m->pairs[2 * m->head] == mori_small(key))
      return mori_map_remove_at(m, m->head);
    int64_t at = mori_map_find_i(m, key);
    return at < 0 ? MORI_NOTHING : mori_map_remove_at(m, (uint32_t)at);
  }
  mv k = mori_box_int(key);
  mv removed = mori_map_take(v, k);
  mori_drop(k);
  return removed;
}

mv mori_p_map_show(mv kdict, mv vdict, mv m);
mv mori_p_list_group_by(mv dict, mv xs, mv key);

/* std/http and `Net.only` (rt_http.c). */
mv mori_p_net_only(mv net, mv hosts);
mv mori_p_http_reason(mv code);
mv mori_p_http_created(mv dict, mv body);
mv mori_p_http_redirect(mv url);
mv mori_p_http_not_found(void);
mv mori_p_http_text(mv body);
mv mori_p_http_text_status(mv body, mv code, const char *site);
mv mori_p_http_from_result(mv dict, mv result);
mv mori_p_http_bad_request(mv text);
mv mori_p_http_server_start(mv net, mv port, mv handler);
mv mori_p_http_server_listen(mv net, mv port, mv handler);
mv mori_p_http_server_port(mv server);
mv mori_p_http_server_stop(mv server);
mv mori_p_http_request(mv net, mv meth, mv url, mv headers, mv body, mv timeout);

/* JSON and the ToJson, FromJson and JsonKey dictionaries (rt_json.c, rt_json_parse.c). */
mv mori_p_json_parse(mv text);
mv mori_p_json_encode(mv dict, mv value);
mv mori_json_encode_local(mv dict, mv value, mori_short_string *local);
mv mori_p_json_decode(mv dict, mv text);
int64_t mori_line_last(mv s);
int64_t mori_line_stop(mv s, int64_t start);
mv mori_line_at(mv s, int64_t start, int64_t stop, mori_short_string *local);

/* Bounded storage for a decode that cannot escape (Local_storage). */
typedef struct {
  mori_block result;
  mv value;
  mori_block record;
  mv fields[MORI_DOUBLE_FIELDS];
  mori_short_string strings[3];
} mori_json_space;
mv mori_json_decode_local(mv dict, mv text, mori_json_space *space);
mv mori_p_json_from_value(mv dict, mv value);
mv mori_p_json_number(mv text);
mv mori_p_json_invalid(mv message);
mv mori_p_json_error_show(mv e);
mv mori_p_json_object(uint32_t n, const mv *kvs);
mv mori_p_json_record(mv v, mv fields, mv make);
mv mori_p_json_variant(mv name, mv parts);
mv mori_p_json_variant_of(mv v, mv specs);
mv mori_p_bool_to_json(mv b);
mv mori_p_bool_from_json(mv v);
mv mori_p_string_to_json(mv s);
mv mori_p_string_from_json(mv v);
mv mori_p_string_from_json_key(mv s);
mv mori_p_float_to_json(mv f);
mv mori_p_float_from_json(mv v);
mv mori_p_int_to_json(mv n);
mv mori_p_number_to_json(mv v);
mv mori_p_decimal_from_json(mv v);
mv mori_p_bigint_from_json(mv v);
mv mori_p_int_from_json(mv v);
mv mori_p_int8_from_json(mv v);
mv mori_p_int16_from_json(mv v);
mv mori_p_int32_from_json(mv v);
mv mori_p_int64_from_json(mv v);
mv mori_p_uint8_from_json(mv v);
mv mori_p_uint16_from_json(mv v);
mv mori_p_uint32_from_json(mv v);
mv mori_p_uint64_from_json(mv v);
mv mori_p_bigint_from_json_key(mv s);
mv mori_p_int_from_json_key(mv s);
mv mori_p_int8_from_json_key(mv s);
mv mori_p_int16_from_json_key(mv s);
mv mori_p_int32_from_json_key(mv s);
mv mori_p_int64_from_json_key(mv s);
mv mori_p_uint8_from_json_key(mv s);
mv mori_p_uint16_from_json_key(mv s);
mv mori_p_uint32_from_json_key(mv s);
mv mori_p_uint64_from_json_key(mv s);
mv mori_p_option_to_json(mv dict, mv o);
mv mori_p_option_from_json(mv dict, mv v);
mv mori_p_list_to_json(mv dict, mv xs);
mv mori_p_list_from_json(mv dict, mv v);
mv mori_p_tuple_to_json(uint32_t n, const mv *args);
mv mori_p_tuple_from_json(uint32_t n, const mv *args);
mv mori_p_map_to_json(mv kd, mv vd, mv map);
mv mori_p_map_from_json(mv kd, mv vd, mv v);

#endif
