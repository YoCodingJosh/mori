/* Regexes and their matches (D0100, D0102).

   The compiler turns each regex literal into a program (lib/core/regex_prog.ml) that C
   holds as static data, a mori_regex. This file runs it as a Pike VM, as the interpreter's
   Regex_vm does, so keep the two in step: it steps through the text once, keeping each
   thread that is still matching, in priority order, at most one to an instruction. The
   first thread to reach R_MATCH is the match backtracking would find, so matches are
   leftmost-first, and the time is linear in the text. A match starts only between scalar
   values, and the program reads whole scalar values, so a match never splits one.

   A Match is a record block: the regex, the text, and then each capture slot's byte
   offset as an Int, the whole match first, with -1 for a group the match did not reach. */

#include <stdlib.h>

#include "prims.h"
#include "rt_internal.h"

#define REGEX(v) ((const mori_regex *)(uintptr_t)(v))

/* {1 Assertions}

   What a byte at either side of a position is: no byte at all, a word byte, a newline (and
   whether it ends the text), or something else. A position is between scalar values, so a
   byte of a longer UTF-8 sequence beside it counts as something else. */

enum { C_NONE = 1, C_LETTER = 2, C_OTHER = 4, C_NEWLINE = 8, C_LAST_NEWLINE = 16 };

