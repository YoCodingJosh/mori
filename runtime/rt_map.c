/* Copyright 2026 Josh Kennedy
   SPDX-License-Identifier: Apache-2.0 */

/* Maps: the prelude's `Map`, kept in insertion order, as the interpreter's Vmap keeps it.

   A map is a block of kind MK_MAP whose `n` is its count of entries. The entries sit in
   insertion order in an array of their own, a key then its value. For evenly spaced
   small Int keys, the first key and the stride give the position directly, even with gaps.
   If the spacing changes but the direction holds, entries can still append in order.
   A few binary searches cost less than building an index for a short-lived map.
   Otherwise a table indexes the entries. Nonnegative integers that fit can
   address the slots directly. Other keys use open addressing. Each slot holds a
   position plus one, or 0 when empty. A parallel array caches hashes starting
   with the first key that isn't a small Int.

   Removing the pair at head advances it. The map no longer owns the words before
   head, so even a shallow copy must skip them. Other removals leave a gap. A probe
   can pass through a deleted slot or reuse it for a new pair appended at the end.
   At most 'used' slots are occupied, gaps included. Once deleted entries outnumber
   live ones by more than 32 we pack the entries in order and rebuild the index.
   This leaves room for small maps to churn.

   Two keys are one key when the interpreter's key order, Compare.key, says they are equal:
   by structure, with `0.0` and `-0.0` one key and a Decimal by its value. The hash agrees
   with that order.

   A map nothing else holds is changed in place, as a list is; a shared one is copied
   first. */

#include "mori.h"
#include "rt_internal.h"

#include <math.h>
#include <stdlib.h>
#include <string.h>

#define MAP(v) ((mori_map *)(uintptr_t)(v))

/* A probe or direct lookup may still land in the removed prefix. */
static bool live(const mori_map *m, uint32_t i) {
  return i >= m->head && m->pairs[2 * i] != MORI_MAP_GAP;
}

/* {1 Hashing} */

/* Who chooses a program's keys, as a client's JSON does, must not be able to choose where they go,
   or every one could go to the same place and each lookup pass all the others (D0166). So every
   hash starts from words drawn as the program starts, which nothing it prints depends on. */
static uint64_t text_key[2], word_key[2];

void mori_map_start(void) {
  mori_entropy(text_key, sizeof text_key);
  mori_entropy(word_key, sizeof word_key);
  word_key[1] |= 1;
}

/* Both halves of the product with a secret word, so that every bit of `x` reaches the high bits,
   which say where a key goes. */
static inline uint64_t hash_word(uint64_t x) {
  unsigned __int128 p = (unsigned __int128)(x ^ word_key[0]) * word_key[1];
  return (uint64_t)(p >> 64) ^ (uint64_t)p;
}

uint64_t mori_hash_word(uint64_t x) { return hash_word(x); }

/* 0.0 and -0.0 are one key, and so are all NaNs (D0173). */
static uint64_t hash_double(double d) {
  uint64_t bits;
  if (d == 0.0) d = 0.0;
  if (d != d) d = NAN;
  memcpy(&bits, &d, sizeof bits);
  return hash_word(bits);
}

static inline uint64_t rotate(uint64_t x, int by) { return x << by | x >> (64 - by); }

static inline void sip_round(uint64_t v[4]) {
  v[0] += v[1], v[2] += v[3];
  v[1] = rotate(v[1], 13) ^ v[0], v[3] = rotate(v[3], 16) ^ v[2];
  v[0] = rotate(v[0], 32);
  v[2] += v[1], v[0] += v[3];
  v[1] = rotate(v[1], 17) ^ v[2], v[3] = rotate(v[3], 21) ^ v[0];
  v[2] = rotate(v[2], 32);
}

/* SipHash-1-3, as Rust's and Python's maps use, of the text in words of this machine's order. */
static uint64_t hash_bytes(const char *t, size_t n) {
  uint64_t v[4] = {text_key[0] ^ 0x736F6D6570736575ULL, text_key[1] ^ 0x646F72616E646F6DULL,
                   text_key[0] ^ 0x6C7967656E657261ULL, text_key[1] ^ 0x7465646279746573ULL};
  uint64_t word, last = (uint64_t)n << 56;
  size_t i = 0;
  for (; i + 8 <= n; i += 8) {
    memcpy(&word, t + i, 8);
    v[3] ^= word;
    sip_round(v);
    v[0] ^= word;
  }
  for (size_t j = i; j < n; j++) last |= (uint64_t)(unsigned char)t[j] << (8 * (j - i));
  v[3] ^= last;
  sip_round(v);
  v[0] ^= last;
  v[2] ^= 0xFF;
  for (int r = 0; r < 3; r++) sip_round(v);
  return v[0] ^ v[1] ^ v[2] ^ v[3];
}

