# Mori — Language Review

A review of the Mori language design, type system, actor model, syntax, and runtime trade-offs,
written against `main` (`6bf1a3c`) as input for `0.1.1` / `0.2.0` planning.

## Summary

Mori is unusually coherent for an early language. The eight ranked principles in
[design.md](design.md) and the corpus-driven [decision records](decisions.md) show up consistently
in real programs (`examples/bank-transfer.mori`, `examples/chat-room.mori`,
`examples/frame-parser.mori`). The central bet — immutable ML/Swift value semantics, Erlang-style
actors with typed protocols, explicit capabilities, and Perceus RC native compilation — fits
together with very little friction.

The main issues are not problems with the foundation; they are:

1. A few concrete cracks where the implementation strains against Mori's own principles.
2. The natural next layer of type-system and actor generality needed to move from self-contained
   programs to a reusable library ecosystem.

---

## 1. What works well (preserve these)

- **Mutable value semantics (`var`, `var self`, places) + value-capturing closures (D0029, D0043).**
  Imperative updates (`self.entries[sku].count -= count`, removing from `seats` while iterating
  `seats.entries()`) stay free of aliasing bugs without a borrow checker. Value-capturing closures
  cross actor boundaries safely without lifetime annotations.
- **Uncolored concurrency with explicit send modes (D0148, D0152).** Every plain send is a
  synchronous call with a 5 s default timeout (`within` to override), while `send`, `try`, and
  `async` are explicit. Avoiding `async`/`await` coloring and ensuring a handler's return type
  never silently turns a call into a cast are both major wins.
- **Compile-time typed regex captures + binary patterns (D0030, D0067).** Named captures in
  `/(?<user>...)/` produce statically typed `Match` fields (`String` vs `String?` depending on
  whether the capture is optional or in an alternation), and `<<...>>` bit patterns make binary
  protocol code concise and readable.
- **Opaque types + split `ToJson`/`FromJson` (D0023, D0153).** Refusing `derive(FromJson)` on
  `opaque type` enforces "parse, don't validate" across serialization boundaries rather than letting
  derived decoders bypass constructor checks.
- **Deterministic simulation testing (D0048, D0083, D0172, D0183, D0186).** Making `simulate`,
  `--explore`, schedule shrinking, replayable seeds, and time-travel debugging first-class turns
  concurrency testing into a repeatable workflow.
- **Diagnostics, typed holes, queries, and canonical formatting (D0069, D0146, D0181).**
  Machine-applicable fixes, `todo` holes with in-scope candidate suggestions, `mori query`, and a
  zero-config formatter serve both human readers and agents well.

---

## 2. Architectural tensions in the core model

### 2.1 "Let it crash" vs. native crash leaks (D0107)

