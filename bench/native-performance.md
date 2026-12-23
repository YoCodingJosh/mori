# Scans and parallel work

For newer measurements with vectorized searches and fewer scheduler lock acquisitions,
see [Mandelbrot on the M4 Pro](blood/README.md#mandelbrot).

On Apple silicon, eight actors running on eight native threads cut the 800 × 800
Mandelbrot benchmark from **107 to 27 ms**. On one thread the same actors added
2 ms. For text, the useful change depends on the input. Splitting a string gained
most from searching for the separator with `memchr`. Long JSON strings gained from
reading 16 bytes at a time and copying unescaped text once.

These are local measurements against **`5bb3114`**, which already filters regex
starts at run time, caches compiled runtime objects and stores unboxed floats. Times
are median wall milliseconds on macOS arm64 with Apple Clang 21 and Mori's normal
`-O3` build. They include startup and input construction inside the program, and
exclude compilation. Each comparison used the same benchmark source, checked its
output and discarded one warm-up. The tables use seven shuffled runs and one
native thread unless stated otherwise. The SDK needed
`CFLAGS="-D_XOPEN_SOURCE=700 -D_DARWIN_C_SOURCE"` to build the old runtime, so
both builds used those flags.

## Independent work on the scheduler

[parallel.mori](parallel.mori) takes a worker count and a workload. It caps the
worker count at the amount of work, sends all the calls with `async`, then collects
them with `Task.await_all`. The count of actors and the number of scheduler threads
are separate controls. The interpreter runs these actors on one thread.

| Work, held constant | Serial program | 8 actors, 1 thread | 4 threads | 8 threads |
|---|---:|---:|---:|---:|
| `grid 800`, 52,651,229 steps | 106.61 | 108.93 | 37.02 | 26.98 |
| `pairs`, 40 words of 192 letters, 1,560 ordered pairs | 123.11 | 131.40 | 55.84 | 33.49 |

The grid distributes every eighth outer index to the same worker. Each point runs
[the serial escape calculation](mandelbrot.mori) in its original floating-point
order. For pairs, each worker receives all the words once and computes a share of
the outer indices using [the same edit distance](levenshtein.mori). The minimum was
165. The words came from 40 calls to `rng.choices(string.ascii_lowercase, k=192)`
with Python's `rng = random.Random(912)`, joining the letters of each result.

`json REPS TEXT` distributes a **total** number of decodes, including any remainder,
and sums the decoded IDs. Adding threads and speeding up string scans can both help.
The compact object below has a 24-byte or 4,096-byte note.

| 8 actors | Before, 1 thread | Now, 1 thread | Before, 4 threads | Now, 4 threads |
|---|---:|---:|---:|---:|
| 80,000 short records | 64.38 | 54.93 | 26.37 | 23.60 |
| 40,000 long records | 83.87 | 34.42 | 33.87 | 16.76 |

## Scans and reductions

[bulk.mori](bulk.mori) takes an operation, field width in bytes including the
separator, field count and repeat count. These runs use 256 fields of 256 bytes.
`encode` quotes a single string with embedded newlines. `replace` changes each LF to
a space. Both include counting the output's scalar values, as does `hex`.
These results predate the [hex](blood/README.md#hex-encoding) and
[JSON string](blood/README.md#json-string-encoding) encoder updates.
The newer measurements also include comparisons of complete outputs.

| Native workload | Before | Now, explicit SIMD off | Now, default |
|---|---:|---:|---:|
| `split` × 200 | 34.91 | 4.84 | 4.77 |
| `lines` × 200 | 7.74 | 4.42 | 4.38 |
| `replace` × 300 | 53.54 | 6.67 | 6.87 |
| `encode` × 300 | 58.68 | 14.00 | 7.01 |
| `hex` × 2,000 | 80.09 | 87.44 | 39.94 |
| `utf8` ASCII × 2,000 | 36.34 | 36.15 | 6.91 |
| `mixed` repeated 森 and LF × 2,000 | 53.34 | 56.16 | 55.84 |
| Long JSON decode above, 1 thread | 83.87 | 75.98 | 34.42 |

- [The scanner](../runtime/rt_simd.h) uses NEON on little-endian AArch64 and SSE2
  where the compiler target supports it. Loads stay within the supplied length.
  Short inputs and tails use C. `-DMORI_NO_SIMD` disables explicit intrinsics.
  The compiler can still vectorize loops and libc may use SIMD.
- UTF-8 validation skips an ASCII prefix and checks the rest normally. Dense
  multibyte text showed no gain. With 12-byte inputs, hex and UTF-8 times changed
  by less than 2%. Typed JSON decoding keeps Mori's existing reader, exact numbers,
  duplicate-key handling and error locations.
- [Regex literals](../lib/core/regex_prog.ml) carry a precomputed set of possible
  first bytes. Both engines can reject a miss before allocating a VM. Native code
  uses `memchr` for one candidate, the shared scan for two and a table for larger
  sets. Skipping ahead requires no active path or pending match. Nullable patterns
  can still start at EOF. In a separate five-run check, [grep-lite](../examples/grep-lite.mori)
  on 20,000 lines with 1% errors and 40-byte ordinary lines took 29.31 → 24.43 ms.
- [extrema.mori](extrema.mori) takes a list length and repeat count. With 65,536
  integers, 512 pairs of min and max scans took 138.78 → 11.74 ms. Only a flat list
  of small tagged integers uses the signed reduction. Wide values and floating-point
  lists retain their original comparison paths.

The interpreter uses OCaml string operations, checks eight ASCII bytes at once,
writes hex digits and JSON escapes directly, and avoids intermediate collections
in typed JSON records and extrema. It still uses Yojson. In separate five-run tests
typed JSON decode improved by about 3%, much less than encoding.

| Interpreter workload | Before | Now |
|---|---:|---:|
| `split` × 100 | 22.20 | 16.73 |
| `lines` × 100 | 12.34 | 12.30 |
| `replace` × 100 | 32.20 | 29.80 |
| `encode` × 100 | 71.49 | 37.93 |
| `hex` × 10 | 44.07 | 13.07 |
| `utf8` ASCII × 100 | 13.96 | 8.46 |
| `mixed` × 100 | 10.58 | 10.94 |
| `extrema 65536 50` | 38.37 | 29.73 |

## Sleeping actors and waiting sockets

[timers.mori](timers.mori) takes an actor count, `1` to sleep or `0` to stay idle,
and a call count. A first ping lets the background actors park on a one-thread run.
The program prints the number of calls including that ping.

| Workload | Idle before | Idle now | Sleeping before | Sleeping now |
|---|---:|---:|---:|---:|
| Native, 2,048 actors and 10,000 calls | 52.72 | 51.83 | 119.69 | 53.99 |
| Interpreter, 512 actors and 2,000 calls | 9.17 | 9.19 | 19.89 | 10.12 |

Both schedulers still check the earliest deadline. They sweep obsolete timers after
an actor's lifetime changes instead of walking the entire list at every scheduling
choice. The native scheduler tracks which processes have timers. Insertion and
cancellation can still take linear time. Equal deadlines retain insertion order.

On macOS, zero-timeout `kevent` calls with an idle descriptor cost about 12 µs each
on this machine. [The poller](../runtime/rt_poll.c) now uses `kevent64` with
`KEVENT_FLAG_IMMEDIATE` for those checks. It still polls before every scheduling
choice with a socket waiting and blocks up to the next deadline while idle. Linux
and other BSDs keep their existing pollers.

With one thread, [ring](ring.mori) passing a single token 50,000 hops around 1,000
actors with `listen` took **664 → 40 ms** including setup, versus 32 ms without a
listener in the new build (five-run medians). A separate loopback check measured
GETs from connection to EOF with four busy pairs of relays on four threads. The
old poller hit a one-second timeout in two of three rounds. The new poller finished
all three, with a median round p99 of 243 µs after 25 warm-ups and 250 requests
per round. Idle and single-thread latencies varied. These numbers depend on the
host and load.

## Running the checks

From the repository root, use the same source files with each compiler. The
benchmark tests check outputs, with no timing thresholds.

```sh
opam exec -- dune build bin/main.exe
mori=_build/default/bin/main.exe
out=$(mktemp -d)
for name in bulk extrema timers parallel mandelbrot levenshtein ring
do
  "$mori" build "bench/$name.mori" -o "$out/$name"
done
CFLAGS=-DMORI_NO_SIMD "$mori" build bench/bulk.mori -o "$out/portable"
export MORI_THREADS=1
"$out/bulk" encode 256 256 300
"$out/portable" encode 256 256 300
"$mori" run bench/bulk.mori encode 256 256 100
"$out/extrema" 65536 512
"$out/timers" 2048 0 10000
"$out/timers" 2048 1 10000
"$out/ring" 1000 1 50000 listen
"$out/mandelbrot" 800
doc=$(python3 -c 'import json
print(json.dumps(dict(id=37, name="Mori", active=True, note="a"*4096), separators=(",", ":")))')
words=$(python3 -c 'import random,string
r = random.Random(912)
print(" ".join("".join(r.choices(string.ascii_lowercase, k=192)) for _ in range(40)))')
printf '%s\n' "$words" | xargs "$out/levenshtein"
for t in 1 4 8
do
  printf '%s\n' "$words" | MORI_THREADS=$t xargs "$out/parallel" 8 pairs
  MORI_THREADS=$t "$out/parallel" 8 grid 800
  MORI_THREADS=$t "$out/parallel" 8 json 40000 "$doc"
done
```
