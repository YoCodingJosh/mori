# Particles and heapsort against Blood 0.0.28

31 December 2026 · Apple M4 Pro · [Previous run](shuffled-0.0.28.md) · [Raw samples](m4-pro-0.0.28-particles.json)

**Mori won all 36 rounds on each target**, including 15 repeat rounds,
against both Blood and Mori at `e5a6e2e`. In the full suite, particles
went from 152.242 to 64.882 ms, 34.5% less time than Blood. Heapsort
went from 98.676 to 56.909 ms, 7.3% less than Blood. The suite uses
release builds of the same [13 shared workloads](../rows.mori) as
the previous run.

## Shared BVR suite

Mori's median was lower than Blood's on 12 of 13 rows. The previous
compiler led on 10 in the same run. Each row has equal weight in
the geometric mean of the time ratios. The new compiler took
10.6% less time than the previous one and 27.1% less than Blood.
Only this table contributes to those numbers.

| Workload | Previous ms | New ms | Blood ms | Change vs previous | New / Blood | Wins vs previous | Wins vs Blood |
|---|---:|---:|---:|---:|---:|---:|---:|
| `vec_sum_i64` | 0.384 | 0.379 | 0.392 | -1.3% | 0.966× | 10/21 | 11/21 |
| `vec_push` | 0.430 | 0.430 | 1.523 | 0.0% | 0.282× | 11/21 | 21/21 |
| `vec_index_write` | 0.520 | 0.512 | 1.018 | -1.5% | 0.503× | 12/21 | 21/21 |
| `vec_sort_u64` | 0.672 | 0.668 | 0.733 | -0.6% | 0.911× | 10/21 | 21/21 |
| `heapsort` | 98.676 | 56.909 | 61.367 | -42.3% | 0.927× | 21/21 | 21/21 |
| `particles` | 152.242 | 64.882 | 99.120 | -57.4% | 0.655× | 21/21 | 21/21 |
| `hashmap` | 4.912 | 4.776 | 3.649 | -2.8% | 1.309× | 12/21 | 0/21 |
| `closure_hof_chain` | 0.636 | 0.638 | 0.729 | +0.3% | 0.875× | 9/21 | 21/21 |
| `fails_propagate` | 1.188 | 1.196 | 1.708 | +0.7% | 0.700× | 8/21 | 21/21 |
| `service_dispatch` | 5.707 | 5.678 | 5.728 | -0.5% | 0.991× | 10/21 | 10/21 |
| `map_insert_u64` | 6.587 | 6.662 | 16.850 | +1.1% | 0.395× | 12/21 | 21/21 |
| `map_count_words` | 5.222 | 5.201 | 7.388 | -0.4% | 0.704× | 13/21 | 21/21 |
| `str_join` | 12.638 | 12.651 | 12.991 | +0.1% | 0.974× | 10/21 | 21/21 |

The two narrow leads on vector sum and service dispatch split the rounds
nearly evenly. The service dispatch port performs the arithmetic directly.
The hand-written `hashmap` uses two lists. The two rows starting with
`map_` measure the built-in maps. Blood won the hand-written table
in every round.

## What changed

### Particles

The [compiler](../../lib/native/record_loop.ml) recognizes repeated
passes that replace each record in a fixed list prefix using its own
integer fields and scalar arithmetic. It copies the fields into a
contiguous array once, runs the passes there in order and writes the
result back through the [usual list setter](../../lib/native/loose.ml).
This removes the per-step record lookups and ownership tests. Checked
arithmetic keeps its source locations. Other references to the input
list or its records still see the original values.

The temporary array holds 128 KiB for 4,096 records with four integer
fields each. The compiler uses the ordinary loop for fewer than eight
passes or more than 8 MiB of temporary data. It also keeps that path
for an invalid prefix, reads of neighboring records, extra effects or
scheduler ticks. [Tests](../../test/cram/build-fields.t) compare
compiled output and errors with the interpreter.

### Heapsort

The [loop analysis](../../lib/native/bounds.ml) can now check once
that a list of integers is uniquely owned and holds only small values,
even when the next index depends on a comparison. The [generated C](../../lib/native/emit.ml)
still checks every index it cannot prove safe. Small integers carry a
tag in the low bit, so signed comparison of the tagged words preserves
their order. Swaps can move the words directly. Storing a value too
large to fit resumes the ordinary loop after that store.

