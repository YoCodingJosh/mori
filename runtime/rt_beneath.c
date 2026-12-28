/* Copyright 2026 Josh Kennedy
   SPDX-License-Identifier: Apache-2.0 */

/* Opening a file, and listing a directory, without leaving another (D0164). It uses nothing else of the runtime, since
   the `mori` command compiles it too, for the interpreter (native/mori_files_stubs.c).

   The walk holds a descriptor for each directory from the root down to where it is. It opens each
   part of the name from the last one, never through a link, and `..` goes back to the one before.
   So what it looked at is what it uses, whatever is renamed or linked meanwhile. */

#ifndef _GNU_SOURCE
#define _GNU_SOURCE /* O_PATH */
#endif
#include "rt_beneath.h"

#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdbool.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

/* A directory to look names up in needs no permission to list it. */
#if defined(O_PATH)
#define SEARCH O_PATH
#elif defined(O_SEARCH)
#define SEARCH O_SEARCH
#else
#define SEARCH O_RDONLY
#endif

#ifndef PATH_MAX
#define PATH_MAX 4096
#endif

/* How many links one name may go through, as Linux has it. */
#define MAX_LINKS 40

typedef struct {
  int *fds; /* the root first */
  size_t depth, room;
} walk;

static bool enter(walk *w, int fd) {
  if (w->depth == w->room) {
    size_t room = w->room ? 2 * w->room : 8;
    int *fds = realloc(w->fds, room * sizeof *fds);
    if (fds == NULL) {
      close(fd);
      errno = ENOMEM;
      return false;
    }
    w->fds = fds;
    w->room = room;
  }
  w->fds[w->depth++] = fd;
  return true;
}

static int open_at(int dir, const char *part, int flags) {
  int fd;
  do fd = openat(dir, part, flags | O_CLOEXEC, 0666);
  while (fd < 0 && errno == EINTR);
  return fd;
}

/* What is left to walk once the link `part` in `dir` is followed: its text, then `rest`. NULL with
   EINVAL when it is no link, or EXDEV when its text is an absolute path. */
static char *follow(int dir, const char *part, const char *rest) {
  char text[PATH_MAX];
  ssize_t n = readlinkat(dir, part, text, sizeof text);
  if (n < 0) return NULL;
  if ((size_t)n == sizeof text) {
    errno = ENAMETOOLONG;
    return NULL;
  }
  if (n > 0 && text[0] == '/') {
    errno = EXDEV;
    return NULL;
  }
  size_t left = strlen(rest);
  char *joined = malloc((size_t)n + left + 1);
  if (joined == NULL) {
    errno = ENOMEM;
    return NULL;
  }
  memcpy(joined, text, (size_t)n);
  memcpy(joined + n, rest, left + 1);
  return joined;
}

/* Walks `*name`, which it replaces as it follows links, and opens what it ends at. */
static int walk_to(walk *w, char **name, int flags) {
  char *at = *name;
  if (*at == '/') {
    errno = EXDEV;
    return -1;
  }
  for (int links = 0;;) {
    while (*at == '/') at++;
    char *end = at + strcspn(at, "/");
    size_t len = (size_t)(end - at);
    int dir = w->fds[w->depth - 1];
    if (len == 0) return open_at(dir, ".", flags); /* the name ended at a directory */
    if (len == 1 && at[0] == '.') {
      at = end;
      continue;
    }
    if (len == 2 && at[0] == '.' && at[1] == '.') {
      if (w->depth == 1) {
        errno = EXDEV;
        return -1;
      }
      close(w->fds[--w->depth]);
      at = end;
      continue;
    }
    /* Only the last part may be a file, and not when a `/` comes after it. */
    bool last = *end == '\0';
    char *part = strndup(at, len);
    if (part == NULL) {
      errno = ENOMEM;
      return -1;
    }
    int fd = open_at(dir, part, (last ? flags : SEARCH | O_DIRECTORY) | O_NOFOLLOW);
    if (fd >= 0) {
      free(part);
      if (last) return fd;
      if (!enter(w, fd)) return -1;
      at = end;
      continue;
    }
    /* Systems differ in what they say of a link here, so see whether it is one. */
    int error = errno;
    char *next = NULL;
    if (error == ELOOP || error == ENOTDIR || error == EMLINK) {
      next = follow(dir, part, end);
      if (next == NULL && errno != EINVAL) error = errno;
      else if (next != NULL && ++links > MAX_LINKS) {
        free(next);
        next = NULL;
        error = ELOOP;
      }
    }
    free(part);
    if (next == NULL) {
      errno = error;
      return -1;
    }
    free(*name);
    *name = at = next;
  }
}

