// fibonacci.mori in plain C, for the M14 benchmark gate: the sum of fibonacci(i) for i
// below the argument, each by naive recursion.

#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>

static int64_t fibonacci(int64_t n) {
  if (n == 0) return 0;
  if (n == 1) return 1;
  return fibonacci(n - 1) + fibonacci(n - 2);
}

int main(int argc, char **argv) {
  if (argc < 2) {
    fprintf(stderr, "error: give a number\n");
    return 1;
  }
  int64_t u = strtoll(argv[1], NULL, 10);
  int64_t r = 0;
  for (int64_t i = 1; i < u; i++) r += fibonacci(i);
  printf("%" PRId64 "\n", r);
  return 0;
}
