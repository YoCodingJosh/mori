// trees.mori in plain C, with a malloc and a free for each node.

#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>

typedef struct tree {
  struct tree *left, *right;
} tree;

static tree *make(int64_t depth) {
  tree *t = malloc(sizeof *t);
  if (t == NULL) abort();
  t->left = depth == 0 ? NULL : make(depth - 1);
  t->right = depth == 0 ? NULL : make(depth - 1);
  return t;
}

static int64_t count(const tree *t) {
  return t == NULL ? 0 : 1 + count(t->left) + count(t->right);
}

static void release(tree *t) {
  if (t == NULL) return;
  release(t->left);
  release(t->right);
  free(t);
}

int main(int argc, char **argv) {
  if (argc < 3) {
    fprintf(stderr, "error: give the number of trees and their depth\n");
    return 1;
  }
  int64_t trees = strtoll(argv[1], NULL, 10);
  int64_t depth = strtoll(argv[2], NULL, 10);
  int64_t total = 0;
  for (int64_t i = 0; i < trees; i++) {
    tree *t = make(depth);
    total += count(t);
    release(t);
  }
  printf("%" PRId64 "\n", total);
  return 0;
}
