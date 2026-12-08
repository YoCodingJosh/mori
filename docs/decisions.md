# Mori Decision Records

Each record settles one question the design or plan left open. Records are numbered
in order and never renumbered. A later record can supersede an earlier one, and the
earlier record then names it.

Use this shape:

```
## D0001 · Short title

- **Status:** accepted, superseded by D00NN, or proposed (awaiting Josh)
- **Context:** what forced the question, with the program or code that hit it
- **Decision:** the rule, stated so a parser or checker could follow it
- **Consequences:** what it costs, and what it rules out
```

D0001 to D0010 record the parsing rules from the grammar table in `PLAN.md`, which follow
Swift, Go and Rust. From D0011 on, each record comes from a corpus program that needed it.

## D0001 · Where a statement ends

- **Status:** accepted (plan default)
- **Context:** `let total = orders` with `.sum()` on the next line could be one statement or two.
- **Decision:** A newline ends a statement, except inside parentheses, square brackets and
  the braces of a record or map literal; after a binary operator or a comma; and before a
  line whose first token is `.`, `?.`, `??` or `|>`. Indentation never matters. The lexer
  marks each token that follows a newline, and the parser applies this rule.
- **Consequences:** A statement cannot begin with `.`, `?.`, `??` or `|>`, since such a line
  continues the one before it.

## D0002 · Regex or division

- **Status:** accepted (plan default)
- **Context:** `a / b` divides, and `/^GET/ -> serve()` in a match arm is a regex.
- **Decision:** `/` starts a regex literal only where an expression or pattern can begin;
  everywhere else it divides. The parser tells the lexer which it expects.
- **Consequences:** The lexer cannot run ahead of the parser on `/`.

## D0003 · Blocks in control-flow heads

- **Status:** accepted (plan default)
- **Context:** In `for x in xs.filter { it > 1 } { ... }`, either brace could open the body.
- **Decision:** The heads of `if`, `for` and `match` contain no trailing blocks and no record
  literals, so the first `{` at the head's top level opens the body. Parentheses lift the
  restriction: `for line in lines.filter({ it =~ /ERROR/ }) { ... }`.
- **Consequences:** A block argument in a head needs parentheses, as in grep-lite.

## D0004 · What a brace starts

- **Status:** accepted (plan default); D0011 says what a block is
- **Context:** `Frame { version, body }`, `{ ..user, name: "Ada" }` and `xs.map { u -> u.name }`
  all open with a brace.
- **Decision:** After a callee on the same line, `{` starts a trailing block. `Name {` and
  `module.Name {` construct a record, `{ ..` updates one, and `{ field:` builds one typed
  from context. Any other `{` in expression position starts a block.
- **Consequences:** A record literal always shows its type name, an update or a labeled
  first field, so a block can never be mistaken for one.

## D0005 · Generics or indexing

- **Status:** accepted (plan default)
- **Context:** `json.decode[NewLink](body)` applies a type, and `handlers[0](req)` indexes.
- **Decision:** The parser reads `e[...]` as one index-or-apply node. The resolver decides
  which it is from what `e` names, as Go does.
- **Consequences:** The parser needs no type information; the resolver must handle both.

## D0006 · `<<` and `>>`

- **Status:** accepted (plan default)
- **Context:** `<<0xCA, len: u16be>>` is a binary literal or pattern.
- **Decision:** `<<` and `>>` delimit binary literals and patterns only. There are no shift
  operators; shifts are methods such as `x.shl(3)`.
- **Consequences:** `a >> b` is a syntax error with a fix suggesting `a.shr(b)`.

## D0007 · Labels

- **Status:** accepted (plan default)
- **Context:** `transfer(50.00d, from: a, to: b)`, `Response.created(json: body)` and the
  design's `min(capacity, tokens + earned)` label their arguments differently.
- **Decision:** A parameter is written `[label] name: Type`. The first parameter is
  unlabeled unless it declares a label (`json body: Json`); every later parameter is labeled
  with its own name unless it declares another label (`from source: Account`) or `_`
  (`_ b: Int`). `self` does not count, so in a method the first parameter after `self` is
  the unlabeled one. A function's identity includes its labels: `transfer(_:from:to:)` and
  `transfer(_:to:)` are different functions. A variant's fields follow the same rule when
  it is constructed (`BadChar(text, at: column)`), and patterns are positional
  (`BadChar(text, column)`).
