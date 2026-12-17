// levenshtein.mori in plain C, for the M14 benchmark gate: the smallest edit distance
// between any two of the arguments, and how many pairs were compared.

#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static int64_t min(int64_t a, int64_t b) { return a < b ? a : b; }

static int64_t distance(const char *a, const char *b) {
  if (strlen(b) < strlen(a)) return distance(b, a);
  int64_t m = (int64_t)strlen(a);
  int64_t n = (int64_t)strlen(b);
  int64_t *prev = malloc((size_t)(m + 1) * sizeof *prev);
  int64_t *curr = malloc((size_t)(m + 1) * sizeof *curr);
  for (int64_t j = 0; j <= m; j++) prev[j] = j;
  for (int64_t i = 1; i <= n; i++) {
    curr[0] = i;
    for (int64_t j = 1; j <= m; j++) {
      int64_t cost = a[j - 1] == b[i - 1] ? 0 : 1;
      curr[j] = min(prev[j] + 1, min(curr[j - 1] + 1, prev[j - 1] + cost));
    }
    int64_t *row = prev;
    prev = curr;
    curr = row;
  }
  int64_t d = prev[m];
  free(prev);
  free(curr);
  return d;
}

int main(int argc, char **argv) {
  int64_t least = -1;
  int64_t times = 0;
  for (int i = 1; i < argc; i++) {
    for (int j = 1; j < argc; j++) {
      if (i != j) {
        int64_t d = distance(argv[i], argv[j]);
        if (least == -1 || d < least) least = d;
        times++;
      }
    }
  }
  printf("times: %" PRId64 "\n", times);
  printf("min_distance: %" PRId64 "\n", least);
  return 0;
}
