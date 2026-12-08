# Corpus Coverage

The M1 gate needs every design feature in at least one corpus program, and no program
using a feature the design lacks. This file tracks both. "Used by" lists programs that
exist; "Planned" lists programs still to write that `PLAN.md` assigns the feature to.

**Status:** batches 1 and 2 of 5 written: hello, grep-lite, word-count, calc, json-pretty,
shapes, bank-transfer, config-loader, csv-to-json and log-analyzer.

A few rows are checker or runtime behavior that a passing program cannot show, such as a
lint or a crash. Those get negative cram tests in M6 and M7, and are marked "test".

## Language features

### Files and scripts

| Feature | Used by | Planned |
| --- | --- | --- |
| Script mode: no `module` header, statements run in order (D0012) | every program except bank-transfer | |
| `#!` first line | grep-lite | |
| `print` and `stdin` in script scope | every script | |
| `module` header and `pub fn main(env: Env)` (D0027) | bank-transfer | url-shortener |
| `env.stdio` passed explicitly | bank-transfer | |
| `import std/x` for qualified access | json-pretty, csv-to-json | |
| `import std/x.{A, B}` and `import std/x.Name` | | url-shortener |
| `pub` visibility | bank-transfer | inventory |
| `///` doc comments | calc, json-pretty, shapes, bank-transfer, config-loader, csv-to-json, log-analyzer | |
| Doc comment examples run as tests | | list-props |

### Values and types

| Feature | Used by | Planned |
| --- | --- | --- |
| Variant types (ADTs) | calc, json-pretty, shapes, bank-transfer | |
| Variant fields with labels (D0007) | calc, shapes, bank-transfer | |
| Nominal records, record literals, field punning | calc, bank-transfer, config-loader, log-analyzer | inventory |
| Record update `{ ..r, f: v }` | calc, bank-transfer, config-loader | inventory |
| Tuples | grep-lite, word-count, calc, bank-transfer, config-loader, csv-to-json, log-analyzer | |
| The unit type `()` | bank-transfer | |
| `derive(...)` with built-in derives | csv-to-json (`Json`) | inventory |
| User-defined derives (`comptime`) | | inventory |
| `opaque type` (D0023) | bank-transfer, config-loader | |
| Exhaustive `match` | calc, json-pretty, shapes, bank-transfer | |
| Catch-all lint on your own types (D0019) | test | |
| `T?` and `Option` | calc, shapes, bank-transfer, log-analyzer | |
| `Result` and `?` | calc, bank-transfer, config-loader | |
| `?` on an `Option` | log-analyzer | |
| `?.` | | todo-cli |
| `??` | csv-to-json, log-analyzer | |
| `let ... else` | bank-transfer, config-loader, log-analyzer | |
| `if let` | calc, shapes | |
| `if` as an expression | config-loader, log-analyzer | |
| Postfix guards (D0008) | calc, json-pretty, bank-transfer, config-loader | |
| Jumps as expressions (D0015) | calc | |
| Irrefutable patterns in `let`, `for` and block parameters (D0016) | every program except hello and shapes | |
| Constructors qualified by module (D0014) | json-pretty, csv-to-json | |
| Protocols, `impl`, default methods | shapes | |
| `impl` of a built-in protocol (`Show`) | shapes, bank-transfer, config-loader | |
| Generics with constraints `[T: Ord]` | shapes | |
| Function types `(T) -> K` | shapes | |
| Coherence (impl only in the protocol's or type's package) | test | |

### Functions

| Feature | Used by | Planned |
| --- | --- | --- |
| Labeled arguments, labels in identity (D0007) | every program except hello and grep-lite | |
| `_` to unlabel a later parameter | log-analyzer | |
| Methods through `self`, `fn T.name` (D0013) | calc, bank-transfer | |
| `var self` methods, called on a place (D0029) | csv-to-json | inventory |
| Static functions `fn T.name` without `self` | bank-transfer, config-loader | url-shortener |
| Trailing blocks | word-count, calc, json-pretty, bank-transfer, config-loader, csv-to-json, log-analyzer | |
| Blocks as closures (D0011) | every program except hello | |
| `it` (D0009) | grep-lite, calc, json-pretty, shapes, bank-transfer, csv-to-json, log-analyzer | game-of-life |
| A block that ignores its argument (D0026) | config-loader | |
| Pipe `\|>` into a function (D0025) | calc, bank-transfer, csv-to-json, log-analyzer | |
| Pipe into a call, `x \|> f(y)` (D0025) | log-analyzer | |
| Functions and constructors as values | calc, json-pretty, csv-to-json, log-analyzer | |
| `extend` blocks, scoped by import | | string-ext |

### Mutable value semantics and loops