/* `\w`'s bytes: ASCII letters, digits and `_`. */
static bool word_byte(uint8_t c) {
  return (c >= '0' && c <= '9') || (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || c == '_';
}

static int category(const char *s, size_t len, size_t at, bool before) {
  if (before ? at == 0 : at >= len) return C_NONE;
  size_t i = before ? at - 1 : at;
  uint8_t c = (uint8_t)s[i];
  if (c == '\n') return C_OTHER | C_NEWLINE | (i == len - 1 ? C_LAST_NEWLINE : 0);
  return word_byte(c) ? C_LETTER : C_OTHER;
}

static bool holds(int32_t check, const char *s, size_t len, size_t at) {
  int b = category(s, len, at, true), a = category(s, len, at, false);
  int edge = C_NONE | C_OTHER;
  switch ((enum mori_rcheck)check) {
  case R_BOL: return b & (C_NONE | C_NEWLINE);
  case R_EOL: return a & (C_NONE | C_NEWLINE);
  case R_BOS: return b & C_NONE;
  case R_LEOL: return a & (C_NONE | C_LAST_NEWLINE);
  case R_BOW: return (b & edge) && (a & C_LETTER);
  case R_EOW: return (b & C_LETTER) && (a & edge);
  case R_NOT_BOUND: return ((b & C_LETTER) && (a & C_LETTER)) || ((b & edge) && (a & edge));
  }
  return false;
}

/* {1 The machine}

   The threads at a position wait at instructions that read a byte or end a match, at most
   one at each: a later, lower-priority thread that arrives at one is dropped. Getting
   there, through splits, saves, assertions and loops, is worked out afresh for each
   thread; an instruction met twice within that is gone over once. A loop's body starts over
   with each iteration, so entering the loop forgets which of the body's instructions were
   met. */

typedef struct {
  uint32_t n;
  uint64_t gen;
  int32_t *pc;
  int64_t *caps;
  uint64_t *mark; /* whether a thread waits at each instruction, when it equals gen */
} threads;

/* Work left while a thread is added. */
enum {
  F_GO,      /* go on from instruction `a` */
  F_RESTORE, /* set capture slot `a` back to `old` */
  F_LEAVE,   /* the body of greedy loop `a` (its R_LOOP) is done: leave it */
  F_ENTER,   /* lazy loop `a` (its R_LOOP_LAZY) has left: now try its body */
  F_DONE,    /* the body of lazy loop `a` (its id) is done */
  F_UNSAVE,  /* set every slot back to those loop `a` (its id) was entered with */
};
typedef struct { int32_t kind, a; int64_t old; } frame;

typedef struct {
  const mori_regex *re;
  const char *s;
  size_t len;
  uint32_t nslots;
  threads now, next;
  int64_t *caps;  /* the slots of the thread being added */
  int64_t *slots; /* the slots of the match found */
  frame *stack;
  uint32_t stack_cap;
  uint64_t *met, met_gen; /* the instructions met while one thread is added */
  /* Each loop's state while a thread is added: whether its body is being tried from the
     loop's start at this position, so that reaching its end took no text; the slots of
     the first such iteration; and the slots it was entered with. */
  bool *active, *has_empty;
  int64_t *empty, *saved;
  /* Whether every match reads a byte first, and then which bytes it may be (find_first). */
  bool has_first;
  bool first[256];
} vm;

/* Scratch memory comes from mori_grow, which the leak count does not track: it is freed
   here, not by mori_free. */
static void *scratch(size_t n, size_t size) {
  void *p = mori_grow(NULL, (n ? n : 1) * size);
  memset(p, 0, (n ? n : 1) * size);
  return p;
}

static void threads_init(threads *t, uint32_t ninst, uint32_t nslots) {
  t->n = 0;
  t->gen = 1;
  t->pc = scratch(ninst, sizeof *t->pc);
  t->caps = scratch((size_t)ninst * nslots, sizeof *t->caps);
  t->mark = scratch(ninst, sizeof *t->mark);
}

/* Finds which bytes a match can start with, so the search starts no thread at any other. It
   goes every way from the program's start to the instructions that read a byte, taking each
   assertion to hold and each loop's body to be skipped as well as tried, so the set may
   hold a byte no match starts with but never lacks one. When a way reaches the end, a match
   may be empty and start anywhere. */
static void find_first(vm *m) {
  const mori_rinst *code = m->re->code;
  bool *seen = scratch(m->re->ninst, sizeof *seen);
  int32_t *todo = scratch((size_t)2 * m->re->ninst + 1, sizeof *todo);
  uint32_t n = 0;
  memset(m->first, 0, sizeof m->first);
  m->has_first = true;
  todo[n++] = 0;
  while (n > 0 && m->has_first) {
    int32_t pc = todo[--n];
    if (seen[pc]) continue;
    seen[pc] = true;
    const mori_rinst *in = &code[pc];
    switch ((enum mori_rop)in->op) {
    case R_BYTE: m->first[in->x] = true; break;
    case R_SET: {
      const uint8_t *set = m->re->sets[in->x];
      for (int c = 0; c < 256; c++) m->first[c] |= (set[c >> 3] >> (c & 7)) & 1;
      break;
    }
    case R_MATCH: m->has_first = false; break;
    case R_JUMP: todo[n++] = in->x; break;
    case R_SPLIT:
      todo[n++] = in->x;
      todo[n++] = in->y;
      break;
    case R_SAVE:
    case R_CHECK: todo[n++] = pc + 1; break;
    case R_LOOP:
    case R_LOOP_LAZY:
      todo[n++] = pc + 1;
      todo[n++] = in->y;
      break;
    /* An iteration that read nothing: its loop's start has led to every way on. */
    case R_LOOP_END: todo[n++] = in->y; break;
    }
  }
  free(seen);
  free(todo);
}

static void vm_init(vm *m, mv r, mv text) {
  m->re = REGEX(r);
  m->s = mori_text(text);
  m->len = mori_text_len(text);
  m->nslots = 2 * (m->re->ngroups + 1);
  uint32_t ninst = m->re->ninst, nloops = m->re->nloops;
  threads_init(&m->now, ninst, m->nslots);
  threads_init(&m->next, ninst, m->nslots);
  m->caps = scratch(m->nslots, sizeof *m->caps);
  m->slots = scratch(m->nslots, sizeof *m->slots);
  m->stack_cap = 2 * ninst + 2;
  m->stack = scratch(m->stack_cap, sizeof *m->stack);
  m->met = scratch(ninst, sizeof *m->met);
  m->met_gen = 0;
  m->active = scratch(nloops, sizeof *m->active);
  m->has_empty = scratch(nloops, sizeof *m->has_empty);
  m->empty = scratch((size_t)nloops * m->nslots, sizeof *m->empty);
  m->saved = scratch((size_t)nloops * m->nslots, sizeof *m->saved);
  find_first(m);
}

static void vm_free(vm *m) {
  threads *ts[] = {&m->now, &m->next};
  for (int i = 0; i < 2; i++) {
    free(ts[i]->pc);
    free(ts[i]->caps);
    free(ts[i]->mark);
  }
  void *rest[] = {m->caps, m->slots, m->stack, m->met, m->active, m->has_empty, m->empty, m->saved};
  for (size_t i = 0; i < sizeof rest / sizeof *rest; i++) free(rest[i]);
}

static void clear(threads *t) {
  t->n = 0;
  t->gen++;
}

/* A loop's body may be gone over again in one thread's adding, so the stack grows. */
static void push(vm *m, uint32_t *sp, frame f) {
  if (*sp == m->stack_cap) {
    m->stack_cap *= 2;
    m->stack = mori_grow(m->stack, m->stack_cap * sizeof *m->stack);
  }
  m->stack[(*sp)++] = f;
}

/* Adds a thread at `pc0` with the slots in m->caps, following jumps, splits (the first way
   first), saves, assertions and loops to the instructions that read a byte or match. */
static void add(vm *m, threads *t, int32_t pc0, size_t at) {
  const mori_rinst *code = m->re->code;
  int64_t *caps = m->caps;
  size_t size = m->nslots * sizeof *caps;
  uint32_t sp = 0;
  uint64_t gen = ++m->met_gen;
  push(m, &sp, (frame){F_GO, pc0, 0});
  while (sp > 0) {
    frame f = m->stack[--sp];
    int32_t pc = f.a;
    switch (f.kind) {
    case F_RESTORE: caps[f.a] = f.old; continue;
    case F_DONE: m->active[f.a] = false; continue;
    case F_UNSAVE: memcpy(caps, &m->saved[(size_t)f.a * m->nslots], size); continue;
    case F_LEAVE: {
      int32_t k = code[f.a].x;
      m->active[k] = false;
      if (m->has_empty[k]) {
        memcpy(&m->saved[(size_t)k * m->nslots], caps, size);
        memcpy(caps, &m->empty[(size_t)k * m->nslots], size);
        push(m, &sp, (frame){F_UNSAVE, k, 0});
      }
      pc = code[f.a].y;
      break;
    }
    case F_ENTER:
      m->active[code[f.a].x] = true;
      push(m, &sp, (frame){F_DONE, code[f.a].x, 0});
      pc = f.a + 1;
      break;
    }
    for (;;) {
      const mori_rinst *in = &code[pc];
      if (in->op == R_LOOP_END) {
        int32_t k = in->x;
        if (!m->active[k]) {
          pc = in->y; /* the iteration took text: the loop starts again */
          continue;
        }
        /* An iteration that took no text goes no further; a greedy loop leaves with
           the slots of the first. */
        if (!m->has_empty[k]) {
          memcpy(&m->empty[(size_t)k * m->nslots], caps, size);
          m->has_empty[k] = true;
        }
        break;
      }
      if (in->op == R_BYTE || in->op == R_SET || in->op == R_MATCH) {
        if (t->mark[pc] != t->gen) {
          t->mark[pc] = t->gen;
          t->pc[t->n] = pc;
          memcpy(&t->caps[(size_t)t->n * m->nslots], caps, size);
          t->n++;
        }
        break;
      }
      if (m->met[pc] == gen) break;
      m->met[pc] = gen;
      if (in->op == R_JUMP) {
        pc = in->x;
      } else if (in->op == R_SPLIT) {
        push(m, &sp, (frame){F_GO, in->y, 0});
        pc = in->x;
      } else if (in->op == R_SAVE) {
        push(m, &sp, (frame){F_RESTORE, in->x, caps[in->x]});
        caps[in->x] = (int64_t)at;
        pc++;
      } else if (in->op == R_CHECK) {
        if (!holds(in->x, m->s, m->len, at)) break;
        pc++;
      } else {
        /* R_LOOP or R_LOOP_LAZY: its body, up to the R_LOOP_END before `y`, starts over. */
        for (int32_t i = pc + 1; i < in->y; i++) m->met[i] = 0;
        if (in->op == R_LOOP) {
          m->active[in->x] = true;
          m->has_empty[in->x] = false;
          push(m, &sp, (frame){F_LEAVE, pc, 0});
          pc++;
        } else {
          push(m, &sp, (frame){F_ENTER, pc, 0});
          pc = in->y;
        }
      }
    }
  }
}

static bool reads(const mori_regex *re, const mori_rinst *in, uint8_t c) {
  if (in->op == R_BYTE) return c == in->x;
  return in->op == R_SET && (re->sets[in->x][c >> 3] >> (c & 7)) & 1;
}

/* Whether a scalar value starts at `at`, or the text ends there. */
static bool boundary(const char *s, size_t len, size_t at) {
  return at >= len || ((uint8_t)s[at] & 0xc0) != 0x80;
}

/* Where the scalar value after the one at `at` starts. */
static size_t next_scalar(const char *s, size_t len, size_t at) {
  do at++;
  while (!boundary(s, len, at));
  return at;
}

/* The leftmost-first match that starts at `from` or later, into `out`'s slots. A new
   thread starts at each scalar value's start whose byte a match can start with, after every
   older one, until a match is found. */
static bool search(vm *m, size_t from, int64_t *out) {
  threads *now = &m->now, *next = &m->next;
  clear(now);
  bool found = false;
  for (size_t at = from;; at++) {
    /* With no thread waiting, nothing happens until a byte that can start a match. */
    if (m->has_first && !found && now->n == 0)
      while (at < m->len && !m->first[(uint8_t)m->s[at]]) at++;
    bool starts = !m->has_first || (at < m->len && m->first[(uint8_t)m->s[at]]);
    if (!found && starts && boundary(m->s, m->len, at)) {
      for (uint32_t i = 0; i < m->nslots; i++) m->caps[i] = -1;
      add(m, now, 0, at);
    }
    if (now->n == 0 && (found || at >= m->len)) break;
    clear(next);
    for (uint32_t i = 0; i < now->n; i++) {
      const mori_rinst *in = &m->re->code[now->pc[i]];
      int64_t *caps = &now->caps[(size_t)i * m->nslots];
      if (in->op == R_MATCH) {
        /* Every thread after this one has a lower priority. */
        memcpy(out, caps, m->nslots * sizeof *caps);
        found = true;
        break;
      }
      if (at < m->len && reads(m->re, in, (uint8_t)m->s[at])) {
        memcpy(m->caps, caps, m->nslots * sizeof *caps);
        add(m, next, now->pc[i] + 1, at + 1);
      }
    }
    threads *t = now;
    now = next;
    next = t;
    if (at >= m->len) break;
  }
  return found;
}

/* {1 Matches} */

static mv make_match(vm *m, mv r, mv text, const int64_t *slots) {
  mv match = mori_make(MK_RECORD, 0, 2 + m->nslots);
  MORI_FIELDS(match)[0] = r;
  mori_dup(text);
  MORI_FIELDS(match)[1] = text;
  for (uint32_t i = 0; i < m->nslots; i++) MORI_FIELDS(match)[2 + i] = mori_small(slots[i]);
  return match;
}

static int64_t slot(mv match, uint32_t i) { return mori_small_value(MORI_FIELDS(match)[2 + i]); }

static mv slice(mv text, int64_t start, int64_t stop) {
  return mori_string_new(mori_text(text) + start, (size_t)(stop - start));
}

/* The group a capture's name gives, from 1. The checker has seen that the regex has it. */
static uint32_t group_of(mv match, mv name) {
  const mori_regex *re = REGEX(MORI_FIELDS(match)[0]);
  for (uint32_t g = 0; g < re->ngroups; g++)
    if (strcmp(re->names[g], mori_text(name)) == 0) return g + 1;
  mori_crash(NULL, "internal error: %s has no capture `%s`", re->source, mori_text(name));
}

mv mori_p_match_text(mv match) {
  return slice(MORI_FIELDS(match)[1], slot(match, 0), slot(match, 1));
}

mv mori_p_match_start(mv match) { return mori_small(slot(match, 0)); }

mv mori_p_match_optional_capture(mv match, mv name) {
  uint32_t g = group_of(match, name);
  if (slot(match, 2 * g) < 0) return mori_none();
  return mori_some(slice(MORI_FIELDS(match)[1], slot(match, 2 * g), slot(match, 2 * g + 1)));
}

mv mori_p_match_capture(mv match, mv name) {
  uint32_t g = group_of(match, name);
  if (slot(match, 2 * g) < 0) mori_crash(NULL, "internal error: a capture that every match sets was not set");
  return slice(MORI_FIELDS(match)[1], slot(match, 2 * g), slot(match, 2 * g + 1));
}

/* {1 Searching} */

mv mori_p_regex_show(mv r) {
  return mori_string_new(REGEX(r)->source, REGEX(r)->source_len);
}

mv mori_p_regex_matches(mv text, mv r) {
  vm m;
  vm_init(&m, r, text);
  bool found = search(&m, 0, m.slots);
  vm_free(&m);
  return MORI_BOOL(found);
}

mv mori_p_regex_find(mv r, mv text) {
  vm m;
  vm_init(&m, r, text);
  int64_t *slots = m.slots;
  mv result = search(&m, 0, slots) ? mori_some(make_match(&m, r, text, slots)) : mori_none();
  vm_free(&m);
  return result;
}

/* Each match in turn: the next search starts where a match ended, one scalar value
   further after an empty one, and an empty match right where the last one ended does not
   count. `each` takes the slots, and the text between matches is left to it. */
static void each_match(mv r, mv text, void (*each)(vm *m, const int64_t *slots, void *env), void *env) {
  vm m;
  vm_init(&m, r, text);
  int64_t *slots = m.slots;
  size_t pos = 0;
  bool after_match = false;
  while (pos <= m.len && search(&m, pos, slots)) {
    size_t p1 = (size_t)slots[0], p2 = (size_t)slots[1];
    if (after_match && p1 == pos && p1 == p2) {
      pos = next_scalar(m.s, m.len, pos);
      after_match = false;
      continue;
    }
    each(&m, slots, env);
    pos = p1 == p2 ? next_scalar(m.s, m.len, p2) : p2;
    after_match = p1 != p2;
  }
  vm_free(&m);
}

typedef struct { mv r, text, out; bool whole; } collect;

static void collect_one(vm *m, const int64_t *slots, void *env) {
  collect *c = env;
  mv x = c->whole ? slice(c->text, slots[0], slots[1]) : make_match(m, c->r, c->text, slots);
  c->out = mori_list_push(c->out, x);
}

mv mori_p_regex_find_all(mv r, mv text) {
  collect c = {r, text, mori_list_new(0), false};
  each_match(r, text, collect_one, &c);
  return c.out;
}

mv mori_p_string_scan(mv text, mv r) {
  collect c = {r, text, mori_list_new(0), true};
  each_match(r, text, collect_one, &c);
  return c.out;
}

/* Copy from the end of the last replacement, including any scalar value skipped after
   an empty match. This keeps the match order identical to find_all and scan. */
typedef struct { mv r, text, f; mori_buffer buf; size_t from; } replacement;

static void replace_one(vm *m, const int64_t *slots, void *env) {
  replacement *c = env;
  mori_buffer_add(&c->buf, m->s + c->from, (size_t)slots[0] - c->from);
  mv with = mori_apply1(c->f, make_match(m, c->r, c->text, slots));
  mori_buffer_text(&c->buf, with);
  mori_drop(with);
  c->from = (size_t)slots[1];
}

mv mori_p_string_replace_matches(mv text, mv r, mv f) {
  replacement c = {.r = r, .text = text, .f = f};
  each_match(r, text, replace_one, &c);
  mori_buffer_add(&c.buf, mori_text(text) + c.from, mori_text_len(text) - c.from);
  return mori_buffer_string(&c.buf);
}

/* A regex pattern in a match arm: Some of a tuple of its captures, each an Option where
   `optional` has a '1' and the text or "" where it has a '0', or None. */
mv mori_p_regex_match_pattern(mv r, mv text, mv optional) {
  vm m;
  vm_init(&m, r, text);
  int64_t *slots = m.slots;
  if (!search(&m, 0, slots)) {
    vm_free(&m);
    return mori_none();
  }
  uint32_t n = m.re->ngroups;
  mv captures = mori_make(MK_TUPLE, 0, n);
  for (uint32_t g = 1; g <= n; g++) {
    bool optional_group = g - 1 < mori_text_len(optional) && mori_text(optional)[g - 1] == '1';
    mv piece;
    if (slots[2 * g] < 0) {
      piece = optional_group ? mori_none() : mori_string_new("", 0);
    } else {
      piece = slice(text, slots[2 * g], slots[2 * g + 1]);
      if (optional_group) piece = mori_some(piece);
    }
    MORI_FIELDS(captures)[g - 1] = piece;
  }
  vm_free(&m);
  return mori_some(captures);
}
