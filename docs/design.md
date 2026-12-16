# Mori — Language Design Draft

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

1. **Local reasoning beats brevity.** A function's signature and body show everything it can do. There is no ambient IO, no invisible exception and no implicit conversion.
2. **One canonical form.** The language is expressive without offering several ways to write the same thing. There is one way to loop, match and call, and a formatter with no settings handles the rest.
3. **Values are immutable; state lives in actors.** Mutable data is never shared, which rules out aliasing bugs entirely.
4. **Failure is designed.** Expected failures are `Result` values. Unexpected ones crash the process, and a supervisor restarts it.
5. **Authority is passed, never ambient.** Libraries receive capabilities as arguments. Only scripts get them implicitly.
6. **The compiler is a collaborator.** Errors carry fixes and holes report their types. Every semantic query works from the shell, not only inside an IDE.
7. **Small core, large library.** The whole language reference fits in one agent context window, with a target of under 40k tokens.
8. **Pay-as-you-go performance.** Mori compiles through C, has no GC pauses, and offers `unsafe` when you need the metal.

The ranking matters in practice. Passing capabilities (5) is more verbose than ambient IO, but local reasoning (1) outranks brevity, so capabilities stay.

## What Mori takes from each language

Each influence contributes the part that made it loved. The part that made it hard to reason about stays behind.

| Language | Mori takes | Mori leaves |
| --- | --- | --- |
| OCaml | Type inference, algebraic data types, exhaustive `match`, opaque types, bytecode and native tiers | Functors, `;;`, a split standard library |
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

/// A short code of 6–10 URL-safe characters. Only this module can make one.
opaque type Code = String derive(Eq, Json)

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

  // Returns the code it stored, so sending it is a call: the reply says the link is saved.
  on put(code: Code, url: Url) -> Code {
    links[code] = url
    code
  }

  // Returns a value, so sending it is a call.
  on resolve(code: Code) -> Url? {
    hits[code] = hits.get(code, default: 0) + 1
    links.get(code)
  }
}

