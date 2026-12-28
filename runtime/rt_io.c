/* Copyright 2026 Josh Kennedy
   SPDX-License-Identifier: Apache-2.0 */

/* Environment variables and std/fs (D0063). A directory handle is a path and a flag,
   like Prims_caps' Dir. No file is touched until create, read or write. */

#include "mori.h"
#include "rt_beneath.h"
#include "rt_internal.h"

#include <errno.h>
#include <fcntl.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

/* What the system's message for `e` says, as a clause: "connection refused". From malloc. */
char *mori_system_reason(int e) {
  char *text = strdup(strerror(e));
  if (text == NULL) mori_crash(NULL, "out of memory");
  if (text[0] >= 'A' && text[0] <= 'Z') text[0] = (char)(text[0] - 'A' + 'a');
  return text;
}

/* An embedded NUL must never select a different variable or file. */
static bool has_nul(mv s) { return memchr(mori_text(s), 0, mori_text_len(s)) != NULL; }

mv mori_p_vars_get(mv vars, mv name) {
  (void)vars;
  const char *value = has_nul(name) ? NULL : getenv(mori_text(name));
  return value ? mori_text_from(value, strlen(value)) : MORI_NOTHING;
}

static mv directory(mv path, bool writable) {
  mv dir = mori_make(MK_RECORD, 0, 2);
  MORI_FIELDS(dir)[0] = mori_shared(path);
  MORI_FIELDS(dir)[1] = MORI_BOOL(writable);
  return dir;
}

mv mori_p_fs_dir(mv fs, mv path) {
  (void)fs;
  return directory(path, true);
}

mv mori_p_dir_read_only(mv dir) { return directory(MORI_FIELDS(dir)[0], false); }

/* Only Dir[ReadWrite] has create and write, so a read-only handle here is a compiler bug. */
static mv writable_path(mv dir) {
  if (MORI_FIELDS(dir)[1] != MORI_TRUE) mori_wrong("a writable directory", dir);
  return MORI_FIELDS(dir)[0];
}

/* FsError's constructors are NotFound(name), Outside(name, dir) and Failed(name, why), in that
   order. */
static mv not_found(mv name) { return mori_err(mori_con1(0, mori_shared(name))); }

static mv outside(mv name, mv path) {
  mv error = mori_make(MK_CON, 1, 2);
  MORI_FIELDS(error)[0] = mori_shared(name);
  MORI_FIELDS(error)[1] = mori_shared(path);
  return mori_err(error);
}

static mv failed(mv name, const char *why) {
  mv error = mori_make(MK_CON, 2, 2);
  MORI_FIELDS(error)[0] = mori_shared(name);
  MORI_FIELDS(error)[1] = mori_string_new(why, strlen(why));
  return mori_err(error);
}

/* Why the system would not use `name`, from its error `e` (D0161). */
static mv refused(mv name, int e) {
  if (e == ENOENT) return not_found(name);
  char *why = mori_system_reason(e);
  mv error = failed(name, why);
  free(why);
  return error;
}

/* Like Prims_caps.inside, check every prefix before doing I/O. An absolute path or any
   climb above the directory fails even if the rest of the path leads back inside. */
static bool inside(mv name) {
  const char *s = mori_text(name);
  size_t len = mori_text_len(name), depth = 0;
  if (len && *s == '/') return false;
  for (size_t i = 0; i < len;) {
    size_t start = i;
    while (i < len && s[i] != '/') i++;
    size_t n = i - start;
    i++;
    if (n == 0 || (n == 1 && s[start] == '.')) continue;
    if (n == 2 && s[start] == '.' && s[start + 1] == '.') {
      if (depth == 0) return false;
      depth--;
    } else depth++;
  }
  return true;
}

/* Visit parents first. The copy lets each prefix serve as a C string in turn. */
mv mori_p_dir_create(mv dir) {
  mv path = writable_path(dir);
  if (has_nul(path)) return not_found(path);
  size_t n = mori_text_len(path);
  char *s = mori_grow(NULL, n + 1);
  memcpy(s, mori_text(path), n + 1);
  struct stat st;
  int error = 0;
  for (size_t i = 1; i <= n; i++) {
    if ((i < n && s[i] != '/') || s[i - 1] == '/') continue;
    char saved = s[i];
    s[i] = 0;
    if (stat(s, &st) == 0) error = S_ISDIR(st.st_mode) ? 0 : ENOTDIR;
    else if (mkdir(s, 0755) != 0) error = errno;
    if (error != 0) break;
    s[i] = saved;
  }
  free(s);
  return error == 0 ? mori_ok(MORI_UNIT) : refused(path, error);
}

