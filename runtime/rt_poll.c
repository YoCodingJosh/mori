/* Sockets and the poller (D0092, M18). A socket is non-blocking, and held by the life of the
   process that opened or accepted it; that life's end closes it. An operation that would block
   parks only its process on a wait (rt_proc.c), which the poller settles once the socket is
   ready, or a timer once its deadline passes, whichever comes first.

   The poller is epoll on Linux and kqueue on macOS and the BSDs. A wait arms its socket for
   one event, so a socket nobody waits on wakes nobody. The scheduler asks it, without waiting,
   before each choice of what runs next, and waits in it when nothing else can run. */

#include "rt_internal.h"

#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdlib.h>
#include <unistd.h>

#if defined(__linux__)
#include <sys/epoll.h>
#define MORI_EPOLL 1
#else
#include <sys/event.h>
#include <sys/time.h>
#endif

struct mori_socket {
  int fd;
  bool closed;
  struct mori_socket *next; /* in its holder's list */
  mori_socket **held;       /* that list, so closing can leave it */
  mori_wait *wait;          /* the operation parked on it, if one is */
  bool writing;
  bool added; /* epoll knows its descriptor */
};

static int poller = -1;
static uint32_t waiting; /* sockets with a wait on them */

static void open_poller(void) {
  if (poller >= 0) return;
  /* Writing to a socket whose other end has closed raises SIGPIPE, which would end the whole
     program; ignored, the write fails with EPIPE, which ends only that exchange. */
  signal(SIGPIPE, SIG_IGN);
#ifdef MORI_EPOLL
  poller = epoll_create1(EPOLL_CLOEXEC);
#else
  poller = kqueue();
  if (poller >= 0) fcntl(poller, F_SETFD, FD_CLOEXEC);
#endif
  if (poller < 0) mori_crash(NULL, "the system has no poller for sockets");
}

/* {1 Holding} */

mori_socket *mori_socket_hold(int fd, mori_proc *holder) {
  open_poller();
  int flags = fcntl(fd, F_GETFL);
  if (flags >= 0) fcntl(fd, F_SETFL, flags | O_NONBLOCK);
  fcntl(fd, F_SETFD, FD_CLOEXEC);
  mori_socket *s = calloc(1, sizeof *s);
  if (s == NULL) mori_crash(NULL, "out of memory");
  s->fd = fd;
  s->held = mori_proc_sockets(holder);
  s->next = *s->held;
  *s->held = s;
  return s;
}

int mori_socket_fd(const mori_socket *s) { return s->fd; }
bool mori_socket_closed(const mori_socket *s) { return s->closed; }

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
  s->wait = NULL;
  waiting--;
  if (settle) mori_wait_settle(w, MORI_READY);
}

void mori_socket_close(mori_socket *s) {
  if (s->closed) return;
  s->closed = true;
  leave_holder(s);
  close(s->fd);
  unwait(s, true);
}

void mori_socket_free(mori_socket *s) {
  if (s == NULL) return;
  mori_socket_close(s);
  free(s);
}

/* The life holding them has ended, so whatever waited on them is gone with it. */
void mori_sockets_end(mori_socket **held) {
  while (*held != NULL) {
    mori_socket *s = *held;
    *held = s->next;
    s->held = NULL;
    unwait(s, false);
    s->closed = true;
    close(s->fd);
    free(s);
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
  struct kevent ev;
  EV_SET(&ev, s->fd, writing ? EVFILT_WRITE : EVFILT_READ, EV_ADD | EV_ONESHOT, 0, 0, s);
  if (kevent(poller, &ev, 1, NULL, 0, NULL) != 0) return false;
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
  struct kevent ev;
  EV_SET(&ev, s->fd, writing ? EVFILT_WRITE : EVFILT_READ, EV_DELETE, 0, 0, s);
  kevent(poller, &ev, 1, NULL, 0, NULL);
#endif
}

int mori_socket_wait(mori_socket *s, bool writing, int64_t deadline) {
  if (s->closed) return MORI_READY;
  if (s->wait != NULL) mori_crash(NULL, "two processes wait on one socket");
  /* A descriptor the poller refuses is ready as far as waiting goes: the operation that
     follows says what is wrong with it. */
  if (!arm(s, writing)) return MORI_READY;
  mori_wait w;
  mori_wait_begin(&w);
  s->wait = &w;
  s->writing = writing;
  waiting++;
  int outcome = mori_wait_park(&w, deadline);
  if (s->wait == &w) {
    unwait(s, false);
    disarm(s, writing);
  }
  return outcome;
}

/* {1 Polling} */

bool mori_poll_waiting(void) { return waiting > 0; }

void mori_poll(int64_t timeout) {
  enum { BATCH = 64 };
#ifdef MORI_EPOLL
  struct epoll_event events[BATCH];
  /* epoll counts milliseconds: round up, so a wait for a timer never ends just before it. */
  int ms = timeout < 0 ? -1 : (int)((timeout + 999999) / 1000000);
  if (timeout > INT64_C(86400000000000)) ms = 86400000;
  int n = epoll_wait(poller, events, BATCH, ms);
  for (int i = 0; i < n; i++) unwait(events[i].data.ptr, true);
#else
  struct kevent events[BATCH];
  struct timespec span = {.tv_sec = timeout / 1000000000, .tv_nsec = timeout % 1000000000};
  int n = kevent(poller, NULL, 0, events, BATCH, timeout < 0 ? NULL : &span);
  for (int i = 0; i < n; i++) unwait(events[i].udata, true);
#endif
  if (n < 0 && errno != EINTR) mori_crash(NULL, "the poller failed");
}