static inline uint64_t hash_int(int64_t i) { return hash_word((uint64_t)i); }

static uint64_t key_hash(const mori_map *m, uint32_t i) {
  return m->hashes ? m->hashes[i] : hash_int(mori_small_value(m->pairs[2 * i]));
}

uint64_t mori_hash(mv v) {
  if (mori_is_small(v)) return hash_int(mori_small_value(v));
  if (!mori_is_ptr(v)) return hash_word(v);
  mori_block *b = MORI_BLOCK(v);
  switch ((enum mori_kind)b->kind) {
  case MK_WIDE:
    return hash_int(mori_int_value(v));
  case MK_SIZED:
    return hash_word((uint64_t)((mori_int64 *)(uintptr_t)v)->i);
  case MK_FLOAT:
    return hash_double(mori_float_value(v));
  case MK_STRING:
  case MK_BYTES:
    return hash_bytes(mori_text(v), mori_text_len(v));
  case MK_CON:
  case MK_RECORD:
  case MK_TUPLE:
  case MK_LIST: {
    uint64_t h = hash_word(((uint64_t)b->kind << 16) | b->tag);
    /* A raw list hashes as one of the same numbers' blocks. */
    if (b->kind == MK_LIST && mori_raw(v)) {
      bool doubles = mori_doubles(v);
      for (uint32_t i = 0; i < b->n; i++) {
        mv x = MORI_FIELDS(v)[i];
        h = hash_word(h ^ (doubles ? hash_double(mori_bits_double(x)) : hash_word(x)));
      }
      return h;
    }
    uint32_t some = mori_double_fields(b), n = mori_seen_fields(b);
    for (uint32_t i = 0; i < n; i++) {
      mv x = MORI_FIELDS(v)[i];
      h = hash_word(h ^ (mori_holds_double(some, i) ? hash_double(mori_bits_double(x)) : mori_hash(x)));
    }
    return h;
  }
  case MK_RANGE: {
    /* By the numbers it holds, as ranges compare. */
    int64_t first, last;
    if (!mori_range_ends(v, &first, &last)) return hash_word(7);
    return hash_word(hash_word((uint64_t)first) ^ (uint64_t)last);
  }
  case MK_MAP: {
    /* Entries in any order give one hash, as two maps with the same entries are equal. */
    uint64_t h = 0;
    mori_map *m = MAP(v);
    for (uint32_t i = m->head; i < m->used; i++)
      if (live(m, i)) h += hash_word(key_hash(m, i) ^ mori_hash(m->pairs[2 * i + 1]));
    return hash_word(h);
  }
  case MK_HANDLE:
    return hash_word(b->tag);
  case MK_DURATION:
  case MK_INSTANT:
  case MK_MONITOR:
    return hash_word((uint64_t)mori_nanoseconds(v));
  case MK_REF:
    return hash_word(mori_ref_number(v));
  case MK_TASK:
    return hash_word((uint64_t)(uintptr_t)v);
  case MK_BIG:
  case MK_DECIMAL:
    return hash_word(mori_number_hash(v));
  case MK_REGEX:
  case MK_LAYOUT:
  case MK_CLOSURE:
    break;
  }
  mori_wrong("a value that can be a key", v);
}

/* {1 The table} */

/* Test builds count the slots looked at, and say so as the program ends (build-flood.t). */
#ifdef MORI_COUNT_PROBES
#include <stdio.h>
static uint64_t probes;
#define COUNT_PROBE() __atomic_fetch_add(&probes, 1, __ATOMIC_RELAXED)
__attribute__((destructor)) static void say_probes(void) {
  fprintf(stderr, "probes: %llu\n", (unsigned long long)probes);
}
#else
#define COUNT_PROBE() ((void)0)
#endif

/* Keep immediate integer hashing inline even after a map needs an index. */
static inline uint64_t lookup_hash(mv k) {
  return mori_is_small(k) ? hash_int(mori_small_value(k)) : mori_hash(k);
}

