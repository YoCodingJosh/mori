# Benchmarks

How fast Mori runs beside C, Go and Blood when built, and beside Python and Ruby when interpreted.
These are small programs timed on one cloud machine on 2 January 2027. They show where Mori is
quick and where it has work to do. They don't predict the speed of a whole application.

Lower times are faster. A ratio below 1× means Mori took less time. Averages are geometric means
of the ratios, with each row weighted equally.

## At a glance

- **C:** built Mori stayed within 2.5× of C on every row. Leaving out the two rows where Mori's
  compiler removes or batches work, it took 1.57× as long on average.
- **Go:** on those same nine rows, built Mori took 1.09× as long as Go. Passing messages between
  actors, it was 1.8× to 2.7× as fast as goroutines.
- **Blood:** Mori was faster on 19 of the 22 programs in its own paired suite. On 13 workloads
  taken from Blood's suite, the two were level on average (1.02×).
- **Python and Ruby:** the interpreter took 1.65× as long as Python and 1.30× as long as Ruby.

## Built Mori, C and Go

| Workload (ms) | Mori | C | Go | Mori / C | Mori / Go |
|---|---:|---:|---:|---:|---:|
| Recursive calls (tak 30 20 10) | 237.67 | 142.02 | 130.45 | 1.67× | 1.82× |
| Build and walk 40 trees of depth 17 | 410.46 | 235.97 | 323.79 | 1.74× | 1.27× |
| Fibonacci, sum below 37 | 4.05 | 55.22 | 202.12 | 0.07× | 0.02× |
| Update a list, 100 × 100,000 | 32.25 | 32.05 | 32.90 | 1.01× | 0.98× |
| Update a list, 1,000 × 10,000 | 32.17 | 32.00 | 32.73 | 1.01× | 0.98× |
| Update a list, 10,000 × 1,000 | 32.22 | 32.07 | 32.80 | 1.00× | 0.98× |
| Edit distance, 60 words | 20.69 | 8.33 | 20.52 | 2.48× | 1.01× |
| Edit distance, 88 words | 962.79 | 437.21 | 1257.47 | 2.20× | 0.77× |
| Mandelbrot, 400 × 400 | 8.99 | 40.32 | 41.05 | 0.22× | 0.22× |
| Five bodies, 1,000,000 steps | 96.56 | 53.50 | 87.09 | 1.80× | 1.11× |
| Matrix multiply, 400 × 400 | 101.81 | 50.06 | 91.68 | 2.03× | 1.11× |

Two rows flatter Mori. For Fibonacci the compiler proves the recursion safe, and GCC then removes
most of the repeated calls. For Mandelbrot the compiler evaluates eight points at once with vector
instructions. `tak` is the better guide to what an ordinary call costs.

The averages without those two rows count the list-update program three times, once per input.
Counting it once, Mori took 1.79× as long as C and 1.12× as long as Go.

C is built at `-O2`, as in Mori's [benchmark gate](../bench/README.md#built-with-mori-build), and
Mori compiles its generated C at `-O3`. With C at `-O3` too, the average over the nine rows was
1.68×, mostly because `tak` in C fell from 142 ms to 92 ms.

## Messages between actors

Each run passes a million messages around a ring. Mori uses an actor for each relay and Go uses a
goroutine with a channel. The times include starting the relays.

| Workload (ms) | Mori, 1 thread | Go, 1 thread | Mori, 4 threads | Go, 4 threads |
|---|---:|---:|---:|---:|
| 1 token, 1,000 actors | 110.15 | 257.59 | 136.60 | 246.95 |
| 100 tokens, 1,000 actors | 111.78 | 210.32 | 94.50 | 190.63 |
| 1,000 tokens, 100,000 actors | 290.46 | 789.76 | 185.19 | 379.07 |

## Mori and Blood

