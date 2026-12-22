/* Maps: the prelude's `Map`, kept in insertion order, as the interpreter's Vmap keeps it.

   A map is a block of kind MK_MAP whose `n` is its count of entries. The entries sit in
   insertion order in an array of their own, a key then its value, beside each key's hash,
   and an open-addressed table of slots finds a key's entry: each slot holds an entry's
   position plus one, or 0 when empty. Neither array is a block, so neither is counted.

   Two keys are one key when the interpreter's key order, Compare.key, says they are equal:
   by structure, with `0.0` and `-0.0` one key and a Decimal by its value. The hash agrees
   with that order. Removing an entry closes the gap and rebuilds the table, so the entries
   are always dense.

   A map nothing else holds is changed in place, as a list is; a shared one is copied
   first. */

#include "mori.h"
#include "rt_internal.h"

#include <stdlib.h>
#include <string.h>

typedef struct {
  mori_block h;      /* n: the entries; cap: room for entries before the arrays grow */
  mv *pairs;         /* 2 * cap values: each key, then its value */
  uint64_t *hashes;  /* cap hashes, one for each key */
  uint32_t *slots;   /* nslots positions plus one, 0 for an empty slot */
  uint32_t nslots;   /* a power of two, more than twice the entries */
} mori_map;

#define MAP(v) ((mori_map *)(uintptr_t)(v))

/* {1 Hashing} */

static uint64_t mix(uint64_t z) {
  z = (z ^ (z >> 30)) * 0xBF58476D1CE4E5B9ULL;
  z = (z ^ (z >> 27)) * 0x94D049BB133111EBULL;
  return z ^ (z >> 31);
}

/* 0.0 and -0.0 are one key. */
static uint64_t hash_double(double d) {
  uint64_t bits;
  if (d == 0.0) d = 0.0;
  memcpy(&bits, &d, sizeof bits);
  return mix(bits ^ 0x5A5A5A5A5A5A5A5AULL);
}

static uint64_t hash_bytes(const char *t, size_t n) {
  uint64_t h = 0xCBF29CE484222325ULL;
  for (size_t i = 0; i < n; i++) h = (h ^ (unsigned char)t[i]) * 0x100000001B3ULL;
  return mix(h);
}

uint64_t mori_hash(mv v) {
  if (mori_is_small(v)) return mix((uint64_t)mori_small_value(v));
  if (!mori_is_ptr(v)) return mix(v);
  mori_block *b = MORI_BLOCK(v);
  switch ((enum mori_kind)b->kind) {
  case MK_WIDE:
    return mix((uint64_t)mori_int_value(v));
  case MK_SIZED:
    return mix((uint64_t)((mori_int64 *)(uintptr_t)v)->i);
  case MK_FLOAT:
    return hash_double(mori_float_value(v));
  case MK_STRING:
  case MK_BYTES:
    return hash_bytes(mori_text(v), mori_text_len(v));
  case MK_CON:
  case MK_RECORD:
  case MK_TUPLE:
  case MK_LIST: {
    uint64_t h = mix(((uint64_t)b->kind << 16) | b->tag);
    /* A raw list hashes as one of the same numbers' blocks. */
    if (b->kind == MK_LIST && mori_raw(v)) {
      bool doubles = mori_doubles(v);
      for (uint32_t i = 0; i < b->n; i++) {
        mv x = MORI_FIELDS(v)[i];
        h = mix(h ^ (doubles ? hash_double(mori_bits_double(x)) : mix(x)));
      }
      return h;
    }
    uint32_t some = mori_double_fields(b);
    for (uint32_t i = 0; i < b->n; i++) {
      mv x = MORI_FIELDS(v)[i];
      h = mix(h ^ (mori_holds_double(some, i) ? hash_double(mori_bits_double(x)) : mori_hash(x)));
    }
    return h;
  }
  case MK_RANGE: {
    /* By the numbers it holds, as ranges compare. */
    int64_t first, last;
    if (!mori_range_ends(v, &first, &last)) return mix(7);
    return mix(mix((uint64_t)first) ^ (uint64_t)last);
  }
  case MK_MAP: {
    /* Entries in any order give one hash, as two maps with the same entries are equal. */
    uint64_t h = 0;
    mori_map *m = MAP(v);
    for (uint32_t i = 0; i < b->n; i++) h += mix(m->hashes[i] ^ mori_hash(m->pairs[2 * i + 1]));
    return mix(h);
  }
  case MK_HANDLE:
    return mix(b->tag);
  case MK_DURATION:
  case MK_INSTANT:
  case MK_MONITOR:
    return mix((uint64_t)mori_nanoseconds(v));
  case MK_REF:
    return mix(mori_ref_number(v));
  case MK_TASK:
    return mix((uint64_t)(uintptr_t)v);
  case MK_BIG:
  case MK_DECIMAL:
    return mix(mori_number_hash(v));
  case MK_REGEX:
  case MK_LAYOUT:
  case MK_CLOSURE:
    break;
  }
  mori_wrong("a value that can be a key", v);
}

