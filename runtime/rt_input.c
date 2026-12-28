/* Copyright 2026 Josh Kennedy
   SPDX-License-Identifier: Apache-2.0 */

/* Standard input (D0169), as the interpreter's Input keeps it. What has been read and not yet
   taken waits here, so each line is given once, whichever process asks and whether it takes a line
   or all the rest. Only the process that asks waits for more. */

#include "rt_internal.h"

#include <errno.h>
#include <limits.h>
#include <poll.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

/* How much to read at a time, at least. */
#define CHUNK 65536

/* The text not yet taken is `text->data[start..stop]`, and no newline lies before `searched`. The
   lock is held only while no process can switch, since nothing under it waits or crashes. */
static struct {
  pthread_mutex_t lock;
  mori_string *text;
  size_t cap, start, stop, searched;
  bool ended; /* nothing more will arrive, even from a terminal, which could go on */
} input = {.lock = PTHREAD_MUTEX_INITIALIZER};

/* Makes room for a chunk. The text moves to the front when that at least halves the buffer's use,
   and otherwise the room doubles, so each byte moves only a few times however long the text
   grows. */
static bool make_room(void) {
  if (input.cap - input.stop >= CHUNK) return true;
  size_t held = input.stop - input.start;
  if (input.start > 0) {
    memmove(input.text->data, input.text->data + input.start, held);
    input.searched -= input.start;
    input.start = 0;
    input.stop = held;
  }
  if (held > (PTRDIFF_MAX - sizeof *input.text - 1) / 2 - CHUNK) return false;
  size_t cap = 2 * (held + CHUNK);
  if (cap <= input.cap) return true;
  mori_string *text = realloc(input.text, sizeof *text + cap + 1);
  if (text == NULL) return false;
  input.text = text;
  input.cap = cap;
  return true;
}

static bool readable(int timeout) {
  struct pollfd fd = {.fd = STDIN_FILENO, .events = POLLIN};
  return poll(&fd, 1, timeout) != 0 && !(fd.revents == 0);
}

typedef enum { READ, WOULD_WAIT, NO_ROOM } got;

/* Reads what is there now, if anything is. */
static got read_some(void) {
  if (!readable(0)) return WOULD_WAIT;
  if (!make_room()) return NO_ROOM;
  ssize_t n = read(STDIN_FILENO, input.text->data + input.stop, input.cap - input.stop);
  if (n > 0) input.stop += (size_t)n;
  else if (n < 0 && errno == EINTR) return READ;
  else if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) return WOULD_WAIT;
  else input.ended = true;
  return READ;
}

/* Lets go of the lock and waits until there is something to read. Where the poller cannot say so,
   and in a callback from C, which cannot wait (D0121), this thread waits. */
static void wait_for_more(void) {
  pthread_mutex_unlock(&input.lock);
  mori_output_send();
  if (mori_c_in_callback() || !mori_input_wait(STDIN_FILENO)) readable(-1);
  pthread_mutex_lock(&input.lock);
}

/* Reads some, waiting if there is nothing yet. */
static void more(void) {
  got g = read_some();
  if (g == WOULD_WAIT) wait_for_more();
  if (g == NO_ROOM) {
    pthread_mutex_unlock(&input.lock);
    mori_crash(NULL, "out of memory");
  }
}

/* The next line, as String.lines() splits them, or nothing at the end. Lets go of the lock before
   it makes the String, since that can crash. */
mv mori_p_stdio_read_line(mv stdio) {
  (void)stdio;
  pthread_mutex_lock(&input.lock);
  size_t end, next;
  for (;;) {
    size_t left = input.stop - input.searched;
    char *lf = left ? memchr(input.text->data + input.searched, '\n', left) : NULL;
    if (lf != NULL) {
      end = (size_t)(lf - input.text->data);
      next = end + 1;
      break;
    }
    input.searched = input.stop;
    if (input.ended) {
      end = next = input.stop;
      break;
    }
    more();
  }
  char near[512], *copy = near;
  size_t len = end - input.start;
  bool newline = next > end;
  if (len > 0 && input.text->data[end - 1] == '\r') len--;
  if (len > sizeof near) copy = malloc(len);
  if (copy != NULL) {
    if (len > 0) memcpy(copy, input.text->data + input.start, len);
    input.start = input.searched = next;
  }
  pthread_mutex_unlock(&input.lock);
  if (copy == NULL) mori_crash(NULL, "out of memory");
  /* An empty line after the last newline is not one. */
  if (!newline && len == 0) return MORI_NOTHING;
  mv line = mori_text_from(copy, len);
  if (copy != near) free(copy);
  return line;
}

/* All the rest, once the input has ended. Nothing arrives after that, so only one reader gets any,
   and the buffer itself becomes its String, which lasts as long as the program: a static count, like
   a literal's, shares it across processes but never grows it in place. [all] is what the leak check
   finds it by. Nothing reads it, so without `volatile` gcc leaves the store out. */
mv mori_p_stdio_read_all(mv stdio) {
  (void)stdio;
  static mori_string *volatile all;
  pthread_mutex_lock(&input.lock);
  while (!input.ended) more();
  size_t len = input.stop - input.start;
  if (len == 0) {
    pthread_mutex_unlock(&input.lock);
    return mori_text_from("", 0);
  }
  mori_string *s = input.text;
  memmove(s->data, s->data + input.start, len);
  all = s;
  input.text = NULL;
  input.cap = input.start = input.stop = input.searched = 0;
  pthread_mutex_unlock(&input.lock);
  if (!mori_valid_utf8(s->data, len)) {
    mv repaired = mori_text_from(s->data, len);
    len = mori_text_len(repaired);
    all = s = mori_grow(s, sizeof *s + len + 1);
    memcpy(s->data, mori_text(repaired), len);
    mori_drop(repaired);
  }
  s->h = (mori_block){0, MK_STRING, 0, 0, 0, 0};
  s->len = len;
  s->data[len] = '\0';
  return MORI_VALUE(s);
}