/* The top log2(nslots) bits. nslots is a nonzero power of two. */
static uint32_t home(const mori_map *m, uint64_t hash) {
  return (uint32_t)(hash >> m->shift);
}

static inline uint32_t slot_at(const mori_map *m, uint32_t s) {
  return m->narrow ? ((const uint16_t *)m->slots)[s] : ((const uint32_t *)m->slots)[s];
}

static inline void set_slot(mori_map *m, uint32_t s, uint32_t entry) {
  if (m->narrow) ((uint16_t *)m->slots)[s] = (uint16_t)entry;
  else ((uint32_t *)m->slots)[s] = entry;
}

static size_t index_bytes(const mori_map *m) {
  return (size_t)m->nslots * (m->narrow ? sizeof(uint16_t) : sizeof(uint32_t));
}

static uint32_t empty_slot(const mori_map *m, uint64_t hash) {
  uint32_t mask = m->nslots - 1, s = home(m, hash);
  COUNT_PROBE();
  while (slot_at(m, s) != 0) {
    COUNT_PROBE();
    s = (s + 1) & mask;
  }
  return s;
}

static void hash_entries(mori_map *m) {
  m->shift = 64 - __builtin_ctz(m->nslots);
  memset(m->slots, 0, index_bytes(m));
  for (uint32_t i = m->head; i < m->used; i++)
    if (live(m, i)) set_slot(m, empty_slot(m, key_hash(m, i)), i + 1);
}

/* When every key fits, use the key itself as the slot. Keep the pairs in
   insertion order and spend exactly the same space as a hashed index.
   Only try this on a rebuild: an out-of-range key can force at most one
   switch back to hashing between rebuilds. */
static bool keys_fit_slots(const mori_map *m) {
  if (m->hashes) return false;
  /* Without a hash cache all live keys are small Ints. */
  for (uint32_t i = m->head; i < m->used; i++)
    if (live(m, i) && (uint64_t)mori_small_value(m->pairs[2 * i]) >= m->nslots) return false;
  return true;
}

static void index_entries(mori_map *m) {
  m->last_update = 0;
  m->update_step = 0;
  m->step_change = 0;
  if (keys_fit_slots(m)) {
    m->shift = 0;
    memset(m->slots, 0, index_bytes(m));
    for (uint32_t i = m->head; i < m->used; i++)
      if (live(m, i)) set_slot(m, (uint32_t)mori_small_value(m->pairs[2 * i]), i + 1);
  } else hash_entries(m);
}

static inline bool fits_slot(const mori_map *m, mv k) {
  return mori_is_small(k) && (uint64_t)mori_small_value(k) < m->nslots;
}

/* Check the pending key too, including when growth just rebuilt the index. */
static inline void prepare_slot(mori_map *m, mv k) {
  if (!m->shift && !fits_slot(m, k)) hash_entries(m);
}

/* The entry holding k, or -1. On a miss, tell put where to insert. The first
   gap is reusable only after ruling out an equal key further along the probe. */
static int64_t probe(const mori_map *m, mv k, uint64_t h, uint32_t *vacant) {
  if (!m->shift) {
    if (!fits_slot(m, k)) return -1;
    uint32_t pos = (uint32_t)mori_small_value(k);
    if (vacant) *vacant = pos;
    COUNT_PROBE();
    uint32_t entry = slot_at(m, pos);
    if (entry && live(m, entry - 1)) return entry - 1;
    return -1;
  }
  uint32_t mask = m->nslots - 1, gap = UINT32_MAX;
  for (uint32_t s = home(m, h);; s = (s + 1) & mask) {
    COUNT_PROBE();
    uint32_t entry = slot_at(m, s);
    if (!entry) {
      if (vacant) *vacant = gap == UINT32_MAX ? s : gap;
      return -1;
    }
    uint32_t i = entry - 1;
    if (!live(m, i)) {
      if (gap == UINT32_MAX) gap = s;
    } else if (m->pairs[2 * i] == k ||
               (m->hashes && m->hashes[i] == h && mori_compare(m->pairs[2 * i], k) == 0)) return i;
  }
}

/* Only a process-local string has a writable tag. The hint needs no extra
   storage and the table still indexes every key by the full keyed hash. */