/* {1 The table} */

static void index_entries(mori_map *m) {
  memset(m->slots, 0, m->nslots * sizeof *m->slots);
  uint32_t mask = m->nslots - 1;
  for (uint32_t i = 0; i < m->h.n; i++) {
    uint32_t s = (uint32_t)m->hashes[i] & mask;
    while (m->slots[s] != 0) s = (s + 1) & mask;
    m->slots[s] = i + 1;
  }
}

/* The entry holding [k], whose hash is [h], or -1. */
static int64_t find(mori_map *m, mv k, uint64_t h) {
  uint32_t mask = m->nslots - 1;
  for (uint32_t s = (uint32_t)h & mask;; s = (s + 1) & mask) {
    uint32_t at = m->slots[s];
    if (at == 0) return -1;
    if (m->hashes[at - 1] == h && mori_compare_keys(m->pairs[2 * (at - 1)], k) == 0) return at - 1;
  }
}

static mv map_alloc(uint32_t cap) {
  mori_map *m = mori_alloc(sizeof(mori_map));
  m->h = (mori_block){1, MK_MAP, 0, 0, 0, cap};
  if (cap < 4) m->h.cap = cap = 4;
  m->pairs = mori_grow(NULL, (size_t)cap * 2 * sizeof(mv));
  m->hashes = mori_grow(NULL, (size_t)cap * sizeof(uint64_t));
  m->nslots = 8;
  while (m->nslots < 2 * cap + 1) m->nslots *= 2;
  m->slots = mori_grow(NULL, m->nslots * sizeof(uint32_t));
  memset(m->slots, 0, m->nslots * sizeof(uint32_t));
  return MORI_VALUE(m);
}

mv mori_map_new(void) { return map_alloc(4); }

/* Room for one more entry. */
static void reserve(mori_map *m) {
  if (m->h.n < m->h.cap) return;
  uint32_t cap = m->h.cap * 2;
  m->pairs = mori_grow(m->pairs, (size_t)cap * 2 * sizeof(mv));
  m->hashes = mori_grow(m->hashes, (size_t)cap * sizeof(uint64_t));
  m->h.cap = cap;
  if (m->nslots < 2 * cap + 1) {
    while (m->nslots < 2 * cap + 1) m->nslots *= 2;
    m->slots = mori_grow(m->slots, m->nslots * sizeof(uint32_t));
    index_entries(m);
  }
}

/* A map of its own with [m]'s entries, each counted once more. Consumes [m]. */
static mv own(mv v) {
  if (mori_unique(v)) return v;
  mori_map *m = MAP(v);
  mv c = map_alloc(m->h.n);
  mori_map *n = MAP(c);
  for (uint32_t i = 0; i < 2 * m->h.n; i++) n->pairs[i] = mori_shared(m->pairs[i]);
  memcpy(n->hashes, m->hashes, m->h.n * sizeof(uint64_t));
  n->h.n = m->h.n;
  index_entries(n);
  mori_drop(v);
  return c;
}

/* Maps [k] to [x] in [v], which nothing else holds: in [k]'s place if it has one, where the
   new key replaces the old as Vmap.set does, or else at the end. Consumes [k] and [x]. */
static void put(mv v, mv k, mv x) {
  mori_map *m = MAP(v);
  uint64_t h = mori_hash(k);
  int64_t at = find(m, k, h);
  if (at >= 0) {
    mori_drop(m->pairs[2 * at]);
    mori_drop(m->pairs[2 * at + 1]);
    m->pairs[2 * at] = k;
    m->pairs[2 * at + 1] = x;
    return;
  }
  reserve(m);
  uint32_t i = m->h.n++;
  m->pairs[2 * i] = k;
  m->pairs[2 * i + 1] = x;
  m->hashes[i] = h;
  uint32_t mask = m->nslots - 1, s = (uint32_t)h & mask;
  while (m->slots[s] != 0) s = (s + 1) & mask;
  m->slots[s] = i + 1;
}

