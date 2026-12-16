# Mori after M11 · Language and interpreter review

**December 15, 2026 · `0125bc4` to `f7f175b` · 37 commits**

Mori’s actor model is now convincing enough to use for teaching concurrency. The best example is a
six-second write. With a simulated clock I can test the timeout, wait for the system to settle and
verify what was actually committed in milliseconds. I would fix deadline handling and the paths that
turn a checked program into an interpreter failure before putting HTTP traffic through this
scheduler.

The previous round of fixes held up. I replayed 29 earlier files and tried 28 new ones, including
controls and intentionally failing programs. The findings and measurements below refer to `f7f175b`.
The performance section compares that revision to a temporary build with three changes.

## Running the cases

The [selected reproductions](cases/) include programs that fail or crash on the reviewed revision.
They are separate from the passing regression suite. From the repository root, run
`assertions.mori`, `monitors.mori` and `outer-task.mori` with `test`. Use `run` for the other files.

```sh
dune exec mori -- test docs/reviews/m11/cases/monitors.mori
dune exec mori -- run docs/reviews/m11/cases/deadlines.mori
```

## Correctness

### 1. High · Awaiting later changes whether a reply was on time

[D0081](https://github.com/YoCodingJosh/mori/blob/f7f175b6c1ede20d2db50b3cefad433e6e64bc4732814cde589cc9ce362bb768/docs/decisions.md?plain=1#L1603) starts the five-second deadline at send time. The
[deadline example](cases/deadlines.mori) compares three calls on a simulated clock.

| Reply arrives | Caller awaits | Observed | Required |
|---|---|---|---|
| 4 s | 7 s | 42 | 42 |
| 6 s | Immediately | Timeout | Timeout |
| 6 s | 7 s | 42 | Timeout |

[`Sched.call`](https://github.com/YoCodingJosh/mori/blob/f7f175b6c1ede20d2db50b3cefad433e6e64bc4732814cde589cc9ce362bb768/lib/interp/sched.ml#L303) records the deadline.
[`Sched.await`](https://github.com/YoCodingJosh/mori/blob/f7f175b6c1ede20d2db50b3cefad433e6e64bc4732814cde589cc9ce362bb768/lib/interp/sched.ml#L320) starts a timer only for a pending reply. Until
then [`Sched.answer`](https://github.com/YoCodingJosh/mori/blob/f7f175b6c1ede20d2db50b3cefad433e6e64bc4732814cde589cc9ce362bb768/lib/interp/sched.ml#L256) accepts any completion. This affects
`Task.await_all` because it walks tasks in order. A later task can get extra time while the caller
waits on an earlier one.

**Fix** — Settle each task against its original deadline when the reply or failure arrives. Preserve
a timely result for a late reader. A check of the clock at `await` alone would break the first row.
Test all three rows and a batch with a delayed first reader.

**Separate, expected behavior** — [A slow write](https://github.com/YoCodingJosh/mori/blob/baf73451d8e2f31a23f15f3339f7115b985da5480f00d492ba088d2d17db5517/test/cram/simulate.t#L180) timed out at
five seconds and still committed exactly once in all 50 simulations. A timeout tells a client it
stopped waiting. Retrying a write may duplicate it. Put that sentence beside the
[message table](https://github.com/YoCodingJosh/mori/blob/f7f175b6c1ede20d2db50b3cefad433e6e64bc4732814cde589cc9ce362bb768/docs/design.md?plain=1#L313) before M12.

### 2. High · Two checked plugin programs terminate the host

Both plugin snippets pass `mori check --plugin --returns String` when checked on their own. Both
host scripts exit 125.

- `return 42` escapes [`Mori.eval[String]`](cases/returns.mori) as `Value.Return(_)`. The
  [jump checker](https://github.com/YoCodingJosh/mori/blob/f7f175b6c1ede20d2db50b3cefad433e6e64bc4732814cde589cc9ce362bb768/lib/types/stmts.ml#L221) has no expected return type here and
  [the last statement](https://github.com/YoCodingJosh/mori/blob/f7f175b6c1ede20d2db50b3cefad433e6e64bc4732814cde589cc9ce362bb768/lib/types/stmts.ml#L41) gets a fresh type. The
  [plugin runner](https://github.com/YoCodingJosh/mori/blob/f7f175b6c1ede20d2db50b3cefad433e6e64bc4732814cde589cc9ce362bb768/lib/interp/sandbox.ml#L134) never handles the jump. I also reproduced
  this as a plain script on the previous revision. Decide whether script-level returns are legal.
  Reject them with a precise diagnostic, or type every early exit against the requested result and
  handle it at the script boundary. Include a return inside an `if`.
- An explicitly annotated `Regex` (`let r: Regex = /abc/` followed by `r`) reaches
  [a caller expecting `String`](cases/regex.mori). Calling `text.length()` fails with “the
  interpreter expected a String, found a Regex”. [The annotation](https://github.com/YoCodingJosh/mori/blob/f7f175b6c1ede20d2db50b3cefad433e6e64bc4732814cde589cc9ce362bb768/lib/types/annot.ml#L36)
  uses `Ty.Error` for omitted capture information.
  [The result checker](https://github.com/YoCodingJosh/mori/blob/f7f175b6c1ede20d2db50b3cefad433e6e64bc4732814cde589cc9ce362bb768/lib/types/plugin_result.ml#L100) suppresses a failed unification
  whenever *any* part of the inferred type contains that marker. Keep unknown captures distinct from
  an actual type error. Require E0104 for the outer mismatch and test both the CLI and the host.

### 3. High · A linked crash can leave the caller waiting indefinitely

In a plugin, a linked worker panics with `broken`. The caller gets a generic deadlock error. Adding
an [unrelated one-hour timer](cases/waiting.mori) delays that error by exactly one simulated hour.
The worker crashed at time zero.

[Link propagation](https://github.com/YoCodingJosh/mori/blob/f7f175b6c1ede20d2db50b3cefad433e6e64bc4732814cde589cc9ce362bb768/lib/interp/life.ml#L155) ends the plugin’s root process. The scheduler
discards its old continuation, which was the route to
[`finish`](https://github.com/YoCodingJosh/mori/blob/f7f175b6c1ede20d2db50b3cefad433e6e64bc4732814cde589cc9ce362bb768/lib/interp/sandbox.ml#L136). The caller only wakes via the
[idle fallback](https://github.com/YoCodingJosh/mori/blob/f7f175b6c1ede20d2db50b3cefad433e6e64bc4732814cde589cc9ce362bb768/lib/interp/sched.ml#L152). If work keeps the scheduler busy, that fallback
never runs. Give the plugin root an explicit termination callback. Resolve the caller once with the
link cause even when the root cannot resume. A crash of an unlinked worker should still be local.

### 4. High · A monitor can send the wrong types to a checked handler

[This watcher](cases/down.mori) calls `monitor` through a helper. Its `down` accepts `Int` and
`String`. Checking succeeds, then the runtime supplies `Monitor` and `ExitReason` and the
interpreter exits 125. The [runtime guard](https://github.com/YoCodingJosh/mori/blob/f7f175b6c1ede20d2db50b3cefad433e6e64bc4732814cde589cc9ce362bb768/lib/interp/life.ml#L297) checks only the message
selector. The [static check](https://github.com/YoCodingJosh/mori/blob/f7f175b6c1ede20d2db50b3cefad433e6e64bc4732814cde589cc9ce362bb768/lib/types/actors.ml#L134) depends on a direct use and matches
by name. It also accepts a correctly typed handler with the wrong label,
`on down(m: Monitor, why: ExitReason)`, which later crashes saying the handler is missing.

Resolve the full `down(_:reason:)` signature, including unit result, once per actor. Carry its
validity into the runtime behavior. Report E0092 at a direct mismatch and give a normal actor
failure when an indirect caller cannot receive `down`. Suggest `reason why: ExitReason` when the
author wants the local name `why`.

### 5. High · Nested and final work can escape budget accounting

The [budget example](cases/budget.mori) runs all three checks in order.

| Case | Observed on this revision | Repair |
|---|---|---|
| Two five-step loops with the second in a simulation | Six reductions allow `Ok(42)`. The plain ten-step loop is stopped. | [Nested runs](https://github.com/YoCodingJosh/mori/blob/f7f175b6c1ede20d2db50b3cefad433e6e64bc4732814cde589cc9ce362bb768/lib/interp/sched.ml#L197) save a partly spent slice and restore it unchanged. Charge work before entering and recalculate the allowance on return. |
| Large final result with a 1,000,000-byte limit | A 1,920,000-byte string is accepted. One extra loop step makes the same allocation fail. Five paired trials agreed. | [`finish`](https://github.com/YoCodingJosh/mori/blob/f7f175b6c1ede20d2db50b3cefad433e6e64bc4732814cde589cc9ce362bb768/lib/interp/sandbox.ml#L94) commits success before [the scheduler checks exhaustion](https://github.com/YoCodingJosh/mori/blob/f7f175b6c1ede20d2db50b3cefad433e6e64bc4732814cde589cc9ce362bb768/lib/interp/sched.ml#L147). Check the final slice before publishing success. Memory sampling will still be approximate. |
| Maximum positive `Int` as the reduction limit | The result says `OutOfBudget(-1 reductions)`. | [The conversion](https://github.com/YoCodingJosh/mori/blob/f7f175b6c1ede20d2db50b3cefad433e6e64bc4732814cde589cc9ce362bb768/lib/interp/sandbox.ml#L78) narrows a 64-bit value to an OCaml `int`. Preserve the width or report an explicit limit. Guard the extra step used in slice arithmetic, too. |

### 6. Medium · Simulation can change the calling run

- [An outer task](cases/outer-task.mori) is waiting for a handler that immediately returns 1. A
  simulated reader awaits that task. Its simulated timer marks the shared reply as timed out, so the
  outer caller fails in milliseconds. The [await path](https://github.com/YoCodingJosh/mori/blob/f7f175b6c1ede20d2db50b3cefad433e6e64bc4732814cde589cc9ce362bb768/lib/interp/sched.ml#L320) should
  check `reply.callee.run` before installing a timer or waker, as
  [actor sends](https://github.com/YoCodingJosh/mori/blob/f7f175b6c1ede20d2db50b3cefad433e6e64bc4732814cde589cc9ce362bb768/lib/interp/sched.ml#L284) already do.
- [Two monitors](cases/monitors.mori) created in different runs compare equal, and cancelling the
  outer one inside the simulation cancels the inner one. Both runs start at `Monitor#1`. Give
  monitors the same run identity as refs in [comparison](https://github.com/YoCodingJosh/mori/blob/f7f175b6c1ede20d2db50b3cefad433e6e64bc4732814cde589cc9ce362bb768/lib/interp/compare.ml#L62) and
  [cancellation](https://github.com/YoCodingJosh/mori/blob/f7f175b6c1ede20d2db50b3cefad433e6e64bc4732814cde589cc9ce362bb768/lib/interp/life.ml#L315). The printed number can stay local to the run.

### 7. Medium · Two lifecycle races leave work behind

- [Restarting siblings](cases/supervisor.mori) — With `OneForAll`, one sibling links to its
  supervisor. When another crashes, stopping the linked sibling stops the supervisor.
  [The next line](https://github.com/YoCodingJosh/mori/blob/f7f175b6c1ede20d2db50b3cefad433e6e64bc4732814cde589cc9ce362bb768/lib/interp/life.ml#L188) restarts both children anyway. I got
  `Err(stopped)` from the supervisor and `Ok(true)` from both workers. Recheck the supervisor’s life
  and generation after propagating stops. Resolve queued calls if there is no next life.
- [Cancelling a queued notification](cases/queued.mori) — The watcher is asleep on a manual clock.
  The target dies, the main process cancels the monitor, then the watcher wakes and still counts one
  `down`. [Enqueuing](https://github.com/YoCodingJosh/mori/blob/f7f175b6c1ede20d2db50b3cefad433e6e64bc4732814cde589cc9ce362bb768/lib/interp/life.ml#L60) removes the watcher lookup too soon for
  [`demonitor`](https://github.com/YoCodingJosh/mori/blob/f7f175b6c1ede20d2db50b3cefad433e6e64bc4732814cde589cc9ce362bb768/lib/interp/life.ml#L324) to find the right mailbox. Retain the watcher
  through delivery or cancellation. If only the watcher should be allowed to cancel, specify that
  rule and diagnose other callers.

### 8. Data conversion · Decide what to do with duplicate numeric keys

[These inputs](cases/numbers.mori) illustrate a remaining edge in the JSON changes.
`{"1":"oak","01":"elm"}` decodes as `Ok({1: "elm"})`.
[Key conversion](https://github.com/YoCodingJosh/mori/blob/f7f175b6c1ede20d2db50b3cefad433e6e64bc4732814cde589cc9ce362bb768/lib/interp/json_rt.ml#L170) accepts both spellings and
[map construction](https://github.com/YoCodingJosh/mori/blob/f7f175b6c1ede20d2db50b3cefad433e6e64bc4732814cde589cc9ce362bb768/lib/interp/prims_json.ml#L112) silently replaces the first entry. D0076
leaves collisions between distinct spellings open. I’d reject the second key and name both
spellings.

The old fixed-point case now round-trips exactly. Adding `e0` still loses the fractional part, as
[the documented float conversion](https://github.com/YoCodingJosh/mori/blob/f7f175b6c1ede20d2db50b3cefad433e6e64bc4732814cde589cc9ce362bb768/docs/coverage.md?plain=1#L403) allows. `1e-9` produces “expected
a number, found a number”. Explain the exponent limitation in the error. If exact exponent support
matters, apply a bounded decimal shift to the original digits.

## Performance

**The biggest practical win is reclaiming completed evaluations.** Supervisor startup and
short-circuiting list queries were the simplest speedups. I built both revisions and a third
experimental copy with the same release profile, then ran each measurement five times. The table
shows local medians.

| Workload | `f7f175b` | Temporary experiment |
|---|---:|---:|
| [80 discarded 1 MB results](perf/retention.mori), peak process RSS | 122.2 MiB | 15.1 MiB |
| [Start a supervisor](perf/supervise.mori) with 8,000 distinct, already spawned children | 163.55 ms | 3.10 ms |
| [2,000 `any` queries](perf/first.mori), first element matches in a list of 100,000 | 785.81 ms | 0.12 ms |

1. **Release completed plugin roots.** [Registration](https://github.com/YoCodingJosh/mori/blob/f7f175b6c1ede20d2db50b3cefad433e6e64bc4732814cde589cc9ce362bb768/lib/interp/sandbox.ml#L186) leaves
   each root in the scheduler’s process table. The process points to its plugin, whose
   [ending](https://github.com/YoCodingJosh/mori/blob/f7f175b6c1ede20d2db50b3cefad433e6e64bc4732814cde589cc9ce362bb768/lib/interp/sandbox.ml#L94) retains the result. Peak RSS rose from 23.9 MiB at
   10 calls to 122.2 MiB at 80. Returning 16 bytes on each of 80 calls used 10.4 MiB. The experiment
   omits registration for the root, which has no public `Ref`. It covers this actor-free case.
   Stopped actors, debug tables and other retained records deserve a separate lifetime review.
2. **Deduplicate children in one pass.** [`Supervisor.start`](https://github.com/YoCodingJosh/mori/blob/f7f175b6c1ede20d2db50b3cefad433e6e64bc4732814cde589cc9ce362bb768/lib/interp/life.ml#L357)
   scans and copies the accumulated list for each child. A table of seen process IDs plus a filter
   preserves first occurrence and child order, which `RestForOne` needs.
3. **Stop searching when the predicate matches.** [`List.any`](https://github.com/YoCodingJosh/mori/blob/f7f175b6c1ede20d2db50b3cefad433e6e64bc4732814cde589cc9ce362bb768/lib/interp/prims.ml#L618)
   first [copies every element into an array](https://github.com/YoCodingJosh/mori/blob/f7f175b6c1ede20d2db50b3cefad433e6e64bc4732814cde589cc9ce362bb768/lib/interp/value.ml#L178). Traversing the
   vector directly removes that copy. This deliberately measures the best case for a
   short-circuiting search. The [correctness control](https://github.com/YoCodingJosh/mori/blob/baf73451d8e2f31a23f15f3339f7115b985da5480f00d492ba088d2d17db5517/test/cram/run.t#L201) also covers
   empty lists, tail matches, misses and skipped work. Apply the same idea to `find` and `all` after
   profiling.
4. **Remove cancelled watches.** I timed
   [registration followed immediately by cancellation](perf/monitor-churn.mori) against one live
   actor. There were zero active watches between iterations. Going from 1,000 to 8,000 pairs raised
   elapsed time from 0.90 to 85.87 ms. [Registration](https://github.com/YoCodingJosh/mori/blob/f7f175b6c1ede20d2db50b3cefad433e6e64bc4732814cde589cc9ce362bb768/lib/interp/life.ml#L304) appends to a
   growing list and [cancellation](https://github.com/YoCodingJosh/mori/blob/f7f175b6c1ede20d2db50b3cefad433e6e64bc4732814cde589cc9ce362bb768/lib/interp/life.ml#L326) leaves the old IDs there.
   Consider an ordered collection with direct removal or periodic compaction. This recommendation is
   separate from the three experimental changes.

### Existing CPU benchmarks

| End-to-end, release builds | `0125bc4` | `f7f175b` | Change in median |
|---|---:|---:|---:|
| Fibonacci 34 | 484.55 ms | 493.90 ms | +1.9% |
| Loops 40, 1,000 × 10,000 | 421.97 ms | 452.42 ms | +7.2% |
| Levenshtein, 25 generated strings | 98.50 ms | 101.88 ms | +3.4% |

I alternated process order and included CLI startup and checking. I used the repository’s
[benchmark programs](https://github.com/YoCodingJosh/mori/blob/f7f175b6c1ede20d2db50b3cefad433e6e64bc4732814cde589cc9ce362bb768/bench/README.md). Each Levenshtein argument was 10 repetitions of
`mori` followed by its index, from 0 to 24. The loop result merits profiling assignment and indexed
updates. This comparison spans 37 commits, so it cannot identify the cause. I’d prioritize the
measured scaling problems first.

## Usability

**Lead with a working script, then a simulation.** The [README example](https://github.com/YoCodingJosh/mori/blob/f7f175b6c1ede20d2db50b3cefad433e6e64bc4732814cde589cc9ce362bb768/README.md) prints
`3.14` and `9.14` as promised. At the time of review both the README and the
[corpus guide](https://github.com/YoCodingJosh/mori/blob/f7f175b6c1ede20d2db50b3cefad433e6e64bc4732814cde589cc9ce362bb768/examples/README.md) still said there was no compiler. I would show these
commands immediately after setup.

```sh
dune exec mori -- run examples/hello.mori
dune exec mori -- run examples/job-queue.mori < examples/job-queue.in
dune exec mori -- test examples/chat-room.mori
```

`mori run examples/chat-room.mori` exits successfully and prints nothing. `mori test` runs four
tests with 200 simulations each. When a file has tests but no entry point or script statements, an
advisory on stderr would save a first-time user a trip to the source.

### Make actor behavior visible where it matters

**One signature changes whether the last line runs.** A script ending with a call to
`on log(_ message: String) { stdio.print(message) }` exits 0 with no output. Changing the handler to
return `true` with result type `Bool` prints `done`. Both callers write `logger.log("done")`. That
follows [D0041](https://github.com/YoCodingJosh/mori/blob/f7f175b6c1ede20d2db50b3cefad433e6e64bc4732814cde589cc9ce362bb768/docs/decisions.md?plain=1#L674), since the script ends before the cast is handled.
Teach this pair together. Prefer `send` in examples when no acknowledgment is intended. Consider a
focused warning for an implicit cast as the final action of a script, with an explicit `send` to
acknowledge that intent.

**Settling does not assert that actors survived.** In [these two tests](cases/assertions.mori) the
worker runs `assert 1 == 2`. The unlinked case passes silently. With `link(spawn Worker())`, it
fails and reports the seed. [D0048](https://github.com/YoCodingJosh/mori/blob/f7f175b6c1ede20d2db50b3cefad433e6e64bc4732814cde589cc9ce362bb768/docs/decisions.md?plain=1#L832) sounds broader than
[D0083](https://github.com/YoCodingJosh/mori/blob/f7f175b6c1ede20d2db50b3cefad433e6e64bc4732814cde589cc9ce362bb768/docs/decisions.md?plain=1#L1688). Clarify [`Sim.settle`](https://github.com/YoCodingJosh/mori/blob/f7f175b6c1ede20d2db50b3cefad433e6e64bc4732814cde589cc9ce362bb768/stdlib/prelude.mori#L558)
and show both patterns. Use a link when a worker crash should fail the test. Use a monitor or `try`
when the crash is the behavior under test.

### Four small changes that would improve debugging

| What I tried | What happened | Suggested change |
|---|---|---|
| Paste the [replay hint](https://github.com/YoCodingJosh/mori/blob/f7f175b6c1ede20d2db50b3cefad433e6e64bc4732814cde589cc9ce362bb768/lib/interp/simulate.ml#L20) | `mori test --seed 164bf24d288bd1fd` says “give one or more files”. Adding `assertions.mori` reproduces the failure. | Include the quoted path. For a simulation in [a script](cases/deadlines.mori), the suggested `test` command with a path reports zero tests. Offer a runnable `run` command there. |
| Jump to [`room.join`](https://github.com/YoCodingJosh/mori/blob/f7f175b6c1ede20d2db50b3cefad433e6e64bc4732814cde589cc9ce362bb768/examples/chat-room.mori#L113) | `mori query type examples/chat-room.mori:113:19` knows the signature. `query def` says “no name”. The adjacent `room` resolves. | Let [`query def`](https://github.com/YoCodingJosh/mori/blob/f7f175b6c1ede20d2db50b3cefad433e6e64bc4732814cde589cc9ce362bb768/bin/query_command.ml#L65) consult the typed handler table when resolution alone has no definition. |
| Use `async` on `on bump() -> ()` | E0089 says “declared without `->`” even though the return type is explicit. Removing `async` leaves no task to await. | Say “returns `()`” and offer the acknowledgment option from [the error guide](https://github.com/YoCodingJosh/mori/blob/f7f175b6c1ede20d2db50b3cefad433e6e64bc4732814cde589cc9ce362bb768/docs/errors/E0089.md?plain=1#L16). |
| Write `if values.any { it == 1 } { … }` | The parser complains about `it` and the second brace. I encountered this while writing the benchmark. | Suggest `if (values.any { it == 1 }) { … }`. [D0003](https://github.com/YoCodingJosh/mori/blob/f7f175b6c1ede20d2db50b3cefad433e6e64bc4732814cde589cc9ce362bb768/docs/decisions.md?plain=1#L40) has a clear rule that the diagnostic can teach. |

## Verification and replay

The build at `f7f175b`, forced Dune tests, OCaml formatting, Mori formatting of examples, standard
library and benchmarks, and checks of all 26 top-level example files plus their library module
passed. The expected typed hole in `traffic-light.mori` remains. The suite covers 23 runnable corpus
entries. The experimental release build passed `dune runtest` separately.

The earlier cases now show `[2] [1]` after the nested queue update, identical explicit and implicit
returns, exact fixed-point and integer-key JSON, correct unsigned bounds and a completed
1,000,001-step countdown. Read-only creation, optional mutation, a mismatched protocol receiver,
escaping an actor helper and both ambiguous label cases get diagnostics. W0004 flags the discarded
error. The acknowledgment case now runs and returns `Ok("oak")`.

To repeat the performance workloads, build the revision you want to measure with the release
profile. The first three programs print elapsed microseconds using Mori’s clock. The last discards
its results. GNU time reports the peak resident memory for the whole process in KiB.

```sh
dune build --profile release bin/main.exe
mori=./_build/default/bin/main.exe
perf=docs/reviews/m11/perf
"$mori" run "$perf/supervise.mori"
"$mori" run "$perf/first.mori"
"$mori" run "$perf/monitor-churn.mori"
/usr/bin/time -f '%M' "$mori" run "$perf/retention.mori"
```

The review used OCaml 5.5.2 and Dune 3.25.0. Sample five fresh processes per workload and compare
medians on the same machine. The three performance changes leave the correctness findings and
monitor cancellation work open.

## Follow-up · December 15, 2026

The links above are pinned to `f7f175b`, or to `baf7345` for the two tests this review added,
so they keep showing the code as reviewed. Since then:

- **Finding 1 is fixed** by [D0087](../../decisions.md) in `4870165`. An answer that comes
  after its deadline is dropped, so the third row of its table now times out and
  `Task.await_all` gives no task extra time. D0081's “unless the reply came” allowed the old
  behavior, so the fix needed a decision record as well as code.
- **Retention.** The three experimental changes landed as `acade53`. Keeping the plugin root
  out of the process table covered only top-level plugins that spawn nothing. Every actor a
  plugin spawns, and an outer plugin's list of members, still reached the result, so one
  actor or one level of nesting kept all 80 results (124 MiB peak). `d3e6418` drops the
  result once the caller has it, which covers every path.
- **Searches.** `List.any` already stopped at the first match. Its cost was copying the whole
  list first, which mattered even with no match: 347 ms before and 216 ms after, over 100,000
  elements. `d503782` removes the copy from `all`, `find`, `contains` and `index_of` too.
- **Budget, third row.** The narrowed limit is negative, so the plugin is refused at once. The
  message shows the wrong limit, but no work escapes the budget, unlike the other two rows.
- **Findings 2 to 8 are fixed.** Every case in [cases/](cases/) now gives the behavior the
  finding asks for. Three fixes change the language or the library, so each has a decision record,
  which Josh approved:
  - Finding 2, `637b5dc`: `return` outside a function or block is E0106, with a fix that
    removes it where it ends a script ([D0088](../../decisions.md)).
  - Finding 3, `ec0cc43`: a written `Regex` no longer counts as a type error, so `match`
    coverage and E0104 see it.
  - Finding 4, `6036925`: a plugin ends as soon as a link ends the process running it.
  - Finding 5, `96d1c50`: a simulation charges the steps made before it, the last slice is
    counted before the value is given, and the largest `Int` budget no longer wraps. The
    third row now gives `Ok(1)`.
  - Finding 6, `d851bce`: monitors carry their run, and a simulation crashes on an outer
    task or monitor, as it does on an outer actor ([D0089](../../decisions.md)).
  - Finding 7, `d2d354d`, `138e474` and `5208b75`: `down` is checked by label and by type,
    where `monitor` runs too; a supervisor stopped mid-restart restarts no one; and any
    process's `demonitor` takes back a queued `down`.
  - Finding 8, `433dc8b`: a key spelled twice fails naming both spellings, and a `Decimal`'s
    exponent is exact within 1,000 places ([D0090](../../decisions.md)).
- **Monitor churn.** `a5fbe27` removes a cancelled monitor from the watched actor's list. The
  [churn workload](perf/monitor-churn.mori) went from 86 ms to 0.8 ms.
- **Usability.** The README and the corpus guide were already updated in `baf7345`. Since then:
  - `db6fb6c`: a failing run prints a replay command with its file and arguments, and a
    script's run suggests `mori run --seed`, which is new.
  - `32f3577`: E0089 says a handler declared `-> ()` returns `()`, and offers a result
    type as well as removing the keyword.
  - `6627172`: a trailing block in a head is E0107, which teaches D0003 and offers to put
    the call in parentheses, instead of two unrelated errors.
  - `ecbea0e`: `query def` finds the method or handler a call chose.
  - `2fc0d1f`: `mori run` says when a file has nothing to run, and how to run its tests.
  - `d45befc`: D0048, `Sim.settle` and the README say that settling does not check actors
    survived, and show a link and a monitor.
  - `a22b4de`: a script that ends on a cast is warning W0005, which `send` silences
    ([D0091](../../decisions.md), which Josh approved).
  - Not done: the corpus still casts without `send`. Its programs follow the design's
    listings, so changing them is for Josh to decide.
