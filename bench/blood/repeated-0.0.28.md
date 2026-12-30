# Repeated integer keys against Blood 0.0.28

30 December 2026 · Apple M4 Pro · [Previous results](capacity-0.0.28.md) · [Raw samples](m4-pro-0.0.28-repeated.json)

**Mori took 7.945 ms for 4,194,304 integer map writes across 1,024 maps** when
each map received 16 passes over the same 256 keys in the same order.
That was 49.9% less time than the previous build and 42.8% less than
Blood. The new build finished first in all 101 rounds. When the order
changed on every pass, Mori still cut its time by 28.9%, and Blood
finished first in all 41 rounds.

| Insertion pattern per map | Mori at `a6f2a16` ms | New Mori ms | Blood ms | Mori time change | New Mori ahead of Blood |
|---|---:|---:|---:|---:|---:|
| 256 keys, same order | 15.862 | 7.945 | 13.902 | -49.9% | 101/101 |
| 256 keys, changing order | 32.702 | 23.252 | 15.968 | -28.9% | 0/41 |
| 4,096 keys, permuted | 16.295 | 16.322 | 20.592 | +0.2% | 41/41 |
| 4,096 keys, increasing with uneven gaps | 7.944 | 7.953 | 19.785 | +0.1% | 41/41 |