[Blood](https://github.com/anomalyco/blood) is a pre-alpha systems language. These pairs live in
[Mori's repository](../bench/blood/README.md), and Mori's compiler has been tuned against many of
them. The suite also repeats some workloads at several sizes, so its average of 0.38× says more
about this selection than about the two languages.

| Workload (ms) | Mori | Blood | Mori / Blood |
|---|---:|---:|---:|
| Fibonacci, sum below 37 | 3.69 | 182.80 | 0.02× |
| Mandelbrot, 800 × 800 | 32.99 | 155.91 | 0.21× |
| Mandelbrot, 8 workers, 1 thread | 37.81 | 156.56 | 0.24× |
| Mandelbrot, 8 workers, 8 threads | 11.94 | 43.49 | 0.27× |
| Split 64 KiB of text, 5,000 times | 57.88 | 57.83 | 1.00× |
| JSON-quote 64 KiB, count length | 18.30 | 33.20 | 0.55× |
| JSON-quote 32 bytes | 14.60 | 26.64 | 0.55× |
| JSON-quote 64 KiB of ASCII | 22.79 | 37.55 | 0.61× |
| JSON-quote 64 KiB of mixed text | 49.40 | 115.78 | 0.43× |
| Hex-encode 64 KiB, count length | 24.21 | 12.84 | 1.88× |
| Hex-encode 32 bytes | 5.24 | 8.71 | 0.60× |
| Hex-encode 64 KiB | 33.96 | 23.70 | 1.43× |
| Decode 100,000 JSON lines | 15.51 | 24.68 | 0.63× |
| Decode them with keys reversed | 18.63 | 30.93 | 0.60× |
| Fill and drain a map of 5,000 keys | 0.62 | 0.75 | 0.83× |
| Fill and drain a map of 10,000 keys | 0.71 | 1.01 | 0.70× |
| Fill and drain a map of 20,000 keys | 0.84 | 1.53 | 0.55× |
| Fill and drain a map of 100,000 keys | 1.75 | 7.70 | 0.23× |
| Fill and drain a map of 200,000 keys | 2.86 | 17.01 | 0.17× |
| Fill and drain a map of 400,000 keys | 5.15 | 39.45 | 0.13× |
| Fill and drain a map of 1,000,000 keys | 13.70 | 110.19 | 0.12× |
| Move a 4,096-key window 1,000,000 times | 6.16 | 36.58 | 0.17× |

Every program ran on one thread except the row marked 8 threads, which had four CPUs to run on.
The smallest maps finish in under a millisecond, so startup is much of their time.

### Workloads from Blood's suite

These 13 workloads come from Blood's own suite. Mori was faster on 6 and Blood on 5. The other two were within 1% of each other.

| Workload (ms) | Mori | Blood | Mori / Blood |
|---|---:|---:|---:|
| Sum a list (`vec_sum_i64`) | 1.28 | 1.14 | 1.12× |
| Append to a growing list (`vec_push`) | 9.89 | 1.51 | 6.57× |
| Overwrite list elements (`vec_index_write`) | 1.11 | 1.11 | 1.00× |
| Sort integers (`vec_sort_u64`) | 1.84 | 1.41 | 1.31× |
| Heapsort by hand (`heapsort`) | 170.86 | 140.07 | 1.22× |
| Update particle records (`particles`) | 137.38 | 124.55 | 1.10× |
| Hand-written hash table (`hashmap`) | 11.47 | 14.94 | 0.77× |
| Filter, map and fold (`closure_hof_chain`) | 1.22 | 1.27 | 0.96× |
| Pass errors up through calls (`fails_propagate`) | 2.06 | 3.04 | 0.68× |
| Service dispatch (plain arithmetic in Mori) (`service_dispatch`) | 7.52 | 7.52 | 1.00× |
| Insert integer keys into a map (`map_insert_u64`) | 11.38 | 30.29 | 0.38× |
| Count words in a map (`map_count_words`) | 8.08 | 12.29 | 0.66× |
| Join strings (`str_join`) | 15.30 | 18.71 | 0.82× |

Appending to a growing list is Mori's weakest row. Most of that time goes to the system handing
over fresh memory: when glibc was told to keep freed blocks, the row took 2 to 2.5 ms in a separate check. Mori doesn't
set that, because keeping the blocks holds on to more memory. Without this row the average is 0.87×.

## Interpreted Mori, Python and Ruby

`mori run` is the interpreter used for development and tests.

| Workload (s) | Mori | Python | Ruby | Ruby with YJIT | Mori / Python | Mori / Ruby |
|---|---:|---:|---:|---:|---:|---:|
| Recursive calls (tak 30 20 10) | 3.53 | 2.62 | 2.63 | 0.39 | 1.35× | 1.34× |
| Build and walk 40 trees of depth 17 | 1.96 | 1.31 | 1.42 | 0.49 | 1.50× | 1.38× |
| Fibonacci, sum below 37 | 3.51 | 3.88 | 3.77 | 0.49 | 0.91× | 0.93× |
| Update a list, 100 × 100,000 | 0.74 | 0.35 | 0.57 | 0.40 | 2.12× | 1.29× |
| Update a list, 1,000 × 10,000 | 0.83 | 0.35 | 0.59 | 0.35 | 2.39× | 1.41× |
| Update a list, 10,000 × 1,000 | 1.10 | 0.34 | 0.59 | 0.33 | 3.25× | 1.88× |
| Edit distance, 60 words | 1.06 | 0.76 | 1.01 | 0.39 | 1.39× | 1.05× |
| Edit distance, 88 words | 74.44 | 55.75 | 57.06 | 20.44 | 1.34× | 1.30× |

The interpreter beat Python and Ruby only on Fibonacci. It falls furthest behind when updating a
long list, where each update copies part of the list so that other references keep the old value.
Python and Ruby change their lists in place. Ruby's YJIT compiler is off by default. With it on,
Mori took 3.72× as long on average.

## How this was measured

- **Machine:** a cloud VM with 4 Intel Xeon vCPUs and 16 GB of memory, running Ubuntu 24.04 on
  x86-64. No process was pinned to a CPU. Some rows varied by more than 30% between runs, so treat
  small gaps as ties.
- **Mori:** the release build of commit `411074d`, made with OCaml 5.5.2. Its compiler and runtime
  match `d80ed7e`.
- **Other languages:** GCC 13.3.0 (for C and for Mori's output), Go 1.27.5, Blood 0.0.30,
  CPython 3.14.11 and Ruby 4.1.0.
- **Timing:** each figure is the median wall time of a whole process, including startup and
  excluding compilation. The order of the languages was shuffled in every round, and every output
  was checked.
- **Rounds:** 11 for C and Go, 7 for messages, 15 for Blood programs and 11 for Blood's suite, each
  after one discarded warm-up round. The interpreter rows are 3 rounds without a warm-up, except
  the 88-word row, which ran once.
- **Builds:** the Blood comparisons use `--release` on both sides. The others use plain
  `mori build`, which optimizes at the same level. Blood's suite times the work inside the process.

The [raw samples](../bench/samples-2027-01-02.json) have every measurement, including C at `-O3`.
The [benchmark notes](../bench/README.md) cover earlier runs on other machines, memory use and a
three-day soak test.

## Run them yourself

Build Mori from source, then follow the [instructions](../bench/README.md#comparing-languages) for
the word list and the tools you need.

```sh
dune build --profile release
python3 bench/compare.py input.txt
python3 bench/blood/compare.py --blood /path/to/blood --runs 15
python3 bench/blood/bvr.py /path/to/blood-source --blood /path/to/blood --runs 11
```

`bench/compare.py` reports the best of three runs. The figures here use medians over shuffled
rounds, add the YJIT and `-O3` columns, and leave out the Blood suite's command-line rows.