static inline void remember(mv k, uint32_t i) {
  if (i < UINT16_MAX && mori_is_ptr(k) && MORI_BLOCK(k)->kind == MK_STRING &&
      MORI_RC(MORI_BLOCK(k)) > 0)
    MORI_BLOCK(k)->tag = (uint16_t)(i + 1);
}

static inline __attribute__((always_inline)) int64_t find(mori_map *m, mv k) {
  if (m->slots) return probe(m, k, lookup_hash(k), NULL);
  return mori_is_small(k) ? mori_map_find_i(m, mori_small_value(k)) : -1;
}

static void resize_index(mori_map *m, bool cache) {
  uint32_t cap = m->h.cap;
  if (cache) m->hashes = mori_grow(m->hashes, (size_t)cap * sizeof *m->hashes);
  /* Budget two to four 32-bit words per pair, leaving room for the next
     doubling when growth catches up to the old allocation. If every
     position plus one fits in 16 bits, get twice the slots for those bytes. */
  uint32_t words = 8;
  while (words < 2 * cap) words *= 2;
  if (m->slots && (m->nslots >> m->narrow) <= cap && words == 2 * cap) words *= 2;
  /* Choose the width for the largest capacity this allocation can serve.
     Growing just the pairs can then never force a second index rebuild. */
  bool narrow = words / 2 <= UINT16_MAX;
  uint32_t slots = words << narrow;
  if (!m->slots || slots != m->nslots || narrow != m->narrow) {
    m->narrow = narrow;
    m->nslots = slots;
    m->slots = mori_grow(m->slots, index_bytes(m));
  }
}

/* Switch once, without changing entry positions or ownership. All live
   keys up to this point are small Ints. */
static void make_index(mori_map *m) {
  resize_index(m, false);
  index_entries(m);
}

/* A small Int compares by its word and its hash is cheap to recompute
   on growth. Start caching only at the first other key, including wide Ints. */
static void cache_hashes(mori_map *m) {
  m->hashes = mori_grow(NULL, (size_t)m->h.cap * sizeof *m->hashes);
  for (uint32_t i = m->head; i < m->used; i++)
    if (live(m, i)) m->hashes[i] = hash_int(mori_small_value(m->pairs[2 * i]));
}

/* The sign of the old step still tells us which end has the smallest key. */
static void use_order(mori_map *m) {
  m->ordered.descending = m->stride < 0;
  m->ordered.searches = 0;
  m->stride = 0;
}

/* Finish the index before publishing a constant. Multiple actors can then
   search it without changing the search count or building an index twice. */
void mori_map_freeze(mori_map *m) {
  if (!m->slots && !m->stride) make_index(m);
}

/* Bound the number of binary searches over the lifetime of an ordered map.
   A process owns its map even when several local values share it. Filling
   this cache changes neither the pairs nor their positions. */
int64_t mori_map_find_ordered(mori_map *m, int64_t key) {
  if (m->ordered.searches++ == 16) {
    make_index(m);
    return probe(m, mori_small(key), hash_int(key), NULL);
  }
  uint32_t lo = m->head, hi = m->used;
  while (lo < hi) {
    uint32_t mid = lo + (hi - lo) / 2;
    int64_t k = mori_map_order_key(m, mid);
    if (k == key) return live(m, mid) ? (int64_t)mid : -1;
    if (m->ordered.descending ? k > key : k < key) lo = mid + 1;
    else hi = mid;
  }
  return -1;
}

static void resize(mori_map *m, uint32_t cap) {
  if (cap < 4) cap = 4;
  if (cap > UINT32_MAX / 4) mori_crash(NULL, "map is too large");
  m->h.cap = cap;
  m->pairs = mori_grow(m->pairs, (size_t)cap * 2 * sizeof *m->pairs);
  if (m->slots) resize_index(m, m->hashes != NULL);
}

/* Remember a bounded upper estimate on a fresh map. A range can span all
   of Int, so subtract as unsigned and bound the distance before adding one. */
void mori_map_reserve_loop(mv v, int64_t first, int64_t last) {
  mori_map *m = MAP(v);
  uint64_t span = (uint64_t)last - (uint64_t)first;
  if (span >= 64 && span < UINT16_MAX && span >= m->h.cap &&
      !m->used && !m->slots && mori_unique(v))
    m->h.tag = (uint16_t)(span + 1);
}

