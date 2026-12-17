# Benchmarks

Ports of the three CPU benchmarks in
[bddicken/languages](https://github.com/bddicken/languages), written as its original
("legacy") Python versions are: the input comes as command-line arguments and the result
is printed. Four more measure [the runtime's own work](#the-runtimes-own-work).
The [macOS results](#macos-on-apple-silicon) cover both groups.

- `fibonacci.mori N`: the sum of `fibonacci(i)` for `1 <= i < N`, by naive recursion.
- `loops.mori U [OUTER] [INNER]`: `OUTER` times (10,000 by default), `INNER` updates
  (100,000) of one list element, plus a random offset. `Random` draws only strings, so the
  offset is made from a random string's bytes.
- `levenshtein.mori WORD...`: the least edit distance between any two words, and the
  number of pairs compared. Save the upstream
  [word list](https://raw.githubusercontent.com/bddicken/languages/main/levenshtein/input.txt)
  as `input.txt` for the command below.

test/cram/bench.t runs each on a small input so they keep working.

## Running

```sh
dune build --profile release
./_build/default/bin/main.exe run bench/fibonacci.mori 37
./_build/default/bin/main.exe run bench/loops.mori 40 1000 10000
./_build/default/bin/main.exe run bench/levenshtein.mori $(tr -s '[:space:]' '\n' < input.txt | head -n 60)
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

## Built with `mori build`

`bench/c/` holds a C version of each CPU benchmark, written as plainly as the Mori: the
same loops, `int64_t` for `Int`, and in levenshtein the swap of two rows that C would write
where the Mori assigns one to the other.
The M14 gate asks each built benchmark to run within 3× of its C version at `-O2`.

```sh
dune build --profile release
./_build/default/bin/main.exe build bench/fibonacci.mori   # writes ./fibonacci
cc -O2 -o fibonacci-c bench/c/fibonacci.c
./fibonacci 37 && ./fibonacci-c 37
```

Wall-clock seconds, the best of three, on the Linux machine above at M14 (`gcc` 16.2).
`mori build` compiles its C at `-O3` (D0095); the last column is the same program built
with `CFLAGS=-O2`, as M13 built it. The 60-word row is short enough that three runs vary
by a fifth, so it is the best of thirty, whose ratio over three such runs was 2.4 to
2.6×.

| Benchmark   | Input                             | C at `-O2` | `mori build` | Ratio | At `-O2` |
| ----------- | --------------------------------- | ---------- | ------------ | ----- | -------- |
| fibonacci   | 37                                | 0.037      | 0.055        | 1.5×  | 0.126    |
| loops       | 40, 100 × 100,000                 | 0.014      | 0.016        | 1.1×  | 0.016    |
| loops       | 40, 1,000 × 10,000                | 0.015      | 0.016        | 1.1×  | 0.015    |
| loops       | 40, 10,000 × 1,000                | 0.015      | 0.016        | 1.1×  | 0.015    |
| levenshtein | the first 60 words of `input.txt` | 0.0063     | 0.0153       | 2.4×  | 0.0155   |
| levenshtein | all 88 words of `input.txt`       | 0.359      | 0.792        | 2.2×  | 0.772    |

- **An `Int` is a plain integer in the C** (D0095), and a list of them is copied and freed
  without counting its elements; once a list is known to hold none, without even looking.
  Before that, fibonacci ran at 4.4× and levenshtein at 20×.
- **fibonacci's C version is fast because its `+` may overflow.** gcc turns one of the two
  recursive calls into a loop with an accumulator, which is sound only when `+` cannot
  fail. Mori checks every `+`, as the interpreter does, so its recursion stays a recursion:
  plain C recursion runs in about 0.12 s, and C built with `-ftrapv`, which checks `+` as
  Mori does, in 0.176 s. At `-O3` gcc inlines the checked recursion into itself instead,
  which is why `mori build` uses it.
- **levenshtein's inner loop checks its bounds once, as it starts** (D0097). Each cell
  reads `curr[j - 1]`, which the cell before wrote, and gcc keeps that value in a
  register only when nothing between the read and the write can leave the loop, or call
  what might write memory. Every bounds check can leave, as can a check that a result
  fits in 63 bits and the path that reads an `Int` beyond them, so each cell waited for
  the last one's write to come back from memory: the run took 18.4 to 20.0 ms, 3.0×. Now
  a test as the loop starts shows every index inside its row and both rows free of
  blocks, and a copy of the loop without those checks runs. The checks themselves cost
  only about 5%; the register is the rest.
- **levenshtein's Mori copies a row where the C swaps two.** `prev = curr` shares the row,
  so the next `curr[0] = i` copies it. That and freeing the old row are about a tenth of
  the time.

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
# Linux (GNU time), peak resident memory in KiB
/usr/bin/time -f '%M KiB' ./_build/default/bin/main.exe run bench/retention.mori 80
# macOS, maximum resident set size in bytes
/usr/bin/time -l ./_build/default/bin/main.exe run bench/retention.mori 80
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

## macOS on Apple silicon

These runs used an Apple M4 Pro with 24 GiB of memory on macOS 27.2.1. Mori at
`b1eedad` was built for arm64 with OCaml 5.5.2 and Dune's release profile.
The times below are the best of three wall-clock measurements, including startup.
CPython ran the same legacy programs as above, with matching loop sizes. The Linux
tables use earlier builds on different hardware, so compare Mori with Python on
the same machine.

| Benchmark   | Input                     | Mori (s) | CPython 3.15.2 (s) |
| ----------- | ------------------------- | -------: | -----------------: |
| fibonacci   | 37                        |     1.77 |               2.59 |
| loops       | 40, 100 × 100,000         |     0.49 |               0.24 |
| loops       | 40, 1,000 × 10,000        |     0.54 |               0.24 |
| loops       | 40, 10,000 × 1,000        |     0.65 |               0.21 |
| levenshtein | First 60 words            |     0.61 |               0.51 |
| levenshtein | All 88 words              |    41.51 |              29.19 |

Both implementations found a minimum distance of 7 over all 7,656 ordered pairs.
Mori's three full runs took 41.58, 41.51 and 47.34 seconds.

With the runtime inputs above, `supervise` took 17.6 ms, `search` 8.7 ms and
`monitor-churn` 6.9 ms. The 80 plugins in `retention` returned 80 MB in 0.40 s.
Peak resident memory stayed close to 16 MiB as the number of plugins increased.
The highest reading across three runs was 16.9 MiB for 20 plugins, 16.0 MiB for
80 and 16.1 MiB for 320.
