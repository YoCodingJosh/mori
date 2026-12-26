#ifndef MORI_BENEATH_H
#define MORI_BENEATH_H

/* Opens `name`, relative to the directory at `root`, with open's `flags`, without leaving that
   directory: a symlink is followed while it stays inside (D0164). Gives the descriptor, or -1
   with the reason in errno, which is EXDEV when a link or `..` leads outside, whether or not
   anything is there. */
int mori_open_beneath(const char *root, const char *name, int flags);

#endif
