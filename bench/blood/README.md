# Mori and Blood on Apple silicon

**[Particles and heapsort against Blood 0.0.28](particles-0.0.28.md)** · [Raw samples](m4-pro-0.0.28-particles.json)

On the M4 Pro, Mori won all 21 rounds of particles and heapsort at
the original sizes. Particles fell from 152.242 to 64.882 ms and
heapsort from 98.676 to 56.909 ms. Blood took 99.120 and 61.367 ms,
respectively. Blood had the lower median on two of the four alternate sizes.

## Shuffled writes and numeric filters

**[Shuffled writes, error propagation, filters and particles](shuffled-0.0.28.md)** · [Raw samples](m4-pro-0.0.28-shuffled.json)

Mori led on 8 of 13 shared BVR rows on the M4 Pro. By geometric mean,
it took 17.3% less time than Blood 0.0.28. Mori won all 51 rounds of
shuffled writes, down from 17.833 to 14.005 ms against Blood's 16.424 ms.
The [runner](bvr.py) also accepts `--random-writes 256` or
`--random-writes 100000` for five million writes with full readback.

## String joining

**[String joining against Blood 0.0.28](join-0.0.28.md)** · [Raw samples](m4-pro-0.0.28-join.json)

Mori took 12.201 ms for 200,000 joins and their byte checksums, down
from 24.227 ms. Blood took 12.463 ms. Mori led in 96 of 101 rounds
and in all 41 rounds of a separate test that checked only the lengths.

## x86-64 Linux baseline

**[x86-64 Linux baseline against Blood 0.0.28](ryzen-0.0.28.md)** · [Raw samples](ryzen-0.0.28.json)

On a Ryzen AI MAX+ 395, Mori led on 20 of 22 native programs and Blood on 8 of 13
BVR rows. Blood's biggest leads were on pushing to a vector and on particles.

## Nonlinear integer writes

**[Nonlinear integer writes against Blood 0.0.28](nonlinear-0.0.28.md)** · [Raw samples](m4-pro-0.0.28-nonlinear.json)

Mori took 11.658 ms for 4,194,304 nonlinear writes against Blood's
16.452 ms. With the keys shuffled each pass, Mori took 13.727 ms
against Blood's 15.949 ms. Mori led in all 101 rounds of each test.

## Changing the order of integer writes

**[Changing the order of integer writes against Blood 0.0.28](changing-0.0.28.md)** · [Raw samples](m4-pro-0.0.28-changing.json)

With a different step on each pass over 256 keys, Mori finished first
in all 101 rounds. It took 12.782 ms against Blood's 16.605 ms. When
the step also changed within a pass, Blood led by 8.070 ms.

## Repeated integer keys

**[Repeated integer keys against Blood 0.0.28](repeated-0.0.28.md)** · [Raw samples](m4-pro-0.0.28-repeated.json)

On 16 passes over the same 256 keys, Mori took 7.945 ms against Blood's
13.902 ms and finished first in all 101 rounds. Changing the order on
every pass cut Mori's improvement from 49.9% to 28.9%. Blood led there.

## Map capacity and permuted integer keys

**[Map capacity and permuted integer keys against Blood 0.0.28](capacity-0.0.28.md)** · [Raw samples](m4-pro-0.0.28-capacity.json)

Mori finished first in all 101 rounds of permuted integer insertion.
Its median fell from 29.773 to 16.545 ms, 21.8% below Blood's 21.148 ms.
Blood still led on repeated writes to 256 keys.

## Irregular integer keys

**[Irregular integer keys against Blood 0.0.28](irregular-0.0.28.md)** · [Raw samples](m4-pro-0.0.28-irregular.json)

With uneven gaps between increasing keys, Mori took 9.241 ms and Blood
took 19.873 ms. Inserting the same keys out of order took 29.460 ms in
Mori and 20.963 ms in Blood. Both results cover 41 shuffled rounds.

## Fixed steps and index growth

**[Integer map insertion against Blood 0.0.28](integers-0.0.28.md)** · [Raw samples](m4-pro-0.0.28-integers.json)

Mori took 7.332 ms for 4,194,304 evenly spaced integer inserts on the M4 Pro,
against Blood's 16.577 ms. With uneven key spacing, Mori cut its time by 31%
and Blood still finished first in all 41 rounds.

## Vector sorting and indexed writes

**[Vector sorting and indexed writes against Blood 0.0.28](vectors-0.0.28.md)** · [Raw samples](m4-pro-0.0.28-vectors.json)

On an Apple M4 Pro, Mori took 46% less time than Blood on four million masked
writes and 3.5% less time on the UInt64 sorting workload. Each of the 101
shuffled rounds included both Mori builds and Blood.

## First collection optimizations

[Collection optimizations and Blood 0.0.28](collections-0.0.28.md) · [Raw samples](m4-pro-0.0.28-collections.json)

Mori took the lead on word counting with reused string keys and appending a range.
In direct comparisons with the previous Mori build, masked writes took 46% less
time and sorting 4,096 unsigned integers took 52% less time.

## Baseline with Blood 0.0.28

[Original results and reproduction steps](0.0.28.md) · [Raw samples](m4-pro-0.0.28.json)

Mori recorded lower medians on 21 of 22 native workloads and all four CLI tasks
in this directory's suite. Blood recorded lower medians on all 13 workloads
ported from its BVR suite. The two suites time different work.

## Earlier comparison with Blood 0.0.19

