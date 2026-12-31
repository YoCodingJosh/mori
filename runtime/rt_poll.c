/* Copyright 2026 Josh Kennedy
   SPDX-License-Identifier: Apache-2.0 */

/* Sockets and the poller (D0092, M18). A socket is non-blocking, and held by the life of the
   process that opened or accepted it; that life's end closes it. An operation that would block
   parks only its process on a wait (rt_proc.c), which the poller settles once the socket is
   ready, or a timer once its deadline passes, whichever comes first.

   The poller is epoll on Linux and kqueue on macOS and the BSDs. A wait arms its socket for
   one event, so a socket nobody waits on wakes nobody. The scheduler asks it, without waiting,
   before each choice of what runs next, and the thread keeping time waits in it, for sockets
   and the next timer, when it has nothing else to run (rt_sched.c). */

#include "rt_internal.h"

#include <errno.h>
#include <fcntl.h>
#include <stdlib.h>
#include <unistd.h>

#if defined(__linux__)
#include <sys/epoll.h>
#include <sys/eventfd.h>
#define MORI_EPOLL 1
#else
#include <sys/event.h>
#include <sys/time.h>
#endif

struct mori_socket {
  int fd;
  bool closed;
  bool added; /* epoll knows its descriptor */
  bool copied; /* a private copy of standard input */
  struct mori_socket *next; /* in its holder's list, or among those freed during a poll */
  mori_socket **held;       /* that list, so closing can leave it */
  mori_wait *wait;          /* the operation parked on it, if one is */
  mori_socket *next_reader; /* other processes parked on the same input */
};

/* The poller, and the descriptor that ends a wait in it early: an eventfd on Linux, and a
   pipe's end elsewhere. Everything here is guarded by the runtime's lock (rt_sched.c). A thread
   waiting in the poller lets go of it, so the sockets freed meanwhile wait until it is done:
   an event it got may name one. */
static int poller = -1;
static uint32_t waiting; /* sockets with a wait on them: atomic, read without the lock */
static int wake_fd = -1;
#ifndef MORI_EPOLL
static int wake_write = -1;
#endif
static bool wake_sent, blocked;
static mori_socket *freed; /* while a thread is blocked in the poller */
static mori_socket *readers;

#ifndef MORI_EPOLL
/* On Darwin a zero timespec can still put the thread to sleep. kevent64 has
   an explicit immediate mode. Use the same event format for the whole queue,
   including changes to its watches and the wake pipe. */
#ifdef __APPLE__
typedef struct kevent64_s poll_event;
#else
typedef struct kevent poll_event;
#endif

static int watch(int fd, int filter, int flags, mori_socket *s) {
  poll_event ev;
#ifdef __APPLE__
  EV_SET64(&ev, fd, filter, flags, 0, 0, (uintptr_t)s, 0, 0);
  return kevent64(poller, &ev, 1, NULL, 0, 0, NULL);
#else
  EV_SET(&ev, fd, filter, flags, 0, 0, s);
  return kevent(poller, &ev, 1, NULL, 0, NULL);
#endif
}
#endif

static void open_poller(void) {
  if (poller >= 0) return;
#ifdef MORI_EPOLL
  poller = epoll_create1(EPOLL_CLOEXEC);
  wake_fd = eventfd(0, EFD_CLOEXEC | EFD_NONBLOCK);
  if (poller >= 0 && wake_fd >= 0) {
    struct epoll_event ev = {.events = EPOLLIN, .data.ptr = NULL};
    if (epoll_ctl(poller, EPOLL_CTL_ADD, wake_fd, &ev) != 0) wake_fd = -1;
  }
  if (wake_fd < 0) poller = -1;
#else
  poller = kqueue();
  int ends[2];
  if (poller >= 0 && pipe(ends) == 0) {
    fcntl(poller, F_SETFD, FD_CLOEXEC);
    for (int i = 0; i < 2; i++) {
      fcntl(ends[i], F_SETFD, FD_CLOEXEC);
      fcntl(ends[i], F_SETFL, O_NONBLOCK);
    }
    wake_fd = ends[0];
    wake_write = ends[1];
    if (watch(wake_fd, EVFILT_READ, EV_ADD, NULL) != 0) poller = -1;
  } else poller = -1;
#endif
  if (poller < 0) mori_crash(NULL, "the system has no poller for sockets");
}

/* Ends the wait of the thread blocked in the poller, now or as soon as it waits. */
void mori_poll_wake(void) {
  if (poller < 0 || wake_sent) return;
  wake_sent = true;
#ifdef MORI_EPOLL
  uint64_t one = 1;
  if (write(wake_fd, &one, sizeof one) < 0) wake_sent = false;
#else
  char one = 1;
  if (write(wake_write, &one, 1) < 0) wake_sent = false;
#endif
}

