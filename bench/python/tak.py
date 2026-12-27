"""Compute Takeuchi's function, by plain recursion."""

import sys


def tak(x, y, z):
    if y >= x:
        return z
    return tak(tak(x - 1, y, z), tak(y - 1, z, x), tak(z - 1, x, y))


if len(sys.argv) < 4:
    sys.exit("error: give three numbers")
print(tak(*map(int, sys.argv[1:4])))
