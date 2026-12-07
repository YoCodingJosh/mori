# Corpus Coverage

The M1 gate needs every design feature in at least one corpus program, and no program
using a feature the design lacks. This file tracks both. "Used by" lists programs that
exist; "Planned" lists the programs `PLAN.md` assigns the feature to.

**Status:** batch 1 of 5 written (hello, grep-lite, word-count, calc, json-pretty).

## Language features

### Files and scripts

| Feature | Used by | Planned |
| --- | --- | --- |
| Script mode: no `module` header, statements run in order (D0012) | hello, grep-lite, word-count, calc, json-pretty | |
| `#!` first line | grep-lite | |
| `print`, `stdin` in script scope | hello, grep-lite, word-count, calc, json-pretty | |
| `module` header and `pub fn main(env: Env)` | | url-shortener |
| `import std/x` for qualified access | json-pretty | |
| `import std/x.{A, B}` and `import std/x.Name` | | url-shortener |
| `pub` visibility | | url-shortener, inventory |
| `///` doc comments | calc, json-pretty | |
| Doc comment examples run as tests | | list-props |

### Values and types

| Feature | Used by | Planned |
| --- | --- | --- |
| Variant types (ADTs) | calc, json-pretty | calc, json-pretty, shapes |
| Variant fields with labels (D0007) | calc | |
| Nominal records, record literals, field punning | calc | inventory |
| Record update `{ ..r, f: v }` | calc | inventory |
| Tuples | grep-lite, word-count, calc | |
| The unit type `()` | | url-shortener |
| `derive(...)` with built-in derives | | csv-to-json, inventory |
| User-defined derives (`comptime`) | | inventory |
| `opaque type` | | bank-transfer, config-loader |
| Exhaustive `match` | calc, json-pretty | shapes |
| Catch-all lint on your own types (D0019) | | shapes |
| `T?` and `Option` | calc | |
| `Result` and `?` | calc | calc, bank-transfer |
| `?.` and `??` | | |
| `let ... else` | | config-loader |
| `if let` | calc | |
| Postfix guards (D0008) | calc, json-pretty | |
| Jumps as expressions (D0015) | calc | |
| Irrefutable patterns in `let`, `for` and block parameters (D0016) | grep-lite, word-count, calc, json-pretty | |
| Constructors qualified by module (D0014) | json-pretty | |
| Protocols, `impl`, default methods | | shapes |
| Generics with constraints `[T: Ord]` | | shapes |
| Coherence (impl only in the protocol's or type's package) | | shapes |

### Functions

| Feature | Used by | Planned |
| --- | --- | --- |
| Labeled arguments, labels in identity (D0007) | word-count, calc, json-pretty | bank-transfer |
| Methods through `self`, `fn T.name` (D0013) | calc | |
| Static functions `fn T.name` without `self` | | url-shortener |
| Trailing blocks | word-count, calc, json-pretty | |
| Blocks as closures (D0011) | grep-lite, word-count, calc, json-pretty | |
| `it` (D0009) | grep-lite, calc, json-pretty | game-of-life |
| Pipe `\|>` | calc | csv-to-json, log-analyzer |
| Functions as values (`map(compact)`, `map(Number)`) | calc, json-pretty | |
| `extend` blocks, scoped by import | | string-ext |

### Mutable value semantics and loops

| Feature | Used by | Planned |
| --- | --- | --- |
| `let` and `var` | hello, grep-lite, word-count | word-count |
| Index assignment on a `var` (`counts[w] = n`) | word-count | word-count |
| Compound assignment (`+=`, `-=`) | grep-lite | |
| A `let` copy unaffected by later `var` updates | word-count | |
| `for pattern in expr` (D0020) | grep-lite, word-count, calc | |
| `break` and `continue` | calc (`continue`) | |
| Self tail recursion as a loop (D0020) | calc | |
| Ranges `a..b` | | game-of-life |

### Text and binaries

| Feature | Used by | Planned |
| --- | --- | --- |
| String interpolation calling `show` (D0017) | hello, grep-lite, word-count, calc, json-pretty | |
| Nested strings inside interpolation | json-pretty | |
| Escapes in strings | hello, json-pretty | |
| Triple-quoted strings | | markdown-lite |
| Raw strings `r"..."` | | |
| Regex literals | grep-lite, word-count, calc | grep-lite |
| `=~` | grep-lite | |
| Named captures as typed fields | grep-lite | log-analyzer |
| Regex patterns in `match` | calc | url-shortener |
| Regex patterns binding captures | | url-shortener |
| No `Char` type (D0018) | json-pretty | |
| Sigils `~d`, `~u`, `~v` | | config-loader |
| User-defined sigils (`comptime`) | | config-loader |
| Binary patterns `<<...>>`, sized integers, `Bytes` | | frame-parser |

