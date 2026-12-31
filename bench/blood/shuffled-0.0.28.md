# Shuffled map writes, error propagation, filters and particles

31 December 2026 · Apple M4 Pro · Blood 0.0.28 · [Raw samples](m4-pro-0.0.28-shuffled.json)

**Mori won all 51 rounds on shuffled writes.** Its median fell from
17.833 to 14.005 ms for 4,194,304 writes. Blood took 16.424 ms.
The change to integer probing in `f2d141d` improved
[random writes on Ryzen](ryzen-0.0.28.md#integer-writes-and-joins)
but slowed shuffled writes on Apple silicon. This run compares the new
compiler and `65b2cc1`, which includes that change, with Blood on the
same M4 Pro. The new compiler has yet to be measured on x86-64.

## Blood's BVR suite

Mori had a lower median on 8 of 13 [shared rows](../rows.mori).
The geometric mean of Mori time divided by Blood time went from
1.007 to 0.827. That is 17.8% less time than the previous Mori build
and 17.3% less than Blood. Each row counts once. No additional
controls, rechecks or process startup costs enter this comparison.

| Workload | Previous ms | New ms | Blood ms | Mori time change | New Mori / Blood | Mori wins vs Blood |
|---|---:|---:|---:|---:|---:|---:|
| `vec_sum_i64` | 0.332 | 0.336 | 0.329 | +1.2% | 1.022× | 8/21 |
| `vec_push` | 0.426 | 0.422 | 1.506 | -0.9% | 0.280× | 21/21 |
| `vec_index_write` | 0.503 | 0.502 | 0.994 | -0.2% | 0.505× | 21/21 |
| `vec_sort_u64` | 0.654 | 0.653 | 0.710 | -0.2% | 0.919× | 21/21 |
| `heapsort` | 96.460 | 92.304 | 58.121 | -4.3% | 1.588× | 0/21 |
| `particles` | 209.012 | 157.093 | 100.987 | -24.8% | 1.556× | 0/21 |
| `hashmap` | 6.623 | 6.732 | 4.107 | +1.6% | 1.639× | 0/21 |
| `closure_hof_chain` | 1.456 | 0.642 | 0.771 | -55.9% | 0.833× | 21/21 |
| `fails_propagate` | 3.807 | 1.186 | 1.688 | -68.8% | 0.702× | 21/21 |
| `service_dispatch` | 6.150 | 6.182 | 6.171 | +0.5% | 1.002× | 12/21 |
| `map_insert_u64` | 6.619 | 6.588 | 16.810 | -0.5% | 0.392× | 21/21 |
| `map_count_words` | 6.827 | 5.286 | 7.446 | -22.6% | 0.710× | 21/21 |
| `str_join` | 12.734 | 12.766 | 13.140 | +0.3% | 0.972× | 20/21 |

Mori overtook Blood on error propagation and the filter, map and fold
chain, winning all 21 rounds on each. Particles took 24.8% less time,
with Blood still ahead. Service dispatch was close, and its
Mori port computes the arithmetic directly. The `hashmap` row builds a
table from two lists. Only `map_insert_u64` and `map_count_words`
exercise the built-in maps in this table.

## Integer writes

The first six controls each write to 1,024 fresh maps. The
[earlier comparison](nonlinear-0.0.28.md#how-the-controls-work)
describes their key order. The last two make five million writes to one
map. They generate the same sequence in each language with seed 912,
use the upper 32 bits of each next word modulo the key count and write
the iteration number starting at one. The timing includes generating
keys and folding the map size and every final value in key order. An
independent Python list supplies the reference checksum.

| Workload | Previous ms | New ms | Blood ms | Mori time change | New Mori / Blood | Mori wins vs Blood |
|---|---:|---:|---:|---:|---:|---:|
| Shuffled each pass · 256 keys | 17.833 | 14.005 | 16.424 | -21.5% | 0.853× | 51/51 |
| Permuted · 4,096 keys | 16.772 | 15.246 | 21.335 | -9.1% | 0.715× | 31/31 |
| Same order · 256 keys | 7.857 | 7.613 | 14.356 | -3.1% | 0.530× | 31/31 |
| Changing step between passes · 256 keys | 12.606 | 11.841 | 16.457 | -6.1% | 0.720× | 31/31 |
| Nonlinear · 256 keys | 12.707 | 11.985 | 16.982 | -5.7% | 0.706× | 31/31 |
| Increasing gaps · 4,096 keys | 8.141 | 8.249 | 20.650 | +1.3% | 0.399× | 31/31 |
| Random · 256 keys | 11.256 | 8.840 | 11.784 | -21.5% | 0.750× | 51/51 |
| Random · 100,000 keys | 16.692 | 12.230 | 26.618 | -26.7% | 0.459× | 51/51 |

The 90th percentile is the 46th of 51 process medians in ascending order.

| Random writes | Previous p90 ms | New p90 ms | Blood p90 ms |
|---|---:|---:|---:|
| 256 keys | 28.540 | 9.015 | 11.994 |
| 100,000 keys | 31.168 | 12.469 | 27.020 |

### Random keys spread across a wider range

Multiplying each key by 2,654,435,761 for both writes and readback
forces hashing. The keys remain distinct, the final values stay in
the same order and the checksums match the dense runs.

| Workload | Previous ms | New ms | Blood ms | Mori time change | New Mori / Blood | Mori wins vs Blood |
|---|---:|---:|---:|---:|---:|---:|
| Spaced · 256 keys | 18.793 | 14.578 | 11.919 | -22.4% | 1.223× | 0/21 |
| Spaced · 100,000 keys | 30.040 | 29.831 | 26.799 | -0.7% | 1.113× | 0/21 |

Blood won all 21 rounds at each size when the keys were spread out.
Mori cut its own time by 22.4% on the small table and 0.7% on the
large one. It still took 22.3% and 11.3% longer than Blood, respectively.

## What changed

- The [integer map setter](../../runtime/rt_map.c) can use a nonnegative
  key as its slot when every live key fits in the existing index.
  The slot still points to the entry in insertion order. A key outside
  that range switches the map back to hashing. The runtime only tries
  direct indexing again when it already needs to rebuild the index.
  For small hashed tables with 16-bit slots on AArch64, Mori skips the
  first collision without a branch. Wide tables and other architectures
  retain the loop that branches at each probe. Reads and writes to
  hashed integer maps without gaps share the small probe loop.
- For a small recursive function returning a tag and fields,
  [the compiler](../../lib/native/countdown.ml) can emit one function
  per known nonzero step so the C compiler can inline the calls. It
  requires a literal count from 1 through 12, a zero test and a single
  direct call at the previous count in a body of at most 48 instructions.
  The zero case, overflow checks and crash sites stay in place.
- [Filtering](../../lib/native/walk.ml) a list of sized integers or floats
  writes each candidate to the next free position and advances the count
  only when the predicate accepts it. The predicate still runs once
  per input, in order. The private output reserves eight bytes per input
  element up front, which raises peak memory for sparse filters. The
  [runtime](../../runtime/rt_list.c) shrinks larger sparse results before
  returning them.
- [Record reads](../../lib/native/emit.ml) can check multiple integer
  fields together. When a list and its element are uniquely owned and
  all old and new integer fields fit in immediate values, an
  [update](../../lib/native/loose.ml) can write the fields together.
  Large integers and shared records keep the general path.

## Checking earlier gains

The first eight rows ran together for another 41 rounds per row.
A separate 41 rounds covered the hand-written hash table, vector sum
and service dispatch. The last row omits the per-byte checksum from
both copies of string join and runs for 31 rounds.

| Workload | Previous ms | New ms | Blood ms | Mori time change | New Mori / Blood | Mori wins vs Blood |
|---|---:|---:|---:|---:|---:|---:|
| str_join | 12.527 | 12.505 | 12.837 | -0.2% | 0.974× | 39/41 |
| closure_hof_chain | 1.395 | 0.628 | 0.717 | -55.0% | 0.876× | 41/41 |
| fails_propagate | 3.670 | 1.151 | 1.643 | -68.6% | 0.701× | 41/41 |
| vec_push | 0.414 | 0.414 | 1.452 | 0.0% | 0.285× | 41/41 |
| vec_sort_u64 | 0.656 | 0.658 | 0.716 | +0.3% | 0.919× | 41/41 |
| vec_index_write | 0.503 | 0.502 | 0.981 | -0.2% | 0.512× | 41/41 |
| map_insert_u64 | 6.584 | 6.575 | 16.541 | -0.1% | 0.397× | 41/41 |
| map_count_words | 6.623 | 5.137 | 7.286 | -22.4% | 0.705× | 41/41 |
| hashmap | 4.402 | 4.383 | 3.230 | -0.4% | 1.357× | 0/41 |
| vec_sum_i64 | 0.333 | 0.334 | 0.331 | +0.3% | 1.011× | 21/41 |
| service_dispatch | 5.445 | 5.432 | 5.418 | -0.2% | 1.003× | 13/41 |
| Join and fold only lengths | 2.003 | 2.003 | 3.206 | 0.0% | 0.625× | 31/31 |

Mori kept its lead on all eight rows in the first group. String join
won 39 of 41 rounds. Each of the other seven won all 41. The small
slowdowns for the hand-written hash table and service dispatch in the
full suite reversed on the recheck. Vector sum still took 0.3% longer
than the previous compiler. Blood kept a lower median on all three.

Of the remaining controls, increasing gaps took 1.3% longer than the
previous build while still winning all 31 rounds against Blood. The
fresh-string test below took 1.0% longer than the previous build.

These additional checks compare the two Mori compilers only.
The 65,536-key case crosses the transition from 16-bit to 32-bit slots.
The readback test checks every entry after insertion. In the first build
it rose from 38.689 to 41.527 ms. After sharing the probe loop with
the integer setter, it fell to 33.308 ms against 39.003 ms on a fresh run.
The first build contributes only to the separately labeled initial
readback samples.

| Workload | Previous ms | New ms | Time change | New Mori wins |
|---|---:|---:|---:|---:|
| Repeat first key | 8.140 | 7.744 | -4.9% | 30/41 |
| Repeat 74th key | 8.127 | 7.831 | -3.6% | 31/41 |
| Cycle over 257 keys | 8.580 | 8.282 | -3.5% | 28/31 |
| Increasing gaps with readback | 39.003 | 33.308 | -14.6% | 31/31 |
| 65,536 permuted keys | 34.533 | 34.268 | -0.8% | 24/31 |
| Fresh strings, wall time | 21.161 | 21.377 | +1.0% | 16/41 |

## Whole programs and the edit loop

The [paired runner](compare.py) includes process startup. Across the
first 22 rows Mori led on 21 and was 2.00× as fast by geometric mean.
Excluding the [specialized Fibonacci case](README.md#recursive-fibonacci)
gives 1.82×. Mori won all four CLI comparisons in the last four rows.
This suite includes seven drain sizes. The shortest runs are close to
the empty process time.

| Workload | Mori ms | Blood ms | Faster by time ratio | Mori wins |
|---|---:|---:|---:|---:|
| `fibonacci 37 (1T)` | 6.456 | 90.706 | Mori 14.05× | 31/31 |
| `mandelbrot 800 (1T)` | 34.253 | 107.737 | Mori 3.15× | 31/31 |
| `parallel 8 grid 800 (1T)` | 37.348 | 107.948 | Mori 2.89× | 31/31 |
| `parallel 8 grid 800 (8T)` | 7.932 | 16.848 | Mori 2.12× | 31/31 |
| `bulk split 256 256 5000 (1T)` | 46.220 | 49.644 | Mori 1.07× | 29/31 |
| `bulk encode 256 256 3000 (1T)` | 15.616 | 36.165 | Mori 2.32× | 31/31 |
| `encode short 400000 (1T)` | 14.692 | 21.533 | Mori 1.47× | 31/31 |
| `encode ascii 3000 (1T)` | 19.754 | 39.889 | Mori 2.02× | 31/31 |
| `encode mixed 3000 (1T)` | 35.717 | 88.708 | Mori 2.48× | 31/31 |
| `bulk hex 256 256 4000 (1T)` | 10.780 | 14.633 | Mori 1.36× | 31/31 |
| `hex 32 400000 (1T)` | 4.986 | 7.901 | Mori 1.58× | 31/31 |
| `hex 65536 4000 (1T)` | 22.521 | 25.979 | Mori 1.15× | 31/31 |
| `events (1T)` | 11.506 | 14.801 | Mori 1.29× | 31/31 |
| `events reversed (1T)` | 13.926 | 19.670 | Mori 1.41× | 31/31 |
| `drain 5000 (1T)` | 2.613 | 2.583 | Blood 1.01× | 13/31 |
| `drain 10000 (1T)` | 2.445 | 2.530 | Mori 1.03× | 23/31 |
| `drain 20000 (1T)` | 2.528 | 2.772 | Mori 1.10× | 30/31 |
| `drain 100000 (1T)` | 3.082 | 5.131 | Mori 1.66× | 31/31 |
| `drain 200000 (1T)` | 3.817 | 7.809 | Mori 2.05× | 31/31 |
| `drain 400000 (1T)` | 4.863 | 13.905 | Mori 2.86× | 31/31 |
| `drain 1000000 (1T)` | 7.560 | 31.809 | Mori 4.21× | 31/31 |
| `churn 1000000 4096 (1T)` | 6.163 | 25.520 | Mori 4.14× | 31/31 |
| `check after edit (n=1)` | 5.657 | 20.716 | Mori 3.66× | 31/31 |
| `check after edit (n=1000)` | 17.141 | 41.923 | Mori 2.45× | 31/31 |
| `test after edit` | 6.853 | 163.285 | Mori 23.83× | 31/31 |
| `test unchanged` | 5.532 | 6.614 | Mori 1.20× | 31/31 |

### Separate drain controls

| Workload | Mori ms | Blood ms | Faster by time ratio | Mori wins |
|---|---:|---:|---:|---:|
| `drain 0 (1T)` | 2.589 | 2.585 | Blood 1.00× | 13/31 |
| `drain 5000 (1T)` | 2.443 | 2.383 | Blood 1.03× | 13/31 |
| `drain 10000 (1T)` | 2.673 | 2.735 | Mori 1.02× | 19/31 |
| `drain 20000 (1T)` | 2.564 | 2.810 | Mori 1.10× | 30/31 |
| `drain 100000 (1T)` | 3.165 | 5.154 | Mori 1.63× | 31/31 |
| `repeat-drain 10000 100 1 (1T)` | 6.861 | 20.495 | Mori 2.99× | 31/31 |
| `repeat-drain 10000 100 3 (1T)` | 6.991 | 20.632 | Mori 2.95× | 31/31 |
| `repeat-drain 5000 200 1 (1T)` | 6.606 | 20.319 | Mori 3.08× | 31/31 |

## Reproduce

Apple M4 Pro, 24 GiB, arm64 macOS 27.2.1, Apple Clang 21.0.0,
OCaml 5.5.2, Dune 3.25.0 and Python 3.9.6. Set `baseline` to the
release compiler at `65b2cc1`. Set `blood` to the macOS arm64
[Blood 0.0.28 executable](https://github.com/anomalyco/blood/releases/tag/v0.0.28)
and `src` to the [matching source](https://github.com/anomalyco/blood/tree/v0.0.28).

The [BVR runner](bvr.py) uses private source copies for controls and
separate compiler caches. The 13 original rows use unchanged source.
Each round shuffles fresh processes with seed 912. The first round for
each row is discarded. Each BVR sample is the middle of five internal
times. The tables give medians across rounds in milliseconds. A negative
time change means less time for Mori. The runners check outputs or
checksums on every invocation. All runs use one thread except the
eight-thread grid. The machine ran without CPU pinning.

```sh
opam exec --switch=. -- dune build --profile release bin/main.exe
out=$(mktemp -d)
export BLOOD_OFFLINE=1 MORI_THREADS=1
compare_bvr() {
  HOME="$out" python3 -B bench/blood/bvr.py "$src" --blood "$blood" --baseline "$baseline" "$@"
}
compare_bvr --shuffled-insert --runs 51 --samples "$out/shuffled.json"
for keys in 256 100000
do
  compare_bvr --random-writes "$keys" --runs 51 --samples "$out/random$keys.json"
done
compare_bvr --runs 21 --samples "$out/bvr.json"
for order in permuted repeated changing nonlinear irregular
do
  compare_bvr "--$order-insert" --runs 31 --samples "$out/$order.json"
done
compare_bvr --join-length --runs 31 --samples "$out/length.json"
HOME="$out" python3 -B bench/blood/compare.py --blood "$blood" --runs 31 --samples "$out/native.json"
HOME="$out" python3 -B bench/blood/compare.py --blood "$blood" --drain --runs 31 --samples "$out/drain.json"
compare_bvr --row str_join --row closure_hof_chain --row fails_propagate \
  --row vec_push --row vec_sort_u64 --row vec_index_write --row map_insert_u64 \
  --row map_count_words --runs 41 --samples "$out/focus.json"
compare_bvr --row hashmap --row vec_sum_i64 --row service_dispatch \
  --runs 41 --samples "$out/recheck.json"
```

For the [additional Mori checks](nonlinear-0.0.28.md#reproduce), run
41 pairs for the single-key and fresh-string tests and 31 pairs for
the 257-key, read and wide cases. For the two spaced controls, run
the same random-write generator with 21 rounds, multiplying `key`
in the insert and `k` in the lookup by 2654435761 in both temporary
programs. The Python reference still indexes by the original key.
