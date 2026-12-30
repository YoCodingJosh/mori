# Changing the order of integer writes against Blood 0.0.28

30 December 2026 · Apple M4 Pro · [Previous results](repeated-0.0.28.md) · [Raw samples](m4-pro-0.0.28-changing.json)

**Mori finished first in all 101 rounds when the key order changed
between passes.** Its median fell from 24.250 to 12.782 ms for 4,194,304
writes. That saved 47.3% against the previous Mori build and 23.0% against
Blood. Every round included both Mori builds and Blood. Even the
slowest measured round for new Mori (13.487 ms) was quicker than Blood's
fastest (16.195 ms).

| Workload per map | Mori at `a928ccc` ms | New Mori ms | Blood ms | Mori time change | New Mori ahead of Blood |
|---|---:|---:|---:|---:|---:|
| 256 keys, changing step between passes | 24.250 | 12.782 | 16.605 | -47.3% | 101/101 |
| 256 keys, varying step within passes | 25.590 | 25.011 | 16.941 | -2.3% | 0/41 |
| 256 keys, same order | 8.099 | 8.129 | 14.333 | +0.4% | 41/41 |
| 4,096 keys, permuted | 16.746 | 16.769 | 21.218 | +0.1% | 41/41 |
| 4,096 keys, increasing with uneven gaps | 7.921 | 7.948 | 20.055 | +0.3% | 41/41 |

**The order within each pass matters.** The [original changing-order
workload](repeated-0.0.28.md) visits entries at a constant interval
in insertion order, wrapping around at the end. A new control varies
the interval within each pass after the first. Mori cut its time by
2.3% in that case, and Blood still led in all 41 rounds.

Each control builds 1,024 fresh maps with 4,096 writes apiece. For the
256-key cases, each map gets 16 passes. The [runner](bvr.py) applies the
same expressions to temporary copies of Blood's source and [Mori's
port](../rows.mori). At iteration `i` of map `p`, the key is
`(j * j + p) * 2654435761`. Let `t = i / 256` using integer division.

| Order | Value of `j` |
|---|---|
| Same order on every pass | `(2053 * i) % 256` |
| Changing step between passes | `(i * (2053 + 2 * t)) % 256` |
| Varying step within passes | `(2053 * i + 2 * t * i * i) % 256` |

All three visit every key once per pass. In the last row, the difference
between the expressions for any two positions in a pass is their
difference times an odd number, so distinct positions stay distinct
modulo 256. Each timing includes computing its own order. The programs
read back the value at offset five of the final pass, giving
`256 + 3845` per map and `4199424` in total.

## How the runtime uses the order

The [integer setter](../../runtime/rt_map.c) already checked the last
updated entry and the next entry in insertion order. Now, when a lookup
finds another entry, Mori can learn the distance between positions and
try that distance on the next write. It compares the actual key before
updating. A failed prediction falls back to the index. After a learned
step misses on an update, Mori skips prediction for 32 updates to limit
the cost of irregular writes.

The step fits in the [existing header](../../runtime/prims.h). The
optimization applies to uniquely held, indexed maps without gaps and
values that can be replaced without releasing a reference. Rebuilding
the index clears the history. The hash function, capacity policy and
array sizes are unchanged.

In separate instrumented builds, the median number of index slots
examined per process on changing steps fell from 31,843,570 to
6,104,545, **80.8% fewer**. With the step varying within each pass,
the count rose 0.2%. These are medians of three fresh processes per
build, including index construction. The per-process seed varies.
The timing tables use uninstrumented builds.

## Checks against the previous build

Mori retained its lead over Blood on the five focused map and vector
rows. All five medians were within 0.5% of the previous Mori build.
Service dispatch was close, with Blood ahead by 0.011 ms. The same-order,
permuted and increasing integer controls above were within 0.4% of the
previous build.

| Focused BVR row | Previous Mori ms | New Mori ms | Blood ms | Mori time change | New Mori ahead of Blood |
|---|---:|---:|---:|---:|---:|
| `map_insert_u64` | 6.284 | 6.294 | 16.205 | +0.2% | 41/41 |
| `map_count_words` | 6.560 | 6.557 | 7.154 | 0.0% | 41/41 |
| `vec_push` | 0.411 | 0.412 | 1.433 | +0.2% | 41/41 |
| `vec_index_write` | 0.498 | 0.499 | 0.974 | +0.2% | 41/41 |
| `vec_sort_u64` | 0.650 | 0.653 | 0.706 | +0.5% | 41/41 |
| `service_dispatch` | 5.362 | 5.354 | 5.343 | -0.1% | 15/41 |

### Additional Mori checks

| Workload | Previous Mori ms | New Mori ms | Mori time change | New Mori ahead |
|---|---:|---:|---:|---:|
| Independently shuffled passes | 20.959 | 20.806 | -0.7% | 24/41 |
| Repeated writes to the first key | 7.972 | 7.990 | +0.2% | 38/101 |
| Repeated writes to the 74th key | 7.877 | 7.994 | +1.5% | 35/101 |
| 257 keys, same order | 8.497 | 8.512 | +0.2% | 16/31 |
| Increasing keys, then one lookup per entry | 59.093 | 59.315 | +0.4% | 11/31 |

With a different shuffle for each of 16 passes, the new build took 0.7%
less time and led in 24 of 41 pairs. This is a Mori-only check. Its
timing includes preparing and reading the shuffled positions.