/* Only the blocked thread takes the wake, which is for it: a thread asking without waiting
   leaves it, so the eventfd stays readable until the blocked one sees it. */
static void woken(void) {
  wake_sent = false;
  uint64_t count;
  if (read(wake_fd, &count, sizeof count) < 0) return;
}

/* {1 Holding} */

/* `fd` as it is, held by `holder`'s life. Needs the lock held. */
static mori_socket *hold(int fd, mori_proc *holder) {
  open_poller();
  mori_socket *s = calloc(1, sizeof *s);
  if (s == NULL) mori_crash(NULL, "out of memory");
  s->fd = fd;
  s->held = mori_proc_sockets(holder);
  s->next = *s->held;
  *s->held = s;
  return s;
}

mori_socket *mori_socket_hold(int fd, mori_proc *holder) {
  bool took = mori_lock_once();
  /* Writing to a socket whose other end has closed raises SIGPIPE, which would end the whole
     program; ignored, the write fails with EPIPE, which ends only that exchange. */
  mori_ignore_sigpipe();
  int flags = fcntl(fd, F_GETFL);
  if (flags >= 0) fcntl(fd, F_SETFL, flags | O_NONBLOCK);
  fcntl(fd, F_SETFD, FD_CLOEXEC);
  mori_socket *s = hold(fd, holder);
  mori_unlock_if(took);
  return s;
}

int mori_socket_fd(const mori_socket *s) { return s->fd; }

bool mori_socket_closed(const mori_socket *s) {
  bool took = mori_lock_once();
  bool closed = s->closed;
  mori_unlock_if(took);
  return closed;
}

static void leave_holder(mori_socket *s) {
  if (s->held == NULL) return;
  for (mori_socket **at = s->held; *at != NULL; at = &(*at)->next)
    if (*at == s) {
      *at = s->next;
      break;
    }
  s->held = NULL;
  s->next = NULL;
}

/* Forgets the wait on `s`, settling it as ready when `settle`. */
static void unwait(mori_socket *s, bool settle) {
  mori_wait *w = s->wait;
  if (w == NULL) return;
  if (s->copied) {
    mori_socket **at = &readers;
    while (*at != s) at = &(*at)->next_reader;
    *at = s->next_reader;
  }
  s->wait = NULL;
  __atomic_fetch_sub(&waiting, 1, __ATOMIC_RELAXED);
  if (settle) mori_wait_settle(w, MORI_READY);
}

/* epoll watches the open file rather than the descriptor, so where another descriptor keeps the file
   open, closing this one would leave a watch that names a record about to be freed. */
static void close_fd(mori_socket *s) {
#ifdef MORI_EPOLL
  if (s->copied && s->added) epoll_ctl(poller, EPOLL_CTL_DEL, s->fd, NULL);
#endif
  s->closed = true;
  close(s->fd);
}

static void close_socket(mori_socket *s) {
  if (s->closed) return;
  leave_holder(s);
  close_fd(s);
  unwait(s, true);
}

void mori_socket_close(mori_socket *s) {
  bool took = mori_lock_once();
  close_socket(s);
  mori_unlock_if(took);
}

static void free_socket(mori_socket *s) {
  if (blocked) {
    s->next = freed;
    freed = s;
  } else free(s);
}

void mori_socket_free(mori_socket *s) {
  if (s == NULL) return;
  bool took = mori_lock_once();
  close_socket(s);
  free_socket(s);
  mori_unlock_if(took);
}

/* The life holding them has ended, so whatever waited on them is gone with it. */
void mori_sockets_end(mori_socket **held) {
  while (*held != NULL) {
    mori_socket *s = *held;
    *held = s->next;
    s->held = NULL;
    unwait(s, false);
    close_fd(s);
    free_socket(s);
  }
}

/* {1 Waiting} */

/* Arms the poller for one event on `s`. */
static bool arm(mori_socket *s, bool writing) {
#ifdef MORI_EPOLL
  struct epoll_event ev = {.events = (writing ? EPOLLOUT : EPOLLIN) | EPOLLONESHOT, .data.ptr = s};
  int op = s->added ? EPOLL_CTL_MOD : EPOLL_CTL_ADD;
  if (epoll_ctl(poller, op, s->fd, &ev) != 0) return false;
  s->added = true;
#else
  if (watch(s->fd, writing ? EVFILT_WRITE : EVFILT_READ, EV_ADD | EV_ONESHOT, s) != 0)
    return false;
#endif
  return true;
}