/* Trust the hint only after at least an eighth of the predicted entries
   have arrived without a duplicate. An update or removal cancels it. */
static void grow(mori_map *m) {
  uint32_t cap = 2 * m->h.cap;
  if (m->h.tag && m->h.cap >= (m->h.tag + 7u) / 8) {
    if (m->h.tag > cap) cap = m->h.tag;
    m->h.tag = 0;
  }
  resize(m, cap);
}

static mv map_alloc(uint32_t cap) {
  mori_map *m = mori_alloc(sizeof *m);
  *m = (mori_map){.h = {1, MK_MAP, 0, 0, 0, 0}, .stride = 1};
  resize(m, cap);
  return MORI_VALUE(m);
}

mv mori_map_new(void) { return map_alloc(4); }

/* Moving the pairs transfers their references. Shrink a mostly empty table so
   subsequent rebuilds cost O(used) even as a large map drains. */
void mori_map_compact(mori_map *m) {
  uint32_t next = 0;
  if (m->used - m->head == m->h.n) {
    /* Only a prefix was removed. The survivors form a single run. */
    next = m->h.n;
    memmove(m->pairs, m->pairs + 2 * m->head, 2 * (size_t)next * sizeof(mv));
    if (m->hashes) memmove(m->hashes, m->hashes + m->head, (size_t)next * sizeof(uint64_t));
  } else {
    for (uint32_t i = m->head; i < m->used; i++) {
      if (!live(m, i)) continue;
      m->pairs[2 * next] = m->pairs[2 * i];
      m->pairs[2 * next + 1] = m->pairs[2 * i + 1];
      if (m->hashes) m->hashes[next] = m->hashes[i];
      next++;
    }
  }
  m->head = 0;
  m->used = next;
  if (next < m->h.cap / 4) resize(m, 2 * next);
  if (m->slots) index_entries(m);
  else if (next != 0 && m->stride) {
    /* Steps all have the same sign. The span still matches the old stride
       exactly when packing removed no gap between survivors. */
    m->first = mori_small_value(m->pairs[0]);
    if (!mori_map_key_at(m, next - 1, mori_small_value(m->pairs[2 * (next - 1)]))) use_order(m);
  }
}

/* A map of its own with v's entries, each counted once more. Consumes v. */
static mv copy_shared(mv v) {
  mv c = mori_map_clone(v);
  mori_map *m = MAP(c);
  for (uint32_t i = 0; i < 2 * m->used; i++) mori_dup(m->pairs[i]);
  mori_drop(v);
  return c;
}

static inline uint32_t append_indexed(mori_map *m, mv k, mv x, uint64_t h, uint32_t slot) {
  uint32_t i = mori_map_append(m, k, x);
  if (m->hashes) m->hashes[i] = h;
  set_slot(m, slot, i + 1);
  return i;
}

/* Add two distances around the occupied positions. Each is less than
   used, and cap < 2^30, so the sum fits and wraps at most once. */
static inline uint32_t advance_by(uint32_t pos, uint32_t step, uint32_t used) {
  uint32_t next = pos + step;
  return next >= used ? next - used : next;
}

/* Learn the distance between updates. If that prediction misses, narrow
   maps have room to remember how much the distance changed as well.
   Back off for 32 updates when the pattern fails. */
static inline void record_update(mori_map *m, int32_t previous, uint32_t i) {
  if (previous < 0) {
    m->last_update = previous + 1;
    return;
  }
  if (!previous) {
    m->update_step = 0;
    m->step_change = 0;
  } else if (m->step_change || (m->update_step && !m->narrow)) {
    m->last_update = -32;
    return;
  } else {
    uint32_t from = (uint32_t)previous - 1;
    uint32_t step = i >= from ? i - from : m->used - from + i;
    if (m->update_step) {
      uint32_t old = m->update_step;
      m->step_change = (uint16_t)(step >= old ? step - old : m->used - old + step);
      step = advance_by(step, m->step_change, m->used);
    }
    m->update_step = step;
  }
  m->last_update = i + 1;
}

/* An immediate Int compares by its word. With no gaps the first empty
   slot ends the search. Only a writer needs its position on a miss. */
