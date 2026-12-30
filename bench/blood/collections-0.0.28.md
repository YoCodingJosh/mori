# Native collections and Blood 0.0.28

30 December 2026 · Apple M4 Pro · [Before](0.0.28.md) · [Raw samples](m4-pro-0.0.28-collections.json)

**Mori overtook Blood on repeated string-key updates and range appends.**
Blood led on 11 of 13 ported BVR rows. The geometric mean of Mori time
divided by Blood time fell from 2.36× to 1.47×. That closes
**65% of the gap to parity** across the 13 rows, weighting each equally.
The calculation uses `(old ratio − new ratio) / (old ratio − 1)` on unrounded
values. These are two runs on the same machine. The direct pairs below
measure the effect of the Mori changes separately.

## How much faster is Mori?

These measurements pair Mori at `f584297` with the same compiler plus the native
collection changes. The [benchmark programs](../rows.mori) stayed identical.
Each row had 21 shuffled pairs after a warm-up pair. The optimized binary had
the lower time in every pair on all four targets.

| Workload | Before (ms) | After (ms) | Speedup | Time saved |
|---|---:|---:|---:|---:|
| Append four million integers (`vec_push`) | 6.410 | 0.404 | 15.87× | 93.7% |
| Four million masked writes (`vec_index_write`) | 2.251 | 1.219 | 1.85× | 45.8% |
| Sort UInt64 batches (`vec_sort_u64`) | 2.393 | 1.158 | 2.07× | 51.6% |
| Count words (`map_count_words`) | 51.046 | 6.592 | 7.74× | 87.1% |
| [Fresh string keys](fresh-keys.mori) | 26.499 | 22.044 | 1.20× | 16.8% |
| Integer insert control (`map_insert_u64`) | 37.523 | 37.022 | 1.01× | 1.3% |

The other eight BVR rows changed little in direct pairs. Their medians
ranged from 2.1% faster to 0.6% slower. Two rows looked slower when comparing
different sessions, so we checked them against the old binary on the same run.
Heapsort went from 88.618 to 88.070 ms and particles from 192.945 to 189.527 ms.
The new build won 11 and 12 of those 21 pairs respectively. Across all 13 BVR
rows the geometric mean of after / before was 0.621, a 38% reduction in time.
The fresh-key control is separate.

**Why key reuse matters.** BVR does two million updates using the same 256
string objects. A process-local string can remember its last entry position
in an existing 16-bit field. [Reads and writes](../../runtime/prims.h) check
the live range and key before reusing the position. A stale hint falls back to
the [usual table lookup](../../runtime/rt_map.c). The first 65,535 positions
can be remembered. Static strings and strings shared across actors receive
no new hints. Updates still copy shared maps.

The fresh-key control splits a string 2,000 times, then counts 256 new keys per
split. A successful read can help the following write, but each new key still
needs its first lookup. This row includes splitting, allocation and process
startup. It improved in all 21 pairs. Integer insertion was close, with 15
of 21 pairs favoring the new build. Only the string setter records positions
on insertion.

**Which loops benefit.** When a [counted loop](../../lib/native/counted_loop.ml)
only appends its counter, Mori reserves space once and fills consecutive
integers together. A loop with other work or actor scheduling checks still
takes individual steps. For [masked indices](../../lib/native/bounds.ml),
a nonnegative constant mask can bound an index for the whole loop. Short or
shared lists retain the checked path when needed.

**What changed in sorting.** An identity key function can reuse the input
as its key list. For 1,024 to 8,192 numeric values, the [sort](../../runtime/rt_sort.c)
can group by the top 12 bits and finish small groups with insertion sort.
Crowded groups fall back to byte-wise radix sorting. BVR uses batches of
4,096 mixed UInt64 values.

## Comparing the release builds

The [BVR runner](bvr.py) paired the optimized Mori build with Blood 0.0.28
(`43475fb3`). Blood ran its original code, including the in-place word-count
update. These are separate runs from the direct comparison above.
A ratio below 1 means Mori took less time.

| BVR row | Mori ms | Blood ms | Mori / Blood | Mori first in 21 pairs |
|---|---:|---:|---:|---:|
| `vec_sum_i64` | 0.350 | 0.331 | 1.057× | 5 |
| `vec_push` | 0.413 | 1.448 | 0.285× | 21 |
| `vec_index_write` | 1.217 | 0.953 | 1.278× | 0 |
| `vec_sort_u64` | 1.106 | 0.695 | 1.591× | 0 |
| `heapsort` | 98.147 | 55.849 | 1.757× | 0 |
| `particles` | 201.845 | 95.044 | 2.124× | 0 |
| `hashmap` | 7.267 | 3.107 | 2.339× | 0 |
| `closure_hof_chain` | 2.145 | 0.675 | 3.177× | 0 |
| `fails_propagate` | 3.623 | 1.646 | 2.202× | 0 |
| `service_dispatch` | 5.470 | 5.457 | 1.002× | 10 |
| `map_insert_u64` | 36.694 | 16.364 | 2.242× | 0 |
| `map_count_words` | 6.529 | 7.158 | 0.912× | 21 |
| `str_join` | 23.698 | 11.827 | 2.004× | 0 |

Masked writes went from 2.37× Blood's time to 1.28×, closing 80% of their
relative gap. Sorting went from 3.53× to 1.59×, closing 77%. The service
dispatch medians differ by 13 µs, and the pair count was nearly even.

## Whole-program checks

In the separate [whole-program suite](compare.py), Mori had the lower median
on 21 of 22 native rows and all four CLI tasks. The geometric mean
of Blood time divided by Mori time was 1.98× on the native rows. Each row had
51 pairs, including startup, versus 201 in the original run. Blood led the
5,000-key drain by 65 µs (2.438 vs 2.503 ms). With 200 such drains per process
Mori took 7.490 ms and Blood took 20.863 ms. The raw file includes the separate
drain and startup controls. None of these timings enter the BVR mean.

## Reproduce

Use the [baseline machine and build instructions](0.0.28.md#reproduce) with
the collection changes in place and the unmodified Blood 0.0.28 source.
Run `bvr.py` with `--runs 21` and each `compare.py` timing with `--runs 51`.
Each BVR process reports the middle of five internal timings. The table uses
the median of 21 such results. All reported checksums matched Blood's reference.

For the direct comparison, put the release compilers built at `f584297` and
with these changes at `$out/before/mori` and `$out/after/mori`, respectively.
The original [baseline](0.0.28.md) used `7c03af4`. The compiler, runtime and
BVR ports did not change between those two commits.

```sh
for version in before after; do
  compiler="$out/$version/mori"
  MORI_CACHE_DIR="$out/$version/cache" "$compiler" build --release bench/rows.mori -o "$out/$version/rows"
  MORI_CACHE_DIR="$out/$version/cache" "$compiler" build --release bench/blood/fresh-keys.mori -o "$out/$version/fresh"
done
```

Set `MORI_THREADS=1` and run each executable in a fresh process. Pass the BVR
row name to `rows` and check the name and checksum before reading its duration.
For `fresh`, time the whole
command and check that it prints `256 2000`. Use the row order in the first
table, a single Python `random.Random(912)`, and shuffle a new
`["before", "after"]` list for each pair, including each warm-up. The raw
samples are under `paired_mori_ms`. For the additional eight rows, reset the
seed and follow the order in `paired_mori_control_ms`. The separate Blood run
is under `bvr_medians_of_five_ms`.
