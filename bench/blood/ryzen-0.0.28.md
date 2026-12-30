# x86-64 Linux baseline against Blood 0.0.28

30 December 2026 · AMD Ryzen AI MAX+ 395 · Mori `f2d141d` · [Raw samples](ryzen-0.0.28.json)

**On this machine Mori led on 20 of 22 native programs and Blood on 8 of 13 BVR rows.**
The geometric mean of Mori time divided by Blood time on BVR was 1.27×, against
1.006× [on the M4 Pro](join-0.0.28.md) at `0742aa6`. On the native programs Mori was 2.46×
as fast as Blood, or 2.16× without Fibonacci. Each row has equal weight.

## Blood's BVR suite

| BVR row | Mori ms | Blood ms | Mori / Blood | Same on the M4 Pro | Mori ahead of Blood |
|---|---:|---:|---:|---:|---:|
| `vec_sum_i64` | 1.017 | 0.793 | 1.282× | 1.011× | 0/31 |
| `vec_push` | 5.378 | 1.225 | 4.390× | 0.285× | 0/31 |
| `vec_index_write` | 0.794 | 0.961 | 0.826× | 0.534× | 31/31 |
| `vec_sort_u64` | 0.935 | 0.778 | 1.202× | 0.953× | 8/31 |
| `heapsort` | 137.741 | 88.673 | 1.553× | 1.608× | 0/11 |
| `particles` | 217.607 | 50.239 | 4.331× | 2.038× | 0/11 |
| `hashmap` | 10.449 | 9.278 | 1.126× | 1.441× | 14/31 |
| `closure_hof_chain` | 1.581 | 0.911 | 1.736× | 1.996× | 0/31 |
| `fails_propagate` | 3.816 | 2.127 | 1.794× | 2.206× | 0/31 |
| `service_dispatch` | 4.690 | 5.000 | 0.938× | 1.001× | 31/31 |
| `map_insert_u64` | 5.859 | 16.565 | 0.354× | 0.389× | 31/31 |
| `map_count_words` | 4.135 | 6.729 | 0.614× | 0.917× | 31/31 |
| `str_join` | 9.908 | 11.479 | 0.863× | 0.986× | 31/31 |

**Pushing to a vector is slow here because of malloc.** Each large list that
grows or is freed goes back to the kernel, and the next one is mapped and
cleared again. With glibc told to keep those blocks, the row took 0.82 to
0.90 ms instead of 5.2 to 5.9 ms over three runs each, below Blood's 1.225 ms.

```sh
GLIBC_TUNABLES=glibc.malloc.mmap_threshold=1073741824:glibc.malloc.trim_threshold=4294967296
```

The runtime does not set this. Keeping the blocks would hold more memory.

## Integer writes and joins

`f2d141d` replaced a branch-free step in the [integer map setter](../../runtime/rt_map.c).
The step had halved the speed of random writes to large maps on this processor.

| Workload per map | Mori at `0742aa6` ms | Mori ms | Blood ms | Mori time change | Mori ahead of Blood |
|---|---:|---:|---:|---:|---:|
| 4,096 keys, increasing with uneven gaps | 6.925 | 6.916 | 18.849 | -0.1% | 21/21 |
| 4,096 keys, permuted | 30.921 | 19.389 | 19.662 | -37.3% | 16/21 |
| 256 keys, same order | 9.159 | 10.012 | 14.719 | +9.3% | 61/61 |
| 256 keys, changing step between passes | 12.376 | 12.628 | 15.887 | +2.0% | 21/21 |
| 256 keys, varying step within passes | 13.964 | 13.759 | 16.428 | -1.5% | 21/21 |
| 256 keys, shuffled each pass | 21.907 | 20.572 | 15.911 | -6.1% | 0/21 |
| Join and fold lengths only | 1.693 | 1.690 | 2.886 | -0.2% | 21/21 |

Writing the same 256 keys in the same order became 9.3% slower in 61 rounds.
The change has not been timed on Apple silicon.

