# Irregular integer keys against Blood 0.0.28

30 December 2026 · Apple M4 Pro · [Previous build](integers-0.0.28.md) · [Raw samples](m4-pro-0.0.28-irregular.json)

**Mori ran the previous irregular-key workload 4.44× as fast as before**
and used 53.5% less time than Blood. That workload has varying gaps between
keys, but they arrive in increasing order. Changing just the insertion
order gave Blood the lead. Mori still cut 29.1% off its previous time
in that case.

| Workload | Mori at `d6f1c27` | New Mori | Blood | New Mori ahead of Blood |
|---|---:|---:|---:|---:|
| Increasing keys, uneven gaps | 41.024 ms | 9.241 ms | 19.873 ms | 41/41 |
| Same keys, permuted order | 41.537 ms | 29.460 ms | 20.963 ms | 0/41 |
| BVR fixed-step insertion | 7.352 ms | 6.832 ms | 16.592 ms | 41/41 |
| BVR word counting | 6.584 ms | 6.605 ms | 7.181 ms | 41/41 |

The new build beat the previous one in every round on all three insertion
rows. For permuted keys the gap fell from 20.574 to 8.497 ms, a **58.7%
reduction**. Blood still ran this case 1.41× as fast. Word counting took
0.3% longer than in the previous Mori build.

## What the measurements cover

Each insertion row creates 1,024 maps of 4,096 entries each. The programs
insert every entry, check the length and read back the value 5, then
discard the map. All three versions returned `4199424` on every run.
The [runner](bvr.py) keeps the two variations separate from Blood's
official BVR rows. It makes identical changes to temporary copies of
Blood's source and [Mori's port](../rows.mori).

| Insertion pattern | Key at iteration `i` in map `p` |
|---|---|
| Fixed step | `(i + p) * 2654435761` |
| Increasing, uneven gaps | `(i * i + p) * 2654435761` |
| Permuted | `(j * j + p) * 2654435761`, with `j = (i * 2053) % 4096` |

The odd multiplier visits all 4,096 positions once. The permuted row
includes computing that permutation. It tests one deterministic order.
Other key distributions, large integers that need their own allocations
and applications with frequent deletions can behave differently.

## Changes in Mori

- [Integer insertion](../../runtime/prims.h) can append small keys while
  they keep increasing or decreasing, even after the step changes. The
  fixed-step case retains direct arithmetic lookup. For uneven gaps,
  the [runtime](../../runtime/rt_map.c) searches the sorted entries by
  binary search. A deleted key can stay in its vacant value word to
  preserve the ordering without retaining an object. Reinsertion goes
  at the end.
- After 16 binary searches, the next search builds the usual index.
  This bounds the cost for maps that get many reads. Out-of-order new
  keys and wide integers also trigger indexing. The runtime finishes
  the index for unevenly spaced [constant maps](../../runtime/rt_move.c)
  before actors can read them concurrently.
- For an indexed map with no gaps, an immediate integer insertion can
  often finish by checking the home slot and its neighbor. Longer runs
  and deleted entries still use the ordinary probe loop. Hashing and
  table sizes stayed the same. Releasing a map checks for references
  in batches when the first pair contains no blocks.

In one separate instrumented run of the increasing-key control, the
previous build examined 41,982,725 hash slots across five internal runs.
The new build examined zero. Probe counts vary with the process seed.
The timing tables use uninstrumented builds.

**What happens with more reads?** A separate Mori comparison added one
verified lookup per entry in permuted order after each increasing build.
The median fell from 74.658 to 61.410 ms, down 17.7% across 31 pairs.
The new version finished first in every pair. Those times include building
the maps and all 4,194,304 additional lookups.

## Full BVR run

In a separate 21-round comparison of all 13 ported rows, both Mori
builds had lower medians than Blood on six rows. The geometric mean of
Mori time divided by Blood time moved from 1.074× to 1.064×. The two
irregular-key controls and the additional reads are excluded from that
calculation. Each official row has equal weight.

| BVR row | Previous Mori ms | New Mori ms | Blood ms | New Mori / Blood |
|---|---:|---:|---:|---:|
| `vec_sum_i64` | 0.349 | 0.348 | 0.347 | 1.004× |
| `vec_push` | 0.410 | 0.408 | 1.467 | 0.278× |
| `vec_index_write` | 0.499 | 0.499 | 0.949 | 0.526× |
| `vec_sort_u64` | 0.648 | 0.649 | 0.693 | 0.937× |
| `heapsort` | 101.327 | 95.297 | 58.089 | 1.641× |
| `particles` | 199.805 | 205.578 | 98.392 | 2.089× |
| `hashmap` | 4.516 | 4.597 | 3.260 | 1.410× |
| `closure_hof_chain` | 1.388 | 1.377 | 0.672 | 2.048× |
| `fails_propagate` | 3.664 | 3.671 | 1.638 | 2.241× |
| `service_dispatch` | 5.448 | 5.435 | 5.489 | 0.990× |
| `map_insert_u64` | 7.178 | 6.650 | 16.300 | 0.408× |
| `map_count_words` | 6.576 | 6.581 | 7.118 | 0.925× |
| `str_join` | 24.320 | 24.143 | 12.254 | 1.970× |

The largest shifts outside the map rows were heapsort (6.0% faster)
and particles (2.9% slower). Neither uses the map runtime. The new build
finished first between the two Mori versions in 11 of 21 heapsort rounds
and 7 of 21 particle rounds. These results alone give little evidence
that the map changes affected either workload.

## Reproduce

Use the [same machine and toolchain setup](0.0.28.md#reproduce). Set
`baseline` to an absolute path to a copy of Mori's release compiler built
at `d6f1c27`, `blood` to the Blood 0.0.28 arm64 binary, and `src` to the
matching source tree. Run from the updated checkout.

```sh
opam exec --switch=. -- dune build --profile release bin/main.exe
out=$(mktemp -d)
export BLOOD_OFFLINE=1
HOME="$out" python3 -B bench/blood/bvr.py "$src" --blood "$blood" --baseline "$baseline" \
  --irregular-insert --runs 41 --samples "$out/irregular.json"
HOME="$out" python3 -B bench/blood/bvr.py "$src" --blood "$blood" --baseline "$baseline" \
  --permuted-insert --runs 41 --samples "$out/permuted.json"
HOME="$out" python3 -B bench/blood/bvr.py "$src" --blood "$blood" --baseline "$baseline" \
  --row map_insert_u64 --row map_count_words --runs 41 --samples "$out/focus.json"
HOME="$out" python3 -B bench/blood/bvr.py "$src" --blood "$blood" --baseline "$baseline" \
  --runs 21 --samples "$out/bvr.json"
```

Each release build uses its own runtime cache. The runner uses one thread,
shuffles program order within each round with seed 912 and discards a
warm-up round per row. Each process reports its median of five internal
timings, excluding startup. Tables report medians over the rounds. Every
reported checksum matched the reference.

For the read comparison, generate the increasing-key port with
`irregular_keys` in [bvr.py](bvr.py). Insert this loop just before the
`total` update inside `map_insert`. Build that file with both Mori compilers
using `build --release`, then run each with the argument `map_insert_u64`
in 31 shuffled pairs after warm-up. For probe counts, instead build the
increasing-key port without the extra reads with `CFLAGS=-DMORI_COUNT_PROBES`.

```mori
for j in 0..<4096 {
  let k = (j * 2053) % 4096
  if m[(k * k + p) * 2654435761] != k { panic("bad lookup") }
}
```