The single-key cases fill 256 entries and then update one key 3,840 times.
The 1.5% increase for the 74th key reversed in a second 101-pair run
using seed 913 to shuffle execution order. That median went from 7.926
to 7.828 ms, down 1.2%. The first-key median went from 7.825 to 7.853 ms,
up 0.4%. The table and raw samples retain the original run.

### Drains, churn and string keys

The following timings include process startup and shutdown. Mori
finished ahead of Blood in every drain and churn round. Drains with
step three took 1.5% longer by median, though the new build led the old
one in 23 of 41 rounds.

| Workload | Previous Mori ms | New Mori ms | Blood ms | Mori time change | New Mori ahead of Blood |
|---|---:|---:|---:|---:|---:|
| 100 drains of 10,000 keys, step 1 | 6.442 | 6.327 | 19.382 | -1.8% | 41/41 |
| 100 drains of 10,000 keys, step 3 | 6.535 | 6.633 | 19.553 | +1.5% | 41/41 |
| 200 drains of 5,000 keys, step 1 | 7.158 | 7.146 | 20.395 | -0.2% | 41/41 |
| Drain 1,000,000 keys | 8.926 | 8.775 | 37.217 | -1.7% | 41/41 |
| 1,000,000 removals and inserts, 4,096 live | 6.801 | 6.860 | 26.113 | +0.9% | 41/41 |
| Fresh string keys | 21.890 | 21.737 | — | -0.7% | — |

## Full BVR run

Both builds led Blood on five of the 13 ported rows over 21 rounds.
The geometric mean of Mori time divided by Blood time moved from 1.054×
to 1.056×, a 0.11% increase. This gives each official row equal weight
and excludes all of the extra controls.

The largest median increase was 1.5% on heapsort, where new Mori still
finished ahead of the previous build in 15 of 21 rounds. Particles took
1.1% longer and split 10 rounds to 11. Neither row uses Mori's map type.
These results cannot rule out small regressions.

| BVR row | Previous Mori ms | New Mori ms | Blood ms | Mori time change | New Mori / Blood |
|---|---:|---:|---:|---:|---:|
| `vec_sum_i64` | 0.343 | 0.347 | 0.343 | +1.2% | 1.012× |
| `vec_push` | 0.429 | 0.432 | 1.501 | +0.7% | 0.288× |
| `vec_index_write` | 0.521 | 0.521 | 1.040 | 0.0% | 0.501× |
| `vec_sort_u64` | 0.685 | 0.685 | 0.744 | 0.0% | 0.921× |
| `heapsort` | 119.038 | 120.778 | 70.332 | +1.5% | 1.717× |
| `particles` | 205.476 | 207.808 | 98.880 | +1.1% | 2.102× |
| `hashmap` | 4.330 | 4.307 | 3.154 | -0.5% | 1.365× |
| `closure_hof_chain` | 1.385 | 1.388 | 0.710 | +0.2% | 1.954× |
| `fails_propagate` | 3.660 | 3.664 | 1.635 | +0.1% | 2.241× |
| `service_dispatch` | 5.443 | 5.437 | 5.412 | -0.1% | 1.005× |
| `map_insert_u64` | 6.431 | 6.425 | 16.210 | -0.1% | 0.396× |
| `map_count_words` | 6.587 | 6.577 | 7.104 | -0.2% | 0.926× |
| `str_join` | 24.190 | 23.618 | 12.508 | -2.4% | 1.888× |

## Reproduce

Use the [same machine and toolchain](0.0.28.md#reproduce). Set `baseline`
to an absolute path to a copy of the Mori release compiler built at
`a928ccc`, `blood` to Blood 0.0.28 for arm64 macOS, and `src` to its
matching source tree. Run from the updated checkout.

```sh
opam exec --switch=. -- dune build --profile release bin/main.exe
out=$(mktemp -d)
export BLOOD_OFFLINE=1 MORI_THREADS=1
HOME="$out" python3 -B bench/blood/bvr.py "$src" --blood "$blood" --baseline "$baseline" \
  --changing-insert --runs 101 --samples "$out/changing.json"
HOME="$out" python3 -B bench/blood/bvr.py "$src" --blood "$blood" --baseline "$baseline" \
  --nonlinear-insert --runs 41 --samples "$out/nonlinear.json"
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

For the shuffled control, replace the body of `map_insert` in a copy of
[rows.mori](../rows.mori) with the code below. Use both Mori release
compilers and run `map_insert_u64` for 41 pairs. Each call shuffles 16
blocks once, then reuses them across all 1,024 maps.

```mori
  var order = (0..<4096).map { i -> i % 256 }
  var seed: UInt64 = 912
  for block in 0..<16 {
    for j in 0..<255 {
      seed = lcg(seed)
      let a = block * 256 + 255 - j
      let b = block * 256 + seed.shr(32).to_int() % (256 - j)
      let tmp = order[a]
      order[a] = order[b]
      order[b] = tmp
    }
  }
  var total = 0
  let check = order[3845]
  for p in 0..<n / 4096 {
    var m: Map[Int, Int] = %{}
    for i in 0..<4096 {
      let j = order[i]
      m[(j * j + p) * 2654435761] = i
    }
    total = total + m.length() + (m.get((p + check * check) * 2654435761) ?? 0)
  }
  UInt64.from(total)
```

For the probe counts, rebuild the three 256-key Mori variants with
`CFLAGS=-DMORI_COUNT_PROBES`. Run each three times after building and
record the count printed on exit. Each count covers all five internal
iterations in a process.