A separate Mori program made 5 million writes to random keys, over 21 rounds on
one core. With 100,000 keys the median went from 66.7 to 35.7 ms, and with 256
keys from 24.3 to 16.1 ms. Blood has no matching row.

## Whole programs and the edit loop

These wall times include startup, over 31 pairs.

| Workload | Mori ms | Blood ms | Faster |
|---|---:|---:|---:|
| `fibonacci 37 (1T)` | 3.10 | 116.62 | Mori 37.61× |
| `mandelbrot 800 (1T)` | 18.80 | 97.74 | Mori 5.20× |
| `parallel 8 grid 800 (1T)` | 21.31 | 97.61 | Mori 4.58× |
| `parallel 8 grid 800 (8T)` | 4.78 | 16.35 | Mori 3.42× |
| `bulk split 256 256 5000 (1T)` | 32.41 | 36.58 | Mori 1.13× |
| `bulk encode 256 256 3000 (1T)` | 8.82 | 18.59 | Mori 2.11× |
| `encode short 400000 (1T)` | 9.62 | 14.99 | Mori 1.56× |
| `encode ascii 3000 (1T)` | 10.91 | 19.94 | Mori 1.83× |
| `encode mixed 3000 (1T)` | 29.26 | 63.65 | Mori 2.18× |
| `bulk hex 256 256 4000 (1T)` | 15.07 | 6.86 | Blood 2.20× |
| `hex 32 400000 (1T)` | 3.74 | 4.11 | Mori 1.10× |
| `hex 65536 4000 (1T)` | 19.34 | 10.53 | Blood 1.84× |
| `events (1T)` | 10.16 | 17.25 | Mori 1.70× |
| `events reversed (1T)` | 11.51 | 19.08 | Mori 1.66× |
| `drain 5000 (1T)` | 0.45 | 0.52 | Mori 1.15× |
| `drain 10000 (1T)` | 0.42 | 0.59 | Mori 1.39× |
| `drain 20000 (1T)` | 0.49 | 0.87 | Mori 1.75× |
| `drain 100000 (1T)` | 1.11 | 4.09 | Mori 3.70× |
| `drain 200000 (1T)` | 1.85 | 9.30 | Mori 5.04× |
| `drain 400000 (1T)` | 3.39 | 19.69 | Mori 5.81× |
| `drain 1000000 (1T)` | 8.51 | 57.59 | Mori 6.77× |
| `churn 1000000 4096 (1T)` | 4.07 | 21.77 | Mori 5.34× |
| `check after edit (n=1)` | 2.90 | 8.38 | Mori 2.89× |
| `check after edit (n=1000)` | 16.86 | 31.33 | Mori 1.86× |
| `test after edit` | 3.90 | 231.49 | Mori 59.33× |

The suite's last row, an unchanged test run again, is missing. Blood ran the test each
time on this machine instead of reporting it cached, which the [runner](compare.py)
rejects. The cause is unknown.

## Reproduce

Fedora 44, Linux 7.3.6, GCC 16.2.1, glibc 2.43, OCaml 5.5.2, Dune 3.25.0 and Python
3.14.10, with the `powersave` governor and a desktop running. Only the random writes
were pinned to a core. Blood is the official Linux x86-64 build and its tagged source.
Set `blood` and `src` to those, and `baseline` to a release build of Mori at `0742aa6`.

```sh
dune build --profile release bin/main.exe
export BLOOD_OFFLINE=1 MORI_THREADS=1
python3 -B bench/blood/bvr.py "$src" --blood "$blood" --baseline "$baseline" --runs 31
python3 -B bench/blood/bvr.py "$src" --blood "$blood" --baseline "$baseline" --permuted-insert --runs 21
python3 -B bench/blood/compare.py --blood "$blood" --runs 31
```

`heapsort` and `particles` ran for 11 rounds. The last command stops at the missing row
before it saves samples, so these came from a copy that skips it.
