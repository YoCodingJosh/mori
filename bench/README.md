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

Taken on 2026-12-13 at M7, against CPython 3.14 running the repository's Python versions,
with `loops.py` changed to take the same sizes. Times are wall-clock seconds on one
Linux machine, so compare the ratios rather than the numbers.

| Benchmark   | Input                             | Mori                | Python 3.14 |
| ----------- | --------------------------------- | ------------------- | ----------- |
| fibonacci   | 37                                | 7.97                | 2.58        |
| loops       | 40, 100 × 100,000                 | 0.41                | 0.30        |
| loops       | 40, 1,000 × 10,000                | 20.48               | 0.29        |
| levenshtein | the first 60 words of `input.txt` | 0.92                | 0.50        |
| levenshtein | all 88 words of `input.txt`       | stopped after 100 s | 44.63       |

## What they show

- **Updating a list element copies the list.** Both `loops` runs make 10⁷ updates, but
  the run over a 1,000-element list is 50 times slower than the one over 100 elements:
  `xs[i] = v` lowers to `List.set`, which copies the array. levenshtein's words in
  `input.txt` run to 750 characters, so each row update copies 750 elements and the full
  input does not finish. `xs.append(v)` and `Map.set` copy too, and a `Map` finds a key
  by a linear scan, so building a list or a map in a loop is quadratic. The corpus's
  inputs are small enough not to notice.
- **Calls and arithmetic are about 3 times slower than CPython's.** Likely causes: every
  `Int` is a boxed `int64` inside a boxed constructor, `return` raises an OCaml
  exception, and each call allocates a fresh array for its locals.