- **Consequences:** Calls read like the design's examples, and overloading by label is
  allowed while overloading by type is not.

## D0008 · Postfix guards

- **Status:** accepted (plan default)
- **Context:** `return false if tokens == 0` puts the condition last.
- **Decision:** `if` after a complete `return`, `break`, `continue` or `panic` statement on
  the same line makes it a guard. No other statement takes a postfix `if`. After `return`,
  an `if` always starts a guard, so returning an `if` expression needs parentheses.
- **Consequences:** A condition can hide at the end of a line only in front of a jump.

## D0009 · Implicit `it`

- **Status:** accepted (plan default)
- **Context:** `xs.map { it * 2 }` names its parameter `it`.
- **Decision:** `it` names the parameter of a block that declares no parameters. A block
  that uses `it` may not contain another block that uses `it`.
- **Consequences:** The error for nested `it` comes with a fix that names the outer
  parameter.

## D0010 · `send`

- **Status:** accepted (plan default)
- **Context:** `limiter.try_acquire()` is a call because its handler returns a value.
- **Decision:** `send` before a message makes it a cast whatever the handler returns, and
  any reply is discarded.
- **Consequences:** Cast or call is visible at the send site even when the handler type is not.

## D0011 · A block is a closure

- **Status:** proposed (awaiting Josh)
- **Context:** D0004 calls any other `{` "a block expression", and the design passes
  `{ it =~ /ERROR|FATAL/ }` to `filter` as an ordinary argument, so that block cannot run on
  the spot. calc's match arms, such as `Some(Open) -> { ... }`, need braces that do run on
  the spot.
- **Decision:** In expression position, a block is a closure, as in Ruby, Smalltalk and
  Swift: `{ body }`, `{ x -> body }` or `{ x, y -> body }`. The bodies of functions, `if`,
  `else`, `for` and match arms are statement bodies, not expressions. A match arm whose
  body starts with `{` takes the brace as a statement body; an arm that returns a closure
  wraps it in parentheses.
- **Consequences:** `{` has one meaning in expression position. There is no Rust-style
  `let x = { ...; value }`; `if`, `match` or a helper function does that job.

## D0012 · Script structure

- **Status:** proposed (awaiting Josh)
- **Context:** calc and json-pretty define types and functions, and their script statements
  call functions defined further down. json-pretty wanted a top-level `let width = 60` that
  its functions could read.
- **Decision:** A script mixes items (`import`, `type`, `fn`) and statements in any order.
  Items are visible throughout the file, and statements run top to bottom. Functions see
  items only, never the script's top-level `let` and `var` bindings. A `#!` first line is
  ignored.
- **Consequences:** Item order never matters, and a function's inputs are its parameters
  and other items. A value several functions share becomes a function (`fits` in
  json-pretty) until module-level constants are settled.

## D0013 · Functions on your own types

- **Status:** accepted
- **Context:** The design defines `fn Code.generate(rng: Random) -> Code` at top level, calls
  functions whose first parameter is `self` with a dot, and uses `extend` to add methods to
  an existing type. calc needs `Parser.peek` and `Token.text`.
- **Decision:** In the module that defines type `T`, `fn T.name(...)` puts a function in T's
  namespace. With `self` as its first parameter it is a method, called `value.name(...)`;
  without, it is called `T.name(...)`. `extend` is only for types defined in another
  module.
- **Consequences:** One way to write methods on your own types. Seeing `extend` always means
  someone else's type.

## D0014 · Constructors belong to their module

- **Status:** accepted
- **Context:** json-pretty matches on `json.Value` from `std/json`, and calc defines four
  variant types in one script.
- **Decision:** A variant constructor is a name in its module, like a type or function. Two
  types in one module cannot share a constructor name. Outside its module, a constructor is
  qualified with the module (`json.Null`) or imported by name
  (`import std/json.{Value, Null}`). `Some`, `None`, `Ok` and `Err` come from the prelude.
