# Benchmarks

For a short, current comparison with C, Go, Blood, Python and Ruby, see
[docs/benchmarks.md](../docs/benchmarks.md). This page keeps the history and the details.

## Calls and allocation

Two programs measure what most code does all the time:

- `tak.mori X Y Z`: Takeuchi's function, which does little but call itself.
- `trees.mori COUNT DEPTH`: `COUNT` full binary trees, each built and then walked to count its
  nodes. It allocates small values and frees them again.

| Benchmark | Input | `mori run` | Python | Ruby | `mori build` | C | Go | Built / C |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| tak | 30, 20, 10 | 2.25 | 1.75 | 1.35 | 0.083 | 0.068 | 0.092 | 1.2× |
| trees | 40 of depth 17 | 1.55 | 0.97 | 0.94 | 0.230 | 0.129 | 0.199 | 1.8× |
| fibonacci | 37 | 2.05 | 2.65 | 2.12 | 0.002 | 0.036 | 0.125 | 0.07× |

Wall-clock seconds on a Ryzen AI MAX+ 395 (32 threads) running x86-64 Linux: the best of fifteen for
the binaries and of three for the rest, taken in turn. Mori is `89cb21e` in Dune's release profile,
with GCC 16.2.1, CPython 3.14.10, Ruby 4.0.10 with YJIT off and Go 1.26.11. The C is built at `-O2`. It
has a `malloc` and a `free` for each node of a tree. Go's collector may use other cores.

