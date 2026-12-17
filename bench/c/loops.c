// loops.mori in plain C, for the M14 benchmark gate: OUTER times, INNER updates of one
// element of an array, plus a random offset.

#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>

int main(int argc, char **argv) {
  if (argc < 2) {
    fprintf(stderr, "error: give a number\n");
    return 1;
  }
  int64_t u = strtoll(argv[1], NULL, 10);
  int64_t outer = argc > 2 ? strtoll(argv[2], NULL, 10) : 10000;
  int64_t inner = argc > 3 ? strtoll(argv[3], NULL, 10) : 100000;
  srand((unsigned)time(NULL));
  int64_t r = rand() % outer;
  int64_t *a = calloc((size_t)outer, sizeof *a);
  for (int64_t i = 0; i < outer; i++) {
    for (int64_t j = 0; j < inner; j++) a[i] += j % u;
    a[i] += r;
  }
  printf("%" PRId64 "\n", a[r]);
  free(a);
  return 0;
}
