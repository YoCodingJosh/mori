# Vector sorting and indexed writes against Blood 0.0.28

30 December 2026 · Apple M4 Pro · [Previous build](collections-0.0.28.md) · [Raw measurements](m4-pro-0.0.28-vectors.json)

**Both workloads now have a lower median in Mori.** The margin on sorting is
small. The result applies to these inputs and this machine.

| Workload | Mori at `855f6d3` | New Mori | Blood | Mori speedup over `855f6d3` | New Mori ahead of Blood |
|---|---:|---:|---:|---:|---:|
| Four million masked writes | 1.157 ms | 0.484 ms | 0.897 ms | 2.39× | 101/101 rounds |
| Sort 64 batches of 4,096 UInt64 values | 1.072 ms | 0.624 ms | 0.647 ms | 1.72× | 100/101 rounds |

The new build finished ahead of the previous Mori build in all 101 rounds on both
rows. Compared with Blood, it took **46.0% less time on writes** and **3.5% less
time on sorting**. The difference between the sort medians was 23 µs. The middle
half of per-round differences ranged from 12 to 37 µs in Mori's favor.

## What changed

- [Indexed writes](../../lib/native/counted_loop.ml) can store four successive
  counter values per iteration when the whole body is a single assignment to
  `xs[(i * stride).bit_and(mask)]` or `xs[i.bit_and(mask)]` with literal constants.
  The compiler checks that the list is unique, flat and long enough. The
  [helper](../../runtime/mori.h) checks the counter and product endpoints, then
  advances the position and the tagged integer together. It preserves store order,
  including repeated indices. All four million writes still run. Shared lists,
  wide integers, overflowing products and actor scheduling checks retain the
  original behavior.
- [Numeric list construction](../../lib/native/walk.ml) can write directly
  into the private result of `map` and the key list of `sorted_by`. Each input
  already has a reserved output slot. A wide Int still owns a reference.
- [Sorting](../../runtime/rt_sort.c) groups numeric keys by their high bits
  when the distribution permits. It checks four counts together, computes four
  starting offsets at once and keeps the two largest words seen so far in
  registers while finishing the groups. Crowded groups still use the existing
  radix sort. The BVR row counts data generation and the verification pass
  as well as the sort.

## Full BVR run

In a separate 21-round run of all 13 ported rows, the new Mori build had
five lower medians than Blood, up from three for the previous build.
Both counts include service dispatch, a close split with the new Mori build
ahead in 11 of 21 rounds. The geometric mean of Mori time divided by Blood
time fell from 1.46× to 1.22×. Across those rows, Mori's geometric mean time
fell by 16.6%. Each row has equal weight.

| BVR row | Previous Mori ms | New Mori ms | Blood ms | New Mori / Blood |
|---|---:|---:|---:|---:|
| `vec_sum_i64` | 0.318 | 0.320 | 0.315 | 1.016× |
| `vec_push` | 0.390 | 0.377 | 1.345 | 0.280× |
| `vec_index_write` | 1.169 | 0.486 | 0.899 | 0.541× |
| `vec_sort_u64` | 1.050 | 0.626 | 0.642 | 0.975× |
| `heapsort` | 83.390 | 83.645 | 52.140 | 1.604× |
| `particles` | 188.456 | 190.333 | 91.687 | 2.076× |
| `hashmap` | 7.213 | 4.330 | 3.012 | 1.437× |
| `closure_hof_chain` | 2.058 | 1.297 | 0.672 | 1.929× |
| `fails_propagate` | 3.543 | 3.535 | 1.613 | 2.192× |
| `service_dispatch` | 5.431 | 5.424 | 5.459 | 0.994× |
| `map_insert_u64` | 36.378 | 37.089 | 16.246 | 2.283× |
| `map_count_words` | 6.467 | 6.444 | 7.077 | 0.911× |
| `str_join` | 23.459 | 23.510 | 11.703 | 2.009× |

The `hashmap` and `closure_hof_chain` rows also build numeric lists. Their
medians fell by 40% and 37% respectively. The former implements its own table.
The standard library integer insertion row, `map_insert_u64`, slowed by 2.0%.
A separate 41-round check reproduced a 1.6% slowdown, from 36.239 to 36.806 ms.
The previous build finished first between the two Mori versions in 36 rounds.
The generated C for that function was identical and the map implementation
did not change. The cause is unresolved.

## Reproduce

Use the [same toolchain and machine setup](0.0.28.md#reproduce). Set `blood` to
the macOS arm64 Blood 0.0.28 binary, `src` to the root of the matching source
tree, and `baseline` to a copy of Mori's release compiler built at `855f6d3`.
Run these commands from the updated checkout.

```sh
opam exec --switch=. -- dune build --profile release bin/main.exe
out=$(mktemp -d)
export BLOOD_OFFLINE=1
HOME="$out" python3 -B bench/blood/bvr.py "$src" --blood "$blood" --baseline "$baseline" \
  --row vec_index_write --row vec_sort_u64 --runs 101 --samples "$out/focus.json"
HOME="$out" python3 -B bench/blood/bvr.py "$src" --blood "$blood" --baseline "$baseline" \
  --runs 21 --samples "$out/bvr.json"
HOME="$out" python3 -B bench/blood/bvr.py "$src" --blood "$blood" --baseline "$baseline" \
  --row map_insert_u64 --runs 41 --samples "$out/insert.json"
```

The [runner](bvr.py) builds both versions of [the same Mori ports](../rows.mori)
with separate runtime caches and compiles Blood's original BVR sources in a
temporary workspace. Each round runs all three executables in shuffled order
with one thread each. Each process reports its median of five internal timings,
excluding startup. The tables report the median across rounds, after discarding
one warm-up round per row. Every reported checksum matched Blood's reference.
The raw file keeps the focused run, full suite and insertion control separate.