static inline __attribute__((always_inline)) uint32_t
probe_int(const mori_map *m, mv k, uint64_t h, uint32_t *slot) {
  uint32_t mask = m->nslots - 1, pos = home(m, h), entry;
  COUNT_PROBE();
#if defined(__aarch64__)
  /* On Apple silicon skipping the first collision without a branch pays for small
     tables. Keep the loop for wide slots, where waiting on the first
     pair can stall on a cache miss. Position zero is live when used > 0. */
  if (m->used && m->narrow) {
    entry = slot_at(m, pos);
    uint32_t first = entry ? entry - 1 : 0;
    uint32_t advance = (uint32_t)(entry != 0) & (m->pairs[2 * first] != k);
    pos = (pos + advance) & mask;
    if (advance) COUNT_PROBE();
  }
#endif
  while ((entry = slot_at(m, pos)) != 0) {
    if (m->pairs[2 * (entry - 1)] == k) return entry;
    pos = (pos + 1) & mask;
    COUNT_PROBE();
  }
  if (slot) *slot = pos;
  return 0;
}

/* Leave dropping an old block to the general path.
   Align the hot entry so changes in unrelated generated code don't shift
   the first checks across a fetch boundary on Apple silicon. */
__attribute__((aligned(64))) mv mori_map_put_i(mv v, int64_t key, mv x) {
  mori_map *m = MAP(v);
  mv k = mori_small(key);
  if (m->used && m->used == m->h.n) {
    /* Try the last key and its neighbor before a more general step.
       Deletions disable prediction until compaction. Every index rebuild
       clears the history, so a saved position stays in bounds. */
    int32_t previous = m->last_update;
    if (previous > 0) {
      uint32_t last = (uint32_t)previous;
      mv *pair = m->pairs + 2 * (last - 1);
      if (pair[0] == k && !mori_is_ptr(pair[1])) {
        pair[1] = x;
        return v;
      }
      if (last < m->used && pair[2] == k && !mori_is_ptr(pair[3])) {
        pair[3] = x;
        m->last_update = last + 1;
        return v;
      }
      if (m->update_step) {
        uint32_t at = advance_by(last - 1, m->update_step, m->used);
        if (m->pairs[2 * at] == k && !mori_is_ptr(m->pairs[2 * at + 1])) {
          m->pairs[2 * at + 1] = x;
          m->last_update = at + 1;
          if (m->step_change)
            m->update_step = advance_by(m->update_step, m->step_change, m->used);
          return v;
        }
      }
      m->last_update = 0;
    }
    if (!m->shift) {
      if ((uint64_t)key < m->nslots) {
        COUNT_PROBE();
        uint32_t entry = slot_at(m, (uint32_t)key);
        if (entry && !mori_is_ptr(m->pairs[2 * entry - 1])) {
          m->h.tag = 0;
          m->pairs[2 * entry - 1] = x;
          return v;
        }
        if (!entry && m->used < m->h.cap) {
          set_slot(m, (uint32_t)key, mori_map_append(m, k, x) + 1);
          return v;
        }
      }
      return mori_p_map_set(v, k, x);
    }
    uint64_t h = hash_int(key);
    uint32_t pos, entry = probe_int(m, k, h, &pos);
    if (entry) {
      uint32_t i = entry - 1;
      if (mori_is_ptr(m->pairs[2 * i + 1])) return mori_p_map_set(v, k, x);
      m->h.tag = 0;
      record_update(m, previous, i);
      m->pairs[2 * i + 1] = x;
      return v;
    }
    if (m->used < m->h.cap) {
      append_indexed(m, k, x, h, pos);
      return v;
    }
  }
  return mori_p_map_set(v, k, x);
}

static inline __attribute__((always_inline)) uint32_t put_indexed(mori_map *m, mv k, mv x) {
  if (!m->slots) {
    /* The new key needs a fresh position. Grow before building the index
       so a full map doesn't build it twice. */
    if (m->used == m->h.cap) grow(m);
    make_index(m);
  }
  prepare_slot(m, k);
  if (!m->hashes && !mori_is_small(k)) cache_hashes(m);
  uint64_t h = lookup_hash(k);
  uint32_t slot;
  int64_t at = probe(m, k, h, &slot);
  if (at >= 0) {
    m->h.tag = 0;
    mori_drop(m->pairs[2 * at]);
    mori_drop(m->pairs[2 * at + 1]);
    m->pairs[2 * at] = k;
    m->pairs[2 * at + 1] = x;
    return (uint32_t)at;
  }
  if (m->used == m->h.cap) {
    uint32_t old_slots = m->nslots;
    bool old_narrow = m->narrow;
    grow(m);
    /* The slot count can stay the same while the positions widen. */
    if (m->nslots != old_slots || m->narrow != old_narrow) {
      index_entries(m);
      prepare_slot(m, k);
      slot = m->shift ? empty_slot(m, h) : (uint32_t)mori_small_value(k);
    }
  }
  return append_indexed(m, k, x, h, slot);
}