- **Consequences:** The resolver binds every constructor without types. Patterns over
  imported types carry a qualifier on every arm, or a longer import list (D0022).

## D0015 · Jumps are expressions

- **Status:** proposed (awaiting Josh)
- **Context:** calc's `more_sum` returns from inside a match arm: `_ -> return Ok((left, p))`.
- **Decision:** `return`, `break` and `continue` may appear wherever an expression may. They
  never produce a value, so they fit any expected type. A postfix guard (D0008) applies
  only when the jump is a whole statement.
- **Consequences:** No `Never` type appears in source. The checker gives a jump a fresh type
  variable, as OCaml types `raise`.

## D0016 · Irrefutable patterns bind names

- **Status:** proposed (awaiting Josh)
- **Context:** grep-lite iterates `lines.enumerate()` as `(index, line)`, word-count sorts
  map entries with `{ (word, count) -> (-count, word) }`, and calc binds
  `let (left, rest) = parse_product(p)?`.
- **Decision:** `let`, `var`, `for` and block parameters bind patterns that cannot fail:
  names, `_`, tuples, record patterns, and constructor patterns of a type with exactly one
  constructor (`let Money(amount) = self`), each made of these. A pattern that can fail belongs in
  `match`, `if let` or `let ... else`. Function parameters stay plain names, because they
  also carry labels.
- **Consequences:** The checker reports a refutable pattern in these positions, with a fix
  that rewrites it as `let ... else`.

## D0017 · Interpolation calls `show`

- **Status:** proposed (awaiting Josh)
- **Context:** Every batch-1 program interpolates Ints, Floats, Bools and strings.
- **Decision:** `"#{e}"` requires `e`'s type to implement `Show` and inserts `e.show()`.
  `String`'s `show` returns the string unchanged, and Float shows the shortest text that
  reads back as the same number (`4.5`, `2.0`).
- **Consequences:** Whether a derived `Show` quotes String fields is still open; the first
  program that prints a derived `Show` settles it.

## D0018 · No Char type

- **Status:** proposed (awaiting Josh)
- **Context:** json-pretty escapes a string one character at a time, and the design never
  mentions a character type.
- **Decision:** `String.chars()` returns `List[String]`, one string per Unicode scalar value.
  There is no `Char` type and no character literal; single characters are compared with
  string literals and regexes.
- **Consequences:** One fewer type and literal form. A one-character string costs more than
  a char would, which the native backend can optimize later.

## D0019 · The catch-all lint covers your own variant types

- **Status:** proposed (awaiting Josh)
- **Context:** The design warns on a `_` arm over your own types. calc's `more_sum` matches
  `Token?` with a `_` arm, and json-pretty matches `json.Value` and `String` with one.
- **Decision:** The lint fires when the last arm of a match is a catch-all (`_` or a bare
  name) and the scrutinee's type is a variant type defined in the current package. Matches
  over Option, Result, String, tuples and other packages' types are not linted, even when a
  nested pattern names your own constructors.
- **Consequences:** The rule is predictable, and the corpus stays warning-free. A `_` under
  `Some(...)` can still hide a new variant, as in calc's `more_sum`.

## D0020 · One loop form; recursion runs in constant stack

- **Status:** accepted
- **Context:** The design promises "one way to loop", and the only loop it shows is
  `for x in xs`. calc's parser loops until it runs out of operators, which has no collection
  to iterate.
- **Decision:** `for pattern in expr` is the only loop. A loop of unknown length is written
  as recursion, and a function's call to itself in tail position runs in constant stack
  space.
- **Consequences:** The M7 interpreter and the Phase 3 C backend must both turn self tail
  calls into jumps. Go's `for cond { }` is the alternative if recursion proves too awkward;
  see the batch-1 summary.

## D0021 · How the formatter aligns

- **Status:** accepted
- **Context:** The design lines up the `->` of match arms, and in two places the `=` of
  consecutive `let` statements. Batch 1 followed the first and not the second.
- **Decision:** The formatter aligns the `->` of consecutive match arms by padding their
  patterns. An arm whose body spans several lines aligns with the arms above it and ends the
  run, so the next arm starts a new one. Nothing else is aligned: not `let` or `var`
  statements, record fields or trailing comments.