**Give developers the shortest path from a failing concurrent program to a verified fix.**
Mori already has fast checks, typed holes, supervised actors and reproducible schedules.
Blood makes a larger system easier to explore from a terminal. The opportunity is to put
Mori's compiler, simulator and tests behind one consistent set of tools for editors and agents.

**Mori had the lower median on all 26 workloads in the 51-pair and
201-pair full suites.** The [5,000-key drain](#small-map-drains) was a
practical tie. In the 201-pair full suite Mori led by 7.209 microseconds
and finished first in 107 pairs. Blood led that one case in the shorter
11-pair run. With 200 fresh maps per process, Mori took 6.16 ms against
Blood's 19.96 ms, running 3.24× as fast.

| Pairs per workload | Lower medians for Mori | Unchanged test, Mori / Blood (ms) | Drain 5,000, Mori / Blood (ms) |
|---:|---:|---:|---:|
| 11 | 25/26 | 4.67 / 5.13 | 3.12 / 3.03 |
| 51 | 26/26 | 4.63 / 4.77 | 2.33 / 2.35 |
| 201 | 26/26 | 4.42 / 4.50 | 2.29 / 2.30 |

These are [local measurements](m4-pro-small-drain.json) of Mori and
[Blood 0.0.19](https://github.com/anomalyco/blood/releases/tag/v0.0.19) on one Mac.
The [baseline](m4-pro.json) used Mori `f46bdc4`. The [map update](m4-pro-after.json)
used the runtime in `aed9654`. Blood describes this release as
[pre-alpha](https://github.com/anomalyco/blood/blob/v0.0.19/README.md).
See [small map drains](#small-map-drains), [CLI startup](#cli-startup),
[Mandelbrot](#mandelbrot), [recursive Fibonacci](#recursive-fibonacci),
[JSON string encoding](#json-string-encoding),
[hex encoding](#hex-encoding),
[typed JSON](#typed-json), [ordered maps](#ordered-maps) and
[how to run the comparison](#reproduce).

## What changes for a programmer

| Decision | Mori | Blood |
|---|---|---|
| Keep an old value while updating a collection | Assign a snapshot. A unique native collection can update in place. A shared one can incur a full copy. [Storage rules](../../docs/design.md#memory-and-runtime) | Borrow, take an exclusive `mut` borrow or transfer with `move`. Explicit clones make many costs visible. The programmer has to reason about views and last use. [Ownership](https://github.com/anomalyco/blood/blob/v0.0.19/docs/guide/ownership.md) |
| Handle expected failure and IO | Pass handles as values, use `Result` and `?`, and restrict interpreted plugins with grants and a budget. [Plugin example](../../examples/plugin-sandbox.mori) | Declare service requirements and failure types with `needs` and `fails`. Swap providers at a test boundary with `provide`. [Effects](https://github.com/anomalyco/blood/blob/v0.0.19/docs/guide/effects.md) |
| Own state and handle failure | A typed actor serializes messages. Monitor, link or supervise a longer-lived service. A timed-out call can still change state. [Chat room](../../examples/chat-room.mori) · [Call semantics](../../docs/design.md#sending-messages) | Scopes join their children. `race` cancels and joins losers. Channels, locks and atomics support shared work. Cancellation is cooperative. [Concurrency](https://github.com/anomalyco/blood/blob/v0.0.19/docs/guide/concurrency.md) |
| Reproduce a failure | In-file tests, generated inputs, doc examples and seeded simulations with a virtual clock. [Race test](../../test/cram/simulate.t) | Generated inputs, shrinking, deterministic tasks, replay tokens, VM traces and finite model checks. [Testing](https://github.com/anomalyco/blood/blob/v0.0.19/docs/guide/testing.md) |
| Start and navigate | Check, run, format, test or build a single file. Shell queries for type and definition. [Current commands](../../docs/design.md#tooling) | Single-file run plus a project for check, test and build. Package commands, LSP, offline guides, symbol map and callers. [Commands](https://github.com/anomalyco/blood/blob/v0.0.19/skills/blood/SKILL.md) · [Project rules](https://github.com/anomalyco/blood/blob/v0.0.19/docs/guide/traps.md) |
| Deploy and tune | OCaml interpreter for development, native C output with reference counting, C bindings and multithreaded actors. Inspect Core, Nir and C. [Native coverage](../../docs/errors/E0108.md) | Self-hosted compiler, native and Wasm output, first-party SQL, networking and UI packages. Integrated allocation profiles, benchmark comparisons and budgets. [Packages](https://github.com/anomalyco/blood/blob/v0.0.19/README.md#batteries-included) · [Profiling](https://github.com/anomalyco/blood/blob/v0.0.19/docs/guide/perf.md) |

For a worker that should die with its request, Blood's scope expresses the lifetime directly.
For a room that should survive a client crash, Mori's monitor expresses the relationship directly.
A plain send in Mori waits for its handler. Only `send` and `async` go on at once (D0148).

## The edit loop

Median wall time in milliseconds across the full suite's 201 pairs. Each command
starts a new process. A changed file gets a fresh constant in the last function
before each run. No daemon was requested.

| Task | Mori | Blood |
|---|---:|---:|
| `check --json`, one function | 5.02 | 18.57 |
| `check --json`, 1,000 independent functions in one file | 15.56 | 64.63 |
| Default `test`, one passing assertion after editing its callee | 6.58 | 190.22 |
| Same test, no edit | 4.42 | 4.50 |

### CLI startup

The [earlier startup comparison](m4-pro-startup.json) used 201 shuffled pairs per row
before and after the changes. Times are median milliseconds, including process
startup and exit. Blood's times are from the pairs with the new Mori.

| Task | Mori at `4ddad45` | Mori at `7c5f594` | Blood | Mori time saved |
|---|---:|---:|---:|---:|
| Print the version | 4.16 | 3.82 | 2.80 | 8.2% |
| Test without an edit | 4.92 | 4.58 | 4.86 | 6.8% |

Mori finished first on the unchanged test in 150 of 201 pairs, up from 63.
Blood still printed its version faster. That command is a separate control
outside the 26 workloads. In a separate 51-pair run of `--edit`, the unchanged
test took 4.72 ms in Mori and 5.09 ms in Blood. After an edit it took
6.49 ms and 191.95 ms respectively.

- The [CLI](../../bin/main.ml) builds option parsers for the requested command.
  Top-level help, abbreviations and unknown commands still see the full group.
- The [prelude generator](../../tools/prelude/prelude.ml) stores the checked
  types of built-in functions separately from their declarations and name
  bindings. The [checker](../../lib/types/checker.ml) restores those declarations
  in source order for a full recheck. Simple literal constants such as `pi`
  lower directly to Core. Plugins keep their existing evaluation budget.
- The macOS release CLI linked the local GMP archive used by Zarith, saving a
  dynamic library load. The CLI grew by about 280 KiB across these changes.
  Set `MORI_STATIC_GMP=0` at build time for the default Zarith link. Other
  platforms and builds without that archive use the default.

The [startup regression](../../test/cram/startup.t) runs the same test command
twice with the source unchanged. Changing only stdin makes the assertion fail
on the second run. The same file also checks seeded simulation replay.

### Unchanged test reruns

The [earlier focused comparison](m4-pro-edit.json) ran the same four commands with
`--edit --runs 51`. We measured Mori at `39ea80d` and again with the preloaded
standard library at `4ddad45`. Times are median milliseconds, including process startup
and exit. Blood's column comes from the pairs with the updated Mori.

| Task | Mori before | Mori at `4ddad45` | Blood | Mori speedup |
|---|---:|---:|---:|---:|
| Check one function | 7.31 | 5.34 | 18.37 | 1.37× |
| Check 1,000 functions | 17.24 | 15.83 | 61.45 | 1.09× |
| Test after an edit | 9.33 | 6.92 | 191.37 | 1.35× |
| Test without an edit | 6.83 | 4.92 | 4.90 | 1.39× |

Mori cut the unchanged test's wall time by 28% and finished first in 20 of
51 pairs. Blood kept a small lead in that run. Mori finished first in
all 51 pairs for each of the other three commands. The [runner](compare.py)
checks Mori's pass count and Blood's `executed=1` on the warm-up and edits,
then `cached=1` for unchanged reruns. Blood uses native execution for this
test. Mori interprets the assertion on every invocation.

Most of the saved work is in the compiler. At build time a [generator](../../tools/prelude/prelude.ml)
resolves and type-checks the implicit modules `std/prelude`, `std/fs`,
`std/random` and `std/script`. The CLI grew by about 134 KiB. Each test file
starts with a private copy of those tables. The [checker](../../lib/types/checker.ml)
checks the whole graph again when another standard module or a custom derive
can change which protocols a type implements. Plugins still get a script
scope built from their grants.

The [pipeline](../../lib/interp/pipeline.ml) reads project files and evaluates
compile-time expressions on every invocation. The [regression tests](../../test/cram/test-command.t)
change an environment variable between runs, edit a transitive dependency
without changing its size, and check repeated files and diagnostic suggestions.
These inputs measure short commands. Projects with many imports, changes to
widely used signatures, editor sessions and full builds need separate measurements.

### What an agent actually gets

- **Find the right code.** In a fresh Blood package, `blood show --callers pilot.greet`
  found both the entry point and its test, with locations. `blood guide std` worked offline.
  Mori currently has `query def` and `query type`. Callers, implementations and the compact
  spec are [planned](../../docs/design.md#tooling).
- **Locate a bad edit.** For `x + true` where `x` was an integer, Mori's JSON gave E0057
  and the precise byte range of `true`. Blood's `check --json` reported incremental work
  and a rendered string in `diagnostics` pointing at the expression. Mori's
  [structured spans and edits](../../docs/diagnostics.md) are easier to apply mechanically.
- **Know when to stop.** I omitted `get() -> Int` from a counter implementing a protocol.
  Applying [E0091](../../docs/errors/E0091.md)'s edit inserted a handler containing `todo`.
  Check exited 0 with [H0001](../../docs/errors/H0001.md) and suggested `count: Int`.
  The test crashed at the hole. Replacing `todo` with `count` produced clean JSON and a
  passing test. An agent should check the exit status, errors, holes and tests actually run.
- **Explain the failure.** The [counter race](../../test/cram/simulate.t) passed under normal
  scheduling. Simulation lost an update on run 26. Seed `b9c770958d86303f` reproduced
  1 instead of 2. Moving the increment into one handler passed 1,000 simulated schedules.
  Blood also has deterministic replay. Mori can go further by showing the two reads and
  the two writes in order, with handler names and source locations.

## Native measurements

Both sides used `build --release`. Lower is faster. The last column divides Mori's median
by Blood's median using unrounded measurements. Each row measures a whole process over
201 shuffled pairs.

| Workload | Mori ms | Blood ms | Mori / Blood |
|---|---:|---:|---:|
| [Fibonacci](../fibonacci.mori), sum below 37 | 5.60 | 83.62 | 0.07× |
| [Mandelbrot](../mandelbrot.mori), 800² serial | 26.07 | 95.39 | 0.27× |
| [Same grid](../parallel.mori), 8 lanes, 1 thread | 28.80 | 95.74 | 0.30× |
| Same grid, 8 lanes, 8 threads | 6.62 | 16.13 | 0.41× |
| [Split](../bulk.mori) 64 KiB × 5,000, count fields | 43.47 | 46.43 | 0.94× |
| Hex 64 KiB × 4,000, count output length | 10.55 | 14.14 | 0.75× |
| Hex 32 B × 400,000, compare every digit | 4.46 | 6.82 | 0.65× |
| Hex 64 KiB × 4,000, compare every digit | 22.09 | 25.33 | 0.87× |
| JSON quote 64 KiB × 3,000, count output length | 13.83 | 32.19 | 0.43× |
| JSON quote 32 B × 400,000, compare full output | 13.18 | 18.41 | 0.72× |
| JSON quote 64 KiB ASCII × 3,000, compare full output | 18.30 | 37.11 | 0.49× |
| JSON quote 64 KiB mixed × 3,000, compare full output | 34.88 | 81.87 | 0.43× |
| [Read and aggregate](events.mori) 100,000 JSON lines | 11.14 | 13.72 | 0.81× |
| Same rows, reversed keys | 13.42 | 17.24 | 0.78× |

Mori produced smaller on-disk binaries for all nine pairs, about 90–163 KiB versus
165–360 KiB with the default release settings. File size says little about peak memory.

### Mandelbrot

The [Mori](../mandelbrot.mori) and [Blood](mandelbrot.blood) programs sum
the first escape index for every point, up to 200 steps. The parallel versions
assign every eighth row to the same [Mori actor](../parallel.mori) or
[Blood worker](parallel.blood). The [C reference](../c/mandelbrot.c), built
with `-ffp-contract=off`, gives 13,162,060, 52,651,229 and 118,655,270 steps
for the three sizes. The 1201² grid leaves an uneven split across workers.

The [earlier focused comparison](m4-pro-mandelbrot.json) used `--mandelbrot --runs 15`
with Mori at `ef30645` and again at `8f60a78`. The source
programs stayed the same. Times are median milliseconds including startup.
Blood's column is from the runs paired with the new Mori. Mori finished first
in all 135 pairs after the change.

| Grid | Mode | Mori before | Mori now | Blood | Mori speedup | Blood / Mori now |
|---|---|---:|---:|---:|---:|---:|
| 400² | Serial | 28.98 | 7.99 | 25.06 | 3.62× | 3.13× |
| 400² | 8 lanes, 1 thread | 29.64 | 8.62 | 25.17 | 3.44× | 2.92× |
| 400² | 8 lanes, 8 threads | 9.08 | 3.84 | 5.84 | 2.37× | 1.52× |
| 800² | Serial | 105.67 | 24.77 | 93.08 | 4.27× | 3.76× |
| 800² | 8 lanes, 1 thread | 108.22 | 27.21 | 93.34 | 3.98× | 3.43× |
| 800² | 8 lanes, 8 threads | 26.01 | 6.30 | 15.89 | 4.13× | 2.52× |
| 1201² | Serial | 232.63 | 53.98 | 207.11 | 4.31× | 3.84× |
| 1201² | 8 lanes, 1 thread | 237.50 | 58.64 | 207.56 | 4.05× | 3.54× |
| 1201² | 8 lanes, 8 threads | 53.99 | 10.15 | 32.35 | 5.32× | 3.19× |

The [compiler](../../lib/native/float_search.ml) recognizes a loop that sums
independent calls to a pure search with a literal limit from 1 through 256.
Each search updates a small set of doubles and returns the first matching
index or the limit. The [generated C](../../lib/native/emit.ml) evaluates
eight searches together. Each point stops counting at its first hit. Products
and sums still round separately. The checked integer additions run in order.
Short tails, dependent sums and programs that call foreign code use the scalar
loop. Build with `CFLAGS=-DMORI_NO_SIMD` to disable explicit vector operations.
`mori build --explain-loops` says which loops are batched, and why others are not.
On x86-64 the program uses AVX2 if the processor has it
([D0139](../../docs/decisions.md)). On a Ryzen AI Max+ 395 the 800² image took 21 ms
with gcc 16, from 96 with the scalar loop, and 19 ms with clang, from 43 with SSE2.

The [runtime](../../runtime/mori.h) charges the same loop steps and calls
before each result is added, including the test that succeeded. At the end
of a slice the [scheduler](../../runtime/rt_sched.c) can skip the shared lock
when no work is waiting locally, no deadline is due and no other runtime
event needs attention. The tests compare [rounding, special values and
overflow locations](../../test/cram/build-numbers.t), [actor progress on one
thread](../../test/cram/build-threads.t) and [restarts while a worker is
busy](../../test/cram/build-stress.t).

The parallel Mori binary grew from 147 to 163 KiB. Speedups depend on the
target and on how often neighboring points escape together. One long search
can keep a whole group busy.

### Recursive Fibonacci

The unchanged [Mori](../fibonacci.mori) and [Blood](fibonacci.blood) programs
call the recursive function for each index from 1 through N − 1 and sum the
results. The [runner](compare.py) checks every sum with an independent iterative
calculation. At N = 37 the expected sum is 39,088,168.

These [separate runs](m4-pro-fibonacci.json) used `--fibonacci --runs 21` with
Mori at `cb566a8` and again at `ef30645`. The Blood column shows the
runs paired with the new compiler. Times are median milliseconds including
startup, which accounts for much of the time at N = 30. Mori finished first
in all 21 pairs at each size after the change.

| N | Mori before | Mori now | Blood | Mori speedup | Blood / Mori now |
|---|---:|---:|---:|---:|---:|
| 30 | 8.64 | 2.66 | 5.16 | 3.24× | 1.94× |
| 34 | 45.04 | 3.08 | 20.27 | 14.62× | 6.58× |
| 37 | 183.90 | 4.85 | 79.14 | 37.92× | 16.32× |
| 38 | 299.24 | 6.04 | 125.17 | 49.52× | 20.71× |

For small, pure functions from `Int` to `Int`, the [native compiler](../../lib/native/recursion.ml)
tries to prove that each recursive argument is smaller and nonnegative and that
every intermediate result fits in 64 signed bits. It bounds the magnitude of
earlier results without computing the recursive answers. For Fibonacci the proof
covers indices 0 through 63. A runtime guard also checks the remaining call budget.
All other inputs keep the usual overflow checks and crash traces.

Inside that range the [generated C](../../lib/native/emit.ml) can skip trace
updates and inline one level of recursion. In the ARM64 release binary here,
Apple Clang reused the result of `f(n - 3)` across both branches. That cuts four
recursive calls to three for n ≥ 4, with no memo table. The gain depends on the
compiler and how much the calls overlap. The tests cover [arithmetic and error
locations](../../test/cram/build-numbers.t), [call depth](../../test/cram/build-trace.t)
and [actor scheduling](../../test/cram/build-actors.t). Calls that must count
against an actor's time slice keep their scheduler checks.

### JSON string encoding

The [bulk workload](../bulk.mori) quotes 256 lines of 255 ASCII characters and a
newline, then sums the output lengths. Each encoded string has 65,794 characters.
The [Mori](encode.mori) and [Blood](encode.blood) programs also compare complete
strings with a UTF-8 reference generated by Python's `json.dumps` with
`ensure_ascii=False`. Each reads and decodes the reference once, then counts
exact matches. The short input includes quotes, backslashes and a newline.
The mixed input includes 森, é, 😀 and four escapes per 64 input bytes.

The table below uses [separate runs](m4-pro-encode.json) of `--encode --runs 31`
with the previous compiler (`31aea56`) and the updated compiler (`cb566a8`). The Blood
column shows the runs paired with the updated Mori. Times are median milliseconds.
Mori finished first in all 31 pairs for each of the four workloads.

| Workload | Mori before | Mori now | Blood | Mori speedup |
|---|---:|---:|---:|---:|
| 64 KiB ASCII × 3,000, count characters | 43.24 | 13.27 | 31.89 | 3.26× |
| 32 B × 400,000, compare full output | 42.37 | 13.69 | 19.11 | 3.09× |
| 64 KiB ASCII × 3,000, compare full output | 28.15 | 18.65 | 38.93 | 1.51× |
| 64 KiB mixed × 3,000, compare full output | 95.96 | 34.95 | 83.17 | 2.75× |

The [writer](../../runtime/rt_json.c) writes directly into the result string.
It tracks ASCII while [copying plain spans](../../runtime/rt_simd.h) so
`length()` can skip a second scan when every byte is a scalar. The compiler
recognizes the built-in string conversion and can quote its argument without
creating an intermediate JSON value. A short result can use a frame buffer
when it stays local. Expanding escapes can move it to the heap.

These timings measure whole programs that encode strings. They include setup
and comparison or counting. The [regressions](../../test/cram/build-json.t)
also check control bytes, Unicode lengths, nested collections, record order,
exact numbers and retained results against the interpreter.

### Hex encoding

The original [bulk workload](../bulk.mori) encodes 64 KiB of ASCII and sums the
lengths of the resulting strings. Mori counts Unicode scalars. Blood
[counts bytes](https://github.com/anomalyco/blood/blob/v0.0.19/std/text.blood#L29).
Those counts agree for hexadecimal digits. Mori now marks the result as ASCII
when it [writes the digits](../../runtime/rt_bytes.c), so [length](../../runtime/rt_text.c)
can return the byte count immediately. Growing a string in place clears the mark.
The ARM64 encoder also interleaves the nibbles before looking up the digits.

The new [Mori](hex.mori) and [Blood](hex.blood) pair compares every result with
Python's lowercase hex for bytes counting from 0 through 255 and wrapping. Each
process reads the reference from stdin and decodes it once. Times include that
setup, encoding, comparison and the final count of matches. The short case uses
the first 32 bytes. Mori can put the 64 output digits in a temporary buffer when
the [compiler](../../lib/native/local_storage.ml) proves they stay in the call.
Inputs of 64 bytes or more and retained results use the heap.

In [separate runs](m4-pro-hex.json) with `--hex --runs 31`, Mori at `31aea56`
finished first in all 31 pairs on each workload. The same runner also measured
the previous compiler at `47c24a9`. Times are medians in milliseconds. The Blood
column shows the runs paired with the updated Mori.

| Workload | Mori before | Mori now | Blood | Mori speedup |
|---|---:|---:|---:|---:|
| 64 KiB × 4,000, count digits | 74.94 | 10.46 | 13.89 | 7.16× |
| 32 B × 400,000, compare every digit | 12.31 | 4.34 | 6.69 | 2.84× |
| 64 KiB × 4,000, compare every digit | 22.00 | 21.56 | 24.65 | 1.02× |

Most of the 7.16× improvement came from eliminating the second scan. On the
large full-output check, Mori already led Blood and the change was only about 2%.
The [regressions](../../test/cram/build-text.t) check every prefix of the byte
range, retained strings, comparisons and Unicode concatenation.

### Typed JSON

The [Mori](events.mori) and [Blood](events.blood) programs read stdin, split lines,
decode an integer, two strings and a boolean, then sum active IDs and string lengths.
Both runs below use the same 100,000 rows. Reversing the field order leaves each
value, line length and checksum unchanged. The times include startup, input, decoding,
aggregation and exit. They measure the whole program, including changes to line handling.

The native measurements use 201 pairs per case. In an [earlier run](m4-pro-typed.json)
with `--events --runs 31`, Mori finished first in all 31 pairs for each field order.

| JSON only, whole process | Mori ms | Blood ms | Mori / Blood |
|---|---:|---:|---:|
| Declaration order | 11.42 | 14.47 | 0.79× |
| Reversed keys | 13.32 | 17.74 | 0.75× |

Before the decoder change, the original declaration-order benchmark took
[77.18 ms in Mori](m4-pro-after.json). The current 201-pair median is about **6.9× faster**.
The [native compiler](../../lib/native/json_record.ml) describes flat derived records
of `Int`, `Int64`, `Float`, `String` and `Bool`. The [reader](../../runtime/rt_json_parse.c)
can fill the record directly and handles reordered fields in records up to 32 fields.
The original parser still handles nested types, exact decimals, unexpected members,
duplicate or escaped keys and failures. It checks syntax before reporting conversion
errors in declaration order. [Regression tests](../../test/cram/build-json.t) compare
the results and diagnostics against the interpreter.

A direct `for line in text.lines()` loop reads [one line at a time](../../runtime/rt_text.c)
from the original string. Standard input is still read in full. When the compiler
can prove a line or a decoded result stays local, the generated C can use bounded
temporary storage. Retained values and larger inputs can still require allocations.
This benchmark uses short ASCII fields with escapes. It says little about workloads
that retain records, decode nested documents or use long multilingual strings.

### Ordered maps

[Drain](drain.mori) inserts keys from zero to N − 1 and removes them in insertion order.
[Churn](churn.mori) fills a 4,096-entry window, removes its oldest entry and inserts a new
one a million times, then drains the window. Both programs sum every removed value.
The [Blood drain](drain.blood) and [churn](churn.blood) use
[OrderedMap](https://github.com/anomalyco/blood/blob/v0.0.19/std/map/ordered.blood#L685).
Each time includes startup, inserts, deletes, checksum and exit.

| Workload | Mori ms | Blood ms | Mori / Blood |
|---|---:|---:|---:|
| Drain 5,000 | 2.29 | 2.30 | 1.00× |
| Drain 10,000 | 2.35 | 2.46 | 0.96× |
| Drain 20,000 | 2.39 | 2.63 | 0.91× |
| Drain 100,000 | 2.78 | 4.92 | 0.57× |
| Drain 200,000 | 3.60 | 7.81 | 0.46× |
| Drain 400,000 | 4.66 | 13.90 | 0.34× |
| Drain 1,000,000 | 7.30 | 33.17 | 0.22× |
| Churn 1,000,000 | 6.00 | 27.35 | 0.22× |

Before the [original deletion fix](m4-pro-after.json), Mori took 24.67, 80.37 and
291.55 ms at 5,000, 10,000 and 20,000 keys.

The old runtime shifted entries and rebuilt the hash index on every removal.
[Native maps](../../runtime/rt_map.c) now compact when gaps outnumber live entries
by more than 32, just like the [interpreter](../../lib/interp/vmap.ml).
Compaction preserves order. Updating an existing key keeps its place and reinserting
a removed key appends it. A shared map is copied on a successful removal. These timings
use one owner and sequential integer keys. They do not measure the cost of keeping
snapshots or hashing composite keys.

[Lower](../../lib/native/lower.ml) exposes the updated map and removed value separately.
[Forward](../../lib/native/forward.ml) lets `remove(key) ?? default` test for a miss
without building a tuple or an Option. A program that keeps the Option gets it as usual.
The [regression tests](../../test/cram/build-maps.t) compare native and interpreted
results for collisions, snapshots, actor messages, JSON and maps used as keys.

### Small map drains

The [focused comparison](m4-pro-small-drain.json) includes the same 5,000-key
program as the full suite and an empty run to measure startup. The
[Mori](repeat-drain.mori) and [Blood](repeat-drain.blood) repeat programs also
build and drain 200 fresh maps of that size inside one process. Each removed
value is weighted by its position so a swap changes the checksum. The
10,000-key runs compare consecutive keys with keys spaced by three. Times
are median wall times in milliseconds across 201 shuffled
pairs, including process startup and exit. Blood's column comes from the
pairs with the updated Mori.

The empty-input control took 2.406 ms for Mori and 2.296 ms for Blood.
Across 200 fresh 5,000-key maps, Mori cut total time by **29.1%** and
finished first in every pair. The 10,000-key case with spaced keys improved
by 8.7%. A single 5,000-key map was much closer. In the focused run Blood
led by 0.058 ms, and Mori finished first in 82 of 201 pairs. Use the repeated
measurements to compare map work and the single runs for short commands.

| Keys per map | Maps per process | Mori at `7c5f594` | Mori now | Blood | Mori speedup |
|---|---:|---:|---:|---:|---:|
| Empty input | 1 | 2.285 | 2.406 | 2.296 | 0.95× |
| 5,000 | 1 | 2.348 | 2.514 | 2.457 | 0.93× |
| 10,000 | 1 | 2.330 | 2.366 | 2.438 | 0.98× |
| 20,000 | 1 | 2.401 | 2.439 | 2.677 | 0.98× |
| 100,000 | 1 | 3.198 | 2.849 | 4.944 | 1.12× |
| 10,000 consecutive | 100 | 8.936 | 6.105 | 20.373 | 1.46× |
| 10,000 spaced by 3 | 100 | 15.657 | 14.300 | 20.367 | 1.09× |
| 5,000 consecutive | 200 | 8.690 | 6.161 | 19.965 | 1.41× |

The [native compiler](../../lib/native/emit.ml) now passes integer keys
directly to [inline operations](../../runtime/prims.h). A unique map with
room for the next consecutive key can append it immediately. Growth, updates,
shared maps and keys outside the tagged integer range use the regular setter.
Removing the entry at the front advances the starting index. The map gives
up ownership of the removed pair, so copying, hashing and actor messages
skip that prefix. Interior gaps still need placeholders. When only a prefix
was removed, compaction moves the remaining pairs in one block and their
hashes in another if an index exists. For spaced keys, the index computes
the hash of a tagged integer directly at the lookup site.

### Earlier integer indexing change

The [Mandelbrot run](m4-pro-mandelbrot.json) put Blood ahead on the 10,000-key
drain by 0.10 ms. To see how much time went to the map, the [earlier focused run](m4-pro-drain.json)
keeps the original program, adds an empty input and repeats the work inside one
process. Each row gives median milliseconds over 101 shuffled pairs, including
startup and exit. We ran the same inputs with Mori at `8f60a78` and after the
change at `39ea80d`. Blood's column comes from the pairs with the updated Mori.

| Keys per map | Maps per process | Mori before | Mori at `39ea80d` | Blood | Mori speedup | Blood / Mori at `39ea80d` |
|---|---:|---:|---:|---:|---:|---:|
| 0 | 1 | 2.41 | 2.30 | 2.20 | 1.05× | 0.96× |
| 5,000 | 1 | 2.39 | 2.43 | 2.45 | 0.98× | 1.01× |
| 10,000 | 1 | 2.60 | 2.53 | 2.57 | 1.03× | 1.01× |
| 20,000 | 1 | 2.71 | 2.57 | 2.80 | 1.05× | 1.09× |
| 100,000 | 1 | 3.97 | 3.30 | 5.10 | 1.20× | 1.55× |
| 10,000 consecutive | 100 | 15.35 | 9.23 | 20.48 | 1.66× | 2.22× |
| 10,000 spaced by 3 | 100 | 15.57 | 15.88 | 20.32 | 0.98× | 1.28× |

Mori finished first in 64 of 101 pairs on a single 10,000-key drain. Treat
that lead as small. Even the empty input took over 2 ms on both sides.
The repeated [Mori](repeat-drain.mori) and [Blood](repeat-drain.blood) programs
build a fresh map each pass, store the key plus one and weight each removed
value by its position in the loop. The runner checks the sum after every run.
Mori finished first in all 101 pairs on each repeated workload. Spaced keys
still use hashing and took about 2% longer in Mori than before.

For consecutive integers that fit in a tagged value, [native maps](../../runtime/rt_map.c)
now subtract the first key to find the entry, even after removal leaves a gap.
At 10,000 keys the arrays occupy 256 KiB instead of 512 KiB. Inserting a
nonconsecutive key or reinserting a key into a gap builds the hash index so
the new entry can go last. Snapshots keep their original contents and order.
The [runtime](../../runtime/rt_text.c)
also waits until the first nonempty random string request to seed its generator.
The timings include both changes. The single-drain binary grew from 92 to 108 KiB.

### Where to spend the next performance week

1. **Measure more JSON shapes.** Add retained records, arrays, nested objects, long
   strings and malformed rows. For multilingual inputs match Unicode scalar counts on
   both sides or sum UTF-8 byte lengths on both sides. Check allocation counts and peak
   memory alongside time before extending direct decoding.
2. **Measure encoding whole records.** The string checks cover escaping and copying.
   Measure the cost of building intermediate JSON objects for derived records with
   many fields. Include nested arrays, exact numbers and ordered maps. Compare the
   complete output and peak memory when the caller keeps multiple results.
3. **Measure scheduler responsiveness.** Eight threads sped up the same
   eight lanes by 4.35× in Mori and 5.94× in Blood. These are actor calls versus
   [pooled tasks](parallel.blood), with equal striped rows and 52,651,229 steps. They do
   not isolate scheduling overhead. Port the server bursts and deadline probes from
   [Blood's scheduler suite](https://github.com/anomalyco/blood/blob/v0.0.19/bench/scheduler-eval/README.md#workloads).
   Compare p99 latency at equal throughput, memory per live worker and completed work.
   Count timeouts.
4. **Measure recursion beyond Fibonacci.** Compare tree walks, mutual recursion
   and recursive calls inside actors. Track time spent updating traces and checking
   the scheduler alongside throughput and time to yield.

## Three developer experience changes to ship

1. **Make success unambiguous.** Distinguish a complete fix from a scaffold in JSON.
   Add opt-in `check --deny-holes` and structured hole candidates. Give `test --json`
   counts, failures, seed and replay arguments. Keep the current check array compatible.
   An unattended repair should fail verification on remaining holes or zero selected tests.
2. **Make answers discoverable.** Correct the single-process claims in the
   [README](../../README.md#build-and-run) and [design overview](../../docs/design.md#memory-and-runtime).
   Native actors and HTTP already have [actor](../../test/cram/build-actors.t) and
   [HTTP](../../test/cram/build-http.t) tests. Generate a short offline guide and agent
   instructions from real commands and checked examples, following Blood's
   [drift tests](https://github.com/anomalyco/blood/blob/v0.0.19/compiler/drive/skill_drift_tests.blood#L175).
   Add callers and references to the same query engine used for editor support.
3. **Make a failing schedule explain itself.** Use the planned playground replay to show
   send, receive, reply, timeout and restart with source spans. Include the same events
   in CLI test output on request. Start with the lost update and a timed-out write whose
   retry duplicates work. A seed describes a simulation. It cannot recreate arbitrary
   native thread interleavings.

Evaluate these with a fixed set of tasks covering a field typo, missing handler, missing
capability, changed public signature, race and late reply. Give each agent the same model,
budget and fresh checkout. Score hidden-test passes, edits to green, time, tokens and
false reports of success. Run the same tasks with developers and record time to diagnosis.
The timings above establish command latency only. No human or model success rate was measured.

## Reproduce

From the Mori root with the local opam switch, C compiler, Python 3.9+ and Blood 0.0.19
available, run the following. Omit `--blood /path/to/blood` if Blood is on PATH.
For small checks, use `python3 bench/blood/compare.py --check`. For version and
test startup, use `python3 bench/blood/compare.py --startup --runs 201`. For the edit loop and
unchanged tests, use `python3 bench/blood/compare.py --edit --runs 51`. For serial and parallel
grids, use `python3 bench/blood/compare.py --mandelbrot --runs 15`. To compare the four
Fibonacci sizes, use `python3 bench/blood/compare.py --fibonacci --runs 21`. To time just the
ordered maps, use `python3 bench/blood/compare.py --maps`. For the small and repeated
drains, use `python3 bench/blood/compare.py --drain --runs 201`. For JSON string encoding,
use `python3 bench/blood/compare.py --encode --runs 31`. For typed JSON decoding,
use `python3 bench/blood/compare.py --events --runs 31`. To measure hex length
and full output, use `python3 bench/blood/compare.py --hex --runs 31`. To include these
pairs in the [normal comparison](../README.md#including-blood), add `--blood` to
`python3 bench/compare.py` for checks or `python3 bench/compare.py input.txt` for timings.

```sh
opam exec --switch=. -- dune build --profile release bin/main.exe
python3 bench/blood/compare.py --blood /path/to/blood --runs 11 --samples /tmp/mori-blood.json
python3 bench/blood/compare.py --blood /path/to/blood --runs 51 --samples /tmp/mori-blood-long.json
python3 bench/blood/compare.py --blood /path/to/blood --runs 201 --samples /tmp/mori-blood-full.json
python3 bench/blood/compare.py --blood /path/to/blood --drain --runs 201
```

[Runner](compare.py) · [Raw samples and binary sizes](m4-pro-small-drain.json) ·
[After CLI startup changes](m4-pro-startup.json) ·
[After preloading the standard library](m4-pro-edit.json) ·
[After integer map changes](m4-pro-drain.json) ·
[After Mandelbrot changes](m4-pro-mandelbrot.json) ·
[After recursion changes](m4-pro-fibonacci.json) ·
[After JSON encoding changes](m4-pro-encode.json) ·
[After hex changes](m4-pro-hex.json) ·
[After typed JSON changes](m4-pro-typed.json) ·
[After map changes](m4-pro-after.json) ·
[Baseline and controls](m4-pro.json).

The raw report keeps the default 11 pairs in `samples_ms`, the two
longer runs in `full_51_ms` and `full_201_ms` and the focused runs in
`drain_before_7c5f594_ms` and `drain_only_ms`.
The detailed full-suite tables use the longest run throughout.

Apple M4 Pro, arm64 macOS 27.2.1, Apple Clang 21.0.0, OCaml 5.5.2 and Blood
`0.0.19 #54f5e63e`. The runner builds temporary packages, discards one warm-up per
side and shuffles the two programs within each pair using seed 912. It includes
startup and program input handling. The native timings exclude release builds.
CLI timings include any compilation the command performs. Fixture creation and
file edits happen outside the timer. Native thread settings are 1 except for
the eight-thread grid. There is no CPU pinning.

Each invocation must succeed and return its expected answer. Each 8,961,402-byte ASCII
event file includes escaped newlines and quotes. Both must print `66666 3335959415`.
The `bulk` programs verify counts. The `hex` and `encode` pairs compare complete strings.
Short runs include significant startup.
The baseline controls were separate 11-pair map and 11-triple length runs, using the same inputs
and one warm-up. To repeat them, compare `mori run drain.mori N` with its built binary
from this directory, and replace `.length()` with `.to_utf8().length()` in the hex and
JSON quoting arms of a temporary copy of [bulk.mori](../bulk.mori) at `f46bdc4`.
The runner itself measures the unmodified programs.
