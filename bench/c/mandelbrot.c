/* bench/mandelbrot.mori in C: the same loops, `int64_t` for `Int` and `double` for `Float`. */
#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>

static int64_t steps(double cr, double ci, int64_t limit) {
  double x = 0.0, y = 0.0;
  for (int64_t i = 0; i < limit; i++) {
    double xx = x * x, yy = y * y;
    if (xx + yy > 4.0) return i;
    y = 2.0 * x * y + ci;
    x = xx - yy + cr;
  }
  return limit;
}

int main(int argc, char **argv) {
  if (argc < 2) return 1;
  int64_t size = atoll(argv[1]), total = 0;
  double scale = 2.0 / (double)size;
  for (int64_t i = 0; i < size; i++)
    for (int64_t j = 0; j < size; j++)
      total += steps((double)i * scale - 1.5, (double)j * scale - 1.0, 200);
  printf("%" PRId64 "\n", total);
}