/* Takes back an event that never came, when the wait for it timed out. */
static void disarm(mori_socket *s, bool writing) {
#ifdef MORI_EPOLL
  (void)writing;
  struct epoll_event ev = {.events = 0, .data.ptr = s};
  epoll_ctl(poller, EPOLL_CTL_MOD, s->fd, &ev);
#else
  watch(s->fd, writing ? EVFILT_WRITE : EVFILT_READ, EV_DELETE, s);
#endif
}

/* Parks until the event `s` is armed for, or `deadline`. An event that comes after its wait has
   gone settles nothing; one for a later wait on the same socket settles it early, and that
   operation finds it would block and waits again. Needs the lock held. */
static int park(mori_socket *s, bool writing, int64_t deadline) {
  mori_wait w;
  mori_wait_begin(&w);
  s->wait = &w;
  __atomic_fetch_add(&waiting, 1, __ATOMIC_RELAXED);
  mori_sched_poke();
  int outcome = mori_wait_park(&w, deadline);
  if (s->wait == &w) {
    unwait(s, false);
    disarm(s, writing);
  }
  return outcome;
}

int mori_socket_wait(mori_socket *s, bool writing, int64_t deadline) {
  if (!mori_locked()) mori_output_send();
  bool took = mori_lock_once();
  int outcome = MORI_READY;
  /* A descriptor the poller refuses is ready as far as waiting goes: the operation that
     follows says what is wrong with it. */
  if (!s->closed) {
    if (s->wait != NULL) mori_crash(NULL, "two processes wait on one socket");
    if (arm(s, writing)) outcome = park(s, writing, deadline);
  }
  mori_unlock_if(took);
  return outcome;
}

/* Reading one descriptor can drain every copy. A single read can contain
   several lines, so all the other readers must check the buffer again,
   even those whose events the poller has yet to collect. */
void mori_input_wake(void) {
  while (readers != NULL) unwait(readers, true);
}

/* Each wait has a copy of the descriptor, so several processes can wait at once, and the end of one
   closes only its own. `fd` stays blocking: other programs may share it, as a shell does.
   The caller holds the runtime lock from checking the buffer through parking. */
bool mori_input_wait(int fd) {
  int copy = fcntl(fd, F_DUPFD_CLOEXEC, 3);
  if (copy < 0) return false;
  mori_socket *s = hold(copy, mori_running());
  s->copied = true;
  bool watched = arm(s, false);
  if (watched) {
    s->next_reader = readers;
    readers = s;
    park(s, false, -1);
  }
  mori_socket_free(s);
  return watched;
}

/* {1 Polling} */

bool mori_poll_waiting(void) { return __atomic_load_n(&waiting, __ATOMIC_RELAXED) > 0; }

void mori_poll(int64_t timeout) {
  enum { BATCH = 64 };
  open_poller();
  bool blocks = timeout != 0;
  /* macOS refuses a wait of over three years. After a day the scheduler sees that nothing is due, and
     waits again. */
  const int64_t day = INT64_C(86400000000000);
  if (timeout > day) timeout = day;
  if (blocks) {
    blocked = true;
    mori_unlock();
  }
#ifdef MORI_EPOLL
  struct epoll_event events[BATCH];
  /* epoll counts milliseconds: round up, so a wait for a timer never ends just before it. */
  int ms = timeout < 0 ? -1 : (int)((timeout + 999999) / 1000000);
  int n = epoll_wait(poller, events, BATCH, ms);
  int error = errno;
  if (blocks) mori_lock();
  for (int i = 0; i < n; i++)
    if (events[i].data.ptr == NULL) {
      if (blocks) woken();
    } else unwait(events[i].data.ptr, true);
#else
  poll_event events[BATCH];
  struct timespec span = {.tv_sec = timeout / 1000000000, .tv_nsec = timeout % 1000000000};
#ifdef __APPLE__
  int n = kevent64(poller, NULL, 0, events, BATCH, blocks ? 0 : KEVENT_FLAG_IMMEDIATE,
                   timeout > 0 ? &span : NULL);
#else
  int n = kevent(poller, NULL, 0, events, BATCH, timeout < 0 ? NULL : &span);
#endif
  int error = errno;
  if (blocks) mori_lock();
  for (int i = 0; i < n; i++) {
    mori_socket *s = (mori_socket *)(uintptr_t)events[i].udata;
    if (s == NULL) {
      if (blocks) woken();
    } else unwait(s, true);
  }
#endif
  if (blocks) {
    blocked = false;
    while (freed != NULL) {
      mori_socket *s = freed;
      freed = s->next;
      free(s);
    }
  }
  if (n < 0 && error != EINTR) mori_crash(NULL, "the poller failed");
}
