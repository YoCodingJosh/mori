# Map capacity and permuted integer keys against Blood 0.0.28

30 December 2026 · Apple M4 Pro · [Previous results](irregular-0.0.28.md) · [Raw samples](m4-pro-0.0.28-capacity.json)

**Mori took 16.545 ms to insert 4,194,304 permuted integer keys**, down
44.4% from the previous build and 21.8% below Blood's 21.148 ms. Mori
finished ahead of both other builds in all 101 rounds. We reran the
previous compiler alongside the new one and Blood on the same machine.

| Workload | Mori at `f224d34` | New Mori | Blood | New Mori ahead of Blood |
|---|---:|---:|---:|---:|
| Permuted keys, 4,096 distinct per map | 29.773 ms | 16.545 ms | 21.148 ms | 101/101 |
| Permuted keys, 256 distinct per map | 18.101 ms | 16.203 ms | 14.230 ms | 0/41 |
| Increasing keys, uneven gaps | 9.435 ms | 8.094 ms | 20.268 ms | 41/41 |
| BVR fixed-step insertion | 6.772 ms | 6.551 ms | 16.570 ms | 41/41 |
| BVR word counting | 6.680 ms | 6.687 ms | 7.289 ms | 41/41 |

**How much did the capacity hint help?** In a separate comparison, we
compiled the same generated C twice with the new runtime, removing just
the call to `mori_map_reserve_loop` in one copy. On the 4,096-key
permutation, the median fell from 27.304 ms without the hint to 16.542 ms
with it. That saved 39.4% of the time and won all 31 pairs.

## What changed

The [native compiler](../../lib/native/counted_loop.ml) recognizes counted
loops that end in a single map assignment with an integer key derived from
the counter. It passes the bounds to the [runtime](../../runtime/rt_map.c)
once before entering the loop. The loop still computes each key and value
and performs each write.

The runtime records the estimate only on an empty, uniquely held map
without an index, for 65 to 65,535 iterations. It waits until the map
needs to grow and has filled at least one eighth of the expected entries.
An update or removal cancels a pending estimate. For 4,096 distinct keys,
the map grows from 512 entries to 4,096 in one step, skipping intermediate
allocations and index rebuilds.

Indexed maps with small integer keys can recompute hashes when rebuilding
the index. They start storing hashes only when another kind of key arrives,
including an integer too wide to store directly. The hash function and
per-process randomization are unchanged. The [integer write path](../../runtime/prims.h)
can also update an existing small value in a full table without growing it.

## Repeated keys and memory use

Each insertion workload builds 1,024 maps with 4,096 writes apiece.
The [runner](bvr.py) applies the same key expressions to temporary copies
of both languages' programs. The original [permutation](irregular-0.0.28.md#what-the-measurements-cover)
uses `j = (i * 2053) % 4096` and key `(j * j + p) * 2654435761` in map
`p`. This is one deterministic insertion order. The new repeated-key
control changes the modulus to 256, so each key is written 16 times.
The key from iteration 5 ends with value 3,845. Both cases contribute
4,101 per map to the checksum, from 4,096 + 5 or 256 + 3,845.

On the repeated-key control, Mori cut its time by 10.5% and remained
13.9% slower than Blood. Repetition begins early enough to cancel the
hint. Repetition that starts just after the growth threshold can leave
unused capacity in the map.

| Distinct keys in 4,096 writes | Previous array storage | New array storage |
|---|---:|---:|
| 4,096 | 128 KiB | 128 KiB |
| 256 | 8 KiB | 6 KiB |
| 513 | 32 KiB | 96 KiB |

We measured storage separately with `p = 0`, using the distinct key count
as the modulus. The 513-key case fills 512 positions before triggering
growth on the next write. The new map keeps room for 4,096 pairs even
after the writes start repeating. For the full permutation, the 32 KiB
saved on cached hashes pays for 8,192 additional index slots. These sizes
cover the final arrays only, excluding headers and allocator overhead.
They do not measure peak process memory.

## Full BVR run

In a separate 21-round run, the new build had a lower median than Blood
on six of the 13 ported rows, up from five. The geometric mean of Mori
time divided by Blood time barely moved, from 1.058× to 1.057×. Each row
has equal weight. The three insertion controls are excluded.