**Read `fibonacci` with care.** It no longer measures calls. The compiler
[proves its recursion safe](blood/README.md#recursive-fibonacci) to run unchecked, and the C compiler then
collapses most of the repeated work. That works for small functions from `Int` to `Int`, and `tak`
shows what a call costs elsewhere.

## The other benchmarks

Three more CPU benchmarks follow the original ("legacy") programs in
[bddicken/languages](https://github.com/bddicken/languages). Each reads command-line
arguments and prints its result. The [language comparison](#comparing-languages) runs
both Mori modes, Ruby, Python, Go and C on the same inputs. Add `--blood` to include
the [paired Mori and Blood suite](blood/README.md). A
[messaging benchmark](#messaging) passes tokens around a ring of actors, in Mori and in Go.
Six more benchmarks measure [the runtime's own work](#the-runtimes-own-work).
The [macOS results](#macos-on-apple-silicon) cover both groups. Three
[`Float` benchmarks](#floats-text-and-build-times) came later.
Thirteen [rows from Blood's suite](#rows-from-bloods-suite) set Mori beside Rust.
[Scans and parallel work](native-performance.md) covers `bulk`, `extrema`, `timers`
and `parallel`, including how to compare actor counts, threads and SIMD targets.

- `fibonacci.mori N`: the sum of `fibonacci(i)` for `1 <= i < N`, by naive recursion.
- `loops.mori U [OUTER] [INNER]`: `OUTER` times (10,000 by default), `INNER` updates
  (100,000) of one list element, plus a random offset. `Random` draws only strings, so the
  offset is made from a random string's bytes.
- `levenshtein.mori WORD...`: the least edit distance between any two words, and the
  number of ordered pairs compared. Save the upstream
  [word list](https://raw.githubusercontent.com/bddicken/languages/48fce55eef1aab3d88cbc969ae0824d6fca31fcc/levenshtein/input.txt)
  as `input.txt` for the commands below.

`test/cram/bench.t` runs the Mori programs on small inputs.

## Running

```sh
dune build --profile release
./_build/default/bin/main.exe run bench/fibonacci.mori 37
./_build/default/bin/main.exe run bench/loops.mori 40 1000 10000
./_build/default/bin/main.exe run bench/levenshtein.mori $(tr -s '[:space:]' '\n' < input.txt | head -n 60)
./_build/default/bin/main.exe run bench/levenshtein.mori $(cat input.txt)
./_build/default/bin/main.exe run bench/ring.mori 1000 100 10000
```

## Comparing languages

From the repository root, run the small checks or pass the 88-word file to time the eight
CPU inputs, the three `Float` ones and the ring's three. The comparison uses `cc`, Python 3, Ruby 2.6+ and Go
1.21+. Only the comparison needs Ruby, Go and Python.

```sh
dune build --profile release
python3 bench/compare.py             # check outputs in every column
python3 bench/compare.py input.txt   # time each input three times
```

The script builds the binaries in a temporary directory before timing. Each measurement
includes process startup. It checks every result, allowing for the random offset in
`loops`. With one outer iteration the offset is always zero.

On arm64, fusing a multiply and an add changed the Mandelbrot step count and the final
positions in `nbody`. For those two comparisons, C uses `-ffp-contract=off` and Go
converts the products to `float64` explicitly to round each step as Mori does (D0123).

### Including Blood

The [collection optimizations](blood/collections-0.0.28.md) follow up on the
[Blood 0.0.28 baseline on Apple silicon](blood/0.0.28.md). Both cover the paired
suite and the 13 [BVR workloads](#rows-from-bloods-suite) that Mori implements.
The [vector](blood/vectors-0.0.28.md), [integer map](blood/integers-0.0.28.md),
[irregular key](blood/irregular-0.0.28.md), [map capacity](blood/capacity-0.0.28.md),
[repeated key](blood/repeated-0.0.28.md), [changing write order](blood/changing-0.0.28.md),
[nonlinear and shuffled write](blood/nonlinear-0.0.28.md) and [string join](blood/join-0.0.28.md)
comparisons run successive Mori builds with Blood in the same rounds.
The [shuffled write comparison](blood/shuffled-0.0.28.md) checks random writes,
error propagation, numeric filters and particle updates. The
[latest M4 Pro run](blood/particles-0.0.28.md) tests particles and heapsort
at three sizes each.
The [x86-64 Linux baseline](blood/ryzen-0.0.28.md) has both suites on a Ryzen AI MAX+ 395.

With [Blood 0.0.28](https://github.com/anomalyco/blood/releases/tag/v0.0.28) on PATH,
add `--blood` to either command. Use `--blood-bin /path/to/blood` for a local compiler.
The default comparison has no Blood dependency.

```sh
python3 bench/compare.py --blood             # small checks across both suites
python3 bench/compare.py input.txt --blood   # time both suites
```

The [Blood comparison](blood/README.md) runs first. It compares release binaries for
[recursive Fibonacci](blood/README.md#recursive-fibonacci),
[serial and parallel Mandelbrot](blood/README.md#mandelbrot),
text scans, [hex encoding](blood/README.md#hex-encoding),
[JSON string encoding](blood/README.md#json-string-encoding),
[typed JSON events](blood/README.md#typed-json) in two field orders and [ordered map
deletion](blood/README.md#ordered-maps) at 5,000 through one million keys. It also
measures a moving window of 4,096 keys and checks the [edit and test loop](blood/README.md#the-edit-loop). Its
table reports median milliseconds across 11 shuffled pairs after a warm-up. The
legacy tables below report the best of three in seconds.

To run just those pairs without Go, Ruby or the word list, use the standalone runner.
It also accepts `--blood /path/to/blood` and `--runs N`. For [small map drains](blood/README.md#small-map-drains),
`--drain` adds an empty input and a million removals per process across
200 fresh 5,000-key maps or 100 fresh 10,000-key maps.
The [CLI startup comparison](blood/README.md#cli-startup) times a version command
and the same unchanged test as the full suite.

```sh
python3 bench/blood/compare.py --check
python3 bench/blood/compare.py --startup --runs 201  # version and unchanged tests
python3 bench/blood/compare.py --edit --runs 51  # checks, edited tests and unchanged reruns
python3 bench/blood/compare.py --fibonacci --runs 21  # sums below 30, 34, 37 and 38
python3 bench/blood/compare.py --mandelbrot --runs 15 # serial and 8 lanes at 400, 800 and 1201
python3 bench/blood/compare.py --hex      # count digits and compare complete hex strings
python3 bench/blood/compare.py --encode   # check JSON quoting on ASCII and multilingual text
python3 bench/blood/compare.py --events   # just typed JSON in both field orders
python3 bench/blood/compare.py --maps     # just ordered map deletion and churn
python3 bench/blood/compare.py --drain --runs 201  # single and repeated drains
python3 bench/blood/compare.py --samples /tmp/mori-blood.json
```

### Legacy CPU results

The [Ruby](ruby/), [Go](go/) and [Python](python/) versions also run independently.
They take the same arguments as Mori.

```sh
ruby bench/ruby/fibonacci.rb 37
go build -o fibonacci-go bench/go/fibonacci/main.go
./fibonacci-go 37
```

These ports follow the [legacy programs](https://github.com/bddicken/languages/tree/48fce55eef1aab3d88cbc969ae0824d6fca31fcc)
in each benchmark's `ruby/code.rb`, `go/code.go` and `py/code.py`. All three accept
the loop sizes above and swap two rows in `levenshtein` as the [C version](c/levenshtein.c)
does. The earlier Python runs below copied a row element by element. The word list
is ASCII, so comparing bytes in C gives the same distances as comparing characters.

Wall-clock seconds, best of three, on a Ryzen AI MAX+ 395 (32 threads) running x86-64
Linux. Mori at `eae4a16` used OCaml 5.5.2 and Dune's release profile. GCC 16.2.1
compiled Mori's output at `-O3` and the C programs at `-O2`. The other columns used
CPython 3.14.10, Ruby 4.0.10 with YJIT off and Go 1.26.11. These Linux results
predate the [native recursion optimization](blood/README.md#recursive-fibonacci).

| Benchmark   | Input               | `mori run` | Python |   Ruby | `mori build` |      C |     Go |
| ----------- | ------------------- | ---------: | -----: | -----: | -----------: | -----: | -----: |
| fibonacci   | 37                  |       1.98 |   2.69 |   2.11 |       0.0808 | 0.0376 | 0.1289 |
| loops       | 40, 100 × 100,000   |      0.443 |  0.294 |  0.392 |       0.0175 | 0.0145 | 0.0153 |
| loops       | 40, 1,000 × 10,000  |      0.438 |  0.293 |  0.390 |       0.0166 | 0.0153 | 0.0151 |
| loops       | 40, 10,000 × 1,000  |      0.548 |  0.277 |  0.399 |       0.0150 | 0.0156 | 0.0149 |
| levenshtein | First 60 words      |      0.655 |  0.468 |  0.654 |       0.0155 | 0.0065 | 0.0125 |
| levenshtein | All 88 words        |      44.99 |  40.22 |  37.26 |        0.752 |  0.360 |  0.634 |

On fibonacci the interpreter took 74% of Python's time and 94% of Ruby's, and the built
program 63% of Go's. On the full word list the interpreter took 12% longer than Python and
21% longer than Ruby, and the built program 19% longer than Go. All six versions found a
minimum distance of 7 over 7,656 ordered pairs.

M18 slowed the built fibonacci from 0.0725 s to 0.127 s, 3.3× C. Each process keeps the
calls it is inside at the top of its own stack (D0111), found from the stack pointer, and a
call found them twice, as it entered and as it left. That grew fibonacci's body past what
gcc inlines into itself. Since `eae4a16` a function finds them once, as it starts, and gcc
inlines the recursion again: 0.081 s, 2.1× C. A global, as at M17, would take 0.070 s, but
cannot follow a process from one thread to another.

Two earlier changes, since `6b35844`, slowed the built programs. Crash traces (D0101)
cost each call a load and three stores, which makes fibonacci about 30% slower. And
`71cb6e0` slowed the 60-word levenshtein row from 15.1 to 18.2 ms, the best of thirty
runs, 2.9× C: gcc judged the fast copy of its inner loop (D0097) cold, so it stopped
keeping the last cell written in a register. The copy's test is now marked likely, and
the row takes 16.1 ms again, 2.5× C at the best of thirty and 2.6× in the table.

## Messaging

`ring.mori ACTORS TOKENS HOPS [listen]` spawns a ring of relays and spreads the tokens evenly around
it. Each relay casts a token to the next until the token has made its hops, then to a sink,
which the script asks every millisecond how many have arrived, since a script cannot wait
for a cast. The [Go version](go/ring/main.go) runs a goroutine for each relay, reading its
own channel, and `main` receives the tokens back. Its channels are unbuffered while there
are fewer tokens than goroutines, as Go's ring benchmarks are, where Mori's mailboxes have
no bound. One token measures how fast one message follows another; with many, every
thread has work. The optional `listen` argument keeps a loopback HTTP listener open
on a system-assigned port, so each scheduling choice also checks for socket events.

`compare.py` runs the built programs on one scheduler thread (`MORI_THREADS=1`, Go's
`GOMAXPROCS=1`) and on all 32. Wall-clock seconds, the best of three, on the machine and
build above, with the scheduler as it is after M18 (D0116, D0117); each run passes a
million messages. Runs on one thread vary: a few of the first row's built runs took 0.13 s
rather than 0.09.

| Actors  | Tokens | Hops each | `mori run` | Built, 1 thread | Built, 32 | Go, 1 thread | Go, 32 |
| ------: | -----: | --------: | ---------: | --------------: | --------: | -----------: | -----: |
|   1,000 |      1 | 1,000,000 |      0.332 |           0.095 |     0.092 |        0.124 |  0.108 |
|   1,000 |    100 |    10,000 |      0.456 |           0.096 |     0.037 |        0.118 |  0.035 |
| 100,000 |  1,000 |     1,000 |      2.188 |           0.754 |     0.671 |        0.432 |  0.121 |

The last row includes spawning the relays. At its peak it held 75 MiB built, against 277
MiB for Go's goroutines and 296 MiB for `mori run`.

On 1,000 relays a built program passes messages as fast as Go, on one thread or many. The
best of ten:

| Threads | 1 token, built | 1 token, Go | 100 tokens, built | 100 tokens, Go |
| ------: | -------------: | ----------: | ----------------: | -------------: |
|       1 |          0.091 |       0.123 |             0.091 |          0.112 |
|       2 |          0.091 |       0.103 |             0.037 |          0.083 |
|       4 |          0.090 |       0.103 |             0.035 |          0.053 |
|       8 |          0.089 |       0.103 |             0.033 |          0.040 |
|      16 |          0.090 |       0.104 |             0.036 |          0.039 |
|      32 |          0.090 |       0.104 |             0.032 |          0.034 |

At M18's gate both built columns grew with the threads, to 1.28 s for one token on 32 and
1.19 s for 100. Two changes to the scheduler made them flat:

- **A process made ready stays on the thread that readied it** (D0116). At M18 a cast woke
  a resting thread, which took the process from the sender's queue, so the token moved to
  another thread at nearly every hop: on 32 threads its million hops put a thread to
  sleep, and woke one, 2.2 million times, where Go's run did so 3,806 times. Now, as in
  Go, another thread is woken only for work to spare, and one at a time.
- **A cast and a wait for the next message take no global lock** (D0117). A mailbox and
  each thread's queue have locks of their own, held for a few instructions, and a switch
  carries the runtime's lock only when the process leaving holds it. With one lock for
  every hop, the threads took turns: 1,000 tokens around 8,000 actors took 0.56 s on 32
  threads, and now take 0.12 s. Go takes 0.02.
- **Many actors still cost more than goroutines.** The last row spawns its 100,000 relays
  one after another, each under the runtime's lock, which takes 0.25 s on 32 threads
  against Go's 0.10. Past 8,192 mapped stacks, a relay a token reaches takes an idle one's
  stack under that lock, and every hop switches to a stack whose memory is cold: 8,000
  actors take 0.50 s on one thread, where Go takes 0.12.

D0138 answered the last of these: an actor between messages has no stack, so the next one runs
on the stack the last one used, and a spawn takes no global lock. This is the ring again, on
the four-CPU container of [Rows from Blood's suite](#rows-from-bloods-suite) with Go 1.27.
Seconds, the best of nine runs taken in turn; the 32-thread machine above has not been timed
again.

| Actors  | Tokens | Hops each | Threads | Before |   Now |    Go |
| ------: | -----: | --------: | ------: | -----: | ----: | ----: |
|   1,000 |      1 | 1,000,000 |       1 |  0.194 | 0.077 | 0.231 |
|   1,000 |      1 | 1,000,000 |       4 |  0.225 | 0.098 | 0.211 |
|   1,000 |    100 |    10,000 |       1 |  0.302 | 0.079 | 0.170 |
|   1,000 |    100 |    10,000 |       4 |  0.083 | 0.047 | 0.111 |
|   8,000 |  1,000 |     1,000 |       1 |  0.298 | 0.089 | 0.183 |
|   8,000 |  1,000 |     1,000 |       4 |  0.222 | 0.035 | 0.109 |
| 100,000 |  1,000 |     1,000 |       1 |  0.832 | 0.284 | 0.663 |
| 100,000 |  1,000 |     1,000 |       4 |  1.616 | 0.302 | 0.400 |
| 100,000 |      1 |         1 |       1 |  0.167 | 0.044 | 0.212 |
| 100,000 |      1 |         1 |       4 |  0.789 | 0.233 | 0.195 |

With 100,000 actors the program's peak memory falls from 77 MiB to 43, where Go's is 279. Four
threads do not yet beat one there: they pass the tokens six or seven times as fast, but most of
their time goes on spawning the relays and linking them, work so short that passing it between
threads costs more than doing it. The last two rows are nearly all spawning, and on four
threads Go is still faster at that.

## Interpreter results at M7 and after tuning

Wall-clock seconds on one Linux machine, the best of three, against CPython 3.14 running
the upstream Python versions, with `loops.py` changed to take the same sizes. Compare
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
- **At M14, Mori checked every Fibonacci addition at runtime.** GCC could assume
  signed addition in C never overflowed and turn one recursive call into a loop with
  an accumulator. Plain C recursion took about 0.12 s, and C built with `-ftrapv`
  took 0.176 s. At `-O3` GCC inlined Mori's checked recursion into itself, which
  is why `mori build` uses it. Mori can now prove some inputs safe at compile time.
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

## Floats, text and build times

A performance pass after M19 measured what the benchmarks above leave out. Three programs
joined them, each with a C and a Go version of the same loops in `bench/c/` and `bench/go/`:

- `mandelbrot.mori SIZE`: the steps that `SIZE` × `SIZE` points take to escape, which is
  `Float` arithmetic alone.
- `nbody.mori STEPS`: five bodies, each a record of `Float`s in a list.
- `matmul.mori SIZE`: two matrices multiplied, each a `List[List[Float]]`.

`compare.py` times the three against C and Go. The following Linux measurements predate
the [vectorized search loop](blood/README.md#mandelbrot). Times are milliseconds,
the best of thirteen or more on one core of the Linux machine above, with C at `-O2`.

| Program         | `mori build` |    C |   Go | To C | To Go |
| --------------- | -----------: | ---: | ---: | ---: | ----: |
| mandelbrot 400  |         24.1 | 22.7 | 24.6 | 1.1× |  1.0× |
| nbody 1,000,000 |         62.8 | 40.9 | 55.2 | 1.5× |  1.1× |
| matmul 400      |         62.1 | 25.8 | 37.9 | 2.4× |  1.6× |

The same programs before and after the pass:

Milliseconds built, the best of seven or more, on the Linux machine above with one
scheduler thread. **Before** is `8b00ba1`. The last three rows are one-off programs.

| Program                                             | Before | After |  Ratio |
| --------------------------------------------------- | -----: | ----: | -----: |
| mandelbrot 400 (C at `-O2`: 23.1)                   |    840 |  24.8 |    34× |
| nbody 200,000                                       |    559 |  13.0 |    43× |
| Multiply two 200 × 200 `List[List[Float]]`s         |    137 |   5.7 |    24× |
| Build a string of 200,000 characters, one at a time |    297 |   6.8 |    44× |
| Split, scan and rewrite 300,000 lines of text       |    420 |   327 |   1.3× |

fibonacci, loops, levenshtein and ring ran within 2% of before.

- **A `Float` the program computes with is a C `double`** (D0123). Each result was a block
  of its own, allocated and freed.
- **A list of `Float`s holds doubles rather than blocks** (D0126). Without this the matrices
  took 31.5 ms. It costs generic code over lists about 7%, and a chain of `map` and
  `filter` over `Int`s about 5%.
- **A record holds its `Float` fields as doubles** (D0127), and **an element changed where
  it is stored is changed in place** (D0128). `nbody` took 197 ms before them. Without the
  second, `bodies[i] = { ..a, ... }` copied a body, and `c[i][j] = sum` a row of the matrix.
- **Joining to a string nothing else holds grows it in place** (D0124), so building one in
  a loop no longer copies it each time.
- **A regex search starts only at a byte some match can start with**, rather than starting
  a thread at every character.
- **Sorting keeps each key beside its position** and compares small `Int`s directly. A
  million `Int`s, made and then sorted, take 0.08 s rather than 0.14.
- **`mori build` compiles the runtime's files side by side**, up to eight at once: hello
  builds in 0.6 s rather than 3.2. It then keeps them (D0125), and the next build takes
  0.07 s.

## Rows from Blood's suite

The [Apple M4 Pro comparison](blood/particles-0.0.28.md) runs these rows
against Blood 0.0.28. The earlier Xeon measurements below compare Mori with Rust.

`rows.mori [ROW...]` is thirteen rows of the `bvr` suite in
[Blood](https://github.com/anomalyco/blood), a systems language that compiles through LLVM.
They are written as Mori from its [MIT-licensed](LICENSE-blood) sources, and [`rust/rows.rs`](rust/rows.rs) has
them in Rust. Each prints the checksum that Blood's `bench/bvr/sums.tsv` lists, so all three do
the same work.

```sh
./_build/default/bin/main.exe build --release bench/rows.mori && ./rows
rustc -C opt-level=3 bench/rust/rows.rs -o rows-rust && ./rows-rust
```

Milliseconds, the least of four runs' middle times, on a four-CPU 2.1 GHz Xeon in a cloud
container, with Rust 1.97. **Before** is `78d88d4`, the first commit that ran them, since they
need the integer methods of D0129.

| Row               | Before | Now   | Rust  | To Rust |
| ----------------- | -----: | ----: | ----: | ------: |
| vec_sum_i64       |   14.1 |   2.0 |   2.3 |    0.9× |
| vec_push          |    7.4 |  15.1 |  11.8 |    1.3× |
| vec_index_write   |    3.1 |   2.6 |   0.9 |    2.9× |
| vec_sort_u64      |   40.7 |   3.4 |   3.8 |    0.9× |
| heapsort          |  235.5 | 178.5 | 132.9 |    1.3× |
| particles         |        | 317.2 | 122.3 |    2.6× |
| hashmap           |   81.9 |  11.3 |  13.5 |    0.8× |
| closure_hof_chain |   23.2 |   2.4 |   1.1 |    2.2× |
| fails_propagate   |   46.1 |   5.2 |   3.5 |    1.5× |
| service_dispatch  |    7.4 |   6.3 |   6.3 |    1.0× |
| map_insert_u64    |   62.1 |  51.8 | 136.8 |    0.4× |
| map_count_words   |   94.3 |  59.3 |  28.9 |    2.1× |
| str_join          |  214.7 |  25.1 |  16.1 |    1.6× |

The geometric mean is 1.3 times Rust's. `vec_push` varies from 7 to 25 ms between runs, most of
it the system handing over fresh memory. Rust's `HashMap` hashes with SipHash, which is slower
than what Mori uses. Blood was not run here: its own receipts put the whole suite of 41 rows, on
another machine, at 0.41 times Rust's standard library.

- **A sized integer is held as its bits** in a variable (D0130) and in a list (D0131).
- **`map`, `filter` and `fold` given a block are loops** (D0132), which also makes the chain
  of `map` and `filter` that D0126 slowed faster than it was.
- **A thread keeps the small blocks it frees** (D0133), and **a block built to replace a list's
  element takes its memory** (D0134), as each of `particles`' does.
- **A small value that nothing needs whole is held as its fields** (D0135), so a `Result` that
  `fails_propagate` returns from each of eight nested calls comes back in registers, as in Rust.
- **A small record stored over another is written in its place** (D0136), in `particles`, and
  **a list is sorted by numbers that stand for its keys** (D0137), in `vec_sort_u64`.
- **What is left** in `particles` is that each is a block of its own, where Rust's lie side by
  side, and its `Int`s are tagged. A C loop over the same blocks is no faster than Mori's now.
- `nbody` takes 3 to 10% longer than before D0132, whose loops make its one function larger.

## The runtime's own work

### Slices and map keys

The [collection results](#collection-results-on-macos) compare both Mori modes
before and after the changes to slicing and map comparison.

- `slices.mori [LENGTH] [REPEATS]` takes the first element of a list and the first
  scalar of a multibyte string on each iteration. The defaults are 250,000 elements
  and 120 iterations. Use a positive length. The result is the iteration count.
- `map-key.mori [LENGTH]` builds two maps of the same entries in opposite orders,
  uses one as a key and looks it up with the other. It prints `Some(1)`. The default
  is 12,000 entries per map. Doubling the size exposes the cost of sorting keys.

Build once, run each command once to warm up, then keep the best of three
timings. For the larger inputs, change the repeat count to 1,200 and the
number of map entries to 24,000.

```sh
dune build --profile release
mori=./_build/default/bin/main.exe
out=$(mktemp -d)
"$mori" build bench/slices.mori -o "$out/slices"
"$mori" build bench/map-key.mori -o "$out/map-key"
time "$mori" run bench/slices.mori 250000 120
time "$out/slices" 250000 120
time "$mori" run bench/map-key.mori 12000
time "$out/map-key" 12000
```

### M11 benchmarks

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

### What finished work leaves behind

Two programs measure memory rather than time: what a built program still holds of the actors and
the connections it is done with. Each prints a line at the start and after every batch, once
everything in the batch has ended, from one process that goes on running.

- `actor-churn.mori MODE BATCHES SIZE`: spawns actors 100 at a time, calls each once, and each
  finishes with its reply. `drop` keeps no `Ref`, `keep` keeps them all and drops them at the end,
  and `idle` only waits, `SIZE` milliseconds for each batch.
- `http-churn.mori MODE BATCHES SIZE`: 4 clients send requests to one server in the same program
  and check each answer. Every request has a connection of its own. `drop` sends them and `idle`
  only waits.

The columns are the operations done, the process records the runtime holds, how many of those are
alive, the places in its table of them, the bytes malloc has given out, the bytes resident (not the
peak), and milliseconds since the start. The counts come from the runtime, in a build that asks for
them with `MORI_COUNT_PROCS`:

```sh
export CFLAGS=-DMORI_COUNT_PROCS
for b in actor-churn http-churn; do
  ./_build/default/bin/main.exe build "bench/$b.mori" -o "$out/$b"
done
"$out/actor-churn" drop 10 10000
"$out/actor-churn" keep 10 10000
"$out/actor-churn" idle 10 100
"$out/http-churn" drop 10 10000
"$out/http-churn" idle 10 100
```

`test/cram/build-retention.t` runs both on small batches and checks the counts, never sizes or times.

At `9dc4b3a`, on an AMD Ryzen AI Max+ 395 with 32 threads and 125 GiB, Fedora 44, Linux 7.3.6, GCC
16.2.1 and `mori build`'s own flags, one thread for each core:

| Workload           |    Done | Records |  Table | malloc (KiB) | Resident (KiB) |
| ------------------ | ------: | ------: | -----: | -----------: | -------------: |
| `actor-churn drop` |       0 |       1 |     16 |            7 |          2,520 |
|                    |  10,000 |  10,001 | 16,368 |        1,130 |          4,500 |
|                    |  50,000 |  50,001 | 65,520 |        4,792 |          8,568 |
|                    | 100,000 | 100,001 | 131,056 |       9,290 |         13,452 |
| `actor-churn keep` | 100,000 | 100,001 | 131,056 |      10,283 |         14,164 |
| ... refs dropped   | 100,000 | 100,001 | 131,056 |       9,255 |         13,380 |
| `http-churn drop`  |       0 |       6 |     16 |           34 |          3,148 |
|                    |  10,000 |  10,006 | 16,368 |        1,201 |          4,868 |
|                    |  50,000 |  50,006 | 65,520 |        4,753 |          8,672 |
|                    | 100,000 | 100,006 | 131,056 |       9,214 |         13,488 |

Records grew with the work done, one for each actor and each connection, whether or not a `Ref`
was kept. That is 95 bytes for each actor and 94 for each connection, 80 of them the record and the
rest the table, which doubles. No actor or request was left alive between batches. An idle program's
count does not grow: it allocates a few KiB for the threads that wake, and 80 bytes for each line it
prints.

With D0177, which frees the record of a process that nothing names, the same runs give:

| Workload           |      Done | Records |   Table | malloc (KiB) | Resident (KiB) |
| ------------------ | --------: | ------: | ------: | -----------: | -------------: |
| `actor-churn drop` |         0 |       1 |      16 |            7 |          2,524 |
|                    |    10,000 |       1 |     112 |          266 |          3,688 |
|                    |    50,000 |       1 |     112 |          409 |          3,984 |
|                    |   100,000 |       1 |     112 |          457 |          4,068 |
|                    | 2,000,000 |       1 |     112 |        1,242 |          5,284 |
| `actor-churn keep` |   100,000 | 100,001 | 131,056 |       10,247 |         14,140 |
| ... refs dropped   |   100,000 |       1 | 131,056 |        2,427 |         14,268 |
| `http-churn drop`  |         0 |       6 |      16 |           32 |          3,140 |
|                    |    10,000 |       6 |      16 |          288 |          3,916 |
|                    |    50,000 |       6 |      16 |          388 |          4,096 |
|                    |   100,000 |       6 |      16 |          422 |          4,140 |

Records and the table stay as large as the most processes there were at once. What malloc counts
still rises, more and more slowly, as each thread fills the store of freed blocks it keeps (D0133):
with `MORI_THREADS=1` it is 29 KiB after one million actors and 30 after six million, and with 2, 251
KiB after three million and after six. Dropping the kept refs frees their records, and malloc keeps
the pages for later. The 2,000,000 row is from `actor-churn drop 4 500000`.

Counting refs has a cost, since threads share them. Best and median of 7 runs, in milliseconds, before
and after:

| Benchmark                   | Before        | After         |
| --------------------------- | ------------- | ------------- |
| 400,000 calls, one at a time | 91.9 / 94.8  | 100.9 / 102.8 |
| `ring 1000 1 1000000`       | 54.7 / 55.4   | 63.1 / 67.2   |
| `ring 1000 1000 2000`       | 22.9 / 38.8   | 30.5 / 43.9   |
| `supervise 20000`           | 53.7 / 61.7   | 55.7 / 63.2   |
| `monitor-churn 200000`      | 12.5 / 13.2   | 16.1 / 16.7   |
| `actor-churn drop 1 200000` | 331.6 / 480.4 | 317.1 / 417.7 |
| `http-churn drop 1 10000`   | 392.7 / 528.2 | 409.5 / 484.5 |

### The soak before a release

`bench/soak/soak.py` runs two servers of `notes-soak.mori`, a small notes service, under the same steady
traffic for three days. One of them also gets requests that crash, about one a second: half crash the
request's handler, and half an actor that it called. Every answer is checked. PLAN.md has the gate.

```sh
./_build/default/bin/main.exe build --release bench/soak/notes-soak.mori -o notes-soak
python3 bench/soak/soak.py --server ./notes-soak --hours 72 --out results
```

The first soak ran from 28 to 31 December 2026 on a Raspberry Pi 5 (4 cores, 8 GB, 16 KB pages, Debian 13,
Linux 6.18, GCC 14.2), with the release's Linux arm64 binary of `d174b40` and 200 requests a second to each
server, each on a connection of its own:

|                                        |     Steady |   Crashing |
| -------------------------------------- | ---------: | ---------: |
| Right answers                          | 51,839,996 | 51,839,996 |
| Wrong answers                          |          0 |          0 |
| Crashes asked for                      |          0 |    277,216 |
| Resident after 1 hour (KiB)            |      4,609 |      6,227 |
| ... 6 hours                            |      5,384 |     15,178 |
| ... 12 hours                           |      5,611 |     25,480 |
| ... 24 hours                           |      6,023 |     45,873 |
| ... 48 hours                           |      6,401 |     86,907 |
| ... 72 hours                           |      6,440 |    127,048 |
| Typical minute, median / p99 (ms)      | 0.33 / 0.38 | 0.31 / 0.35 |
| Worst minute, median / p99 (ms)        | 0.35 / 0.67 | 0.32 / 0.60 |
| Slowest answer (ms)                    |       6.32 |       5.77 |

- **It passes the gate.** After the first 24 hours the steady server grew by 417 KiB, where the gate allows
  1 MB, and the crashing one by 450 bytes a crash, where it allows 500.
- **The gate was reworded during the run**, on 29 December. It had asked for level memory after the first
  hour, which the steady server would have failed. Its threads keep the small blocks they free, and the
  process keeps the memory of their highest points, so it grew by 378 KiB on the second day and 39 on the
  third.
- **What a crash leaves is never freed** (D0107), so the crashing server grows at a constant rate, by about
  40 MB a day at one crash a second.
- **It does not cover the release.** Maps, string joins and the code generator changed after `d174b40`, and
  this service uses all three. The runtime that is released gets a soak of its own.

A shorter run on 29 December looked at what the steady server holds, with a runtime changed to report it:
52.1 million requests in 761 seconds from 4 clients with no limit on their rate, on x86-64 with
`MORI_THREADS=4`. No answer was wrong. Live memory is what is in use, less the stores of freed blocks:

| Requests (millions) | Live (MB) | Stores (MB) | Free heap (MB) | Private (MB) |
| ------------------: | --------: | ----------: | -------------: | -----------: |
|                 6.9 |      1.44 |        1.88 |           0.66 |         4.28 |
|                21.1 |      1.49 |        2.08 |           0.76 |         4.67 |
|                52.1 |      1.47 |        2.05 |           1.04 |         4.86 |

What is live stays level, so the growth is in the stores and the heap around them.

## macOS on Apple silicon

These runs used an Apple M4 Pro with 24 GiB of memory on macOS 27.2.1. All Mori
builds used OCaml 5.5.2 and Dune's release profile for arm64.

### CPU and M11 results at `b1eedad`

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

### Collection results on macOS

**Before** is `ea50075`. **After** includes the M15 review changes on top of
that commit. Both builds ran the same [benchmark files](#slices-and-map-keys).
Apple Clang 21.0.0 compiled the native programs at `-O3` before timing.

Each time is the best of three wall-clock runs after warm-up. The measurements
include process startup, input construction and, for `mori run`, parsing and
type checking. Each run checked its output. Ratios use unrounded times.
Startup accounts for much of the shortest runs, so small differences can
vary between runs.

#### `slices` on a 250,000-element list and a 250,000-scalar string

| Mode         | Repeats | Before (ms) | After (ms) | Before / after |
| ------------ | ------: | ----------: | ---------: | -------------: |
| `mori run`   |     120 |    1,431.35 |      13.13 |           109× |
| `mori run`   |   1,200 |   14,258.70 |      13.28 |         1,074× |
| `mori build` |     120 |        3.57 |       2.88 |          1.24× |
| `mori build` |   1,200 |        3.33 |       2.93 |          1.14× |

The interpreter now reads only the first list element and the first UTF-8
scalar. Increasing the repeat count tenfold added about 0.15 ms to the best
run. Previously each iteration copied the list and scanned the whole string.

#### `map-key` with opposite insertion orders

| Mode         | Entries per map | Before (ms) | After (ms) | Before / after |
| ------------ | --------------: | ----------: | ---------: | -------------: |
| `mori run`   |          12,000 |       18.66 |      18.42 |          1.01× |
| `mori run`   |          24,000 |       31.99 |      32.27 |          0.99× |
| `mori build` |          12,000 |      183.73 |       3.25 |          56.6× |
| `mori build` |          24,000 |      723.42 |       4.45 |           162× |

The native runtime now uses `qsort` to order references to entries when
comparing maps as keys. With insertion sort, doubling the map size nearly
quadrupled the total time. Interpreter times changed by about 1%.
