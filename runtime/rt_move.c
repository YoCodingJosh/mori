/* Copyright 2026 Josh Kennedy
   SPDX-License-Identifier: Apache-2.0 */

/* Moving values between processes (M17).

   Each counted block is in one process's heap, and only that process counts it, so counts
   need no atomics when processes run on threads of their own (D0111). A value that crosses
   from one process to another, as a message, a reply, a spawn's header or a `down`, must
   therefore leave nothing the sender still counts. The blocks the sender held alone move,
   and those it shares with something it keeps are copied, with everything inside them.

   A String or Bytes of SHARE_MIN bytes or more is not copied but shared, as Erlang shares a
   large binary (D0112): its count turns negative and atomic, and every process holding it
   counts it so. Neither kind changes once made, so sharing one needs nothing more. A shared
   block crosses as it is from then on, and the last process to drop it frees it.

   Static blocks are never counted, so they cross as they are, and so does what a constant
   computes, which becomes static (mori_freeze). A Task and a capability are where processes
   meet rather than values of one, and cross as they are too (rt_proc.c).

   A copy does not keep the sharing inside a value: a list holding one string twice arrives
   holding two strings, as an Erlang message does. Each walk loops on a block's last value
   rather than calling itself, so a long chain of constructors does not deepen the C stack. */

#include "mori.h"
#include "rt_internal.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/* Whether `v` is a block in one process's heap, so it moves or is copied. A shared block's
   count changes on other threads, so it is read as MORI_RC reads it. */
static bool counted(mv v) { return mori_is_ptr(v) && MORI_RC(MORI_BLOCK(v)) > 0; }

/* The fewest bytes of a String or Bytes that is shared rather than copied: Erlang's line
   between a heap binary and a reference-counted one. */
#define SHARE_MIN 64

static bool shareable(const mori_block *b) {
  return (b->kind == MK_STRING || b->kind == MK_BYTES) &&
         ((const mori_string *)b)->len >= SHARE_MIN;
}

static bool crosses_as_is(const mori_block *b) {
  switch ((enum mori_kind)b->kind) {
  case MK_HANDLE:
    /* A capability with fields, a narrowed Net, is a value like any other. */
    return b->n == 0;
  case MK_TASK:
  case MK_REF:
  case MK_REGEX:
  case MK_LAYOUT:
    return true;
  case MK_CON:
  case MK_RECORD:
  case MK_TUPLE:
  case MK_LIST:
  case MK_CLOSURE:
  case MK_STRING:
  case MK_BYTES:
  case MK_FLOAT:
  case MK_WIDE:
  case MK_SIZED:
  case MK_RANGE:
  case MK_MAP:
  case MK_BIG:
  case MK_DECIMAL:
  case MK_DURATION:
  case MK_INSTANT:
  case MK_MONITOR:
    return false;
  }
  return false;
}

/* The values inside `b` that go with it, if any may be blocks. The last is a value; before
   it, a record may hold doubles (mori_double_fields). */
static bool values_of(mori_block *b, mv **values, uint32_t *n) {
  switch ((enum mori_kind)b->kind) {
  case MK_LIST:
    if (b->aux != 0) return false;
    *values = (mv *)(b + 1);
    *n = b->n;
    break;
  case MK_RECORD:
    *values = (mv *)(b + 1);
    *n = b->n;
    while (*n > 0 && mori_holds_double(b->tag, *n - 1)) *n -= 1;
    break;
  case MK_CON:
  case MK_TUPLE:
  case MK_HANDLE:
    *values = (mv *)(b + 1);
    *n = b->n;
    break;
  case MK_CLOSURE:
    /* The first field is the code. */
    *values = (mv *)(b + 1) + 1;
    *n = b->n - 1;
    break;
  case MK_MAP:
    *values = mori_map_pairs(MORI_VALUE(b), n);
    break;
  case MK_STRING:
  case MK_BYTES:
  case MK_FLOAT:
  case MK_WIDE:
  case MK_SIZED:
  case MK_RANGE:
  case MK_BIG:
  case MK_DECIMAL:
  case MK_REGEX:
  case MK_LAYOUT:
  case MK_DURATION:
  case MK_INSTANT:
  case MK_REF:
  case MK_TASK:
  case MK_MONITOR:
    return false;
  }
  return *n > 0 && !mori_none_are_blocks(*values, *n);
}

_Noreturn static void not_copied(const mori_block *b) {
  fprintf(stderr, "mori: internal error: a block of kind %u is not copied\n", b->kind);
  abort();
}