mv mori_map_put_s(mv v, mv k, mv x) {
  if (!mori_unique(v)) v = copy_shared(v);
  uint32_t i = put_indexed(MAP(v), k, x);
  remember(k, i);
  return v;
}

/* Maps [k] to [x] in [v], which nothing else holds. Inline the direct
   lookup and append, leaving hashing and probing out of the caller.
   A reinserted key must go at the end, never back in its gap. */
static inline __attribute__((always_inline)) void put(mv v, mv k, mv x) {
  mori_map *m = MAP(v);
  if (!m->slots && mori_is_small(k)) {
    int64_t key = mori_small_value(k);
    if (!m->used) m->first = key;
    /* Only the second distinct key establishes the stride. A map with
       one survivor can still have gaps that keep their original positions. */
    else if (m->stride && m->used == 1 && key != m->first) m->stride = key - m->first;
    bool append = mori_map_extends(m, key);
    if (!append && m->stride && m->used >= 2) {
      int64_t last = mori_map_order_key(m, m->used - 1);
      append = m->stride < 0 ? key < last : key > last;
      if (append) use_order(m);
    }
    if (append) {
      if (m->used == m->h.cap) grow(m);
      mori_map_append(m, k, x);
      return;
    }
    int64_t i = mori_map_find_i(m, key);
    if (i >= 0) {
      m->h.tag = 0;
      mori_drop(m->pairs[2 * i + 1]);
      m->pairs[2 * i + 1] = x;
      return;
    }
  }
  put_indexed(m, k, x);
}

/* Check for references in batches as for lists of Ints. Skip the scan when
   the first pair already contains a block, as it does for string keys. */
void mori_map_release(mori_block *b, void (*drop)(mv)) {
  mori_map *m = (mori_map *)b;
  uint32_t first = 2 * m->head, end = 2 * m->used;
  if (first < end && (mori_is_ptr(m->pairs[first]) || mori_is_ptr(m->pairs[first + 1]) ||
                      !mori_none_are_blocks(m->pairs + first, end - first))) {
    for (uint32_t i = first; i < end; i++)
      if (mori_is_ptr(m->pairs[i])) drop(m->pairs[i]);
  }
  free(m->pairs);
  free(m->hashes);
  free(m->slots);
}

mv *mori_map_pairs(mv v, uint32_t *n) {
  const mori_map *m = MAP(v);
  *n = 2 * (m->used - m->head);
  return m->pairs + 2 * m->head;
}

/* Keep the same sequence of words as mori_map_pairs for the actor copier. */
mv mori_map_clone(mv v) {
  mori_map *m = MAP(v);
  uint32_t words;
  mv *pairs = mori_map_pairs(v, &words);
  mv c = map_alloc(words / 2);
  mori_map *n = MAP(c);
  memcpy(n->pairs, pairs, (size_t)words * sizeof(mv));
  n->used = words / 2;
  n->h.n = m->h.n;
  if (m->slots) {
    resize_index(n, m->hashes != NULL);
    if (m->hashes) memcpy(n->hashes, m->hashes + m->head, n->used * sizeof(uint64_t));
    index_entries(n);
  } else if (!m->stride) {
    n->stride = 0;
    n->ordered = m->ordered;
  } else {
    /* The new position zero may itself be a gap. Rebase by the removed
       prefix, which was part of the original sequence of small keys. */
    n->stride = m->stride;
    n->first = m->first + m->head * m->stride;
  }
  return c;
}

uint32_t mori_map_length(mv v) { return MORI_BLOCK(v)->n; }

const mv *mori_map_next(mv v, uint32_t *cursor) {
  const mori_map *m = MAP(v);
  if (*cursor < m->head) *cursor = m->head;
  while (*cursor < m->used) {
    uint32_t i = (*cursor)++;
    if (live(m, i)) return &m->pairs[2 * i];
  }
  return NULL;
}

