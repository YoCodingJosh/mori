"""Build full binary trees, one after another, and count each one's nodes."""

import sys


def make(depth):
    if depth == 0:
        return (None, None)
    return (make(depth - 1), make(depth - 1))


def count(tree):
    if tree is None:
        return 0
    left, right = tree
    return 1 + count(left) + count(right)


if len(sys.argv) < 3:
    sys.exit("error: give the number of trees and their depth")
trees, depth = map(int, sys.argv[1:3])
print(sum(count(make(depth)) for _ in range(trees)))