/* The bytes a block of a kind laid out in one piece takes. */
static size_t size_of(const mori_block *b) {
  switch ((enum mori_kind)b->kind) {
  case MK_CON:
  case MK_RECORD:
  case MK_TUPLE:
  case MK_LIST:
  case MK_CLOSURE:
  case MK_HANDLE:
    return sizeof(mori_block) + (size_t)b->n * sizeof(mv);
  case MK_STRING:
  case MK_BYTES:
    return sizeof(mori_string) + ((const mori_string *)b)->len + 1;
  case MK_FLOAT:
    return sizeof(mori_float);
  case MK_WIDE:
  case MK_SIZED:
  case MK_DURATION:
  case MK_INSTANT:
    return sizeof(mori_int64);
  case MK_RANGE:
    return sizeof(mori_range);
  case MK_BIG:
  case MK_DECIMAL:
    return sizeof(mori_big) + (size_t)b->n * sizeof(uint32_t);
  case MK_MONITOR:
    return sizeof(mori_monitor);
  case MK_MAP:
  case MK_REGEX:
  case MK_LAYOUT:
  case MK_REF:
  case MK_TASK:
    break;
  }
  not_copied(b);
}

/* A new block like `b`, in `to`'s heap, holding the same values uncounted, with no spare room. */
static mori_block *shallow(const mori_block *b, uint32_t to) {
  mori_block *c;
  if (b->kind == MK_MAP) c = MORI_BLOCK(mori_map_clone(MORI_VALUE(b)));
  else {
    size_t size = size_of(b);
    c = mori_alloc(size);
    memcpy(c, b, size);
    c->rc = 1;
    /* What `b` had room for says nothing of `c`. A block built in a bigger one's memory
       (mori_reuse) has room for more than it holds, and so has a list or a string that grew. */
    c->cap = c->n;
  }
  mori_adopt(c, to);
  return c;
}

/* Puts in `*slot` a copy of `v` whose counted blocks are all new and in `to`'s heap. With
   `share`, `v` is in the running process's heap, and its long Strings and Bytes are shared
   instead of copied: only the process whose heap a block is in may change how it counts. */
static void copy_into(mv *slot, mv v, uint32_t to, bool share) {
  for (;;) {
    if (!counted(v) || crosses_as_is(MORI_BLOCK(v))) {
      *slot = mori_shared(v);
      return;
    }
    mori_block *b = MORI_BLOCK(v);
    if (share && shareable(b)) {
      mori_make_shared(b);
      *slot = v;
      return;
    }
    mori_block *c = shallow(b, to);
    *slot = MORI_VALUE(c);
    mv *from, *into;
    uint32_t n;
    if (!values_of(b, &from, &n)) return;
    values_of(c, &into, &n);
    uint32_t doubles = mori_double_fields(b);
    for (uint32_t i = 0; i + 1 < n; i++)
      if (!mori_holds_double(doubles, i)) copy_into(&into[i], from[i], to, share);
    slot = &into[n - 1];
    v = from[n - 1];
  }
}

/* Moves the value in `*slot` to `to`'s heap, copying the blocks that something else holds. */
static void move_into(mv *slot, uint32_t to) {
  for (;;) {
    mv v = *slot;
    if (!counted(v) || crosses_as_is(MORI_BLOCK(v))) return;
    mori_block *b = MORI_BLOCK(v);
    if (b->rc > 1) {
      copy_into(slot, v, to, true);
      mori_drop(v);
      return;
    }
    mori_adopt(b, to);
    mv *values;
    uint32_t n;
    if (!values_of(b, &values, &n)) return;
    uint32_t doubles = mori_double_fields(b);
    for (uint32_t i = 0; i + 1 < n; i++)
      if (!mori_holds_double(doubles, i)) move_into(&values[i], to);
    slot = &values[n - 1];
  }
}

mv mori_move(mv v, uint32_t to) {
  move_into(&v, to);
  return v;
}

mv mori_copy(mv v, uint32_t to) {
  mv c;
  copy_into(&c, v, to, false);
  return c;
}

/* What a constant computes at run time is a behavior or a protocol's dictionary, built from
   literals and closures, never a message, so it holds no shared block. */
void mori_freeze(mv v) {
  size_t len = 0, cap = 16;
  mv *pending = malloc(cap * sizeof *pending);
  if (pending == NULL) mori_crash(NULL, "out of memory");
  pending[len++] = v;
  while (len > 0) {
    mv x = pending[--len];
    if (!counted(x)) continue;
    mori_block *b = MORI_BLOCK(x);
    if (b->kind == MK_MAP) mori_map_freeze((mori_map *)b);
    mori_uncount(b);
    mv *values;
    uint32_t n;
    if (!values_of(b, &values, &n)) continue;
    if (len + n > cap) {
      while (len + n > cap) cap *= 2;
      pending = realloc(pending, cap * sizeof *pending);
      if (pending == NULL) mori_crash(NULL, "out of memory");
    }
    uint32_t doubles = mori_double_fields(b);
    for (uint32_t i = 0; i < n; i++)
      if (!mori_holds_double(doubles, i)) pending[len++] = values[i];
  }
  free(pending);
}