### Numbers and collections

| Feature | Used by | Planned |
| --- | --- | --- |
| `Int` | hello, calc | |
| Overflow crashes the process | | |
| `Float` | json-pretty | shapes |
| `Decimal` literals `19.99d` | | bank-transfer |
| `BigInt` | | |
| Durations `250ms` | | rate-limiter, traffic-light |
| `**` | | shapes |
| List literals `[a, b]` | | |
| Map literals `%{ k => v }` | word-count (`%{}`) | log-analyzer |
| Maps keep insertion order | json-pretty | log-analyzer |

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
| `test` blocks, `forall`, `assert` | | list-props |
| `simulate` and seeds | | (phase 2) |
| `Mori.eval` with granted capabilities | | plugin-sandbox (phase 2) |
| `todo` holes | | |
| `dbg(value)` | | |
| `panic` | | kv-store |
| `on upgrade` for hot reload | | |
| `unsafe`, `extern "C"` | | |

Rows with nothing under "Used by" or "Planned" need a program, or a decision to cut them,
before the gate.

## Library surface

These are the library names the corpus calls, so the M7 prelude and `std` modules know what
to provide. Each entry names its first user.

### Script scope

- `print(text: String)` writes a line to standard output. It takes a `String` only; use
  interpolation for other values. (hello)
- `stdin.lines() -> List[String]` reads all of standard input, split at newlines, without
  a final empty line. (grep-lite)
- `stdin.read_all() -> String` reads all of standard input. (json-pretty)

### String

- `length() -> Int` counts Unicode scalar values. (hello)
- `lower() -> String`, `trim() -> String`, `is_empty() -> Bool`. (word-count, calc)
- `repeat(_ times: Int) -> String`. (json-pretty)
- `chars() -> List[String]`, one string per Unicode scalar value (D0018). (json-pretty)
- `scan(_ pattern: Regex) -> List[String]`, every match's text, as Ruby's `scan`. (word-count)
- `to_int() -> Int?`, `None` when the text is not a decimal integer or does not fit. (calc)
- `=~ : (String, Regex) -> Bool`. (grep-lite)

### Regex and matches

- `find(_ text: String) -> Match?`, the first match. (grep-lite)
- `find_all(_ text: String) -> List[Match]`, every non-overlapping match. (calc)
- A match has one field per named group, plus the methods `text() -> String` and
  `start() -> Int`, its byte offset in the searched string. (grep-lite, calc)

### List

- `length()`, `get(_ index: Int) -> T?`, `take(_ count: Int)`. (grep-lite, calc, word-count)
- `map`, `filter_map`, `sort_by` (stable, by a key that implements `Ord`). (calc, grep-lite,
  word-count)
- `enumerate() -> List[(Int, T)]`, counting from 0. (grep-lite)
- `join(_ separator: String) -> String` on `List[String]`. (json-pretty)

### Map

- `get(_ key: K) -> V?` and `get(_ key: K, default: V) -> V`. (word-count)
- `entries() -> List[(K, V)]` in insertion order, and `length()`. (word-count, json-pretty)

### Option and Result

- `Option.map`, `Option.ok_or(_ error: E) -> Result[T, E]`. (calc)
- `Result.all(_ results: List[Result[T, E]]) -> Result[List[T], E]`, the first error if any.
  (calc)

### Numbers and tuples

- `Int` division `/` truncates toward zero; dividing by zero crashes. (calc)
- Tuples implement `Ord` lexicographically, so they work as sort keys. (word-count)

### std/json

- `json.parse(_ text: String) -> Result[Value, Error]`. A number without a fraction or
  exponent parses as `Int` when it fits, and as `Float` otherwise. (json-pretty)
- `type Value = | Null | Bool(Bool) | Int(Int) | Float(Float) | String(String) |
  Array(List[Value]) | Object(Map[String, Value])`, with object keys in document order.
  (json-pretty)
- `json.Error` implements `Show`. (json-pretty)