/* A file's descriptor, or -1 with why not in errno. No file has a NUL in its name. */
static int open_file(mv path, mv name, int flags) {
  if (has_nul(path) || has_nul(name)) {
    errno = ENOENT;
    return -1;
  }
  return mori_open_beneath(mori_text(path), mori_text(name), flags);
}

/* Why `name` in the directory `path` did not open. A link that leads outside is refused as a name
   that does is (D0164). */
static mv unopened(mv name, mv path) {
  return errno == EXDEV ? outside(name, path) : refused(name, errno);
}

/* The whole file `name`, for `b`, or false with the answer to give instead in `*answer`. */
static bool read_file(mv dir, mv name, mori_buffer *b, mv *answer) {
  mv path = MORI_FIELDS(dir)[0];
  if (!inside(name)) {
    *answer = outside(name, path);
    return false;
  }
  int fd = open_file(path, name, O_RDONLY);
  if (fd < 0) {
    *answer = unopened(name, path);
    return false;
  }
  char chunk[8192];
  int error = 0;
  for (;;) {
    ssize_t n = read(fd, chunk, sizeof chunk);
    if (n > 0) mori_buffer_add(b, chunk, (size_t)n);
    else if (n == 0) break;
    else if (errno != EINTR) {
      error = errno;
      break;
    }
  }
  if (close(fd) != 0 && error == 0) error = errno;
  if (error == 0) return true;
  free(b->data);
  *answer = refused(name, error);
  return false;
}

mv mori_p_dir_read(mv dir, mv name) {
  mori_buffer b = {0};
  mv answer;
  if (!read_file(dir, name, &b, &answer)) return answer;
  if (!mori_valid_utf8(b.data, b.len)) {
    free(b.data);
    return failed(name, "it is not UTF-8 text");
  }
  return mori_ok(mori_buffer_string(&b));
}

mv mori_p_dir_read_bytes(mv dir, mv name) {
  mori_buffer b = {0};
  mv answer;
  if (!read_file(dir, name, &b, &answer)) return answer;
  mv bytes = mori_bytes_new(b.data, b.len);
  free(b.data);
  return mori_ok(bytes);
}

/* Puts all of `contents`, a String or Bytes, in the file. A write's failure may show only as the
   file closes. */
static mv put(mv dir, mv name, mv contents, int flags) {
  mv path = writable_path(dir);
  if (!inside(name)) return outside(name, path);
  int fd = open_file(path, name, O_WRONLY | O_CREAT | flags);
  if (fd < 0) return unopened(name, path);
  const char *at = mori_text(contents);
  size_t left = mori_text_len(contents);
  int error = 0;
  while (left > 0) {
    ssize_t n = write(fd, at, left);
    if (n >= 0) {
      at += n;
      left -= (size_t)n;
    } else if (errno != EINTR) {
      error = errno;
      break;
    }
  }
  if (close(fd) != 0 && error == 0) error = errno;
  return error == 0 ? mori_ok(MORI_UNIT) : refused(name, error);
}

mv mori_p_dir_write(mv dir, mv name, mv contents) { return put(dir, name, contents, O_TRUNC); }

mv mori_p_dir_append(mv dir, mv name, mv text) { return put(dir, name, text, O_APPEND); }

/* std/fs's Entry is its name and its kind, whose constructors are in mori_entry_kind's order. A
   name that is not text is repaired (D0170). */
mv mori_p_dir_list(mv dir, mv name) {
  mv path = MORI_FIELDS(dir)[0];
  if (!inside(name)) return outside(name, path);
  mori_entry *entries;
  size_t count;
  if (has_nul(path) || has_nul(name)) return not_found(name);
  if (mori_list_beneath(mori_text(path), mori_text(name), &entries, &count) != 0)
    return unopened(name, path);
  if (count > UINT32_MAX) mori_crash(NULL, "out of memory");
  mv list = mori_list_new((uint32_t)count);
  for (size_t i = 0; i < count; i++) {
    mv entry = mori_make(MK_RECORD, 0, 2);
    MORI_FIELDS(entry)[0] = mori_text_from(entries[i].name, strlen(entries[i].name));
    MORI_FIELDS(entry)[1] = mori_nullary((uint16_t)entries[i].kind);
    MORI_FIELDS(list)[i] = entry;
  }
  mori_free_entries(entries, count);
  return mori_ok(list);
}