The design presents crashing and supervising actors as a routine failure strategy, yet in
`mori build` a crashed handler abandons its stack frames without running Perceus RC drops
([decisions.md](decisions.md#d0107--native-processes-run-on-stacks-of-their-own),
[bench/README.md](../bench/README.md#the-soak-before-a-release): ~450 B/crash in the 72-hour soak,
~40 MB/day at one crash per second). Until crashes either unwind frames or allocate per-life in a
reclaimable arena, "let it crash" is safe in the interpreter and for rare bugs natively, but not
for services that expect steady fault recovery.

### 2.2 `Stream[T]` breaks Principle 3 ("Values are immutable; state lives in actors")

In `stdlib/prelude.mori`, `Stream[T]` is `pub opaque type Stream[T] = () -> T?`, and
`Stream.enumerate` relies on a hidden mutable built-in `Counter` because blocks cannot capture
mutable state across calls (D0043).

- `Stream` is therefore a **shared mutable value**: after `let b = a`, calling `a.next()` advances
  `b`.
- User code cannot implement stateful lazy iterators like `Stream.enumerate` without spawning an
  actor per iterator.
- **Design direction:** an `Iterator` protocol with `fn next(var self) -> T?` fits Mori's mutable
  value semantics natively — no hidden mutable `Counter`, no shared mutable aliasing, and `let snap
  = iter` even gives rewindable iteration for free.

### 2.3 Capability signatures do not bound indirect authority

As [design.md](design.md#capabilities) and D0185 acknowledge, closures (`() -> ()`) and actor
references (`Ref[P]`) can carry capabilities invisibly in their captures or state, and
`extern "C"` / `unsafe` grants ambient authority gated at the package manifest (`uses = ["ffi",
"unsafe"]`) rather than via capability values. This is a reasonable object-capability trade-off, as
long as docs and tooling keep framing signatures as *direct* authority and package-boundary
contracts rather than a complete effect system.

---

## 3. Type system and protocol ceiling

These limitations stay out of the way in single-file corpus programs, but will surface quickly in
reusable libraries:

### 3.1 No generic `impl` blocks

`impl_item` in [grammar.md](grammar.md#4-items) has no type parameters or bounds, and
`lib/types/protocols.ml` hardcodes `params = []` and `requires = []` for written `impl`s. Only
built-in impls (`lib/types/builtins.ml`) and `derive(...)` can produce conditional impls. A library
defining `type Tree[T]` or `type Vec2[T]` cannot write `impl[T: Show] Show for Tree[T]` or
`impl[T: Add] Add for Vec2[T]`.

### 3.2 No custom `Eq` or `Ord` — plus a soundness loophole

- `Eq` and `Ord` are empty marker protocols (`stdlib/prelude.mori`) whose runtime behavior is
  hardcoded structural comparison (D0071). Domain types cannot define semantic equality or custom
  ordering (e.g., `Rational { num, den }` where `1/2 == 2/4`, case-insensitive keys, ignoring a
  cached field, or custom sort orders).
- **Soundness loophole:** `compiler_written` in `lib/types/protocols.ml` rejects hand-written
  `impl` for `Json`, `JsonKey`, and `IntoResponse`, but **not** for `Eq` or `Ord`. Writing
  `impl Eq for TypeWithFn {}` type-checks without checking field types, and comparing two values
  (or using one as a `Map` key) hits an internal runtime crash in `lib/interp/compare.ml`
  (`Compare.compare: values of different kinds, or functions`).

### 3.3 No generic actors

`actor_item` has no type parameters ([grammar.md](grammar.md#4-items)). In a language where every
stateful object is an actor, reusable concurrency building blocks (`actor Pool[Job, Out]`,
`actor Cache[K, V]`, `actor Topic[Msg]`, `actor Batcher[T]`) cannot be expressed generically.

### 3.4 No associated types or superprotocols

- Operator protocols force the return type to be `Self` (`fn minus(self, other: Self) -> Self`).
  That could not express Mori's own `Instant - Instant -> Duration` or `Duration / Duration -> Int`,
  which had to be hardcoded in `lib/types/ops.ml` (D0042). Any geometry, physics, or linear-algebra
  library (`Point - Point -> Vec`, `Mat * Vec -> Vec`) hits the same limit.
- There are no superprotocol bounds (`protocol Ord: Eq`), and `Json` had to be hardcoded as a
  compiler alias for `ToJson + FromJson`.

### 3.5 Non-covariant `Ref` conversion

`Ref[Member]` converts to `Ref[Listener]` or `Ref[Actor]` only at direct `expect` sites
(`lib/types/errors.ml`), not inside `List[Ref[...]]`, `Option[Ref[...]]`, or tuples, and only when
the expected type is pushed down from outside. `Supervisor.start(strategy: OneForOne, children:
[store, limiter])` compiles, while factoring out `let children = [store, limiter]` fails without an
explicit `List[Ref[Actor]]` annotation.

---

## 4. Actor and concurrency rough edges

### 4.1 Actors cannot obtain their own `Ref`

There is no `self` reference inside an actor (`lib/resolve/walk.ml`). An actor cannot subscribe
itself to a pub/sub room (`room.join(self)`), register itself in a registry, schedule self-messages,
or pass a reply-to `Ref` to another actor without resorting to two-phase `init(me)` initialization.

### 4.2 `Task[T]` cannot handle failures without crashing, and has no `await_any` / cancel

- `async try a.foo()` and `try task.await()` are both rejected (`lib/types/calls.ml`), and
  `Task.await` / `Task.await_all` crash on `Timeout` or `Ended`.
- Fan-out concurrency with `async` therefore has no direct way to handle partial failures or
  timeouts as `Result[T, CallError]`.
- Adding `Task.try_await(self) -> Result[T, CallError]` (and eventually `await_any` / `select` and
  cancellation) would make `async` usable in fault-tolerant code.

### 4.3 Supervision semantics (D0084)

- **Retained mailboxes across restarts:** `stdlib/supervisor.mori` keeps waiting messages when a
  child restarts. While that preserves call continuity, stale messages meant for the previous life
  — or a backlog of poison messages — are immediately delivered to the freshly initialized actor
  and can burn through its restart budget immediately.
- **Live `Ref`s instead of child specs:** passing already-spawned `Ref`s to `Supervisor.start`
  leaves restart intensity hardcoded (`3` restarts in `5s`) and means children attached via
  `Supervisor.add` are not restored if the supervisor itself restarts.
- **External sends to `on down`:** `lib/types/messages.ml` filters out `upgrade` from external
  sends, but does not filter out `down`, so external callers can invoke `actor.down(...)` as a
  normal message on any actor that monitors others.

### 4.4 Unbounded mailboxes

Mailboxes have no capacity bound ([bench/README.md](../bench/README.md#messaging)). Under `send`
(casts), a fast producer can OOM a slow consumer with no built-in backpressure mechanism.

---

## 5. Syntax, pattern matching, and ergonomics

- **Pattern matching gaps:**
  - **Record patterns** (deferred in [grammar.md](grammar.md#9-not-yet-specified)) and concise
    unwrapping for `opaque type` newtypes (reducing boilerplate like repeated `let Money(a) = self`
    in `examples/bank-transfer.mori`).
  - **Or-patterns (`Red | Yellow ->`) and `match` guards (`n if n > 0 ->`).** Without them,
    medium-sized matches duplicate arms or fall back to nested `if`s.
  - **List patterns** (`[]`, `[x]`, `[head, ..tail]`).
- **Trailing blocks in control-flow heads (D0003):** because `{` begins the body of `if` / `for` /
  `match`, trailing-block calls inside heads require awkward parentheses (e.g., `for fly in
  (self.flies.map { it.step() }) {` and `if safe == 0 && (wasps.any { ... }) {` in
  `examples/firefly-jar.mori`).
- **No `while` or `loop` (D0020):** `for` + tail recursion keeps the core small, but unbounded
  loops (event loops, REPLs, binary search, retry-until-converged) require extracting a recursive
  helper or faking a range. A single `loop { ... }` form is minimal and keeps one canonical form.
- **Label punning refactor hazard (D0046, D0080):** `load(dir, file)` standing for `load(dir,
  file: file)` reads well, and D0080 prevents overload ambiguity, but renaming a local variable
  `file` to `path` breaks the call site until `file: path` is written out.
- **Syntactic-only divergence check in `let ... else`:** `lib/types/stmts.ml` checks only whether
  the last statement in `else` is an unguarded jump (`return`, `finish`, `break`, `continue`,
  `panic`), rather than whether all control-flow paths diverge (e.g., an `if/else` or `match` whose
  branches all return).
- **Hardcoded `for` iterables:** `for` accepts only `List`, `Range`, and `Stream`
  (`lib/types/stmts.ml`), with no `Iterable` protocol and no direct `for (k, v) in map`.
- **Closed `forall` generators:** `forall` in `lib/types/stmts.ml` only generates `Int`, `Float`,
  `String`, `Bool`, and `List`/`Option`/tuples of them. A derivable `Arbitrary` protocol would let
  property tests cover user ADTs and records.

---

## 6. Metaprogramming, visibility, and FFI

- **User-defined `derive` is too narrow to dogfood (D0034):** `lib/resolve/derive_expand.ml` only
  works on records, only exposes `field.name` and `field.get(v)`, and cannot inspect variants,
  inspect field types, or construct values. Built-in derives (`Eq`, `Ord`, `Show`, `ToJson`,
  `FromJson`) therefore cannot yet be written in Mori itself.
- **Coarse record visibility:** records have no per-field visibility. A `pub type` exposes all
  fields for reading and construction, while `opaque type` hides the entire representation. A
  public record with module-private construction/mutation currently requires boilerplate getters.
- **Raw `.ptr()` lifetime hazard in FFI:** C interop (structs by value, `var Bytes` out-buffers,
  callbacks, `blocking fn`, `MainThread`, `mori bindgen`) is well designed, but `bytes.ptr()`
  carries a subtle RC lifetime hazard: factoring `let p = text.to_utf8().ptr()` out of a C call
  lets Perceus RC drop the temporary `Bytes` before C reads `p` (and `examples/firefly-jar.mori`
  also relies on `to_utf8()` silently NUL-terminating). A scoped `bytes.with_ptr { p -> ... }` API
  and an explicit C-string helper that rejects interior NULs would be much safer.

---

## 7. Suggested roadmap split (`0.1.1` vs `0.2.0`)

### `0.1.1` — Fixes and small, high-leverage wins

- Close the `impl Eq` / `impl Ord` soundness loophole in `lib/types/protocols.ml` (reject
  hand-written impls until custom `Eq`/`Ord` methods exist).
- Disallow external sends to `on down` in `lib/types/messages.ml` (matching `on upgrade`).
- Add `Task.try_await(self) -> Result[T, CallError]` (and consider `Task.try_await_all`).
- Generalize `let ... else` divergence checking to cover `if/else` and `match` where every branch
  jumps.
- Add scoped `Bytes.with_ptr` / C-string helper for safer FFI pointer lifetimes.

### `0.2.0` — Language and runtime generality

- **Type system & protocols:** generic `impl` blocks, custom `Eq` and `Ord` methods, associated
  types (eliminating the D0042 time-arithmetic special case), superprotocols, and generic actors.
- **Actors & supervision:** actor self-`Ref`, `Task.await_any` / cancellation, configurable
  supervision specs (restart intensity, mailbox-clear policy, persistent dynamic children), and a
  story for bounded mailboxes / backpressure.
- **Native crash reclamation:** frame unwinding or per-life arenas so native "let it crash" does not
  leak memory across restarts.
- **Iteration & syntax:** replace `Stream`'s hidden mutable `Counter` with a `var self` `Iterator`
  protocol (and `Iterable` for `for`), plus record patterns, or-patterns + match guards, and
  `loop { ... }`.
