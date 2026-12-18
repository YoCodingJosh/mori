"""Update each element of a list INNER times, then add a random offset."""

import random
import sys


def main(u, outer=10_000, inner=100_000):
    if u == 0 or outer <= 0:
        sys.exit("error: give a nonzero divisor and a positive outer size")
    # Mori's remainder has the sign of the dividend, which is always nonnegative here.
    u = abs(u)
    r = random.randrange(outer)
    a = [0] * outer
    for i in range(outer):
        for j in range(inner):
            a[i] += j % u
        a[i] += r
    print(a[r])


if len(sys.argv) < 2:
    sys.exit("error: give a number")
main(*map(int, sys.argv[1:4]))
