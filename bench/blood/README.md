# Mori and Blood on Apple silicon

**Give developers the shortest path from a failing concurrent program to a verified fix.**
Mori already has fast checks, typed holes, supervised actors and reproducible schedules.
Blood makes a larger system easier to explore from a terminal. The opportunity is to put
Mori's compiler, simulator and tests behind one consistent set of tools for editors and agents.

**Mori led on typed JSON events and large ordered maps.** Reading and aggregating
100,000 JSON lines took 12.86 ms in Mori and 15.88 ms in Blood. Inserting and removing
a million integer keys took 21.95 ms in Mori and 40.40 ms in Blood. Hex encoding
still took over five times as long in Mori.

These are [local measurements](m4-pro-typed.json) of Mori after the decoder change and
[Blood 0.0.19](https://github.com/anomalyco/blood/releases/tag/v0.0.19) on one Mac.
The [baseline](m4-pro.json) used Mori `f46bdc4`. The [map update](m4-pro-after.json)
used the runtime in `aed9654`. Blood describes this release as
[pre-alpha](https://github.com/anomalyco/blood/blob/v0.0.19/README.md).
See [typed JSON](#typed-json), [ordered maps](#ordered-maps) and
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
A useful editor hint for Mori would show **cast**, **call** or **async** alongside the message.
Changing a handler's result to `()` can turn an ordinary waiting call into a fire-and-forget cast.

## The edit loop

Median wall time in milliseconds. Each command starts a new process. A changed file gets
a fresh constant in the last function before each run. No daemon was requested.

| Task | Mori | Blood |
|---|---:|---:|
| `check --json`, one function | 7.53 | 17.68 |
| `check --json`, 1,000 independent functions in one file | 18.08 | 62.38 |
| Default `test`, one passing assertion after editing its callee | 9.39 | 187.00 |
| Same test, no edit | 7.33 | 5.34 |

Mori interprets tests. Blood used native execution for the small test and reused the
verdict on the unchanged run. The harness checks execution versus cache hits. Blood
reported one definition rechecked after a leaf edit in the 1,000-function probe.
These results measure CLI latency on small inputs. Projects with many imports, edits to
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
by Blood's median using unrounded measurements. Each row measures a whole process.

| Workload | Mori ms | Blood ms | Mori / Blood |
|---|---:|---:|---:|
| [Fibonacci](../fibonacci.mori), sum below 37 | 196.20 | 85.01 | 2.31× |
| [Mandelbrot](../mandelbrot.mori), 800² serial | 105.23 | 95.92 | 1.10× |
| [Same grid](../parallel.mori), 8 lanes, 1 thread | 108.23 | 96.30 | 1.12× |
| Same grid, 8 lanes, 8 threads | 26.21 | 16.55 | 1.58× |
| [Split](../bulk.mori) 64 KiB × 5,000, count fields | 44.06 | 47.52 | 0.93× |
| Hex 64 KiB × 4,000, count output length | 79.34 | 15.16 | 5.23× |
| JSON quote 64 KiB × 3,000, count output length | 45.36 | 34.55 | 1.31× |
| [Read and aggregate](events.mori) 100,000 JSON lines | 12.86 | 15.88 | 0.81× |
| Same rows, reversed keys | 14.62 | 19.12 | 0.76× |

Mori produced smaller on-disk binaries for all seven pairs, about 90–147 KiB versus
181–360 KiB with the default release settings. File size says little about peak memory.

### Typed JSON

The [Mori](events.mori) and [Blood](events.blood) programs read stdin, split lines,
decode an integer, two strings and a boolean, then sum active IDs and string lengths.
Both runs below use the same 100,000 rows. Reversing the field order leaves each
value, line length and checksum unchanged. The times include startup, input, decoding,
aggregation and exit. They measure the whole program, including changes to line handling.

The table above uses 11 pairs per case. In a [separate run](m4-pro-typed.json)
with `--events --runs 31`, Mori finished first in all 31 pairs for each field order.

| JSON only, whole process | Mori ms | Blood ms | Mori / Blood |
|---|---:|---:|---:|
| Declaration order | 11.42 | 14.47 | 0.79× |
| Reversed keys | 13.32 | 17.74 | 0.75× |

Before the decoder change, the original declaration-order benchmark took
[77.18 ms in Mori](m4-pro-after.json). The new 11-pair median is about **6× faster**.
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
| Drain 5,000 | 3.77 | 3.57 | 1.06× |
| Drain 10,000 | 3.72 | 3.62 | 1.03× |
| Drain 20,000 | 3.77 | 3.93 | 0.96× |
| Drain 100,000 | 5.27 | 6.37 | 0.83× |
| Drain 200,000 | 7.13 | 9.31 | 0.77× |
| Drain 400,000 | 10.12 | 15.53 | 0.65× |
| Drain 1,000,000 | 21.95 | 40.40 | 0.54× |
| Churn 1,000,000 | 14.15 | 28.20 | 0.50× |

Before the change, Mori took 24.67, 80.37 and 291.55 ms at 5,000, 10,000 and 20,000
keys. Startup dominates short runs. Mori won 7 of the 11 pairs at 20,000. It won
all 11 at each size from 100,000 up, and all 11 on churn.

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

### Where to spend the next performance week

1. **Measure more JSON shapes.** Add retained records, arrays, nested objects, long
   strings and malformed rows. For multilingual inputs match Unicode scalar counts on
   both sides or sum UTF-8 byte lengths on both sides. Check allocation counts and peak
   memory alongside time before extending direct decoding.
2. **Avoid counting known ASCII twice.** Mori [scans Unicode scalars](../../runtime/rt_text.c#L112).
   Blood [reads a byte length](https://github.com/anomalyco/blood/blob/v0.0.19/std/text.blood#L29).
   On this ASCII input both counts agree. In a separate control, replacing the final
   `.length()` with `.to_utf8().length()` reduced Mori's hex time from **75.67 to 26.99 ms**
   and JSON quoting from **43.24 to 23.86 ms**. Blood took 14.41 and 31.09 ms respectively.
   The alternative even [copies the bytes](../../runtime/rt_text.c#L180). Try propagating
   known ASCII or a scalar count from the producer. Keep general Unicode semantics intact.
3. **Measure responsiveness before tuning scheduling.** Eight threads sped up the same
   eight lanes by 4.13× in Mori and 5.82× in Blood. These are actor calls versus
   [pooled tasks](parallel.blood), with equal striped rows and 52,651,229 steps. They do
   not isolate scheduling overhead. Port the server bursts and deadline probes from
   [Blood's scheduler suite](https://github.com/anomalyco/blood/blob/v0.0.19/bench/scheduler-eval/README.md#workloads).
   Compare p99 latency at equal throughput, memory per live worker and completed work.
   Count timeouts. For recursion, profile [trace maintenance](../../lib/native/emit.ml#L830)
   and generated code before changing anything. Keep crash traces, preemption and overflow checks.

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
For small checks, use `python3 bench/blood/compare.py --check`. To time just the
ordered maps, use `python3 bench/blood/compare.py --maps`. For the two JSON workloads,
use `python3 bench/blood/compare.py --events --runs 31`. To include these
pairs in the [normal comparison](../README.md#including-blood), add `--blood` to
`python3 bench/compare.py` for checks or `python3 bench/compare.py input.txt` for timings.

```sh
opam exec --switch=. -- dune build --profile release bin/main.exe
python3 bench/blood/compare.py --blood /path/to/blood --runs 11 --samples /tmp/mori-blood.json
```

[Runner](compare.py) · [Raw samples and binary sizes](m4-pro-typed.json) ·
[After map changes](m4-pro-after.json) ·
[Baseline and controls](m4-pro.json).
Apple M4 Pro, arm64 macOS 27.2.1, Apple Clang 21.0.0, OCaml 5.5.2 and Blood
`0.0.19 #54f5e63e`. The runner builds temporary packages, discards one warm-up per
side and shuffles the two programs within each of 11 pairs using seed 912. It includes
startup and program input handling. It excludes compilation, fixture creation and file
edits. Thread settings are 1 except for the eight-thread grid. There is no CPU pinning.

Each invocation must succeed and return its expected answer. Each 8,961,402-byte ASCII
event file includes escaped newlines and quotes. Both must print `66666 3335959415`.
Bulk checks verify counts only. Short runs include significant startup.
The baseline controls were separate 11-pair map and 11-triple length runs, using the same inputs
and one warm-up. To repeat them, compare `mori run drain.mori N` with its built binary
from this directory, and make the two length substitutions above in a temporary copy
of [bulk.mori](../bulk.mori). The runner itself measures the unmodified programs.