For an array-backed binary tree, a loop carrying a parent index can
read its children at `k = 2 * parent + 1` and `k + 1`. While comparing
them, Mori asks the processor to fetch the cache line at `4 * k + 3`
if that index is in range. This is the first of the eight possible
nodes two levels below those children. [Tests](../../test/cram/build.t)
cover missing children, invalid indices, overflow, aliases and the
boundaries of the small integer representation.

## Repeat runs and different input sizes

The original heapsort uses 1,048,576 integers. The particle simulation
advances 4,096 records by 20,000 steps. Both ran for
another 15 rounds at their original sizes.

| Workload | Previous ms | New ms | Blood ms | Change vs previous | New / Blood | Wins vs previous | Wins vs Blood |
|---|---:|---:|---:|---:|---:|---:|---:|
| `heapsort` | 90.851 | 53.383 | 56.659 | -41.2% | 0.942× | 15/15 | 15/15 |
| `particles` | 147.759 | 64.145 | 96.303 | -56.6% | 0.666× | 15/15 | 15/15 |

Both leads held. Heapsort took 5.8% less time than Blood in the
repeat run, and particles took 33.4% less.

For each of the following rows, only the input sizes in the temporary
copies changed. Every row ran for 15 rounds. The previous Mori build
lost every round to the new one on these inputs.

| Workload | Previous ms | New ms | Blood ms | Change vs previous | New / Blood | Wins vs previous | Wins vs Blood |
|---|---:|---:|---:|---:|---:|---:|---:|
| Heap · 131,071 integers | 7.472 | 4.982 | 4.792 | -33.3% | 1.040× | 15/15 | 0/15 |
| Particles · 12,345 × 512 steps | 12.088 | 5.864 | 7.684 | -51.5% | 0.763× | 15/15 | 15/15 |
| Heap · 700,000 integers | 58.182 | 36.784 | 36.861 | -36.8% | 0.998× | 15/15 | 7/15 |
| Particles · 65,537 × 32 steps | 6.396 | 4.566 | 3.048 | -28.6% | 1.498× | 15/15 | 0/15 |

The lead over Blood depends on size. Blood won the smaller heap in
all 15 rounds. The 700,000-element heap was close enough for the median
and round count to favor different compilers. Mori led with 512 steps
per particle. Blood led with only 32 steps, where setup and writeback
account for a larger share of the work.

## Regression checks