/* Freeing a map drops its keys and values through [drop], which the caller gives. */
void mori_map_release(mori_block *b, void (*drop)(mv)) {
  mori_map *m = (mori_map *)b;
  for (uint32_t i = 0; i < 2 * m->h.n; i++) drop(m->pairs[i]);
  free(m->pairs);
  free(m->hashes);
  free(m->slots);
}

mv *mori_map_pairs(mv v) { return MAP(v)->pairs; }

mv mori_map_clone(mv v) {
  mori_map *m = MAP(v);
  mv c = map_alloc(m->h.n);
  mori_map *n = MAP(c);
  memcpy(n->pairs, m->pairs, 2 * (size_t)m->h.n * sizeof(mv));
  memcpy(n->hashes, m->hashes, m->h.n * sizeof(uint64_t));
  n->h.n = m->h.n;
  index_entries(n);
  return c;
}

uint32_t mori_map_length(mv v) { return MORI_BLOCK(v)->n; }
mv mori_map_key(mv v, uint32_t i) { return MAP(v)->pairs[2 * i]; }
mv mori_map_value(mv v, uint32_t i) { return MAP(v)->pairs[2 * i + 1]; }

/* The value under [k], borrowed, or 0. */
mv mori_map_find(mv v, mv k) {
  int64_t at = find(MAP(v), k, mori_hash(k));
  return at < 0 ? 0 : MAP(v)->pairs[2 * at + 1];
}

/* {1 The prelude's methods} */

/* The keys and values in turn, consumed. */
mv mori_p_map_of(uint32_t n, const mv *kvs) {
  mv m = map_alloc(n / 2);
  for (uint32_t i = 0; i + 1 < n; i += 2) put(m, kvs[i], kvs[i + 1]);
  return m;
}

mv mori_p_map_index(mv m, mv k, const char *site) {
  mv x = mori_map_find(m, k);
  if (x == 0) {
    /* Indexing has no Show dictionary for a user type or a composite key. */
    mv shown;
    if (!mori_is_ptr(k)) shown = mori_p_show(k);
    else switch ((enum mori_kind)MORI_BLOCK(k)->kind) {
    case MK_STRING: shown = mori_p_string_debug(k); break;
    case MK_BYTES: shown = mori_p_bytes_show(k); break;
    case MK_FLOAT: case MK_WIDE: case MK_SIZED: case MK_RANGE: case MK_BIG: case MK_DECIMAL:
      shown = mori_p_show(k);
      break;
    default: mori_crash(site, "key is not in the map");
    }
    mori_crash(site, "key %s is not in the map", mori_text(shown));
  }
  return mori_shared(x);
}

/* `m[k] = x`, consuming all three: in place when nothing else holds `m`. */
mv mori_p_map_set(mv m, mv k, mv x) {
  m = own(m);
  put(m, k, x);
  return m;
}

mv mori_p_map_from_list(mv pairs) {
  uint32_t n = mori_length(pairs);
  mv m = map_alloc(n);
  for (uint32_t i = 0; i < n; i++) {
    mv pair = MORI_FIELDS(pairs)[i];
    put(m, mori_shared(MORI_FIELDS(pair)[0]), mori_shared(MORI_FIELDS(pair)[1]));
  }
  return m;
}

mv mori_p_map_length(mv m) { return mori_small(mori_map_length(m)); }

mv mori_p_map_get(mv m, mv k) {
  mv x = mori_map_find(m, k);
  return x == 0 ? mori_none() : mori_some(mori_shared(x));
}

/* A list of each entry's key, value, or both, in the map's order. */
static mv each(mv v, int which) {
  mori_map *m = MAP(v);
  uint32_t n = m->h.n;
  mv out = mori_list_alloc(n);
  for (uint32_t i = 0; i < n; i++) {
    mv k = m->pairs[2 * i], x = m->pairs[2 * i + 1];
    mori_list_fill(out, i,
                   which == 0   ? mori_shared(k)
                   : which == 1 ? mori_shared(x)
                                : mori_tuple2(mori_shared(k), mori_shared(x)));
  }
  return out;
}

mv mori_p_map_keys(mv m) { return each(m, 0); }
mv mori_p_map_values(mv m) { return each(m, 1); }
mv mori_p_map_entries(mv m) { return each(m, 2); }

/* `m.remove(k)` changes `var` self, so it gives the map without [k] beside its value, if it
   had one (D0029). Consumes `m`. */
