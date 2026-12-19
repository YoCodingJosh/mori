/* Environment variables and std/fs (D0063). A directory handle is a path and a flag,
   like Prims_caps' Dir. No file is touched until create, read or write. */

#include "mori.h"
#include "rt_internal.h"

#include <stdio.h>
#include <stdlib.h>
#include <sys/stat.h>

/* An embedded NUL must never select a different variable or file. */
static bool has_nul(mv s) { return memchr(mori_text(s), 0, mori_text_len(s)) != NULL; }

mv mori_p_vars_get(mv vars, mv name) {
  (void)vars;
  const char *value = has_nul(name) ? NULL : getenv(mori_text(name));
  return value ? mori_some(mori_string_new(value, strlen(value))) : mori_none();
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

/* FsError's constructors are NotFound(name) and Outside(name, dir), in that order. */
static mv not_found(mv name) { return mori_err(mori_con1(0, mori_shared(name))); }

static mv outside(mv name, mv path) {
  mv error = mori_make(MK_CON, 1, 2);
  MORI_FIELDS(error)[0] = mori_shared(name);
  MORI_FIELDS(error)[1] = mori_shared(path);
  return mori_err(error);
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
  bool ok = true;
  for (size_t i = 1; i <= n; i++) {
    if ((i < n && s[i] != '/') || s[i - 1] == '/') continue;
    char saved = s[i];
    s[i] = 0;
    if (stat(s, &st) != 0 && mkdir(s, 0755) != 0) {
      ok = false;
      break;
    }
    s[i] = saved;
  }
  free(s);
  return ok ? mori_ok(MORI_UNIT) : not_found(path);
}

static FILE *open_file(mv path, mv name, const char *mode) {
  if (has_nul(path) || has_nul(name)) return NULL;
  mori_buffer b = {0};
  mori_buffer_text(&b, path);
  if (b.len && b.data[b.len - 1] != '/') mori_buffer_add(&b, "/", 1);
  mori_buffer_text(&b, name);
  mori_buffer_add(&b, "", 1);
  FILE *f = fopen(b.data, mode);
  free(b.data);
  return f;
}

mv mori_p_dir_read(mv dir, mv name) {
  mv path = MORI_FIELDS(dir)[0];
  if (!inside(name)) return outside(name, path);
  FILE *f = open_file(path, name, "rb");
  if (!f) return not_found(name);
  mori_buffer b = {0};
  char buf[8192];
  size_t n;
  while ((n = fread(buf, 1, sizeof buf, f)) > 0) mori_buffer_add(&b, buf, n);
  bool ok = !ferror(f);
  if (fclose(f) != 0 || !ok) {
    free(b.data);
    return not_found(name);
  }
  return mori_ok(mori_buffer_string(&b));
}

mv mori_p_dir_write(mv dir, mv name, mv text) {
  mv path = writable_path(dir);
  if (!inside(name)) return outside(name, path);
  FILE *f = open_file(path, name, "wb");
  if (!f) return not_found(name);
  size_t n = fwrite(mori_text(text), 1, mori_text_len(text), f);
  if (fclose(f) != 0 || n != mori_text_len(text)) return not_found(name);
  return mori_ok(MORI_UNIT);
}
