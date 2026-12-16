# Benchmarks

Ports of the three CPU benchmarks in
[bddicken/languages](https://github.com/bddicken/languages), written as its original
("legacy") Python versions are: the input comes as command-line arguments and the result
is printed. Four more measure the runtime's own work, [below](#the-runtimes-own-work).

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

Wall-clock seconds on one Linux machine, the best of three, against CPython 3.14 running
the repository's Python versions, with `loops.py` changed to take the same sizes. Compare
the ratios rather than the numbers, which vary by about 5% from run to run. The first
column is from the M7 gate; the second is after lists and maps became persistent; the
third is after the evaluator was tuned, as described below. Python was timed again with
the third, so its column is from then.

| Benchmark   | Input                             | Mori at M7          | Persistent | Tuned | Python 3.14 |
| ----------- | --------------------------------- | ------------------- | ---------- | ----- | ----------- |
| fibonacci   | 37                                | 7.97                | 7.65       | 1.97  | 2.64        |
| loops       | 40, 100 × 100,000                 | 0.41                | 0.50       | 0.39  | 0.29        |
| loops       | 40, 1,000 × 10,000                | 20.48               | 0.53       | 0.41  | 0.29        |
| loops       | 40, 10,000 × 1,000                | not run             | 0.64       | 0.52  | 0.27        |
| levenshtein | the first 60 words of `input.txt` | 0.92                | 1.05       | 0.59  | 0.49        |
| levenshtein | all 88 words of `input.txt`       | stopped after 100 s | 73.96      | 42.38 | 47.25       |

## What they show

- **Updates no longer copy the list.** A list is a persistent vector: reading or replacing
  an element walks about log32(n) nodes and copies only that path, and appending usually
  copies only a tail of at most 32 elements. A map keeps its entries in insertion order in
  such a vector and finds a key's position through a balanced tree, so a lookup or an
  update is O(log n). `loops` takes about the same time whatever the list's length, and
  levenshtein's full input, whose rows are 750 elements long, finishes.
- **Calls and arithmetic now match CPython's.** The evaluator was profiled with callgrind
  and tuned where the time went: a call builds its frame as an array literal with the
  arguments in it rather than through `Array.make`, reads a top-level function from a
  cell rather than a `Lazy.t`, and notes itself in the call stack as two ints rather than
  through the write barrier. A `return` in tail position is only its value, so it raises
  nothing. Operators call their code directly, with a path for two `Int`s first, and a
  condition is tested as an OCaml `bool`, so comparing makes no `Bool`. An `Int` that fits
  in 63 bits, as nearly all do, is an OCaml `int` rather than a boxed `int64`; the rest
  keep their 64 bits, so overflow is unchanged.
- **Updating a list in a loop is about 1.5 to 2 times slower than CPython's**, which
  changes its list in place. A third of `loops`' time is copying the path of each update.
  Updating in place when nothing else can see the list would close the gap, but needs to
  know that nothing does.
- **Taking turns costs little.** Since M8 every call and loop step counts towards the
  running process's slice, so a busy actor lets the others run. On fibonacci 37 that
  measured within 2% of the tuned column, inside the run-to-run noise.

## The runtime's own work

The M11 review measured four costs that a plain program never meets, each of which grew
with the size of something that should not have mattered. They take their sizes as
arguments, print what they did, and are timed from outside, as the others are.

- `supervise.mori N`: spawns `N` workers, then starts one supervisor over all of them.
- `search.mori LENGTH [SEARCHES]`: `SEARCHES` (2,000) calls of `any` over a list of
  `LENGTH` numbers, each matching at the first element.
- `monitor-churn.mori N`: one actor monitors another and cancels the monitor, `N` times.
- `retention.mori N`: `N` plugins each give back a one-megabyte string, which is dropped
  at once. It measures memory rather than time.

```sh
./_build/default/bin/main.exe run bench/supervise.mori 8000
./_build/default/bin/main.exe run bench/search.mori 100000 2000
./_build/default/bin/main.exe run bench/monitor-churn.mori 8000
/usr/bin/time -f '%M KiB' ./_build/default/bin/main.exe run bench/retention.mori 80
```

Wall-clock seconds, the best of three, on the machine above. The first column is the build
the review measured, `f7f175b`; the second is after its follow-ups. A program that does
nothing takes 0.007 s, so the second column is mostly start-up.

| Benchmark     | Input          | Before                 | After                 |
| ------------- | -------------- | ---------------------- | --------------------- |
| supervise     | 8,000          | 0.171                  | 0.019                 |
| search        | 100,000, 2,000 | 0.793                  | 0.009                 |
| monitor-churn | 8,000          | 0.098                  | 0.007                 |
| retention     | 80             | 0.36 s, 122.6 MiB peak | 0.36 s, 15.2 MiB peak |

- **Supervising** compared each child with every child before it, to drop a repeated one.
  One pass with a table of the children seen keeps the first of each, in order, as
  `RestForOne` needs.
- **Searching** copied the whole list into an array before looking at it. `any`, `all`,
  `find`, `contains` and `index_of` now walk the list in place and stop at their answer.
- **Cancelling a monitor** left it in the list of the actor it watched, so each new
  monitor was appended after every one made before. It now leaves the list, and a new one
  goes at the front.
- **A plugin's result** stayed reachable from the scheduler's records after its caller had
  it, through the plugin's root process, its actors and an outer plugin's members. The
  caller now takes the result, and the records keep only that it was taken.
