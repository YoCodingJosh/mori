"""Find the smallest edit distance over all ordered pairs of distinct indices."""

import sys


def distance(a, b):
    if len(b) < len(a):
        a, b = b, a
    m = len(a)
    prev = list(range(m + 1))
    curr = [0] * (m + 1)
    for i in range(1, len(b) + 1):
        curr[0] = i
        for j in range(1, m + 1):
            cost = 0 if a[j - 1] == b[i - 1] else 1
            curr[j] = min(prev[j] + 1, curr[j - 1] + 1, prev[j - 1] + cost)
        prev, curr = curr, prev
    return prev[m]


words = sys.argv[1:]
least = -1
times = 0
for i, a in enumerate(words):
    for j, b in enumerate(words):
        if i == j:
            continue
        d = distance(a, b)
        if least == -1 or d < least:
            least = d
        times += 1
print(f"times: {times}")
print(f"min_distance: {least}")