int mori_open_beneath(const char *root, const char *name, int flags) {
  walk w = {0};
  int fd = -1;
  int top = open_at(AT_FDCWD, *root ? root : ".", SEARCH | O_DIRECTORY);
  if (top < 0 || !enter(&w, top)) return -1;
  char *rest = strdup(name);
  if (rest == NULL) errno = ENOMEM;
  else fd = walk_to(&w, &rest, flags);
  int error = errno;
  free(rest);
  while (w.depth > 0) close(w.fds[--w.depth]);
  free(w.fds);
  errno = error;
  return fd;
}

/* The directory read says what most entries are. Some file systems leave it to a second call, and an
   entry gone by then is `Other`. */
static enum mori_entry_kind kind_of(int dir, const struct dirent *e) {
#ifdef DT_UNKNOWN
  switch (e->d_type) {
  case DT_REG: return MORI_ENTRY_FILE;
  case DT_DIR: return MORI_ENTRY_DIRECTORY;
  case DT_LNK: return MORI_ENTRY_SYMLINK;
  case DT_UNKNOWN: break;
  default: return MORI_ENTRY_OTHER;
  }
#endif
  struct stat st;
  if (fstatat(dir, e->d_name, &st, AT_SYMLINK_NOFOLLOW) != 0) return MORI_ENTRY_OTHER;
  return S_ISREG(st.st_mode)   ? MORI_ENTRY_FILE
         : S_ISDIR(st.st_mode) ? MORI_ENTRY_DIRECTORY
         : S_ISLNK(st.st_mode) ? MORI_ENTRY_SYMLINK
                               : MORI_ENTRY_OTHER;
}

static int by_name(const void *a, const void *b) {
  return strcmp(((const mori_entry *)a)->name, ((const mori_entry *)b)->name);
}

void mori_free_entries(mori_entry *entries, size_t count) {
  for (size_t i = 0; i < count; i++) free(entries[i].name);
  free(entries);
}

int mori_list_beneath(const char *root, const char *name, mori_entry **entries, size_t *count) {
  int fd = mori_open_beneath(root, name, O_RDONLY | O_DIRECTORY);
  if (fd < 0) return -1;
  DIR *dir = fdopendir(fd);
  if (dir == NULL) {
    int error = errno;
    close(fd);
    errno = error;
    return -1;
  }
  mori_entry *found = NULL;
  size_t n = 0, room = 0;
  int error = 0;
  for (;;) {
    errno = 0;
    struct dirent *e = readdir(dir);
    if (e == NULL) {
      error = errno;
      break;
    }
    if (strcmp(e->d_name, ".") == 0 || strcmp(e->d_name, "..") == 0) continue;
    if (n == room) {
      room = room ? 2 * room : 16;
      mori_entry *more = realloc(found, room * sizeof *more);
      if (more == NULL) {
        error = ENOMEM;
        break;
      }
      found = more;
    }
    found[n].kind = kind_of(fd, e);
    found[n].name = strdup(e->d_name);
    if (found[n].name == NULL) {
      error = ENOMEM;
      break;
    }
    n++;
  }
  closedir(dir);
  if (error != 0) {
    mori_free_entries(found, n);
    errno = error;
    return -1;
  }
  if (n > 1) qsort(found, n, sizeof *found, by_name);
  *entries = found;
  *count = n;
  return 0;
}