fn create(req: Request, store: Ref[Store], rng: Random) -> Result[Response, ApiError] {
  let body = json.decode[NewLink](req.body).map_err(BadJson)?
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

- `route` cannot read files or write to stdout. It never receives `env.fs` or `env.stdio`, and its signature proves it.
- The regex in the match arm is checked at build time, and it binds `raw` from its named capture.
- `store.resolve(...)` reads like a method call but sends a message to another process. There is no `async` or `await`; only this request's process waits.
- `links[code] = url` looks like mutation but rebinds the actor's map. The update happens in place because the map has one owner.
- A crash inside `route` ends one request's process and nothing else. That is PHP's shared-nothing model with Erlang's recovery.
- `Code` is opaque, so code outside this module cannot build one from an arbitrary string with its constructor. Its derived `Json` is a second way in: `json.decode` makes a `Code` from any JSON string, because a derived decoder converts the type it wraps (D0074). An opaque type that must check its values derives `Json` on a plain record instead and builds itself through its own parser.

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
- A catch-all `_` arm over your own types draws a lint warning, so new variants never hide.
- `opaque type` hides a type's representation outside its module, which makes "parse, don't validate" the default style. A derived `Json` is a public way to make one, though: it decodes any value of the wrapped type, without the module's checks.
- A protocol can have a derive written in Mori, which reads a record's fields while compiling, as Zig's `inline for` does. `derive(...)` then works for that protocol like the built-in ones.

### No null, no exceptions

`T?` is short for `Option[T]`, and expected failures return `Result[T, E]`. The `?` operator propagates either one, and `?.` chains through optional values.

```mori
fn display_name(id: UserId, users: Ref[UserStore]) -> Result[String, LookupError] {
  let user = users.find(id)?
  let Some(nick) = user.nickname else { return Ok(user.name) }
  return Ok(user.name) if nick.is_blank()
  Ok("#{nick} (#{user.name})")
}

let city = order.customer?.address?.city ?? "unknown"
```

- `let ... else` (from Rust) unpacks a pattern or exits early.
- Postfix `if` is allowed only after `return`, `break`, `continue` and `panic`. Perl's best idiom survives as a guard clause, and nowhere else can a condition hide at the end of a line.

### Functions, labels and blocks

Arguments after the first are labeled at the call site. Labels are part of a function's name, as in Objective-C, so `insert(_:at:)` and `insert(_:after:)` are different functions.

```mori
fn transfer(amount: Money, from source: Account, to target: Account) -> Result[Receipt, TransferError]

transfer(50.00d, from: checking, to: savings)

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
- `const width = 60` defines a constant that every function in the file can read. Its value is computed while compiling, so it costs nothing at startup and cannot do IO. A `pub const` declares its type, as a public function does.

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

- Arithmetic operators come from protocols: a type that implements `Add` gets `+`, and one that implements `Multiply[Int]` gets `* 3`, as `Money` does in the corpus. `==` and `<` come from `Eq` and `Ord`.
- Generics use square brackets, so there is no `<>` ambiguity and no turbofish.
- A protocol can be implemented only in the package that owns the protocol or the type.
- Version 1 has no functors and no higher-kinded types.

### Mutable value semantics

`let` bindings never change, and `var` bindings can be reassigned. Writing `counts[word] = n` on a `var` binds a new value to the same name. The runtime does it in place when the value has one owner.

```mori
var counts: Map[String, Int] = %{}
for word in text.words() {
  counts[word] = counts.get(word, default: 0) + 1
}
```

A method declared with `var self`, like Swift's `mutating`, changes the `var` it is called on: `books.append(book)` works on a `var` and is a compile error on a `let`. When a type has both forms, the changing method is the verb (`sort`) and the copying one the participle (`sorted`).

You can write a loop when a loop is clearer, and no other code can change a value behind your back. Swift and Hylo popularized this model, and Koka's in-place reuse makes it fast.

### Text, regex and binaries

- **Strings** are immutable UTF-8 with `#{}` interpolation (from Ruby and Elixir), which never collides with JSON braces. Triple-quoted strings strip indentation, and `r"..."` strings are raw.
- **Regex literals** compile at build time, and their named captures become typed fields.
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
- Durations are literals: `250ms`, `5s`, `2h`.
- `[1, 2, 3]` is a `List`, `%{ "k" => v }` is a `Map`, and `{ name: "x" }` is a record. Maps keep insertion order, as PHP arrays and Ruby hashes do.
- `List` is a contiguous array, not a linked list. In-place reuse keeps appends and updates cheap when the list has one owner.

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

- Header parameters are fixed at spawn time. `state` fields change only inside handlers.
- An actor handles one message at a time, so its state never needs a lock.
- Capabilities such as `clock` live in actor state. That is the usual way to avoid threading them through every call.

### Sending messages

A handler's return type decides how a send behaves. Function signatures never say `async`, because a call blocks only the calling process and processes are cheap.

| You write | What happens | Erlang equivalent |
| --- | --- | --- |
| `limiter.reset()` | The handler returns nothing, so this is a cast. It returns at once, and messages from one sender arrive in order. | `gen_server:cast` |
| `send limiter.try_acquire()` | An explicit cast, whatever the handler returns. Any reply is discarded. | `gen_server:cast` |
| `limiter.try_acquire()` | The handler returns a value, so this is a call. The caller waits (default 5 s) and crashes if the call fails. | `gen_server:call` |
| `try limiter.try_acquire()` | The same call, with failure as a value: `Result[Bool, CallError]`. | `catch gen_server:call(...)` |
| `async limiter.try_acquire()` | Returns a `Task[Bool]` to await later, for fanning out. | spawn, then receive |

A call's 5 s start when it is sent, and a task from `async` keeps that deadline. A reply that comes after the deadline is dropped, and the call fails with `Timeout` however late the caller awaits it (D0087). A timeout means only that the caller stopped waiting. The handler may still finish, so retrying a call that writes can write twice.

### Typed protocols

A `Ref[RateLimiter]` accepts only RateLimiter's messages, which fixes Erlang's untyped mailboxes. Callers can depend on a protocol of messages instead of a concrete actor, so a test can swap in a fake.

```mori
protocol Limiter {
  on try_acquire() -> Bool
}

actor RateLimiter(capacity: Int, every: Duration, clock: Clock): Limiter { ... }

fn handle(req: Request, limiter: Ref[Limiter]) -> Response
```

### Failure: let it crash, on purpose

Mori has two tiers of failure. `Result` covers what you expect to go wrong. A `panic`, an overflow, a failed call or an out-of-bounds index crashes the current process, and only that process.

Links and monitors (from Erlang) carry a crash to whoever needs to know. Supervisors restart crashed children with fresh state, in place, so every `Ref` to a child reaches its new life.

```mori
import std/supervisor.{Supervisor, OneForOne}

let store = spawn Store()
let limiter = spawn RateLimiter(capacity: 100, every: 1s, clock: env.clock)
let web = spawn Web(port: 8080, net: env.net)
let app = Supervisor.start(strategy: OneForOne, children: [store, limiter, web])
```

The rule is simple: `Result` for errors a caller should handle, crashes for bugs and broken invariants. No exception system sits between the two.

## Capabilities

A Mori library can do IO only through capabilities it was handed. A function that never receives `Net` cannot reach the network, and the type checker proves it.

`main` receives the root capabilities in `env`: `fs`, `net`, `clock`, `random`, `stdio` and `vars` (environment variables). You narrow a capability before passing it down. `env.args` holds the command-line arguments; they are plain data rather than a capability, so code that needs them takes them as a parameter.

```mori
pub fn main(env: Env) -> Result[(), AppError] {
  let inbox  = env.fs.dir("./inbox").read_only()
  let outbox = env.fs.dir("./out")
  let api    = env.net.only(hosts: ["api.example.com"])
  run_pipeline(inbox, outbox, api, env.clock)
}

// The signature is the security policy: no stdout, no randomness,
// no files outside these two directories, one remote host.
fn run_pipeline(src: Dir[Read], dst: Dir, api: Net, clock: Clock) -> Result[Report, PipelineError]
```

A signature lists the capabilities a function holds directly. A function can also be handed a callback, a record or an actor's `Ref` that carries a capability of its own: a `() -> ()` block that captured `env.stdio` prints when called, though the signature names no `Stdio`. That authority was still handed over, by whoever made the callback. So a signature proves what a function can reach on its own, not what the callbacks it is given can do; Mori has no effect system to list that in a function type.

### What needs no capability

Pure computation, allocation, `spawn`, messages to refs you hold and `panic` are ambient. `dbg(value)` also works anywhere; release builds strip it and the linter flags it.

### Script mode

A file with no `module` header is a script. It gets `env`, `print` and `stdin` in scope, so Perl- and Ruby-style one-offs stay short. Packages never get ambient authority.

```mori
#!/usr/bin/env mori
for line in stdin.lines().filter({ it =~ /ERROR|FATAL/ }) {
  print(line)
}
```

### Deterministic tests

Time, randomness and scheduling all flow through capabilities and the runtime. A test can therefore run a whole actor system under a simulated scheduler driven by a seed. A failing run prints its seed, and rerunning with that seed replays the exact interleaving, as FoundationDB and TigerBeetle do.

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

A dependency cannot do IO unless your code hands it a capability. The only exceptions are FFI and `unsafe`, which a package must declare in its manifest. `mori add` shows those declarations and asks you to approve them, so a compromised utility package cannot quietly read your environment and send it somewhere.

The known cost is verbosity: passing capabilities through deep call stacks gets tedious, as Pony's users found. Bundling them into a record or keeping them in actor state covers most cases. Implicit context parameters were rejected because they would hide authority.

## Memory and runtime

Mori has no tracing garbage collector. It uses precise reference counting with in-place reuse (Perceus, from Koka and Lean). That is complete here because Mori values cannot form cycles.

### Why reference counting is enough

- Values are immutable and strict (no laziness), so a value can point only to values that already existed. Cycles cannot form.
- Actors refer to each other through `Ref`s, which are mailbox handles rather than heap pointers. Links and supervisors manage actor lifetimes.
- Recursive local closures are the one gap. The compiler lifts them to top-level functions, and the prototype must confirm that covers every case.
- A value with exactly one owner is updated in place, so `counts[word] += 1` is a hash-table write, not a copy.

### Memory between actors

Each actor owns its heap, so nothing ever stops the world. A message moves when the sender owns it uniquely and is copied otherwise. Large binaries are shared through an atomic count, as BEAM does with its reference-counted binaries.

### Scheduling

The scheduler is M:N, with one thread per core and work stealing. The compiler inserts yield checks at calls and loop back-edges, so a busy actor cannot starve the others (BEAM's reduction counting). Blocking FFI calls run on a separate thread pool, like BEAM's dirty schedulers.

### Compilation

Mori compiles in two tiers, as OCaml does. Both tiers share one front end and one IR, so they agree on semantics.

```
Parse            hand-written recursive descent; no significant whitespace
  -> Check       types, exhaustiveness, capabilities, regex groups
  -> Lower       to Mori IR: precise RC inserted (Perceus), unique values reused in place
       |-> Dev tier: bytecode VM        mori dev, mori repl, mori attach; fast startup, hot reload
       '-> Release tier: emit C         mori build; clang or gcc compiles it
              |-> Native binary         servers, CLIs, microcontrollers
              '-> WASM module           browsers and edge runtimes
```

Both tiers lower from the same IR, so a program behaves the same under `mori dev` and `mori build`.

- **Dev tier.** `mori dev` runs a bytecode VM with fast startup, a REPL and hot code reload.
- **Release tier.** `mori build` emits C and compiles it with clang or gcc. C is the portable assembler: it reaches every OS, microcontrollers and WebAssembly.
- **WebAssembly.** The WASM target uses a single-threaded scheduler. Mori actors also match edge runtimes' stateful objects closely: a Cloudflare Durable Object is single-threaded, addressable, message-driven and owns private state. Network distribution, including actors on Durable Objects, is the first goal after version 1.
- **`unsafe` and FFI.** `extern "C"` declares C functions, and `mori bindgen header.h` generates the declarations. Undefined behavior is possible only inside `unsafe` blocks.

## Built for agents and humans

Most of what helps an agent also helps a tired human: local reasoning, fast feedback and errors that explain their own fixes. Mori builds these into the language and its CLI instead of leaving them to an IDE.

| Feature | How it works | Why it matters |
| --- | --- | --- |
| Spec that fits in context | The full reference stays under 40k tokens, and `mori spec --compact` prints it as one file. Indentation never matters. | An agent can hold the whole language in context and stop guessing at syntax. |
| Structured diagnostics | `mori check --json` emits stable error codes, spans and machine-applicable fixes. `mori fix` applies them, and `mori explain E0412` gives the long form. | Agents apply fixes as edits instead of parsing prose. Humans get Rust- and Elm-grade messages. |
| Typed holes | `todo` compiles anywhere. The compiler reports its expected type and the in-scope values that fit; reaching it at runtime crashes the process. | Code can be written top-down and run while still incomplete. |
| Queries from the shell | `mori query type src/a.mori:42:10`, `mori query callers Store.resolve`, `mori query impls Show` | Everything a language server knows, available to an agent with only a terminal. |
| Signatures as contracts | Public functions declare their types and capabilities in full. | A reviewer, human or agent, can judge a change's blast radius from its signature. |
| Sandboxed evaluation | `Mori.eval(code, caps: [...])` runs generated code in-process with only the granted capabilities, under a reduction and memory budget. | Agent-written plugins and scripts cannot touch anything you did not hand them. |
| Docs that execute | Examples in `///` comments run as tests. | Documentation an agent reads cannot drift from the code. |
| Enforced semver | The registry diffs public APIs and rejects a breaking change without a major version bump. | Dependency upgrades become safe to automate. |
| One canonical style | One formatter with no settings, and naming conventions built into the grammar. | Generated and handwritten code look the same, and diffs stay small. |
| Replayable concurrency | Simulation tests print a seed that reproduces any failure. | Flaky tests become fixable instead of retried. |

### Errors, for both readers

A human sees this:

```
error[E0412]: `usr` is not a capture group of this regex
  --> src/parse.mori:14:17
   |
12 |   let email = /(?<user>[\w.+-]+)@(?<host>[\w.-]+)/
   |                 ------- capture groups: user, host
14 |   log.info("#{m.usr} at #{m.host}")
   |                 ^^^ did you mean `user`?
```

An agent running `mori check --json` gets the same error with an edit it can apply directly:

```json
{
  "code": "E0412",
  "severity": "error",
  "message": "`usr` is not a capture group of this regex",
  "span": { "file": "src/parse.mori", "line": 14, "col": 17, "len": 3 },
  "related": [{ "line": 12, "col": 17, "note": "capture groups: user, host" }],
  "fixes": [{
    "title": "use `user`",
    "edits": [{ "line": 14, "col": 17, "len": 3, "text": "user" }]
  }]
}
```

### Holes

```mori
fn invoice_total(items: List[LineItem], tax: TaxTable) -> Money {
  let subtotal = items.map { it.price * it.qty } |> Money.sum
  subtotal + todo
}
```

```
hole[H0001]: `todo` needs a value of type `Money`
  --> src/billing.mori:3:14
   |
 3 |   subtotal + todo
   |              ^^^^ expected Money
   = in scope: subtotal: Money, tax: TaxTable
   = candidates: tax.apply(to: subtotal), Money.zero
```

## Tooling

One binary, `mori`, does everything. Cargo and Mix set the bar.

| Command | What it does |
| --- | --- |
| `mori new app`, `mori new lib` | Scaffolds a project with tests, CI config and a lockfile |
| `mori dev` | Runs on the VM with hot reload; running actors pick up a changed handler on their next message |
| `mori run file.mori` | Runs a script with ambient capabilities |
| `mori repl` | Opens an interactive shell in the spirit of `iex` |
| `mori attach NODE` | Inspects a running system, Smalltalk-style: lists actors, reads their state and mailboxes, traces messages |
| `mori test` | Runs unit, doc, property and simulation tests |
| `mori check` | Checks types and capabilities without generating code; `--json` for machines |
| `mori fix` | Applies the machine fixes from the last check |
| `mori fmt` | Formats canonically, with no options |
| `mori query` | Answers semantic questions: types, callers, implementations |
| `mori build` | Builds a release through C; `--target wasm` or `--target c` for other outputs |
| `mori add PKG` | Adds a dependency and asks you to approve any FFI or `unsafe` it declares |
| `mori doc` | Generates documentation from doc comments |
| `mori spec` | Prints the language reference; `--compact` for agent context |

### Testing

Tests live next to the code in `test` blocks, as in Zig. Property tests generate inputs from types and shrink any failure to a minimal case.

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
| Integer wraparound | C, Rust release builds | Checked overflow that crashes the process |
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
   - Gate: a benchmark set runs within 3x of equivalent C (target).
5. **Phase 4 · Ecosystem.** Package registry with enforced semver; standard library for http, json, regex and time. Tree-sitter grammar, language server, `mori query`, WASM target, docs site.
   - Gate: someone outside the project ships a package; tag version 1.0.

Questions that come up during Phase 0 are settled there and recorded in the decisions log. They are cheap to change on paper and expensive once Phase 1 exists.

## Decisions

Every open question from the first draft now has an answer. `PLAN.md` carries these as locked decisions.

| Question | Decision |
| --- | --- |
| Braces or `do ... end` | Braces |
| Elixir-style multi-clause functions | `match` only, until a real need for clause heads appears |
| Cast versus call | Implicit by return type, with an explicit `send` also supported |
| Macros | None for now; `comptime` and `derive` are enough |
| Structural records | Nominal records only |
| Capability ergonomics | Explicit passing |
| Distributed actors | Local only in version 1. Network distribution, including Durable Objects, is the first goal after it. |
| Hot upgrades in production | Dev only in version 1 |
| Ruby-style `empty?` and `sort!` names | Not allowed; use `is_empty` and related helpers |
| Bootstrap language | OCaml, with native modules in C, C++ or Rust where needed, especially for the stdlib and FFI |
| Name | Mori (森) |
