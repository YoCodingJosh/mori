// tak.mori in plain C.

#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>

static int64_t tak(int64_t x, int64_t y, int64_t z) {
  if (y >= x) return z;
  return tak(tak(x - 1, y, z), tak(y - 1, z, x), tak(z - 1, x, y));
}

int main(int argc, char **argv) {
  if (argc < 4) {
    fprintf(stderr, "error: give three numbers\n");
    return 1;
  }
  int64_t x = strtoll(argv[1], NULL, 10);
  int64_t y = strtoll(argv[2], NULL, 10);
  int64_t z = strtoll(argv[3], NULL, 10);
  printf("%" PRId64 "\n", tak(x, y, z));
  return 0;
}
