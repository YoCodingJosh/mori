/* Copyright 2026 Josh Kennedy
   SPDX-License-Identifier: Apache-2.0 */

#ifndef MORI_BENEATH_H
#define MORI_BENEATH_H

#include <stddef.h>

/* Opens `name`, relative to the directory at `root`, with open's `flags`, without leaving that
   directory: a symlink is followed while it stays inside (D0164). Gives the descriptor, or -1
   with the reason in errno, which is EXDEV when a link or `..` leads outside, whether or not
   anything is there. */
int mori_open_beneath(const char *root, const char *name, int flags);

/* What one name in a directory is, numbered as std/fs declares EntryKind (D0169). A link is a link,
   wherever it leads. */
enum mori_entry_kind { MORI_ENTRY_FILE, MORI_ENTRY_DIRECTORY, MORI_ENTRY_SYMLINK, MORI_ENTRY_OTHER };
typedef struct { char *name; enum mori_entry_kind kind; } mori_entry;

/* What the directory `name` holds, found from `root` as mori_open_beneath finds a file, in the order
   of the names' bytes and without `.` and `..`. Gives 0, or -1 with the reason in errno. The entries
   are the caller's, to give to mori_free_entries. */
int mori_list_beneath(const char *root, const char *name, mori_entry **entries, size_t *count);
void mori_free_entries(mori_entry *entries, size_t count);

#endif
