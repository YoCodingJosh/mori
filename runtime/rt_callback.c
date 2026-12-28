/* Copyright 2026 Josh Kennedy
   SPDX-License-Identifier: Apache-2.0 */

/* Callbacks from C (D0121): C calls a Mori function only during the call that passed it, on
   that call's thread. Each thread keeps the frames of the C calls it is inside that took
   functions, so a trampoline finds its call's frame, or finds none when C calls it late or
   from a thread of its own. The frames live on the process's stack, which stays on its thread
   while C runs, since a process does not yield then (D0111).

   A callback runs Mori code with C's frames below it on the stack. So it must not wait: a
   wait would let another process run on this thread, or move this one to another. It does
   not yield, and a crash, which would end the process's life there, jumps back to the
   trampoline instead, which leaves C to run to its end; the process crashes once C returns,
   with the trace it had when it crashed. */
#include "rt_internal.h"

#include <stdio.h>
#include <unistd.h>

static _Thread_local mori_c_frame *frames;

void mori_c_enter(mori_c_frame *f, const void *id, const mv *fns) {
  f->up = frames;
  f->id = id;
  f->fns = fns;
  f->crashed = false;
  frames = f;
}

/* The call's crash, if a callback had one, becomes the process's, with the calls it was inside
   when it crashed: nothing has called anything since, so they are still there to report. */
void mori_c_leave(mori_c_frame *f) {
  frames = f->up;
  if (f->crashed) {
    mori_calls.depth = f->depth;
    mori_crash_owned(f->site, f->text, f->len);
  }
}

/* No process waits for a callback that comes too late, or from a thread the runtime did not
   start, and none can run Mori code there, so the program stops. */
_Noreturn static void stray(void) {
  static const char message[] =
      "crash: C called a Mori function after the call that passed it returned, or from a thread "
      "of its own\n";
  mori_output_flush();
  if (write(2, message, sizeof message - 1) < 0) _exit(101);
  _exit(101);
}

mori_c_frame *mori_c_frame_of(const void *id) {
  for (mori_c_frame *f = frames; f != NULL; f = f->up)
    if (f->id == id) return f;
  stray();
}

void mori_c_callback_enter(mori_c_callback *cb, mori_c_frame *f) {
  mori_here_t *here = mori_here();
  cb->up = here->callback;
  cb->frame = f;
  cb->depth = mori_calls.depth;
  here->callback = cb;
}

void mori_c_callback_leave(mori_c_callback *cb) { mori_here()->callback = cb->up; }

/* Only a thread inside a C call that took functions can be in a callback; a thread of the
   blocking pool, which can crash too, has no process's stack to look at. */
bool mori_c_in_callback(void) { return frames != NULL && mori_here()->callback != NULL; }

/* A crash in a callback: its frame keeps it, and the callback returns to C. */
void mori_c_catch(const char *site, char *text, size_t len) {
  if (frames == NULL) return;
  mori_here_t *here = mori_here();
  mori_c_callback *cb = here->callback;
  if (cb == NULL) return;
  mori_c_frame *f = cb->frame;
  here->callback = cb->up;
  f->crashed = true;
  f->site = site;
  f->text = text;
  f->len = len;
  f->depth = mori_calls.depth;
  mori_calls.depth = cb->depth;
  if (mori_locked()) mori_unlock();
  longjmp(cb->jump, 1);
}

void mori_c_no_wait(const char *site) {
  if (mori_c_in_callback()) mori_crash(site, "a callback from C cannot wait");
}