The [integer write and join controls](shuffled-0.0.28.md#integer-writes)
ran for 21 rounds each.

| Workload | Previous ms | New ms | Blood ms | Change vs previous | New / Blood | Wins vs previous | Wins vs Blood |
|---|---:|---:|---:|---:|---:|---:|---:|
| Shuffled | 13.826 | 13.831 | 16.240 | 0.0% | 0.852× | 10/21 | 21/21 |
| Permuted | 15.170 | 15.185 | 21.474 | +0.1% | 0.707× | 8/21 | 21/21 |
| Increasing gaps | 8.283 | 8.214 | 20.237 | -0.8% | 0.406× | 8/21 | 21/21 |
| Same order | 7.514 | 7.504 | 14.217 | -0.1% | 0.528× | 9/21 | 21/21 |
| Changing step | 11.513 | 11.557 | 16.125 | +0.4% | 0.717× | 10/21 | 21/21 |
| Nonlinear | 11.756 | 11.799 | 16.747 | +0.4% | 0.705× | 9/21 | 21/21 |
| Random · 256 keys | 9.029 | 8.983 | 12.032 | -0.5% | 0.747× | 12/21 | 21/21 |
| Random · 100,000 keys | 12.422 | 12.470 | 27.213 | +0.4% | 0.458× | 10/21 | 21/21 |
| Join and fold lengths | 1.939 | 1.986 | 3.095 | +2.4% | 0.642× | 7/21 | 21/21 |

Mori won all 21 rounds of each control against Blood. All eight
integer-write medians were within 1% of the previous Mori build.
Joining strings and folding just the lengths took 2.4% longer than
before, so we checked that case again.

The first seven rows below ran for another 31 rounds each. The final row
repeats the length-only join control for 41 rounds.

| Workload | Previous ms | New ms | Blood ms | Change vs previous | New / Blood | Wins vs previous | Wins vs Blood |
|---|---:|---:|---:|---:|---:|---:|---:|
| `vec_sum_i64` | 0.350 | 0.342 | 0.341 | -2.3% | 1.004× | 18/31 | 17/31 |
| `service_dispatch` | 5.495 | 5.497 | 5.484 | 0.0% | 1.002× | 14/31 | 14/31 |
| `hashmap` | 4.266 | 4.318 | 3.183 | +1.2% | 1.357× | 9/31 | 0/31 |
| `map_insert_u64` | 6.336 | 6.329 | 16.291 | -0.1% | 0.388× | 15/31 | 31/31 |
| `str_join` | 12.024 | 12.075 | 12.291 | +0.4% | 0.982× | 15/31 | 27/31 |
| `closure_hof_chain` | 0.610 | 0.610 | 0.697 | 0.0% | 0.875× | 14/31 | 31/31 |
| `fails_propagate` | 1.155 | 1.153 | 1.644 | -0.2% | 0.701× | 18/31 | 31/31 |
| Join and fold lengths | 1.951 | 1.983 | 3.106 | +1.6% | 0.638× | 17/41 | 41/41 |

Blood edged ahead on vector sum and service dispatch by less than 0.5%
each. The hand-written table took 2.8% less time than the previous
Mori build in the full suite and 1.2% more here. Blood led on that
workload in all 52 rounds.

The length-only join still took 1.6% longer than before. The full
string join with the byte checksum took 0.4% longer. Both stayed
ahead of Blood. The two Mori compilers emitted identical C for the
join function in each case. With the other rows and their setup
removed, each entire C program was byte-for-byte identical across
compilers. The cause of the timing difference in the suite is unclear.

## Whole programs and CLI

The [whole-program comparison](compare.py) includes process startup.
Mori led on 21 of 22 programs and was 1.98× as fast by geometric
mean. Excluding the [specialized Fibonacci program](README.md#recursive-fibonacci)
gives 1.81×. Seven rows measure draining a map at different sizes.

| Workload | Mori ms | Blood ms | Mori / Blood | Mori wins |
|---|---:|---:|---:|---:|
| `fibonacci 37 (1T)` | 6.547 | 90.688 | 0.072× | 21/21 |
| `mandelbrot 800 (1T)` | 34.508 | 102.804 | 0.336× | 21/21 |
| `parallel 8 grid 800 (1T)` | 36.280 | 98.636 | 0.368× | 21/21 |
| `parallel 8 grid 800 (8T)` | 8.706 | 17.927 | 0.486× | 21/21 |
| `bulk split 256 256 5000 (1T)` | 45.742 | 48.818 | 0.937× | 21/21 |
| `bulk encode 256 256 3000 (1T)` | 14.469 | 34.303 | 0.422× | 21/21 |
| `encode short 400000 (1T)` | 15.043 | 22.058 | 0.682× | 21/21 |
| `encode ascii 3000 (1T)` | 19.754 | 39.458 | 0.501× | 21/21 |
| `encode mixed 3000 (1T)` | 35.384 | 86.935 | 0.407× | 21/21 |
| `bulk hex 256 256 4000 (1T)` | 10.763 | 14.580 | 0.738× | 21/21 |
| `hex 32 400000 (1T)` | 4.785 | 7.674 | 0.623× | 21/21 |
| `hex 65536 4000 (1T)` | 22.646 | 25.911 | 0.874× | 21/21 |
| `events (1T)` | 11.744 | 15.196 | 0.773× | 21/21 |
| `events reversed (1T)` | 13.793 | 19.460 | 0.709× | 21/21 |
| `drain 5000 (1T)` | 2.689 | 2.625 | 1.024× | 12/21 |
| `drain 10000 (1T)` | 2.393 | 2.513 | 0.952× | 17/21 |
| `drain 20000 (1T)` | 2.485 | 2.772 | 0.896× | 21/21 |
| `drain 100000 (1T)` | 3.322 | 5.303 | 0.626× | 21/21 |
| `drain 200000 (1T)` | 4.124 | 8.074 | 0.511× | 21/21 |
| `drain 400000 (1T)` | 5.053 | 13.937 | 0.363× | 21/21 |
| `drain 1000000 (1T)` | 7.607 | 32.588 | 0.233× | 21/21 |
| `churn 1000000 4096 (1T)` | 6.097 | 25.541 | 0.239× | 21/21 |

Mori led on 4 of 4 CLI comparisons, timed separately.

| Workload | Mori ms | Blood ms | Mori / Blood | Mori wins |
|---|---:|---:|---:|---:|
| `check after edit (n=1)` | 5.781 | 20.421 | 0.283× | 21/21 |
| `check after edit (n=1000)` | 17.094 | 40.858 | 0.418× | 21/21 |
| `test after edit` | 7.292 | 151.664 | 0.048× | 21/21 |
| `test unchanged` | 5.629 | 6.647 | 0.847× | 20/21 |

## Reproduce

Apple M4 Pro, 24 GiB, arm64 macOS 27.2.1, Apple Clang 21.0.0,
OCaml 5.5.2, Dune 3.25.0 and Python 3.9.6. This is a single machine
without CPU pinning. The changes have yet to be measured on x86-64.

The [BVR runner](bvr.py) launches a fresh process for each compiler in
each round, shuffling their order with seed 912. It discards the first
round for each row. A BVR sample is the median of five in-process times.
Each table reports the median across samples, in milliseconds. A lower
time wins. A negative change means Mori took less time than at
`e5a6e2e`. Wins count individual rounds, so they can differ from the
ordering of the medians. Whole-program and CLI samples are wall times.
The runners check each output or checksum. All programs use one thread
except for the eight-thread grid.

Set `baseline` to an absolute path to the release compiler built at
`e5a6e2e`, `blood` to the [macOS arm64 release](https://github.com/anomalyco/blood/releases/tag/v0.0.28)
and `src` to the [matching Blood sources](https://github.com/anomalyco/blood/tree/v0.0.28).
Run from the Mori repository root.

```sh
opam exec --switch=. -- dune build --profile release bin/main.exe
out=$(mktemp -d)
export HOME="$out" BLOOD_OFFLINE=1 MORI_THREADS=1 BLOOD_THREADS=1
compare_bvr() {
  python3 -B bench/blood/bvr.py "$src" --blood "$blood" --baseline "$baseline" "$@"
}
compare_bvr --runs 21 --samples "$out/bvr.json"
# Run the alternate sizes described below in separate copies.
for order in shuffled permuted irregular repeated changing nonlinear
do
  compare_bvr "--$order-insert" --runs 21 --samples "$out/$order.json"
done
for keys in 256 100000
do
  compare_bvr --random-writes "$keys" --runs 21 --samples "$out/random$keys.json"
done
compare_bvr --join-length --runs 21 --samples "$out/length.json"
python3 -B bench/blood/compare.py --blood "$blood" --runs 21 --samples "$out/native.json"
compare_bvr --row heapsort --row particles --runs 15 --samples "$out/focus.json"
compare_bvr --row vec_sum_i64 --row service_dispatch --row hashmap --row map_insert_u64 \
  --row str_join --row closure_hof_chain --row fails_propagate --runs 31 --samples "$out/recheck.json"
compare_bvr --join-length --runs 41 --samples "$out/joincheck.json"
```

For the size checks, repeat the two-row command with separate copies
of Mori and Blood. Change the `heapsort` and `particles` arguments in
`bench/rows.mori` and the corresponding `N_HEAPSORT`, `N_PARTICLES`
and `STEPS_PARTICLES` in Blood's `bench/bvr/suite.blood`. Replace
the two entries in that copy of `bench/bvr/sums.tsv` with the
checksums below. An independent Python calculation sorted the generated
integers and summed each value times its one-based position. It advanced
each particle for all its steps before moving to the next particle, then
folded the four final fields in input order. Both checksums use 64-bit
wrapping arithmetic.

| Heap size | Particle count | Steps | Heap checksum | Particle checksum |
|---:|---:|---:|---:|---:|
| 131,071 | 12,345 | 512 | `3080553077502608465` | `18170767931469606840` |
| 700,000 | 65,537 | 32 | `13925652222350535331` | `7805614871758060420` |
