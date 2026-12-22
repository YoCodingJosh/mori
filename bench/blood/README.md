# Mori and Blood on Apple silicon

**Give developers the shortest path from a failing concurrent program to a verified fix.**
Mori already has fast checks, typed holes, supervised actors and reproducible schedules.
Blood makes a larger system easier to explore from a terminal. The opportunity is to put
Mori's compiler, simulator and tests behind one consistent set of tools for editors and agents.

**Mori now leads on large ordered maps.** Inserting and removing a million integer keys
took 18.35 ms in Mori and 33.54 ms in Blood. With 4,096 live entries and a million
replacements, Mori took 13.00 ms and Blood took 26.77 ms. [Typed JSON](events.mori)
and hex encoding still take over five times as long in Mori.

These are [local measurements](m4-pro-after.json) of Mori after the map change and
[Blood 0.0.19](https://github.com/anomalyco/blood/releases/tag/v0.0.19) on one Mac.
The [baseline](m4-pro.json) used Mori `f46bdc4`. Blood describes this release as
[pre-alpha](https://github.com/anomalyco/blood/blob/v0.0.19/README.md).
See [how to run the comparison](#reproduce) and the [map results](#ordered-maps).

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
| `check --json`, one function | 7.01 | 17.40 |
| `check --json`, 1,000 independent functions in one file | 17.31 | 60.92 |
| Default `test`, one passing assertion after editing its callee | 9.39 | 187.63 |
| Same test, no edit | 7.07 | 5.38 |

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
| [Fibonacci](../fibonacci.mori), sum below 37 | 190.22 | 84.17 | 2.26× |
| [Mandelbrot](../mandelbrot.mori), 800² serial | 105.75 | 96.07 | 1.10× |
| [Same grid](../parallel.mori), 8 lanes, 1 thread | 107.05 | 95.96 | 1.12× |
| Same grid, 8 lanes, 8 threads | 26.06 | 16.56 | 1.57× |
| [Split](../bulk.mori) 64 KiB × 5,000, count fields | 42.19 | 45.86 | 0.92× |
| Hex 64 KiB × 4,000, count output length | 76.51 | 14.27 | 5.36× |
| JSON quote 64 KiB × 3,000, count output length | 42.35 | 31.35 | 1.35× |
| [Read and aggregate](events.mori) 100,000 JSON lines | 77.18 | 13.59 | 5.68× |

Mori produced smaller on-disk binaries for all seven pairs, about 90–147 KiB versus
181–360 KiB with the default release settings. File size says little about peak memory.

### Ordered maps

[Drain](drain.mori) inserts keys from zero to N − 1 and removes them in insertion order.
[Churn](churn.mori) fills a 4,096-entry window, removes its oldest entry and inserts a new
one a million times, then drains the window. Both programs sum every removed value.
The [Blood drain](drain.blood) and [churn](churn.blood) use
[OrderedMap](https://github.com/anomalyco/blood/blob/v0.0.19/std/map/ordered.blood#L685).
Each time includes startup, inserts, deletes, checksum and exit.

| Workload | Mori ms | Blood ms | Mori / Blood |
|---|---:|---:|---:|
| Drain 5,000 | 2.97 | 2.75 | 1.08× |
| Drain 10,000 | 2.66 | 2.62 | 1.02× |
| Drain 20,000 | 2.74 | 2.78 | 0.98× |
| Drain 100,000 | 4.84 | 5.61 | 0.86× |
| Drain 200,000 | 6.09 | 8.47 | 0.72× |
| Drain 400,000 | 9.16 | 14.06 | 0.65× |
| Drain 1,000,000 | 18.35 | 33.54 | 0.55× |
| Churn 1,000,000 | 13.00 | 26.77 | 0.49× |

Before the change, Mori took 24.67, 80.37 and 291.55 ms at 5,000, 10,000 and 20,000
keys. At 20,000 the new median is about **107× faster** than that earlier run. Startup
dominates these short runs. Mori won only 5 of the 11 pairs at 20,000. It won all 11
at each size from 200,000 up, and all 11 on churn.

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

1. **Decode straight into flat records.** The [events pair](events.blood) reads stdin,
   splits lines, decodes four fields and sums active IDs and string lengths. Mori
   [parses an intermediate value](../../runtime/rt_json.c#L80) and then
   [looks up each field](../../runtime/rt_json.c#L410). Blood
   [passes bytes and a cursor to the type's decoder](https://github.com/anomalyco/blood/blob/v0.0.19/std/json.blood#L1108).
   Measure input splitting and allocations separately. Prototype a derived decoder with
   a fallback for complex cases. Preserve exact numbers, duplicate keys, error paths and
   locations against [the current suite](../../test/cram/build-json.t). A first target is
   below 30 ms here, then below Blood on varied short, long, escaped and multilingual inputs.
2. **Avoid counting known ASCII twice.** Mori [scans Unicode scalars](../../runtime/rt_text.c#L112).
   Blood [reads a byte length](https://github.com/anomalyco/blood/blob/v0.0.19/std/text.blood#L29).
   On this ASCII input both counts agree. In a separate control, replacing the final
   `.length()` with `.to_utf8().length()` reduced Mori's hex time from **75.67 to 26.99 ms**
   and JSON quoting from **43.24 to 23.86 ms**. Blood took 14.41 and 31.09 ms respectively.
   The alternative even [copies the bytes](../../runtime/rt_text.c#L180). Try propagating
   known ASCII or a scalar count from the producer. Keep general Unicode semantics intact.
3. **Measure responsiveness before tuning scheduling.** Eight threads sped up the same
   eight lanes by 4.11× in Mori and 5.79× in Blood. These are actor calls versus
   [pooled tasks](parallel.blood), with equal striped rows and 52,651,229 steps. They do
   not isolate scheduling overhead. Port the server bursts and deadline probes from
   [Blood's scheduler suite](https://github.com/anomalyco/blood/blob/v0.0.19/bench/scheduler-eval/README.md#workloads).
   Compare p99 latency at equal throughput, memory per live worker and completed work.
   Count timeouts. For recursion, profile [trace maintenance](../../lib/native/emit.ml#L815)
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
ordered maps, use `python3 bench/blood/compare.py --maps`. To include these
pairs in the [normal comparison](../README.md#including-blood), add `--blood` to
`python3 bench/compare.py` for checks or `python3 bench/compare.py input.txt` for timings.

```sh
opam exec --switch=. -- dune build --profile release bin/main.exe
python3 bench/blood/compare.py --blood /path/to/blood --runs 11 --samples /tmp/mori-blood.json
```

[Runner](compare.py) · [Raw samples and binary sizes](m4-pro-after.json) ·
[Baseline and controls](m4-pro.json).
Apple M4 Pro, arm64 macOS 27.2.1, Apple Clang 21.0.0, OCaml 5.5.2 and Blood
`0.0.19 #54f5e63e`. The runner builds temporary packages, discards one warm-up per
side and shuffles the two programs within each of 11 pairs using seed 912. It includes
startup and program input handling. It excludes compilation, fixture creation and file
edits. Thread settings are 1 except for the eight-thread grid. There is no CPU pinning.

Each invocation must succeed and return its expected answer. The 8,961,402-byte ASCII
event file includes escaped newlines and quotes. The expected result is `66666 3335959415`.
Bulk checks verify counts only. Short runs include significant startup.
The baseline controls were separate 11-pair map and 11-triple length runs, using the same inputs
and one warm-up. To repeat them, compare `mori run drain.mori N` with its built binary
from this directory, and make the two length substitutions above in a temporary copy
of [bulk.mori](../bulk.mori). The runner itself measures the unmodified programs.