- **Consequences:** Adding an arm can re-pad its neighbours, as gofmt's alignment does.
  Statement diffs stay one line long, because statements never align.

## D0022 · No leading-dot shorthand

- **Status:** accepted
- **Context:** The design wrote `Err(.bad_magic)`, `(.get, "/links")`, `from: .url_safe` and
  `strategy: .one_for_one`, which clash with its rule that constructors start with a
  capital letter. The alternatives were Swift's `.Name` shorthand, resolved from the
  expected type, and importing a type's constructors along with it.
- **Decision:** There is no leading-dot form. A constructor is written bare inside its
  module, and elsewhere qualified (`json.Null`) or imported by name
  (`import std/http.{Get, Post}`), as D0014 says. The design's examples now read
  `Err(BadMagic)`, `(Get, ...)`, `from: UrlSafe` and `strategy: supervisor.OneForOne`.
- **Consequences:** Every constructor has one spelling in a given scope, the resolver needs
  no types to bind it, and a reader can find where a name comes from in the import list.
  Matches over imported types are wordier than Swift's.

## D0023 · Opaque types are one-constructor types

- **Status:** proposed (awaiting Josh)
- **Context:** bank-transfer's `Money`, config-loader's `Port` and `Email`, and the design's
  `Code(raw)` all wrap another type and hide it.
- **Decision:** `opaque type T = R` declares a new nominal type with one constructor, `T`,
  which takes an `R`. Inside the declaring module, `T(r)` builds a value and the pattern
  `T(r)` takes one apart; outside it, `T` is abstract and neither works. `T` and `R` are
  different types even inside the module. Because `T` has one constructor, `let T(r) = t`
  is irrefutable (D0016).
- **Consequences:** The wrapper costs nothing at runtime, since a backend can erase it. In a
  script the script is the module, so the protection only shows across modules.

## D0024 · User-defined sigils

- **Status:** proposed (awaiting Josh)
- **Context:** config-loader writes its default port as `~port"8080"`, checked while
  compiling. The design says a user-defined sigil is a `comptime` function but gives no
  syntax.
- **Decision:** `comptime fn ~name(text: String) -> Result[T, String]` defines the sigil
  `~name`. Compiling a literal `~name"..."` runs the function: `Ok(value)` becomes the
  literal's value, of type `T`, and `Err(message)` is a compile error at the literal's span.
  Sigil names have their own namespace, so `~port` never collides with a function `port`.
  The prelude defines `~d`, `~u` and `~v` the same way. A `comptime` function receives no
  capabilities, so it cannot do IO.
- **Consequences:** Running a sigil needs the M7 interpreter. Until then, M6 types a sigil
  literal as `T` without checking its text.

## D0025 · What a pipe calls

- **Status:** accepted
- **Context:** csv-to-json pipes through `Map.from_list`, `json.Object` and
  `json.from_value[Book]`, and log-analyzer through its own functions and `print`. Every
  pipe in the design names a function: `orders |> Orders.paid |> Money.sum`. Josh chose to
  allow Elixir's argument insertion too, with the one-argument form as the house style.
- **Decision:** `x |> f` is `f(x)`, where the right side is any expression whose value is a
  one-argument function: a named function, a constructor, a function given type arguments,
  or a block. When the right side is a call, meaning a callee followed by an argument list,
  a trailing block or both, `x` becomes its first argument instead:
  - `x |> f(y)` is `f(x, y)`, `x |> f(count: 3)` is `f(x, count: 3)`, and `x |> f { ... }`
    is `f(x) { ... }`. `x` fills the first parameter, whatever its label, and the other
    arguments follow the usual label rules (D0007).
  - `x |> obj.m(y)` is `obj.m(x, y)`: the receiver stays the receiver, and `x` fills the
    first parameter after `self`.
  - Only the right side as written counts. To pipe into a function that a call returns,
    parenthesize the call: `x |> (adder(1))`.
  - `x |> f()` means `x |> f`, and the formatter writes the shorter form.
- **Consequences:** The design, the docs and most of the corpus pipe into named one-argument
  functions; insertion is for a step that needs one more argument, as in log-analyzer's
  `hits |> slowest_lines(count: 3)`. A reader must look at whether the right side has
  parentheses to know which rule applies, which is the cost of Elixir's rule.

