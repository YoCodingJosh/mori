# Corpus Coverage

The M1 gate needs every design feature in at least one corpus program, and no program
using a feature the design lacks. This file tracks both: "Used by" lists the programs that
use each feature.

**Status:** all 26 programs written: hello, grep-lite, word-count, calc,
json-pretty, shapes, bank-transfer, config-loader, csv-to-json, log-analyzer,
markdown-lite, frame-parser, game-of-life, todo-cli, inventory, string-ext, list-props,
rate-limiter, kv-store, job-queue, traffic-light, chat-room, plugin-sandbox, url-shortener,
http-retry and zlib-crc. M19 added a 27th, firefly-jar, a game drawn with raylib.
Ten more came with D0169, each for library functions that the others did not need. They have a table
of [their own](#programs-for-the-library), and the others count only the 27.
`examples/lib/inflect.mori` is a module that string-ext imports. Rows with nothing under
"Used by" are listed at the end for the gate.

A few rows are checker or runtime behavior that a passing program cannot show, such as a
lint or a crash. Those get negative cram tests in M6 and M7, and are marked "test".

## Language features

### Files and scripts

| Feature | Used by |
| --- | --- |
| Script mode: no `module` header, statements run in order (D0012) | every program except bank-transfer, todo-cli, inventory, list-props, chat-room, url-shortener and http-retry |
| `#!` first line | grep-lite |
| Module-level constants, `const` (D0052) | json-pretty, firefly-jar |
| `print` and `stdin` in script scope | every script |
| `module` header and `pub fn main(env: Env)` (D0027) | bank-transfer, todo-cli, inventory, url-shortener, http-retry |
| `env.stdio` passed explicitly | bank-transfer, todo-cli, inventory, url-shortener, http-retry |
| `import std/x` for qualified access | json-pretty, csv-to-json, inventory, url-shortener, http-retry |
| `import std/x.{A, B}` and `import std/x.Name` | todo-cli, rate-limiter, traffic-light, chat-room, url-shortener, http-retry |
| A package's own modules, `import lib/inflect` (D0037) | string-ext |
| `pub` visibility | bank-transfer, inventory |
| `///` doc comments | every program except hello, grep-lite and word-count |
| Doc comment examples run as tests (D0040) | list-props, lib/inflect |

### Values and types

| Feature | Used by |
| --- | --- |
| Variant types (ADTs) | calc, json-pretty, shapes, bank-transfer, frame-parser, todo-cli, inventory, kv-store, traffic-light, url-shortener, http-retry |
| Variant fields with labels (D0007) | calc, shapes, bank-transfer, frame-parser, inventory |
| Nominal records, record literals, field punning | calc, bank-transfer, config-loader, log-analyzer, markdown-lite, frame-parser, game-of-life, todo-cli, inventory, traffic-light, chat-room, http-retry |
| Record update `{ ..r, f: v }` | calc, bank-transfer, config-loader, inventory, firefly-jar |
| Tuples | every program except hello, json-pretty, shapes, inventory, rate-limiter, kv-store, traffic-light, plugin-sandbox, http-retry and zlib-crc |
| The unit type `()` | bank-transfer, todo-cli, inventory |
| `derive(...)` with built-in derives | csv-to-json (`Json`), game-of-life (`Eq`), inventory (`Show`, `Json`), traffic-light, url-shortener (`IntoResponse`, D0050) |
| User-defined derives, `derive P for T` and `comptime for` (D0034) | inventory (`Row`) |
| `opaque type` (D0023) | bank-transfer, config-loader, url-shortener |
| Exhaustive `match` | calc, json-pretty, shapes, bank-transfer, markdown-lite, frame-parser, todo-cli, inventory, kv-store, traffic-light, plugin-sandbox, url-shortener, http-retry |
| Catch-all lint on your own types (D0019) | test |
| `T?` and `Option` | calc, shapes, bank-transfer, log-analyzer, markdown-lite, frame-parser, game-of-life, todo-cli, inventory |
| `Result` and `?` | calc, bank-transfer, config-loader, todo-cli, inventory |
| `?` on an `Option` | log-analyzer, inventory |
| `?.`, flattening an option result | game-of-life, todo-cli |
| `??` | csv-to-json, log-analyzer, markdown-lite, frame-parser, game-of-life, todo-cli |
| `let ... else` | bank-transfer, config-loader, log-analyzer, frame-parser, todo-cli, inventory, string-ext, kv-store, traffic-light, chat-room, url-shortener |
| `if let` | calc, shapes, frame-parser, game-of-life |
| `if` as an expression | config-loader, log-analyzer, markdown-lite, game-of-life, todo-cli |
| Postfix guards (D0008) | calc, json-pretty, bank-transfer, config-loader, frame-parser, game-of-life, todo-cli, inventory, string-ext, list-props, job-queue, traffic-light, chat-room, plugin-sandbox, http-retry |
| A jump as a whole match arm (D0015) | calc, todo-cli, http-retry |
| `return` inside a block leaves the block (D0036) | kv-store |
| Irrefutable patterns in `let`, `for` and block parameters (D0016) | every program except hello and shapes |
| Constructors qualified by module (D0014) | json-pretty, csv-to-json |
| Protocols, `impl`, default methods | shapes, inventory |
| A protocol of messages, `Ref[Protocol]` (D0041) | rate-limiter, chat-room |
| `impl` of a built-in protocol (`Show`) | shapes, bank-transfer, config-loader, game-of-life |
| Generics with constraints `[T: Ord]` | shapes, inventory, list-props |
| Operators from protocols, `Self`, protocol parameters (D0044, D0045) | bank-transfer (`Add`, `Multiply[Int]`) |
| Function types `(T) -> K` | shapes |
| Coherence (impl only in the protocol's or type's package) | test |

### Functions

| Feature | Used by |
| --- | --- |
| Labeled arguments, labels in identity (D0007) | every program except hello and grep-lite |
| Dropping a label that matches the argument's name (D0046) | frame-parser, todo-cli, list-props, kv-store, chat-room, plugin-sandbox, url-shortener, http-retry |
| `_` to unlabel a later parameter | log-analyzer, lib/inflect |
| Methods through `self`, `fn T.name` (D0013) | calc, bank-transfer, markdown-lite, game-of-life, todo-cli, inventory |
| `var self` methods, called on a place (D0029) | csv-to-json, markdown-lite, game-of-life, todo-cli, inventory, list-props, kv-store, chat-room, plugin-sandbox |
| A copying method named as a participle (D0029) | frame-parser (`appended`), inventory (`repriced`) |
| Static functions `fn T.name` without `self` | bank-transfer, config-loader, game-of-life, url-shortener |
| Trailing blocks | every program except hello, grep-lite, traffic-light and url-shortener |
| A trailing block filling a labeled parameter | markdown-lite (`replace(matches:with:)`) |
| Blocks as closures, capturing values (D0011, D0043) | every program except hello and traffic-light |
| `it` (D0009) | every program except hello, word-count, config-loader, rate-limiter, traffic-light, chat-room, url-shortener and http-retry |
| A block that ignores its argument (D0026) | config-loader |
| Pipe `\|>` into a function (D0025) | calc, bank-transfer, csv-to-json, log-analyzer, job-queue, url-shortener |
| Pipe into a call, `x \|> f(y)` (D0025) | log-analyzer |
| Functions and constructors as values | calc, json-pretty, csv-to-json, log-analyzer, todo-cli, string-ext, job-queue |
| `extend` blocks, scoped by import (D0038) | string-ext, lib/inflect |

### Mutable value semantics and loops

| Feature | Used by |
| --- | --- |
| `let` and `var` | every program |
| Index assignment on a `var` (`counts[w] = n`) | word-count, bank-transfer, inventory |
| Assignment through fields and indexes (`self.items[i].done = true`, D0029) | markdown-lite, todo-cli, inventory, plugin-sandbox |
| Compound assignment (`+=`, `-=`, `*=`) | grep-lite, game-of-life, inventory, rate-limiter, kv-store, job-queue, traffic-light, http-retry |
| A `let` copy unaffected by later `var` updates | word-count |
| `for pattern in expr` (D0020) | every program except hello, json-pretty, log-analyzer and url-shortener |
| `continue` | calc, config-loader, frame-parser, game-of-life, inventory |
| `break` | game-of-life, job-queue |
| Self tail recursion as a loop (D0020) | calc, frame-parser |
| Ranges `a..<b` and `a..=b` (D0032) | game-of-life, lib/inflect, list-props, rate-limiter, job-queue, http-retry |

### Text and binaries

| Feature | Used by |
| --- | --- |
| String interpolation calling `show` (D0017) | every program |
| Nested strings inside interpolation | json-pretty, log-analyzer, markdown-lite, todo-cli |
| Escapes in strings | hello, json-pretty, csv-to-json, markdown-lite, frame-parser |
| Triple-quoted strings | markdown-lite |
| Raw strings `r"..."` | markdown-lite |
| Regex literals | every program except hello, json-pretty, shapes, frame-parser, game-of-life, list-props, job-queue, chat-room, http-retry, zlib-crc and firefly-jar |
| `=~` | grep-lite, config-loader |
| Named captures as typed fields | grep-lite, bank-transfer, config-loader, log-analyzer, markdown-lite, todo-cli |
| Optional captures typed `String?` | csv-to-json, todo-cli |
| Regex patterns in `match` | calc, csv-to-json, markdown-lite, inventory, rate-limiter, kv-store, lib/inflect |
| Regex patterns binding captures | markdown-lite, inventory, rate-limiter, kv-store, traffic-light, plugin-sandbox, url-shortener |
| No `Char` type (D0018) | json-pretty, game-of-life |
| Built-in sigils `~d`, `~u`, `~v` | config-loader |
| User-defined sigils (D0024) | config-loader |
| Binary patterns and literals `<<...>>` (D0030) | frame-parser, zlib-crc |
| Sized integers and `Bytes` | frame-parser, zlib-crc, firefly-jar |

### Numbers and collections

| Feature | Used by |
| --- | --- |
| `Int` | hello, calc, log-analyzer |
| Integer literals typed by context (D0031) | frame-parser |
| Overflow crashes the process | kv-store (the store's actor), test |
| `Float` | json-pretty, shapes, csv-to-json, frame-parser |
| `Decimal` literals `19.99d` | bank-transfer, inventory |
| `BigInt` | plugin-sandbox (inside a plugin, in `plugin-sandbox.in`) |
| Durations `250ms` | rate-limiter, traffic-light, http-retry |
| `Instant` and `Duration` arithmetic (D0042) | rate-limiter, traffic-light, http-retry |
| `**` and `pi` (D0059) | shapes |
| List literals `[a, b]` | shapes, bank-transfer, config-loader, markdown-lite, frame-parser, game-of-life, inventory |
| Indexing `xs[i]` | csv-to-json, todo-cli, chat-room, plugin-sandbox |
| Map literals `%{ k => v }` | word-count (`%{}`), log-analyzer, inventory, kv-store, chat-room, url-shortener |
| Maps keep insertion order | json-pretty, bank-transfer, log-analyzer, inventory |

### Actors

| Feature | Used by |
| --- | --- |
| `actor` with header parameters and `state` (D0041) | rate-limiter, kv-store, job-queue, traffic-light, chat-room, url-shortener, http-retry |
| `on` handlers; private `fn` inside an actor | rate-limiter, kv-store, job-queue, traffic-light, chat-room |
| `spawn`, `Ref[T]` | rate-limiter, kv-store, job-queue, traffic-light, chat-room, url-shortener, http-retry |
| A call to a handler without a result (D0148) | rate-limiter, chat-room |
| `send` (D0010) | rate-limiter, chat-room |
| `try` returning `Result[T, CallError]` | kv-store |
| `async` and `Task.await_all` | job-queue |
| `within`, a call's limit (D0152) | job-queue |
| Message protocols, `Ref[Protocol]` | rate-limiter, chat-room |
| A panic crashes only its actor | kv-store, chat-room |
| Supervisors, links and monitors (D0047) | chat-room |
| `on upgrade`, an actor's `State` type (D0053) | traffic-light |

### Capabilities and tooling

| Feature | Used by |
| --- | --- |
| `env.fs`, attenuation (`dir`, `read_only`) | todo-cli |
| `env.args` (D0035) | todo-cli |
| The `Clock` capability | rate-limiter and traffic-light (from a `ManualClock`), http-retry (`env.clock`) |
| `env.random` | url-shortener |
| `env.net`, `only(hosts:)` | url-shortener, http-retry |
| `env.vars` | http-retry |
| `comptime` functions (D0033) | config-loader (a sigil), inventory |
| `test` blocks, `forall`, `assert` (D0039) | list-props, chat-room |
| `simulate` and seeds (D0048) | chat-room |
| `Mori.eval` with granted capabilities (D0049) | plugin-sandbox |
| `todo` holes | traffic-light |
| `dbg(value)` | calc |
| `panic` | inventory (inside `comptime`), kv-store |
| `unsafe`, `extern "C"`, raw pointers (D0054) | zlib-crc, firefly-jar |
| C structs passed by value, `CFloat`, and C names bound with `= "..."` (D0118, D0119) | firefly-jar |

Every row now has a program. `env.os` was cut at the gate (D0051).

## Programs for the library

D0169's ten programs were written before the functions they call, as a program that needed them
would be. They use no language feature that the 27 do not.

| Program | What it is for |
| --- | --- |
| guessing-game | `Stdio.write` and `read_line`, `Random.seeded`, `Random.int`, input that ends early |
| log-filter | a `Stream` with `filter_map` and `filter`, `Stdio.print_error` |
| tree-walk | `Dir.list`, `EntryKind`, `read_bytes`, a read-only walk |
| find-duplicates | `Dir.list`, files compared as `Bytes`, `group_by` twice |
| journal | `Dir.append`, a file of JSON lines, a write cut short |
| bmp-image | `write(_:bytes:)`, little-endian segments, `sin`, `cos`, `round` and `to_int` |
| text-diff | two files or standard input, lists of lists, `reversed` |
| stats-report | `sorted()`, `pad_left`, `floor`, `ceil` and `sqrt` on `Float`, `Stream.enumerate` |
| forest-fire | `Random.float` from a seed, a grid made anew each step |
| notes-service | tokens from `env.random`, `Request.header`, `Client.with_header`, an opaque `Token` |

## Library surface

These are the library names the corpus calls, so the M7 prelude and `std` modules know what
to provide. Each entry names its first user.

The slice methods listed below clamp their count to the interval from zero through the
input length. Strings count Unicode scalar values, lists count elements and `Bytes`
counts bytes.

### Script scope and `Env`

- `print(text: String)` writes a line to standard output. It takes a `String` only; use
  interpolation for other values. (hello)
- `stdin.lines() -> Stream[String]` gives the lines of standard input as they arrive, without a
  final empty line (D0169). (word-count)
- `Stream[T]` has `next() -> T?`, `map`, `filter`, `filter_map` and `enumerate`, which give another
  stream, and `to_list()`, which reads to the end. Each value is given once. (grep-lite)
- `stdin.read_line() -> String?` reads one line, and gives `None` at the end. (guessing-game)
- `stdin.read_all() -> String` reads the rest of standard input. (json-pretty)
- `write(_ text: String)` prints with no newline, and `print_error(_ text: String)` writes a line
  to standard error (D0169). What was printed is sent before the program waits. (guessing-game,
  log-filter)
- In a module, `env.stdio` provides the same: `env.stdio.print(...)`, `env.stdio.lines()` and
  `env.stdio.read_all()`. (bank-transfer)
- `env.args: List[String]`, the command-line arguments after the program's path (D0035).
  (todo-cli)
- `dbg(_ value: T) -> T` for `T: Show` writes `[FILE:LINE] EXPR = VALUE` to standard error,
  as Rust's `dbg!` does, and returns `value`. It needs no capability. (calc)

### std/fs

- `env.fs.dir(_ path: String) -> Dir` returns a handle that reaches only that directory and
  what is under it. Nothing is touched until it is used. (todo-cli)
- `Dir.read_only() -> Dir[Read]` returns a handle that can read but not write. A `Dir`, short
  for `Dir[ReadWrite]`, can do both, and neither converts to the other (D0063).
- `read(_ name: String) -> Result[String, FsError]` on both, and on `Dir` only
  `write(_ name: String, text: String) -> Result[(), FsError]` and
  `create() -> Result[(), FsError]`, which creates the directory and any missing parents. A
  name that leads outside the directory, through `..`, an absolute path or a symlink
  (D0164), fails with `Outside`.
- `read_bytes(_ name: String) -> Result[Bytes, FsError]` and `list(_ name: String) ->
  Result[List[Entry], FsError]` on both, and on `Dir` only `write(_ name: String, bytes: Bytes)` and
  `append(_ name: String, text: String)` (D0169). An `Entry` has a `name` and a `kind`, an
  `EntryKind`: `File`, `Directory`, `Symlink` or `Other`. Entries are sorted by name.
  (tree-walk, journal, bmp-image)
- `FsError` has `NotFound(String)`, `Outside(String, dir: String)` and
  `Failed(String, why: String)` for any other failure (D0161), and shows `Outside` as
  `../secrets.txt is outside todo-data`.
- `std/fs` exports `Dir`, `Read`, `ReadWrite`, `Entry`, and `EntryKind` and `FsError` with their
  constructors.
- A corpus program runs in an empty temporary directory (`examples/README.md`).

### String

- `length() -> Int` counts Unicode scalar values. (hello)
- `lower()`, `trim()`, `trim_end()`, `is_empty()`, `capitalized()`. Case conversion affects
  ASCII letters only. `capitalized()` uppercases just the first scalar if it is an ASCII
  letter. (word-count, calc, inventory, lib/inflect)
- `take(_ count: Int)` and `drop_last(_ count: Int)`, counting scalar values. (string-ext,
  lib/inflect)
- `to_duration() -> Duration?` reads a duration literal such as `2500ms`. (rate-limiter)
- `ends_with(_ suffix: String) -> Bool`. (chat-room)
- `repeat(_ times: Int) -> String` returns the empty string for zero or negative counts.
  (json-pretty)
- `pad_right(_ width: Int) -> String` adds spaces up to `width` scalar values.
  (bank-transfer)
- `replace(_ target: String, with: String) -> String` replaces non-overlapping occurrences
  from left to right. An empty target leaves the text unchanged. (csv-to-json)
- `chars() -> List[String]`, one string per Unicode scalar value (D0018). (json-pretty)
- `split(_ separator: String) -> List[String]` keeps empty pieces. `split("")` gives the
  same result as `chars()`. `lines() -> List[String]` splits at newlines, without a
  final empty line.
  (markdown-lite, todo-cli)
- `strip_suffix(_ suffix: String) -> String?`, `None` when the text does not end with it.
  (markdown-lite)
- `replace(matches pattern: Regex, with: (Match) -> String) -> String` replaces every
  non-overlapping match, left to right, with what the block returns for it. The block's
  argument has the regex's typed fields. (markdown-lite)
- `String.from_utf8(_ bytes: Bytes) -> String?` and `to_utf8() -> Bytes`. (frame-parser,
  zlib-crc)
  `String.from_utf8(replacing: Bytes) -> String` gives U+FFFD for each bad part (D0170).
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
- A match starts and ends between scalar values, and an empty match steps on by one scalar
  value. `\w` is `[A-Za-z0-9_]`, `\b` judges the characters beside it by `\w`, and the `i`
  flag folds ASCII letters only (D0102).

### List

- `length()`, `is_empty()`, `get(_ index: Int) -> T?`, `take(_ count: Int)`,
  `drop(_ count: Int)`. `get` returns `None` for any index out of range, negative ones
  included, and `xs[i]` crashes there. (grep-lite, calc, word-count, csv-to-json,
  game-of-life)
- `map`, `filter`, `filter_map`, `count`, and `sorted_by` (stable, by a key that implements
  `Ord`). (calc, grep-lite, word-count, log-analyzer, inventory)
- `append(_ item: T)` is a `var self` method that adds to the end; `appended(_ item: T) ->
  List[T]` returns a longer copy (D0029). (csv-to-json, frame-parser)
- `remove(at index: Int) -> T` is a `var self` method that takes an element out and returns
  it; it crashes when `index` is out of range. (todo-cli)
- `fold(_ initial: A, _ step: (A, T) -> A) -> A`. (frame-parser)
- `all(_ test: (T) -> Bool) -> Bool`, `last() -> T?`, `drop_last(_ count: Int)`,
  `reversed()`, and `contains(_ item: T) -> Bool` for `T: Eq`. (list-props, lib/inflect)
- `flatten()` on `List[List[T]]`. (list-props)
- `index_of(_ item: T) -> Int?` for `T: Eq`, the first position. (game-of-life)
- `enumerate() -> List[(Int, T)]`, counting from 0. (grep-lite)
- `zip(_ other: List[U]) -> List[(T, U)]`, as long as the shorter list. (csv-to-json)
- `group_by(_ key: (T) -> K) -> Map[K, List[T]]` for `K: Eq` keeps groups in first-seen
  order and elements in input order. Each group uses the last equal key. (log-analyzer)
- `sum()` on lists of `Int`, `Float` and `Decimal`; `max() -> T?` for `T: Ord`. (shapes,
  log-analyzer, inventory)
- `join(_ separator: String) -> String` on `List[String]`. (json-pretty)

### Map

- `get(_ key: K) -> V?` and `get(_ key: K, default: V) -> V`. (word-count)
- `entries() -> List[(K, V)]` and `values() -> List[V]` in insertion order, and `length()`.
  (word-count, json-pretty, bank-transfer)
- `Map.from_list(_ pairs: List[(K, V)]) -> Map[K, V]`, whose `K` needs `Eq` (D0154). As with index assignment, an entry
  keeps its first position and takes the last key and value. For example, inserting
  `1.0d` then `1.00d` leaves one key, shown as `1.00`. (bank-transfer)
- `contains_key(_ key: K) -> Bool`. (inventory)
- `keys() -> List[K]` in insertion order. (chat-room)
- `remove(_ key: K) -> V?` is a `var self` method that returns the value it removed.
  (kv-store)
- Reading `m[k]` crashes when `k` is missing, as a list index does, so `m[k].count += 1`
  needs the key to exist. Assigning `m[k] = v` adds a missing key at the end. (inventory)

### Option and Result

- `Option.map`, `Option.ok_or(_ error: E) -> Result[T, E]`. (calc)
- `Result.map_err`. (bank-transfer)
- `Result.all(_ results: List[Result[T, E]]) -> Result[List[T], E]`, the first error if any.
  (calc)

### Numbers and tuples

- `Int` division `/` truncates toward zero; dividing by zero crashes. (calc)
- `x ** n` returns the base's type and takes an `Int` exponent. Decimal powers keep
  the places of repeated multiplication. Only Float permits negative powers.
  See [Numbers and collections](design.md#numbers-and-collections) for bounds.
- `Float`: `sqrt()`, `to_fixed(_ places: Int) -> String` (rounding the exact binary value
  to nearest, ties to even), and the constant `pi` (D0059). Comparisons are IEEE
  754's, and sorting puts every NaN last, so it never fails (D0173). (shapes)
- `Decimal`: exact `+` and `-`, comparison, `places() -> Int` (digits after the point, as
  written), and `to_fixed(_ places: Int) -> String`. (bank-transfer)
- `Decimal` also has exact `*` and `sum()`, and shows with its places as written:
  `59.00d` shows as `59.00`. `Int.to_decimal() -> Decimal`. (inventory)
- Sized integers `Int8` to `UInt64` show in decimal and convert with `to_int()` and
  `to_float()`. Their arithmetic is overflow-checked; `wrapping_add(_ other: Self) -> Self`
  wraps instead. (frame-parser)
- `Int` and the sized integers also have `wrapping_sub`, `wrapping_mul`, `bit_and`, `bit_or`
  and `bit_xor`, which take another of the same type, `bit_not()`, and
  `shl(_ count: Int)` and `shr(_ count: Int)`. `UInt8.from(_ n: Int)`, and so for each sized
  type, crashes when `n` does not fit (D0129).
- Tuples implement `Ord` lexicographically, so they work as sort keys. (word-count)
- A `Range` (D0032) supports `for` and `contains(_ n: Int) -> Bool`. Its `map`, `filter`
  and `to_list` methods return lists. (game-of-life, lib/inflect) Its `fold` visits the
  numbers in order without building a list. (plugin-sandbox)
- `min(_ a: T, _ b: T) -> T` and `max` for `T: Ord` are prelude functions. (rate-limiter)
- `BigInt` has the arithmetic operators (D0045) and shows in decimal. An integer literal
  becomes a `BigInt` when the context asks for one (D0031), and
  `Int.to_big_int() -> BigInt` converts. (plugin-sandbox)

### Time

- `Instant`, `Duration` and their operators are described in D0042. (rate-limiter)
- A `Clock` capability has `now() -> Instant` and `sleep(for: Duration)`, which returns
  once the clock has moved that far. (rate-limiter, http-retry)
- `std/time` exports `ManualClock`, an actor whose time moves only when told, so a run is
  repeatable. `spawn ManualClock()` starts at a fixed instant; its handlers are
  `now() -> Instant`, `advance(by: Duration) -> Instant` and `clock() -> Clock`, a `Clock`
  that reads it. Making one needs no capability, because it grants none. (rate-limiter)

### Actors

- `CallError` and `Task` are described in D0041. (kv-store, job-queue)
- `Task.await_all(_ tasks: List[Task[T]]) -> List[T]`, in the tasks' order. (job-queue)
- `Actor`, `link`, `monitor`, `demonitor`, `Monitor`, `ExitReason` and the `down` handler
  are described in D0047. (chat-room)
- `std/supervisor` exports `Supervisor`, whose `start(strategy:children:)` and
  `restarts() -> Int` D0047 describes, and the strategies `OneForOne`, `OneForAll` and
  `RestForOne`. (chat-room)
- `simulate(runs:)` and `Sim`, with `clock` and `settle()`, are described in D0048.
  (chat-room)

### Sandboxed evaluation

- `Mori.eval`, `Grant`, `Budget`, `EvalError`, `Diagnostic` and `Limit` are described in
  D0049, and how a plugin is checked, run and budgeted in D0085. (plugin-sandbox)
- A crash inside a plugin reads `index 4 is out of bounds for a list of length 4` for a bad
  list index. (plugin-sandbox)

### Bytes

- `Bytes.from_hex(_ text: String) -> Bytes?` reads two hex digits per byte, in either case,
  with optional whitespace between bytes. (frame-parser)
- `to_hex() -> String`, lowercase with no separators; `length()`, `is_empty()`,
  `take(_ count: Int) -> Bytes`, and `to_list() -> List[UInt8]`. (frame-parser)
- `ptr() -> Ptr[UInt8]` gives C the bytes' address, and keeps them while the pointer lives
  (D0104). The C integer types are as wide as the platform's, and convert with `from` and
  `to_int()` (D0054). (zlib-crc)

### Built-in derives

- `Eq` compares field by field. (game-of-life)
- `Show` writes the value as the code that builds it, labels as at construction (D0007):
  `Ship("TEA-01", count: 9)` or `Point { x: 1, y: 2 }`. `String` fields are quoted, with
  escapes; every other field uses its own `show`. (inventory)
- `ToJson` and `FromJson`, and `Json` for both, are described under std/json. (csv-to-json,
  url-shortener)
- On a variant type with no fields, `Show` writes the constructor's name: `FlashingRed`.
  (traffic-light)
- `IntoResponse` is described in D0050. (url-shortener)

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
- `json.encode[T: ToJson](_ value: T) -> String`, compact, with record fields in declaration
  order and strings written as UTF-8. A `Decimal` is a JSON number with its places as
  written. (csv-to-json, inventory) A tuple is an array of its elements, in order, and `()`
  is `[]`; decoding one checks the array's length first. A map is an object whose members
  its keys name, in the map's order; its keys must be `JsonKey`, which `String` and the
  integer types are, an integer key named by its digits (D0076). Decoding fails when two
  member names spell one key, as `"1"` and `"01"` do, naming both (D0090).
- `json.from_value[T: FromJson](_ value: Value) -> Result[T, Error]`. It checks record fields in
  declaration order and reports the first problem as `year: expected an integer, found a
  string` or `year: missing`. A `Float` field accepts an integer; unknown fields are
  ignored. (csv-to-json)
- `json.Error` implements `Show`. (json-pretty) `json.invalid(_ message: String) -> Error` makes
  one, for a `from_json` that checks more than a value's shape, and the error still says where
  the value was: `email: not an email address` (D0153).
- `protocol ToJson { fn to_json(self) -> json.Value }` and
  `protocol FromJson { fn from_json(_ value: json.Value) -> Result[Self, json.Error] }` are the
  two directions, and `Json` names both, in `derive(...)` and as a bound. Any type may have an
  `impl` of either. An opaque type derives only `ToJson` (E0127), whose form is its value's
  (D0153). (url-shortener)
- `json.decode[T: FromJson](_ text: String) -> Result[T, Error]` parses, then converts as
  `from_value` does. (url-shortener) It keeps each number's digits until it knows the type,
  so a `Decimal` keeps its places, a `BigInt` every digit, and a `UInt64` its whole range;
  `from_value` of what `parse` made gets its `Int` or `Float`. A `from_json` that `decode` calls
  sees a number as the same `Int` or `Float`, and its digits are still there when it passes the
  value on to `from_value` (D0153). A `Decimal`'s exponent moves
  its point, every digit kept, so `1.5e2` is `150` and `1e-9` is `0.000000001`, and fails
  beyond 1,000 places (D0090). A sized integer that does not fit fails with
  `expected UInt8, found a number outside it`.

### Other capabilities

- `env.vars.get(_ name: String) -> String?` reads an environment variable. (http-retry)
- `Net.only(hosts: List[String]) -> Net` narrows a `Net` to those hosts. (url-shortener,
  http-retry)
- `env.random` is a `Random`. `std/random` exports `Random` and the alphabet `UrlSafe`, and
  `rng.string(length: Int, from: Alphabet) -> String` draws from it. (url-shortener)
- `UrlError` shows its reason: "`forest` has no scheme". (url-shortener)

### std/http

D0050 explains why the corpus needs these, and D0092 how they run over local sockets;
Phase 4 designs the full module.

- `Server.start(_ net: Net, port: Int, handler: (Request) -> Response)
  -> Result[Server, Error]` serves on `localhost` in the background, with each request in
  its own process; port 0 asks the system for a free one, and `net` must reach `localhost`.
  `server.port() -> Int` and `server.stop()`.
  `Server.listen` takes the same arguments and serves until the program ends.
  (url-shortener, http-retry)
- `Client.new(_ net: Net) -> Client`. `client.get(_ url: String) -> Result[Response, Error]`
  and `client.get(_ url: String, timeout: Duration)`; `client.post(_ url: String, json:
  Map[String, String])` and `client.post(_ url: String, body: String)`, and since D0170
  `client.post(_ url: String, bytes: Bytes)`. A client does not follow redirects. (url-shortener, http-retry)
- A `Request` has `method` (`Get`, `Post` and the rest), `path`, `body: Bytes` with
  `body_text() -> String` (D0170), and since D0169 `headers` as a `Response` has them.
  (url-shortener)
- A `Response` has `status: Status`, `headers: List[(String, String)]`, `body: Bytes` with
  `body_text() -> String` (D0170), and
  `header(_ name: String) -> String?`, which finds a header in any case. A `Status` has
  `code: Int` and shows as `404 Not Found`. (url-shortener, http-retry)
- `Response.created(json:)`, `Response.redirect(_ url: Url)`, `Response.not_found()`,
  `Response.text(_ body: String)` and `Response.text(_ body: String, status: Int)`, and
  `Response.from_result(_ result: Result[Response, E])` for an `E: IntoResponse`.
  (url-shortener, http-retry)
- `http.Error` is `TimedOut(Duration)`, `NotAllowed(String)` (D0050) or `Failed(String)`
  for any other failure (D0092). (http-retry)
