# Benchmarks

Ports of the three CPU benchmarks in
[bddicken/languages](https://github.com/bddicken/languages), written as its original
("legacy") Python versions are: the input comes as command-line arguments and the result
is printed.

- `fibonacci.mori N`: the sum of `fibonacci(i)` for `1 <= i < N`, by naive recursion.
- `loops.mori U [OUTER] [INNER]`: `OUTER` times (10,000 by default), `INNER` updates
  (100,000) of one list element, plus a random offset. `Random` draws only strings, so the
  offset is made from a random string's bytes.
- `levenshtein.mori WORD...`: the least edit distance between any two words, and the
  number of pairs compared. The repository's `levenshtein/input.txt` holds the words.

test/cram/bench.t runs each on a small input so they keep working.

## Running

```sh
dune build --profile release
./_build/default/bin/main.exe run bench/fibonacci.mori 37
./_build/default/bin/main.exe run bench/loops.mori 40 1000 10000
./_build/default/bin/main.exe run bench/levenshtein.mori $(cat input.txt)
```

## Results

Wall-clock seconds on one Linux machine, against CPython 3.14 running the repository's
Python versions, with `loops.py` changed to take the same sizes. Compare the ratios rather
than the numbers. The M7 column is from the gate, when a list was an array that every
update copied; the next is after lists and maps became persistent (Pvec, Ptree, Vmap).

| Benchmark   | Input                             | Mori at M7          | Mori now | Python 3.14 |
| ----------- | --------------------------------- | ------------------- | -------- | ----------- |
| fibonacci   | 37                                | 7.97                | 7.65     | 2.58        |
| loops       | 40, 100 × 100,000                 | 0.41                | 0.50     | 0.30        |
| loops       | 40, 1,000 × 10,000                | 20.48               | 0.53     | 0.29        |
| loops       | 40, 10,000 × 1,000                | not run             | 0.64     | not run     |
| levenshtein | the first 60 words of `input.txt` | 0.92                | 1.05     | 0.50        |
| levenshtein | all 88 words of `input.txt`       | stopped after 100 s | 73.96    | 44.63       |

## What they show

- **Updates no longer copy.** A list is a persistent vector: reading or replacing an
  element walks about log32(n) nodes and copies only that path, and appending usually
  copies only a tail of at most 32 elements. A map keeps its entries in insertion order in
  such a vector and finds a key's position through a balanced tree, so a lookup or an
  update is O(log n). `loops` now takes the same time whatever the list's length, and
  levenshtein's full input, whose rows are 750 elements long, finishes. Small lists pay a
  little for the tree: the 100-element `loops` run is slower than when every update
  copied 100 elements.
- **Calls and arithmetic are about 3 times slower than CPython's.** Likely causes: every
  `Int` is a boxed `int64` inside a boxed constructor, `return` raises an OCaml
  exception, and each call allocates a fresh array for its locals.