## D0026 · A block without parameters takes its arity from the expected type

- **Status:** proposed (awaiting Josh)
- **Context:** config-loader passes `{ "`#{text}` is not a URL" }` to `map_err`, which
  calls it with the error. The block never uses that error.
- **Decision:** A block that declares no parameters takes as many as the function type
  expected at its position, when that is zero or one. With one, the argument is `it`,
  whether the body uses it or not. Where a function of two or more parameters is expected,
  the block must declare them.
- **Consequences:** This is Kotlin's rule. A block with no expected type, such as
  `let f = { 1 }`, takes no parameters.

## D0027 · A module program starts at `main`

- **Status:** proposed (awaiting Josh)
- **Context:** bank-transfer is the first corpus program that is a module rather than a
  script.
- **Decision:** A module program starts at `pub fn main(env: Env) -> Result[(), E]`, where
  `E` implements `Show`. If `main` returns `Err(e)`, the runtime prints `error: ` and
  `e.show()` to standard error and exits with status 1. Code that `main` does not hand a
  capability cannot do IO.
- **Consequences:** A program's failure path is typed like any other. The exit status after
  a crash waits for M7.

## D0028 · Operators on your own types wait for a program that needs them

- **Status:** accepted
- **Context:** bank-transfer's `Money` adds and subtracts, and subtraction can fail. The
  design writes `subtotal + todo` for `Money`, and `clock.now() - last` and `every * earned`
  for time values.
- **Decision:** For now, `+`, `-`, `*`, `/` and `%` work on the built-in number types, with
  both operands of the same type, and `**` takes an `Int` exponent (`r ** 2` for a Float
  `r`). `==` and the ordering operators come from `Eq` and `Ord`, which any type can
  implement or derive. A type such as `Money` defines named methods (`plus`, `minus`)
  instead of operators.
- **Consequences:** bank-transfer reads `balance.minus(amount)`, which also makes the
  failure visible. rate-limiter (batch 4) needs time arithmetic and settles whether
  protocols such as `Add` let a type define operators.

## D0029 · Methods that change a `var` (Swift's `mutating`)

- **Status:** accepted
- **Context:** csv-to-json collected its rows with `books = books.append(book)`, and the
  design promises that appends to a list with one owner happen in place. Josh chose Swift's
  mutating methods over rebinding and over `+=` on lists.
- **Decision:** A method whose first parameter is `var self` can change its receiver.
  - Inside it, `self` is a `var`: the method can assign it, assign its fields and elements,
    and call other `var self` methods on it. `var self` is allowed wherever `self` is: in
    `fn T.name`, `impl`, `extend` and protocol functions.
  - Only `self` can be `var`. Every other parameter is a value, so a call changes exactly
    one place and no argument can alias it.
  - Calling one needs a place: a `var` binding or an actor's `state` field, followed by any
    fields and indexes (`books.append(book)`, `grid[row].append(cell)`,
    `self.lines.append(line)`). Calling one on a `let` binding, a parameter or a temporary
    such as `rows().append(x)` is a compile error.
  - `p.m(args)` evaluates the arguments, runs `m` with `p`'s value as `self`, and stores
    `self` back into `p` when `m` returns. The call's value is what `m` returns, so
    `stack.pop() -> T?` works. When `p`'s value has one owner the runtime changes it in
    place, with no copy.
  - Assigning a field of a place works the same way: `p.f = v` binds `p` to
    `{ ..p, f: v }`, and `p.f += v` is `p.f = p.f + v`.
  - `for x in xs` iterates over the value `xs` held when the loop began, even if the body
    changes `xs`.
  - When a type offers both forms, the method that changes the receiver is the verb
    (`sort`, `append`) and the one that returns a changed copy is the participle (`sorted`,
    `appended`), as in Swift. A copying method with no changing partner keeps its plain
    name (`map`, `take`). The prelude's `sort_by` is therefore `sorted_by`.
