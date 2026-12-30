# String joining against Blood 0.0.28

30 December 2026 · Apple M4 Pro · [Previous results](nonlinear-0.0.28.md) · [Raw samples](m4-pro-0.0.28-join.json)

**Mori finished ahead of Blood in 96 of 101 rounds on the original
`str_join` row.** Its median fell from 24.227 to 12.201 ms, taking
49.6% less time than the previous Mori build and 2.1% less than Blood.
This reverses the [previous slowdown](nonlinear-0.0.28.md#full-bvr-run).
The lead over Blood is small. Comparing the two programs within each
round, the middle half of the time savings ranged from 1.3% to 2.9%.

Without the per-byte checksum loop, Mori took 36.9% less time than
Blood and finished first in all 41 rounds.

| Workload | Mori at `4bd469f` ms | New Mori ms | Blood ms | Mori time change | New Mori ahead of Blood |
|---|---:|---:|---:|---:|---:|
| `str_join` | 24.227 | 12.201 | 12.463 | -49.6% | 96/101 |
| Join and fold lengths only | 9.616 | 1.935 | 3.068 | -79.9% | 41/41 |

The original `str_join` row makes 200,000 joins of eight strings,
rotating through 64 separators. It folds the length and **every byte**
of each result into a running checksum. The [Mori port](../rows.mori)
and Blood's source are unchanged for this test. Both return
`1578049624353074157`.

The second row keeps the joins and length checks but skips the loop
over 11,981,250 payload bytes. The [runner](bvr.py) makes this change
in temporary copies of both programs. It computes the new checksum
`7681546606901156915` independently from the expected lengths of 54
and 61 bytes. This control includes setup, separator selection and
folding the lengths. Only the first row counts toward the full suite.

## Where the time went

The previous Mori build joined the strings, copied the result to a
`Bytes` block and expanded the bytes into a list with eight bytes per
element. The native compiler now handles three common cases.

- A [direct loop](../../lib/native/lower.ml) over `bytes.to_list()` reads
  unsigned bytes by index. It evaluates the source once and preserves
  the original bytes if the loop changes the source variable.
- The [compiler](../../lib/native/forward.ml) can read a UTF-8 length or
  iterate the bytes directly from the original string. Uses that need a
  separate `Bytes` value, including calls into C, keep the copy.
- A [join](../../runtime/rt_text.c) whose result stays local can use
  a 128-byte buffer in the current call frame. Longer results use
  the heap. The runtime copies short pieces with fixed-size loads
  and stores, and a singleton can share its only string.

For this BVR row all joins fit in the buffer, so the generated loop
needs none of the three temporary allocations. The compiler still
materializes lists or byte strings when the program keeps them.

## Checking earlier gains

Mori finished ahead of Blood in all 41 rounds of each integer-write
control. Changing the step between passes improved by 3.7% against
the previous Mori build. The other five medians were within 0.9%.

| Integer writes per map | Previous Mori ms | New Mori ms | Blood ms | Mori time change | New Mori ahead of Blood |
|---|---:|---:|---:|---:|---:|
| 256 keys, varying step within passes | 11.851 | 11.745 | 16.586 | -0.9% | 41/41 |
| 256 keys, shuffled each pass | 13.699 | 13.715 | 15.945 | +0.1% | 41/41 |
| 256 keys, changing step between passes | 11.620 | 11.191 | 15.919 | -3.7% | 41/41 |
| 256 keys, same order | 7.305 | 7.304 | 13.950 | 0.0% | 41/41 |
| 4,096 keys, permuted | 14.730 | 14.791 | 20.480 | +0.4% | 41/41 |
| 4,096 keys, increasing with uneven gaps | 7.911 | 7.963 | 19.803 | +0.7% | 41/41 |

| Focused BVR row | Previous Mori ms | New Mori ms | Blood ms | Mori time change | New Mori ahead of Blood |
|---|---:|---:|---:|---:|---:|
| `map_insert_u64` | 6.392 | 6.362 | 16.253 | -0.5% | 41/41 |
| `map_count_words` | 6.550 | 6.551 | 7.073 | 0.0% | 40/41 |
| `vec_push` | 0.403 | 0.407 | 1.436 | +1.0% | 41/41 |
| `vec_index_write` | 0.496 | 0.497 | 0.917 | +0.2% | 41/41 |
| `vec_sort_u64` | 0.648 | 0.645 | 0.689 | -0.5% | 41/41 |
| `service_dispatch` | 5.359 | 5.365 | 5.362 | +0.1% | 20/41 |

The five focused collection rows retained their leads over Blood.
The largest increase against the previous Mori build was 1.0% for
vector push. Service dispatch was close, with Blood ahead by 0.003 ms.

### Additional Mori checks

| Workload | Previous ms | New ms | Time change | New Mori ahead of previous |
|---|---:|---:|---:|---:|
| `str_join` | 23.553 | 11.673 | -50.4% | 41/41 |
| Repeated writes to the first key | 7.502 | 7.523 | +0.3% | 21/41 |
| Repeated writes to the 74th key | 7.400 | 7.504 | +1.4% | 20/41 |
| 257 keys, same order | 8.077 | 8.007 | -0.9% | 17/31 |
| Increasing keys, then one lookup per entry | 38.456 | 37.928 | -1.4% | 22/31 |
| 65,536 permuted keys per map | 28.488 | 28.316 | -0.6% | 19/31 |

The standalone `str_join` program improved by 50.4%, leading the
previous build in all 41 pairs.

**Checking the 257-key case caught a regression.** In the first build
it took 8.861 ms against 7.959 ms for the previous compiler, up 11.3%.
The compiled map object was identical, but the shorter generated code
moved the integer setter in the linked program. Aligning the
[setter](../../runtime/rt_map.c) to a 64-byte boundary brought the median
back to 8.007 ms against 8.077 ms in a fresh comparison. This placement
effect may differ on other processors. The order of map checks and the
index layout are unchanged.

### Drains, churn and fresh string keys

These times include process startup and shutdown.

| Workload | Previous Mori ms | New Mori ms | Blood ms | Mori time change | New Mori ahead of Blood |
|---|---:|---:|---:|---:|---:|
| 100 drains of 10,000 keys, step 1 | 6.860 | 6.800 | 19.706 | -0.9% | 41/41 |
| 100 drains of 10,000 keys, step 3 | 6.759 | 6.956 | 19.859 | +2.9% | 41/41 |
| 200 drains of 5,000 keys, step 1 | 6.538 | 6.393 | 19.548 | -2.2% | 41/41 |
| Drain 1,000,000 keys | 7.838 | 7.680 | 31.310 | -2.0% | 41/41 |
| 1,000,000 removals and inserts, 4,096 live | 6.987 | 6.816 | 25.963 | -2.5% | 41/41 |
| Fresh string keys | 20.553 | 20.672 | — | +0.6% | — |

Mori retained its lead over Blood in every drain and churn round.
The 2.9% increase for drains with step three reversed in a separate
101-round recheck. New Mori finished ahead of the previous build
in 53 of those rounds.

| Drain recheck | Previous Mori ms | New Mori ms | Blood ms | Mori time change | New Mori ahead of Blood |
|---|---:|---:|---:|---:|---:|
| 100 drains of 10,000 keys, step 3 | 7.106 | 7.022 | 20.210 | -1.2% | 101/101 |

## Full BVR run

Mori's geometric mean time fell 5.3% against the pushed build. The
geometric mean of the ratios of Mori time to Blood time moved from
1.062× to 1.006×. Each of the 13 ported rows counts once. The extra
controls and rechecks are excluded.

Both Mori builds led Blood on six rows. String joining moved into
Mori's column and vector summation moved into Blood's. The time
difference on vector summation was 0.004 ms.

| BVR row | Previous Mori ms | New Mori ms | Blood ms | Mori time change | New Mori / Blood |
|---|---:|---:|---:|---:|---:|
| `vec_sum_i64` | 0.333 | 0.344 | 0.340 | +3.3% | 1.011× |
| `vec_push` | 0.406 | 0.403 | 1.412 | -0.7% | 0.285× |
| `vec_index_write` | 0.498 | 0.496 | 0.928 | -0.4% | 0.534× |
| `vec_sort_u64` | 0.651 | 0.649 | 0.681 | -0.3% | 0.953× |
| `heapsort` | 86.360 | 86.119 | 53.548 | -0.3% | 1.608× |
| `particles` | 199.707 | 192.214 | 94.331 | -3.8% | 2.038× |
| `hashmap` | 4.459 | 4.560 | 3.165 | +2.3% | 1.441× |
| `closure_hof_chain` | 1.341 | 1.336 | 0.669 | -0.4% | 1.996× |
| `fails_propagate` | 3.597 | 3.600 | 1.632 | +0.1% | 2.206× |
| `service_dispatch` | 5.416 | 5.412 | 5.404 | -0.1% | 1.001× |
| `map_insert_u64` | 6.340 | 6.322 | 16.241 | -0.3% | 0.389× |
| `map_count_words` | 6.571 | 6.581 | 7.173 | +0.2% | 0.917× |
| `str_join` | 23.564 | 11.658 | 11.819 | -50.5% | 0.986× |

Vector summation and the hand-written `hashmap` row took 3.3% and
2.3% longer in the full run. Those increases did not repeat over 101
rounds. The vector sum medians matched, and the hand-written table
was 1.5% quicker. That row uses two lists, separate from Mori's
built-in map. These runs cannot rule out smaller regressions.

| Recheck | Previous Mori ms | New Mori ms | Blood ms | Mori time change | New Mori ahead of Blood |
|---|---:|---:|---:|---:|---:|
| `vec_sum_i64` | 0.353 | 0.353 | 0.352 | 0.0% | 49/101 |
| `vec_push` | 0.406 | 0.407 | 1.433 | +0.2% | 101/101 |
| `hashmap` | 4.780 | 4.708 | 3.276 | -1.5% | 0/101 |
| `service_dispatch` | 5.397 | 5.403 | 5.393 | +0.1% | 46/101 |

## Reproduce

Use the [same machine and toolchain](0.0.28.md#reproduce). Set
`baseline` to an absolute path to a copy of the release compiler at
`4bd469f`, `blood` to the Blood 0.0.28 macOS arm64 binary and `src`
to the corresponding source tree. Run from the updated checkout.

```sh
opam exec --switch=. -- dune build --profile release bin/main.exe
out=$(mktemp -d)
export BLOOD_OFFLINE=1 MORI_THREADS=1
compare_bvr() {
  HOME="$out" python3 -B bench/blood/bvr.py "$src" --blood "$blood" --baseline "$baseline" "$@"
}
compare_bvr --row str_join --runs 101 --samples "$out/join.json"
compare_bvr --join-length --runs 41 --samples "$out/length.json"
for order in nonlinear shuffled changing repeated permuted irregular
do
  compare_bvr "--$order-insert" --runs 41 --samples "$out/$order.json"
done
compare_bvr --row map_insert_u64 --row map_count_words --row vec_push \
  --row vec_index_write --row vec_sort_u64 --row service_dispatch \
  --runs 41 --samples "$out/focus.json"
compare_bvr --runs 21 --samples "$out/bvr.json"
compare_bvr --row vec_sum_i64 --row vec_push --row hashmap --row service_dispatch \
  --runs 101 --samples "$out/recheck.json"
```

Each row discards one warm-up round. The runner shuffles the order
within each round using seed 912 and starts a fresh single-threaded
process per program. Each BVR process reports the median of five
internal timings excluding startup. The tables show medians across
rounds. The two compilers use separate runtime caches. The runner
checks each program's output against the expected checksum.

For the [standalone string join and other controls](nonlinear-0.0.28.md#reproduce),
use 41 rounds for the standalone join, single-key tests, drains, churn
and fresh string keys. Use 31 pairs for the 257-key, read and 65,536-key
tests. Recheck 100 drains of 10,000 keys with step three alone
for another 101 rounds. The initial 257-key samples are separate
from the final run.