| Feature | Used by | Planned |
| --- | --- | --- |
| `let` and `var` | every program | |
| Index assignment on a `var` (`counts[w] = n`) | word-count, bank-transfer | |
| Compound assignment (`+=`, `-=`) | grep-lite | rate-limiter |
| A `let` copy unaffected by later `var` updates | word-count | |
| `for pattern in expr` (D0020) | grep-lite, word-count, calc, shapes, bank-transfer, config-loader, csv-to-json | |
| `continue` | calc, config-loader | |
| `break` | | game-of-life |
| Self tail recursion as a loop (D0020) | calc | |
| Ranges `a..b` | | game-of-life |

### Text and binaries

| Feature | Used by | Planned |
| --- | --- | --- |
| String interpolation calling `show` (D0017) | every program | |
| Nested strings inside interpolation | json-pretty, log-analyzer | |
| Escapes in strings | hello, json-pretty, csv-to-json | |
| Triple-quoted strings | | markdown-lite |
| Raw strings `r"..."` | | markdown-lite |
| Regex literals | grep-lite, word-count, calc, bank-transfer, config-loader, csv-to-json, log-analyzer | |
| `=~` | grep-lite, config-loader | |
| Named captures as typed fields | grep-lite, bank-transfer, config-loader, log-analyzer | |
| Optional captures typed `String?` | csv-to-json | |
| Regex patterns in `match` | calc, csv-to-json | |
| Regex patterns binding captures | | url-shortener |
| No `Char` type (D0018) | json-pretty | |
| Built-in sigils `~d`, `~u`, `~v` | config-loader | |
| User-defined sigils (D0024) | config-loader | |
| Binary patterns `<<...>>`, sized integers, `Bytes` | | frame-parser |

### Numbers and collections

| Feature | Used by | Planned |
| --- | --- | --- |
| `Int` | hello, calc, log-analyzer | |
| Overflow crashes the process | test | |
| `Float` | json-pretty, shapes, csv-to-json | |
| `Decimal` literals `19.99d` | bank-transfer | |
| `BigInt` | | |
| Durations `250ms` | | rate-limiter, traffic-light |
| `**` and `PI` | shapes | |
| List literals `[a, b]` | shapes, bank-transfer, config-loader | |
| Indexing `xs[i]` | csv-to-json | |
| Map literals `%{ k => v }` | word-count (`%{}`), log-analyzer | |
| Maps keep insertion order | json-pretty, bank-transfer, log-analyzer | |

### Actors

| Feature | Used by | Planned |
| --- | --- | --- |
| `actor` with header parameters and `state` | | rate-limiter, kv-store |
| `on` handlers; private `fn` inside an actor | | rate-limiter |
| `spawn`, `Ref[T]` | | rate-limiter |
| Call or cast by return type | | rate-limiter |
| `send` (D0010) | | rate-limiter |
| `try` returning `Result[T, CallError]` | | kv-store |
| `async` and `Task.await_all` | | job-queue |
| Message protocols, `Ref[Protocol]` | | |
| A panic crashes only its actor | | kv-store |
| Supervisors, links and monitors | | chat-room (phase 2) |

### Capabilities and tooling

| Feature | Used by | Planned |
| --- | --- | --- |
| `env.fs`, attenuation (`dir`, `read_only`) | | todo-cli |
| `env.clock` | | rate-limiter |
| `env.random` | | url-shortener |
| `env.net`, `only(hosts:)` | | url-shortener, http-retry (phase 4) |
| `env.vars`, `env.os` | | |
| `comptime` functions | config-loader (a sigil) | inventory |
| `test` blocks, `forall`, `assert` | | list-props |
| `simulate` and seeds | | (phase 2) |
| `Mori.eval` with granted capabilities | | plugin-sandbox (phase 2) |
| `todo` holes | | |
| `dbg(value)` | | |
| `panic` | | kv-store |
| `on upgrade` for hot reload | | |
| `unsafe`, `extern "C"` | | |

Rows with nothing under "Used by" or "Planned" need a program, or a decision to cut them,
before the gate: message protocols, `BigInt`, `env.vars` and `env.os`, `todo`, `dbg`,
`on upgrade`, `unsafe` and `extern "C"`.

## Library surface

These are the library names the corpus calls, so the M7 prelude and `std` modules know what
to provide. Each entry names its first user.

### Script scope and `Env`

- `print(text: String)` writes a line to standard output. It takes a `String` only; use
  interpolation for other values. (hello)
- `stdin.lines() -> List[String]` reads all of standard input, split at newlines, without
  a final empty line. (grep-lite)
- `stdin.read_all() -> String` reads all of standard input. (json-pretty)
- In a module, `env.stdio` provides the same three: `env.stdio.print(...)`,
  `env.stdio.lines()` and `env.stdio.read_all()`. (bank-transfer)

### String

- `length() -> Int` counts Unicode scalar values. (hello)
- `lower()`, `trim()`, `is_empty()`. (word-count, calc)
- `repeat(_ times: Int) -> String`. (json-pretty)
- `pad_right(_ width: Int) -> String` adds spaces up to `width` scalar values.
  (bank-transfer)