- **Consequences:** Collecting into a list reads `books.append(book)`, and actor state such
  as a queue can be changed by the same methods. The checker must know which names are
  `var`, which it already needs for assignment. Swift's `inout` parameters other than
  `self` are ruled out until a program needs one. A copying call used as a statement, such
  as `xs.sorted()`, does nothing; a warning for discarded results, as Swift gives, would
  catch it and needs its own record.

## D0030 · Binary literals and patterns

- **Status:** proposed (awaiting Josh)
- **Context:** frame-parser takes frames apart and builds acknowledgements. The design shows
  one pattern, `<<0xCA, 0xFE, version: u8, len: u16be, body: bytes(len), rest: bytes>>`,
  and D0006 reserves `<<` and `>>` for it.
- **Decision:** `<<` segments `>>` builds a `Bytes` as an expression and matches one as a
  pattern. A segment is a value with an optional kind, `value: kind`.
  - The kinds are `u8` and `i8`; `u16`, `i16`, `u32`, `i32`, `u64` and `i64`, each followed
    by `be` or `le`; `bytes(n)`, exactly `n` bytes; and `bytes`, every byte left, which can
    only be the last segment. A segment without a kind is `u8`. Kind names are read only
    after a `:` inside `<< >>`, so they are not keywords.
  - In a pattern, a segment's value is an integer literal, which must match; a name, which
    binds; or `_`. An integer kind binds its sized type (`u8` binds a `UInt8`, `i16be` an
    `Int16`), and `bytes` kinds bind `Bytes`. `bytes(n)` may use a name bound earlier in the
    same pattern, of any integer type. A pattern matches only if its segments use every
    byte, so one that accepts more ends with `rest: bytes` or `_: bytes`.
  - In an expression, a segment's value is a postfix expression; anything else is
    parenthesized (`<<(n + 1): u16be>>`). An integer kind takes a value of any integer type
    and crashes the program if it does not fit, as overflow does. `bytes` takes a `Bytes`;
    `bytes(n)` is pattern-only.
- **Consequences:** Erlang's sub-byte fields (`x:3`), floats and UTF-8 segments are left out
  until a program needs them.

## D0031 · Integer literals take their type from context

- **Status:** proposed (awaiting Josh)
- **Context:** frame-parser matches a `UInt8` kind against `1`, folds a checksum starting
  from `0`, and compares the result with a `UInt8` from the frame.
- **Decision:** An integer literal can have any integer type, from `Int8` to `UInt64`,
  `Int` or `BigInt`. Inference chooses it like any other type, and a literal that nothing
  constrains is an `Int`. A literal that does not fit its type is a compile error, such as
  `300` where a `UInt8` is expected. An integer literal never becomes a `Float` or a
  `Decimal`; those are written `2.0` and `2d`.
- **Consequences:** This is Rust's rule. `fold(0) { sum, byte -> sum.wrapping_add(byte) }`
  needs no annotation. Values of different number types still need explicit conversions,
  such as `tenths.to_float()`, because operators take two operands of one type (D0028).

## D0032 · Ranges say whether they include their end

- **Status:** accepted
- **Context:** game-of-life visits the rows around a cell, and its generations, with
  ranges. The design's one range, `(1..100).map { ... }`, reads either way: `..` includes
  its end in Ruby, Elixir and Kotlin, and excludes it in Rust, Zig and C#. Josh chose
  Odin's pair of spellings.
- **Decision:** `a..<b` runs from `a` up to but not including `b`, and `a..=b` runs from `a`
  through `b`. There is no bare `a..b` range: the parser reports it as an error, with fixes
  offering both forms. Both ends are `Int`, and a range whose end comes before its start is
  empty. A range is a value of type `Range`, which `for` iterates and which has the list
  methods that do not change their receiver, such as `map`. `..` alone still starts the
  base of a record update, `{ ..r, f: v }`.
- **Consequences:** Every range states its end, so no reader's habits mislead them.
  `0..<xs.length()` covers a list's indexes, the cells around `row` are
  `(row - 1)..=(row + 1)`, and the design's limiter test now reads `(1..=100)`.

## D0033 · Calling a `comptime` function

- **Status:** proposed (awaiting Josh)
- **Context:** inventory checks its catalog for repeated SKUs and missing prices while
  compiling. D0024 covers sigils only, and the design names `comptime` after Zig.
