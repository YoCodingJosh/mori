# Mori — Language Design Draft

Use the [grammar](grammar.md) for syntax and the [decision records](decisions.md) for the rules behind it. The URL shortener is a complete program. Shorter examples may leave out surrounding declarations. This draft also describes planned features. The [milestone plan](../PLAN.md) tracks implementation, and [library coverage](coverage.md#library-surface) lists the operations the examples use.

## The pitch

Mori is a statically typed, compiled language. Its data is ML-style values, and every stateful object is an isolated, supervised process. The goal is to write it like Ruby, type it like OCaml, run it like C, and have it fail the way Erlang does.

The central bet is that Smalltalk's objects and Erlang's processes are the same idea. Both are isolated things with private state that interact only through messages. Mori makes that literal, so Smalltalk, Objective-C and Elixir share one model instead of competing.

Mori stands on three rules:

- **Values are functional.** Data is immutable, types are algebraic, `match` is exhaustive, and inference handles everything inside a function.
- **Objects are actors.** Anything with state is a lightweight process with a typed protocol, and supervisors handle its crashes.
- **Authority is explicit.** Code that was not handed a capability cannot touch the disk, network, clock or randomness.

Mori (森) means "forest". It suits a language built from trees of supervised processes, and it makes a short CLI name: `mori`.

## Design principles

These eight principles settle every trade-off in this doc. When two of them conflict, the one higher on the list wins.

1. **Local reasoning beats brevity.** A function's signature and body show where it gets authority. IO needs a capability, expected failures are values, and conversions are explicit.
2. **One canonical form.** The language is expressive without offering several ways to write the same thing. There is one way to loop, match and call, and a formatter with no settings handles the rest.
3. **Values are immutable; state lives in actors.** Mutable data is never shared, which rules out aliasing bugs entirely.
4. **Failure is designed.** Expected failures are `Result` values. Unexpected ones crash the process, and a supervisor restarts it.
5. **Authority is passed, never ambient.** Libraries receive capabilities as arguments. Only scripts get them implicitly.
6. **The compiler is a collaborator.** Errors carry fixes and holes report their types. Every semantic query works from the shell, not only inside an IDE.
7. **Small core, large library.** The whole language reference fits in one agent context window, with a target of under 40k tokens.
8. **Pay-as-you-go performance.** Native binaries compile through C and use reference counting. The design reserves `unsafe` for operations such as calling C.

The ranking matters in practice. Passing capabilities (5) is more verbose than ambient IO, but local reasoning (1) outranks brevity, so capabilities stay.

## What Mori takes from each language

Each influence contributes the part that made it loved. The part that made it hard to reason about stays behind.

| Language | Mori takes | Mori leaves |
| --- | --- | --- |
| OCaml | Type inference, algebraic data types, exhaustive `match`, opaque types, shared front end for two execution models | Functors, `;;`, a split standard library |
| Elixir / Erlang | Lightweight processes, supervisors, let it crash, the pipe operator, binary pattern matching, doctests, live shells | Untyped messages, dynamic types, macro-heavy DSLs |
| Smalltalk | Objects as message receivers (made literal as actors), live inspection of a running system | Image-based development, class inheritance |
| Objective-C | Argument labels as part of a function's name, protocols, categories (as scoped extensions), C interop | Messages to `nil` that silently succeed, bracket syntax |
| Perl | Regex literals, text processing, the topic variable (as `it`), postfix guards, one-file scripts | Sigils, context-dependent values, many syntaxes for one idea |
| Rust | `Result`, `Option` and `?`, traits (as protocols), Cargo-grade tooling, errors with fixes, editions, UB confined to `unsafe` | The borrow checker, async function coloring, `macro_rules!` |
| Ruby | Trailing blocks, calls that read like DSLs, insertion-ordered hashes, a culture of developer happiness | Global monkeypatching, `method_missing` |
| PHP | Shared-nothing request isolation, the edit-and-refresh loop, easy deploys, web batteries included | Type juggling, inconsistent naming |
| C | A small core, predictable costs, C as the portable compile target, first-class FFI | Undefined behavior, manual memory by default, header files |

Mori also borrows from languages outside the brief. Gleam shows a typed BEAM language kept small, and Koka supplies Perceus reference counting. Swift contributes mutable value semantics, Pony pairs actors with capabilities, Zig has `comptime` and in-file tests, and Elm sets the bar for error messages and enforced semver.

## A taste: a URL shortener

This complete service uses most of the language in about 70 lines: types, an actor, regex routing, `Result` handling and capabilities.

```mori
module UrlShortener

import std/http
import std/http.{Request, Response, Server, Get, Post}
import std/json
import std/random.{Random, UrlSafe}

/// Generated codes have eight URL-safe characters. The route accepts six to ten.
opaque type Code = String derive(Eq, ToJson)

fn Code.generate(rng: Random) -> Code {
  Code(rng.string(length: 8, from: UrlSafe))
}

type NewLink = { url: String } derive(Json)

type ApiError =
  | BadJson(json.Error)
  | BadUrl(UrlError)
  derive(IntoResponse)

/// Holds every link. One process; nothing else can touch its state.
actor Store {
  state links: Map[Code, Url] = %{}
  state hits: Map[Code, Int] = %{}

  // Replies with the code it stored. A call waits for that, so its caller knows the link is saved.
  on put(code: Code, url: Url) -> Code {
    links[code] = url
    code
  }

  // Replies with the link, if there is one, and counts the visit.
  on resolve(code: Code) -> Url? {
    hits[code] = hits.get(code, default: 0) + 1
    links.get(code)
  }
}

fn create(req: Request, store: Ref[Store], rng: Random) -> Result[Response, ApiError] {
  let body = json.decode[NewLink](req.body_text()).map_err(BadJson)?
  let url = Url.parse(body.url).map_err(BadUrl)?
  let code = Code.generate(rng)
  let stored = store.put(code, url)
  Ok(Response.created(json: %{ "code" => stored }))
}

fn route(req: Request, store: Ref[Store], rng: Random) -> Response {
  match (req.method, req.path) {
    (Get, /^\/(?<raw>[\w-]{6,10})$/) ->
      match store.resolve(Code(raw)) {
        Some(url) -> Response.redirect(url)
        None      -> Response.not_found()
      }
    (Post, "/links") -> create(req, store, rng) |> Response.from_result
    _                -> Response.not_found()
  }
}

type AppError =
  | Http(http.Error)
  derive(Show)

pub fn main(env: Env) -> Result[(), AppError] {
  let store = spawn Store()
  // Each request runs this block in its own process.
  let handler = { req -> route(req, store, rng: env.random) }
  Server.listen(env.net, port: 8080, handler).map_err(Http)
}
```

What to notice:

- `route` has no file or standard IO handle. It can ask `Store` to do work, so understanding its indirect effects also requires reading the handlers.
- The regex in the match arm is checked at build time, and it binds `raw` from its named capture.
- `store.resolve(...)` reads like a method call but sends a message to another process. There is no `async` or `await`; only this request's process waits.
- `links[code] = url` looks like mutation but rebinds the actor's map. Any previously saved value of the map keeps its old entries.
- A crash inside `route` ends one request's process and nothing else. That is PHP's shared-nothing model with Erlang's recovery.
- `Code` is opaque, so code outside this module cannot build one from an arbitrary string. It derives `ToJson`, so it can be written as JSON, and nothing derives the other direction for an opaque type: a type that programs also read writes a `from_json` that checks the value (D0153).

## Values and types

Everything that is not an actor is an immutable value with a static type. Types are inferred inside a function body. Public functions must declare full signatures, so type errors stay local to where they happen.

### Data

```mori
type Shape =
  | Circle(radius: Float)
  | Rect(w: Float, h: Float)

type User = { name: String, email: Email, joined: Date } derive(Eq, Show, Json)

fn area(s: Shape) -> Float {
  match s {
    Circle(r)  -> pi * r ** 2
    Rect(w, h) -> w * h
  }
}

let renamed = { ..user, name: "Ada" }
```

- Variants and records are nominal. Types and constructors start with a capital letter, and the parser relies on that.
- `match` must be exhaustive. Add a `Triangle` variant and `area` stops compiling until it handles one.
- A final catch-all arm over a variant type defined in your package draws a warning (D0019). Matching an `Option` or a tuple containing that type does not trigger it.
- `opaque type` hides a type's representation outside its module, which makes "parse, don't validate" the default style. JSON is no way around that: an opaque type may derive `ToJson`, but it is decoded only by a `from_json` its module writes, which checks the value (D0153).
- A protocol can have a derive written in Mori, which reads a record's fields while compiling, as Zig's `inline for` does. `derive(...)` then works for that protocol like the built-in ones.

### No null, no exceptions

`T?` is short for `Option[T]`, and expected failures return `Result[T, E]`. The `?` operator propagates either one, and `?.` chains through optional values.

```mori
fn display_name(id: UserId, users: Ref[UserStore]) -> Result[String, LookupError] {
  let user = users.find(id)?
  let Some(nick) = user.nickname else { return Ok(user.name) }
  return Ok(user.name) if nick.trim().is_empty()
  Ok("#{nick} (#{user.name})")
}

let city = order.customer?.address?.city ?? "unknown"
```

- `let ... else` (from Rust) unpacks a pattern or exits early.
- Postfix `if` is allowed only after `return`, `finish`, `break`, `continue` and `panic`. Perl's best idiom survives as a guard clause, and nowhere else can a condition hide at the end of a line.

### Functions, labels and blocks

By default the first argument is positional and later arguments use their parameter names as labels. Skip `self` when counting. A declaration can name an explicit label or use `_` to omit one (D0007). A bare variable with the same name as its label can stand for both, unless that label distinguishes overloads of the same arity. With both `insert(_:at:)` and `insert(_:after:)` in scope, write `insert(0, at: at)` (D0046, D0080).

```mori
fn transfer(amount: Decimal, from source: Account, to target: Account) -> Result[Receipt, TransferError]

let receipt = transfer(50.00d, from: checking, to: savings)

let names = users.filter { it.age >= 18 }.map { u -> u.name }

let total = orders |> Orders.paid |> Money.sum

extend String {
  pub fn shout(self) -> String { "#{self.upper()}!" }
}
```

- A trailing block follows the call, as in Ruby and Swift. A one-parameter block may call its parameter `it`, but not inside another block that also uses `it`.
- A function whose first parameter is `self` is called with a dot. Dots are for these methods; the pipe operator is for everything else.
- `x |> f` calls `f(x)`. When the right side is a call, as in Elixir, `x` becomes its first argument: `hits |> slowest(count: 3)` is `slowest(hits, count: 3)`. Piping into a named one-argument function is the usual style.
- `extend` adds methods to an existing type, like Objective-C categories. Extensions are visible only where they are imported, so there is no global monkeypatching.
- `const width = 60` defines a constant that every function in the file can read. Its value is computed while compiling, so it costs nothing at startup and cannot do IO. A value that takes too long to compute is an error (D0155). A `pub const` declares its type, as a public function does.

### Protocols and generics

Protocols do the job of Rust traits, Objective-C protocols and Elixir protocols. There is no inheritance; types share behavior through protocols and composition.

```mori
protocol Show {
  fn show(self) -> String
}

impl Show for Shape {
  fn show(self) -> String {
    match self {
      Circle(r)  -> "circle r=#{r}"
      Rect(w, h) -> "rect #{w}x#{h}"
    }
  }
}

fn largest[T: Ord](xs: List[T]) -> T? { xs.max() }
```

- Arithmetic operators come from protocols: a type that implements `Add` gets `+`, and one that implements `Multiply[Int]` gets `* 3`, as `Money` does in the corpus. `==` and `<` come from `Eq` and `Ord`. On two `Float`s they are IEEE 754's, and sorting puts every NaN last (D0173).
- A protocol's function may leave out `self` when it makes a value instead of taking one. It is called on the type, `Email.from_json(value)`, or on a type parameter with the bound, `T.from_json(value)` (D0153).
- Generics use square brackets, so there is no `<>` ambiguity and no turbofish.
- A protocol can be implemented only in the package that owns the protocol or the type.
- Version 1 has no functors and no higher-kinded types.

### Mutable value semantics

`let` bindings never change, and `var` bindings can be reassigned. Writing `counts[word] = n` on a `var` binds a new value to the same name. A saved copy keeps its original value. The native runtime may reuse storage when it has a single owner.

```mori
var counts: Map[String, Int] = %{}
for word in text.lower().scan(/[a-z]+/) {
  counts[word] = counts.get(word, default: 0) + 1
}
```

A method declared with `var self`, like Swift's `mutating`, changes the `var` it is called on: `books.append(book)` works on a `var` and is a compile error on a `let`. When a type has both forms, the changing method is the verb (`append`) and the copying one the participle (`appended`).

An assignment first evaluates the indexes in its target from left to right, once each. Then it evaluates the right-hand side. Only then does it read the current target and write the result. A `var self` call follows the same rule for its arguments (D0075). A block captures the value of an outer `var` when the block is created and cannot reassign that binding (D0043).

### Text, regex and binaries

- **Strings** are immutable UTF-8 with `#{}` interpolation (from Ruby and Elixir), which never collides with JSON braces. Triple-quoted strings strip indentation, and `r"..."` strings are raw.
- **Regex literals** are checked at compile time. A named capture has type `String` if every match binds it, and `String?` otherwise (D0067). A match takes whole scalar values, and `\w`, `\b` and the `i` flag know only ASCII letters, as `String.lower()` does (D0102).
- **Binary patterns** come from Erlang's bit syntax, for parsing protocols and file formats without hand-counted offsets.
- **Sigils** are literals checked at compile time: `~d"2026-12-05"`, `~u"https://example.com"`, `~v"1.4.0"`. A user-defined sigil is a `comptime` function, so a bad literal fails the build rather than the program.

```mori
let email = /(?<user>[\w.+-]+)@(?<host>[\w.-]+)/

if let Some(m) = email.find(line) {
  log.info("#{m.user} at #{m.host}")       // m.usr is a compile error
}

fn parse_frame(packet: Bytes) -> Result[Frame, FrameError] {
  match packet {
    <<0xCA, 0xFE, version: u8, len: u16be, body: bytes(len), rest: bytes>> ->
      Ok(Frame { version, body, rest })
    _ -> Err(BadMagic)
  }
}
```

### Numbers and collections

- `Int` is 64-bit and overflow-checked, so overflow crashes the process instead of wrapping. Sized integers (`Int8` to `UInt64`), `Float`, `BigInt` and `Decimal` (`19.99d`) cover the rest.
- `UInt8.from(n)` makes a sized integer of an `Int` and crashes if it does not fit. Shifts and bits are methods: `x.shl(3)`, `x.shr(3)`, `x.bit_and(mask)`, `bit_or`, `bit_xor` and `bit_not()`. A shift by the type's width or more crashes (D0006, D0129).
- `x ** n` takes a numeric base and an `Int` exponent and gives the base's type. Only a `Float` base allows a negative exponent. Fixed-width integer powers check for overflow. `BigInt` and `Decimal` accept exponents from 0 through 1,000,000. Decimal powers keep the places of repeated multiplication, so `1.20d ** 2` gives `1.4400` (D0045, D0098).
- Duration literals include `250ms`, `5s` and `2h`. Subtracting two instants gives a duration. An instant can move forward or back by a duration. Durations add and subtract, scale by an `Int` and divide by another duration to give an `Int` (D0042).
- `[1, 2, 3]` is a `List`, `%{ "k" => v }` is a `Map`, and `{ name: "x" }` is a record. Maps keep insertion order, as PHP arrays and Ruby hashes do.
- List indexing starts at zero. `xs[i]` crashes for an invalid index and `xs.get(i)` returns `None`. Likewise, `m[k]` requires an existing key on a read, while `m[k] = v` can add a key.
- A key needs `Eq` to go into a map, whether through a map literal, `m[k] = v`, `Map.from_list` or `group_by`, so a function cannot be one (D0154).
- Updating a map key keeps its first position and replaces the key and value. `group_by` also keeps the last representation of each equal key (D0099). Removing it and adding it again puts it last. Two maps with the same entries compare equal regardless of insertion order. Key lookup treats `0.0` and `-0.0` as the same key (D0071).
- Slice counts in `take`, `drop` and `drop_last` clamp to the interval from zero through the input length. Lists count elements, strings count Unicode scalar values and `Bytes` counts bytes. For example, `"森x".take(1)` gives `"森"` while `"森x".to_utf8().take(1)` gives `<<230>>`.
- `a..<b` excludes `b` and `a..=b` includes it (D0032). Ranges advance by one. A descending range is empty. Ranges compare by their sequence of integers, so `1..<4` equals `1..=3` and all empty ranges compare equal. A loop stops on the last element even at the largest `Int`.
- A range stores its endpoints. `for` and `fold` visit its numbers without allocating the list. `map` and `to_list` need space for the result. A result too large to represent crashes with `out of memory`. A plugin that would exceed its byte budget gets `OutOfBudget` before allocation (D0086).

## Objects are actors

Every stateful object in Mori is an actor: a lightweight process with private state, a typed protocol and a mailbox. Processes are cheap (target: under 2 KB each), so one program can run millions of them.

### Declaring an actor

```mori
actor RateLimiter(capacity: Int, every: Duration, clock: Clock) {
  state tokens: Int = capacity
  state last: Instant = clock.now()

  on try_acquire() -> Bool {
    refill()
    return false if tokens == 0
    tokens -= 1
    true
  }

  on reset() {
    tokens = capacity
  }

  fn refill() {                       // private; runs inside the actor
    let earned = (clock.now() - last) / every
    tokens = min(capacity, tokens + earned)
    last = last + every * earned
  }
}

let limiter = spawn RateLimiter(capacity: 100, every: 1s, clock: env.clock)
```

- Header parameters are fixed at spawn time. Only the actor can change its `state` fields, in a handler or a private function such as `refill`.
- An actor handles one message at a time, so its state never needs a lock.
- Capabilities such as `clock` live in actor state. That is the usual way to avoid threading them through every call.

### Sending messages

A plain send waits until its message is handled, whatever the handler returns, so changing a handler's result never changes whether its callers wait. Not waiting is always written, with `send` or `async` (D0148). Function signatures never say `async`, because a call blocks only the calling process and processes are cheap.

| You write | What happens | Erlang equivalent |
| --- | --- | --- |
| `limiter.try_acquire()` | A call. The caller waits for the reply (default 5 s) and crashes if the call fails. A handler without a result replies `()`. | `gen_server:call` |
| `try limiter.try_acquire()` | The same call, with failure as a value: `Result[Bool, CallError]`. | `catch gen_server:call(...)` |
| `limiter.try_acquire() within 50ms` | The same call, waiting 50 ms at most. It goes with `try` and `async` too (D0152). | `gen_server:call(..., 50)` |
| `async limiter.try_acquire()` | Returns a `Task[Bool]` to await later, for fanning out. | spawn, then receive |
| `send limiter.reset()` | A cast. It returns at once, and nothing says whether the message was handled. Any reply is discarded. | `gen_server:cast` |

Messages from one sender to one actor arrive in the order they were sent. Two actors that call each other at once each wait for the other until a call times out, so an actor that only tells another something uses `send`. So does one that must outlive a crash of the other, as a chat room must a listener's.

A call that says nothing waits five seconds, since two actors that wait for each other with no limit would hang without a word, and a crash says so when that limit passes. The time starts when the call is sent. A task from `async` keeps that deadline. A reply or failure that arrives before the deadline counts even if the caller awaits it later. At or after the deadline the outcome is `Timeout` (D0087). A timeout means only that the caller stopped waiting. The handler may still finish, so retrying a call that writes can write twice.

### Typed protocols

A `Ref[RateLimiter]` accepts only RateLimiter's messages, which fixes Erlang's untyped mailboxes. Callers can depend on a protocol of messages instead of a concrete actor, so a test can swap in a fake.

```mori
protocol Limiter {
  on try_acquire() -> Bool
}

actor AlwaysAllow: Limiter {
  on try_acquire() -> Bool { true }
}

fn admit(limiter: Ref[Limiter]) -> Bool { limiter.try_acquire() }

let allowed = admit(spawn AlwaysAllow())
```

### Failure: let it crash, on purpose

Mori has two tiers of failure. `Result` covers what you expect to go wrong. A `panic`, an overflow, a failed call or an out-of-bounds index crashes the current process, and only that process.

Links and monitors (from Erlang) carry a crash to whoever needs to know. Supervisors restart crashed children with fresh state, in place, so every `Ref` to a child reaches its new life.

An actor whose work is done ends itself with `finish`, which replies and frees what it held (D0168). It never lives again: later calls to it fail with `Finished`, its links carry nothing, its monitors get `down`, and its supervisor lets it go.

```mori
actor Session(user: String) {
  state lines: List[String] = []

  on add(line: String) { lines.append(line) }
  on close() -> List[String] { finish lines }
}
```

```mori
import std/supervisor.{Supervisor, OneForOne}

let store = spawn Store()
let limiter = spawn RateLimiter(capacity: 100, every: 1s, clock: env.clock)
let web = spawn Web(port: 8080, net: env.net)
let app = Supervisor.start(strategy: OneForOne, children: [store, limiter, web])
```

`Supervisor.add(child, to: app)` puts another child in a running supervisor's care, for actors that come and go.

The rule is simple: `Result` for errors a caller should handle, crashes for bugs and broken invariants. No exception system sits between the two.

## Capabilities

Opening a connection directly requires a `Net` capability. A function can also delegate work to a callback or an actor.

`main` receives the root capabilities in `env`: `fs`, `net`, `clock`, `random`, `stdio` and `vars` (environment variables). You narrow a capability before passing it down. `env.args` holds the command-line arguments; they are plain data rather than a capability, so code that needs them takes them as a parameter.

```mori
import std/fs.{Dir, Read}

pub fn main(env: Env) -> Result[(), AppError] {
  let inbox  = env.fs.dir("./inbox").read_only()
  let outbox = env.fs.dir("./out")
  let api    = env.net.only(hosts: ["api.example.com"])
  run_pipeline(inbox, dst: outbox, api, clock: env.clock)
}

// The caller chooses the directory paths and allowed host.
fn run_pipeline(src: Dir[Read], dst: Dir, api: Net, clock: Clock) -> Result[(), AppError]
```

A function type describes its inputs and result. A closure may also capture capabilities. For example, a `() -> ()` block can print if its creator gave it `env.stdio`. The caller cannot infer every effect from the type alone.

### What needs no capability

Pure computation, allocation, `spawn`, messages to refs you hold and `panic` need no additional capability. Neither do `Random.seeded` and `ManualClock`, whose values are the same on every run. `dbg(value)` also works anywhere and writes to standard error. `mori build --release` strips it, keeping the value (D0105).

### Script mode

A file with no `module` header is a script. Its top-level statements can use `env`, `print` and `stdin`. A function declared in the same file still needs to receive its capabilities as arguments (D0060).

```mori
#!/usr/bin/env mori
for line in stdin.lines().filter({ it =~ /ERROR|FATAL/ }) {
  print(line)
}
```

### Deterministic tests

A simulation seed controls which ready process runs next and how many steps it gets. Simulated time advances to the next timer when no process is ready. A failing run prints a seed that `mori test --seed` can replay. `mori test` makes the same runs each time, and `mori test --explore 10m` then tries new seeds for that long (D0172). The seed controls scheduling, so a test that needs the same inputs should supply them explicitly (D0083).

This test uses the `RateLimiter` declared above.

```mori
test "limiter never over-admits under contention" {
  simulate(runs: 1_000) { sim ->
    let limiter = spawn RateLimiter(capacity: 10, every: 1s, clock: sim.clock)
    let results = (1..=100).map { async limiter.try_acquire() } |> Task.await_all
    assert results.count { it } <= 10
  }
}
```

### Supply chain

A package declares in its manifest whether it uses FFI or `unsafe`. The compiler holds it to that, and `mori add` asks for approval before installing one that does. `mori.lock` has a hash of each package's files, which every command checks before it reads them, and only `mori add` downloads anything (D0149). A registry is planned.

The known cost is verbosity: passing capabilities through deep call stacks gets tedious, as Pony's users found. Bundling them into a record or keeping them in actor state covers most cases. Implicit context parameters were rejected because they would hide authority.

## Memory and runtime

The interpreter and native binaries share value semantics. Their storage and scheduling differ. An assignment must leave earlier snapshots untouched regardless of the runtime or how many references it can eliminate.

### Collections and their costs

| Operation | `mori run` | `mori build` |
| --- | --- | --- |
| List indexing and replacement | A persistent vector follows a path through 32-way nodes. Replacement copies that path. | A contiguous array gives constant-time indexing. Replacement writes in place for a unique list and copies a shared list. |
| List append | Usually copies a tail of at most 32 elements. A full tail moves into the tree. | Amortized constant time for a unique list, with occasional growth. A shared list needs a copy. |
| Map lookup and assignment | A balanced tree indexes entries in insertion order. Lookup and update take logarithmic time. | A hash table indexes entries in insertion order. Lookup and unique updates take expected constant time, amortized over growth. Updating a shared map copies it. |
| Map removal | Leaves a gap in the order and periodically compacts it. | Leaves a gap and periodically compacts entries in order. Removal takes expected amortized constant time on a unique map. A hit on a shared map copies it. A reinserted key goes last. |

These costs assume constant-time key comparison and hashing. A string or composite key can require visiting its contents. Repeatedly keeping snapshots across updates can force a full copy on every native update. The [benchmarks](../bench/README.md) measure complete programs.

### Why reference counting is enough for native values

- Strict, immutable values normally refer only to existing values. Native compilation lifts local recursive functions and passes their captures separately, avoiding a closure that owns itself (D0094).
- The native backend inserts reference counts, borrows read-only arguments and reuses uniquely owned storage when it can (D0094–D0097). Reading the same field twice still produces two independently usable values.
- Actor references identify mailboxes. Links and supervisors manage process lifetimes.

### Scheduling and messages

The interpreter runs actors on a single thread and uses OCaml's garbage collector. Calls and loop steps count toward the current process's time slice, and a slice's end wakes the processes whose time has come, so a busy actor cannot starve the rest. Simulation uses a seeded scheduler and a simulated clock (D0081, D0083).

Native actors run on a scheduler thread for each core, each process on a stack of its own that the runtime switches to, and an idle thread takes ready processes that a busy one's queue can spare (D0107, D0111, D0116). An actor waiting for its next message has no stack: the next actor goes on on the one it used (D0138). A cast, and an actor's wait for its next message, take only the locks of a mailbox and a queue (D0117). Each actor owns its heap: a message moves when the sender owns it uniquely and is copied otherwise (D0108), but a String or Bytes of 64 bytes or more that the sender keeps is shared, with an atomic count (D0112). Calls that may block for long, such as name lookups and C functions declared `blocking fn`, run on a separate pool of threads while their process parks (D0113, D0114). An actor that declares the `MainThread` protocol stays on the program's main thread, with its C calls, for libraries that must be called from one thread (D0115).

### Compilation

Both commands use the same front end and Core IR. A supported program should produce the same values and failures under either command. Resource limits and the depth of crash reports can differ (D0073, D0094).

```text
Source → parse → resolve → type-check → Core
                                          ├─ mori run, mori test → interpreter
                                          └─ mori build → Nir → reference counting → C → native binary
```

The [Phase 3 plan](../PLAN.md#scope-josh-settled-at-the-m13-gate) keeps the tree-walking interpreter for development, simulations and `Mori.eval`. Native code generation currently covers a subset of single-process programs. [E0108](errors/E0108.md) identifies unsupported operations. The native runtime uses C11 with GNU extensions (D0093).

Programs call C through `extern "C"` and `unsafe` (D0054, D0104), and `mori bindgen` writes the declarations from a header (D0106). `pub extern "C"` shares a block's functions with the modules that import it (D0109). A C function can bind a symbol other than its Mori name, as `fn init_window(...) = "InitWindow"` does, and `CFloat` is C's `float` (D0119). A record declared in an `extern` block, as `type Color = { r: UInt8, g: UInt8, b: UInt8, a: UInt8 }` is, is also a C struct, which C takes and gives by value; `s.ptr()` gives C a pointer to a copy of one, and `p.read()`, inside `unsafe`, copies what a pointer points to into Mori (D0118). C writes a C function's `var` parameter, as `fn fill(var buf: Bytes, n: CSize)` declares, and the argument's place takes what it wrote, so `var buf = Bytes.zeroed(4096)` is a buffer C fills (D0120). A C function's parameter may be a Mori function of C values, as `fn visit(count: CInt, each: (CInt) -> CInt)` declares, which C calls back only during the call and on its thread; a callback cannot wait, and a crash in one waits for C to return (D0121). A C function that may block, waiting on the network or a disk, is declared `blocking fn`, so that only its process waits for it (D0114), and an actor that declares `MainThread` makes its C calls on the main thread, as OpenGL and macOS windowing need (D0115). `mori run` and `mori test` call C through a library they compile for the program, so a program that calls C runs in both tiers, but comptime code and `Mori.eval` cannot call C (D0122). The [web playground](../PLAN.md#web-playground) will run the interpreter in the browser independently of the planned WASM compilation target.

## Built for agents and humans

Most of what helps an agent also helps a tired human: local reasoning, fast feedback and errors that explain their own fixes. The table includes design goals. See [Tooling](#tooling) for the commands available today.

| Feature | How it works | Why it matters |
| --- | --- | --- |
| Spec that fits in context | The full reference stays under 40k tokens, and `mori spec --compact` prints it as one file. Indentation never matters. | An agent can hold the whole language in context and stop guessing at syntax. |
| Structured diagnostics | `mori check --json` emits stable error codes, spans and machine-applicable fixes. `mori explain E0050` gives the long form. | Agents apply fixes as edits instead of parsing prose. Humans get Rust- and Elm-grade messages. |
| Typed holes | `todo` stands for a missing expression. The compiler reports its expected type and the in-scope values that fit. Reaching it at runtime crashes the process. | Code can be written top-down and run while still incomplete. |
| Queries from the shell | `mori query type src/a.mori:42:10`, `mori query callers Store.resolve`, `mori query impls Show` | Everything a language server knows, available to an agent with only a terminal. |
| Signatures as contracts | Public functions declare their types and capabilities in full. | A reviewer, human or agent, can judge a change's blast radius from its signature. |
| Sandboxed evaluation | `Mori.eval[T](code, caps: [...], budget: limits)` runs generated code in-process with only the granted capabilities, under a reduction and memory budget. | Agent-written plugins and scripts cannot touch anything you did not hand them. |
| Docs that execute | Examples in `///` comments run as tests. | Documentation an agent reads cannot drift from the code. |
| Enforced semver | The registry diffs public APIs and rejects a breaking change without a major version bump. | Dependency upgrades become safe to automate. |
| One canonical style | One formatter with no settings, and naming conventions built into the grammar. | Generated and handwritten code look the same, and diffs stay small. |
| Replayable concurrency | Simulation tests print a seed that reproduces any failure. | Flaky tests become fixable instead of retried. |

### Errors, for both readers

Save this example as `parse.mori`. The regex binds `user`, but the last line of the block asks for `usr`.

```mori
let email = /(?<user>[a-z]+)@(?<host>[a-z]+)/
if let Some(m) = email.find("ada@forest") {
  print(m.usr)
}
```

Running `mori check parse.mori` produces the following diagnostic.

```text
error[E0050]: `Match` has no field `usr`
 --> parse.mori:3:11
  |
3 |   print(m.usr)
  |           ^^^ did you mean `user`?
  = note: its fields are `user`, `host`
  = help: use `user`
```

`mori check --json parse.mori` returns an array. Its first diagnostic has a fix that replaces bytes 100 through 102 with `user`. The [JSON schema and complete example](diagnostics.md) explain offsets, scalar columns and multi-edit fixes.

### Holes

In `billing.mori`, the `+` constrains the missing expression to an `Int`.

```mori
fn invoice_total(_ items: List[Int], tax: Int) -> Int {
  let subtotal = items.sum()
  subtotal + todo
}
```

```text
hole[H0001]: `todo` needs a value of type `Int`
 --> billing.mori:3:14
  |
3 |   subtotal + todo
  |              ^^^^ expected Int
  = in scope: subtotal: Int, tax: Int, items: List[Int]
  = candidates: items.length(), items.sum()
```

## Tooling

The bootstrap CLI provides these commands. Run `mori --help` for the full list and `mori COMMAND --help` for flags.

| Command | What it does |
| --- | --- |
| `mori run file.mori` | Runs a script or a program with `main` |
| `mori test` | Runs unit, doc, property and simulation tests |
| `mori parse`, `mori check` | Parse or type-check files with optional JSON diagnostics |
| `mori explain CODE` | Prints a diagnostic's explanation and suggested fixes |
| `mori fmt` | Formats canonically, with `--check` for CI |
| `mori lsp` | Run the language server, which an editor starts (D0144) |
| `mori query def`, `mori query type` | Find a definition or type at `FILE:LINE:COL` |
| `mori query callers NAME`, `mori query impls PROTOCOL` | Find every use of a function, and what implements a protocol, under this directory or the paths given (D0146) |
| `mori build` | Compiles a program through C. Use `--emit-c` to see the generated source, `--release` for a binary to ship, `--cpu=native` to build for this machine's processor (D0140), and `--explain-loops` to see which loops over Floats run several steps at once, and why others do not (D0141). |
| `mori new NAME` | Makes a project: a `mori.toml`, and code in `src/`, where its imports start. In a project, `check`, `fmt`, `test`, `run` and `build` need no file (D0147) |
| `mori add [SOURCE] [VERSION]` | Adds a package from a folder or a git repository. Alone, installs what `mori.toml` and `mori.lock` say (D0149) |
| `mori doc` | Writes the reference of what a project offers, from its `///` comments, as pages to open or with `--json` as data. `--std` documents the standard library (D0158) |
| `mori bindgen HEADER` | Writes an `extern "C"` block for the functions a C header declares |
| `mori dump core`, `mori dump native` | Show the compiler's intermediate representations |

Planned tooling includes live development (`dev`, `repl`, `attach`), automatic edits (`fix`), a compact language reference (`spec --compact`) and WASM output.

### Testing

Tests live next to the code in `test` blocks, as in Zig. Property tests generate inputs from types and try to shrink a failure to a smaller case.

```mori
test "reverse twice is identity" {
  forall xs: List[Int] {
    assert xs.reversed().reversed() == xs
  }
}
```

### Evolution

- Editions (from Rust) allow breaking syntax changes per package without splitting the ecosystem.
- A tree-sitter grammar arrives in Phase 4 for editors, and conformance tests on the corpus keep it in step with the compiler's hand-written parser.
- `on upgrade(from old: StoreV1) -> State` migrates actor state during hot reload in dev. `State` is a record of the actor's `state` fields, and `StoreV1` is a record type you declare with the old ones; when a reload changes an actor's fields, `mori dev` prints that type for you to paste. If the running state does not match it, the actor restarts fresh. Hot upgrades in production are a stretch goal.

## Explicitly rejected

Most of these cuts trade a little expressiveness for local reasoning. Each one has a replacement, so nothing here leaves a gap.

| Rejected | Found in | Mori instead |
| --- | --- | --- |
| Null, and messages to `nil` that silently succeed | C, Objective-C, Ruby, PHP | `T?` with `?.` and `??` |
| Exceptions as control flow | Ruby, PHP, OCaml | `Result` with `?`; crashes for bugs |
| Class inheritance | Smalltalk, Objective-C, Ruby, PHP | Protocols and composition |
| Global monkeypatching, `method_missing` | Ruby, Objective-C | Scoped `extend` blocks |
| Many syntaxes for one idea, sigils, context | Perl | One canonical form; Perl's text power kept |
| Implicit type conversion | PHP, Perl | No implicit conversions anywhere |
| Async function coloring | Rust, JavaScript, C#, Python | Blocking calls inside cheap processes |
| The borrow checker | Rust | Immutable values, reference counting and actors; `unsafe` for the rest |
| Untyped mailboxes | Erlang, Elixir | Typed message protocols |
| Image-based development | Smalltalk | Source files are the truth; `mori attach` provides liveness |
| Undefined behavior | C | Possible only inside `unsafe` |
| Implicit integer wraparound | C, Rust release builds | Checked arithmetic by default. Integers offer explicit `wrapping_add`, `wrapping_sub` and `wrapping_mul`. |
| Significant whitespace | Python, Haskell | Braces, which survive edits, pastes and diffs |
| Syntactic macros (version 1) | Elixir, Rust, Lisp | `comptime`, `derive` and sigils |
| Functors and higher-kinded types (version 1) | OCaml, Haskell | Protocols and generics |

## Build plan

Mori gets built in five phases, and each starts only when the previous gate passes. Phase 0 comes before any compiler, because no implementation can rescue a language that cannot express 26 real programs on paper.

1. **Phase 0 · Paper language** (start here). Write 26 real programs by hand: a CLI, a web service, a log parser, a binary protocol. Draft the grammar and reference as you go; cut any feature no program needs.
   - Gate: every feature appears in a real program, and nothing felt missing.
2. **Phase 1 · Front end and interpreter.** Hand-written parser, type inference, protocols, exhaustiveness checks. Formatter, structured diagnostics and a tree-walking interpreter.
   - Gate: all 26 programs type-check, format and run.
3. **Phase 2 · Actors and capabilities.** Scheduler, typed protocols, links, monitors and supervisors. Capability checking, script mode and seeded simulation tests.
   - Gate: the URL shortener runs, and a planted race reproduces from its seed.
4. **Phase 3 · Native backend.** Mori IR with Perceus reference counting, then C code generation and the M:N scheduler. C FFI, bindgen, unsafe blocks and release builds.
   - Gate: CPU benchmarks run within 3× of equivalent C, the corpus except plugin-sandbox agrees across tiers, and CI passes.
5. **Phase 4 · Ecosystem.** Package registry with enforced semver; standard library for http, json, regex and time. Tree-sitter grammar, language server, `mori query`, WASM target, docs site.
   - Gate: someone outside the project ships a package; tag version 1.0.

Questions that come up during Phase 0 are settled there and recorded in the decisions log. They are cheap to change on paper and expensive once Phase 1 exists.

## Decisions

Every open question from the first draft now has an answer. `PLAN.md` carries these as locked decisions.

| Question | Decision |
| --- | --- |
| Braces or `do ... end` | Braces |
| Elixir-style multi-clause functions | `match` only, until a real need for clause heads appears |
| Cast versus call | A plain send is always a call; `send` casts (D0148) |
| Macros | None for now; `comptime` and `derive` are enough |
| Structural records | Nominal records only |
| Capability ergonomics | Explicit passing |
| Distributed actors | Local only in version 1. Network distribution, including Durable Objects, is the first goal after it. |
| Hot upgrades in production | Dev only in version 1 |
| Ruby-style `empty?` and `sort!` names | Not allowed; use `is_empty` and related helpers |
| Bootstrap language | OCaml, with native modules in C, C++ or Rust where needed, especially for the stdlib and FFI |
| Name | Mori (森) |
