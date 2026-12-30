# Integer map insertion against Blood 0.0.28

30 December 2026 · Apple M4 Pro · [Previous build](vectors-0.0.28.md) · [Raw measurements](m4-pro-0.0.28-integers.json)

**Mori completed Blood's integer insertion workload in 7.332 ms**, down
from 38.141 ms. That is a 5.20× speedup over the previous build and 55.8%
less time than Blood. The key spacing matters. Blood still led by 2.07×
when the distance between successive keys varied.

| 4,194,304 inserts, 41 rounds | Mori at `1090171` | New Mori | Blood | New Mori ahead of Blood |
|---|---:|---:|---:|---:|
| BVR `map_insert_u64` | 38.141 ms | 7.332 ms | 16.577 ms | 41/41 |
| Uneven spacing, separate control | 58.830 ms | 40.860 ms | 19.737 ms | 0/41 |

In each round, both Mori builds ran the same code. The new build beat the
old one in all 41 rounds on both workloads. The control took 30.5% less time
in Mori, closing 46% of the gap between the previous Mori and Blood medians.

The [earlier regression](vectors-0.0.28.md#full-bvr-run) also reproduced in
a separate 31-pair run. Insertion went from 37.795 ms at `855f6d3` to
38.469 ms at `1090171` (+1.8%). The earlier build led in 29 pairs. The
source of that small slowdown remains unclear. The new map implementation
brings the workload well below both times.

## Why spacing matters

The [Mori port](../rows.mori) and Blood's `row_std_map_insert_u64` each
build 1,024 fresh maps. Each map gets 4,096 distinct keys of the form
`(i + p) * 2654435761`, where `p` is the map number. Every step within a
map is exactly 2,654,435,761. The programs add the length and the value at
the sixth key to a running total, then discard the map. The timing includes
allocation and release. All inserts still run.

- [Direct integer maps](../../runtime/prims.h) previously handled consecutive
  small integers. The first two distinct keys now establish a step in either
  direction. An expected next key can append directly. A lookup at a larger
  step checks the stored key so rounding cannot turn a miss into a hit.
  Removing the front key can skip division.
- [The runtime](../../runtime/rt_map.c) builds the usual index when a new key
  breaks the sequence, needs a separate allocation, or fills a deleted
  position. Reinsertion still goes at the end. Copies preserve the step,
  and compaction checks whether the surviving keys still fit it.
- Indexed maps can reserve slots for two doublings of the entry array at a
  time. Positions stay valid when only the entry and hash arrays grow.
  This saves alternate index rebuilds for maps growing from empty. At some
  capacities the extra slots raise combined array storage from 32 to 40
  bytes per pair of capacity on this machine. At 4,096 entries both indexed
  builds use 32 bytes per pair. Direct maps use 16 and need neither hashes
  nor slots. Both kinds skip release callbacks for values without references.

The [control](bvr.py) changes the key in temporary copies of both programs
to `(i * i + p) * 2654435761` and looks up `(25 + p) * 2654435761`.
All keys still fit in Mori's immediate integer range. The third key forces
an index. Both workloads returned `4199424` every time. This control tests
one deterministic sequence with varying gaps. Random insertion and mixed
read/write traffic can behave differently.

## Other map workloads

These wall times include process startup. Each row ran for 41 shuffled
rounds after warm-up and checked the sum of removed values. The repeated
drains weight each value by its removal position.

| Workload | Previous Mori ms | New Mori ms | Blood ms |
|---|---:|---:|---:|
| 100 maps × 10,000 keys, step 1 | 6.280 | 6.347 | 19.450 |
| 100 maps × 10,000 keys, step 3 | 16.765 | 6.958 | 19.900 |
| 200 maps × 5,000 keys, step 1 | 6.588 | 6.699 | 19.632 |
| One map × 1,000,000 consecutive keys | 7.644 | 7.276 | 31.309 |
| 1,000,000 removals and inserts, 4,096 live keys | 6.202 | 5.955 | 25.243 |

Step-three drains took 58.5% less time. Repeated step-one drains took
1.1% and 1.7% longer. The single large drain and fixed-size churn improved
by 4.8% and 4.0%.

## Full BVR run

In a separate 21-round run, the geometric mean of Mori time divided by
Blood time fell from 1.218× to 1.077×. That closes 65% of the previous
gap to parity across these 13 rows, giving each row equal weight. Mori's
geometric mean time fell by 11.6%. The new build had six lower medians
than Blood. That count includes service dispatch, a close split with
Mori ahead in 12 of 21 rounds.

| BVR row | Previous Mori ms | New Mori ms | Blood ms | New Mori / Blood |
|---|---:|---:|---:|---:|
| `vec_sum_i64` | 0.335 | 0.337 | 0.331 | 1.020× |
| `vec_push` | 0.410 | 0.408 | 1.440 | 0.283× |
| `vec_index_write` | 0.498 | 0.496 | 0.945 | 0.525× |
| `vec_sort_u64` | 0.649 | 0.646 | 0.702 | 0.920× |
| `heapsort` | 88.593 | 88.168 | 54.766 | 1.610× |
| `particles` | 197.578 | 196.188 | 95.597 | 2.052× |
| `hashmap` | 4.942 | 5.463 | 3.432 | 1.592× |
| `closure_hof_chain` | 1.389 | 1.381 | 0.695 | 1.988× |
| `fails_propagate` | 3.695 | 3.673 | 1.659 | 2.214× |
| `service_dispatch` | 5.717 | 5.569 | 5.606 | 0.993× |
| `map_insert_u64` | 37.566 | 7.225 | 16.391 | 0.441× |
| `map_count_words` | 6.569 | 6.569 | 7.069 | 0.929× |
| `str_join` | 24.226 | 24.262 | 12.179 | 1.992× |

The `hashmap` row implements a table with two lists and never calls the
runtime map. Its 10.5% slowdown in the full run did not repeat in 101
additional rounds. The medians were 4.530 ms for the previous build,
4.527 ms for the new one and 3.196 ms for Blood. The table and geometric
means above keep the original 21 rounds.

## Reproduce

Use the [same toolchain and setup](0.0.28.md#reproduce). Set `blood` to the
Blood 0.0.28 executable, `src` to the matching source tree and `baseline`
to a copy of Mori's release compiler built at `1090171`. Use absolute paths.
Run from the updated checkout.

```sh
opam exec --switch=. -- dune build --profile release bin/main.exe
out=$(mktemp -d)
export BLOOD_OFFLINE=1
HOME="$out" python3 -B bench/blood/bvr.py "$src" --blood "$blood" --baseline "$baseline" \
  --row map_insert_u64 --runs 41 --samples "$out/focus.json"
HOME="$out" python3 -B bench/blood/bvr.py "$src" --blood "$blood" --baseline "$baseline" \
  --irregular-insert --runs 41 --samples "$out/irregular.json"
HOME="$out" python3 -B bench/blood/bvr.py "$src" --blood "$blood" --baseline "$baseline" \
  --runs 21 --samples "$out/bvr.json"
HOME="$out" python3 -B bench/blood/bvr.py "$src" --blood "$blood" --baseline "$baseline" \
  --row hashmap --runs 101 --samples "$out/hashmap.json"
```

The [BVR runner](bvr.py) uses separate release builds and runtime caches.
It shuffles the three programs in each round with seed 912, uses one thread
and discards a warm-up round for each row. Each process reports the median
of five internal timings. The tables use the medians across rounds.
The reference checksums matched throughout. Only `--irregular-insert`
changes either benchmark program, and its results stay separate.

The [map controls](compare.py) use the three repeated cases from
`drain_cases(False)`, followed by the last two cases from `map_cases(False)`.
For the table above, each pair of binaries from `build` was joined by a
third built with `"$baseline" build --release` from the same Mori source.
Each row used `collect` with the programs ordered Mori, Blood, Baseline
before shuffling. For a two-way rerun use `--drain` and `--maps` separately.

```sh
HOME="$out" python3 -B bench/blood/compare.py --blood "$blood" --drain --runs 41
HOME="$out" python3 -B bench/blood/compare.py --blood "$blood" --maps --runs 41
```
