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

/* Only a refill needs the runtime lock. Take it before the input lock:
   taking it can end this process. A peer may have filled the buffer in
   between, so check again before parking. From that check until the wait
   is armed, no other process can start a read. */
static void more(bool all) {
  pthread_mutex_unlock(&input.lock);
  mori_output_send();
  mori_lock();
  if (pthread_mutex_trylock(&input.lock) != 0) {
    /* A peer may be in read(). Never hold up the scheduler behind it. */
    mori_unlock();
    pthread_mutex_lock(&input.lock);
    return;
  }
  if (input.ended || (!all && input.searched < input.stop)) {
    mori_unlock();
    return;
  }
  if (!readable(0)) {
    pthread_mutex_unlock(&input.lock);
    bool watched = !mori_c_in_callback() && mori_input_wait(STDIN_FILENO);
    mori_unlock();
    /* A callback (D0121) or a descriptor the poller refuses has no
       registered wait to wake. Recheck the shared buffer periodically
       in case a peer drains the descriptor while this thread polls. */
    if (!watched) readable(100);
    pthread_mutex_lock(&input.lock);
    return;
  }
  /* Wake peers before draining the descriptor. They must take the input
     lock before inspecting the new bytes. Do the I/O without the runtime lock. */
  mori_input_wake();
  mori_unlock();
  if (!make_room()) {
    pthread_mutex_unlock(&input.lock);
    mori_crash(NULL, "out of memory");
  }
  ssize_t n = read(STDIN_FILENO, input.text->data + input.stop, input.cap - input.stop);
  if (n > 0) input.stop += (size_t)n;
  else if (n == 0 || (errno != EINTR && errno != EAGAIN && errno != EWOULDBLOCK))
    input.ended = true;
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
    more(false);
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
  while (!input.ended) more(true);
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
