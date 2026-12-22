/* bench/matmul.mori in C: the same loops over rows allocated one by one. */
#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>

static double **matrix(int64_t size) {
  double **rows = malloc((size_t)size * sizeof *rows);
  if (rows == NULL) exit(1);
  for (int64_t i = 0; i < size; i++) {
    rows[i] = calloc((size_t)size, sizeof **rows);
    if (rows[i] == NULL) exit(1);
  }
  return rows;
}

int main(int argc, char **argv) {
  if (argc < 2) return 1;
  int64_t size = atoll(argv[1]);
  double **a = matrix(size), **b = matrix(size), **c = matrix(size);
  for (int64_t i = 0; i < size; i++) {
    for (int64_t j = 0; j < size; j++) {
      a[i][j] = (double)(i * j % 7);
      b[i][j] = (double)(i + j) * 0.5;
    }
  }
  for (int64_t i = 0; i < size; i++) {
    for (int64_t j = 0; j < size; j++) {
      double sum = 0.0;
      for (int64_t k = 0; k < size; k++) sum += a[i][k] * b[k][j];
      c[i][j] = sum;
    }
  }
  double trace = 0.0;
  for (int64_t i = 0; i < size; i++) trace += c[i][i];
  printf("%.1f\n", trace);
}