Each round included programs built with all three release compilers.
All four controls use [temporary copies](bvr.py) of the original BVR
integer insertion workload and [Mori's port](../rows.mori). The fixed
and changing orders both use `(j * j + p) * 2654435761` in map `p`.

- The [original repeated-key control](capacity-0.0.28.md#repeated-keys-and-memory-use)
  uses `j = (i * 2053) % 256`.
- The new control uses `j = (i * (2053 + 2 * (i / 256))) % 256` with
  integer division. Each pass uses a different odd multiplier and visits
  all 256 keys once. This timing includes computing the changing order.

Both controls read back the key at offset five of the last pass. Its value
is 3,845, so each map contributes 256 + 3,845 to the checksum. All
insertion controls returned `4199424` throughout.

## What changed

For an indexed map with one owner and no deleted entries, the
[integer setter](../../runtime/rt_map.c) checks the last updated entry
and the next one in insertion order. A direct update requires an exact
key match and an old value that needs no reference release. An index
rebuild clears the saved position. Shared maps still copy on write.

When the prediction misses, the setter follows collisions directly.
Previously, a displaced update could repeat the search from the first
slot. The map now calculates the shift for choosing that slot once per
index size. Both the position and shift fit in the [existing map
header](../../runtime/prims.h). The hash function, allocation sizes and
capacity policy are unchanged.

## Checking earlier gains

The two distinct-key controls above differed from the previous Mori
build by less than 0.2%. Each split 20 rounds to 21 between the two Mori
builds. Both retained their leads over Blood.

| Focused BVR row | Previous Mori ms | New Mori ms | Blood ms | Mori time change | New Mori ahead of Blood |
|---|---:|---:|---:|---:|---:|
| `map_insert_u64` | 6.377 | 6.350 | 16.240 | -0.4% | 41/41 |
| `map_count_words` | 6.550 | 6.551 | 7.103 | 0.0% | 36/41 |
| `vec_push` | 0.406 | 0.407 | 1.408 | +0.2% | 41/41 |
| `vec_index_write` | 0.496 | 0.496 | 0.937 | 0.0% | 41/41 |
| `vec_sort_u64` | 0.672 | 0.648 | 0.692 | -3.6% | 41/41 |

String word counting and indexed vector writes changed by at most
0.001 ms. Sorting took 3.6% less time in these rounds, though the change
to the map runtime gives no direct reason to expect a sorting speedup.

### Map drains and fresh string keys

These timings include startup and shutdown. Each row ran for 41 rounds.
The fresh-key workload splits a string to make new keys on every pass.

| Workload | Previous Mori ms | New Mori ms | Blood ms | Mori time change | New Mori ahead of Blood |
|---|---:|---:|---:|---:|---:|
| 100 drains of 10,000 keys, step 1 | 6.490 | 6.524 | 19.519 | +0.5% | 41/41 |
| 100 drains of 10,000 keys, step 3 | 6.432 | 6.465 | 19.365 | +0.5% | 41/41 |
| 200 drains of 5,000 keys, step 1 | 6.543 | 6.379 | 19.610 | -2.5% | 41/41 |
| Drain 1,000,000 keys | 7.622 | 7.553 | 31.032 | -0.9% | 41/41 |
| 1,000,000 removals and inserts, 4,096 live | 6.297 | 6.254 | 25.196 | -0.7% | 41/41 |
| Fresh string keys | 22.270 | 21.838 | — | -1.9% | — |

### Additional Mori checks

| Workload | Previous Mori ms | New Mori ms | Mori time change | New Mori ahead |
|---|---:|---:|---:|---:|
| Repeated writes to the first key | 8.861 | 8.014 | -9.6% | 29/31 |
| Repeated writes to the 74th key | 10.477 | 8.111 | -22.6% | 31/31 |
| 257 keys, same order | 12.008 | 8.559 | -28.7% | 31/31 |
| Increasing keys, then one lookup per entry | 56.143 | 56.089 | -0.1% | 19/31 |

The first two rows fill a map with 256 keys and spend the remaining
3,840 writes updating just one entry. The 257-key case tests a cycle
that leaves spare capacity and ends partway through a pass. The read
check builds increasing irregular keys and then verifies every entry
in permuted order.

## Full BVR run

Both Mori builds led Blood on five of 13 ported rows in this separate
21-round run. The geometric mean of Mori time divided by Blood time
moved from 1.063× to 1.058×, a 0.45% improvement. Each official row has
equal weight. The extra controls are excluded.

The largest increase against the previous build was 0.9% on particles.
The new build finished first between the Mori versions in 9 of 21 rounds
on that row. These measurements cannot rule out small regressions.

Service dispatch was close. In a separate 101-round check, the medians
were 5.373 ms for the previous build, 5.379 ms for the new one and
5.367 ms for Blood. The new build beat the previous one in 51 rounds
and Blood in 48.

| BVR row | Previous Mori ms | New Mori ms | Blood ms | Mori time change | New Mori / Blood |
|---|---:|---:|---:|---:|---:|
| `vec_sum_i64` | 0.328 | 0.326 | 0.322 | -0.6% | 1.013× |
| `vec_push` | 0.407 | 0.407 | 1.419 | 0.0% | 0.287× |
| `vec_index_write` | 0.503 | 0.504 | 0.972 | +0.2% | 0.519× |
| `vec_sort_u64` | 0.675 | 0.659 | 0.707 | -2.4% | 0.932× |
| `heapsort` | 87.866 | 87.801 | 54.274 | -0.1% | 1.618× |
| `particles` | 197.739 | 199.560 | 94.830 | +0.9% | 2.104× |
| `hashmap` | 4.517 | 4.520 | 3.298 | +0.1% | 1.371× |
| `closure_hof_chain` | 1.345 | 1.348 | 0.667 | +0.2% | 2.022× |
| `fails_propagate` | 3.866 | 3.841 | 1.715 | -0.6% | 2.240× |
| `service_dispatch` | 5.422 | 5.387 | 5.381 | -0.6% | 1.001× |
| `map_insert_u64` | 6.504 | 6.306 | 16.225 | -3.0% | 0.389× |
| `map_count_words` | 6.556 | 6.543 | 7.153 | -0.2% | 0.915× |
| `str_join` | 23.878 | 23.972 | 12.107 | +0.4% | 1.980× |

## Reproduce

Use the [same Apple silicon toolchain](0.0.28.md#reproduce). Set `baseline`
to an absolute path to Mori's release compiler built at `a6f2a16`, `blood`
to the Blood 0.0.28 arm64 executable, and `src` to its matching source tree.

```sh
opam exec --switch=. -- dune build --profile release bin/main.exe
out=$(mktemp -d)
export BLOOD_OFFLINE=1 MORI_THREADS=1
HOME="$out" python3 -B bench/blood/bvr.py "$src" --blood "$blood" --baseline "$baseline" \
  --repeated-insert --runs 101 --samples "$out/repeated.json"
HOME="$out" python3 -B bench/blood/bvr.py "$src" --blood "$blood" --baseline "$baseline" \
  --permuted-insert --runs 41 --samples "$out/permuted.json"
HOME="$out" python3 -B bench/blood/bvr.py "$src" --blood "$blood" --baseline "$baseline" \
  --changing-insert --runs 41 --samples "$out/changing.json"
HOME="$out" python3 -B bench/blood/bvr.py "$src" --blood "$blood" --baseline "$baseline" \
  --irregular-insert --runs 41 --samples "$out/irregular.json"
HOME="$out" python3 -B bench/blood/bvr.py "$src" --blood "$blood" --baseline "$baseline" \
  --row map_insert_u64 --row map_count_words --row vec_push --row vec_index_write --row vec_sort_u64 --runs 41 --samples "$out/focus.json"
HOME="$out" python3 -B bench/blood/bvr.py "$src" --blood "$blood" --baseline "$baseline" \
  --runs 21 --samples "$out/bvr.json"
HOME="$out" python3 -B bench/blood/bvr.py "$src" --blood "$blood" --baseline "$baseline" \
  --row service_dispatch --runs 101 --samples "$out/service.json"
```

The [runner](bvr.py) builds each Mori version with a separate runtime
cache. All programs run single-threaded. It shuffles fresh processes
within each round using seed 912 and discards one warm-up round per row.
Each BVR process reports the median of five internal timings, excluding
startup. The tables report the median across rounds. All reported
checksums matched.

For wall times, follow the [earlier drain and churn procedure](integers-0.0.28.md#reproduce)
and append [fresh string keys](fresh-keys.mori) for the two Mori builds
only. Use the same 41 rounds and check stdout against `256 2000`.

The four additional Mori checks run the same `map_insert_u64` port in
31 shuffled pairs, with the previous compiler first before shuffling.
For the single-key checks, replace `i` in the repeated key expression
with `if i < 256 { i } else { t }` where `t` is 0 or 73. Keep writing
the original value `i`. For the 257-key check, call `irregular_keys` with
`permuted=True, width=257`. For the read check, follow the [verified
lookup procedure](irregular-0.0.28.md#reproduce). All four checks
use the same warm-up and in-process timing method as BVR.