/* The value under [k], borrowed, or 0. */
mv mori_map_find(mv v, mv k) {
  mori_map *m = MAP(v);
  if (m->slots && m->shift && !m->hashes && mori_is_small(k) && m->used == m->h.n) {
    uint32_t entry = probe_int(m, k, hash_int(mori_small_value(k)), NULL);
    return entry ? m->pairs[2 * entry - 1] : 0;
  }
  int64_t at = find(m, k);
  if (at < 0) return 0;
  remember(k, (uint32_t)at);
  return m->pairs[2 * at + 1];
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
  if (!mori_unique(m)) m = copy_shared(m);
  put(m, k, x);
  return m;
}

mv mori_p_map_from_list(mv dict, mv pairs) {
  (void)dict;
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
  return x == 0 ? MORI_NOTHING : mori_shared(x);
}

/* A list of each entry's key, value, or both, in the map's order. */
static mv each(mv v, int which) {
  mori_map *m = MAP(v);
  uint32_t n = m->h.n;
  mv out = mori_list_alloc(n);
  uint32_t cursor = 0;
  for (uint32_t i = 0; i < n; i++) {
    const mv *pair = mori_map_next(v, &cursor);
    mv k = pair[0], x = pair[1];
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

mv mori_map_prepare_shared(mv v, mv k) {
  return mori_map_find(v, k) ? copy_shared(v) : v;
}

/* Called immediately after prepare. Only a miss can still be shared. */
mv mori_map_take(mv v, mv k) {
  int64_t at = find(MAP(v), k);
  return at < 0 ? MORI_NOTHING : mori_map_remove_at(MAP(v), (uint32_t)at);
}

/* A map as `show` writes it: `{k: v, ...}`, each by its dictionary's `debug`, or `{}`. */
mv mori_p_map_show(mv kdict, mv vdict, mv v) {
  mori_map *m = MAP(v);
  if (m->h.n == 0) return mori_string_new("{}", 2);
  mori_buffer b = {0};
  mori_buffer_add(&b, "{", 1);
  uint32_t cursor = 0;
  for (uint32_t i = 0; i < m->h.n; i++) {
    const mv *pair = mori_map_next(v, &cursor);
    if (i) mori_buffer_add(&b, ", ", 2);
    mv k = mori_apply1(MORI_FIELDS(kdict)[1], mori_shared(pair[0]));
    mv x = mori_apply1(MORI_FIELDS(vdict)[1], mori_shared(pair[1]));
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
    int64_t at = find(MAP(m), k);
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
  for (uint32_t i = x->head; i < x->used; i++) {
    if (!live(x, i)) continue;
    mv key = x->pairs[2 * i];
    int64_t at = y->slots ? probe(y, key, key_hash(x, i), NULL) : find(y, key);
    if (at < 0 || !mori_equal(x->pairs[2 * i + 1], y->pairs[2 * at + 1])) return false;
  }
  return true;
}

/* Order references to entries without disturbing insertion order. Keys are unique,
   so equal entries never need a stable tie-breaker. */
static int compare_entries(const void *a, const void *b) {
  const mv *x = *(const mv *const *)a, *y = *(const mv *const *)b;
  return mori_compare(x[0], y[0]);
}

static const mv **by_key(const mori_map *m) {
  uint32_t n = m->h.n;
  const mv **entries = mori_grow(NULL, (n ? n : 1) * sizeof *entries);
  uint32_t next = 0;
  for (uint32_t i = m->head; i < m->used; i++)
    if (live(m, i)) entries[next++] = &m->pairs[2 * i];
  qsort(entries, n, sizeof *entries, compare_entries);
  return entries;
}

/* By entries in key order, each a key then its value, a shorter list first, as Compare. */
int mori_map_compare(mv a, mv b) {
  mori_map *x = MAP(a), *y = MAP(b);
  const mv **p = by_key(x), **q = by_key(y);
  uint32_t n = x->h.n < y->h.n ? x->h.n : y->h.n;
  int c = 0;
  for (uint32_t i = 0; i < n && c == 0; i++) {
    c = mori_compare(p[i][0], q[i][0]);
    if (c == 0) c = mori_compare(p[i][1], q[i][1]);
  }
  free(p);
  free(q);
  if (c != 0) return c;
  return (x->h.n > y->h.n) - (x->h.n < y->h.n);
}