mv mori_p_map_remove(mv v, mv k) {
  int64_t at = find(MAP(v), k, mori_hash(k));
  if (at < 0) return mori_tuple2(v, mori_none());
  v = own(v);
  mori_map *m = MAP(v);
  mv removed = m->pairs[2 * at + 1];
  mori_drop(m->pairs[2 * at]);
  uint32_t rest = m->h.n - 1 - (uint32_t)at;
  memmove(&m->pairs[2 * at], &m->pairs[2 * at + 2], (size_t)rest * 2 * sizeof(mv));
  memmove(&m->hashes[at], &m->hashes[at + 1], (size_t)rest * sizeof(uint64_t));
  m->h.n--;
  index_entries(m);
  return mori_tuple2(v, mori_some(removed));
}

/* A map as `show` writes it: `{k: v, ...}`, each by its dictionary's `debug`, or `{}`. */
mv mori_p_map_show(mv kdict, mv vdict, mv v) {
  mori_map *m = MAP(v);
  if (m->h.n == 0) return mori_string_new("{}", 2);
  mori_buffer b = {0};
  mori_buffer_add(&b, "{", 1);
  for (uint32_t i = 0; i < m->h.n; i++) {
    if (i) mori_buffer_add(&b, ", ", 2);
    mv k = mori_apply1(MORI_FIELDS(kdict)[1], mori_shared(m->pairs[2 * i]));
    mv x = mori_apply1(MORI_FIELDS(vdict)[1], mori_shared(m->pairs[2 * i + 1]));
    mori_buffer_text(&b, k);
    mori_buffer_add(&b, ": ", 2);
    mori_buffer_text(&b, x);
    mori_drop(k);
    mori_drop(x);
  }
  mori_buffer_add(&b, "}", 1);
  return mori_buffer_string(&b);
}

/* Each element of `xs` under its key, in the order the keys first appear. */
mv mori_p_list_group_by(mv dict, mv xs, mv key) {
  (void)dict;
  mv m = map_alloc(4);
  for (uint32_t i = 0; i < mori_length(xs); i++) {
    mv x = mori_element(xs, i);
    mv k = mori_apply1(key, mori_shared(x));
    uint64_t h = mori_hash(k);
    int64_t at = find(MAP(m), k, h);
    if (at < 0) {
      put(m, k, mori_list_push(mori_list_new(0), x));
    } else {
      mv *group = &MAP(m)->pairs[2 * at + 1];
      *group = mori_list_push(*group, x);
      /* Keep the latest spelling of an equal key, just as put does (1.0d vs 1.00d). */
      mori_drop(MAP(m)->pairs[2 * at]);
      MAP(m)->pairs[2 * at] = k;
    }
  }
  return m;
}

/* {1 Equality and order} */

/* Same entries, in any order. */
bool mori_map_equal(mv a, mv b) {
  mori_map *x = MAP(a), *y = MAP(b);
  if (x->h.n != y->h.n) return false;
  for (uint32_t i = 0; i < x->h.n; i++) {
    int64_t at = find(y, x->pairs[2 * i], x->hashes[i]);
    if (at < 0 || !mori_equal(x->pairs[2 * i + 1], y->pairs[2 * at + 1])) return false;
  }
  return true;
}

/* Order references to entries without disturbing insertion order. Keys are unique,
   so equal entries never need a stable tie-breaker. */
static int compare_entries(const void *a, const void *b) {
  const mv *x = *(const mv *const *)a, *y = *(const mv *const *)b;
  return mori_compare_keys(x[0], y[0]);
}

static const mv **by_key(const mori_map *m) {
  uint32_t n = m->h.n;
  const mv **entries = mori_grow(NULL, (n ? n : 1) * sizeof *entries);
  for (uint32_t i = 0; i < n; i++) entries[i] = &m->pairs[2 * i];
  qsort(entries, n, sizeof *entries, compare_entries);
  return entries;
}

/* By entries in key order, each a key then its value, a shorter list first, as Compare. */
int mori_map_compare(mv a, mv b, bool keys) {
  mori_map *x = MAP(a), *y = MAP(b);
  const mv **p = by_key(x), **q = by_key(y);
  uint32_t n = x->h.n < y->h.n ? x->h.n : y->h.n;
  int c = 0;
  for (uint32_t i = 0; i < n && c == 0; i++) {
    c = keys ? mori_compare_keys(p[i][0], q[i][0]) : mori_compare(p[i][0], q[i][0]);
    if (c == 0)
      c = keys ? mori_compare_keys(p[i][1], q[i][1]) : mori_compare(p[i][1], q[i][1]);
  }
  free(p);
  free(q);
  if (c != 0) return c;
  return (x->h.n > y->h.n) - (x->h.n < y->h.n);
}