| BVR row | Previous Mori ms | New Mori ms | Blood ms | New Mori / Blood |
|---|---:|---:|---:|---:|
| `vec_sum_i64` | 0.357 | 0.358 | 0.346 | 1.034× |
| `vec_push` | 0.418 | 0.421 | 1.483 | 0.284× |
| `vec_index_write` | 0.507 | 0.506 | 0.990 | 0.511× |
| `vec_sort_u64` | 0.664 | 0.688 | 0.718 | 0.958× |
| `heapsort` | 89.084 | 89.677 | 55.630 | 1.612× |
| `particles` | 204.599 | 200.814 | 96.085 | 2.090× |
| `hashmap` | 4.369 | 4.400 | 3.147 | 1.398× |
| `closure_hof_chain` | 1.332 | 1.345 | 0.668 | 2.012× |
| `fails_propagate` | 3.626 | 3.637 | 1.635 | 2.225× |
| `service_dispatch` | 5.641 | 5.514 | 5.608 | 0.983× |
| `map_insert_u64` | 6.727 | 6.439 | 16.550 | 0.389× |
| `map_count_words` | 6.569 | 6.601 | 7.342 | 0.899× |
| `str_join` | 24.097 | 24.037 | 12.158 | 1.977× |

The largest slowdown against the previous Mori build was `vec_sort_u64`
at 3.6%. A separate 41-round rerun measured 0.648 ms for the previous
build, 0.667 ms for the new one and 0.687 ms for Blood. The new build
took 2.9% longer than the previous one. The C emitted for sorting was
identical, and this row uses no maps. The cause remains unclear.

## Reproduce

Use the [same machine and toolchain setup](0.0.28.md#reproduce). Set
`baseline` to an absolute path to a copy of Mori's release compiler built
at `f224d34`, `blood` to the Blood 0.0.28 arm64 executable, and `src` to
the matching source tree. From the updated Mori checkout, run the following.

```sh
opam exec --switch=. -- dune build --profile release bin/main.exe
out=$(mktemp -d)
export BLOOD_OFFLINE=1 MORI_THREADS=1
HOME="$out" python3 -B bench/blood/bvr.py "$src" --blood "$blood" --baseline "$baseline" \
  --permuted-insert --runs 101 --samples "$out/permuted.json"
HOME="$out" python3 -B bench/blood/bvr.py "$src" --blood "$blood" --baseline "$baseline" \
  --repeated-insert --runs 41 --samples "$out/repeated.json"
HOME="$out" python3 -B bench/blood/bvr.py "$src" --blood "$blood" --baseline "$baseline" \
  --irregular-insert --runs 41 --samples "$out/irregular.json"
HOME="$out" python3 -B bench/blood/bvr.py "$src" --blood "$blood" --baseline "$baseline" \
  --row map_insert_u64 --row map_count_words --runs 41 --samples "$out/focus.json"
HOME="$out" python3 -B bench/blood/bvr.py "$src" --blood "$blood" --baseline "$baseline" \
  --runs 21 --samples "$out/bvr.json"
HOME="$out" python3 -B bench/blood/bvr.py "$src" --blood "$blood" --baseline "$baseline" \
  --row vec_sort_u64 --runs 41 --samples "$out/sortcheck.json"
```

Each Mori build uses its own runtime cache. Programs run single-threaded in
fresh processes, in shuffled order within each round (seed 912). The runner
discards one warm-up round per workload. Tables show the median across
rounds of each process's median of five internal timings, excluding startup.
All reported checksums matched the references, including `4199424` on
each insertion control.

For the 31-pair comparison, use `irregular_keys` in [bvr.py](bvr.py) with
`permuted=True` on [rows.mori](../rows.mori). Run `mori build --release --emit-c`
on the result. Compile two copies with the same release flags and runtime
objects, deleting the single call to `mori_map_reserve_loop` in one copy.
Run both with argument `map_insert_u64` in shuffled pairs after warm-up.

For the storage check, inspect the returned map in a separate build after
the insertion loop. Sum 16 bytes per pair of capacity, 4 bytes per index
slot and, if hashes are cached, another 8 bytes per pair of capacity.