- **Decision:** A `comptime fn` runs only while compiling.
  - Each call to one from ordinary code runs in the compiler, and the program holds the
    result as a constant. A call from another `comptime` function runs as part of it.
  - The call's arguments must be constants: literals, sigils, and constructors and list,
    map, tuple and record literals made of constants.
  - It can call any function that needs no capability, and it receives none, so it cannot
    do IO (D0024).
  - A panic while it runs is a compile error at the call, with the panic's message.
  - Its result cannot contain a function, a `Ref` or a capability, because the program
    stores it as data.
- **Consequences:** A bad catalog fails the build, not the run. Running these calls needs the
  M7 interpreter; until then M6 types them without running them. D0034 builds user-defined
  derives on the same compile-time machinery.

## D0034 · User-defined derives

- **Status:** proposed (awaiting Josh)
- **Context:** The design replaces macros with `comptime`, `derive` and sigils, and shows
  only built-in derives. Josh chose Zig-style compile-time access to a type's fields.
  inventory derives its own `Row` protocol to lay out its stock report.
- **Decision:**
  - `derive P for T { ... }` is an item that says how to derive the protocol `P`. It holds
    the protocol's functions, as an `impl` does, and `T` stands for whichever type asks for
    it. It must be in the package that defines `P`, as an `impl` must.
  - `derive(P)` on a record type copies those functions with `T` set to that type, and
    checks the copy as an ordinary `impl P for` the type.
  - Inside, `T.fields` lists the record's fields in declaration order, known while
    compiling. `comptime for field in T.fields { ... }` copies its body once per field while
    compiling; it is not a runtime loop. In each copy, `field.name` is the field's name as a
    `String` constant, and `field.get(value)` reads that field from a `T` with the field's
    own type.
  - Because each copy is checked with real types, as in Zig, an error inside one, such as a
    field whose type lacks `Show`, is reported at the `derive(P)` that asked for it, naming
    the field and the line in the derive.
  - `comptime for` works only over `T.fields`, inside a derive, and only for records.
  - After a type, `derive (` starts the type's derive clause, and `derive Name for` starts
    the item.
- **Consequences:** A derive is ordinary Mori, checked like an `impl`, with no token-level
  macros. Errors surface where a derive is used rather than where it is written, which is
  Zig's trade-off. Variant types, and fields a derive should skip, wait for a program that
  needs them; once variants work, the prelude's `Eq`, `Show` and `Json` could be written
  the same way.

## D0035 · Command-line arguments

- **Status:** accepted
- **Context:** todo-cli took every input from standard input because `Env` had no
  arguments. Josh chose to add `env.args`.
- **Decision:** `env.args` is a `List[String]` of the command-line arguments, without the
  program's own path, as Ruby's `ARGV` and Elixir's `System.argv()` are. It is plain data,
  not a capability. A script reaches it through the `env` it has in scope.
- **Consequences:** A library sees the arguments only if `main` passes them on, as with any
  other input. Parsing options is a library's job. In the corpus, `NAME.args` holds a
  program's arguments, one per line.

## D0036 · `return` inside a block leaves the block

- **Status:** accepted
- **Context:** todo-cli first wrote `let ... else { return None }` inside a `filter_map`
  block. Ruby, Smalltalk and Kotlin's inline lambdas make `return` there leave the
  enclosing function; Swift makes it leave the block. Josh chose Swift's rule.
- **Decision:** `return` inside a block ends that call of the block, with the value given,
  as reaching the end of the block does. `break` and `continue` belong to the nearest `for`
  inside the same block or function body, and cannot cross a block's edge; outside any
  such `for` they are compile errors. A `for` body, an `if` or `else` body and a match arm
  are not blocks (D0011), so `return` there leaves the function.
- **Consequences:** A block can outlive its call, as an actor handler or an `async` task
  does, and its `return` still has a meaning. Leaving a function early from a loop uses
  `for`, whose body is not a block, or `?`, or a method that stops early such as `find`.
  Mori has no `each`, so Ruby's `each { return ... }` cannot be written; a `return` that
  meant to leave the function usually gives its block the wrong type, which the checker
  reports.
