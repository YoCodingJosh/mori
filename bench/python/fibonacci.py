"""Sum the Fibonacci numbers below the given index, each by naive recursion."""

import sys


def fibonacci(n):
    if n == 0:
        return 0
    if n == 1:
        return 1
    return fibonacci(n - 1) + fibonacci(n - 2)


def main(n):
    total = 0
    for i in range(1, n):
        total += fibonacci(i)
    print(total)


if len(sys.argv) < 2:
    sys.exit("error: give a number")
main(int(sys.argv[1]))
