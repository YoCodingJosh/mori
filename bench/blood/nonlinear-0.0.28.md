# Nonlinear integer writes against Blood 0.0.28

30 December 2026 · Apple M4 Pro · [Previous results](changing-0.0.28.md) · [Raw samples](m4-pro-0.0.28-nonlinear.json)

**Mori finished ahead of Blood in all 101 rounds on nonlinear writes
and all 101 rounds on independently shuffled writes.** For 4,194,304
nonlinear writes, the median fell from 23.961 to 11.658 ms. That saved
51.3% against Mori at `6db359f` and 29.1% against Blood. Even the slowest
new Mori sample (12.485 ms) beat Blood's fastest (16.331 ms).

The nonlinear order still has a pattern. To check how much of the gain
survives without it, we also ran the [previous shuffled
control](changing-0.0.28.md#reproduce) in Blood. Mori took 34.0% less
time than the previous build and 13.9% less than Blood on this shuffle.

| Write order per map | Mori at `6db359f` ms | New Mori ms | Blood ms | Mori time change | New Mori ahead of Blood |
|---|---:|---:|---:|---:|---:|
| 256 keys, varying step within passes | 23.961 | 11.658 | 16.452 | -51.3% | 101/101 |
| 256 keys, shuffled each pass | 20.784 | 13.727 | 15.949 | -34.0% | 101/101 |
| 256 keys, changing step between passes | 12.205 | 11.580 | 16.072 | -5.1% | 41/41 |
| 256 keys, same order | 7.995 | 7.493 | 14.082 | -6.3% | 41/41 |
| 4,096 keys, permuted | 16.342 | 14.901 | 20.680 | -8.8% | 41/41 |
| 4,096 keys, increasing with uneven gaps | 7.986 | 7.960 | 20.053 | -0.3% | 41/41 |

## What changed

The [map index](../../runtime/rt_map.c) stores each entry's position plus
one, reserving zero for an empty slot. When all positions fit in 16 bits
throughout the life of an index allocation, Mori uses two bytes per
slot. For the 256-key runs this gives 1,024 slots in the same 2 KiB
that previously held 512. Fewer writes need to follow collisions.

Choosing the width for the whole allocation lets the pair array grow
without an extra rebuild. When the width changes, Mori rebuilds the
index even if the slot count stays the same.

The previous build could learn that updates move a fixed distance
through the insertion order, wrapping at the end. Small indexed maps
can now learn how much that distance changes, too. For example, after
updates at positions 2, 5 and 10, the steps are 3 and 5. Mori can try a
step of 7 next, checking the key at position 17 before writing.

Both hints fit in the [existing 64-byte map header](../../runtime/prims.h).
Prediction applies to uniquely held maps without gaps and immediate
integer keys. A miss still uses the index. When the changing step also
fails, the runtime skips prediction for 32 updates. Rebuilding resets
the hints. Hashing and insertion order stay the same.

In separate instrumented builds, nonlinear writes went from
31,794,100 to 4,942,010 index slots examined per process, down 84.5%.
Shuffled writes went from 32,024,525 to 25,001,585, down 21.9%.
These are medians of three processes with fresh hash seeds, including
index construction. The timings use uninstrumented builds.

## How the controls work

Each case builds 1,024 fresh maps and writes 4,096 times per map.
The 256-key controls make 16 passes. The [runner](bvr.py) changes
temporary copies of the same insertion row in both languages. The
[previous formulas](changing-0.0.28.md) are unchanged. The nonlinear
case uses `j = (2053*i + 2*t*i*i) % 256` at write `i` in pass `t`.
Since the first pass is a fixed permutation, subsequent passes have a
constant change in distance between positions within each pass.

For the shuffled case, each timed call starts with 16 copies of 0 to
255, shuffles each with Fisher–Yates using a single generator seeded
with 912, then reuses this order for every map. This includes setup
and the array reads in both languages. The distinct permutations
are deterministic. Both cases write `i` to key `(j*j + p) * 2654435761`
in map `p`. Adding each length to the value at offset five of the final
pass gives `256 + 3845` per map and checksum `4199424` overall.

## Checks against the previous build

Mori kept its lead over Blood on the five focused map and vector rows.
All five medians were within 0.5% of the pushed build. The earlier
repeated, changing-order and permuted integer controls improved by
5.1% to 8.8%. Blood led service dispatch by 0.007 ms.

| Focused BVR row | Previous Mori ms | New Mori ms | Blood ms | Mori time change | New Mori ahead of Blood |
|---|---:|---:|---:|---:|---:|
| `map_insert_u64` | 6.456 | 6.470 | 16.377 | +0.2% | 41/41 |
| `map_count_words` | 6.575 | 6.577 | 7.137 | 0.0% | 40/41 |
| `vec_push` | 0.403 | 0.405 | 1.422 | +0.5% | 41/41 |
| `vec_index_write` | 0.498 | 0.499 | 0.925 | +0.2% | 41/41 |
| `vec_sort_u64` | 0.647 | 0.650 | 0.681 | +0.5% | 40/41 |
| `service_dispatch` | 5.399 | 5.393 | 5.386 | -0.1% | 13/41 |

The small increases for sorting and indexed writes were 0.003 ms
and 0.001 ms in both the focused run and a 101-round recheck. In the
full suite, sorting was level and indexed writes took 0.001 ms longer.
These measurements cannot rule out small regressions.

| Vector recheck | Previous Mori ms | New Mori ms | Blood ms | Mori time change | New Mori ahead of Blood |
|---|---:|---:|---:|---:|---:|
| `vec_sort_u64` | 0.650 | 0.653 | 0.686 | +0.5% | 95/101 |
| `vec_index_write` | 0.496 | 0.497 | 0.917 | +0.2% | 101/101 |

### Additional map checks

| Mori workload | Previous ms | New ms | Time change | New Mori ahead of previous |
|---|---:|---:|---:|---:|
| Repeated writes to the first key | 8.141 | 7.571 | -7.0% | 93/101 |
| Repeated writes to the 74th key | 8.015 | 7.464 | -6.9% | 88/101 |
| 257 keys, same order | 8.618 | 7.980 | -7.4% | 31/31 |
| Increasing keys, then one lookup per entry | 58.933 | 37.643 | -36.1% | 31/31 |
| 65,536 permuted keys per map | 28.673 | 28.258 | -1.4% | 26/31 |

The single-key tests fill each map, then update one key 3,840 times.
Both improved by about 7%. Looking up every key after insertion took
36.1% less time overall.

**A width transition needed special care.** An initial version chose
the slot width using the current pair capacity alone. That added an
index rebuild in the 65,536-key case. It took 32.861 ms against
28.761 ms for the previous build, losing all 31 pairs. Choosing the
width for the entire allocation avoided the extra rebuild. The final
build won 26 of 31 fresh pairs, as shown above.

The following wall times include process startup and shutdown.

| Workload | Previous Mori ms | New Mori ms | Blood ms | Mori time change | New Mori ahead of Blood |
|---|---:|---:|---:|---:|---:|
| 100 drains of 10,000 keys, step 1 | 6.804 | 6.724 | 19.940 | -1.2% | 41/41 |
| 100 drains of 10,000 keys, step 3 | 6.841 | 6.778 | 19.927 | -0.9% | 41/41 |
| 200 drains of 5,000 keys, step 1 | 6.739 | 6.736 | 19.792 | 0.0% | 41/41 |
| Drain 1,000,000 keys | 7.924 | 7.936 | 32.226 | +0.1% | 41/41 |
| 1,000,000 removals and inserts, 4,096 live | 6.492 | 6.450 | 25.251 | -0.6% | 41/41 |
| Fresh string keys | 21.890 | 20.552 | — | -6.1% | — |

Mori led Blood on every drain and churn round. The biggest increase
over the previous Mori median was 0.14% on the million-key drain.
Fresh string keys took 6.1% less time, with new Mori ahead in 38 of
41 pairs.

## Full BVR run

Both Mori builds led Blood on 6 of the 13 ported rows. The geometric
mean of Mori time divided by Blood time went from 1.063× to 1.061×,
a 0.16% decrease. This gives each row equal weight and excludes the
extra controls and rechecks. Service dispatch changed sides between
the focused and full runs, with less than 0.3% separating Mori and
Blood in either case.

| BVR row | Previous Mori ms | New Mori ms | Blood ms | Mori time change | New Mori / Blood |
|---|---:|---:|---:|---:|---:|
| `vec_sum_i64` | 0.337 | 0.335 | 0.330 | -0.6% | 1.015× |
| `vec_push` | 0.408 | 0.404 | 1.441 | -1.0% | 0.280× |
| `vec_index_write` | 0.497 | 0.498 | 0.921 | +0.2% | 0.541× |
| `vec_sort_u64` | 0.653 | 0.653 | 0.684 | 0.0% | 0.955× |
| `heapsort` | 87.887 | 87.382 | 53.796 | -0.6% | 1.624× |
| `particles` | 197.166 | 192.287 | 94.881 | -2.5% | 2.027× |
| `hashmap` | 4.507 | 4.486 | 3.138 | -0.5% | 1.429× |
| `closure_hof_chain` | 1.343 | 1.344 | 0.668 | +0.1% | 2.011× |
| `fails_propagate` | 3.623 | 3.619 | 1.638 | -0.1% | 2.210× |
| `service_dispatch` | 5.400 | 5.407 | 5.421 | +0.1% | 0.997× |
| `map_insert_u64` | 6.330 | 6.331 | 16.333 | 0.0% | 0.388× |
| `map_count_words` | 6.563 | 6.546 | 7.134 | -0.3% | 0.918× |
| `str_join` | 23.139 | 23.856 | 11.969 | +3.1% | 1.993× |

**String joining was slower.** It took 3.1% more time in the full
suite and 3.0% more on a separate 41-round run of the same BVR row.
The previous Mori build led in 32 of those 41 rounds. The heapsort
median fell 1.4% in the recheck, with the two builds splitting the
rounds 21 to 20.

| BVR recheck | Previous Mori ms | New Mori ms | Blood ms | Mori time change | New Mori ahead of Blood |
|---|---:|---:|---:|---:|---:|
| `str_join` | 23.100 | 23.790 | 11.956 | +3.0% | 0/41 |
| `heapsort` | 89.718 | 88.468 | 53.794 | -1.4% | 0/41 |

In a standalone program containing only the string join row and its
dependencies, the median went from 23.664 to 23.798 ms, up 0.6%.
New Mori led in 18 of 41 pairs. Both compilers emitted identical C
for each program, and the row itself uses no maps. The linked runtime
functions moved in memory. The cause of the slowdown remains open.

## Reproduce

Use the [same machine and toolchain](0.0.28.md#reproduce). Set `baseline`
to an absolute path to a copy of the Mori release compiler built at
`6db359f`, `blood` to Blood 0.0.28 for arm64 macOS, and `src` to its
matching source tree. Run from the updated checkout.

```sh
opam exec --switch=. -- dune build --profile release bin/main.exe
out=$(mktemp -d)
export BLOOD_OFFLINE=1 MORI_THREADS=1
HOME="$out" python3 -B bench/blood/bvr.py "$src" --blood "$blood" --baseline "$baseline" \
  --changing-insert --runs 41 --samples "$out/changing.json"
HOME="$out" python3 -B bench/blood/bvr.py "$src" --blood "$blood" --baseline "$baseline" \
  --nonlinear-insert --runs 101 --samples "$out/nonlinear.json"
HOME="$out" python3 -B bench/blood/bvr.py "$src" --blood "$blood" --baseline "$baseline" \
  --shuffled-insert --runs 101 --samples "$out/shuffled.json"
HOME="$out" python3 -B bench/blood/bvr.py "$src" --blood "$blood" --baseline "$baseline" \
  --repeated-insert --runs 41 --samples "$out/repeated.json"
HOME="$out" python3 -B bench/blood/bvr.py "$src" --blood "$blood" --baseline "$baseline" \
  --permuted-insert --runs 41 --samples "$out/permuted.json"
HOME="$out" python3 -B bench/blood/bvr.py "$src" --blood "$blood" --baseline "$baseline" \
  --irregular-insert --runs 41 --samples "$out/irregular.json"
HOME="$out" python3 -B bench/blood/bvr.py "$src" --blood "$blood" --baseline "$baseline" \
  --row map_insert_u64 --row map_count_words --row vec_push \
  --row vec_index_write --row vec_sort_u64 --row service_dispatch --runs 41 --samples "$out/focus.json"
HOME="$out" python3 -B bench/blood/bvr.py "$src" --blood "$blood" --baseline "$baseline" \
  --runs 21 --samples "$out/bvr.json"
HOME="$out" python3 -B bench/blood/bvr.py "$src" --blood "$blood" --baseline "$baseline" \
  --row vec_sort_u64 --row vec_index_write --runs 101 --samples "$out/vectors.json"
HOME="$out" python3 -B bench/blood/bvr.py "$src" --blood "$blood" --baseline "$baseline" \
  --row str_join --row heapsort --runs 41 --samples "$out/recheck.json"
```

The [runner](bvr.py) uses separate runtime caches. Each row starts with
one discarded warm-up round. Each measured round shuffles the programs
with seed 912 and runs each in a fresh single-threaded process. Tables
show the median across rounds. Each BVR process reports its median of
five internal timings excluding startup. The runner checks every reported
checksum.

For the [wall times and additional Mori controls](repeated-0.0.28.md#reproduce),
use 41 rounds for drains, churn and fresh string keys, 101 pairs for the
single-key tests and 31 pairs for the 257-key and read checks.

For the standalone check, keep just `prime`, `basis`, `fold`, `str_join`,
`row` and `main` in a copy of [rows.mori](../rows.mori). In `main`, keep
only the `str_join` row and `Ok(())`. Run 41 pairs of both Mori builds
with the same checksum and timing method.

For the width transition check, use the permuted row with 65,536
writes per map and 64 maps. Use modulus 65,536, replace the key
multiplier 2654435761 with 65537 to keep keys small and use
`(p + 10265 * 10265) * 65537` for the lookup. Run 31 pairs and
check for `4194624`. To reproduce the earlier width experiment, set
`narrow` in `resize_index` using `cap <= UINT16_MAX` and rebuild.

For the probe counts, rebuild the four 256-key Mori controls with
`CFLAGS=-DMORI_COUNT_PROBES`. Run each three times and record the
count printed on exit. Each covers five internal iterations.