- `replace(_ target: String, with: String) -> String` replaces every occurrence.
  (csv-to-json)
- `chars() -> List[String]`, one string per Unicode scalar value (D0018). (json-pretty)
- `scan(_ pattern: Regex) -> List[String]`, every match's text, as Ruby's `scan`. (word-count)
- `to_int() -> Int?`, `to_float() -> Float?` and `to_decimal() -> Decimal?`, `None` when the
  text is not that kind of number or does not fit. (calc, csv-to-json, bank-transfer)
- `=~ : (String, Regex) -> Bool`. (grep-lite)

### Regex and matches

- `find(_ text: String) -> Match?`, the first match. (grep-lite)
- `find_all(_ text: String) -> List[Match]`, every non-overlapping match. (calc)
- A match has one field per named group, plus the methods `text() -> String` and
  `start() -> Int`, its byte offset in the searched string. (grep-lite, calc)
- Matching is leftmost-first, as in Perl (`docs/grammar.md`). (csv-to-json)

### List

- `length()`, `get(_ index: Int) -> T?`, `take(_ count: Int)`, `drop(_ count: Int)`.
  `xs[i]` crashes when `i` is out of range. (grep-lite, calc, word-count, csv-to-json)
- `map`, `filter_map`, `count`, `sorted_by` (stable, by a key that implements `Ord`).
  (calc, grep-lite, word-count, log-analyzer)
- `append(_ item: T)` is a `var self` method that adds to the end (D0029). (csv-to-json)
- `enumerate() -> List[(Int, T)]`, counting from 0. (grep-lite)
- `zip(_ other: List[U]) -> List[(T, U)]`, as long as the shorter list. (csv-to-json)
- `group_by(_ key: (T) -> K) -> Map[K, List[T]]`, keys in the order they first appear.
  (log-analyzer)
- `sum()` on `List[Int]` and `List[Float]`; `max() -> T?` for `T: Ord`. (shapes,
  log-analyzer)
- `join(_ separator: String) -> String` on `List[String]`. (json-pretty)

### Map

- `get(_ key: K) -> V?` and `get(_ key: K, default: V) -> V`. (word-count)
- `entries() -> List[(K, V)]` and `values() -> List[V]` in insertion order, and `length()`.
  (word-count, json-pretty, bank-transfer)
- `Map.from_list(_ pairs: List[(K, V)]) -> Map[K, V]`. A repeated key keeps its first
  position and its last value. (bank-transfer)

### Option and Result

- `Option.map`, `Option.ok_or(_ error: E) -> Result[T, E]`. (calc)
- `Result.map_err`. (bank-transfer)
- `Result.all(_ results: List[Result[T, E]]) -> Result[List[T], E]`, the first error if any.
  (calc)

### Numbers and tuples

- `Int` division `/` truncates toward zero; dividing by zero crashes. (calc)
- `Float`: `sqrt()`, `to_fixed(_ places: Int) -> String` (rounding the exact binary value
  to nearest, ties to even), and `PI`. `Float` implements `Ord` by IEEE 754 total order, so
  sorting by a Float never fails. (shapes)
- `Decimal`: exact `+` and `-`, comparison, `places() -> Int` (digits after the point, as
  written), and `to_fixed(_ places: Int) -> String`. (bank-transfer)
- Tuples implement `Ord` lexicographically, so they work as sort keys. (word-count)

### Prelude types with sigils

- `Url.parse(_ text: String) -> Result[Url, UrlError]`; a `Url` shows as its text.
  (config-loader)
- `Version.parse(_ text: String) -> Result[Version, VersionError]`; versions order by
  semantic-versioning rules and show as `1.4.2`. (config-loader)
- `Date.parse(_ text: String) -> Result[Date, DateError]`; a date shows as `2027-03-01`.
  (config-loader)
- `~u"..."`, `~v"..."` and `~d"..."` build these at compile time (D0024). (config-loader)

### std/json

- `json.parse(_ text: String) -> Result[Value, Error]`. A number without a fraction or
  exponent parses as `Int` when it fits, and as `Float` otherwise. (json-pretty)
- `type Value = | Null | Bool(Bool) | Int(Int) | Float(Float) | String(String) |
  Array(List[Value]) | Object(Map[String, Value])`, with object keys in document order.
  (json-pretty)
- `json.encode[T: Json](_ value: T) -> String`, compact, with record fields in declaration
  order and strings written as UTF-8. (csv-to-json)
- `json.from_value[T: Json](_ value: Value) -> Result[T, Error]`. It checks record fields in
  declaration order and reports the first problem as `year: expected an integer, found a
  string` or `year: missing`. A `Float` field accepts an integer; unknown fields are
  ignored. (csv-to-json)
- `json.Error` implements `Show`. (json-pretty)
