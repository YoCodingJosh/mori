/* bench/nbody.mori in C: the same steps, with the bodies in an array and changed in place. */
#include <inttypes.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>

typedef struct { double x, y, z, vx, vy, vz, mass; } body;

int main(int argc, char **argv) {
  if (argc < 2) return 1;
  int64_t steps = atoll(argv[1]);
  body bodies[5];
  for (int i = 0; i < 5; i++) {
    double f = i;
    bodies[i] = (body){f * 1.5, f * 0.7 + 1.0, 0.3 * f, 0.01 * f, 0.02, 0.0, 1.0 + f};
  }
  const double dt = 0.001;
  for (int64_t step = 0; step < steps; step++) {
    for (int i = 0; i < 5; i++) {
      for (int j = i + 1; j < 5; j++) {
        body *a = &bodies[i], *b = &bodies[j];
        double dx = a->x - b->x, dy = a->y - b->y, dz = a->z - b->z;
        double square = dx * dx + dy * dy + dz * dz + 0.01;
        double pull = dt / (square * sqrt(square));
        double on_a = b->mass * pull, on_b = a->mass * pull;
        a->vx -= dx * on_a;
        a->vy -= dy * on_a;
        a->vz -= dz * on_a;
        b->vx += dx * on_b;
        b->vy += dy * on_b;
        b->vz += dz * on_b;
      }
    }
    for (int i = 0; i < 5; i++) {
      body *b = &bodies[i];
      b->x += dt * b->vx;
      b->y += dt * b->vy;
      b->z += dt * b->vz;
    }
  }
  for (int i = 0; i < 5; i++) printf("%s%.6f", i ? " " : "", bodies[i].x);
  putchar('\n');
}
