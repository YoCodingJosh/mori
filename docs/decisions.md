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

- **Status:** accepted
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

- **Status:** accepted; D0060 keeps `env`, `print` and `stdin` out of functions
- **Context:** calc and json-pretty define types and functions, and their script statements
  call functions defined further down. json-pretty wanted a top-level `let width = 60` that
  its functions could read.
- **Decision:** A script mixes items (`import`, `type`, `fn`) and statements in any order.
  Items are visible throughout the file, and statements run top to bottom. Functions see
  items only, never the script's top-level `let` and `var` bindings. A `#!` first line is
  ignored.
- **Consequences:** Item order never matters, and a function's inputs are its parameters
  and other items. A value several functions share becomes a module-level constant, which
  is an item (D0052).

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

## D0015 · A match arm may be a jump

- **Status:** accepted
- **Context:** calc's `more_sum` returns from inside a match arm: `_ -> return Ok((left, p))`.
  Rust and Kotlin make every jump an expression, which also allows `f(return 1)` and
  `x ?: return`. Josh chose the narrower rule, so early exits stay explicit.
- **Decision:** `return`, `break`, `continue` and `panic` are statements. A match arm's
  body may also be a single jump, which fits whatever type the other arms have. Nowhere
  else is a jump an expression: not as an argument, an operand, or the right side of `??`.
  A postfix guard (D0008) applies only to a jump that is a whole statement.
- **Consequences:** An early exit always starts a statement or an arm. Bailing out of a
  missing value is `let ... else`, the one way to write it. No `Never` type appears in
  source; the checker gives a jump arm a fresh type variable, as OCaml types `raise`.

## D0016 · Irrefutable patterns bind names

- **Status:** accepted
- **Context:** grep-lite iterates `lines.enumerate()` as `(index, line)`, word-count sorts
  map entries with `{ (word, count) -> (-count, word) }`, and calc binds
  `let (left, rest) = parse_product(p)?`.
- **Decision:** `let`, `var`, `for` and block parameters bind patterns that cannot fail:
  names, `_`, tuples, and constructor patterns of a type with exactly one constructor
  (`let Money(amount) = self`), each made of these. A pattern that can fail belongs in
  `match`, `if let` or `let ... else`. Function parameters stay plain names, because they
  also carry labels.
- **Consequences:** The checker reports a refutable pattern in these positions, with a fix
  that rewrites it as `let ... else`. Record patterns were cut at the M1 gate, since no
  program used one; they come back with a record when a program needs them.

## D0017 · Interpolation calls `show`

- **Status:** accepted
- **Context:** Every batch-1 program interpolates Ints, Floats, Bools and strings, and most
  programs interpolate calls too, such as zlib-crc's `#{hex(running)}`. frame-parser, shapes
  and bank-transfer round numbers for display, and several programs pad columns.
- **Decision:** `"#{e}"` takes any expression `e` whose type implements `Show`, and inserts
  `e.show()`.
  - `String`'s `show` returns the string unchanged.
  - A Float shows as the shortest text that reads back as the same Float: `4.5`, `2.0`,
    `0.1`, and `0.30000000000000004` for `0.1 + 0.2`. Showing never loses information.
  - Rounding and padding are method calls that return a `String`, such as `x.to_fixed(2)`
    and `name.pad_right(8)`. There is no format language inside `#{}`.
  - A type chooses how it reads in a string by implementing `Show`, as bank-transfer's
    `Money` does.
- **Consequences:** `"#{price.to_fixed(2)}"` is longer than Python's `f"{price:.2f}"`, but
  it is an ordinary method that a reader can look up, not a second language inside strings.
  Printing 17 significant digits, as C's `%.17g` does, was rejected: it shows `0.1` as
  `0.10000000000000001`, the same Float with digits that carry no information. A derived
  `Show` quotes String fields (inventory).

## D0018 · No Char type

- **Status:** accepted
- **Context:** json-pretty escapes a string one character at a time, and the design never
  mentions a character type.
- **Decision:** `String.chars()` returns `List[String]`, one string per Unicode scalar value.
  There is no `Char` type and no character literal; single characters are compared with
  string literals and regexes.
- **Consequences:** One fewer type and literal form. A one-character string costs more than
  a char would, so the implementations must close the gap: the interpreter, the VM and the
  native backend store a one-character string as a bare scalar value, with no heap
  allocation. Programs cannot tell, since the value is still a `String`.

## D0019 · Which matches warn about a catch-all arm

- **Status:** accepted
- **Context:** The design warns on a `_` arm over your own types. When a variant type gains
  a variant, every match over it without an arm for the new one becomes an error, which
  lists the code to update. A match ending in `_ ->` opts out: the new variant lands in the
  `_` silently. The corpus also ends matches with `_` where listing every case is
  impossible or pointless: json-pretty over `json.Value` and `String`, and calc's
  `more_sum` over `Token?`.
- **Decision:** The lint looks only at the type of the value being matched. It fires when
  the last arm is a catch-all (`_` or a bare name) and that type is a variant type defined
  in the current package. Matches over Option, Result, String, numbers, tuples and other
  packages' types are not linted, even when an arm names your own constructors inside them.
- **Consequences:** The rule is predictable, and the corpus stays warning-free. It misses
  one case: `more_sum` matches `p.peek()`, a `Token?`, with the arms `Some(Plus)`,
  `Some(Minus)` and `_`, so a new `Token` would land in the `_` with no warning. Closing
  that gap would make calc list `Some(Star) | Some(Slash) | ... | None` for an arm that
  means "anything else ends the sum".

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

- **Status:** accepted; D0153 closes the way around it that a derived `Json` was
- **Context:** The design's `opaque type Code = String` hides a type's representation
  outside its module, so the only way to get a `Code` is through the module's own
  functions, which check it. bank-transfer's `Money` wraps a `Decimal`, and config-loader's
  `Port` and `Email` wrap an `Int` and a `String`. The design never shows how the declaring
  module itself builds a `Code` from a string or gets the string back.
- **Decision:** `opaque type Money = Decimal` declares a new type `Money`, stored as a
  `Decimal`, with one constructor, also named `Money`, that takes the `Decimal`.
  - Inside the declaring module, `Money(amount)` builds a value, and the pattern
    `Money(amount)` takes one apart, as in `let Money(a) = self`. The type has one
    constructor, so that `let` cannot fail (D0016).
  - Outside the module, `Money` is only a type name. Other modules can neither call
    `Money(...)` nor match on it, so every `Money` comes from the module's functions, such
    as `Money.parse`, which rejects negative amounts and fractions of a cent.
  - `Money` and `Decimal` are different types everywhere, the declaring module included.
    Passing a `Money` where a `Decimal` is expected is an error even there, so the module
    unwraps explicitly.
- **Consequences:** This is Gleam's opaque type, or Rust's `pub struct Money(Decimal)` with a
  private field. The wrapper costs nothing at runtime, since a backend can erase it. OCaml
  makes the two the same type inside the module, which saves the wrapping but lets the
  module mix up money and plain numbers. In a script the script is the module, so the
  protection only shows across modules.

## D0024 · User-defined sigils

- **Status:** accepted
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

- **Status:** accepted
- **Context:** config-loader passes `{ "`#{text}` is not a URL" }` to `map_err`, which
  calls it with the error. The block never uses that error.
- **Decision:** A block that declares no parameters takes as many as the function type
  expected at its position, when that is zero or one. With one, the argument is `it`,
  whether the body uses it or not. Where a function of two or more parameters is expected,
  the block must declare them.
- **Consequences:** This is Kotlin's rule. A block with no expected type, such as
  `let f = { 1 }`, takes no parameters.

## D0027 · A module program starts at `main`

- **Status:** accepted
- **Context:** bank-transfer is the first corpus program that is a module rather than a
  script.
- **Decision:** A module program starts at `pub fn main(env: Env) -> Result[(), E]`, where
  `E` implements `Show`. If `main` returns `Err(e)`, the runtime prints `error: ` and
  `e.show()` to standard error and exits with status 1. Code that `main` does not hand a
  capability cannot do IO.
- **Consequences:** A program's failure path is typed like any other. The exit status after
  a crash waits for M7. A `main` of another shape is E0121, reported for the file being
  checked and not for a module it imports.

## D0028 · Operators on your own types wait for a program that needs them

- **Status:** superseded by D0045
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

- **Status:** accepted; D0075 orders the steps of an assignment and a `var self` call, and
  D0120 lets a C function take `var` parameters.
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

- **Status:** accepted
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

- **Status:** accepted
- **Context:** frame-parser matches a `UInt8` kind against `1`, folds a checksum starting
  from `0`, and compares the result with a `UInt8` from the frame.
- **Decision:** An integer literal can have any integer type, from `Int8` to `UInt64`,
  `Int` or `BigInt`. Inference chooses it like any other type, and a literal that nothing
  constrains is an `Int`. A literal that does not fit its type is a compile error, such as
  `300` where a `UInt8` is expected. An integer literal never becomes a `Float` or a
  `Decimal`; those are written `2.0` and `2d`.
- **Consequences:** This is Rust's rule. `fold(0) { sum, byte -> sum.wrapping_add(byte) }`
  needs no annotation. Values of different number types still need explicit conversions,
  such as `tenths.to_float()`, because each number type implements the operator protocols
  with itself only (D0045): `Int + Float` is an error.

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

- **Status:** accepted
- **Context:** inventory checks its catalog for repeated SKUs and missing prices while
  compiling. D0024 covers sigils only, and the design names `comptime` after Zig.
- **Decision:** A `comptime fn` runs only while compiling.
  - Each call to one from ordinary code runs in the compiler, and the program holds the
    result as a constant. A call from another `comptime` function runs as part of it.
  - The call's arguments must be constants: literals, sigils, named constants (D0052), and
    constructors and list, map, tuple and record literals made of constants.
  - It can call any function that needs no capability, and it receives none, so it cannot
    do IO (D0024).
  - A panic while it runs is a compile error at the call, with the panic's message.
  - Its result cannot contain a function, a `Ref` or a capability, because the program
    stores it as data.
- **Consequences:** A bad catalog fails the build, not the run. Running these calls needs the
  M7 interpreter; until then M6 types them without running them. D0034 builds user-defined
  derives on the same compile-time machinery. A call's value is a constant in the same
  sense as a `const` item's (D0052): computed once while compiling and stored in the
  program. The two share one evaluator.

## D0034 · User-defined derives

- **Status:** accepted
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

## D0037 · A package's own modules

- **Status:** accepted
- **Context:** string-ext imports `inflect`, a module of its own rather than a `std` one, to
  show that extensions are scoped by import. The design imports only `std` modules.
- **Decision:** Each `.mori` file is one module. An import path that starts with `std/`
  names a standard module; any other path names a file under the package's source root,
  without the `.mori` extension: `import lib/inflect` reads `lib/inflect.mori`. A lone
  program's source root is its own directory, so for the corpus it is `examples/`. The
  last part of the path is the name for qualified access, as with `std/json`. A module's
  header names it in UpperCamelCase after its file (`inflect.mori` holds `module Inflect`).
  Imports cannot form a cycle.
- **Consequences:** Corpus programs stay single files at the top of `examples/`, and modules
  they share live in `examples/lib/`, which the corpus runner does not run. Packages,
  manifests and `mori add` decide later where other packages' modules come from.
- **Amended at the M6 gate:** the header rule holds for every file with a header, the one a
  program runs from included, so importing that file later changes nothing. Josh chose
  this; bank-transfer, todo-cli, url-shortener and the design now say `module BankTransfer`,
  `module TodoCli` and `module UrlShortener`.

## D0038 · Where extensions are visible

- **Status:** accepted
- **Context:** The design says extensions are visible only where they are imported. string-ext
  uses `plural`, `title_case` and `ordinal` from `lib/inflect`, and declares `truncated`
  itself.
- **Decision:** `extend T { ... }` adds methods to `T`, with `self` or `var self` first. They
  are visible in the file that declares them and, when marked `pub`, in every file that
  imports that module, in any import form. An extension cannot add a method that `T`
  already has, under the same name and labels, and two visible extensions that add the
  same method make calls to it an error that names both modules. Extensions add methods
  only: protocols are still implemented with `impl`.
- **Consequences:** As in Swift and C#, the import list shows every module that could have
  added a method. Kotlin imports each extension by name instead, which is more precise and
  longer; Josh chose module-wide visibility.

## D0039 · Tests and property tests

- **Status:** accepted
- **Context:** list-props needs `test`, `forall` and `assert`, which the design shows in one
  example, and its expected output must be the test report.
- **Decision:**
  - `test "name" { ... }` is an item, allowed in modules and scripts. `mori run` skips
    tests; `mori test` runs a file's doc examples (D0040) and tests in file order.
  - `assert expr` is a statement. If `expr` is false the test fails, and the report shows
    the source of `expr` and the values on both sides of a comparison.
  - `forall x: T, y in e { ... }` runs its body for generated values. `x: T` draws from a
    type: `Int`, `Float`, `String`, `Bool`, and lists, options and tuples of these.
    `y in e` draws from a range or list. Each `forall` runs 100 cases, starting from
    small values and growing, with a seed taken from the test's name, so a run repeats.
    A failure is shrunk to a smallest failing case, and the report prints it with the
    seed.
  - The report has one line per example or test, `example at line 9 ... ok` or
    `test "name" ... ok (100 cases)`, and ends with `N passed, M failed`.
  - A corpus program with no `main` and no script statements is checked with `mori test`,
    and its `.out` is the report.
- **Consequences:** Property tests are deterministic, so their output can be a golden file.
  Generators for your own types, and the `simulate` tests of phase 2, come later.

## D0040 · Doc examples

- **Status:** accepted
- **Context:** The plan asks for doc comment examples that run as tests, and the design does
  not say how one is written.
- **Decision:** In a doc comment, a line `/// > expr` is an example, and the doc line after
  it holds the expected value, also an expression. `mori test` evaluates both in the
  module's scope and passes when they are equal, so the type needs `Eq`. Each example is
  reported by the line of its `>`.
- **Consequences:** Examples read as a REPL transcript, as Elixir's doctests do, and the
  documentation and the test cannot drift apart. An example that needs several statements
  becomes a `test` instead.

## D0041 · Actors

- **Status:** accepted; D0058 changes `CallError` to `Timeout | Ended(ExitReason)`, and D0148
  makes every plain send a call. D0152 lets a call set its limit, and D0168 lets an actor end
  itself
- **Context:** rate-limiter, kv-store and job-queue are the first actor programs. The design
  shows an actor, the five ways to send to one, and a message protocol, and leaves the
  details open.
- **Decision:**
  - `actor Name(params): P, Q { ... }` declares an actor. The header parameters are fixed
    at spawn time. `state name: T = expr` declares a field, initialized in order when the
    actor starts; the initializer can read the header and earlier fields. Inside the
    actor, header parameters and fields are in scope by name, and fields are places that
    handlers can assign and call `var self` methods on.
  - `on name(params) -> T { ... }` is a handler. A plain `fn` inside an actor is private: it
    runs in the actor, can change its fields, and cannot be called from outside. Handlers
    run one at a time, each to completion.
  - `spawn Name(label: value, ...)` starts an actor and returns a `Ref[Name]`. Every header
    argument is labeled, as fields are in a record literal: `spawn RateLimiter(capacity:
    3, every: 1s, clock: clock)`.
  - A protocol member written `on name(...)` is a message. An actor that declares the
    protocol after `:` must handle it, and a `Ref[Name]` converts to a `Ref[P]`.
  - `ref.name(args)` is a call when the handler returns a value and a cast when it returns
    nothing, as the design's table says. A call waits up to 5 s and crashes the caller if
    it fails. `send`, `try` and `async` are prefix forms whose operand must be a message
    send. They sit at the prefix level of precedence, so `(try store.get(key))?` needs its
    parentheses. `try` and `async` need a handler that returns a value.
  - Messages from one sender to one actor arrive in the order they were sent.
  - A crash inside a handler (a panic, an overflow, a failed call, a bad index) ends the
    actor. The runtime writes a crash report to standard error. The call that was running
    fails with `Crashed(reason)`, and later calls fail with `Stopped`. `CallError` is
    `Timeout`, `Crashed(String)` or `Stopped`, and shows as `timed out`,
    `crashed: REASON` and `stopped`.
  - `async` returns a `Task[T]`. `task.await()` waits for it and crashes if the call failed;
    `Task.await_all(tasks)` waits for every task and returns the results in the tasks'
    order.
  - A program ends when its main process ends: the end of a script, or the return from
    `main`. Actors still running then are stopped.
- **Consequences:** Output stays deterministic as long as only one process prints and every
  cross-actor ordering goes through calls. Links, monitors and supervisors arrive in
  phase 2; until then a program restarts an actor itself, as kv-store does.

## D0042 · Time arithmetic is built in

- **Status:** accepted
- **Context:** rate-limiter computes `(clock.now() - last) / every` and `last + every *
  earned`, as the design does. D0028, since superseded by D0045, limited operators
  to two operands of one type.
- **Decision:** `Instant` and `Duration` get operators as the number types do. `Instant -
  Instant` is a `Duration`; `Instant + Duration` and `Instant - Duration` are `Instant`s;
  two `Duration`s add and subtract; `Duration * Int` and `Duration / Int` are `Duration`s;
  and `Duration / Duration` is an `Int`, truncated. Both types are ordered. A `Duration`
  counts whole nanoseconds, and overflow crashes. A duration shows in the largest unit
  that holds it exactly: `1s`, `3500ms`, `0s`.
- **Consequences:** These operators stay built in because their operands or results differ
  in type, which the operator protocols of D0045 cannot express. `Duration * Int` is the
  one that D0045 could also write, as `impl Multiply[Int] for Duration`.

## D0043 · A block captures values

- **Status:** accepted
- **Context:** A block is a closure (D0011), and the design never says what it sees of a
  `var` from the code around it. Swift captures the variable itself; Josh chose the value,
  which fits Mori's rule that no value changes behind your back.
- **Decision:** A block captures each outer binding it uses as the value that binding holds
  when the block is made. Later assignments to an outer `var` do not reach the block, and
  the block cannot assign one: doing so is a compile error, with a note suggesting a `for`
  loop or a value the block returns. Inside the block, captured names behave like `let`
  bindings.
- **Consequences:** A block is a plain value with no hidden link to its creator's frame, so
  it can be sent to an actor or outlive its function safely. Accumulating across calls of a
  block, as Ruby's `sum += x` inside `each` does, is written as a `for` loop or a `fold`.

## D0044 · `Self` in protocols

- **Status:** accepted
- **Context:** Operator protocols (D0045) and the prelude's `Eq` and `Ord` compare or combine
  two values of the implementing type.
- **Decision:** Inside a protocol, `Self` names the type that implements it; inside an
  `impl` or a derive, it names the type being implemented, so `fn plus(self, other: Self)`
  and `fn plus(self, other: Money)` are the same signature there. A protocol may also take
  type parameters, written as a type's are: `protocol Multiply[By]`, implemented as
  `impl Multiply[Int] for Money`. One type may implement a protocol once for each argument.
- **Consequences:** The prelude can now spell out `Eq` and `Ord`. Protocols with parameters
  are Rust's generic traits without associated types: a protocol cannot name a result type
  that depends on its argument.
- **Amended at the M6 gate:** inside an `extend` block, `Self` names the extended type as
  written, arguments included: `Map[K, V]` in `extend Map[K, V]`, `List[Int]` in
  `extend List[Int]`. So `Self` names the type a block is about. A `fn T.name` function
  stands in no block, so it has no `Self`. Josh chose this.

## D0045 · Operators come from protocols

- **Status:** accepted
- **Context:** Josh chose operator overloading over D0028's named methods. The design writes
  `subtotal + todo` and `it.price * it.qty` for `Money`, so an operator's right side can be
  another type.
- **Decision:** Each arithmetic operator calls a protocol method, and the prelude implements
  them for the number types:

  | Operator | Protocol | Method |
  | --- | --- | --- |
  | `a + b` | `Add` | `fn plus(self, other: Self) -> Self` |
  | `a - b` | `Subtract` | `fn minus(self, other: Self) -> Self` |
  | `-a` | `Negate` | `fn negated(self) -> Self` |
  | `a * b` | `Multiply[By]` | `fn times(self, factor: By) -> Self` |
  | `a / b` | `Divide[By]` | `fn divided(self, by divisor: By) -> Self` |
  | `a % b` | `Remainder[By]` | `fn remainder(self, divisor: By) -> Self` |

  - The result is always `Self`. Operators whose result has another type, such as
    `Instant - Instant`, stay built in (D0042), and `**` stays on the number types.
  - `a += b` is `a = a + b`, and the same holds for the other compound assignments.
  - `==` and the ordering operators still come from `Eq` and `Ord`.
  - Any type may implement these. By convention, a type implements an operator only when it
    means arithmetic for that type, and the prelude does not use `+` to join strings or
    lists.
  - An operation that can fail is a named method returning an option or result, not an
    operator: bank-transfer's `Money` implements `Add` and `Multiply[Int]`, and has
    `checked_minus` instead of `-`.
- **Consequences:** `Money` amounts read as arithmetic. The method names are the
  non-mutating forms D0029 asks for, and a type can still call them directly. Scalars go on
  the right only: `price * 3` works, and `3 * price` needs `impl Multiply[Money] for Int`,
  which only `Int`'s package could write.

## D0046 · An argument named like its label may drop the label

- **Status:** accepted; D0080 requires the label where it chooses between overloads
- **Context:** The design's url-shortener calls `store.put(code, url)` where D0007 asks for
  `url: url`, and the corpus repeats labels such as `file: file` and `size: size`. Record
  literals already allow `{ name }` for `{ name: name }`. Josh chose to allow the same in
  calls.
- **Decision:** An argument that is a bare name equal to its parameter's label may omit the
  label: `load(dir, file)` is `load(dir, file: file)`. This holds for calls, variant
  constructors, `spawn` and message sends. Only a lone name counts, so `file.trim()` still
  needs `file:`. When resolving a call, an unlabeled bare name matches an unlabeled
  parameter or a parameter labeled with that name; a call that could mean two functions
  this way is an error. The formatter keeps whichever form was written.
- **Consequences:** Labels stay part of a function's identity (D0007), and the stutter
  disappears. As with record punning, renaming a variable can change which label a call
  uses; the checker then reports the missing label.

## D0047 · Supervisors, links and monitors

- **Status:** accepted; D0058 wraps `ExitReason` in `CallError`'s `Ended`. D0168 adds a third reason,
  `Finished`, which links do not carry and supervisors do not restart
- **Context:** The design names links, monitors and supervisors and sketches
  `Supervisor.start(strategy: supervisor.OneForOne, children: [worker(Store), ...])`, but
  `worker(RateLimiter, capacity: 100, ...)` passes an actor and its arguments as values,
  which no Mori function can accept. chat-room needs all three. Erlang restarts a child as a
  new process with a new pid and finds it again by registered name; Akka Typed restarts it
  behind the same `ActorRef`.
- **Decision:**
  - Every actor implements the empty protocol `Actor`, so any `Ref[T]` converts to
    `Ref[Actor]` (D0041). That ref takes no messages, and can be linked, monitored and
    supervised.
  - `link(_ ref: Ref[T]) -> Ref[T]` ties the caller's life to `ref`'s: when either crashes,
    the other crashes with the same reason. It returns its argument, so
    `link(spawn History(keep: 3))` is one step. Linking to an actor that has already ended
    crashes the caller at once.
  - `monitor(_ ref: Ref[Actor]) -> Monitor` asks the runtime to send the caller
    `down(watch: Monitor, reason: ExitReason)` when `ref` ends. An actor that calls
    `monitor` must have that handler, and the checker reports one that lacks it.
    `demonitor(_ watch: Monitor)` cancels it. `Monitor` has `Eq`.
  - `ExitReason` is `Crashed(String) | Stopped`, shown as "crashed: REASON" and "stopped".
  - `Supervisor.start(strategy: Strategy, children: List[Ref[Actor]]) -> Ref[Supervisor]`
    from `std/supervisor`, with strategies `OneForOne`, `OneForAll` and `RestForOne` as in
    Erlang. The supervisor links to each child.
  - A supervisor restarts a crashed child in place, as Akka does: the same `Ref` and
    mailbox, the same header arguments, and every `state` initializer run again. The
    message being handled is lost, and its caller gets `Crashed`; later calls reach the new
    state instead of failing with `Stopped` (amending D0041). A child already ended when the
    supervisor starts is restarted at once.
  - Links and monitors belong to one life of an actor. A restarted actor starts with none,
    and signals from links its earlier life made are dropped, so the old history in
    chat-room cannot crash the new room.
  - More than 3 restarts within 5 seconds crash the supervisor itself, Erlang's default.
    `restarts() -> Int` counts them.
- **Consequences:** Holders of a `Ref` never need to look a restarted actor up again, so
  Mori needs no registered names yet. The design's sketch would read
  `Supervisor.start(strategy: OneForOne, children: [store, limiter, web])` after spawning
  the three; `worker(...)` goes. Child specs with their own restart policies, such as
  Erlang's `transient`, wait for a program that needs them.

## D0048 · Simulation tests

- **Status:** accepted
- **Context:** The design's "Deterministic tests" section shows `simulate(runs: 1_000)` with
  `sim.clock`. chat-room's tests need to wait until every message has been handled before
  checking state.
- **Decision:**
  - `simulate(runs: Int, _ body: (Sim) -> ())` runs `body` that many times, each run under
    a simulated scheduler that picks the order of deliveries from a seed. The seeds come from
    the test's name and the run's number, so every `mori test` explores the same runs.
  - `sim.clock` is a `Clock` that moves only when every actor is waiting on it, and
    `sim.settle()` returns once every other actor in the run is idle with an empty mailbox.
  - An `assert` that fails in any run fails the test, and the report prints that run's
    seed. `mori test --seed S` replays it alone. D0083 settles which asserts these are: a
    failed `assert` crashes the process it runs in, so one in the run's block fails the
    test, and one in an actor crashes that actor alone. The test fails only if the crash
    reaches it, through a link or a call.
  - The report line counts runs: `test "name" ... ok (200 runs)`.
- **Consequences:** A test states what must hold under every interleaving, and the corpus
  output stays fixed. Seeds are per test, so adding a test never changes another's runs.

## D0049 · Sandboxed evaluation

- **Status:** accepted; D0058 renames `EvalError`'s `Crashed` to `Failed`
- **Context:** The design promises `Mori.eval(code, caps: [...])` under a reduction and
  memory budget. Mori has no type for "any capability", and the result needs a type.
- **Decision:**
  - `Mori.eval[T](_ code: String, caps: List[Grant], budget: Budget) -> Result[T, EvalError]`.
    The code is a script, checked when `eval` runs; its last statement must be an
    expression of type `T`.
  - `Grant` is a variant with one constructor per capability: `Stdio(Stdio)`, `Clock(Clock)`,
    `Random(Random)`, `Net(Net)`, `Dir(Dir)` and so on. Inside the script, `env` holds only
    the granted capabilities, under their usual names, and `print` and `stdin` exist only
    when `Stdio` is granted. Anything else is a compile error in the script.
  - `Budget { reductions: Int, bytes: Int }` counts function calls and loop iterations, as
    BEAM's reductions do, and live memory.
  - The script runs in a new process, and `eval` waits for it. `EvalError` is
    `Rejected(List[Diagnostic]) | OutOfBudget(Limit) | Crashed(String)`. A `Diagnostic`
    has `line`, counted from the start of `code`, and `message`. `Limit` shows as
    "1000000 reductions" or "16000000 bytes".
- **Consequences:** A plugin's authority is exactly the list in the call. The checker and
  interpreter must be available at run time, which the bootstrap interpreter gives for
  free and the C backend must embed. Messages in `Rejected` are the compiler's own, so
  plugin-sandbox's expected output fixes their wording until M4 settles it.

## D0050 · The HTTP surface the corpus uses

- **Status:** accepted
- **Context:** url-shortener runs the design's example end to end, and http-retry needs
  timeouts and a narrowed `Net`. The corpus runs offline, and its output must not change
  between runs.
- **Decision:**
  - Both programs serve on port 0, which the system picks, and act as clients of their own
    server. url-shortener does so when its first argument is `demo`; otherwise it serves on
    port 8080 as the design's `main` does.
  - `std/http` provides what coverage.md lists: `Server.start` and `Server.listen`, a
    `Client` made from a `Net`, `Request`, `Response` and `Status`, which shows as
    "404 Not Found". `http.Error` includes `TimedOut(Duration)` and `NotAllowed(String)`,
    shown as "timed out after 250ms" and "not allowed: example.com".
  - `derive(IntoResponse)` is built in, like `Json`, because D0034's derives cover records
    only. On a variant type it answers 400 Bad Request with a text body naming the variant
    and showing its fields: "BadUrl: `forest` has no scheme".
  - A newline after a match arm's `->` continues the arm, as the design's `route` writes it.
  - The corpus runs programs with no environment variables, so `env.vars` reads fall back
    to their defaults.
  - The design's example changes in four places: `Code` derives `Eq` and `Json`, because
    it is a map key and appears in a JSON body; `BadUrl` holds the `UrlError` that
    `Url.parse` returns (config-loader), not a `String`; `AppError` is defined; and
    `route(req, store, rng: env.random)` labels its last argument, which is not a bare
    name. `store.put(code, url)` is valid as written (D0046). The corpus program also has
    the `demo` mode, which the design leaves out.
- **Consequences:** Both programs run in CI without the internet once Phase 4 brings the
  library. Real-world timeouts make http-retry take about two seconds.
- **Amended at the M6 gate:** `Method` is `Get`, `Post`, `Put`, `Patch`, `Delete`, `Head`,
  `Options` or `Other(String)`, since a server receives whatever method a client sends;
  `Other` holds the name in capitals, as `Other("PROPFIND")`. The rest of `std/http`
  beyond what the design shows, such as `Response.created` taking any `Json` value and
  setting no `Location` header, stays a stand-in until Phase 4 designs the module. Josh
  chose this.

## D0051 · Cut at the M1 gate: `env.os`

- **Status:** accepted
- **Context:** The M1 gate cuts any design feature that no corpus program needs. After
  batch 5, `env.os`, `dbg`, `on upgrade` and `unsafe` with `extern "C"` had no program.
  Josh chose to add `dbg` to calc and cut `env.os`. He cut `on upgrade` too, then brought
  it back with traffic-light as its program (D0053), and asked for a 26th program for
  `unsafe` and `extern "C"` (D0054).
- **Decision:**
  - `env.os`, the capability to start child processes, leaves the design. A program that
    needs one brings it back with a record.
  - calc wraps the tree it evaluates in `dbg`, which writes to standard error, so its
    expected output does not change.
- **Consequences:** The design's root capabilities are `fs`, `net`, `clock`, `random`,
  `stdio` and `vars`.

## D0052 · Module-level constants

- **Status:** accepted; D0059 declares the prelude's `pi`
- **Context:** json-pretty wanted a shared `let width = 60` and wrote a function instead,
  because functions never see a script's top-level bindings (D0012). Josh likes the idea of
  module-level constants.
- **Decision:**
  - `const name = expr` is an item, allowed in modules and scripts, so every function in
    the file sees it. `pub const` must give its type, `pub const name: Type = expr`, as
    public functions give theirs.
  - The value is computed while compiling, as a `comptime` call is (D0033): the expression
    may call any function, but its inputs are literals and other constants. Nothing holds a
    capability at compile time, so a constant cannot do IO, and a panic is a build error.
  - Names are lowercase, like other values. Constants that refer to each other in a cycle
    are an error.
- **Consequences:** A constant costs nothing at startup and can be any value, including a
  regex, list or map. `const` is distinct from `let` because a script's top-level `let` is
  a statement that functions cannot see. Gleam and Zig use the same keyword.

## D0053 · `on upgrade` keeps state across hot reload

- **Status:** accepted
- **Context:** The design gives `on upgrade(from old: V1.State) -> State` for migrating an
  actor's state during hot reload in `mori dev`. Josh kept it at the gate (D0051). `V1.State`
  cannot resolve as written: an imported module is named in lower case (D0037), and the old
  version's code is gone once the file is edited.
- **Decision:**
  - Inside an actor, `State` names a record type with one field per `state` declaration, in
    order. Outside, it is `Signal.State`.
  - `on upgrade(from old: Old) -> State`, where `Old` is a record type the program declares
    with the old fields, by convention named after the version: `type SignalV1 = { ... }`.
    When a reload changes an actor's fields, `mori dev` prints that type, ready to paste.
  - On a reload that changes an actor's fields, the VM checks the running state against
    `Old`, field by field. If they match, it calls `upgrade` with header parameters in scope,
    and the actor carries on with the `State` it returns. With no `upgrade` handler, or no
    match, the actor restarts with fresh state, as a supervisor would restart it. A reload
    that changes only handlers keeps the state as it is.
  - Only the runtime calls `upgrade`. A `Ref` does not accept it as a message.
- **Consequences:** The design's `V1.State` becomes a declared type, such as `StoreV1`.
  Checking the old shape against a declared type keeps the handler typed without keeping the
  old code. Like Erlang's `code_change`, it handles one step; a migration across several
  versions chains them in the handler. traffic-light's `upgrade` never runs in the corpus,
  so it is checked but not executed.
- **Josh Says:** I like this.  

## D0054 · `extern "C"` and `unsafe`

- **Status:** accepted. D0104 settles what it left open, and replaces its `requires: phase3`
  marker: a program that calls C runs only built. D0118, D0120 and D0121 settle structs,
  writable buffers and callbacks.
- **Context:** The design says `extern "C"` declares C functions, `mori bindgen header.h`
  writes the declarations, and undefined behavior is possible only inside `unsafe` blocks.
  Josh asked for a 26th corpus program to show them, and zlib-crc calls zlib's `crc32`.
- **Decision:**
  - `extern "C" from "z" { fn crc32(crc: CULong, buf: Ptr[UInt8], len: CUInt) -> CULong }`
    is an item: function signatures without bodies, found in the C library that `from`
    names. Without `from`, the functions come from the C standard library.
    Parameters follow D0007, so calls label every argument after the first.
  - `from` gives the library's link name, as the linker's `-lz` and Rust's
    `#[link(name = "z")]` do, never a file name. The toolchain adds each platform's
    prefix and suffix: `libz.so` on Linux and the BSDs, `libz.dylib` on macOS, and `z.dll`
    on Windows, linked through its import library `z.lib`.
  - Calling an extern function is allowed only inside `unsafe { ... }`. That is an
    expression whose body is a statement body, as an `if` branch is, and its value is the
    body's last expression. Later unsafe operations, such as reading through a pointer,
    will need it too.
  - Arguments and results have C types: the sized integers, `Float` as `double`, `Bool` as
    `bool`, and `CInt`, `CUInt`, `CLong`, `CULong` and `CSize`, whose sizes follow the
    platform's C ABI. `CUInt.from(_ n: Int)` and its siblings crash when `n` does not fit,
    as overflow does, and `to_int()` converts back.
  - `Ptr[T]` is a raw pointer, which may be null. `bytes.ptr() -> Ptr[UInt8]` is safe to
    call. The pointer stays valid while the `Bytes` it came from is still bound, and C
    must only read through it, because Mori values never change.
  - A package declares its FFI and `unsafe` use in its manifest, as the design says. A
    script needs no manifest, because scripts already have ambient authority.
  - A program that uses `extern` starts with `// requires: phase3`, because the C backend
    links the library; the M7 interpreter does not call C.
- **Consequences:** The idiom is a small safe function around each `unsafe` block, which
  keeps the C function's rules so its callers need not. `mori bindgen` writes this
  declaration form. The C types exist because platforms disagree: `CULong` is 32 bits on
  64-bit Windows and 64 bits on 64-bit Linux and macOS, so zlib-crc's signature is right
  on both. A library whose name differs by platform, as zlib's Windows build `zlib1.dll`
  does, waits for the package manifest to map names per platform. Callbacks, structs and
  writable buffers wait for a program that needs them.

## D0055 · Lexical details the grammar left open

- **Status:** accepted
- **Context:** The M2 lexer met questions that grammar §1 does not answer: whether an
  interpolation may span lines, what may follow an opening `"""`, how CRLF files read, and
  whether a regex flag may repeat.
- **Decision:**
  - A double-quoted string sits on one line, its interpolations included. A newline inside
    `#{ }` ends the interpolation with an error, so a missing `}` or `"` never swallows the
    lines after it. A triple-quoted string's interpolations may span lines.
  - Spaces and tabs may follow an opening `"""` before its newline; any other text there is
    an error.
  - In string text, a carriage return before a newline is dropped, so a file saved with
    CRLF line endings yields the same strings as one with LF.
  - A regex flag may appear once; `/x/ii` is an error, like an unknown flag.
  - `//` and `///` start comments wherever trivia can appear, so an empty regex `//` cannot
    be written; a regex needs at least one character anyway.
- **Consequences:** The lexer recovers at line ends, which keeps one mistake from becoming
  dozens. An expression too long for one interpolation moves into a `let` before the
  string.

## D0056 · Keywords as labels

- **Status:** accepted
- **Context:** kv-store declares `fn run(command: Command, on store: Ref[Store])` and calls
  `run(command, on: store)`; http-retry calls `clock.sleep(for: wait)`. Grammar §4 and §6
  allow only a lowercase identifier as a label, and `on` and `for` are keywords, so the
  M3 parser rejected both programs.
- **Decision:** Any keyword except `let` and `var` may be a label: before a parameter's
  name, before an argument's `:`, and before a variant field's `:`. A keyword in those
  places cannot start anything else, so the parser needs no lookahead beyond the next
  token. `let` and `var` stay out because `var x: Int` in a parameter list would read as
  a mutable parameter, which Mori does not have.
- **Consequences:** Labels read as English, as Swift's `sleep(for:)` does. A keyword label
  cannot be punned (D0046), since no binding can have a keyword's name. A parameter's own
  name is still an ordinary identifier.

## D0057 · Built-in declarations in the standard library

- **Status:** accepted; D0153 divides `Json` in two and declares their methods
- **Context:** M5 resolves `import std/json` against `stdlib/`, and the prelude is
  `stdlib/prelude.mori` (PLAN.md), so the standard modules must exist as Mori files. Much of
  the library has no body Mori can write: `Int` and `List` are primitive, `print` writes to a
  file descriptor, and `json.decode` runs OCaml under the interpreter. The grammar requires a
  top-level function to have a body and a type to have `=`. Josh chose bodiless declarations
  over `extern "mori"` blocks and over tables written in OCaml.
- **Decision:**
  - In a file under `stdlib/`, a top-level `fn`, including `fn T.name`, and an actor's `on`
    handler may leave out its body, and the runtime provides it. `type Name[T]` without `=` declares a built-in type,
    whose values only built-in functions make and take apart. `const name: Type` without `=`
    is a value the runtime provides. Anywhere else, each is an error.
  - Every other rule holds in std files: `pub`, D0013 (`fn T.name` only for the module's own
    types), D0014 and D0038.
  - `stdlib/prelude.mori` is the prelude. Every module sees its `pub` names, except where the
    module defines or imports the same name. `import std/json` reads `stdlib/json.mori`. The
    compiler embeds `stdlib/`, so it works wherever `mori` is installed.
  - The protocols that `derive` builds in, `Eq`, `Show`, `Json` and `IntoResponse` (D0050),
    are prelude names, since a derive clause takes bare names.
  - The prelude may import other std modules for its own signatures: `Env`'s `random` field
    is `std/random`'s `Random`. A module's use of the prelude is not an import, so this is
    no cycle under D0037.
- **Consequences:** The library's surface is written, documented and resolved as Mori, like
  any other module. M7 gives each bodiless declaration an OCaml primitive, and a test should
  fail when one has none. User code still reaches C through `extern` (D0054).

## D0058 · How a process ended, in the prelude

- **Status:** accepted
- **Context:** D0014 forbids two types in one module from sharing a constructor name, so the
  resolver can bind constructors without types. The prelude's `CallError` (D0041),
  `ExitReason` (D0047) and `EvalError` (D0049) each defined `Crashed(String)`, and the first
  two also `Stopped`. Only plugin-sandbox names one of them. Josh chose to build the other
  two on `ExitReason`.
- **Decision:**
  - `ExitReason` stays `Crashed(String) | Stopped`, as D0047 has it.
  - `CallError` is `Timeout | Ended(ExitReason)`: a call fails because it timed out or
    because the actor ended. `Ended(reason)` shows as its reason does, so the text stays
    `timed out`, `crashed: REASON` and `stopped`, as D0041 has it.
  - `EvalError` is `Rejected(List[Diagnostic]) | OutOfBudget(Limit) | Failed(String)`.
    A plugin runs in a process of its own that nothing else can stop, so it ends only by
    crashing, and `Failed` holds the crash's reason. plugin-sandbox's arm reads
    `Failed(reason)`.
- **Consequences:** The prelude has one `Crashed` and one `Stopped`, and both mean how a
  process ended. A caller that cares why a call failed matches `Err(Ended(Crashed(reason)))`,
  one level deeper than before.

## D0059 · π is a lowercase constant

- **Status:** accepted
- **Context:** shapes, the design and the README write `PI * r ** 2`. A capitalized name in an
  expression is a constructor (D0014), and a constant's name is lowercase (D0052), so the
  prelude cannot declare `PI`. Josh chose the lowercase name.
- **Decision:** The prelude declares `pub const pi: Float = 3.141592653589793`, the Float
  nearest π. shapes, the design and the README write `pi`.
- **Consequences:** Constants keep one naming rule, and others such as `tau` follow it when a
  program needs them.

## D0060 · A script's `env`, `print` and `stdin`

- **Status:** accepted
- **Context:** The design gives a script `env`, `print` and `stdin`, and D0012 lets a script's
  functions see items only, which leaves open whether those three are items. No corpus
  function uses them. Josh chose to keep them out of functions.
- **Decision:** `env`, `print` and `stdin` are bound for a script's top-level statements, as a
  top-level `let` is, and a script's functions do not see them. A function that prints takes
  a `Stdio`, such as `env.stdio`, as module code does. `stdlib/script.mori` declares the
  three as `pub const env: Env`, `pub fn print(_ text: String)` and `pub const stdin: Stdio`
  (D0057). A module never sees them.
- **Consequences:** A function written in a script works unchanged in a module, and
  capabilities reach functions only as parameters, even in scripts. A one-off helper that
  prints takes one more parameter. Naming one of the three inside a function is an error
  whose note says why.

## D0061 · Shadowing and redefinition

- **Status:** accepted (plan default)
- **Context:** PLAN.md's M5 makes shadowing in a nested block legal and redefinition in the
  same block an error, and asks for a record.
- **Decision:**
  - Scopes nest. The module's items and imports are outermost, under the prelude. A
    function's type parameters and parameters enclose its body. A pattern's bindings, in a
    `for`, `if let`, match arm or block, enclose the body they guard. Each body in braces is a
    scope of its own, and so are a script's top-level statements.
  - A binding may reuse a name from an enclosing scope: an outer binding, a parameter, an
    item, an import or a prelude name. From there to the end of its scope, the name means
    the new binding. `let line = line.trim()` in a function body shadows the parameter.
  - Binding one name twice in one scope is an error: two `let`s in the same body, a
    parameter repeated, or `(x, x)` in one pattern.
  - In a module, two items in one namespace cannot share a name, except functions whose
    labels differ (D0007). Types, protocols and actors share the type namespace; functions,
    constructors and constants share the value namespace; `fn T.name` is in `T`'s own.
    An import that brings in a name the module defines is an error too.
- **Consequences:** As in Swift and Go, a name means one thing within one scope, so a reader
  never has to find which of two `let`s in a body is in force. Rust's habit of rebinding
  the same name step by step in one body needs new names.

## D0062 · Bodies that return `()`

- **Status:** accepted (M6 default)
- **Context:** The grammar makes `-> Type` optional on functions and handlers, and the corpus
  leaves it off only where nothing is returned: rate-limiter's `refill`, markdown-lite's
  `Page.close`, and every handler that a send casts (D0041). PLAN.md's M6 calls a public
  function without a full signature an error, but every parameter already declares its
  type. Kotlin and Swift also let a body whose result is unused end in an expression of any
  type.
- **Decision:**
  - A function, handler or protocol member without `->` returns `()`, public or not. Its
    signature is therefore always complete, and only a `pub const` can lack a type
    (D0052).
  - A body that returns `()`, and a block whose expected type returns `()`, ignore the value
    of their last expression, as they ignore every earlier statement's. Elsewhere a body's
    value is its last expression, and a body that ends in a statement has the value `()`.
  - An `if` without `else` has the value `()`. An `if` or `match` whose value nothing uses,
    because it is a statement, may have branches of different types.
- **Consequences:** `fn refill() { ...; last = last + every * earned }` and
  `simulate(runs: 10) { sim -> ...; assert ok }` need no extra `()`. Result types are never
  inferred from bodies, so a function's signature alone says what it returns, and a type
  error stays inside the function that has it.

## D0063 · Directory handles: `Dir` and `Dir[Read]`

- **Status:** accepted (M6 default); D0164 says what a handle does with symlinks
- **Context:** The design writes `run_pipeline(src: Dir[Read], dst: Dir, ...)`, and todo-cli
  saves through a `Dir` and loads through a `Dir[Read]` that `read_only()` made. std/fs
  declared `Dir` without parameters and left how the two relate to M6.
- **Decision:** std/fs declares `type Dir[Access]`, with the access types `Read` and
  `ReadWrite`. `Dir` written without an argument means `Dir[ReadWrite]`; it is the only type
  whose argument may be left off, as `T?` is the only type with its own syntax. Neither
  converts to the other: `read_only()` makes a `Dir[Read]` from any `Dir`, `read` works on
  both, and `write` and `create` only on `Dir[ReadWrite]`.
- **Consequences:** The signature `dst: Dir` reads as the design writes it and still says the
  handle can write. A function that only reads takes `Dir[Read]`, and its callers pass
  `dir.read_only()`, which shows the narrowing at the call. A general rule for default
  type arguments waits for a second type that needs one.

## D0064 · The protocols of the built-in types

- **Status:** accepted (M6 default); D0076 makes `Map`'s `Json` need `JsonKey` of its keys,
  and D0082 takes `Show` from `Instant` and says how `Bytes` show
- **Context:** Interpolation needs `Show` (D0017), `==` needs `Eq`, the orderings need `Ord`
  and arithmetic needs the operator protocols (D0045), so the checker must know which
  protocols `Int`, `String` or `List[T]` implement. A built-in type has no Mori source to
  hold an `impl`, and an `impl` cannot be generic, so `List[T]` could not say it is `Eq`
  when `T` is.
- **Decision:**
  - The compiler holds a table of the built-in types' impls. The number types implement
    `Eq`, `Ord`, `Show`, `Json`, `Add`, `Subtract`, `Multiply[Self]`, `Divide[Self]` and
    `Remainder[Self]`, and the signed ones `Negate`. `Bool`, `String`, `Duration`,
    `Instant`, `Url`, `Version` and `Date` implement `Eq`, `Ord` and `Show`; all but the
    time types also `Json`. `Duration` adds `Add`, `Subtract`, `Negate` and
    `Multiply[Int]`. `Bytes`, `Range`, `Regex`, `Limit`, the parse errors and
    `json.Error` implement `Show`, and all but `Regex` the parse errors also `Eq`.
  - `List[T]` implements `Eq`, `Ord`, `Show` and `Json` when `T` does, and `Map[K, V]`
    implements `Eq`, `Show` and `Json` when `K` and `V` do. `Ref[T]` and `Monitor` implement
    `Eq` and `Show` by identity, whatever `T` is. A tuple implements `Eq`, `Ord`, `Show` and
    `Json` when each element does. Functions implement none.
  - The standard library's variant and record types derive theirs in their source:
    `Option[T]` derives `Eq`, `Ord`, `Show` and `Json`, `Result[T, E]` derives `Eq`, `Show`
    and `Json`, and the error and message types derive `Eq` and `Show`. A derive on a
    generic type holds when its parameters implement the same protocol.
- **Consequences:** Every corpus interpolation and comparison has an impl to call. The
  table is the one place a reader looks for a built-in type's protocols, until generic
  impls or built-in derives let the standard library say it in Mori.

## D0065 · A protocol need keeps a `let` from being generic

- **Status:** accepted (M6 default)
- **Context:** `let eq = { a, b -> a == b }` needs `Eq` of a type that nothing fixes yet.
  A generic binding would have to carry that need to each use, as Haskell's type classes
  do, which Mori's generics only allow on functions with bounds, `fn same[T: Eq]`.
- **Decision:** A `let` whose type has a variable with a protocol need waiting on it keeps
  that variable a single type, as Haskell's monomorphism restriction does. The first use
  fixes it, and the need is met for that type. If nothing has fixed it when the function
  or script is done, the checker reports that it cannot tell which type's impl to use
  (E0076).
- **Consequences:** A block that compares or adds its parameters works at one type, which
  is what every corpus block does. A generic helper over several types is a function with
  bounds, whose signature says what it needs.

## D0066 · Methods of a generic type, and of one instantiation

- **Status:** accepted; changes D0013 and D0057
- **Context:** M6 types method calls, so the prelude must declare the methods the corpus
  calls on `String`, `List[T]`, `Map[K, V]` and the rest (coverage.md, Library surface). A
  method on every list needs the list's `T` in its signature. Some methods exist only
  for some element types: `join` on `List[String]`, `flatten` on `List[List[T]]`, `sum` on
  lists of `Int`, `Float` and `Decimal`, and `contains` and `index_of` need `T: Eq`. D0013
  writes a module's own methods as `fn T.name`, which covers every instantiation, and
  keeps `extend` for other modules' types. frame-parser calls `sum.wrapping_add(byte)` on
  a value from an integer literal, which D0031 says needs no annotation.
- **Decision:**
  - A method of a generic type sees the type's parameters by their declared names:
    `fn List.get(self, _ index: Int) -> T?`.
  - A method may restate one of those parameters with bounds, `fn List.contains[T:
    Eq](self, _ item: T) -> Bool`. It then exists only where the argument meets them.
    A method in an `extend` block may too, for a parameter the block names (D0154):
    `extend List[T] { fn has[T: Eq](self, _ item: T) -> Bool { ... } }`.
  - In the module that declares a generic type, `extend T[Args] { ... }` adds methods
    that only that instantiation has: `extend List[String] { pub fn join(self, _
    separator: String) -> String }`. The arguments may name the type's parameters, as
    `extend List[List[T]]` does. One module may give two instantiations a method of the
    same name, as `sum` on `List[Int]` and `List[Float]`. An `extend` of the bare type in
    its own module stays an error (D0013).
  - These methods belong to the type, like `fn T.name` methods: they are visible wherever
    the type is, with no import. Another module's extensions still need an import
    (D0038).
  - In a standard library file, a function in an `extend` block may leave out its body,
    as a top-level one may (D0057).
  - `x.name(...)` looks first among the methods of x's type, its own module's extensions
    and the extensions visible here, which D0038 keeps from overlapping. Then it looks
    at the methods of protocols that x's type implements or that a type parameter's
    bounds name. The first group with a method whose labels fit wins, so a type's own
    method comes before a protocol's, as Rust's inherent methods come before its
    traits'.
  - A method called on an integer literal whose type nothing has fixed yet is the
    method of `Int`, the type such a literal takes (D0031). A call checked against a
    type passes that type to its result before its arguments are checked, so in
    `fold(0) { sum, byte -> sum.wrapping_add(byte) }` returning a `UInt8`, `sum` is a
    `UInt8` already.
- **Consequences:** The library's methods are declared in Mori, without a table in OCaml.
  `xs.join(", ")` on a `List[Int]` is an error that names the receiver's type.
  Swift spells the same idea `extension Array where Element == String`, and Rust spells it
  `impl Vec<String>`. Here the instantiation goes in the `extend` line, which needs no
  new syntax.
- **Josh Says:** Approved at the M6 gate.

## D0067 · Regex captures are typed fields

- **Status:** accepted (M6 default)
- **Context:** The design says a regex literal's named captures become typed fields, and
  that `m.usr` is a compile error when the regex has no `usr` group. csv-to-json's two
  captures sit in the two branches of an alternation, and bank-transfer's `times` sits
  in an optional group, and both programs read them as `String?`. The prelude declares
  `Regex` and `Match` with no type parameters.
- **Decision:**
  - A capture is a `String` when every match sets it. It is a `String?` when its group
    is inside an optional group, a group that repeats from zero, or one branch of an
    alternation.
  - Each regex literal has a type of its own for its captures. A `Regex` from a literal,
    and the `Match` values its methods return, carry that type, though messages write
    them as `Regex` and `Match`. A match's fields are its captures, so `m.usr` is an
    error with the nearest capture as the fix. In a `match` arm, a regex pattern binds
    its captures with the same types.
  - In a function's signature, every `Regex` and `Match` stands for one regex, whichever
    the caller passes. So `fn first(_ r: Regex, in text: String) -> Match?` returns
    matches with `r`'s captures. Inside such a function the captures are unknown, and
    reading one is an error.
  - Anywhere else, such as a record field typed `Regex`, the type does not track
    captures, and reading one through it is not checked.
- **Consequences:** Captures are checked with no syntax for them. A function that reads
  captures needs the literal in view, as every corpus program has it. Tracking captures
  through a record field would need a type parameter that programs write, which waits
  for a program that needs one.

## D0068 · What `send`, `try` and `async` apply to

- **Status:** accepted (M6 default); D0148 lets `try` and `async` take any message
- **Context:** The design's sending-messages table gives `try limiter.try_acquire()` as "the
  same call, with failure as a value" and `async` as a call whose reply is awaited later. It
  does not say what `try` or `async` mean before a message whose handler returns nothing,
  which is a cast with no reply, or before something that is not a message at all. Nor does
  it say how closely an actor's handler must match the protocol message it implements.
- **Decision:**
  - `send`, `try` and `async` apply only to a message to a `Ref`: `ref.name(args)`. Before
    anything else they are an error (E0090), whose fix removes the keyword.
  - `try` and `async` need a reply, so before a message whose handler returns nothing they
    are an error (E0089). `send` applies to any message.
  - An actor handles a protocol's message with a handler of the same name and labels, whose
    parameter and result types are the ones the protocol declares (E0091), as an `impl`
    matches a protocol's methods. The fix adds a stub with a `todo` body for each missing
    message.
  - An actor that calls `monitor` handles `down(watch: Monitor, reason: ExitReason)`
    (D0047, E0092).
- **Consequences:** A cast cannot be awaited, so code that needs to know a message was
  handled gives its handler a result. `try` cannot wrap a plain function call; a function
  fails through `Result` and `?`, which keeps the two kinds of failure apart.

## D0069 · What a hole reports

- **Status:** accepted (M6 default)
- **Context:** The design says a `todo` reports "its expected type and the in-scope values
  that fit", and gives one example report, with `in scope` and `candidates` lines. It does
  not say which values count as fitting, what a candidate is, or whether a hole stops a
  check. Its candidate `Money.zero` cannot be written: the grammar has no constants in a
  type's namespace, and calling a function takes parentheses.
- **Decision:**
  - A hole is a report with its own severity and code, `hole[H0001]`. It is no error:
    `mori check` passes, and the program runs until it reaches the `todo`.
  - Holes are reported once every body is checked, so the type is as known as it gets.
  - **in scope** lists the local values, nearest first, that have the hole's type, or that
    a candidate calls a method on.
  - **candidates** are expressions one step away, at most five, in this order: a method on
    a local value whose arguments are other local values, nearest receiver first; a function
    in the type's namespace that takes nothing, as `Money.empty()`, or a constant there, as
    `Money.zero`; a constructor that takes nothing, as `None`. An operator protocol's methods, such as `plus`, are written as the
    operator, so they are not candidates. Nor are an integer's bits (D0129).
  - A constant in the type's namespace is a candidate as written, as `Money.zero` (D0070).
  - A hole whose type nothing fixes says so and offers nothing. A hole whose type is only
    partly known names what is known. A hole whose type is an error is silent, since the
    error is already reported.
  - A diagnostic may carry details, lines shown as `= heading: text` before its notes, and
    under `details` in JSON.
- **Consequences:** The report matches the design's example except for one column of
  indentation that the design's hand-written example has and every rendered diagnostic
  lacks. Candidates take one step, so a hole that needs two, such as
  `tax.apply(to: subtotal) + subtotal`, lists only the parts.
- **Amended at the M6 gate:** at first the design's `Money.zero` was read as a function,
  written `Money.zero()`, since nothing else could hold it. Josh accepted constants in a
  type's namespace (D0070), so the example's `Money.zero` is a constant and the report
  writes it as the design does.

## D0070 · Constants in a type's namespace

- **Status:** accepted
- **Context:** The design's hole report offers `Money.zero` as a candidate, but a constant's
  name was lowercase and unqualified (D0052, D0059), so `Money.zero` could only be a
  function called as `Money.zero()`. Swift's `Int.max`, Rust's associated constants and
  Kotlin's companion objects put such values with their type. At the M6 gate Josh accepted
  them, if they made sense.
- **Decision:**
  - `const T.name: Type = value` puts a constant in type `T`'s namespace, read as `T.name`.
    It mirrors `fn T.name` (D0013): it is for the module's own types (E0055 otherwise; an
    extension holds only methods), `pub` works as for functions, and a `pub const` gives
    its type (D0052).
  - A name in a type's namespace is a function or a constant, not both (E0047).
  - A constant is computed while compiling, as any `const` is. M6 checks its type; M7's
    interpreter computes it.
  - The prelude's `pi` stays a plain constant (D0059). Constants such as `Int.max` and
    `Duration.zero` come when a program needs them.
- **Consequences:** A type's natural values, such as zero, sit with the type and read
  without parentheses. The hole report's candidates include them, so it matches the
  design's example.

## D0071 · What a protocol dictionary holds

- **Status:** accepted; D0153 gives `Json`'s two methods a dictionary each, and D0173 changes how
  `Float`s order
- **Context:** M7 lowers protocols to dictionaries (PLAN.md). The prelude's `Eq`, `Ord`,
  `Json` and `IntoResponse` declare no methods, so a dictionary of their declared methods
  would be empty, yet `==`, `<`, `json.encode` and a derived `Show` all need to do
  something with a value of a type they do not know. A derived `Show` also quotes a
  `String` field (D0017), which it cannot tell from the field's own `show` when the field's
  type is a parameter, as in `Some("tea")`.
- **Decision:**
  - A dictionary is a tuple of the protocol's methods in declaration order, each taking its
    receiver first. An impl with requirements, such as `List[T]: Show` given `T: Show`, is a
    function from the dictionaries it requires to its own. A generic function takes one
    dictionary for each bound, before its parameters.
  - Only derives and the built-in types implement `Eq` and `Ord`, and both compare
    structurally: constructors by their order in the declaration, then their fields, and
    records, tuples and lists field by field. So the runtime compares any two values of one
    type without help, and `Eq`'s and `Ord`'s dictionaries are empty. A `Float` orders by
    IEEE 754's total order, as coverage.md asks, and equals by IEEE 754's `==`; a map equals
    another with the same entries in any order.
  - `Show`'s dictionary holds a hidden `debug` after `show`: the form a value takes inside
    another's. A `String`'s `debug` is quoted with escapes; every other type's is its
    `show`, and a written `impl Show` gives both. A derived `Show`, a list's and a map's
    show each part's `debug`, so `Some("tea")` shows as `Some("tea")` and
    `["a", "b"]` as `["a", "b"]`.
  - `Json`'s dictionary holds the conversions to and from `json.Value` that a derive
    writes, and `IntoResponse`'s the conversion to a `Response`, since converting needs the
    type's shape.
- **Consequences:** Nothing a program can write changes: the hidden methods have no names in
  Mori. If a later decision lets a program implement `Eq` or `Ord` itself, their
  dictionaries gain the method it writes and comparison stops being purely structural.

## D0072 · Decimal arithmetic

- **Status:** accepted
- **Context:** coverage.md gives `Decimal` exact `+`, `-` and `*`, comparison, `places()`
  and `to_fixed`, and has it show with its places as written, and the prelude's table
  (D0064) gives it `/` and `%` as well. bank-transfer needs `0` to equal `0.00d`. Nothing
  says how many places a result has, how `/` ends a quotient that never terminates, or how
  `to_fixed` breaks a tie.
- **Decision:** A `Decimal` is an exact number with a count of places: the digits after the
  point as written (`12.50d` has 2), or as arithmetic gives them.
  - Equality and order compare values, so `0d == 0.00d`; a map sees them as one key.
  - It shows with its places: `12.50d` shows as `12.50`, `2d` as `2`.
  - `a + b` and `a - b` have the larger of the two counts; `a * b` has their sum.
  - `a / b` has the larger count, and more if the exact quotient needs them, up to 20
    places in all; a quotient that needs more is rounded there, half to even. `a % b` is
    `a - b * q`, with `q` the quotient truncated toward zero, as for `Int`; it has the
    larger count. Dividing by zero crashes.
  - `to_fixed(n)` rounds to `n` places, half to even, as `Float`'s does, and pads with
    zeros: `12.5d.to_fixed(2)` is `"12.50"`.
  - `Int.to_decimal()` has no places; `String.to_decimal()` reads `-12.50` with the places
    written.
- **Consequences:** Money keeps its cents through `+`, `-` and `*`, and division ends
  rather than crashing. Half to even avoids the upward drift that rounding half up gives a
  long sum of rounded values. A program that wants another rounding writes it with `%`.

## D0073 · How deep calls can go

- **Status:** accepted
- **Context:** A crash prints the calls it was inside (PLAN.md, M7), and recursion that
  never ends must crash like any other bug rather than exhaust the machine. The design says
  nothing about how deep calls can go. In the interpreter, a very deep stack also slows
  every garbage collection, which scans the stack: endless recursion took minutes to fail.
- **Decision:** A process can be inside at most 1,000,000 calls at once. The call that
  would go deeper crashes with "the stack overflowed", and its trace shows where. A trace
  writes a line that recursion repeats once, with a count, and keeps only the two ends of
  a trace longer than 24 lines.
- **Consequences:** Endless recursion fails in about a second. A program recursing a
  million calls deep, such as a non-tail-recursive walk over a list that long, crashes
  and should loop instead. A compiled backend may change the limit; it is a property of
  the runtime, not of the language.

## D0074 · The JSON form of a variant type

- **Status:** accepted; Josh approved it at the M7 gate. D0153 leaves an opaque type's form for writing
  only, and lets any type write its own `impl`
- **Context:** `derive(Json)` is built in (D0057) and the prelude's `Result` derives it,
  but only records and `Option` have a JSON form (coverage.md, std/json). A program that
  encoded a `Result`, or derived `Json` for a variant type of its own, reached an internal
  error. An opaque type had no form either.
- **Decision:**
  - A constructor without fields is its name as a string: `Dot` is `"Dot"`.
  - A constructor with fields is an object with one key, its name. The value is the field
    when there is one, and an array of the fields in order when there are several, since a
    constructor's fields are positional (D0007): `Line(2)` is `{"Line": 2}` and
    `Span(1, 4)` is `{"Span": [1, 4]}`. So `Ok(3)` is `{"Ok": 3}`.
  - Decoding reads the same forms back, and fails naming the constructor and field.
  - An opaque type's form is its value's (D0023): `Code("x7")` is `"x7"`.
- **Consequences:** This is the "externally tagged" form that Rust's serde writes by
  default, so other tools read it. A variant type's form changes if a constructor gains its
  first field or a second one; a program with a stable format to keep should write its own
  `impl Json`.

## D0075 · When an assignment reads its place

- **Status:** accepted; Josh approved it after the M7 review
- **Context:** A review of M7 found that `q.done.append(q.pending.remove(at: 0))` printed
  `[1, 2] [1]`: the item left `pending` and came back. Lowering read `q` before it computed
  the argument, then stored `done` into that old copy of `q`, which undid the `remove`.
  `q.done = [q.pending.remove(at: 0)]`, `t.total += t.left.remove(at: 0)` and
  `return self.items.remove(at: 0)` in a `var self` method lost changes the same way.
  D0029 says what these forms mean but not in what order their parts run.
- **Decision:**
  - An assignment `p = v`, a compound assignment `p op= v` and a `var self` call
    `p.m(args)` run in three steps. First the indexes inside `p` are computed, in the order
    written; then `v`, or the arguments in the order written; then `p`'s variable is read,
    the part that `p` names is changed, and the result is stored back. Nothing but the
    method or the operator runs during the third step, so nothing can change the variable
    between the read and the store.
  - Each index is computed once: `xs[next()] += 1` calls `next` once.
  - So `p op= v` reads `p` after computing `v`. It is `p = p op v` (D0029) except when
    computing `v` changes `p` itself. If `t.add_ten()` adds 10 to `t.total` and returns 1,
    then `t.total += t.add_ten()` leaves `total` at 11, keeping both changes, rather than 1.
  - `return v` in a `var self` method computes `v` before it reads `self`.
- **Consequences:** No change made while computing a value is lost to a stale copy, and
  splitting a statement into a `let` and an assignment never changes what it does. Swift
  orders a mutating call the same way: its access to the receiver begins after the
  arguments are computed. A value that is not a literal or a name is kept in a variable
  until the place is read, which costs a little in tight loops: the loops benchmark, whose
  inner statement is `a[i] += j % u`, runs about 4% slower.

## D0076 · The JSON form of a map

- **Status:** accepted; Josh approved it after the M7 review
- **Context:** D0064 gave `Map[K, V]` `Json` when `K` and `V` have it, but a JSON object's
  members are named by strings. A review of M7 found that `json.decode` of `{"7": "oak"}` as
  a `Map[Int, String]` returned a map whose key was the string `"7"`, so adding 1 to it
  crashed, and that `json.encode(%{ 7 => "oak" })` crashed. A `Map[Float, Int]` or a map
  keyed by records has no member name that reads back reliably. Go's `encoding/json`
  accepts string and integer keys. Josh chose that.
- **Decision:**
  - A map is a JSON object with a member for each entry, in the map's order. A map is
    `Json` when its values are `Json` and its keys are `JsonKey`, a prelude protocol that
    only `String` and the integer types implement. A `String` key is the member's name. An
    integer key's member name is its digits, as its JSON number would be written:
    `%{ 7 => "oak" }` is `{"7":"oak"}`.
  - Decoding reads each member name back as the key type, with the type's own checks:
    `{"300": true}` as a `Map[UInt8, Bool]` fails with
    `300: expected UInt8, found a number outside it`, and a name that is not an integer's
    digits fails with `expected an integer as the member's name`.
  - No program writes an `impl JsonKey` or `derive(JsonKey)` (E0100, E0097). A generic
    function that encodes a `Map[K, V]` bounds `K` by `JsonKey`.
- **Consequences:** Every map that type-checks as `Json` round-trips. A `Map[Float, Int]` is
  a type error that names `JsonKey` and why. A map with other keys converts through a list
  of pairs, which is `Json` when the pairs are. An opaque type over `String`, such as
  url-shortener's `Code`, cannot be a JSON key yet; a later decision could let such a type
  derive `JsonKey` from the type it wraps.

## D0077 · An actor's private functions are only called

- **Status:** accepted; Josh approved it after the M7 review
- **Context:** D0041 makes a plain `fn` inside an actor private: it runs in the actor and can
  change its fields. A review of M7 found that a handler could return such a function as a
  `() -> Int`, and its caller could then call it. A block inside a handler could also call
  one, though E0062 stops a block from assigning a field directly. D0043 gives a block
  copies of the values it uses, but a call reaches the actor's state as it is when the
  call runs. A function value or a block can leave the actor as a handler's result or in a
  message, and calling it there would change the actor's state from outside, during
  another message. M8 brings the scheduler, which decides how such code would run.
- **Decision:** An actor's private function is only called, by the actor's own handlers,
  functions and field initializers, and not from inside a block. Using its name as a value
  is E0101, as is calling it inside a block. `x |> f` calls `f` (D0025), so it is allowed.
- **Consequences:** Only the actor's own code touches its state, as the actor model
  promises. A handler that maps over a list with a private function uses a `for` loop. M8
  may allow a block that provably stays inside the handler, such as one passed to
  `List.map` and not kept, to call one.

## D0078 · A `Result` that nothing uses is a warning

- **Status:** accepted; Josh approved it after the M7 review. D0165 adds a warning for a statement
  that does nothing
- **Context:** A review of M7 ran `save()` followed by `print("saved")`, where `save`
  returned `Err`. The program printed `saved` and the checker said nothing. A `Result` is
  Mori's only way to report a failure (design: No null, no exceptions), so dropping one
  hides the failure. Rust warns on an unused `Result` in the same way, through its
  `must_use` attribute.
- **Decision:** An expression whose value nothing uses, and whose type is a `Result`, is
  warning W0004. That covers a statement of its own, the last value of a body that returns
  `()` (D0062), and a `match` arm or `if` branch whose value is dropped. `let _ = e` uses
  the value and so silences the warning. `try ref.m(...)` gives a `Result`, so dropping
  one warns; `send` is the form for a message whose reply nothing reads (D0041).
- **Consequences:** Every corpus program checks without the warning. An `Option` and
  other values may still be dropped silently. Mori has no attribute for marking a
  type's results as needing use, so the rule names `Result` itself.

## D0079 · url-shortener's `put` replies with the code it stored

- **Status:** accepted; Josh approved it after the M7 review
- **Context:** In the design's url-shortener, which the corpus runs as written (D0050),
  `Store.put` returned nothing, so `store.put(code, url)` was a cast (D0041) and returned at
  once. A review of M7 pointed out that `create` then answered `201 Created` before the
  store had saved the link, and would still answer it if the store crashed first. Ordering
  holds only per sender, and each HTTP request runs in its own process.
- **Decision:** `put` returns the code it stored, so sending it is a call that waits for the
  store's reply, and `create` answers with that reply. design.md's example and
  examples/url-shortener.mori change together. `store.put(code, url)` is still written as
  D0046 shows.
- **Consequences:** A `201` means the link is saved. The example no longer shows a cast
  inline; the table of sends in the design still does, with `limiter.reset()`. M8 should
  test a slow store with a call that times out, and decide whether a write whose call
  timed out may still happen and what a retry can assume.

## D0080 · A label that chooses an overload is written

- **Status:** accepted; Josh approved it after the M7 review
- **Context:** D0046 lets an argument that is a variable named like its label leave the
  label out, and noted that renaming the variable can change which label a call uses. A
  review of M7 showed the silent case: with `insert(_:at:)` and `insert(_:after:)`,
  renaming a local from `at` to `after` made `insert(0, at)` call the other function, and
  both programs checked. The missing-label error D0046 anticipated only helps when no other
  function fits.
- **Decision:** An argument may stand for its label as D0046 says, except where another
  function, method or handler of the same name, taking as many arguments, has a different
  label in that position. There the label must be written, or the call is E0102, whose fix
  writes it. The call still means the function the label names.
- **Consequences:** Renaming a variable never silently changes which function a call
  means: either the label was written, or no twin could take the renamed variable. Calls
  to a function without such a twin keep the short form; the corpus has none of the other
  kind.

## D0081 · How the M8 scheduler runs actors

- **Status:** accepted; Josh approved it at the M8 gate; D0087 drops a reply that comes after
  its deadline, even when the caller had not yet awaited it, and D0168 fails later calls to an actor
  that finished with `Finished`
- **Context:** M8 runs rate-limiter, kv-store, job-queue and traffic-light on a
  single-threaded scheduler. D0041 gives the shape of sends and crashes, but leaves open
  what happens to calls still in a crashed actor's mailbox, when an actor's state is made,
  when a call's 5 s start, what a crash report says, how a `Ref` shows (D0064 says only
  that it shows by identity), and how std/time's `ManualClock` behaves past `now` and
  `advance`.
- **Decision:**
  - `spawn` returns at once. The actor makes its state in its own process, before its
    first message, so its initializers can call other actors. A crash there ends it, and
    its report says it crashed while starting.
  - When a handler crashes, the call it was handling and every call still in its mailbox
    fail with `Ended(Crashed(reason))`, since each was sent to the life that crashed. A
    call sent after the actor ended fails with `Ended(Stopped)`, as D0041 says, and a cast
    to it is dropped. This is what Erlang's `gen_server:call` reports in each case.
  - A call's 5 s run from when it is sent. A task from `async` keeps that deadline, so
    awaiting it later than 5 s after the send fails with `Timeout` unless the reply came.
    A reply that comes after its caller stopped waiting is dropped.
  - An actor's crash is reported on standard error as `crash in Store#2 handling
    incr(_:): REASON`, followed by the trace that M7's crash reports print. A plain call
    or `await` that fails crashes the caller with `the call to Store#2's incr(_:) failed:
    REASON`, where `REASON` is the `CallError` as it shows, so the report names the actor,
    the message and the span.
  - A `Ref` shows as its actor's name and its number, `Store#2`. Actors are numbered from
    1 in the order the run spawns them, so the number is the same on every run.
  - The scheduler runs the process that became ready first. A process lets the others run
    when it waits, or after 2,000 calls and loop steps. With no timeouts, a program's
    output is the same on every run.
  - `Clock.sleep` waits only its own process. On a `ManualClock`'s clock it waits until
    another process advances that clock past the time. A sleep that nothing can end, when
    every other process waits too, crashes where it sleeps.
  - A `ManualClock` starts at its own zero. `advance` by a negative duration crashes the
    actor, since time that goes back would break every `Instant` already read.
- **Consequences:** A caller can tell a crash it raced, `Crashed`, from an actor it should
  have known was gone, `Stopped`. Calls stay deterministic because nothing depends on the
  real clock except timeouts and real sleeps. Phase 2's supervisors keep the mailbox across
  a restart (D0047), so queued calls then reach the new life instead of failing.

## D0082 · `Instant` has no `Show`, and `Bytes` show as their literal

- **Status:** accepted; Josh chose it after the M8 gate. It amends D0064.
- **Context:** D0064 gives `Instant` and `Bytes` a `Show` but no format, and the interpreter
  had neither, so a program that showed either was an internal error before it ran a line.
  An `Instant` counts nanoseconds from when its clock started: the start of the run for
  `env.clock`, zero for a `ManualClock`. Alone it means nothing, and on the real clock it
  differs on every run. rate-limiter and traffic-light show `clock.now() - start`, a
  `Duration`, never an `Instant`.
- **Decision:**
  - `Instant` implements `Eq` and `Ord` but not `Show`, as Rust's `Instant` has `Debug` only
    to print. Showing one is E0075, with a note to show the `Duration` between two
    instead. `dbg`, interpolation and `derive(Show)` on a type with an `Instant` field are
    errors alike.
  - `Bytes` show as the binary literal that builds them, each byte a decimal number:
    `<<1, 2, 255>>`, and `<<>>` when empty. That is how a derived `Show` writes a value, as
    the code that makes it, and it is what a failed assertion prints (D0039). `to_hex()`
    stays the way to get hex.
  - A test checks that every method of every built-in impl in D0064's table has a primitive,
    so a gap between the checker's table and the interpreter fails the build rather than a
    program.
- **Consequences:** A program cannot print a meaningless or run-dependent `Instant` by
  accident, and reaches for a `Duration`, which shows as `1500ms` (D0042). A record holding
  an `Instant` cannot derive `Show` until it writes its own. If a later milestone gives
  `Instant` a wall-clock reading, that type can have a `Show` of its own.

## D0083 · How a simulated run chooses, keeps time and settles

- **Status:** accepted; Josh approved it at the M9 gate; D0172 adds `--explore`
- **Context:** M9 builds D0048's simulation tests on the M8 scheduler (D0081). D0048 says
  a seed picks "the order of deliveries", that `sim.clock` moves only when every actor
  waits, and that `--seed S` replays a run, but leaves open what the seed chooses, what
  other clocks and call deadlines read inside a run, what counts as idle for `settle()`,
  which test `--seed` replays, where an actor's crash report goes when 200 runs crash one
  on purpose, and what an actor spawned outside a run is to the code inside it. The
  prelude also declared `Sim` with no fields, so `sim.clock`, which the design's example
  uses, did not check.
- **Decision:**
  - `Sim` is the record `{ clock: Clock }`, as `Env` is a record of capabilities.
  - Each `simulate` run has a scheduler of its own, which draws two choices from SplitMix64
    seeded by the run's seed: which ready process runs next, and how many calls and loop
    steps its slice lasts, half the time 1 to 8 and otherwise up to M8's 2,000, so a slice
    can end between any two steps of a handler. A message reaches its mailbox when it is
    sent, as in M8, so the seed varies the order processes run in and where they are
    preempted, not how long a message is in transit. Messages from one sender keep their
    order in every run.
  - A run keeps time of its own, starting at zero, which jumps to the next timer when no
    process is ready. Every clock but a `ManualClock`'s reads it, `sim.clock` and
    `env.clock` alike, and a call's 5 s deadline (D0081) and a sleep are measured on it.
    So no simulated run reads the real clock, and its timeouts repeat with its seed.
  - `sim.settle()` returns once no other process in the run is ready and no timer is
    pending: every other process waits for a message, or on a manual clock. A process
    waiting on a reply has its call's deadline pending, so `settle()` waits for the reply
    or the timeout. An actor that sleeps in an endless loop keeps `settle()` from
    returning.
  - Run `i`'s seed is the `i`-th number SplitMix64 draws from the FNV-1a hash of the test's
    name, the hash `forall` seeds from (D0039). `mori test --seed S`, where `S` is the 16
    hex digits a report prints, makes every `simulate` in the files run once, with `S`;
    other tests run as usual. The report line counts runs: `ok (200 runs)`, `ok (1 run)`.
  - A run that crashes, by a failed `assert` or otherwise, fails the test, and the rest of
    its runs are skipped. The failure adds a line after the crash's message: `in run 26 of
    100 (seed b9c770958d86303f); `mori test --seed b9c770958d86303f` replays it`.
    After the M11 review the command names the file, and the arguments a program was run
    with. A `simulate` in a script, outside any test, suggests `mori run --seed`, which
    replays it the same way.
  - An actor's crash report (D0081) in a simulated run is held until the run ends, and is
    written to standard error only if the run failed.
  - A run's actors stop when its block returns. Sending to an actor spawned outside the run
    crashes the sender, since that actor's run is waiting for this one to finish. A `Ref`
    carries its run, so refs of different runs never compare equal.
  - `simulate(runs: n)` with `n` below 1 crashes. Outside a test it runs, seeded from the
    empty name.
- **Consequences:** A failing interleaving reproduces from one seed, and the plain
  scheduler keeps its order, so M8 programs print what they printed. Simulation does not
  explore messages overtaking one another between different senders: a message sent in
  reply to another arrives after it in every run, as it does on one machine. Exploring
  delays in transit can come with network distribution, after version 1. Time in a busy
  loop does not move, so code that spins until a clock passes a time never ends under
  simulation; it must sleep instead.

## D0084 · How links, monitors and supervisors run

- **Status:** accepted; Josh approved it at the M10 gate. D0168 adds a way for a life to end, which
  no link carries
- **Context:** M10 runs D0047's links, monitors and supervisors, and chat-room with them.
  D0047 leaves open when a crash reaches the other end of a link, whether anything but a
  crash travels along one, what a crash a link causes reports, what the main program can
  link and monitor, what monitoring an actor that has already ended does, whether
  `demonitor` takes back a `down` already sent, how `OneForAll` stops the siblings it
  restarts, what counts as one restart, and when `Supervisor.start` takes its children.
  The last mattered at once: a supervisor that took its children in its own process, as
  D0081 has every actor make its state, left a moment after `Supervisor.start` returned in
  which a crash was not restarted in place and the calls queued for the child failed.
- **Decision:**
  - Each spawn or restart starts a life of an actor, and links and monitors belong to the
    life that made them (D0047). A life ends when a handler crashes, when a link ends it, or
    when its supervisor stops it to restart it beside a crashed sibling.
  - A link carries any end: when one end's life ends, the other's ends with the same
    reason, `Crashed` or `Stopped`. D0047 names crashes; a supervisor stopping a sibling is
    the one other way a life ends, and the sibling's linked helpers should end with it, as
    chat-room's history ends with its room. The end of a run stops every actor without
    signals. A request's process ends as an actor does, so what its handler linked to ends with it
    when it crashes or a link ends it. Once it has answered it has finished, and they go on
    (D0178).
  - Links, monitors and supervisors act when the crash happens, in the process that
    crashed, not when another process next runs. So a supervised child is never seen
    ended: a message sent to it after its crash waits in its mailbox for its next life.
    Restarts that one restart causes in turn, through a sibling's link, wait until it is
    done.
  - A life a link ends with a crash is reported as `crash in History#2: linked to Room#1,
    which crashed: REASON`, then `at` the `link` call. One a link ends with `Stopped` is not
    a crash and is not reported. The main program can link, and a link that ends it crashes
    the run in the same words, at the `link` call. Linking to oneself makes no link.
  - Only an actor with a `down` handler can monitor. The checker holds an actor that calls
    `monitor` to that (D0047); at run time `monitor` crashes the caller when it cannot take
    `down`, which covers a function called from such an actor, and the main program, which
    takes no messages. Monitoring an actor that has already ended sends `down` at once.
    `down` is a cast. `demonitor` also takes back a `down` its watcher has not handled yet.
    A `Monitor` shows as `Monitor#1`, numbered in the order its run makes them.
  - `Supervisor.start` takes its children before it returns, in the caller's process: it
    restarts at once a child that has already ended, supervises a child listed twice once,
    and crashes the caller if a child already has a live supervisor. A supervisor that its
    own supervisor restarts takes its children again the same way, in the process whose
    crash restarted it. This is the one exception to D0081's rule that an actor makes its
    state in its own process: a supervisor's state is the runtime's and runs no program
    code. `spawn Supervisor()` makes a supervisor of nothing.
  - The siblings `OneForAll` and `RestForOne` restart end with `Stopped`: the call each was
    handling fails with `Ended(Stopped)`, its monitors send `down` with `stopped`, and its
    links end their other ends. Like the crashed child, each keeps its mailbox for its next
    life.
  - Each crash a supervisor acts on is one restart, however many children its strategy
    restarts. A fourth within 5 seconds of the run's clock crashes the supervisor with
    `more than 3 restarts within 5s`: that child stays ended, the calls queued for it fail
    with its crash's reason, and the supervisor's other children end with the supervisor's.
    `restarts()` counts the restarts of the supervisor's current life.
- **Consequences:** A caller of a supervised actor sees its call fail only if the call was
  the one being handled when the actor crashed, never with `stopped`. Simulation explores
  no gap between a crash and its restart, because there is none. One crash can end many
  lives in one step, through chains of links, and a tree of supervisors restarts from the
  top down in that step. Supervisors cannot be written in Mori itself, since nothing else
  can act during another process's crash or adopt children before `Supervisor.start`
  returns; that is the price of never refusing a supervised actor's messages.

## D0085 · How `Mori.eval` checks, runs and budgets a plugin

- **Status:** accepted; Josh approved it at the M11 gate; D0086 closes three of the gaps its
  consequences name
- **Context:** M11 runs D0049's `Mori.eval`. D0049 says what a plugin may name and what
  comes back, but leaves open what code a plugin may import, how `T` from the caller's
  program meets the plugin's types, where the plugin's compile-time code runs, which of a
  plugin's processes its budget covers, what happens to a plugin whose caller goes away or
  that waits forever, and, as PLAN.md notes, how bytes are counted when OCaml's heap is
  shared. PLAN.md suggested counting the words a plugin allocates. That would stop
  plugin-sandbox's `spin` by bytes: each of its steps allocates about 8 words, so its 16 MB
  budget would be spent after about 250,000 of the 1,000,000 reductions its `.out` shows.
- **Decision:**
  - The code is checked as a script named `plugin.mori` in a program of its own, which can
    import `std/` modules and nothing else, since a plugin reads no file it was not granted.
    Its `env` is a record whose fields are the capabilities granted, by the names `Env` gives
    them: `stdio`, `clock`, `random` and `net`. `Env` has no field for a directory, so a
    `Dir` grant is `env.dir`. Naming an ungranted field is E0103, as are `print` and
    `stdin` without `Stdio`. Granting one kind of capability twice crashes the caller.
  - Lowering passes `T` to the primitive. A type from a `std/` module the plugin loads
    becomes the plugin's own; any other, such as one the caller defines or a type
    parameter, becomes a type the plugin cannot name, which only a value of every type,
    such as `None` or `[]`, fits. The last statement is inferred first and then compared
    with `T`, so `42` ends a plugin asked for an `Int64`. A mismatch is E0104, and a last
    statement that is not an expression, or no statement at all, gives `()`.
  - `Rejected` holds the errors, not the warnings, in source order, each `line` counted
    from the code's first. A crash is `Failed` with the crash's message.
  - The plugin has a process of its own, in the caller's run. The check runs there too, so
    a constant or `comptime fn` that never finishes spends the budget like a loop. The
    processes a plugin's processes spawn, at any depth, are the plugin's, and all of them
    stop, with `Stopped`, when it ends, whatever it ends with. A plugin also ends when its
    caller's life does, and when a plugin it is inside ends. A plugin's own `Mori.eval`
    counts against its budget as well as its own.
  - Reductions are the calls and loop steps a slice counts. A plugin may make exactly
    `reductions`; its slices are cut short so that the one more step ends it.
  - Bytes are the memory a plugin holds, estimated by sampling. While a plugin runs, the
    GC samples about one word in a thousand allocated (OCaml's `Gc.Memprof`). A sample
    taken while one of the plugin's processes runs counts from when its block survives a
    minor collection until the GC frees it, as 8,000 bytes on a 64-bit machine. Young
    garbage, most of what an interpreter allocates, never counts. What the compiler
    allocates while checking the plugin's code is not the plugin's. Both budgets are
    compared where slices end.
  - A budget of less than 1 crashes the caller. A plugin whose processes all wait for
    something that can never happen fails, so its caller goes on: when nothing in the run
    can move, the newest plugin still running fails with `it waits for something that will
    never happen: every process that could wake it is waiting too`.
  - `dbg` works in a plugin as anywhere. Crash reports from a plugin's actors place them in
    `plugin.mori`.
  - `mori check --plugin`, with `--grant` and `--returns TYPE`, checks a file as `Mori.eval`
    would, so E0103 and E0104 can be seen and tested without a host.
- **Consequences:** A plugin's authority is the list in the call and its time is bounded
  exactly. Its memory is bounded only roughly: a plugin within a sample or two of its
  budget can land on either side, the check runs only where slices end, so a single
  primitive that builds a huge value overshoots before it is stopped, and compile-time code
  is bounded by reductions alone. Live memory per process needs Phase 3's per-actor heaps.
  A function a plugin returns runs in its caller's process, outside any budget, with the
  capabilities the plugin had, and an actor a plugin returns has already stopped. Each call
  checks the standard modules the plugin imports again, which costs milliseconds.

## D0086 · Closing three gaps in a plugin's budget

- **Status:** accepted; Josh chose these fixes after the M11 gate
- **Context:** D0085's consequences name gaps in what a plugin's budget bounds. A primitive
  that builds a huge value, such as `"ab".repeat(1_000_000_000_000)`, ran before any check,
  since budgets were compared only where slices end; so did a loop that doubles a string,
  reaching 2^40 bytes in 40 steps of one slice. Compile-time code's memory went uncounted,
  because the sampler skipped everything the plugin's process did while it was being
  checked. And a function a plugin gave back ran in its caller's process, outside any
  budget, with the plugin's capabilities.
- **Decision:**
  - A primitive whose result's size comes from an argument, not from values the program
    holds, charges that size to the running plugins before building it: `String.repeat`,
    a range's `map` and `to_list`, `Float.to_fixed` and `Decimal.to_fixed`, `BigInt`'s
    `**`, and `random.Random.string`. A plugin that could not hold it ends with
    `OutOfBudget` in bytes before anything is built.
  - A range's `filter` and `fold` step through its numbers without building their list, as
    `for` does, so folding over a million numbers holds nothing.
  - A memory sample that takes a plugin over its budget ends the running slice at its next
    call or loop step, without counting the steps it skips, so the plugin stops within one
    allocation of its budget.
  - Only what the plugin's own process allocates while its code is checked and compiled is
    the compiler's. Its compile-time code runs in processes of its own, and their memory is
    the plugin's, like their time.
  - `Mori.eval[T]`'s `T` cannot be a function type or hold one, through tuples and type
    arguments: E0105, at the call, once the item's types settle. A type the caller defines
    may hold one, since no plugin can build it, and so may a type parameter. Where
    `Mori.eval` is named as a value and generalized, its `T` is a type parameter, which no
    function fits, so the plugin's own check refuses one there. `mori check --plugin
    --returns` refuses a function type too.
- **Consequences:** A plugin's memory is bounded to within about one allocation, and its
  compile-time code by both budgets. A primitive whose size an argument gives must charge it,
  which a new primitive of that kind must remember to do. A host that wants to run a
  plugin's code more than once calls `Mori.eval` again, with a budget each time. The
  estimate stays an estimate until Phase 3's per-actor heaps, and each call still checks
  the standard modules the plugin imports again.

## D0087 · A reply that comes after its deadline is dropped

- **Status:** accepted; Josh approved it after the M11 review
- **Context:** D0081 starts a call's 5 s when it is sent, and says that awaiting a task more
  than 5 s after the send fails with `Timeout` "unless the reply came". The scheduler set
  the deadline's timer only when the caller awaited, and took any answer that came before
  then. So a call's outcome depended on when its caller awaited it: a reply at 6 s gave
  `Timeout` to a caller that awaited at once, and the value to one that awaited at 7 s.
  `Task.await_all` awaits in order, so a task later in the list got extra time while the
  caller waited for an earlier one. The M11 review found this (its finding 1).
- **Decision:**
  - A call's reply or failure counts only if it comes before the deadline. One that comes at
    the deadline or after it is dropped, and the call fails with `Timeout`, whether or not
    the caller was waiting yet. A handler that crashes after the deadline gives `Timeout`
    too, not `Ended`.
  - A reply that came in time counts however late the caller awaits it: a task answered at
    4 s gives its value when awaited at 7 s.
  - The deadline is on the clock of the run that sent the call, whichever run is running
    when the answer comes.
- **Consequences:** A call's outcome depends on when its handler answered, not on when the
  caller looked, so moving an `await` cannot turn a timeout into a value. A timeout still
  means only that the caller stopped waiting: the handler may finish after it, so retrying a
  call that writes can write twice. Each answer reads the run's clock once.

## D0088 · `return` outside a function or block is an error

- **Status:** accepted; Josh approved it after the M11 review
- **Context:** The grammar allows `return` anywhere a statement goes, and a function's or
  block's `return` leaves it. Nothing said what a `return` among a script's statements
  means, and the checker accepted one with any value. At run time it escaped the script
  as an exception, so a checked script, or a plugin that `Mori.eval` had checked, crashed
  the interpreter. The M11 review found this (its finding 2).
- **Decision:**
  - A `return` that no function or block encloses is E0106: one among a script's
    statements, at any depth of `if`, `match` or `for`, or in a constant's value.
  - When it is the script's last statement, the fix removes it, since the script ends
    there anyway and a plugin's value is its last expression.
  - A script still has no early exit. One that needs to stop early puts the rest in an
    `if`, or its statements in a function.
- **Consequences:** No checked program raises a `return` outside a function, so the
  interpreter treats one as a compiler bug. Allowing an early exit later, with a plugin's
  `return` typed against `Mori.eval`'s `T`, would add to the language rather than change
  it.

## D0089 · Tasks and monitors belong to their run

- **Status:** accepted; Josh approved it after the M11 review
- **Context:** D0083 gives every `Ref` its run, so a simulated run cannot reach an actor
  outside it and refs of different runs never compare equal. Tasks and monitors had no
  such rule. A task from the outer run, awaited inside a simulation, got a timer on the
  simulation's clock, which timed the outer call out while its actor could not run. Each
  run numbers its monitors from one, so the first monitors of two runs compared equal,
  and `demonitor` of the outer one, inside a simulation, cancelled the inner one. The M11
  review found both (its finding 6).
- **Decision:**
  - A monitor carries the run that made it. Monitors of different runs never compare
    equal. It still shows as `Monitor#1`, numbered in its run.
  - Inside a simulated run, awaiting a task whose call went outside the run, and has not
    been answered, crashes: that actor's run waits for this one, so the reply cannot come
    until the run ends. The task is left as it was. A task answered already gives its
    answer anywhere.
  - Inside a simulated run, `demonitor` of a monitor made outside it crashes, as a send
    to an actor outside it does.
  - A task whose run has ended, and whose call was never answered, fails with
    `Ended(Stopped)`, since the run's actors stopped with it. `demonitor` of a monitor
    whose run has ended does nothing.
- **Consequences:** Nothing a simulated run does changes the run that started it, except
  through values it returns. A test that wants an outer actor's answer inside a
  simulation awaits it before the simulation starts.

## D0090 · Respelled JSON keys fail, and a Decimal's exponent is exact

- **Status:** accepted; Josh approved it after the M11 review
- **Context:** D0076 reads an integer key from its member's name, but left open what
  happens when two names give one key. `{"1": "oak", "01": "elm"}` decoded as a
  `Map[Int, String]` gave `{1: "elm"}`, dropping one member in silence. Separately, a
  `Decimal` written with an exponent was read through a `Float`, so
  `1000000000000000.01e0` lost its cents, and `1e-9` failed with "expected a number, found
  a number", because the `Float`'s own text had an exponent too. JavaScript writes small
  numbers such as `1e-7` that way. The M11 review found both (its finding 8).
- **Decision:**
  - When a member's name gives a key that an earlier member's name gave, decoding fails
    at the second, naming the first: `01: expected each key once, found the same key as
    "1"`. A name written twice in the text is still one member of the object that
    `json.parse` reads, whose value is the last written, as in JavaScript and Python.
  - A `Decimal`'s exponent moves its point, and every digit is kept: `1.5e2` is `150`,
    `1.50e1` is `15.0` and `1e-9` is `0.000000001`. An exponent outside -1,000 to 1,000
    fails with `expected a Decimal, found a number whose exponent is outside -1000 to
    1000`, so a short text such as `1e999999999` cannot ask for a billion digits. A
    `Float` reaches about 10^308, well inside the bound.
- **Consequences:** No member of a JSON object is dropped in silence by decoding to a map.
  Every finite number a `Float` can write decodes as the `Decimal` it means, without a
  `Float`'s rounding. `json.decode[Decimal]("1.5e2")` gives `150`, not `150.0`.

## D0091 · A script that ends on a cast is a warning

- **Status:** superseded by D0148; Josh approved it after the M11 review
- **Context:** A send to a handler that returns nothing is a cast, and a program stops its
  actors when its script ends (D0041). A script whose last line is
  `logger.log("done")`, with `on log(_ message: String)`, exits before the logger prints,
  and nothing says why. Changing the handler to return `Bool` makes the same line a call,
  which waits, so it prints. The M11 review found that one signature decides whether the
  last line runs, and suggested a warning that `send` silences.
- **Decision:** A plain send to a handler that returns nothing, as a script's last
  statement, is warning W0005, which names the handler. The fix writes `send`, which
  casts on purpose (D0041) and silences the warning. A note says that giving the handler
  a result makes the send a call that waits. Only the last statement is checked: casts
  before it may also go unhandled, but the warning on the last explains them too. A
  function's statements, `main`'s included, and code that `Mori.eval` checks are left out,
  since their last statement is not where the program ends.
- **Consequences:** No corpus program gets the warning. A script that casts as its last
  action, on purpose, says so with `send`.

## D0092 · How std/http runs over local sockets

- **Status:** accepted; Josh approved it at the M12 gate, and suggested a simulated
  network for later, so that `simulate` can test servers and clients from a seed. D0162
  refuses headers and URLs that would add lines, and D0163 limits what a slow client holds
- **Context:** M12 runs D0050's surface, so url-shortener and http-retry match their
  `.out` files. D0050 names the functions and two errors, and leaves open where a server
  listens and who may serve, how a request reaches the scheduler without blocking the
  other processes, what a `Response` holds for `header` to read, how `Status` and
  `http.Error` show, what fails besides a timeout and a refused host, and what happens
  under simulation. Each answer stays a stand-in until Phase 4 designs std/http.
- **Decision:**
  - The wire is HTTP/1.1 without TLS, one request per connection: a client sends
    `Connection: close`, and a server closes after its answer. Bodies are framed by
    `Content-Length`; a client reads an answer without one to the end of the connection.
    Chunked bodies are refused: a server answers 501, and a client fails.
  - A server listens on the loopback address only, so its `Net` must reach `localhost`,
    or `start` and `listen` give `NotAllowed("localhost")`. A port outside 0 to 65535, or
    one in use, is `Failed`. `listen` serves until the program ends.
  - Each connection gets a process of its own, in the server's plugin if it has one. It
    reads one request, calls the handler and sends the answer. A request's `path` is the
    target as sent, query included, and its method is matched in capitals. A head over
    64 KiB is answered 431, a body over 16 MiB 413, and anything malformed 400: a method or a
    header's name that is not an HTTP token, a control character in a path or, but for a tab, in a
    header's value, a folded header, and `Content-Length` headers that differ. Equal ones count
    once. A proxy in front of the server could read any of these in another way. A handler
    that crashes ends only its request: the crash is reported as an actor's is, `crash
    handling GET /path: ...`, and the client gets 500. So does a handler whose answer has
    a status outside 100 to 599.
  - `Response` is `{ status, headers: List[(String, String)], body }`. The builders set
    the headers their bodies need: `Content-Type`, and `Location` for `redirect`. A server
    sets `Content-Length` and `Connection` itself, in place of any the handler gave. The
    client's `Response` has every header the server sent, in order, and `header` returns
    the first with the name, in any case. It is written in Mori.
  - `Status` shows as its code and RFC 9110's reason phrase, `404 Not Found`, or as the
    code alone when it has none. `Response.text(_:status:)` crashes on a status outside 100
    to 599. The runtime's own answers, `not_found()` and the server's refusals, have their
    reason phrase as their body.
  - `http.Error` gains `Failed(String)` for every other failure: a URL that is not
    `http://`, a host that cannot be found or reached, a port that cannot be listened on,
    and an answer that is not HTTP. It shows as its message, as in `could not connect to
    localhost:9: connection refused`.
  - A `Client` is the `Net` it was made from. `only(hosts:)` keeps the hosts, in
    lowercase, that the `Net` already reaches, so narrowing twice keeps what both lists
    name. A host is compared whole, without its port. A request to a host outside the
    list fails before anything is looked up or sent.
  - A timeout counts from the call and covers connecting, sending and reading the answer.
    A request without one waits as long as the server takes, as `get(_:)` promises nothing
    else. Looking up a host's address blocks every process until it returns, and is not
    cut short.
  - Sockets are non-blocking. An operation that would block suspends only its process,
    which waits on the socket. While any process waits on one, the scheduler polls with
    `select` before each choice, so a ready socket's process takes its turn among the
    others, and when no process is ready it waits in `select` until a socket is ready or
    the next timer is due. A socket belongs to a process, and closes when that process's
    life ends, or when its run does.
  - A simulated run cannot use the network, since real timing would break its replay
    (D0083): starting a server or sending a request there crashes.
  - `derive(IntoResponse)` answers as D0050 says. A record or an opaque type names the
    type rather than a variant, a labelled field shows its label, and a type parameter
    needs only `Show`, which the answer shows it with.
- **Consequences:** Both corpus programs run in CI without the internet, and http-retry
  takes about 1.7 seconds. The design's server on port 8080 is reachable only from the
  same machine until Phase 4 gives `listen` a host. A slow client holds a request's process
  and socket for as long as it takes, since a server sets no timeout of its own. `select`
  limits a program to about a thousand open sockets, and a slow name lookup stalls every
  process; Phase 3's runtime can poll properly and look names up off the scheduler's
  thread.

## D0093 · The native runtime is C, in `runtime/`

- **Status:** accepted; Josh approved it at the M13 gate, and allows C++ and Rust in the
  runtime too when a need arises
- **Context:** A binary that `mori build` makes needs a runtime: allocation and reference
  counts, crashes, a stack, and the primitives. That code runs inside the compiled
  program, not inside the compiler, so it cannot be OCaml without linking OCaml's runtime
  and collector into every binary. CLAUDE.md allows C only in `native/`, only for the
  standard library's speed or FFI, and only with a record.
- **Decision:**
  - The runtime is C11, with GNU extensions, in `runtime/`. `mori.h` holds the value
    representation and the inline fast paths, `prims.h` declares each primitive, and the
    `rt_*.c` files do the work. `native/` stays for the compiler's own stubs.
  - `mori` carries the runtime's sources inside it, as it carries the error pages, and
    writes them beside the program's C for each build. The toolchain stays one file, plus
    a C compiler. Each build compiles the runtime again, which takes about half a second.
  - The C compiler is `$CC`, or `cc`. It runs with `-std=gnu11 -O3 -pthread` (`-O2` until
    the M14 gate, D0095), then `$CFLAGS`, and links with `-lm`. When it fails,
    `mori build` shows its messages and the command's name, and exits with 1.
  - The runtime's state is C statics: the count of live blocks, the globals, the random
    generator and the arguments. With one process to a binary until M17, nothing shares
    them.
- **Consequences:** Building, and so `dune runtest`, needs a C compiler. Ubuntu's
  runners have gcc. The runtime is checked by what it prints: `test/cram/build.t` compares
  built programs with `mori run`, and a unit test checks that each primitive in
  `lib/native/prim_table.ml` is one the interpreter has, and is declared in the runtime's
  headers. Caching the compiled runtime waits until the time matters.

## D0094 · How M13 compiles the pure core

- **Status:** accepted; Josh approved it at the M13 gate
- **Context:** M13 compiles programs with one process that need only numbers, text, lists,
  ranges and the types they declare (PLAN.md). The milestone's bullets leave open the IR
  between Core and C, the exact representation, which values the reference counts may
  skip, how a crash and a stack overflow look, and what `mori build` does with the rest of
  the language.
- **Decision:**
  - `lib/native` lowers Core to Nir, a first-order IR modelled on Lean's λRC. Every value
    is a variable bound once. A `var` becomes a parameter of the join points after it, a
    loop is a join point that jumps to itself, and a self tail call jumps to the start of
    its function (D0020). A lambda becomes a top-level function whose closure is a block
    holding its code and captured values (D0043). A local recursive function is lifted
    with its captured values as extra parameters, so no closure ever holds itself and
    counting needs no cycle collector. Only the definitions that `main` reaches are
    compiled.
  - A value is one word. With its low bit set it is an `Int` in 63 bits; with its low
    bits `10` it is `()`, `false` or `true`; else it points to a block. A block's 16-byte
    header holds its count, kind, tag, length and capacity. A count of 0 marks a static
    block, never freed: literals, constructors without fields, and capabilities. An `Int`
    outside 63 bits is a block of its own, so overflow is still checked at 64 bits, as
    the interpreter checks it. A list is a counted array. `a[i] = x` and `append` change
    it in place when its count is 1, and copy it otherwise.
  - Counting follows Perceus. A function owns its parameters, and each variable is dropped
    right after its last use. A branch drops what it leaves unused. Inside a closure's
    code, the closure and its captured values are borrowed. A primitive borrows its
    arguments unless the prim table says it consumes them, as `List.set` and `append` do.
    Reuse, drop specialization and inferred borrowing wait for M14.
  - A crash prints the interpreter's message and the place where it happened: `at
    file:line:col in fn`. It does not yet print the calls that led there (M15). It exits
    with 101, as `mori run` does, and `main`'s `Err` prints `error:` and exits with 1.
  - `main` runs on a thread with a 1 GiB stack, behind a guard page. A program that
    overflows it prints `crash: the stack overflowed` and exits with 101. Calls are not
    counted, so the limit is the stack's size, not D0073's million calls. D0073 leaves the
    limit to each runtime.
  - Globals are computed when first read, as in the interpreter. A global read while its
    own value is being computed crashes with the interpreter's message.
  - `--check-leaks` makes a binary that frees its globals when it ends and counts what is
    left. If any block is left, it prints `mori: N blocks were never freed` and exits
    with 102.
  - A program that uses something the backend lacks gets E0108, once for each missing
    piece at its first use, and no C. A family of primitives, such as regexes, maps, JSON
    or actors, is reported as the family. A use inside the standard library or a derived
    method is reported at the call or the `derive` through which the program reached it.
  - `mori build` refuses a file with neither `main` nor statements, since there is
    nothing to run. The binary is named after the source, without `.mori`, in the current
    directory, unless `-o` names it. `--emit-c` prints the C instead. `mori dump native`
    prints the Nir after counting, for golden tests.
- **Consequences:** Recursion the interpreter stops at a million calls can run when built,
  and recursion that overflows a 1 GiB stack in fewer calls crashes sooner. Both crash
  rather than hang. The table of primitives grows with each Phase 3 milestone. Until
  M14's drop specialization, the C drops values it knows are small `Int`s, which costs a
  test of the tag.

## D0095 · Ints the types know are plain integers in the C

- **Status:** accepted; Josh approved it at the M14 gate, with `-O3`
- **Context:** M14's gate asks for each CPU benchmark within 3× of its C version. Under
  D0094 every `Int` is a tagged word, so each `+` tests two tags, untags, adds, checks for
  overflow and tags again, and each variable holding one is counted, though counting an
  `Int` does nothing. With that alone, fibonacci ran at 4.4× and levenshtein at 20×.
  Core's variables carry their types, so the backend knows which ones hold `Int`s.
- **Decision:**
  - A new pass, Rep, decides how each Nir variable holds its value. A variable is a C
    `int64_t` when its Core type is `Int`, or when a literal, arithmetic on `Int`s, a
    count, a loop position or a call returning an `Int` gives it. A `Bool` or `()` is a
    tagged word as before, but never counted. Everything else is a tagged word, counted,
    as D0094 says. A join point's parameter with no type, and a function's result, start
    unknown and grow to what reaches them, until nothing changes.
  - An `int64_t` is tagged where a tagged word must hold it: in a block, a closure, a
    primitive on tagged words, or a call through a closure. It is untagged where it is
    read back. An `Int` beyond 63 bits becomes its own block when tagged, as before. A
    function called by name takes and returns `int64_t`s. A closure's code takes and
    returns tagged words, as `apply` passes them, and a top-level function used as a
    value gets a small wrapper that converts.
  - Arithmetic on `int64_t`s checks overflow at 64 bits and crashes with the
    interpreter's messages: `integer overflow`, `division by zero`, `negative exponent`.
    Comparisons, `min`, `max`, list reads and writes by an `Int` index, and `show` have
    unboxed forms. Two values whose type is `String` compare without asking their kind.
  - A second pass, Simplify, runs before counting. Since `Ord` has no methods, `min` and
    `max` of `Int`s no longer take a dictionary. It drops a `let` that nothing uses when
    its expression has no effect. Reading a global has no effect when its initializer
    only builds values, as a protocol dictionary's does; a constant's initializer could
    crash. It drops a join point's parameter that nothing reads, and the functions and
    globals the program no longer reaches.
  - A crash flushes the output and ends with `_exit(101)`. Nothing a crashed program
    holds is freed, and the C compiler need not keep alive a value that only code after
    the crash would have used, so a leak check at a crash, the sanitizer's included,
    would report noise.
  - Copying or freeing a list first checks, in one pass without a branch per element,
    whether any element is a block. When none is, as in a list of `Int`s, the copy is a
    plain copy and freeing counts nothing.
  - Added at the M14 gate, after Josh accepted this record, and invisible to programs: a
    list's header records when it is known to hold no block, `aux` set to `MORI_FLAT`.
    A copy learns it from the pass above, and `map` over a list or a range as it builds
    the list. Such a list is copied with `memcpy` and freed without that pass, and
    writing into it drops nothing. Writing a block into it, by `xs[i] = x` or `append`,
    clears it. It made levenshtein about 5% faster.
  - `mori build` compiles its C at `-O3`, not D0093's `-O2`. Building takes about 15%
    longer, and checked recursion runs about twice as fast.
- **Consequences:** The C for arithmetic reads like C, and `mori dump native` marks each
  unboxed variable `:int` and each uncounted immediate `:imm`. Nothing a program prints
  changes. Against their C versions at `-O2`, fibonacci 37 runs at 1.5×, levenshtein at
  3.0 to 3.1× and loops at 1.1 to 1.2×. The C version of fibonacci is faster than plain
  recursion because gcc rewrites its unchecked `+` with an accumulator, which needs `+` to
  be associative without crashing; checked arithmetic is not. At `-O2` the built fibonacci
  ran at 3.4×; at `-O3` gcc inlines the checked recursion into itself instead.

## D0096 · How M14 reuses memory, specializes drops and borrows parameters

- **Status:** accepted; Josh approved it at the M14 gate
- **Context:** M14 asks that a match that takes apart a value nothing else holds build its
  result in the same memory, that freeing a cell not ask its type, and that a function
  borrow the parameters it only reads (PLAN.md). Under D0094 a match reads each field with
  its own count, the drop of the value then frees it through the runtime's general
  release, which asks the block's kind and drops every field again, and every argument
  costs its caller a count and its callee a drop.
- **Decision:**
  - A new pass, Reuse, runs after Rc and Borrow. A drop of a value whose fields were read
    earlier on its path becomes a reset. If nothing else holds the value, the reset drops
    the fields no variable read and keeps the memory as a token. Otherwise it lets the
    value go, and the token is empty.
  - The first constructor, record or tuple built after the reset, on each path, is built
    in the token's memory when the memory has room for its fields, which the block's
    header says. Otherwise the token is freed and the block allocated. A path that builds
    nothing frees the token where it starts, so a reset with nothing to build is a
    specialized drop.
  - A field read in the same straight run as the reset, into a variable that until the
    reset is only looked at, is read without a count. The value keeps it alive until then.
    The reset hands such fields over if the value was the program's alone, and counts
    them if it was shared. Taking apart a cell that nothing shares then costs no counting.
  - A new pass, Params, runs before Rc and decides which parameters each function only
    borrows. A parameter is borrowed when its function never builds it into a value,
    returns it, passes it to a join point or to an owned parameter, or gives it to a
    closure or a consuming primitive. A self tail call may pass a borrowed parameter on in
    a borrowed parameter's place. A parameter that the function takes apart and then
    builds a block after stays owned, so that its memory can be reused, as Lean's borrow
    inference keeps a reset's variable owned. All start borrowed, and those that break the
    rule become owned until none does. A function called through a closure owns its
    parameters, and a function used as a value drops what it borrowed once it returns.
  - `mori dump native` shows `(reset x f…)`, with the fields it hands over,
    `(reuse token con#t …)`, and a borrowed parameter as `&x`.
- **Consequences:** Mapping a list that nothing shares allocates nothing: mapping a chain
  of 1,000 cells ten times makes 1,003 blocks in all. A token is kept across the calls
  between its reset and its reuse, so a recursion like `map` holds one cell for each level
  until it returns, as Perceus does. A field read in another branch than its reset's is
  still counted, then dropped by the reset. Perceus moves such counts into the branches;
  that is left for later. Passing a list down a recursion, as levenshtein's `distance`
  takes its two words, costs no count.

## D0097 · A loop that indexes lists by its counter checks their bounds once

- **Status:** accepted; Josh approved it at the M14 gate
- **Context:** After D0095 and D0096, levenshtein ran at 2.9× its C version, against the
  M14 gate's 3×. Its inner loop reads `curr[j - 1]`, which the step before wrote. For the
  C, gcc's predictive commoning keeps that value in a register. For Mori's it gives up,
  because something between the read and the write can leave the loop: a bounds check,
  the check that a written `Int` fits in 63 bits, the drop of the old element, the path
  that reads a wide `Int`, and a string comparison that calls the runtime, which gcc must
  assume writes memory. So each cell waits for the last one's write to come back from
  memory. Josh approved taking these out of the loop's common path at the gate.
- **Decision:**
  - A new step, Bounds, looks at each innermost loop as Emit writes its function. It
    takes a loop with a counter: a parameter that every jump back passes as `i + 1`
    where `i == last` was just found false, `last` fixed before the loop, as Lower writes
    each `for`. It takes the lists the loop reads or writes at the counter, at a value
    fixed before the loop or at a constant, each plus or minus a constant.
  - Such a list keeps its length through the loop when the loop only reads it, writes it,
    measures it or passes it on, to its next step or out of the loop, and what it holds
    as the loop starts is one parameter of the loop or one value from before it. A list
    the loop writes must be the loop's parameter and never counted on a path that stays
    in the loop, so it stays unique.
  - Emit writes such a loop twice, and one test as the loop starts decides which copy
    runs. The counter has not passed `last`; each list written is unique and holds no
    block (D0095's flag); each list read for `Int`s holds no block; and every index, from
    the counter's first value to `last`, is inside its list. When the test holds, the
    fast copy reads and writes those lists with no check, reads an `Int` as the plain
    integer it is, and writes without dropping the old element. Otherwise the general
    copy, the loop as before, runs.
  - A write in the fast copy that makes its list hold a block, an `Int` beyond 63 bits or
    a block of a generic type, clears the list's flag and goes on in the general copy,
    just after the write, to the loop's end. Its check comes after the write, so nothing
    between a read and the next write can leave the loop for code that goes on.
  - In the fast copy two strings are compared inline unless they have one length longer
    than a byte. Those go to `mori_strings_equal_long`, which C is told is `const`: what
    it reads, two strings' lengths and bytes, never changes while anything holds the
    strings, so gcc may treat the call as reading no memory the loop writes. An empty
    `asm` that takes the result right after the call keeps gcc from moving the call down
    past a drop that frees one of the strings, as it may move a `const` call.
  - A list literal sets D0095's flag when none of its elements is a block, as `map` does.
  - In `mori build --emit-c`, a versioned loop's copies are labelled `L<n>s` and `L<n>f`,
    and a write's way out of the fast copy `A<x>`.
  - The test is marked likely. Without the hint gcc gives each of its conditions even
    odds, and it can judge the fast copy cold and skip predictive commoning there: after
    `71cb6e0` changed the shape of `main`'s loops, levenshtein's 60 words took 18.2 ms
    rather than 15.1, until the hint brought them back to 16.1.
- **Consequences:** Nothing a program prints changes, and a crash happens where it did:
  an index outside its list fails the test, and the general copy crashes at it. gcc now
  keeps `curr[j - 1]` in a register, and levenshtein runs at 2.2× on all 88 words and 2.4
  to 2.6× on the first 60, down from 2.8× and 2.9×. The other benchmarks do not change.
  A versioned loop's C is about twice as long. A `while` loop, a loop over a list's
  elements, an outer loop, and a loop whose lists escape run as before. The `const` claim
  rests on strings never changing in place; a runtime that changed one would have to
  drop it.

## D0098 · Powers of sized integers and Decimals

- **Status:** accepted; Josh approved it at the M15 gate
- **Context:** D0045 reserves `**` for numbers. The checker accepted `"x" ** 2` and
  both runtimes failed internally on `let x: UInt8 = 3 ** 5` and `1.20d ** 2`.
  D0072 specifies the places of a product but leaves powers implicit.
- **Decision:** The base must have a numeric type. The exponent is an `Int`, and the
  result has the base's type. Sized integers check each multiplication in that
  type and reject negative exponents, as `Int` does. A Decimal power multiplies
  its places by the exponent, so `1.20d ** 2` gives `1.4400`. Any base raised to
  zero gives one, with zero places for a Decimal. Decimal uses the existing
  BigInt exponent bounds of 0 through 1,000,000. Only Float allows negative powers.
- **Consequences:** An invalid base or exponent type gives E0057. Overflow, a
  negative integer exponent or a power outside the exact types' bounds crashes
  at the expression. The interpreter checks the plugin's byte budget before
  computing a BigInt or Decimal power (D0086).

## D0099 · Which equal key a map keeps

- **Status:** accepted; Josh approved it at the M15 gate
- **Context:** `1.0d` and `1.00d` are equal keys (D0072), but they print with
  different numbers of places. Native `group_by` kept the first representation
  while the interpreter and ordinary assignment kept the last.
- **Decision:** Assignment, map literals, `Map.from_list` and `group_by` keep the
  position of the first occurrence and the key from the last. Assignment replaces
  the value. Grouping retains every element in input order. Removing a key and
  inserting it again creates a new entry at the end.
- **Consequences:** A group formed from `[1.0d, 3.0d, 1.00d]` by identity has keys
  `[1.00d, 3.0d]`. The choice affects iteration and display. Map equality and
  lookup still compare keys by value (D0071).

## D0100 · A compiled program for each regex literal

- **Status:** accepted; Josh approved it at the M15 gate. D0102 supersedes its byte
  sets, its case folding and its one-byte step after an empty match.
- **Context:** A native program needs the same matches and named captures as the
  interpreter's `re` library. M15 calls for compilation at build time. Generating a
  separate C matcher for each pattern duplicates the matching logic, and a backtracking
  implementation can take exponential time on a failed search.
- **Decision:**
  - `lib/native/regex_prog.ml` compiles a literal to instructions for a Pike VM.
    Generated C holds static arrays of instructions, byte sets and capture names.
    `runtime/rt_regex.c` executes them. The binary parses no patterns and links no
    regex library.
  - `lib/core/regex_bytes.ml` translates scalar values and character classes for both
    tiers. A range splits at UTF-8 width boundaries and around the surrogate gap.
    Consecutive characters with the same leading bytes share a prefix, so even
    `[\u{80}-\u{10ffff}]` takes few instructions. For a negated class we subtract
    excluded scalar ranges before translating the remaining ranges to UTF-8.
  - Both tiers keep `re`'s byte sets, case folding and anchors. For example, `\w` treats
    Latin-1 letters as word bytes, so it can take part of a UTF-8 character. The `i`
    flag folds ASCII and Latin-1 letters before set subtraction. Without `m`, `$`
    can also match just before a final newline.
  - The VM keeps threads in priority order, with at most one waiting at each read
    or match instruction. Each thread follows its own splits, saves, assertions and
    loop exits to reach those instructions. This gives leftmost-first matches and
    linear search time in the input length for a fixed pattern.
  - As in `re`, adjacent alternatives that start alike share their start. An empty
    iteration of an unbounded repetition cannot loop again. A greedy loop tries
    ways to take text first, then exits with the captures of the first empty
    iteration. A lazy loop tries to exit first. After an empty match, `find_all`,
    `scan` and `replace(matches:with:)` advance by one byte.
- **Consequences:** A negated class now excludes its non-ASCII items in both tiers.
  Previously `[^é]` raised an exception in the interpreter, and `[^aé]` ignored
  `é`. A named group inside `{0}` remains available as an optional capture that
  is always `None`, even though `re` drops the group. The native tests exercise
  these cases and compare the two matchers.

## D0101 · Native crash traces

- **Status:** accepted; Josh approved it at the M15 gate
- **Context:** D0094 printed the innermost source location. M15 asks for D0073's
  full trace, including calls through closures and built-ins. C stack frames can
  disappear during optimization and do not describe calls in Mori source.
- **Decision:** Generated code pushes a pointer to the source location just before
  each call and restores the previous depth on return. A primitive that calls
  Mori keeps its site for the callback. A self tail call jumps within the current
  frame. The runtime's call to `main` counts toward depth but has no source line.
  The stack holds up to one million calls, plus one slot for the crash itself.
  Repeated locations print once with a count. Above 24 distinct runs of locations,
  the report keeps the first 16 and last four with the omitted count between them.
- **Consequences:** The single-process runtime reserves about 8 MB of address space
  for the pointers and touches pages as the stack grows. D0094's guard page remains
  a fallback. Exceptionally large C frames can exhaust the 1 GiB stack before the
  call limit, in which case the runtime reports stack overflow without a trace.
  Each call costs a load and three stores: fibonacci(40) built went from 0.22 s to
  0.29 s, while levenshtein, mostly loops, did not change measurably.

## D0102 · Regexes match whole scalar values

- **Status:** accepted; Josh asked for the fix after the M15 review and approved it
- **Context:** D0100 kept the `re` library's byte rules in both tiers. `re` treats
  Latin-1 letters as word bytes, so `\w` took the first byte of a UTF-8 character:
  `"café".scan(/\w+/)` gave `caf` followed by the byte `0xC3`, a `String` that is not
  UTF-8. The `i` flag folded Latin-1 bytes, so `/é/i` matched half of U+3A40 and never
  matched `É`. After an empty match the search moved on one byte, so
  `"né".replace(matches: /x*/, with: { _ -> "-" })` put `-` between the bytes of `é`.
  `re` judges `\b` by its own word bytes, so the interpreter could not fix this while
  it matched with `re`.
- **Decision:**
  - `\w` is ASCII letters, digits and `_`, and `\W` is every other scalar value. `\b`
    and `\B` judge the scalar values on either side by `\w`. The `i` flag folds ASCII
    letters only, as `String.lower()` and `upper()` change only ASCII letters.
  - A match starts and ends only between scalar values. After an empty match,
    `find_all`, `scan` and `replace(matches:with:)` move on by one scalar value.
  - Both tiers run the program that `lib/core/regex_prog.ml` compiles. The interpreter
    runs it on `lib/interp/regex_vm.ml`, a port of `rt_regex.c`'s machine, and no longer
    uses `re`. A property test checks the program against `re` on ASCII text, where the
    old rules and these agree.
- **Consequences:** Every match and capture is valid UTF-8. A non-ASCII letter is
  never a word character, so `/\bcaf\b/` matches in `cafés`, and `/é/i` does not match
  `É`. Unicode letters and case folding need tables of Unicode properties and are left
  for later. The interpreter's matcher steps through each byte with every live thread,
  where `re` built a DFA as it went. It skips text where no match can start, but a
  1.4 MB log searched with `\w+`, a date and a `^` pattern took 0.18 s in `mori run`
  against 0.04 s with `re`, and 0.09 s built.

## D0103 · The design describes what exists and marks what is planned

- **Status:** accepted; Josh approved it after the M15 review
- **Context:** `71cb6e0` rewrote much of `docs/design.md` with no record. Several
  passages described features no milestone had built as though they existed, and
  overstated what a signature guarantees. This record lists what changed, so each
  change can be kept or reverted on its own.
- **Decision:**
  - Authority. Principle 1 now says a signature shows where a function gets authority,
    not everything it can do. A closure, a record or an actor's `Ref` can carry a
    capability, so a signature no longer "proves" what a function reaches. The pitch
    that a dependency cannot do IO unless handed a capability became the Phase 4 plan
    for `mori add` and manifests.
  - Execution. The bytecode VM tier (`mori dev` with hot reload, `mori repl`,
    `mori attach`) and the WASM target left the architecture diagram. The interpreter
    serves development, as the Phase 3 scope settled at M13 says. Live development,
    WASM output, `new`, `add`, `fix`, `doc` and `spec` are listed as planned tooling.
    The locked decision that hot upgrades are dev-only in version 1 still stands.
  - Memory and scheduling. Principle 8 no longer promises no GC pauses: the interpreter
    uses OCaml's collector on one thread, and native code counts references. Per-actor
    heaps and the M:N scheduler are described as planned for M17 and M18.
  - The catch-all warning follows D0019: a final `_` arm over a variant type from your
    own package, not a match on an `Option` or a tuple that contains one.
  - New passages restate accepted records: `**` (D0098), map keys (D0099), slices,
    ranges (D0032), assignment order (D0075), block captures (D0043), and a table of
    collection costs in each tier.
  - The examples were rewritten to check against the current compiler: the URL
    shortener's code lengths, `transfer` taking a `Decimal`, the E0050 diagnostic in
    place of an E0412 that does not exist, and an `Int` typed-hole example.
  - The Phase 3 gate is now PLAN.md's: CPU benchmarks within 3× of C, every corpus
    program but plugin-sandbox the same built as run, and CI green.
- **Consequences:** The design reads as a specification of the bootstrap compiler plus
  a list of plans, so a reader can tell which is which. It no longer advertises a
  bytecode tier, WASM output or signature-level proof of effects. Restoring any of
  them, as a goal or a promise, needs a record of its own.


## D0104 · C functions are only called, and the interpreter refuses them

- **Status:** accepted; Josh approved it at the M16 gate. It settles what D0054 leaves open for M16.
  D0122 lets `mori run` and `mori test` call C.
- **Context:** D0054 says that calling an extern function needs `unsafe`, and names the C
  types and `Ptr[T]`. It does not say whether a C function can be a value, what the
  interpreter does with a program that calls one, how wide the C integer types are at run
  time, or how a pointer from `bytes.ptr()` keeps its bytes while reference counting frees
  a value after its last use rather than at the end of its scope.
- **Decision:**
  - A C function can only be called, as an actor's private function can (D0077): used as
    a value it is E0111, even inside `unsafe`, since the value could leave the block and
    be called anywhere. A call outside `unsafe` is E0110, whose fix wraps the call.
  - The ABI string is `"C"`; any other is E0109, from the parser, whose fix writes `"C"`.
  - Parameters and results take the sized integers, `Float`, `Bool`, `CInt`, `CUInt`,
    `CLong`, `CULong`, `CSize`, and `Ptr[T]` of one of those or of a `Ptr`. A result may
    also be `()`, C's `void`. Anything else, `Int` included, is E0112, as is `self`: an
    `Int`'s width is Mori's, not the platform's, so the declaration says which C type it
    means.
  - The interpreter runs `mori run`, `mori test`, comptime code and `Mori.eval`. Before
    any of them starts, each C function the code would call is E0113, at its declaration,
    so a plugin cannot reach C whatever it was granted. Declaring a C function that is
    never called is no error, and `mori check`, which runs nothing, reports none.
  - `CInt` is an `Int32` at run time and `CUInt` a `UInt32`. `CLong` is an `Int64`, which
    is an `Int`, on Linux and macOS, and an `Int32` on Windows; `CULong` is a `UInt64` or a
    `UInt32` to match. `CSize` is unsigned and as wide as a pointer. `from` crashes with
    "integer overflow" when the number does not fit, and `to_int()` when a `CULong` or
    `CSize` is past `Int`'s largest.
  - The `Ptr[UInt8]` that `bytes.ptr()` gives is the `Bytes` value itself, and a C call
    reads its address, so the bytes live as long as the pointer does. A pointer that C
    returns is its address, held as an `Int`.
  - A program's Core lists the C functions it calls, each with its C types and library,
    beside its definitions, which hold none of them.
  - `mori build` calls each through a wrapper that takes and gives Mori values, borrowing
    its arguments as a primitive does. The generated C declares the C function under a
    name of its own, bound to its symbol by an `asm` label, so a name a header the runtime
    includes already declares, such as `strlen`, does not clash. Each library `from` names
    is linked once, as `-l` and the name, in the order first used.
  - A program that calls C runs only built, so zlib-crc drops `requires: phase3` and the
    built corpus runs it; `mori run` on it is E0113.
- **Consequences:** D0054's promise that a pointer stays valid while its `Bytes` is bound
  now holds under reference counting. zlib-crc's `data` is last used by `data.ptr()`, so
  without the pointer holding it, its bytes would be freed before `crc32` reads them. The
  rule against C function values is stricter than D0054 and could be relaxed when
  callbacks arrive. `Ptr` has no operations, so how it holds an address is not
  observable.


## D0105 · A release build strips `dbg`, unused code and symbols

- **Status:** accepted; Josh approved it at the M16 gate. It settles M16's `mori build --release`.
- **Context:** PLAN.md says the release build "optimizes and strips `dbg`; overflow checks
  stay". Every `mori build` already compiles its C at `-O3` (D0095), so a release build
  needs its own meaning for "optimizes".
- **Decision:**
  - A release build lowers each `dbg(x)` to `x`: the argument still runs, and nothing is
    written. Overflow, bounds and the other checks stay, and so do crash traces.
  - The C is compiled at `-O3`, as every build's is. The linker drops the runtime code the
    program never calls and the symbol table, which only a debugger or a profiler reads:
    `-ffunction-sections -fdata-sections -Wl,--gc-sections -s`, or `-Wl,-dead_strip` with
    Apple's linker, which strips symbols only with its own tool. `cc -dumpmachine` says
    which linker the build has. `$CFLAGS` still comes last.
  - The benchmarks' binaries drop from 145 KiB to 23 to 27, and run as fast, measured on
    Linux at `1224e5c`.
  - Link-time optimization stays off. It cut the binaries to about the same size, but made
    levenshtein 15% slower on 60 words and 23% slower on 88, and fibonacci and loops no
    faster.
- **Consequences:** A dev build keeps its symbols, for `perf` and `gdb`. A release binary
  behaves as a dev one does except for `dbg`, so a program's output does not depend on
  which was built unless it writes with `dbg`.


## D0106 · `mori bindgen` writes what Mori can pass and lists the rest

- **Status:** accepted; Josh approved it at the M16 gate. It settles M16's `mori bindgen
  header.h`. D0109 settles the `pub extern` question it left open, and D0118 to D0121
  widen what it writes.
- **Context:** The design says `mori bindgen header.h` writes the declarations, and PLAN.md
  that it writes the functions whose types it can map and lists those it skipped. Neither
  says how the header is read, which of its functions count, or what each C type becomes.
- **Decision:**
  - The C compiler's preprocessor reads the header, `$CC -E` with `$CFLAGS`, so macros,
    includes and conditionals are those a build sees. bindgen then reads C's declaration
    syntax itself; GNU and Clang extensions that say nothing about C types, such as
    `__attribute__`, nullability and `restrict`, are dropped.
  - It writes the functions the header itself declares, as its line markers say, not those
    of the headers it includes, which belong to other libraries. Typedefs are followed
    wherever they are declared. So glibc's `math.h`, whose functions are declared in a
    header it includes, gives none.
  - It prints, to standard output, a comment naming the header, one `extern "C" from
    "LIBRARY"` block in which each function has a doc comment holding its C declaration,
    and a comment listing each function it did not write with why. `--from` names the
    library, as `-l` does; without it, the header's name is used, as for `png.h` and `-lpng`.
    `--from c` writes a block with no `from`, which means C's own library.
  - Types map as D0104 settles them: `int` to `CInt`, `long` to `CLong`, `size_t` to
    `CSize`, `intN_t` and `uintN_t` to the sized integers, `short` and `long long` to
    `Int16` and `Int64`, `double` to `Float`, `_Bool` to `Bool`, and a pointer to `Ptr` of
    its element. `void *` and `char *` become `Ptr[UInt8]`, the pointer `bytes.ptr()` gives.
    `size_t` and the fixed-width names are kept as names, because what they stand for
    differs by platform; other typedefs are followed to what they stand for on the
    machine running bindgen.
  - A function is not written when it takes or returns a struct, union or enum, a pointer
    to one, a function pointer, `float`, `long double` or a plain `char`, whose signedness
    differs by platform. Nor is one that takes a pointer to non-`const` data, since C may
    write through it and Mori's values never change (D0054); one that takes varargs or has
    `()` as its parameters; one the header defines or declares `static`, which no library
    holds; one whose `asm` label gives it another symbol; and one whose name begins with a
    capital letter, is a Mori keyword or begins with `__`.
  - A parameter keeps its C name, without leading underscores and with its first letter
    lowercase, and a Mori keyword gets a `_` after it. An unnamed parameter is `arg1`,
    `arg2` and so on.
  - A C function is private to the module that declares it, since the parser refuses
    `pub` on one. The block is therefore meant for the module whose safe functions wrap
    each `unsafe` call, as zlib-crc's are.
- **Consequences:** On zlib.h, bindgen writes zlib-crc's `crc32` declaration and a dozen
  more, and lists the stream and `gzFile` functions, which need structs, as not written.
  A library whose functions are declared across several headers is bound one header at a
  time. `pub extern "C" { ... }` parses and makes nothing public; whether it should export
  the C functions or be refused is left to a later record.


## D0107 · Native processes run on stacks of their own

- **Status:** accepted; Josh approved it at the M17 gate. It settles M17's processes, stacks
  and switching. D0111 gives every process, the main one included, a 1 GiB stack, and
  moves processes between threads. D0138 leaves an actor between messages without a stack.
- **Context:** PLAN.md gives each process a stack with a guard page and a few instructions
  of assembly to switch between them, so a process that waits parks and no function is
  colored. It does not say how large a stack is, how the next process is chosen, or what
  becomes of a handler's frames when its actor crashes.
- **Decision:**
  - The main process stays on the 1 GiB thread stack the runtime starts the program on
    (D0073). Each life of an actor gets a stack of its own: 256 MiB reserved with
    `MAP_NORESERVE` and a guard page below it, so only the pages it touches cost memory.
    A deep recursion in an actor crashes at D0073's million calls, as the interpreter's
    does, unless its frames are large enough to reach the guard page first, which reports
    the same crash.
  - `mori_switch` saves the callee-saved registers and the stack pointer and loads the next
    process's, in assembly for x86-64 and arm64. A process that waits switches straight to
    the next ready one, with no scheduler loop between, and an ended life's stack is freed
    by the process that runs after it.
  - The generated code counts a reduction at each function's entry and each loop step,
    only in a program that spawns actors. After 2000, the processes whose time has come
    wake, and the running one yields if another is ready, as the interpreter's slice does
    (Proc.slice). Both tiers used to look only for processes already ready, so an actor
    that never waited kept a sleeping process asleep for good, against the design's
    promise that a busy actor cannot starve the rest; both now wake the sleepers first.
  - Call deadlines, sleeps and a supervisor's 5 second window read the run's monotonic
    clock, the time since the program started.
  - On x86-64, a program with actors is compiled with `-fcf-protection=branch`, so its
    binary is not marked as supporting shadow stacks. The kernel can then never turn them
    on for it: a shadow stack would see `mori_switch` return on another stack and kill the
    process. Upstream glibc leaves shadow stacks off unless asked, but a distribution can
    turn them on for every marked binary.
  - A crash in a handler abandons the handler's frames: the process switches away and never
    returns to them. What only those frames held is never freed. A leak-checked build
    excuses what such a process left (D0108), and under AddressSanitizer the run ends
    without its leak check, since the C compiler may already have dropped a frame's
    pointer to a value no later code reads.
- **Consequences:** A thousand idle actors reserve 256 GiB of address space and use a few
  pages each. A crash leaks what its handler's frames held, which a long-running program
  with a supervisor restarting a child that keeps crashing would notice; unwinding the
  frames, or giving each life an arena, is left for later. M18 moves processes between
  threads, so the switch and its stacks carry over and only the choice of the next process
  changes.

## D0108 · Each actor owns its heap

- **Status:** accepted; Josh approved it at the M17 gate. It settles M17's "a message moves
  when the sender holds it alone and is copied otherwise". D0111 counts a Task and a
  `ManualClock` atomically, and D0112 shares a long String or Bytes instead of copying it.
- **Context:** Counts stay non-atomic only if no counted block is reachable from two
  processes, so that M18 can run them on different threads. The design says a message
  moves or is copied (design.md, Native actors), but not which values count as messages,
  what crosses as it is, or how a build can tell that the rule holds.
- **Decision:**
  - Each counted block is in one process's heap. A value that crosses to another process
    as a message, a reply, a spawn's header or a monitor's `down` moves the blocks the
    sender held alone, and copies, with all they hold, those it shares with something it
    keeps. A copy does not keep the sharing within a value: a list holding one string twice
    arrives holding two strings, as in Erlang.
  - Static blocks, literals and constructors without fields, cross as they are. A Task and a
    capability, `ManualClock` included, are where processes meet rather than values of one,
    and cross as they are too. A Task's reply is in its caller's heap; an actor that awaits
    a Task it was sent gets a copy.
  - What a constant computes at run time, such as an actor's behavior or a protocol's
    dictionary, is made static once computed, so every process reads it uncounted. Most
    constants are computed while compiling and are literals already.
  - The runtime frees what a process held, its state and its mailbox, in that process's
    heap, whichever process runs when that life ends. The runtime's own records, such as
    how each actor's last life ended, are in a heap of their own.
  - A leak-checked build writes each block's owner before it and counts each owner's live
    blocks. Each count checks that the process counting a block owns it, and fails the
    run otherwise, naming both. At the end, the blocks of processes that abandoned frames
    (D0107) are excused, and every other block must be freed.
- **Consequences:** Sending a large value the sender keeps costs a copy, and moving one
  costs a walk over it, as Erlang's sends do. M18's large `Bytes` and `String` values with
  atomic counts would cross as they are, as a Task does, and a Task and a `ManualClock` need
  locks or atomic counts once processes run on threads of their own. Every actor case in
  the cram tests, and kv-store, builds with leak checks.

## D0109 · `pub extern "C"` makes its functions public

- **Status:** accepted; Josh decided it after the M17 gate. It settles what D0106 left open.
- **Context:** The grammar allows `pub` before any item, `extern` blocks included, and the
  parser refuses it on a function inside one. Until now `pub extern "C" { ... }` parsed and
  made nothing public, so a C function could be called only in the module that declares
  it.
- **Decision:**
  - `pub extern "C"` makes each of the block's functions public, as `pub fn` does, so a
    module that imports its module calls one as `cmath.abs(n)`. A block without `pub` keeps
    its functions private. `pub` on one function inside a block stays E0035, whose note now
    points to the block's.
  - Everything D0054 and D0104 say of a C function holds through the module's name: a call
    needs `unsafe`, the function is never a value (E0110, E0111), and the interpreter
    refuses the call at its declaration (E0113). So a public C function runs only in
    `mori build`'s binary, which links each library a module it imports names.
  - `mori bindgen` still writes a plain `extern` block. Which functions a module shares is
    the author's choice, made by writing `pub`.
- **Consequences:** A module can bind a C library once and share it, as a raylib binding
  for M19 would, instead of every module declaring the functions it calls. The idiom of a
  small safe function around each `unsafe` call still keeps the C function's rules in one
  module, and a public block hands those rules to every caller.

## D0110 · Built programs wait on sockets in the system's poller

- **Status:** accepted; Josh approved it at the M18 gate. It settles M18's "sockets wait in
  the platform's poller" and how std/http's server and client run in a built program.
- **Context:** D0092 settles what std/http does, and has the interpreter poll its sockets
  with `select` before each choice of what runs. A built program needs the same behavior
  from C: where a server's processes come from, which heap a handler is in, what a narrowed
  `Net` is, and what waits on a socket.
- **Decision:**
  - A socket is non-blocking and held by the life of the process that opened or accepted
    it; the life's end closes it. An operation that would block arms the poller, epoll on
    Linux and kqueue on macOS and the BSDs, for one event, and parks its process on a wait
    that the event or its deadline's timer settles, whichever comes first. The scheduler
    asks the poller without waiting before each choice, as the interpreter does, and waits
    in it, up to the next timer, when no process is ready. So a program may hold as many
    sockets as the system lets it.
  - A server's acceptor and each request it answers are jobs: processes the runtime runs,
    numbered as the interpreter's are. The acceptor starts before the server listens, so a
    port that cannot be had still takes a number. Each job has a heap of its own: the
    acceptor holds a copy of the handler, and each request gets a copy of the acceptor's,
    as a spawned actor gets its header (D0108). A handler that captures a large value pays
    for a copy on each request.
  - A handler that crashes is reported as `crash handling GET /path: ...`, with its trace,
    and its job sends 500 before its life ends, abandoning the handler's frames (D0107).
  - `Net.only` makes a capability with one field, its hosts, which is copied between heaps
    as a record is. The program's own `Net` and the other capabilities have no fields and
    cross as they are. A `Server` is static, as a `Ref` is, so it crosses as it is.
  - A program that opens a socket ignores SIGPIPE, so writing to a client that has gone
    fails that write rather than ending the program.
  - Looking a host up parks only its process: the lookup runs on the blocking pool (D0113).
    In the interpreter it still blocks every process (D0092).
- **Consequences:** url-shortener and http-retry give their `.out` built, with leak checks
  on, and build-http.t builds every case of run-http.t but the plugin and the simulated
  run, which need `Mori.eval` and `simulate`. A `Server`'s record is never freed, a few
  dozen bytes for each `start`. Once processes run on several threads, the poller's
  sockets and waits need a lock.

## D0111 · Built programs run processes on a thread for each core

- **Status:** accepted; Josh approved it at the M18 gate. It settles M18's scheduler threads,
  run queues and stealing, and replaces D0107's stacks. D0116 revises which work an idle
  thread takes, and when one is woken for it; D0117 takes the one lock off casts and waits
  between messages, and D0138 off spawns.
- **Context:** D0107 runs every process on one thread. M18 runs them on a scheduler thread
  for each core, each with a queue of its own, taking work from the others when idle. The
  runtime was written for one thread: the current process, its reductions and its trace
  were globals, and a Task or a `ManualClock`, which processes share (D0108), was counted
  without atomics.
- **Decision:**
  - A built program has a scheduler thread for each core, or `MORI_THREADS` of them. The
    first is the program's own thread, and the rest start when a second process does. Each
    has a queue of ready processes. A process that waits switches straight to the one in
    its thread's queue that became ready first. A thread whose queue is empty takes the
    oldest entry from the longest queue of another, and one with nothing to take waits on a
    stack of its own: one such thread keeps time, waiting in the poller for the next timer
    or socket (D0110), and the others sleep until a process is ready.
  - Every stack, the main process's included, is a region of 1 GiB reserved with
    `MAP_NORESERVE`, aligned to its size, with a guard page at the bottom. A record at its
    top says which process runs on it, its reductions, its trace and which heap it counts
    in. Code finds the record by masking the stack pointer, so what a process reads as its
    own moves with it between threads. A thread-local variable would not: a compiler may
    keep a thread-local's address across a call, and the call may return on another
    thread. Every process reaches D0073's million calls before its guard page, as the main
    process did.
  - One lock guards what processes share: queues, mailboxes, lives, timers and sockets. A
    process takes it only inside the runtime, never while its own code runs, and holds it
    across a switch, so the process switched to goes on holding it.
  - A life that ends ends others through its links and its supervisor, at once and in
    order, as the interpreter does. Before such a cascade, the thread running it waits
    until every other thread is at a safe point, waiting for the lock at the end of a slice
    or at a call into the runtime. A process whose life ended while it was stopped leaves
    it there. A crash with no links, supervisor or children waits for no one.
  - A Task and a `ManualClock` are shared: their count is negative and changes atomically,
    and a shared block is never unique. When a Task's last reference goes in another
    process than its caller, it goes onto a list of the caller's, which frees it in its own
    heap the next time it runs, or when its life ends.
  - An actor waiting between messages holds nothing on its stack. Once 8192 stacks are
    mapped, or mapping one fails, the next process that needs a stack takes the one of the
    actor that has waited longest, and that actor starts again on a fresh stack, with its
    state, when a message comes.
  - A global computed at run time is computed by the first process to read it, and others
    reading it meanwhile wait. Reading one whose computation is in the reader's own process,
    or in a life that ended, is the crash it was on one thread.
  - A printed line is written under its stream's lock, so lines from different processes
    never interleave.
  - Built with `MORI_THREADS=1`, a program runs its processes in the interpreter's order.
    The cram tests compare built and run on one thread, and run each case again on four,
    except the cases whose output depends on which of two ready processes runs first.
    rate-limiter and traffic-light had such a race: each moved its manual clock while an
    actor could still read the time it held before, so each now waits for the actor with a
    call first.
- **Consequences:** A thousand idle actors reserve a TiB of address space, within x86-64's
  128 TiB; a system that does not overcommit memory maps fewer stacks, and idle actors give
  theirs up sooner. One lock bounds how far sending scales: build-stress.t's 800,000 sends
  take 0.2 s on one thread and 0.7 s on four, since each send takes the lock. A lock per
  queue and per mailbox is left for a program that needs it. A long C call holds a cascade
  back until it returns, since its thread reaches no safe point, and C code calling into
  Mori from a thread the runtime did not start is not supported. The arm64 and macOS paths
  compile but are untested. ThreadSanitizer's own call stack holds about 200,000 frames, so
  a recursion to D0073's limit crashes inside it; CI runs build-stress.t under it and every
  build test under AddressSanitizer.

## D0112 · Long Strings and Bytes are shared between processes

- **Status:** accepted; Josh approved it at the M18 gate. It settles M18's "large `Bytes` and
  `String` values shared between actors carry atomic counts".
- **Context:** D0108 copies what a sender keeps of a value it sends, so sending one long
  string to a hundred actors makes a hundred copies of it. D0111 already counts a Task and
  a `ManualClock` atomically, with a negative count.
- **Decision:**
  - A String or Bytes of 64 bytes or more that crosses to another process while the sender
    keeps it is shared rather than copied: its count turns negative and atomic, and from
    then on it crosses as it is, as a Task does. 64 bytes is where Erlang keeps a binary off
    the process heap with a count of its own.
  - One the sender held alone moves, as before, and keeps its plain count. A shorter one is
    copied.
  - Neither kind changes once made, so no process writes a shared one, and the last to drop
    it frees it, on whichever thread it runs.
  - Only a move shares, since only the process whose heap a block is in may change how it
    is counted. An actor that awaits a Task it was sent still copies the reply, which is in
    the caller's heap.
  - A leak-checked build counts shared blocks apart from every heap, and they must all be
    freed by the end. When any process abandoned frames (D0107), they are excused, since
    those frames may have held them.
- **Consequences:** Sending a long string the sender keeps costs a walk to it and no copy,
  and each count of it from then on is atomic. Only the String or Bytes itself is shared:
  the list or record around it is still copied, so a list of many short strings costs what
  it did. build-stress.t's payload is shared by 100,000 relays across eight threads under
  ThreadSanitizer.

## D0113 · Blocking calls run on a pool of their own

- **Status:** accepted; Josh approved it at the M18 gate. It settles M18's "blocking FFI calls
  and name lookups run on a separate pool" for name lookups; D0114 settles which C functions
  a program sends there.
- **Context:** A C call blocks the thread it runs on. On a scheduler thread (D0111), a call
  that waits on the network, as `getaddrinfo` does, holds up every process queued behind
  it. BEAM runs such calls on dirty schedulers, threads apart from the ones that run
  processes.
- **Decision:**
  - A built program has a pool of threads apart from its schedulers. A call made there
    parks its process, as a socket wait does, and a pool thread runs it. When it returns,
    the process is ready again, on a scheduler thread. The pool starts a thread whenever a
    call comes and every pool thread is busy, up to 64, and an idle one waits for the next
    call.
  - A pool thread runs plain C only: it never touches a Mori value or runs a process, so a
    thread stopping the others before a cascade (D0111) never waits for it.
  - std/http's client looks a host up on the pool. A request's timeout covers the lookup:
    one that has not returned by then fails the request with `TimedOut`, and what it finds
    is freed when it comes.
  - A run whose processes all wait is not stuck while a call is on the pool, since the
    call will wake its process.
- **Consequences:** A slow lookup parks only its process. A call costs two handoffs between
  threads, some microseconds, which a lookup dwarfs. A call whose process stopped waiting
  runs until it returns, since C cannot be stopped midway. build-http.t looks `localhost` up
  on the pool on one thread and on four, under AddressSanitizer and ThreadSanitizer too.

## D0114 · `blocking fn` runs a C function on the blocking pool

- **Status:** accepted; Josh chose `blocking fn` during M18, over a `blocking` block, every C
  call on the pool, or none, and approved the rest at the M18 gate. It settles M18's
  "blocking FFI calls run on a separate pool", which D0113 left open.
- **Context:** A C call runs on the thread that makes it. One that blocks, waiting on the
  network or a disk, holds a scheduler thread and the processes queued on it, and stops a
  cascade that waits for every thread (D0111) until it returns. Sending every C call to the
  pool would cost each one a few microseconds of handoff, which a loop calling a small C
  function cannot afford. BEAM marks each NIF that may block as dirty.
- **Decision:**
  - In an `extern` block, `blocking fn` declares a C function that may block. `blocking` is
    not a keyword: it means this only before `fn`, and only in an `extern` block. Before any
    other function it is E0114, whose fix removes it.
  - A built program runs a `blocking fn` on the blocking pool (D0113): its wrapper converts
    the arguments to C values in a record on the heap, the process parks while a pool thread
    calls the function, and the wrapper converts the result back once it returns. The record
    is on the heap so that a process whose life ends while it waits leaves nothing the pool
    thread writes to.
  - In an actor kept on the main thread, a `blocking fn` runs where the actor is, on the main
    thread (D0115).
  - A call has no deadline, as a plain C call has none.
  - The interpreter refuses a `blocking fn` as it refuses any C function (E0113). `mori
    bindgen` writes plain `fn`: whether a function blocks is the author's knowledge, not the
    header's.
- **Consequences:** build-threads.t shows a nap declared `blocking fn` letting another actor
  answer on a single scheduler thread, and the same nap declared `fn` holding the thread
  until it ends. A C function that calls back into Mori is not possible yet, so a pool thread
  runs plain C only.

## D0115 · An actor that declares `MainThread` keeps to the main thread

- **Status:** accepted; Josh chose the marker protocol during M18, over a capability passed at
  spawn or a `main actor` keyword, and approved the rest at the M18 gate. It settles M18's "a
  program can keep an actor on the main thread, with its C calls".
- **Context:** Some C libraries must be called from one thread, the program's first: OpenGL
  contexts and macOS windowing among them. D0111 moves processes between threads at every
  wait.
- **Decision:**
  - The prelude declares `protocol MainThread {}`, with no messages. An actor that declares
    it, as `actor Window: MainThread`, runs only on the program's main thread, the one its
    `main` started on, and so do its C calls, `blocking fn` ones included. Other actors and
    the main process run on every thread, the main one included.
  - The main thread's scheduler keeps such actors in a queue of their own, which no other
    thread takes from, and runs whichever of that queue's and its own queue's processes
    became ready first. A thread that readies one wakes the main thread if it rests.
  - The interpreter runs every process on one thread, so `MainThread` changes nothing there,
    and a program that declares it runs in both tiers.
  - A restarted actor keeps its behavior, and so stays on the main thread.
- **Consequences:** build-threads.t's C library sees all 500 calls from a window that
  declares `MainThread` come from the main thread while sixteen spinners run on four
  threads; without the declaration, most come from other threads. A busy process on the main
  thread, or a long C call there, delays the kept actors until its slice ends or the call
  returns. Declaring `MainThread` needs no capability: it chooses where an actor runs, not
  what it may do.

## D0116 · Idle threads take only work to spare

- **Status:** accepted; Josh approved it after M18, before M19. He asked for the scheduler
  work once the messaging benchmark showed built programs slowing as threads were added. It
  revises D0111's stealing.
- **Context:** Under D0111, a process made ready woke a resting thread, which took it from the
  queue of the thread that made it ready. In bench/ring.mori, one token passed around 1,000
  actors took 0.11 s for a million hops on one thread and 1.3 s on 32: the token moved to
  another thread at nearly every hop, and its million hops put a thread to sleep, and woke
  one, more than two million times. Go's run on 32 threads did so 3,806 times, in 0.10 s.
  Go runs a goroutine that the running one made ready on the same thread, and wakes
  another thread only for work to spare, one at a time.
- **Decision:**
  - A process made ready stays in the queue of the thread that made it ready. Another
    thread takes only work to spare: the oldest entry of a queue that holds two or more, or
    an only entry its thread will not run next, because the process before it was
    preempted at its slice's end or because a thread that runs no process made it ready.
    A thread that runs out takes such work from the longest queue that has some.
  - A resting thread is woken only when work to spare appears, and only if no thread woken
    already has yet to look for it. One that finds work wakes the next if more is left.
  - On one thread nothing changes, so a built program still runs its processes in the
    interpreter's order there.
- **Consequences:** The one-token ring takes 0.14 s on 32 threads rather than 1.3, and 100
  tokens on 1,000 actors take 0.10 s rather than 1.2, faster than one thread. A process made ready waits for the one that made it ready to
  wait or end its slice, so behind a long plain C call it waits for the call, as a process
  on the main thread does (D0115): a C function that may run long is declared `blocking
  fn` (D0114). More threads still help little where many tokens pass at once, since every
  hop takes the runtime's one lock, which a switch holds: D0117 takes it off that path.

## D0117 · Casts and waits between messages take no global lock

- **Status:** accepted; Josh approved it after M18, before M19. It does what D0111's
  consequences left for a program that needs it, a lock per queue and per mailbox, for the
  path a message takes from a cast to the handler that receives it. D0138 does it for spawns.
- **Context:** After D0116, one token around 1,000 actors ran as fast on 32 threads as on one,
  but many tokens at once did not gain from threads: 1,000 tokens around 8,000 actors took
  0.51 s on one thread, 0.25 on four and 0.56 on 32, where Go took 0.12 on one and 0.027 on
  32. Every hop took the runtime's one lock twice, to cast and to wait for the next message,
  and held it across the switch to the next process, so the threads took turns.
- **Decision:**
  - A mailbox has a lock of its own, and so does each thread's queue of ready processes:
    spinlocks, held for a few instructions. A life's start and end, which decide whether a
    cast is delivered, take its mailbox's lock too.
  - A cast to an actor not kept on the main thread takes only those locks while no thread
    stops the others: it moves its arguments to the actor's heap, appends to the mailbox,
    and queues the actor on its own thread if the actor waited. Only waking a resting
    thread, for work to spare (D0116), takes the runtime's lock.
  - After a cast's handler, an actor waits for its next message the same way while no
    thread stops the others, no socket waits, the main process has not ended, and no timer
    is due; a thread reads the clock for that at one such wait in 64, so a due timer waits a
    few microseconds at most. Otherwise it takes the lock, and timers, sockets and the end
    of the run are handled as before.
  - Calls, replies, timers, spawns, links, supervisors and actors kept on the main thread
    take the lock as before.
  - A switch carries the lock only when the process leaving holds it. The process arriving
    takes the lock, or lets go of it, to hold it as it did when it stopped.
  - A process marks itself as switching before anything can queue it without the lock, and
    the thread that switched away from it clears the mark once its stack is left. A thread
    waits for the mark to clear before it runs a process. A thread whose own process is
    switching waits for nothing: it hands a process still being left, or one that needs a
    stack, to its home, which takes the lock first. So these waits cannot form a circle.
  - A thread that stops the others raises a flag that sends every cast and wait to the
    lock, where they stop as before, and lowers it as it lets go of the lock.
  - The idle actors whose stacks may be taken are listed only once 4096 stacks are mapped,
    under a lock of their own, by the thread that has left the actor.
- **Consequences:** 1,000 tokens around 8,000 actors take 0.091 s on four threads and 0.13 on
  32, rather than 0.25 and 0.56. 100 tokens around 1,000 take 0.030 s on 32 threads, as Go
  does, and one token takes 0.090 s for its million hops on any number of threads, rather
  than 0.11 to 0.14, since its waits no longer read the clock at every hop. build-stress.t's
  relays take 0.15 s on one thread and 0.19 on four, rather than 0.22 and 0.29. A hop costs
  a few atomic operations more on one thread, and with more than 4096 stacks mapped, two
  takes of the idle list's lock, so 8,000 actors on one thread take about 5% longer. A
  program with a socket waiting takes the lock at every wait, so a server gains only on
  its casts. build-stress.t now crashes supervised relays while tokens pass, on one
  thread and on eight, and CI runs it under ThreadSanitizer.

## D0118 · C structs are records an `extern` block declares

- **Status:** accepted; Josh approved it at the start of M19. It settles M19's "C structs",
  which D0054 left for a program that needs them.
- **Context:** raylib passes its structs by value, as `ClearBackground(Color color)`,
  `DrawCircleV(Vector2 center, float radius, Color color)` and `Color GetImageColor(Image
  image, int x, int y)` do. Other libraries take a struct through a pointer to const, as
  SDL's `SDL_RenderFillRect(renderer, const SDL_Rect *rect)` does, or return one through a
  pointer, as `localtime` does. D0104 lets a C function take only scalars and pointers, and
  D0106's bindgen skips every function that uses a struct.
- **Decision:**
  - An `extern` block may declare a C struct as a record type: `type Color = { r: UInt8, g:
    UInt8, b: UInt8, a: UInt8 }`. Its fields are in C's order, and each has a type C can
    take (D0104), `CFloat` (D0119), or another struct an `extern` block declares, held by
    value; anything else is E0112. The name is the program's own: C's tag or typedef does
    not matter, since only the layout does. Such a type takes no type parameters, may
    `derive` what its fields allow, and is public in a `pub extern` block (D0109).
  - It is an ordinary nominal record: `Color { r: 230, g: 41, b: 55, a: 255 }` makes one,
    `c.r` reads a field, `{ ..c, a: 128 }` copies one with a change, and its module may give
    it methods with `fn Color.name`.
  - A C function's parameter or result may be such a struct, passed by value. The
    generated C declares a matching `struct`, so the C compiler lays it out and passes it
    as the platform's ABI says. The wrapper converts it field by field, as it converts a
    scalar.
  - `s.ptr()` gives a `Ptr[S]` to a C copy of the struct, for a function that takes `const
    S *`. As with `bytes.ptr()`, the pointer holds the copy, so the copy lives as long as
    the pointer does, and C must only read through it.
  - `p.read()` copies the value a `Ptr[T]` points to into Mori, where `T` is a C type or
    such a struct, for a function that returns `const S *`. Reading through a pointer can
    break any rule, so it needs `unsafe`, as D0054 foresaw; outside `unsafe` it is E0117.
    A null pointer crashes with "read through a null pointer", and `p.is_null()`, which
    is safe, tests for one first.
  - Arrays inside a struct, unions, bitfields and packed structs have no declaration yet.
  - `mori bindgen` writes each struct that a function it writes uses, by value or through
    a pointer to const, and the structs those hold, before the functions, each with a doc
    comment giving its C declaration. A struct holding an array, a union, a bitfield or a
    function pointer is not written, nor is a function that uses one, and the list of
    skipped functions says why. Field names are made as parameter names are (D0106).
- **Consequences:** raylib's `Color`, `Vector2`, `Rectangle`, `Image` and `Texture2D` can be
  declared, and so can the functions that pass them. A struct is copied at every call, a
  store or two per field, which raylib's small structs can afford. `Ptr` gains its first
  operations, and its documentation drops "only C reads through it".

## D0119 · C symbols, `float` and strings, for raylib

- **Status:** accepted; Josh chose `= "Symbol"` over a trailing `as "Symbol"`, and `CFloat`
  over a `Float32` number type, at the start of M19, and approved the rest.
- **Context:** Every raylib function has a capitalized name, as `InitWindow` and `DrawText`
  do, and Mori parses a capitalized name as a type or a constructor, so D0106's bindgen
  skips them all. raylib passes C's `float`, as in `Vector2 { float x; float y; }` and
  `GetFrameTime()`, which D0104 gives no type, since `Float` is a `double`. And it reads
  text as C strings, which end at a zero byte, as `InitWindow`'s title does.
- **Decision:**
  - A function in an `extern` block may end with `=` and a string naming its C symbol:
    `fn init_window(width: CInt, height: CInt, title: Ptr[UInt8]) = "InitWindow"`. Mori
    code calls it by its Mori name, and the program links the symbol. Without `=`, the
    symbol is the Mori name, as before. A string that is not a C identifier is E0115.
  - `CFloat` is C's `float`. `CFloat.from(_ x: Float)` rounds to the nearest `float`, a
    number past its range becoming an infinity of the same sign, and `to_float()` gives
    the `Float` back exactly. Like the C integer types, it has no arithmetic and no
    literals, so a program converts at the boundary.
  - The bytes `bytes.ptr()` points to are followed by a zero byte, in both tiers, so
    `title.to_utf8().ptr()` is a C string. A `String` holding a zero byte reads to C as
    one that ends there.
  - `mori bindgen` writes a C name that is not a Mori function name in snake case, with
    its symbol: `InitWindow` becomes `fn init_window(...) = "InitWindow"`, `DrawFPS`
    `draw_fps`, and a keyword gets `_` after it. When two C names give the same Mori name,
    the second is listed as not written. `float` becomes `CFloat`.
- **Consequences:** bindgen on raylib.h writes the functions whose types Mori can pass. The
  built runtime already ends every `String` and `Bytes` with a zero byte; this makes it a
  promise, which M19 checks in each path that makes one.

## D0120 · A C function's `var` parameter is memory C writes

- **Status:** accepted; Josh chose `var` parameters, over results that return what C wrote
  and a scoped block giving writable memory, at the start of M19, and approved the rest.
  It settles M19's "buffers C writes into", which D0054 left for a program that needs
  them, and revises D0029's rule that only `self` can be `var`, for C functions only.
- **Context:** Many C functions write into memory the caller gives them: an out-parameter,
  as in `SDL_GetWindowSize(window, &w, &h)`; a struct C updates, as in raylib's
  `UpdateCamera(Camera *camera, int mode)`; a buffer, as in `read(fd, buf, count)`; or a
  pointer C sets, as in `sqlite3_open(name, &db)`. Mori values never change, so D0054 let C
  only read, and D0106's bindgen skips every pointer to non-const data.
- **Decision:**
  - In an `extern` block a parameter may be `var`, as in `fn update_camera(var camera:
    Camera, mode: CInt) = "UpdateCamera"`. Its type is a C type, a struct (D0118) or
    `Bytes`. C takes a pointer to memory holding the argument's value: one C value, or for
    `Bytes`, its bytes.
  - The argument must be a place, as a `var self` method's receiver must (D0029): a `var`
    binding or an actor's `state` field, with any fields and indexes after it. Anything
    else is E0085, whose title becomes "a `var` argument that is not a place". When C
    returns, the place takes the value the memory holds, as a `var self` call stores
    `self` back. The arguments are evaluated left to right (D0075), C runs, and then the
    places take their values, left to right.
  - Two `var` arguments of one call may not name the same place, or one place inside the
    other, since which of C's writes survived would depend on the order of the stores
    (E0118).
  - C writes into memory made for the call, valid only until C returns, so C must not keep
    the pointer. A built program lets C write a `Bytes` in place when its place holds the
    only reference, as reuse does (D0096), and copies it otherwise.
  - C must write no further than the value's size. A `Bytes` buffer is as long as its
    value, so the caller passes C that length, and C's result says how much it wrote.
    `Bytes.zeroed(_ count: Int)`, new in the prelude, gives `count` zero bytes to fill.
  - A Mori function still takes no `var` parameter other than `self` (E0119).
  - A `blocking fn` may take `var` parameters: the record its call puts on the heap holds
    the memory (D0114).
  - bindgen still skips a pointer to non-const data, since a header does not say whether
    C writes one value there, several, or none. Its reason now says to declare the
    parameter `var` by hand when C writes one value.
- **Consequences:** An event loop reads `var event = Event { ... }`, then `while unsafe {
  poll_event(event) } != 0 { ... }`. A read is `var buf = Bytes.zeroed(4096)`, a call that
  passes `buf` and its length, and `buf.take(n)` with the count C returned. A C function
  that writes an array of values other than bytes waits for a program that needs one.

## D0121 · C calls a Mori function only during the call that passes it

- **Status:** accepted; Josh chose callbacks that last for the call, over ones C keeps for
  later calls, at the start of M19, and approved the rest. It settles M19's "callbacks",
  which D0054 left for a program that needs them.
- **Context:** C libraries call back: `qsort` calls its comparator, a parser calls a visitor
  for each item, an event loop calls a handler. Some keep the function and call it during
  later calls, as GLFW's key callbacks are, and some call it from a thread of their own,
  as audio libraries do. raylib needs none of these. A Mori function is a closure, which a
  C function pointer cannot carry. While C runs, its frames sit on the process's stack
  (D0107), so a callback that waited could resume on another thread with C midway through
  a call.
- **Decision:**
  - A C function's parameter may have a function type whose parameters and result C can
    take, as in `fn visit(count: CInt, each: (CInt) -> CInt) -> CInt`. The argument is any
    Mori function of that type, closures included.
  - C gets a function pointer that calls the argument. C may call it as often as it
    likes, from inside other C calls too, but only before the call that passed it returns
    and only on the thread that made that call.
  - While a C call runs, its callbacks included, its process does not yield. A crash that
    would end its life from another process waits until the call returns, as it waits for
    any C call (D0111).
  - A callback cannot wait: receiving, calling an actor, sleeping or any other wait
    crashes the process with "a callback from C cannot wait". After any crash in a
    callback, C gets a zeroed result, and from then until the C call returns, each call of
    a callback gives one without running Mori. The process crashes when the C call
    returns, so C always runs to its end and leaves its own state whole.
  - C calling the pointer after that call returned, or from a thread the runtime did not
    start, stops the program with a message, since no process is there to run Mori code.
  - A `blocking fn` cannot take a function, since the pool thread that runs it has no
    process to run Mori code on (E0120). A C function is still never a value (E0111).
  - bindgen skips a function-pointer parameter, since a header does not say whether C
    keeps the function. Its reason says to declare it with a function type by hand when C
    calls it only during the call.
- **Consequences:** A comparator, a visitor or a handler that C calls during the call works
  in both tiers. Callbacks C keeps for later calls, and calls from C's own threads, wait
  for a program that needs them, and will need a handle that keeps the function alive.

## D0122 · `mori run` and `mori test` call C through a library they compile

- **Status:** accepted; Josh approved it at the start of M19. It settles M19's "`mori run`
  and `mori test` call C", revising D0104's rule that the interpreter refuses C. It is the
  record CLAUDE.md asks for before C goes in `native/`. D0164 adds a second stub there
- **Context:** Under D0104 a program that calls C runs only built, so zlib-crc has no
  interpreted run, and a game gets neither `mori run`'s quick loop nor `mori test`. The
  interpreter is OCaml. Calling a C function whose signature it learns at run time needs
  either libffi or a C compiler, and `mori build` already needs a C compiler.
- **Decision:**
  - Before the program starts, `mori run` and `mori test` write C for each C function it
    calls: a thunk that takes the arguments as 64-bit slots, a struct as its fields in
    order and a `Float` as its bits, calls the function, and writes the result and each
    `var` argument's new value back to slots. The struct declarations and callback
    trampolines go with them. `$CC` builds it with `$CFLAGS`, `-shared -fPIC` and `-l` for
    each library a `from` names, in a temporary directory. The C compiler lays out each
    struct and follows each calling convention, so the compiler needs no libffi.
  - A stub in `native/`, a few C functions OCaml calls, loads that library with `dlopen`,
    finds each thunk, calls it with the slots, and calls back into the interpreter for a
    callback. It is the compiler's only C. The `mori` command links it and hands the
    interpreter a way to call C, so `lib/interp` holds no C, and the playground's build,
    which leaves the stub out, refuses C as before (E0113).
  - Comptime code and `Mori.eval` still refuse C (E0113), so a plugin cannot reach C
    whatever it was granted.
  - A library must be shared, as `libz.so` or `libz.dylib`, since a static one cannot be
    loaded. When the C does not compile or link, `mori run` reports the compiler's output
    (E0116), and the program does not start.
  - A `Ptr` from `bytes.ptr()` or `s.ptr()` holds a C copy of the bytes or struct, outside
    OCaml's heap so that the collector never moves it, which lives as long as the pointer,
    as a built program's does. A `var` argument's memory lives for the call.
  - A `blocking fn` runs on the interpreter's one thread, so the other processes wait for
    it, where a built program runs it on the pool (D0114). An actor that declares
    `MainThread` already runs on that thread.
  - The C pieces both tiers write, C type names and struct and symbol declarations, move
    into `lib/core`, since `interp` and `native` never import each other.
- **Consequences:** zlib-crc runs in both tiers, and the corpus checks both. A program that
  calls C compiles its thunks at every run; caching the library is left for later. A
  program whose output depends on a `blocking fn` letting other processes run is not
  promised the same output in both tiers. macOS's `dylib` and Windows are untested, since
  CI runs only on Ubuntu.

## D0123 · Floats a program computes with are plain doubles in the C

- **Status:** accepted; Josh approved it after the performance pass that followed M19;
  D0173 makes `<` IEEE 754's
- **Context:** D0095 made `Int`s plain integers in the C, and left a `Float` a block of its
  own. Each `+` or `*` on two of them called the runtime, which asked both kinds, allocated
  a block for the result and later freed it. A loop that only computes with `Float`s ran
  about thirty times slower than it needed to.
- **Decision:**
  - Rep gains a third plain rep: a C `double`, marked `:float` in `mori dump native`. A
    literal, arithmetic, `sqrt`, `to_float` and a call that returns one give a double.
  - A double becomes a new block where a Mori value must hold it, where an `Int` is only
    tagged. So a `Float` read out of a block, or passed in, is a double only if the program
    computes with it: with arithmetic or a comparison, or by passing it to a function or a
    loop that does. One that is only moved stays the block it was. A literal put in a block
    is still a static one.
  - Writing a double to a field or an element that nothing else holds puts it in the old
    `Float`'s block, when nothing else holds that either.
  - `==` is C's, and `<` keeps IEEE 754's total order, as the interpreter's Compare has it.
  - A field read in Core carries its type, so `p.x * p.y` is known to be on `Float`s, or
    `Int`s, without a variable for each. The interpreter ignores it.
  - `mori build` passes `-ffp-contract=off`, since gcc otherwise may round a `*` and a `+`
    once, as on arm64, and `-ftrapping-math`, since clang otherwise folds `0.0 / 0.0` to a
    NaN whose sign, which `<` sees, is not the one x86-64 computes.
- **Consequences:** Both tiers print the same digits. Which sign a NaN has when two NaNs
  of different signs are added is the processor's and the C compiler's choice, so an order
  that rests on it is not promised. `Float`s in lists and records are still blocks: a list
  of doubles laid out flat is left for later.

## D0124 · Joining strings grows the first in place

- **Status:** accepted; Josh approved it after the performance pass that followed M19
- **Context:** `s = "#{s}#{x}"` in a loop copied all of `s` each time, so building a string
  of n pieces took time in n squared. A list that nothing else holds already grows in place.
- **Decision:** In a built program, `String.concat` consumes its first piece. When nothing
  else holds that string, the others are added to its end in its own block. The first time
  a string grows, its block gets just the room it needs, as most strings are built once;
  after that the room doubles. A string's `cap`, unused before, holds its room in bytes. A
  copy sent to another process has no spare room.
- **Consequences:** Building a string by adding to its end takes time in proportion to its
  length. No program can tell, since a string something else holds is copied as before. A
  string built this way may keep up to twice its length in memory. `mori run` still copies.

## D0125 · `mori build` keeps the compiled runtime between builds

- **Status:** accepted; Josh asked for it after the performance pass that followed M19
- **Context:** The runtime's C is the same for every program, yet each build compiled all
  of it, which was nearly all of a small program's build: 0.6 s even with the files
  compiled side by side.
- **Decision:**
  - The runtime's object files are kept in `$MORI_CACHE_DIR`, or else `mori` in
    `$XDG_CACHE_HOME` or `~/.cache`. An empty `$MORI_CACHE_DIR` turns this off, as having
    no home directory does.
  - An entry's name is a hash of what decides its objects: the runtime's source, the C
    compiler's command with every flag, the macros the compiler predefines with those
    flags, and `$CPATH` and `$C_INCLUDE_PATH`. The macros give the compiler's version, its
    target and the processor features that `-march=native` finds, for one quick run of it.
  - An entry is filled under another name and renamed into place, so builds that run at
    once need no lock. When a program does not link with a kept runtime, the entry is made
    again and the program linked again, in case the entry was damaged.
  - Making an entry removes those no build has used for 30 days.
- **Consequences:** Building hello takes 0.07 s once the runtime is kept. An entry is about
  half a megabyte. A program that fails to link for its own reasons takes as long as a
  first build to say so. Changing a header that `$CFLAGS` names, without changing `$CFLAGS`, is not
  noticed. The tests use the same cache as the user's builds, whose entries they may share
  safely, since the name says all that an entry holds.

## D0126 · A list of `Float`s holds doubles

- **Status:** accepted; Josh asked for it after the performance pass that followed M19
- **Context:** D0123 made a `Float` the program computes with a C double, but a list still
  held a block for each. Reading one followed a pointer, and writing one freed a block or
  wrote through to it.
- **Decision:**
  - A list whose `aux` is `MORI_DOUBLES` holds the bits of doubles where another list holds
    values. The two are the same size, so a list's layout, growth and slices do not change,
    and one of doubles is copied, moved between processes and freed as one of `Int`s is.
  - A list becomes one of doubles as its first `Float` goes in. One that holds `Float`s as
    blocks is still correct, so whatever reads a list that may hold `Float`s asks which it
    is. Generic code does, and so does code on an opaque type, whose value is the one it
    wraps.
  - The backend uses Core's types to leave the question out: a list of `Int`s, `String`s,
    lists, tuples, functions, records or variants never holds doubles. A `Float` read out
    of a list is a double from then on (Rep).
  - Borrow does not lend an element of a list that may hold doubles, since no value is
    there to lend.
  - A loop's fast copy (D0097) checks once that a list of `Float`s holds doubles, and then
    reads and writes them as C does an array.
- **Consequences:** Multiplying two 200 × 200 matrices takes 7.5 ms rather than 31.5, and
  sorting, mapping and adding up `Float`s about half the time it did. A `Float` read out
  of a list to be stored in a record, or by generic code, now takes a new block. Generic
  code that reads lists, such as a `best[T: Ord]`, runs about 7% slower for the question,
  and a chain of `map` and `filter` over `Int`s about 5%. A Mori list still cannot be
  passed to C as a `double *`.

## D0127 · A record holds its `Float` fields as doubles

- **Status:** accepted; Josh asked for it after the benchmarks against C and Go
- **Context:** After D0123 and D0126 a record still held a block for each `Float` in it, so
  a body in `nbody` was eight blocks. The built program took 16 times as long as Go's.
- **Decision:**
  - A field declared `Float` holds the double's bits in the field's place. The declaration
    decides, not the type at a use: a field declared with a type parameter holds a value
    even in a `Pair[Float]`, since generic code makes and reads it. So does a field of an
    opaque type over `Float`, and an actor's `state`.
  - The first 16 fields can. A record's `tag`, which only constructors used, has a bit for
    each that does, so freeing, copying, moving, comparing and hashing a record can tell
    them apart without knowing its type. Compiled code knows from Core and does not ask.
  - Core notes on each record it builds, reads or updates which fields are declared
    `Float`. Whatever else builds one must agree: decoding JSON is told, a C struct's
    doubles are the same fields, and the interpreter's records carry it, so a compile-time
    result written back as Core has it.
  - A `--check-leaks` build crashes when a field read as a double was not made as one.
- **Consequences:** `nbody` runs in about half the time, and in D0128's a fifteenth. A
  variant's `Float`s and a tuple's are still blocks.

## D0128 · An element changed where it is stored is changed in place

- **Status:** accepted; made with D0127, and Josh approved it after
- **Context:** `bodies[i] = { ..bodies[i], x: 1.0 }` copied the record, and
  `grid[r][c] = v` the whole row. The list still held the element while it was changed, so
  the element was never the program's alone, though the list was about to lose it.
- **Decision:**
  - When an element of a list or a field of a record is read, changed and stored back to
    the same place in one straight run of code, the container gives its reference up right
    before the change (Vacate). At run time it does so only when nothing else holds the
    container, the place still holds that element, and nothing but the two holds it.
    Otherwise the change copies, as before. So a program prints what it did.
  - Nothing between the two may mention the container. A crash there ends the process
    that holds it, so the empty place is never seen.
  - The values of `{ ..a, x: v, y: w }` are all computed before a copy is changed, in the
    order written, so reading `a` in the last does not make the first one copy. No program
    can tell.
  - A field read out of a tuple or record that the same function just made is the value
    that went into it (Forward), so `let (a, b) = (x, y)` makes no tuple.
- **Consequences:** Writing one element of a nested list no longer takes time in proportion
  to its row. `nbody` runs in 1.5 times the C's time and 1.1 times Go's, from 21 and 16.
  An element changed across a branch or a loop, or in a map, is still copied.

## D0129 · An integer's bits are methods

- **Status:** accepted; Josh approved it after the comparison with Blood
- **Context:** D0006 made shifts methods, and E0026's fix rewrites `a >> b` as `a.shr(b)`,
  but no integer had the method: applying the compiler's own fix led to E0083. Nor could a
  program mask or combine bits, or make a sized integer of an `Int`. So hashes, checksums,
  random generators, bit sets and most binary formats could not be written.
- **Decision:** `Int` and each sized integer type have these methods.
  - `shl(_ count: Int)` drops the bits it moves out. `shr(_ count: Int)` fills with the
    sign, and so with zeros for an unsigned type. A count below 0, or of the type's width
    or more, crashes, as C leaves it undefined and languages that mask it disagree.
  - `bit_and`, `bit_or` and `bit_xor` take another of the same type, and `bit_not()` none.
  - `wrapping_sub` and `wrapping_mul` join `wrapping_add`, and `Int` has all three.
  - `UInt8.from(_ n: Int)`, and so for each sized type, crashes when `n` does not fit, as
    `CInt.from` does (D0054).
  - They stay methods, not operators: `&`, `|` and `^` would need precedence, which readers
    of C-like languages often get wrong, for code that few programs have.
  - A hole does not offer them (D0069).
- **Consequences:** `BigInt` has none of them. A program that wants the low bits of a wider
  integer masks before it converts: `UInt8.from(n.bit_and(0xFF))`.

## D0130 · Sized integers a program computes with are plain in the C

- **Status:** accepted; Josh approved it after the comparison with Blood
- **Context:** D0095 made an `Int` a C integer and D0123 a `Float` a double, but each result
  of a `UInt32` or a `UInt64` was still a new block. D0129 gave them the operations that
  hashes and random generators are made of, and twenty million rounds of one took 3.3 s.
- **Decision:**
  - Rep has a third plain number: a sized integer's 64 bits, for each type but `Int64`,
    which is an `Int` already. D0123's rule decides which variables hold one: what an
    operation gives, and whatever the program computes with.
  - Emit passes the runtime's inline operations the type as a constant, so the C compiler
    keeps only that type's case. The runtime's operations on blocks call the same ones, so
    generic code cannot differ.
  - A checked `+`, `-` or `*` is done in the C type of its width, whose overflow the
    processor reports.
- **Consequences:** The twenty million rounds take 0.02 s, about what Rust takes. A list,
  map, record or constructor still holds a sized integer as a block, as does a closure's
  parameter, so sorting a `List[UInt64]` is not faster.

## D0131 · A list of sized integers holds their bits

- **Status:** accepted; Josh approved it after the comparison with Blood
- **Context:** D0130 made a sized integer plain while a program computes with it, but a list
  still held a block for each, as one of `Float`s did before D0126. Adding up four million
  `UInt64`s took eight times what Rust takes, nearly all of it following pointers.
- **Decision:**
  - A list's `aux` can also say that it holds a sized integer's 64 bits where another list
    holds values, and which type they are. D0126's rules then hold for both kinds of plain
    number: the first element decides, a list of blocks is still correct, whatever reads a
    list that may hold either asks, and Borrow lends no element of one.
  - Each element still takes 64 bits, whatever its type, so a list's layout, growth and
    slices do not change. A `List[UInt8]` is not a way to hold bytes; `Bytes` is.
  - The runtime's own methods read and write the bits, so sorting, `max`, `contains`, `==`
    and hashing make no block for an element.
- **Consequences:** Adding up those four million takes a sixth of the time, probing an open
  addressing table a quarter, and sorting a little over half. As with `Float`s, an element handed to a
  closure or to generic code now takes a new block.

## D0132 · A list's method given a block is a loop

- **Status:** accepted; Josh approved it after the comparison with Blood
- **Context:** `xs.map { x -> x + 1 }` called the block through a closure for each element,
  which takes and gives Mori values. A `for` loop did the same work with plain numbers, so
  the way Mori asks you to write it was the slow one, and D0126 and D0131 widened the gap: an
  element of a raw list took a new block for every call.
- **Decision:**
  - A pass before the others (Walk) writes the loop that `map`, `filter`, `filter_map`,
    `fold`, `count`, `find`, `all` and `any` stand for, on a list or a range, when their
    block is written in place. The block's code moves into the function around it.
  - A block goes only where it is used once, so no code is copied. One held in a variable and
    used twice, or passed on, is still a closure. A function given by name is called
    directly.
  - The program cannot tell. Elements are taken in the same order, `xs.map { .. }.filter
    { .. }` still finishes the first list before it starts the second, each call of a block
    counts its reduction, and a crash's trace has the same lines.
- **Consequences:** A `filter`, `map` and `fold` over half a million `UInt64`s takes a ninth
  of the time, and twice what Rust's lazy iterators take. `sorted_by`, `group_by` and what the
  prelude writes in Mori, such as `Option.map`, still call a closure.

## D0133 · A thread keeps the small blocks it frees

- **Status:** accepted; Josh approved it after the comparison with Blood
- **Context:** Every block came from malloc and went back to free, which took more than
  half the time of a program that makes many: one that returns a `Result` from each of eight
  nested calls, or joins strings. glibc's own cache keeps seven blocks of a size.
- **Decision:**
  - A thread keeps the blocks of up to 128 bytes that it frees, in a list for each 16 bytes
    of size, and gives them out before it asks malloc. It touches no other thread's lists,
    so it takes no lock.
  - Every block is still one of malloc's own. A thread keeps at most 128 KiB of each size and
    frees the rest, so a thread that only receives what others make does not hoard it, and
    memory that a program is done with can still go back to the system.
  - A block's size is read from its header, and one whose size is not there is freed.
  - `--check-leaks`, AddressSanitizer and ThreadSanitizer builds keep nothing, so they see
    each block's life as it is.
- **Consequences:** Programs that mostly make and drop small values run a fifth to two
  fifths faster, and a ring of actors about a tenth. A thread holds at most 1 MiB it is not using.

## D0134 · A built block takes the memory it replaces

- **Status:** accepted; Josh approved it after the comparison with Blood
- **Context:** Three habits of ordinary programs cost far more than what they do. A `for` over
  a list that a built-in makes, `for line in text.lines()`, asked at each step what it was
  stepping through and boxed the index. Reading `const width: Int = 1024` went through the
  cell that holds a constant's value once it is computed. And `items[i] = Item { ... }` made a
  new block for each element, then freed the one it replaced.
- **Decision:**
  - The backend knows by name which built-ins give lists and strings, and compiles a loop over
    one as it does a loop over a list the program names (Rep).
  - A constant that is only a literal is read as that literal (Forward). Any other is still
    computed when it is first read.
  - A block built right before it is stored in a list is built in the memory of the element
    it replaces, when nothing else holds the list or that element (Reuse).
- **Consequences:** What a program prints does not change. Joining strings and reading their
  bytes back runs five times faster, and a loop that moves 4,096 particles takes three fifths
  of the time.

## D0135 · A small value that nothing needs whole is held as its fields

- **Status:** accepted; Josh approved it after the speed work that followed D0134
- **Context:** `Ok(n)` returned to a caller that matched on it took a block for the `Ok`, and
  one more for a `UInt64` or a `Float` in it, and freed both a moment later. So did a tuple
  that gave two results, and a small record a loop kept its state in. Errors as values, which
  the language asks for ("No null, no exceptions"), cost eight times what they cost in Rust.
- **Decision:**
  - The backend holds a constructor's value, a record or a tuple of up to four fields as its
    fields, in a C struct, when nothing needs the block (Rep). It may be made, taken apart,
    changed, carried around a loop, returned, and passed to a function that does no more with
    it. Its numbers are plain ones.
  - What is stored, passed to a primitive or a closure, or captured is a block, and is one from
    the start, so no value is ever made twice.
  - A function gives its result as fields when one of its callers takes the result apart. One
    whose result has several fields does so only when all of them do, since a block it makes
    could take the memory of one it took apart, as each node of a tree it changes does (D0096).
    It takes a parameter as fields when all of its callers have them.
  - A built-in that gives an `Option`, such as `map.get(key)` or `text.to_int()`, gives the
    compiled code what is in it, or nothing. The code makes the `Some` only where one is needed.
  - Nothing in the language says which it is. The runtime, C functions and closures still
    see blocks alone.
- **Consequences:** Returning a `Result` through eight calls takes a fifth of the time it did, a
  function that returns a pair of numbers a tenth, and arithmetic on records of three `Float`s a
  seventh. A struct of two words comes back in registers and a larger one in the caller's
  frame. One caller that has a block is enough to make a function take blocks from all.

## D0136 · A small value stored in a list is written over the one there

- **Status:** accepted; Josh approved it after the speed work that followed D0134
- **Context:** `ps[i] = P { x, y, vx, vy }` built its record in the memory of the one it replaced
  (D0134). To do so it first emptied that record, put `()` in its place in the list, filled in
  a new header and then stored it back, which was half the time of a loop that moves particles.
- **Decision:**
  - A record, a tuple or a constructor's value held as its fields (D0135) stays so when it is
    stored with `xs[i] = value`. Where the element there has the same constructor, and nothing
    else holds it or the list, its fields are written over that element's one by one.
  - Anywhere else a block is made for it as before, in the memory of the element if that is
    the list's alone.
  - A loop that stores such values gets no fast copy (D0097), which it would leave at the
    first one.
- **Consequences:** A loop that moves 4,096 particles takes half the time. The
  list still holds a reference to each record: keeping records side by side in the list itself
  is another change, to every list built-in.

## D0137 · A list is sorted by numbers that stand for its keys

- **Status:** accepted; Josh approved it after the speed work that followed D0134
- **Context:** `sorted_by` called its block through a closure for each element, which D0132 left
  for later, and a `UInt64` or `Float` key took a block for that call. It then merged, and on
  keys in no order the processor guessed about half of the comparisons wrong. Sorting 4,096
  `UInt64`s took four times what Rust takes.
- **Decision:**
  - A block written in place becomes a loop that makes the list of keys, as `map` does (Walk).
  - The runtime reads each key once, into a 64-bit number that orders as the keys do: a
    number's own, a string's first eight bytes, a constructor's place in its type, or that of a
    tuple's or a record's first field. Anything else, a list or a `BigInt`, has none.
  - 64 numbers or more are sorted a byte at a time (a radix sort), and fewer by merging. A list
    already in order, in the opposite order, or in order but for what was added at its end is
    found first and takes one pass.
  - Different keys with one number are then sorted among themselves by comparing the keys.
- **Consequences:** The order is the same, and equal keys keep theirs. Sorting `UInt64`s takes a
  fifth of the time, a little less than Rust's stable sort, and sorting by a `Float` or a name
  about a third. A sort of a long list now takes room for a copy of its numbers, where it took
  half of one.

## D0138 · An actor between messages has no stack

- **Status:** accepted; Josh approved it after the speed work that followed D0134. It changes
  D0107 and D0111, which gave each life of an actor a stack of its own, and D0117, which left
  spawns under the runtime's lock.
- **Context:** An actor waiting for its next message holds nothing on its stack, but kept it
  until 8,192 were mapped, when the oldest such actor's was taken. So each actor cost two pages
  and four system calls, each hop switched to a stack that had left the processor's caches, and
  8,000 actors passing messages took twice as long as Go's goroutines on one thread. Each spawn
  took the runtime's one lock, which the threads woken to run the new actors wanted too.
- **Decision:**
  - An actor gives up its stack when it waits for its next message. If the next process to run
    is an actor that has no stack either, it goes on on the same one, with no switch.
  - A process that waits inside its code, for a reply or a sleep, keeps its stack, as does the
    main process. A stack nobody uses is kept by the thread that left it, for the next process
    there that needs one. The list of idle actors whose stacks could be taken is gone.
  - A spawn takes no lock while no thread stops the others, as a cast does not, once every
    scheduler thread has started and unless the actor is kept on the main thread. Numbers are
    given in the order spawns ask for them, as before.
  - A thread with nothing left to run looks at the queues for a few microseconds before it
    rests, one thread at a time, and while it looks no other is woken.
- **Consequences:** What a program prints does not change, and on one thread processes run
  in the same order. A million hops around 1,000 actors, or around 100,000, take between a
  quarter and two fifths of the time on one thread, less than half of what Go takes, and
  100,000 actors take 43 MiB at the peak rather than 77. On four threads spawning 100,000
  actors that do nearly nothing is still slower than on one: the threads pass the queue and
  the actors' records between their caches.

## D0139 · A built program uses AVX2 where the processor has it

- **Status:** accepted; Josh approved it once it was measured
- **Context:** The backend runs the Float searches that a loop adds up, as `mandelbrot` does,
  eight at a time. A binary is built for plain x86-64, whose vectors hold two doubles. There
  gcc's code for eight took 3.7 times as long as the scalar loop, so it used that loop, and
  nothing a program was built with by default used the wider vectors most processors have.
- **Decision:**
  - The searches move into a C function of their own, a kernel, written once for each kind of
    vector: AVX2's four doubles, two vectors at a time, and a portable one.
  - The program asks whether the processor, and the system, have AVX2 as it runs. The rest of
    the binary stays plain x86-64, so it still runs on any such processor.
  - Without AVX2, clang's build uses the portable kernel, and gcc's the scalar loop. A build
    whose `CFLAGS` allow AVX-512 uses the portable kernel, whose vectors one register holds.
  - Every path rounds each `*` and `+` by itself, so a program prints the same on any
    processor. No kernel uses a fused multiply-add, though processors with AVX2 have one.
- **Consequences:** `mandelbrot` takes 21 ms rather than 96 built with gcc, and 19 rather than
  43 with clang. A program holds one more copy of each such search. AVX-512 is not yet chosen
  as the program runs.

## D0140 · `mori build --cpu` names the processor to build for

- **Status:** accepted; Josh asked for it after D0139
- **Context:** A binary runs on any processor of its architecture, so the C compiler uses only
  what the oldest has. D0139 chooses as the program runs, for one kind of loop. Whoever builds
  for a machine they know can let the C compiler use all of it, but had to know that
  `CFLAGS=-march=native` does so.
- **Decision:**
  - `--cpu=CPU` passes the name to the C compiler, as `-march` or, on Arm, `-mcpu`. `native` is
    the machine that builds. The names are the C compiler's, so Mori keeps no list of them.
  - One the C compiler does not know is refused before anything is compiled.
  - `CFLAGS` still comes after it. The kept runtime (D0125) differs for each processor.
  - No option forces a loop to be batched. The compiler batches one only when that cannot
    change what the program prints, and D0139 chooses the fastest way to do it.
- **Consequences:** Such a binary may crash with an illegal instruction on another processor.
  What it prints is the same, since `-ffp-contract=off` still keeps each `*` and `+` apart.

## D0141 · `mori build --explain-loops` says which loops are batched

- **Status:** accepted; Josh asked for it after D0139
- **Context:** Whether a loop's Float searches run eight at a time turns on details, such as
  whether the limit is written as a number. A small edit could make a program four times
  slower, and only the generated C showed it.
- **Decision:**
  - `--explain-loops` prints a line for each loop that calls something like a search, a function
    that loops and gives an `Int` for `Float`s, in place of building. The line has the call's
    position, and says that it is batched or gives the first reason that it is not.
  - The lines are what the backend did, not a second analysis that could disagree with it.
  - Loops that call nothing of the kind are left out, since they were never candidates.
  - They are not diagnostics: nothing is wrong with a loop that is not batched, so they have no
    codes, and `mori check`, which does not run the backend, does not give them.
- **Consequences:** It covers batching alone, not other ways the backend speeds up a loop, such
  as the fast copies of D0097.

## D0142 · The playground is the compiler as WebAssembly, by wasm_of_ocaml

- **Status:** accepted; Josh approved it after the trial
- **Context:** `PLAN.md` puts the front end, interpreter and standard library in the browser. A
  trial compiled the whole `mori` command, unchanged but for the fixes below, and ran it in
  Node. The counter race of simulate.t replays seed `b9c770958d86303f` byte for byte. All five
  compiler views (`parse`, `check --json`, `dump core`, `dump native` and `build --emit-c`) of
  45 corpus and benchmark programs match, and 42 of the 48 golden test files it ran pass. The
  other six differ only for the reasons under Consequences.
- **Decision:**
  - wasm_of_ocaml compiles it, with `--effects=cps`. Its default, `jspi`, is a quarter smaller,
    but a function that called itself up to 128,000 deep overflowed its stack, where `cps`
    reached 999,000 in Node. `cps` also needs nothing newer of a browser than WebAssembly's GC,
    tail calls and exceptions. Actor calls take about as long in either.
  - Zarith stays. `playground/bigint/` gives the C primitives Mori reaches over JavaScript's
    `BigInt`, since `zarith_stubs_js` covers only js_of_ocaml.
  - `playground/system/` gives what else the runtime lacks, such as sleeping. Sockets and C
    calls are refused with a message that says the playground has neither. A program's files
    are in memory, and last as long as its run.
  - The command and the playground share `lib/driver/`, which runs a checked program and makes
    the compiler's views, so they print the same. It sits above every stage, as `bin/` does.
  - The compiler and interpreter assume no more than a 31-bit OCaml `int`, which is what
    WebAssembly has. Three places assumed 63: the fast path of `*`, the limit on a `Decimal`'s
    places, and the numbering of the prelude's definitions.
  - The toolchain is needed only to build the playground: a plain `dune build` does not use it.
- **Consequences:**
  - The download is 2.2 MB, or 0.7 MB compressed. The trial's, with the whole command, started in about 60 ms in Node. Once
    started, two small programs ran about 3 and 6 times slower than under the native `mori run`.
  - A `Mori.eval` budget's `bytes` is not enforced, since the runtime does not sample memory
    (D0085). Its `reductions` still are. The page must say so, and the worker's own limits
    protect the reader.
  - url-shortener and http-retry need sockets, and zlib-crc and firefly-jar need C, so none of
    the four runs there.
  - A program that recurses without end crashes with its trace, as it does natively, now that
    making a trace takes no stack for each call.

## D0143 · The website is Astro and Svelte, in TypeScript with Tailwind

- **Status:** accepted; Josh asked for a modern framework with TypeScript and Tailwind
- **Context:** mori-lang.org began as hand-written HTML, CSS and JavaScript with no packages. Its
  playground kept its state in the page's elements, which was already hard to follow.
- **Decision:**
  - Astro makes the pages when the site is built, so the front page is HTML that needs no script
    to read. Svelte runs only the race and the playground.
  - TypeScript checks it all at Astro's strictest setting, and `npm run build` fails on an error
    or a warning.
  - Tailwind's theme holds the site's colors, type and spaces, and none of Tailwind's own colors.
    What utilities cannot say well, such as the editor's layers, is CSS in its component.
  - The site stays static files with a strict security policy. Astro writes the hashes of its
    inline scripts into each page, and only the worker may compile WebAssembly.
  - The editor stays the site's own, a textarea with colors behind it, until the language server
    gives an editor more to do.
- **Consequences:**
  - Building the site needs npm packages. Building and testing Mori itself still does not.
  - Links made before the change still open.

## D0144 · The language server is a command of `mori` that checks the whole program on each edit

- **Status:** accepted; Josh approved the plan
- **Context:** Phase 4 has a language server, and the design says that `mori query` should know
  what one knows. The design does not say how it is built. Checking a corpus program with all
  that it imports takes 5 to 7 ms, most of it with the standard library already checked.
- **Decision:**
  - The server is `mori lsp`, over standard input and output. An editor needs no second program,
    and the two cannot be of different versions.
  - Its answers come from `lib/query`, which `mori query` uses too. `lib/lsp` puts them in the
    protocol's terms. A server is a value that takes a message and gives messages, so tests need
    no process.
  - The protocol is written by hand over `yojson`. The part that Mori uses is small, and the
    package for it would bring a dozen others.
  - An edit checks its whole file and imports again, and nothing is kept between checks. A
    change to an imported file, in the editor or on the disk, checks what imports it. Edits
    that come faster than checks are checked once, at the last.
  - Checking runs `comptime` code, which may never end. The server stops it after half a second,
    says so in a warning (D0156), and checks the rest of the program without it. `mori check` allows
    more (D0155), so a slow constant may have errors that only it shows.
  - The diagnostics are those of `mori check`, with labels and notes in the message.
  - The checker records which field each read, literal or update names, as it does for methods,
    so `mori query def` now finds fields too.
  - Going to a definition in the standard library opens a read-only copy of its source, which
    the server writes to Mori's cache directory. A copy unused for as long as a built runtime
    is removed with it.
- **Consequences:**
  - A program whose names do not all resolve has no types, so hover there shows declarations
    alone. Step 2 of the plan changes that.
  - Very large programs will need more kept between checks. None exists yet to measure.

## D0145 · Completion checks the text with a stand-in for the name at the cursor

- **Status:** accepted; step 2 of the plan that Josh approved
- **Context:** `xs.` is a syntax error, and a half-typed name resolves to nothing, so the checker
  never saw the code an editor most often asks about. Checking a program takes a few milliseconds.
- **Decision:**
  - The checker can type a program whose names do not all resolve. What it cannot know has the
    error type, which fits anything. Only an editor's questions use those types. The diagnostics
    are the ones `mori check` gives, in the editor too, so the two never disagree.
  - To complete a name, the server checks the text again with a stand-in, `stand_in` or `StandIn`,
    in the name's place. The parser then sees a whole name. The resolver keeps the names in scope
    around each name that means nothing, and the checker has the type before a dot. The case of the
    stand-in tells an expression from a type or a constructor, so some places take two checks.
  - No `comptime` code runs for these checks.
  - Completion offers what would be accepted there: in a record literal, the fields not given yet;
    in a pattern, the variants of the type matched, written through their module if they must be;
    in a call, its labels. It never offers a name for a new binding.
  - Argument hints come from the declarations themselves. Of several overloads, the first that the
    arguments so far fit is shown.
- **Consequences:**
  - The checker must take any program the parser and resolver can recover from. Cutting, dropping,
    renaming and doubling every token of the corpus, 141,860 programs, found three places that did
    not. One was reachable from `mori check`: calling a protocol's function that has no `self` on a
    value stopped the compiler, and is now E0083. A smaller version of the same runs as a unit test.
  - A bug in the checker that only half-typed code meets is logged, and costs hover and completion
    their types until the next edit. It never costs the diagnostics.

## D0146 · A name is known across programs by where it is declared, and a rename is tried first

- **Status:** accepted; step 3 of the plan that Josh approved
- **Context:** Finding every use of a name, or renaming it, concerns every program that imports
  its file. Each check numbers definitions afresh, so those numbers say nothing between two
  programs. A new name may also clash with another, hide it or be hidden by it.
- **Decision:**
  - What a name means is told by the file and place that declare it, which are the same in every
    check. A protocol's method is told by the protocol and its name. The names of an
    implementation's methods, of an actor's handlers for a protocol's messages, and of their
    labels are one with the protocol's.
  - Imports are read from the program's own directory (D0037), so only files in a file's directory
    or above it can import it. The server checks those whose text has the name. For a name of the
    standard library it looks in the folders that the editor has open. Hidden directories, `_build`
    and `node_modules` are skipped.
  - Renaming a parameter renames the label that it gives calls (D0007). A lone name that stands for
    two things is written out: renaming the `x` that `Point { x }` uses gives `Point { x: y }`.
    A C function keeps its symbol: `fn abs` becomes `fn size ... = "abs"` (D0119).
  - Before its edits are given, a rename is tried: the programs are checked again with them. If
    there is a new error, or any name means something else, it is refused with the reason. So are
    names that the standard library, the language or the runtime gives, and modules, which are named
    by their files.
  - `mori query callers NAME` and `mori query impls PROTOCOL` take a name rather than a position,
    as the design shows, and look in the paths given or the current directory. `callers` prints
    every use but imports and the declaration, since a function passed as a value is called too.
  - An import of an overloaded function's name brings in each overload. It was reported as a clash
    of the name with itself (E0047), which D0061 does not ask for.
- **Consequences:**
  - A rename changes what a program prints where it shows names: a derived `Show` or `Json`, `dbg`
    and crash traces. No check can tell whether that matters.
  - Comments, and the code in doc examples, keep the old name.
  - In a program that already has errors, a use that means nothing yet is not renamed.

## D0147 · A `mori.toml` marks a project, whose imports start in `src/`

- **Status:** accepted; step 1 of the packages plan that Josh approved
- **Context:** A program's imports were read from its own directory (D0037). So a module in
  `lib/` that imports `lib/other` was fine when imported and wrong when checked, run or opened
  alone, and an editor showed errors in it that the program does not have.
- **Decision:**
  - The nearest `mori.toml` in a file's directory or above it marks its project. Every file of the
    project reads its imports from `src/` beside the `mori.toml`, those outside `src/` too. A file
    in no project reads them from its own directory, as before.
  - A file under `src/` is the same module whether it is the program or imported, so a cycle back
    to the program is reported (E0046). A file outside `src/` can be imported by none.
  - The manifest has a `[package]` table with a `name` and a `version`, and nothing else until
    there are dependencies. A name is written like a module's, since imports will start with it. A
    version is three numbers. Anything else in the file is an error, not ignored.
  - It is written in the part of TOML that it uses: strings, lists, inline tables, comments and
    `[table]` headers. Mori reads it itself, so a mistake has a code, a span and a fix (E0122,
    E0123).
  - `mori new NAME` makes a directory with a manifest, a `src/main.mori` with a test, and a
    `.gitignore` for the binary. It never writes into a directory that exists.
  - With no file, `check` and `fmt` take every file under `src/`, `test` runs the tests of each,
    and `run` and `build` take `src/main.mori`. `run` takes its first word for a program only if it
    ends in `.mori`, so `mori run fern` gives the project's program an argument. The binary has the
    package's name and goes in the current directory.
- **Consequences:**
  - A `mori.toml` changes what the imports of every file below it mean, so a stray one in a home
    directory would be felt. The error for a missing module says where it was looked for.
  - A command given a file only needs to know where the project is, so it works while the manifest
    is wrong. A command given none reports what is wrong with it. An editor does not show that yet.
  - Files outside `src/` are checked only when named.

## D0148 · A plain send always waits

- **Status:** accepted; Josh approved it, and it changes a locked decision
- **Context:** A send was a call when its handler returned a value and a cast when it did not
  (D0041), so `store.save()` read the same whether it waited or not. A reader's script printed
  `201 Created` and ended before `on save()` ran, and adding `-> Bool` to the handler made it
  wait. W0005 (D0091) warned only when the send was the script's last statement.
- **Decision:**
  - `ref.name(args)` is a call whatever its handler returns: the caller waits until the message is
    handled, for up to 5 s, and crashes if the call fails. A handler without a result replies `()`.
  - `send` is the only cast. `try` and `async` work on any message, and give a
    `Result[(), CallError]` or a `Task[()]` when the handler returns nothing.
  - E0089 and W0005 have nothing left to report. A retired code keeps its number, which is never
    used again, and its page, which says what changed.
  - There is no `await` to write at a call. Forgetting one would bring the same mistake back, where
    now forgetting `send` only waits longer.
- **Consequences:**
  - Whether code waits can be read where it sends, and a handler's result can change without
    changing that.
  - A handler that crashes now crashes a caller that sent it nothing but a notice, and two actors
    that call each other at once wait until a call times out. Both are reported where the send is.
    Code that wants neither writes `send`, as chat-room does to its listeners.
  - A cast can still go unhandled when the program ends, with no warning, since it is written.
  - Programs written before this may wait where they did not, those in shared playground links too.

## D0149 · Packages come from folders and git, and a lock says exactly which

- **Status:** accepted; step 2 of the packages plan that Josh approved
- **Context:** A project could use only its own modules and the standard library. A package is code
  by someone else, so what is installed has to be exact, visible and the same for everyone.
- **Decision:**
  - `[dependencies]` in `mori.toml` lists packages by name. `{ git = "...", version = "1.2.0" }` is
    a repository, whose versions are its tags `v1.2.0` or `1.2.0`. `{ path = "../shapes" }` is
    another project's folder, used where it is, and only a project or a package in a folder can
    list one.
  - `import shapes/circle` reads `src/circle.mori` of the package `shapes`. Each package's imports
    see its own `src/` and the packages that it lists itself. A folder in `src/` with a listed
    package's name is an error (E0125). A module's path inside the compiler has its package's name,
    so two packages can each have a `util`.
  - An `impl` belongs to the package of its protocol or of its type (E0080), as the design says.
    Before this, only the standard library was told apart.
  - `mori add SOURCE [VERSION]` adds a package, and `mori add` alone installs what is listed. No
    other command downloads anything. It gets everything into a directory of its own and checks it
    before the project changes, so a refusal changes nothing.
  - `mori.lock` has each package's version, commit and a BLAKE2b hash of its files. Installed files
    are in `.mori/packages/`, which ignores itself in git. Each command and the editor check the
    hash of a package before they read it (E0124). If a repository gives other files for a locked
    version, `mori add` refuses them.
  - Of the versions that are asked for, the highest is used, which is the lowest that suits
    everyone. A newer release changes nothing until someone asks for it. Two major versions of one
    package, or two packages of one name, are refused.
  - `uses` in `[package]` lists `"ffi"` for `extern` blocks and `"unsafe"` for `unsafe` code. Code
    that uses what its project does not declare is an error (E0126), so `mori add` can trust the
    list. It asks before it installs such a package, once: the lock keeps what was agreed to.
  - A repository is not trusted. `git` clones it without a working tree, only `mori.toml` and the
    `.mori` files in `src/` are written, links are refused, and addresses are `https`, `ssh` or
    `file` ones without a password.
  - Warnings in another package are not shown. A name that another package declares is not renamed.
- **Consequences:**
  - A repository without version tags cannot be a package.
  - A package in a folder has no hash, since it is there to be changed.
  - As in Go, versions `0.x` count as one major version, though they often break what uses them.
  - A package without `uses` can still misuse what it is handed: a capability passed to it is its
    to use.

## D0150 · The editor shows mistakes in `mori.toml`

- **Status:** accepted
- **Context:** `mori.toml` has diagnostics with spans and fixes (D0147, D0149), but only the commands
  that read it showed them. A mistake there also hides a project's packages, and the editor
  reported that at each import, without saying what the mistake was.
- **Decision:**
  - `mori lsp` takes a document named `mori.toml` as a manifest, and gives its mistakes and their
    fixes as it is typed. Other requests about it, such as formatting, have no answer.
  - While a file of a project is open, the mistakes in the project's `mori.toml` show even if it is
    not open, as an imported file's do.
  - Imports follow the saved `mori.toml`, not the text being typed. A half-typed line would
    otherwise put errors in every open file. `mori add` reads the saved one too.
- **Consequences:**
  - The extension also starts when a folder has a `mori.toml`, in it or one level down.
  - What needs more than the file is reported elsewhere: a package that is not installed is an
    error at its imports, and a folder that is not there is one from `mori add`.

## D0151 · The playground's editor completes and explains

- **Status:** accepted
- **Context:** `lib/query` answers an editor's questions, and was kept apart from the language server
  so that the playground could use it too (D0144). A visitor who does not know Mori needs that
  help most.
- **Decision:**
  - The playground's requests gain `complete` and `hover`, which give what the language server
    does. They run no code.
  - The editor stays a textarea with a colored copy behind it. The copy says where the text is on
    the screen, so the lists need no editor library.
  - A worker answers one request at a time, and a new one ends the last. So questions and checks
    wait for each other, a question that a newer one replaced is dropped, and none is asked while
    a program runs.
  - Names complete as they are typed. Enter ends the line when the name is already whole, and
    Escape closes the list for that name.
- **Consequences:**
  - The compiler's download grows by 2%, to 757 kB with gzip. An answer on the longest examples
    takes about 10 ms.
  - Showing a call's parameters, finding references and renaming are left to `mori lsp`.
  - On-screen keyboards that compose words do not open the list, and touch has no way to ask for
    an explanation.

## D0152 · A call can say how long it waits: `within`

- **Status:** accepted; changes the crash text of a call that times out (D0041)
- **Context:** A call waits up to 5 s (D0041), and since D0148 every plain send is a call. So
  `store.save()` can crash its caller after five seconds, and nothing in the program says so. No
  program can choose another limit either: a cache that should answer in 50 ms and a report that
  takes a minute both get five seconds. A reader of the language asked for explicit deadlines.
- **Decision:**
  - `within` after a message send gives the longest it may take, as a `Duration`:

    ```mori
    store.save() within 500ms            // crashes the caller if it is late
    try store.save() within 500ms        // Err(Timeout) if it is late
    async store.save() within limit * 2  // the task keeps that deadline
    ```

  - It belongs to the send, inside `try` and `async`, and takes an operand as tight as `*`. So
    `store.count() within 1s + 2` adds 2 to the count, and `(try store.get(key) within 1s)?` needs
    the parentheses it needs today.
  - After anything but a message send it is an error, and after `send` too, since nothing waits
    there.
  - `within` is no keyword. It has its meaning only after a call, on the call's last line, where
    a name is a syntax error today. So no program changes, and `within` can still name things.
  - Without it, a call still waits 5 s. With no limit, two actors that call each other would hang
    and say nothing. A limit required at every call would be copied more often than chosen.
  - The deadline works as D0087 has it: it starts when the message is sent, and is on the run's
    clock, so `simulate` replays it. A limit of zero or less times out at once, with the message
    sent all the same.
  - A crash says how long the call waited, `the call to Store#1's save() timed out after 5s`, and
    a call without `within` adds that `within` after a call sets another limit. `Timeout` keeps
    no field, so a `match` on a `CallError` stays as it is.
- **Consequences:**
  - A deadline stops the waiting and nothing else. The handler may still finish, and the calls it
    makes have limits of their own. So "timed out" never means "not saved".
  - There is no way to wait forever. A long job gets a long limit, or replies with a message.
  - `store.save(within: 500ms)` would need no syntax, but a handler may have a label `within`,
    and the limit is not for the handler to read.
  - An actor cannot set a limit for all calls to it. That can be added if programs repeat one.

## D0153 · Encoding and decoding JSON are two protocols, and an opaque type writes its decoder

- **Status:** accepted; changes D0023, D0057 and D0074
- **Context:** An opaque type exists so that every value of it went through its module (D0023).
  `derive(Json)` breaks that: with `opaque type Email = String derive(Json)`, `Email.parse("nope")`
  is an `Err`, and decoding `{"email":"nope"}` gives a `User` with `Email("nope")` in it. D0074
  and the design say so, but the language leads there. `Json` has no `impl` (E0100), so without the
  derive an `Email` cannot be in any type that derives `Json`. url-shortener's `Code` derives it
  under a comment that says only its module can make one, and only ever encodes it. A reader of the
  design asked for the two directions to be apart.
- **Decision:**
  - The prelude has two protocols in place of `Json`:

    ```mori
    pub protocol ToJson { fn to_json(self) -> json.Value }
    pub protocol FromJson { fn from_json(_ value: json.Value) -> Result[Self, json.Error] }
    ```

    `json.encode` needs `ToJson`, and `json.decode` and `json.from_value` need `FromJson`.
  - `Json` stays as a name for both, in `derive(...)` and as a bound. So a record or a variant type
    that derives `Json` stays as it is, with the same JSON.
  - An opaque type may derive `ToJson`, whose form is its value's, as now. Deriving `FromJson` or
    `Json` on one is an error, with a fix that leaves `ToJson`. That holds for every opaque type,
    since the compiler cannot tell which of them check their values.
  - Any type may have an `impl` of either. An opaque type's decoder goes through its own check:

    ```mori
    impl FromJson for Email {
      fn from_json(_ value: json.Value) -> Result[Email, json.Error] {
        let text = json.from_value[String](value)?
        Email.parse(text).map_err(json.invalid)
      }
    }
    ```

    `json.invalid(message)` is new, and makes a `json.Error`. A failure still says where it was:
    `email: not an email address`.
  - `from_json` makes a value rather than taking one, so a protocol function may leave out `self`.
    It is called on the type, `Email.from_json(value)`, or on a type parameter with that bound,
    `T.from_json(value)`. This is for every protocol, not only this one. The grammar forbids it
    today, but the checker lets it by, and calling one through a type parameter is then an internal
    error. That has to be fixed whatever is decided here.
  - `JsonKey` stays as D0076 has it. No opaque type has it.
- **Consequences:**
  - An opaque type's values all come from its module again, and code outside can rely on it.
  - A type whose JSON differs from its fields, such as one with a stable format to keep, can write
    its own, which D0074 promised and E0100 refused.
  - It breaks each opaque type that derives `Json`. In this repository that is url-shortener's
    `Code`, which needs only `ToJson`.
  - An opaque type with nothing to check, such as an id, writes `Ok(Id(json.from_value(value)?))`.
    That is the cost of the rule, and it says in the module that any value will do.
  - A `Decimal` is decoded from the digits as written, which a `json.Value` does not show. A decoder
    that hands its value on to `json.from_value` must keep them, and the tests have to say so.
    So a number that a `Float` would round holds its digits after the `Float`, where a program
    that matches, shows or compares the value does not meet them.
    Lists of records with such numbers take about 6% longer to read and write than before; text,
    integers and records read straight into place take no longer.
  - Within `derive P for T`, `T` now has `P`, so the derive's functions can call one another, with
    or without `self`. Before, even `self.other()` was an error there.
  - Protocol functions without `self` are a real addition to the language. The smaller choice is a
    derive that names a function, `derive(ToJson, FromJson(parse))`. It is shorter, but it is syntax
    for one protocol, takes only functions of one shape, and leaves hand-written JSON impossible.
  - `Encode` and `Decode` were the names suggested. These two make and read a `json.Value`, so their
    names leave room for other formats.

## D0154 · What can be a map's key

- **Status:** accepted; Josh approved it, though it breaks programs that worked before
- **Context:** Any type can be a map's key, even one with no `Eq`. A function is such a type, and
  two functions cannot be compared. The checker let `%{ { 1 } => 1 }` by, then a built program
  stopped with an internal error, and `mori run` did as soon as two such keys met. The fuzzer found
  it. `group_by` already needed `K: Eq`, so its map and one written out followed different rules.
- **Decision:** putting a key into a map needs its type to have `Eq`: in `%{ k => v }`, `m[k] = v`
  and `Map.from_list`. One without it is E0075, with a fix that derives it. A generic function that
  makes a map with keys of its type parameter writes `K: Eq`, as it does to use `==`.
- **Consequences:**
  - A map never meets a key it cannot compare, and the rule is the same everywhere.
  - It breaks a map whose keys are a record or variant that does not derive `Eq`, which worked before,
    and a generic function that makes a map without the bound. The fix is a word in each.
  - An extension of `Map[K, V]` that adds keys needs the bound as well, and an `extend` block had
    no way to give one. So its methods may restate `K` with bounds, `fn merged[K: Eq](self, ...)`,
    as D0066 lets a method in the type's own module do.
  - An empty `Option` or list as the only key, `%{ None => 1 }`, needs its type written, as
    `None == None` does.
  - Maps still compare keys by their contents, whatever an `impl Eq` says, as now.
  - The smaller choice is to refuse only key types that hold a function. It breaks nothing that
    works, but leaves `group_by` stricter than the rest, and a generic function could still be
    given a function as its key.

## D0155 · Code that runs while compiling has a limit

- **Status:** accepted; Josh asked for a limit, and this record chooses it
- **Context:** `comptime` calls, constants and sigils run in the compiler (D0033, D0052), and nothing
  stopped one that never ends. `mori check` then hung with no message, and so did `mori run`,
  `mori build` and `mori test`. Only the editor (D0144) and `Mori.eval` (D0085) stopped it.
- **Decision:**
  - One call, constant or sigil may make 50 million calls and loop steps. They are the steps that a
    plugin's reductions count. That is one or two seconds of work.
  - It may also use 10 seconds of processor time, since one step can be slow: growing a list copies
    it. The compiler looks at the time every 2,000 steps.
  - It may hold 1 GB of memory, sampled as a plugin's is, and what D0086 has a plugin pay for before
    it is made counts here too. Code that doubles a text at each step needs few steps and little
    time to use up a machine's memory.
  - One that goes over any of them is E0095, which says what it was doing. The code after it does not
    run, since more of it may read the same value and take as long.
  - A plugin's own budget bounds its compile-time code, as before.
- **Consequences:**
  - The step limit is the same on every machine. The time limit is not, but only code whose steps
    are slow reaches it first.
  - Slow code that does finish may now be refused. No program can raise the limit. If a real one
    needs more, an option of the command could.
  - The memory limit is an estimate, and one step can pass it by what it makes. Doubling a list took
    1.9 GB before it stopped.
  - A browser gives no memory to sample. A text, list or `BigInt` that keeps growing there meets the
    longest one that the browser can hold instead, which is the crash `out of memory`, as it is in a
    program that runs, and so E0095 here.

## D0156 · An editor warns about compile-time code it cannot wait for

- **Status:** accepted; Josh asked for it
- **Context:** The language server stopped compile-time code after half a second (D0144), and said so
  only in its log. An endless constant looked fine in an editor.
- **Decision:**
  - The code that was running gets a warning, W0006, that says where it was. It is not an error,
    since the code may finish: `mori check` gives it longer (D0155) and has the last word.
  - All of a program's compile-time code has half a second together, as before. What finished in that
    time still counts, and may have errors. What comes after the code that was stopped does not run.
  - It is a diagnostic like any other, so every editor that uses the server shows it.
- **Consequences:**
  - `mori check` never gives W0006, so an editor can now show one thing that the command does not.
  - Half a second of a slow or busy machine is less work than of a fast one, so code near the limit
    may get the warning on one and not on the other.

## D0157 · A tree-sitter grammar, held to the compiler's own trees

- **Status:** accepted; Josh asked for it, and `docs/design.md` planned it
- **Context:** Neovim, Helix and others color a language from a tree-sitter grammar. That is a second
  parser of Mori, which can come to disagree with the first.
- **Decision:**
  - `editors/tree-sitter-mori` has the grammar, its queries for colors and folds, and a scanner of
    about 60 lines in C, the language tree-sitter runs one in. The scanner decides where a newline
    ends a statement (D0001). No part of the compiler uses any of it.
  - `docs/grammar.md` stays the source of truth. A test writes tree-sitter's tree as `mori parse`
    writes the compiler's, and the two must be the same for every program in the repository, its
    documents and its tests. CI runs it.
  - The parser that tree-sitter makes from the grammar is committed, so that installing it takes only
    a C compiler. A test makes it again and compares.
- **Consequences:**
  - A change to Mori's syntax changes this grammar too, or CI fails.
  - The grammar takes some programs that the compiler refuses, since a color need not wait for a
    program to be right. It refuses a few layouts that the compiler takes and `mori fmt` never
    writes, such as a line break before a block's `->`.

## D0158 · A reference from doc comments

- **Status:** accepted; Josh approved the plan, and `docs/design.md` planned the command
- **Context:** Someone who uses a module finds what it offers by reading its source or pointing at
  names in an editor. The doc comments are there, and `mori test` runs their examples (D0040).
- **Decision:**
  - `mori doc` writes a folder of HTML pages about a project's `pub` declarations, one for each
    module, with a search. A page opens as a file, with no server and no network. `--json` prints
    the same as data, which `docs/reference-json.md` describes. `--std` documents the standard
    library.
  - A signature is the text its author wrote, without `pub`. Each type, protocol and actor in it
    links to its own entry, by what the resolver says it means. An opaque type is shown without its
    representation. A project's `main` is left out, and so is a module that offers nothing.
  - A doc comment before the `module` header is about the module. The parser took one there before
    and nothing read it. Its examples run as tests, like any others.
  - Doc comments are Markdown, of which the pages show paragraphs, lists, headings, fenced code,
    code, emphasis and links to web pages. The rest is shown as written, and no HTML in a comment
    is let through. Code that is the name of an entry in the module links to it.
  - The pages go to `doc` in the project, which holds a `.gitignore` for itself, or where `-o` says.
    The command writes only into a folder that is new, empty or its own, which a list of its files
    in there tells it.
- **Consequences:**
  - A project with errors has no reference until they are fixed, since what a name means may not be
    known.
  - Links to a dependency's types, or from a project to the standard library, wait for pages of
    those to be somewhere. The JSON names the module and the type already.

## D0159 · The standard library documents everything it offers

- **Status:** accepted; Josh approved the plan
- **Context:** `mori doc --std` (D0158) showed a signature alone for two in three of the standard
  library's public declarations, and no example at all.
- **Decision:**
  - Each has a doc comment, and an example where one helps. A test fails when one has none, or
    when one names a decision record, which its readers do not have. An `impl` needs none.
  - An example in the standard library is written as a module that imports the library would write
    it: `json.parse("[1]")`, not `parse("[1]")`. The test runs them all in such a module. A
    program's own examples still run in their module's scope (D0040).
- **Consequences:**
  - Whoever copies an example from the reference or from an editor's hover can run it.
  - `mori test` does not run the standard library's examples, since a file whose functions are
    built in is no program. Only the test here does.
  - Functions that change a `var`, wait, or need a capability have no example, since an example is
    one expression that gives a value.

## D0160 · A project's reference links to the standard library's on the web

- **Status:** accepted; Josh asked for it
- **Context:** D0158 left a project's signatures with no links to the standard library's types, since
  its pages were nowhere. They are on mori-lang.org now.
- **Decision:** `mori doc` links a standard library type, protocol or actor in a signature to its
  entry at `https://mori-lang.org/docs/std/`. The pages of `mori doc --std` still link to each other.
  The JSON names the module and type, as before, and leaves the address to its reader.
- **Consequences:**
  - The pages still open with no network, and fetch nothing. Only following one of these links
    needs it.
  - The site has the latest reference, which may differ from the version a project uses. Before
    Mori has releases there is only one to link to.
  - The site's addresses are now in other people's pages, so they should stay as they are. A test
    checks that the two agree.
  - Types of other packages still have no links.

## D0161 · A file operation says why it failed

- **Status:** accepted; Josh approved it. Made for finding 1 of the Phase 4 review
- **Context:** `FsError` had `NotFound` and `Outside`. A full disk, a missing permission and a path
  that is a directory were all `NotFound`, so a program could not tell a file that is not there yet,
  which it may create, from one it must not replace.
- **Decision:**
  - `FsError` gains `Failed(String, why: String)`: the name, and the system's reason as a clause, as
    `http.Error`'s `Failed` words it. It shows as `could not use notes.txt: permission denied`.
  - `NotFound` means only that the system found no such file or directory. A name that holds a NUL
    is one, since no file can have it.
  - A name that leads outside the directory is `Outside` whether or not anything is there. The answer
    comes from the name alone, before the disk is touched, so a program cannot use a handle to find
    out what exists beyond it.
  - `create` gives `Ok` only when the path is a directory in the end. When it or a parent is a file,
    it is `Failed`, with `not a directory`.
  - `write` gives `Ok` once the system has taken every byte and the file has closed. It does not
    wait for the disk to have them, as `fsync` would.
- **Consequences:**
  - A `match` that named both cases with no `_` needs a third arm.
  - A symlink inside the directory could still lead out of it. D0164 closes that way too.
  - The reason is the system's text, so it can differ between systems. A program should not match
    on it.

## D0162 · std/http refuses text that would add lines to a message

- **Status:** accepted; Josh approved it. Made for finding 4 of the Phase 4 review. It amends
  D0092
- **Context:** A client wrote a URL's path into its request line as it was, and a server wrote a
  handler's headers. Text from outside that held a line break could end the line and begin another:
  a second header, a body, or a whole second request, which `Net.only` does not limit.
- **Decision:**
  - Such text is refused, not cleaned, since what is left after cleaning is not what anyone meant.
  - A URL that holds a space or a control character is `Failed`, before anything is looked up or
    sent. Control characters are those below U+0020, and U+007F. The error does not repeat the
    URL, whose line breaks would reach a log.
  - An answer is refused when a header's name is not an HTTP token (RFC 9110), or its value holds a
    control character other than a tab. It is reported and answered as a status outside 100 to
    599 is: `crash handling GET /path: ...`, and 500. The report names the header, but does not
    repeat a bad name or value.
  - `Response` is a public record that anyone can build, so the check is where an answer is sent.
    Headers that the server sets itself, which it drops from the handler's, are not checked.
- **Consequences:**
  - A URL with a space in it used to be sent and be refused by most servers. A program has to escape
    it, for which the library has no function yet.
  - Text outside ASCII still goes as its UTF-8 bytes, in URLs and in headers.

## D0163 · A server outlasts clients that hold connections open

- **Status:** accepted; Josh approved it. Made for finding 3 of the Phase 4 review. It amends
  D0092
- **Context:** A server set no timeout, so a client that sent half a request held a connection for as
  long as it liked. Enough of them used up the program's file descriptors. The system then refused
  to accept another, which ended the server for good, though the connections closed later.
- **Decision:**
  - A client has 10 seconds from when its connection is accepted to send its whole request, and is
    answered 408 when they pass.
  - An answer that its client takes none of for 10 seconds is dropped. Any progress starts the 10
    seconds again, so a large answer may take as long as it needs.
  - A server holds a limited number of connections at once, and leaves the rest waiting in the
    system's queue until one closes. A built program takes three quarters of its descriptor limit,
    which leaves the rest for files and clients. The interpreter cannot ask for that limit without C
    of its own, and its `select` takes no descriptor above 1023, so it holds 192: three quarters of
    256, the lowest default among the systems Mori runs on.
  - When the system still refuses a connection for want of descriptors or memory (`EMFILE`,
    `ENFILE`, `ENOBUFS`, `ENOMEM`), the server tries again 10 milliseconds later. Any other refusal
    ends it, as before.
  - A connection counts until it closes, however its request's process ends. A link can end one in the
    middle of its handler. Its client then gets 500, as when the handler crashes, and a crash that the
    link carried is reported as `crash handling GET /path: linked to Worker#2, which crashed: REASON`.
    That answer is tried once, since the process that ends the request cannot wait for its client.
- **Consequences:**
  - None of these limits can be set. They suit a server that only its own machine can reach. When
    `listen` takes a host, 16 MiB in 10 seconds may be too much to ask of a client.
  - How long a handler takes is still the program's to limit, and a slow one counts as an open
    connection.
  - Each server counts its own connections, so two busy ones can still run out together. They then
    wait and try again.
  - A program that uses up its descriptors itself has a server that waits without saying so.
  - macOS closes a waiting connection when `accept` finds no descriptor for it, where Linux leaves it in
    the queue. So a server looks for a free descriptor before each `accept`.

## D0164 · A directory handle follows a symlink only while it stays inside

- **Status:** accepted; Josh approved it. Made for finding 2 of the Phase 4 review. It amends
  D0063, and is the record CLAUDE.md asks for before C goes in `native/`
- **Context:** A handle checked only the text of a name, so a symlink inside the directory led out
  of it: `Dir[Read]` read files beyond it and `Dir.write` made them. What came back also said
  whether the link's target was there, which D0161 rules out for names.
- **Decision:**
  - A link that stays inside the directory works, in any part of a name, to a file, a directory or
    another link. `..` after a link goes up from where the link led, as the system has it.
  - A link that leads out is `Outside`, whether or not its target is there, and so is any link to an
    absolute path, even one that points back inside. The answer comes from the link's own text,
    before anything beyond the directory is touched.
  - The handle's own path may go through links. Whoever made the handle chose it.
  - A name is followed one part at a time, from an open descriptor of the directory, with `openat`
    and `O_NOFOLLOW`. Links are read and followed by hand, and `..` returns to the directory the
    walk came from. Nothing is looked up twice, so a link swapped in meanwhile is not followed.
    After 40 links the name is `Failed`.
  - One C file, `runtime/rt_beneath.c`, does this for both tiers. OCaml has no `openat`, so a second
    stub in `native/` compiles that file for the `mori` command, which hands it to the interpreter
    as it does D0122's. `lib/interp` still holds no C.
- **Consequences:**
  - A link to an absolute path, such as `/dev/stdin` or many in `/etc`, no longer opens. A handle to
    where it leads does.
  - Linux's `openat2` could do the walk in one call, but other systems have nothing like it, and two
    ways to follow a name could come to disagree.
  - A hard link or a mount inside the directory is part of it, since nothing tells them apart from
    any other file.
  - A deep name holds a descriptor for each directory on its way while it opens.

## D0165 · A statement that does nothing is a warning

- **Status:** accepted; Josh approved it. Made for finding 7 of the Phase 4 review. It
  extends D0078. D0171 adds to it
- **Context:** A newline ends a statement (D0001), and `-` can begin one. So `let total = 10` with
  `- 4` on the next line gave 10, and `mori check` said nothing. A next line that starts with `[` or
  `(` has the same trap.
- **Decision:**
  - D0001 stays. An expression whose value nothing uses is warning W0007 when it can have no effect
    of its own: at its top, inside any parentheses, is an operator, a literal, a name, a field, an
    index or a block. It covers the same places as D0078, and `let _ = e` silences it.
  - A call or a message is never one, since it may be made for its effect. So `a |> f` is not, and
    nor is `a && f()`, `a || f()` or `a ?? f()`, whose right side is a call that only sometimes runs.
  - A value of type `()` is not one: `_ -> ()` says that an arm does nothing.
  - A `Result` still gives W0004, and not both.
  - When the statement starts with `-` after one that ends in an expression, the fix moves the `-` up
    to the end of that line.
- **Consequences:**
  - The operands may still have effects, as `f() + 1` does. The warning is about the sum.
  - `- 1` on the line after a function's last `return n` gives no warning. It is the function's last
    expression, and so used, though it is never reached. D0171 warns about it.
  - A copying method whose result is dropped, such as `xs.appended(4)`, still gives no warning. It
    needs a mark on the method, which D0029 foresaw and which is a change to the language.

## D0166 · A built program's maps hash from a seed of each run's own

- **Status:** accepted; Josh approved it. Made for finding 5 of the Phase 4 review
- **Context:** A map placed text by FNV-1a from a fixed start, and an `Int` by its product with a
  constant. Anyone could work out keys that share a place, so that each lookup passed all the
  others: 100,000 such keys in 1.3 MB of JSON took 32.8 seconds to decode. The interpreter's maps are
  trees, and have no such keys.
- **Decision:**
  - A program draws 32 bytes from the system's entropy as it starts, before any other thread, and
    every hash of a key depends on them.
  - `String` and `Bytes` keys use SipHash-1-3, as Rust's and Python's maps do. Numbers, and the parts
    of a composite key, are multiplied by a secret word into 128 bits, whose halves are combined.
  - Consecutive `Int` keys still need no index and no hash.
  - The seed is always used, not only once a probe runs long. That would need a second hash and a
    rebuild, and would save about a nanosecond for each use of a short key.
  - Built with `MORI_COUNT_PROBES` in `$CFLAGS`, the runtime counts the slots its maps look at, for the
    test.
- **Consequences:**
  - Nothing a program prints changes, since maps keep insertion order and no hash is ever shown.
  - Measured on one machine, setting and reading a key took about 20% longer for numbers of up to 7
    digits as text and 25% longer for scattered `Int`s in a map of 1,000, and 5 to 10% longer in one
    of 200,000. Text of 20 to 30 bytes took a third less time, and of 100 or more a quarter of it.
    Startup did not change.
  - The multiplication is not a cryptographic hash. It is meant for someone who cannot see the seed or
    time single lookups closely, which is what other languages' fast maps assume too.

## D0167 · Built-ins charge steps for the work they do

- **Status:** accepted; Josh approved it. Made for finding 6 of the Phase 4 review. It amends D0086
  and D0155
- **Context:** A call or a loop step cost one step, however much a built-in inside it did. A plugin
  with 1,000 reductions multiplied long numbers for 99 seconds and matched a long text for 168, and
  nothing else in its host ran meanwhile. A constant did the same to `mori check` for 116 seconds:
  the 10 seconds of D0155 are looked at only every 2,000 steps, which it never made.
- **Decision:**
  - A built-in counts towards a plugin's reductions and compile-time code's 50 million steps by the
    work it does. Reading 64 bytes of text is one step, and so is reading 4 elements of a list. Other
    work is measured in the same unit, from what it costs: multiplying and dividing long numbers,
    reading and writing their digits, matching a regex, comparing, sorting, and JSON.
  - It charges before it starts when it can know the cost, and otherwise as it goes. So it stops
    partway, in the way that running out of steps always has.
  - A new built-in pays for the size of what it is given and makes without anyone adding it. One that
    should not is named in `Cost.rule`, and a unit test lists those.
  - A built-in passed as a function, as in `xs.map(f)`, takes a step for each call, as any function
    does.
  - Charges come from sizes, not from a clock, so code runs out at the same place on every machine.
  - Compile-time code also has a timer for D0155's 10 seconds of processor time, in case a built-in
    charges too little. Windows and browsers have no such timer, and only look at the clock between
    slices, as before.
  - A program with no budget is not charged. Its processes take turns as they did, and a seed of
    `simulate` still gives the same run.
- **Consequences:**
  - A budget that was enough may no longer be, for code that handles much text or long lists. Copying
    a megabyte takes about 16,000 reductions, where it took one.
  - A step still takes longer in some built-ins than in others: from 2 to 270 ns in most of the ones
    measured, and about 3 µs in `Url.parse` of a short address and in `spawn`.
  - Code that is charged goes through a value once more before it compares it or writes it as JSON.
  - `Decimal`s of very different sizes now compare without being given the same places. The results
    are the same.
  - Looking up a short `Decimal` in a map charges for that key, not for a far longer one that the map
    may hold.

## D0168 · An actor ends itself with `finish`

- **Status:** accepted; Josh approved it. Made for finding 8 of the Phase 4 review. It adds a
  keyword, and amends D0047, D0081 and D0084
- **Context:** A life ends only by a crash, a link, a supervisor or the end of the run (D0084). So a
  server that spawns an actor for each session grows until it dies. A crash is no way out: it prints
  a report, ends whatever is linked, and gives back little. Built, 400,000 actors that each held a
  list of 200 numbers and then crashed kept 802 MB, about as much as if they had lived.
- **Decision:**
  - **The jump.** `finish` is a jump, as `return` is. `finish value` replies with `value` and ends the
    actor's life. A handler without a result writes `finish` alone, and `finish value if done` guards
    it. Its value has the handler's result type.

    ```mori
    actor Session(user: String) {
      state lines: List[String] = []

      on add(line: String) { lines.append(line) }
      on close() -> List[String] { finish lines }
    }
    ```

  - **Where it goes.** Only in a handler's own body, `down`'s included. In a private function, a block
    or a field's initializer it is an error with a code of its own. A private function that decides
    the end returns a `Bool`, and the handler finishes.
  - **The reason.** `ExitReason` gains `Finished`, shown as `finished`. `Stopped` still means that
    something else ended the actor.
  - **Order.** The life ends before the reply is given. So a caller that has the reply never finds the
    actor still running.
  - **Its mailbox.** Calls that wait in it fail with `Ended(Finished)`, and so does every call made
    later. Casts are dropped. After a crash, later calls still fail with `Stopped` (D0081).
  - **Links.** `Finished` does not travel along a link: the other end goes on, without the link.
    Linking to an actor that has finished makes no link and does not crash, so it does not matter
    which came first.
  - **Monitors.** They send `down` with `Finished`, at once if the actor has already finished.
  - **Supervisors.** A finished actor never lives again. Its supervisor drops it from its children and
    counts no restart, and a later `OneForAll` or `RestForOne` restart passes over it. So does a
    supervisor that is given it, or that restarts and takes its first children again.
  - **Adding children.** `Supervisor.add(child, to: app)` puts `child` last among a running
    supervisor's children, and returns it as `link` does. It runs in the caller, as
    `Supervisor.start` does, and not as a message: a mistake crashes the caller and not the
    supervisor, and a child can add a sibling without waiting for itself. A child that has crashed
    already is restarted at once. It crashes the caller if the supervisor has ended or the child has
    another one.
  - **Memory.** Finishing frees the actor's state, header, mailbox and stack. The interpreter forgets
    the actor. A built program keeps about 90 bytes, since any `Ref` may still point at them. (Only
    while something does, since D0177.)
- **Consequences:**
  - A `match` over `ExitReason` with no `_` arm needs an arm for `Finished`.
  - `finish` can no longer name a value, function or handler. No example, benchmark or test does. The
    review suggested `stop`, but `http.Server.stop` has that name, and `Stopped` means something else.
  - Nothing in a handler's type says that it may end the actor. Its doc comment should.
  - A helper that an actor linked to outlives it when it finishes, as in Erlang. The actor can tell the
    helper to finish first, or the helper can monitor the actor and finish in `down`.
  - Children added later are not taken again when their supervisor restarts, as in Erlang. The limit of
    3 restarts in 5 seconds covers all children together, so a pool whose sessions crash often would
    end its supervisor. Sessions that should not be restarted need no supervisor.
  - A built server still grows by that record for each actor, about 90 MB for each million, and by
    another 24 bytes for each monitor. The process of an HTTP request now leaves no more than that.
  - A crash still leaks what its handler held (D0107).
- **Left for later:** Ending an actor from outside, freeing the last record, and collecting idle actors
  that no `Ref` reaches. The last two need counted refs between threads. Restart policies for each
  child, and a limit that can be set, wait for a program that needs them.

## D0169 · The library grows past the corpus

- **Status:** accepted; Josh approved it. Made for finding 9 of the Phase 4 review. It amends D0050, D0060 and D0092
- **Context:** The library has what the corpus calls and little else. A program cannot turn a `Float`
  into an `Int`, list a directory or see a request's headers. Checking the review's list found more:
  - `stdin.lines()` waits for the end of input, and what was printed stays in a buffer until then. So
    a prompt shows only after the answer. `mori run` holds output back during a `sleep` too, even on
    a terminal.
  - On a terminal, a built program's `stdin.lines()` needs Ctrl-D twice.
  - `Random.string` makes tokens, but neither tier draws from a cryptographic generator. Built
    programs step a 64-bit counter, and `mori run` uses OCaml's `Random`. Someone who sees enough
    tokens could work out the next.
- **Decision:**
  - **What gets in.** A function is added when a program needs it. When one side of a pair is there,
    the other may join it, as `first` joins `last`. Ten new programs join the corpus, written before
    the functions they need: a guessing game, a log filter, a file tree walker, a duplicate finder, a
    journal that appends, an image writer, a text diff, a statistics report, a forest fire simulation
    and a notes service with tokens. What they need beyond this list is added to this record and
    flagged. They needed nothing more.
  - **Reading input.** `stdin.lines()` gives a `Stream[String]`, which `for` accepts and which hands
    over each line as it arrives. The design's `for line in stdin.lines().filter({ ... })` stays as it
    is written, and becomes true of a log that grows.
    - A `Stream` has `map`, `filter`, `filter_map` and `enumerate`, which wait for nothing, and
      `to_list()`, which reads to the end. `next() -> T?` gives one element.
    - `Stdio.read_line() -> String?` answers a prompt, and is `None` at the end of input.
    - Each line is given once. A second `lines()`, `read_line` or `read_all` goes on from where the
      last one stopped, and two actors that read share the lines between them.
    - Only the process that reads waits. The others go on.
      In a simulated run and in a callback from C (D0121), where a process cannot wait apart from
      the others, a read holds them all up.
    - The first end of input is the last, on a terminal too. `forall x in xs` does not draw from a
      stream.
  - **Writing output.** `Stdio.write(text)` prints with no newline, and `Stdio.print_error(text)`
    writes a line to standard error, after sending what was printed before it. A program sends what
    it has printed before it waits for input, a clock or a socket, and once none of its processes
    can run.
  - **Numbers.** `Float` gains `to_int`, `floor`, `ceil`, `round`, `abs`, `sin`, `cos`, `tan`, `atan2`,
    `exp`, `ln`, `log2` and `log10`. `Int` and `Decimal` gain `abs`.
    - `to_int` drops the fraction. It crashes on a NaN or a number that does not fit, as overflow and
      `UInt8.from` do.
    - `round` takes a half to the even side, as `to_fixed` does (D0072).
  - **Randomness.** `Random` gains `int(in: 1..=6)`, `float()`, from 0 up to but not including 1,
    `pick(xs) -> T?` and `shuffled(xs)`.
    - `env.random` is the secure one. It draws the system's own random bytes, a block at a time, in
      both tiers, and the browser's in the playground. A program that cannot get them crashes. It no
      longer falls back to the time.
    - `Random.seeded(7)` is the one for games, simulations and tests. It gives the same values on every
      run, tier and machine. It needs no capability, as `ManualClock` does not, and its docs say never
      to make a token with it.
    - The seeded one is SplitMix64, which `forall` already uses. Its state is a single word, so actors
      on different threads can share one without a lock. `rand` is weak and differs between systems.
      The Mersenne Twister (mt19937) keeps 2.5 KB, would need a lock, and can be predicted as well.
      Copies of a seeded source are one source, so what each actor draws from a shared one depends on
      which asks first. An actor that must repeat needs a source of its own.
  - **Text and lists.** `String` gains `contains`, `drop`, `strip_prefix`, `trim_start` and
    `pad_left`. `List` gains `first`, `sorted()`, and `append(all: ys)` with its copying form
    `appended(all: ys)`. `+` still does not join lists (D0045), and its error suggests
    `appended(all:)`.
  - **Files.** `Dir` gains `read_bytes(name)` and `list(name) -> Result[List[Entry], FsError]`. A
    `Dir` that can write gains `write(name, bytes:)` and `append(name, text:)`.
    - An `Entry` has a `name` and a `kind`, an `EntryKind`: `File`, `Directory`, `Symlink` or
      `Other`. Entries are sorted by name, so both tiers agree. `list(".")` lists the directory
      itself.
    - A symlink is listed as one, so a walker that enters only directories always ends. D0161 and
      D0164 hold for all of these.
  - **HTTP.** `Request` gains `headers`, in order as `Response` has them, and `header(name)`.
    `Client.with_header(name, value)` gives a client that sends that header with every request. D0162
    decides what a header may hold: with a bad one, a request is `Failed` and nothing is sent. A
    later header takes the place of an earlier one by the same name. The client sets `Host` and the
    headers that frame a message itself.
- **Consequences:**
  - A program that indexes `stdin.lines()`, counts it or reads it twice adds `.to_list()`. In the
    corpus that is the programs that keep the lines in a `let` or pass them on. The type error says
    so, with a fix. For a name, the fix goes where the `let` gives it its value, since a second
    `.to_list()` would find nothing left.
  - `Stream` is the third type that `for` accepts. A program cannot make one of its own yet.
  - A program that builds a `Request` itself must give its `headers`. A shown `Request` includes them,
    so a log of requests can hold tokens.
  - `with_header` sends its header to every host the client is asked to reach. `Net.only` narrows that.
  - The last digits of `sin`, `exp` and the like come from the system's C library, and can differ
    between systems.
  - Output is sent more often. A loop that prints and sleeps makes a system call each time round.
- **Left for later:** Reading `Bytes` from standard input, writing a file in pieces, deleting and
  renaming, a `Dir` for a subdirectory, cookies as a type, comparing secrets in constant time, the
  other inverse functions, and streams of a program's own. What text that is not UTF-8 becomes, in a
  line, a file or a file's name, is for finding 11.

## D0170 · A `String` always holds UTF-8

- **Status:** accepted; Josh approved it. Made for finding 11 of the Phase 4 review. It amends D0050
  and D0060, and settles what D0169 leaves open
- **Context:** The design says that strings are UTF-8, and `String.from_utf8` refuses bytes that are
  not. Every other way in lets them through, in both tiers: standard input, files, arguments,
  environment variables and HTTP. Such a `String` has a length and can be compared, but JSON made
  from it is not JSON, and `json.parse` accepts it back.
- **Decision:**
  - **The rule.** No `String` holds bytes that are not UTF-8. Where text comes in through a call that
    can fail, it fails. Where it comes in with no way to fail, each bad part becomes U+FFFD, `�`, as
    browsers and Python's `errors="replace"` do.
  - **Files.** `Dir.read` gives `Failed(name, "it is not UTF-8 text")`. A file read, changed and written
    back is thus never damaged unseen. `Dir.read_bytes` reads any file.
  - **Standard input, arguments and environment variables.** Bad parts are replaced. One bad byte in a
    log should not end the program that filters it.
  - **HTTP bodies.** `body` becomes `Bytes` in `Request` and `Response`, so a service can take and give
    images and archives. `body_text()` gives it as a `String`, with bad parts replaced.
    `Response.text("...")` and `post(url, body: "...")` stay, and `post(url, bytes: ...)` joins them.
  - **HTTP paths and headers.** A request whose path is not UTF-8 is answered 400, and the handler never
    sees it. Bad parts of a header's value are replaced, since old software sends Latin-1 there.
  - **JSON.** `"\udc00"` names half of a character, which no `String` can hold. `json.parse` and
    `json.decode` give an error for it, as they did for a first half alone. This was found while
    building.
  - **A program's own bytes.** `String.from_utf8(bytes)` still gives `None`, and
    `String.from_utf8(replacing: bytes)` replaces.
  - **File names.** `Dir.list` gives a name that is not UTF-8 with its bad parts replaced. Opening it by
    that name is then `NotFound`.
- **Consequences:**
  - Code that reads `body` as text calls `body_text()`, in the design's example and the corpus too.
  - Replacing loses what the bytes were. A filter that must pass them on unchanged waits for `Bytes`
    from standard input, which D0169 leaves for later.
  - Text is checked once as it comes in. Text that is all ASCII takes a fast path, as `from_utf8` has
    already. In a built program the check takes about 6 ms for 222 MB of ASCII, and
    90 ms for 190 MB with two characters past ASCII in each line.
  - The rest of the library can rely on the rule, and a test feeds bad bytes to each way in.
  - A `Request` or `Response` shown whole now shows its body as bytes, `<<78, 111>>`. Text in a string
    shows as text again with `body_text()`.

## D0171 · A statement that never runs is a warning

- **Status:** accepted; Josh asked for it in finding 17 of the review that followed Phase 4. That it has
  a code of its own, and covers `panic`, is new here. It amends D0165
- **Context:** D0165 warns when `- 1` starts a line and its value goes unused. As a function's last
  line it is used, so two mistakes went by. After `return n`, there was no warning. After `n`, the
  warning was on `n` and did not mention the `-`.
- **Decision:**
  - A statement after `return`, `finish`, `break`, `continue` or `panic` in the same block is warning
    W0008. Only the first is reported. A jump with a guard may not leave, so it does not count, and nor
    does a jump that is itself an error.
  - W0008 is apart from W0007, since a call that is never reached would have done something.
  - When the unused value is on the line above a body's last expression, W0007's note and fix are the
    ones it gives for a line that starts with `-`, `[` or `(`.
- **Consequences:**
  - A statement that has W0008 does not have W0007 too.
  - An `if` whose branches all leave does not count as a jump, so what follows it gives no warning.
  - Putting `return` or `panic` in the middle of a function while working on it now warns. Warnings do
    not stop a program from running.
  - No program in `examples/`, `bench/` or `stdlib/` gives either warning.

## D0172 · `mori test --explore` tries new schedules for a given time

- **Status:** accepted; Josh approved it. Made for finding 10 of the Phase 4 review. It amends D0083
- **Context:** A `simulate` takes its seeds from its test's name (D0083), so each `mori test` makes the
  same runs. That keeps a suite stable, but a race that those runs miss is never found, however often
  CI repeats them.
- **Decision:**
  - `mori test --explore 10m` runs every test as usual first. If one fails, it stops there. Otherwise it
    explores until the time is up. The time is a `Duration` as Mori writes one, and counts only the
    exploring. Without the flag nothing changes.
  - Exploring repeats the tests that called `simulate`, in all the files given, one after another. Each
    time, a test runs whole with one new seed from the system, and each `simulate` in it makes one run
    with that seed. That is just what `mori test --seed S` does, so a seed it finds replays the failure.
  - It stops at the first failure, reports it as `mori test` does, with the seed and the command that
    replays it, and exits with 1.
  - With no failure it ends with a line such as `explored 48210 new runs of 3 tests in 10m` and exits
    with 0. When no test calls `simulate`, it says so and exits with 1, since a nightly job that explores
    nothing is a mistake.
  - `--explore` and `--seed` together are an error.
- **Consequences:**
  - A nightly job can look for new races while the suite for each commit stays the same.
  - The time is looked at between tests, so the last one may end a little late. A run that never ends
    still hangs, as it does now.
  - Turns are equal in number and not in time, so a slow test takes most of the time.
  - The rest of a test's body runs again with each seed. Its `forall`s draw the cases they always do.
  - How many runs fit in the time differs from one machine to another, so the last line is not for a
    golden file.
- **Left for later:** new cases for `forall`, whose seed `--seed` cannot replay yet, exploring on several
  cores, the same mode in the playground, and a nightly job for this repo.

## D0173 · `<` on two `Float`s is IEEE 754's

- **Status:** accepted; Josh approved it. Made for finding 12 of the Phase 4 review. It amends D0071 and D0123
- **Context:** `==` on `Float`s is IEEE 754's, and `<` is its total order. So `-0.0 == 0.0` and
  `-0.0 < 0.0` are both true. Total order also puts a NaN first or last by its sign, which the processor
  chooses: on x86-64, `0.0 / 0.0 < 1.0` is true, and `[1.0, 0.0 / 0.0].sorted()` starts with the NaN.
  On a processor that gives that NaN the other sign, both would differ.
- **Decision:**
  - `<`, `<=`, `>` and `>=` on two `Float`s are IEEE 754's, as `==` is. `-0.0 < 0.0` is false, and each
    of the four is false when either side is a NaN.
  - That holds in a generic function too. `a < b` for a `T: Ord` means the same when `T` is `Float`, as
    `a == b` already does for a `T: Eq`.
  - Everything else that orders values uses one order for `Float`s: by number, with `-0.0` and `0.0`
    equal, and every NaN equal to the others and after all numbers. That is `sorted`, `sorted_by`, `min`
    and `max`, a map's keys, and `<` on a record, tuple, list or variant that holds `Float`s.
- **Consequences:**
  - For numbers, `<`, `==` and sorting now always agree. They differ only on a NaN.
  - No order depends on a NaN's sign, so both tiers and every processor give the same one.
  - `sorted()` leaves `-0.0` and `0.0` in the order they came, since it is stable. `min` and `max` give
    their first argument for those two. They now sort as equal, where total order put `-0.0` first.
  - `max(1.0, nan)` and `[1.0, nan].max()` are the NaN, and `min` gives the number.
  - All NaNs are one key in a map. Two whose signs differ were two keys.
  - `!(a < b)` is not `a >= b` when a NaN may be there, so neither tier may swap one for the other.
  - A sort written by hand with `<` can go wrong on a list with a NaN. `sorted()` cannot.
  - `(nan, 1) < (nan, 2)` is true, though `nan == nan` is false. The alternative makes a tuple with a NaN
    impossible to sort by.
  - A comparison in a built program is C's own. `mandelbrot` and a sort of a million `Float`s take about
    16% less time than before, and `nbody`, `matmul` and `extrema` take the same.
- **Alternatives:**
  - Keeping total order everywhere needs no change, but keeps an answer that depends on the processor.
  - Total order inside `sorted` and `max` alone would still put `-0.0` before `0.0`, where `<` and `==`
    say that they are equal.

## D0174 · Errors send their readers to the error's page, not to a decision record

- **Status:** accepted; Josh asked for it. Made for the smaller findings of the Phase 4 review. It extends
  D0159 from the standard library's docs to diagnostics
- **Context:** Over a hundred notes ended with a record's number, such as "(D0043)", and so did most
  error pages. Whoever reads an error has Mori and not its records, so the number told them nothing.
- **Decision:**
  - No diagnostic and no page in `docs/errors/` names a record, or points to the design, the grammar or
    the plan. A test reads the compiler's strings and the pages, and fails when one does. Comments in
    the code still name them.
  - In a terminal the code in `error[E0041]` is a link to its page on the web, and a last line gives the
    `mori explain` command that prints the pages of the codes shown.
  - Output that is not a terminal keeps its form, without the links and the last line. The JSON form
    gains a `page` field with the address. An editor already links the code.
- **Consequences:**
  - A page now has to say by itself what its reader needs.
  - The addresses are the repository's, until the site has pages for the errors.

## D0175 · A `///` after code on its line documents nothing

- **Status:** accepted; Josh approved it. Made while fixing `mori fmt`, which moves comments. It amends D0158
- **Context:** A doc comment attached to the next declaration wherever it stood. In
  `state total: Int = 0 /// what was sold`, the text became the docs of the member on the next line,
  which is not the one it is about. `mori fmt` moves a comment that sits inside a declaration to the end
  of its line, so there it could give the next declaration docs that were never its own.
- **Decision:** A `///` documents the declaration after it only when it has a line of its own. After code,
  or after an opening brace on the same line, it is a plain comment.
- **Consequences:**
  - `mori doc`, the editor and doc tests no longer read such a comment. No file in this repo has one.
  - Formatting never changes what is documented.
- **Alternatives:**
  - Attaching it to the declaration it follows is what its author most likely meant, but it makes a
    second way to write docs, and which declaration it ends is unclear when several share the line.
  - An error or a warning would tell the author. It can come later.

## D0176 · A program whose output cannot be written fails at its end

- **Status:** accepted; Josh approved it. Made while fixing what `mori run` did on a full disk. It completes D0169
- **Context:** `print` gives no result, so a program cannot know that its output was lost. On a full disk
  `mori run` ended in an internal error, and a built program exited with 0 as if all had gone well. A
  script that keeps the output of one would never notice.
- **Decision:**
  - The program goes on when a write to standard output fails. When it ends, standard error gets one
    line, `error: cannot write to standard output: No space left on device`.
  - Its exit code is then 1, unless it already had one that is not 0. A crash keeps 101.
  - The other `mori` commands say the same after `mori:`.
  - A program started with a standard stream closed cannot open a file in that stream's place, where its
    output would have gone into the file.
- **Consequences:**
  - Both tiers do the same.
  - A pipe whose reader has gone still ends the program at once, as `| head` does with any command.
  - A program that never ends is never told, and goes on printing to a full disk.
  - What cannot be written to standard error is lost without a word, since nothing is left to say it on.
- **Alternatives:**
  - Crashing at the write would stop work that may matter more than the output, such as a server's.
  - A `Result` from `print` would make every caller handle what nearly none can do anything about.

## D0177 · A built program frees the record of an actor that nothing names

- **Status:** accepted; Josh approved it. Made for R1 and R2 of the December 2026 review. It amends the memory part of
  D0168, and does what that left for later
- **Context:** D0168 kept about 90 bytes for each actor that had finished, since any `Ref` might still
  point at them, and each HTTP connection left as much. A server that stays up grew without end:
  100,000 connections left 9 MB, whether or not anything still named them (bench/README.md).
- **Decision:**
  - **A count.** A `Ref` is a shared block with an atomic count, as a `Task` is (D0111), and the count
    is the process record's. Each `Ref` a program holds counts, and so does the actor's life. So does
    all else in the runtime that can name a process after its life: a sleep on a manual clock, the
    other end of a link, a supervisor's list, a monitor's watcher, the caller of a call, and a C call
    on the pool. A process's timers, its place among those waiting for a reply and its place in a queue
    of ready processes count only if its life ends first, so a message pays nothing for them.
  - **The end.** When the count goes, on whichever thread, the record is freed. An actor that finished
    or a request has given up the rest already. One that crashed, or that a link ended, gives it up
    then, since only a `Ref` could have had a supervisor start it again.
  - **Places and numbers.** The place in the table goes to the next process made, so the table is as
    large as the most there have been at once. The number in `Session#12` is never used again, and is
    now 64 bits, so built and interpreted programs still print the same ones.
  - **Old names.** A `Ref` keeps its record, so it can never reach another actor. A `Monitor` holds its
    watcher's place and number, and finds nothing once that watcher is gone.
- **Consequences:**
  - The memory of a server or a program that spawns actors depends on how many there are, and not on
    how many there have been.
  - Copying or dropping a `Ref` is an atomic step. A call takes about 9% longer (20 ns), and a hop
    around `bench/ring.mori` about 9 ns.
  - `mori build --check-leaks` also reports an actor that finished and is still kept at the end.
  - What still grows: 32 bytes for each monitor made, since they are found by number; what the frames
    of a crashed handler held (D0107), which can include a `Ref` and so a record; and an actor that is
    idle and that nothing names, which lives on.
- **Alternatives:**
  - Reusing only the records of HTTP requests needs no counts in programs, but leaves each finished
    actor's record for good.
  - Reusing a record with a new generation in each `Ref` makes a `Ref` two words, or takes a lookup for
    each message.
  - Freeing records from time to time, by looking for the `Ref`s in every heap, would have to stop
    every thread.

## D0178 · An answered HTTP request has finished

- **Status:** accepted; Josh chose it. Made for finding 20 of the Phase 4 review. It amends D0084
- **Context:** A request's process ended with `Stopped` once it had answered, and `Stopped` travels along
  links (D0084). So a handler that linked to an actor the whole server shares ended it with the first
  answer, even a 200. D0168 has since given a normal end a reason of its own, which does not travel.
- **Decision:** A request that has been answered ends with `Finished`, whatever the answer was: the
  handler's, or the server's own to a request it refuses or one that comes too slowly. So does one whose
  client went away, and the server's own process when it stops. A request whose handler crashes, or that a
  link ends, still ends what it linked to.
- **Consequences:**
  - A handler can link to a shared actor.
  - A worker that a handler spawned and linked to no longer ends with the answer. It lives until it calls
    `finish`, so one that never does stays for as long as the server runs. The docs of `link` say so.
- **Alternatives:** Keeping `Stopped` and telling handlers not to link to shared actors tidies up such
  workers, but the mistake then stops the server from answering, where now it costs memory.

## D0179 · A duration too long for 64 bits is an error

- **Status:** accepted; Josh approved it. Made when the tests first ran on arm64 in CI
- **Context:** `99999999999h` passed the checker, though a `Duration` counts nanoseconds in 64 bits.
  What it became was left to the processor's conversion from a Float: the most negative duration on
  x86-64, and the longest one on arm64. `to_duration()` did the same, and the C runtime copied
  x86-64's answer.
- **Decision:** A duration literal that does not fit is E0060, as an integer's is (D0031), and
  `"99999999999h".to_duration()` is `None`, in both tiers and on every processor. A whole number of a
  unit is scaled as an integer, so it is exact; only a fraction goes through a Float.
- **Consequences:** A program with such a literal no longer compiles. It had a duration that no one
  asked for.
- **Alternatives:** Giving the longest duration instead would hide a slip such as `h` for `s`.

## D0180 · A crash says when calls wait for each other

- **Status:** accepted; Josh approved it
- **Context:** `Ping.go()` calls `Pong.ask()`, which calls `Ping.value()`. Ping handles one message at a
  time, so it cannot answer. After 5 s each call fails with a crash of its own, which says that it timed
  out and that `within` sets another limit. Nothing says that the calls wait for each other, and a longer
  limit would not help.
- **Decision:**
  - When a process of an interpreted run starts to wait for a reply, the scheduler follows the waits: from
    the actor it called to the one that actor waits for, and so on. If they lead back to the process,
    these calls are a cycle. None can be answered until one of them times out or one of the actors ends.
  - The calls fail when they would have, with `Timeout`. Nothing a program can see changes.
  - The report of a crash from such a timeout adds a line after its message:

    ```text
    crash in Pong#2 handling ask(): the call to Ping#1's value() timed out after 5s; `within` after a call sets another limit
      these calls wait for each other, so a longer limit would not help:
        Ping#1's go() waits for Pong#2's ask()
        Pong#2's ask() waits for Ping#1's value()
      at dead.mori:14:21 in Pong.ask()
    ```

    A caller outside the cycle that waited for an actor in it gets the same line.
  - The line is not part of the crash's message, since a program can read that in `ExitReason.Crashed`,
    and it must be the same built as run.
- **Consequences:**
  - A wait costs one lookup more, since most actors that are called wait for nothing.
  - Built programs report what they do now. Following waits there would take locks that D0117 removed.
    The design lets the depth of crash reports differ.
- **Alternatives:**
  - Failing the calls at once would save the 5 s, but a `try` would then see a failure in `mori run` that
    a built program gives later.
  - A warning from the checker would have to guess which actor a `Ref` names, and two actors of the same
    types often call each other without harm.

## D0181 · `mori fix` applies the fixes that are certain

- **Status:** accepted; Josh approved it
- **Context:** The design plans `mori fix`. Diagnostics carry their fixes as edits, made in some 75 places
  in the compiler, but only the editor applies them, one at a time. They are not all alike. Removing a `;`
  is always right. `..<` and `..=` are offered together for the reader to choose. "Did you mean" is a
  guess, "add the handlers" writes stubs, and `let _ =` drops an error on purpose.
- **Decision:**
  - A fix says whether it is certain: whether it only writes what the code already says in the way Mori
    wants. One that guesses a name, offers a choice, writes a hole or a stub, drops a value, removes code
    or changes a signature is not. A new fix is not certain until its author says so.
  - `mori fix [FILE]...` applies the certain fix of each error and warning that has exactly one. With no
    file it fixes the project's. Then it checks again, since fixing a syntax error can show others, until
    there is nothing more to apply or it has gone round 10 times. If two fixes overlap, the second waits
    for the next round.
  - It prints each fix it made with its place and title, then what is left, as `mori check` does, and
    exits as `mori check` does. `--check` writes nothing, lists the fixes, and exits with 1 if there are
    any.
  - It writes only to the files given or the project's `src/`, never to an installed package.
  - `mori check --json` gives each fix `"certain": true` or `false`. The editor offers "Fix all", which
    applies the certain ones.
- **Consequences:**
  - Each kind of certain fix needs a test that applies it and finds its diagnostic gone.
  - A command that says it fixes will leave most mistakes about names and types alone. Their fixes are
    still in the diagnostics.
- **Alternatives:** Applying a fix whenever it is the only one would rename `usr` to `user` where another
  field was meant, and the program might still check.

## D0182 · `--watch` checks or tests again when a file changes

- **Status:** accepted; Josh approved it
- **Context:** Checking `examples/url-shortener.mori` takes 10 ms, so the wait is in going back to the
  terminal to ask.
- **Decision:**
  - `mori check --watch` and `mori test --watch` run the command, wait for a change, and run it again until
    Ctrl-C. `--seed` goes with it. `--json` and `--explore` do not.
  - They watch each `.mori` file in the project's `src/`, its `mori.toml` and its `mori.lock`. Outside a
    project they watch the directories of the files given, which is where imports are read from.
  - They look at the files' times and sizes four times a second, and run again only if some content has
    changed.
  - Each run is a process of its own. A change that comes during one ends it and starts the next, so a test
    that never ends does not have to be stopped by hand.
  - On a terminal, each run starts on a cleared screen. Its last line says what is being watched.
- **Consequences:**
  - A large project is looked at even when nothing happens. A thousand files are a few thousand system
    calls each second.
  - `mori run` has no `--watch`, since `mori dev` is for that (D0187).
- **Left for later:** running only the tests that a change can reach.
- **Alternatives:** The system's own notices of changes are quicker, but need C for Linux and other C for
  macOS, and are not sent for some network drives.

## D0183 · A failing simulation shows a simpler run that fails

- **Status:** accepted; Josh approved it. It amends D0083's report
- **Context:** When a `simulate` fails, the report has the values that differ and a seed. The reader then
  has to find out which actor ran when. The seed's run has the answer, but it is a random one: a test with
  8 tellers that move money between 3 accounts took 64 turns, in which the seed made 51 choices that
  the baseline below would not. A prototype tried what follows, and the numbers here are its.
- **Decision:**
  - **A baseline.** A run without surprises goes depth first. When a process stops, those it made ready run
    next, in the order they became ready, before any that were ready already. So one call and all it causes
    ends before the next begins.
  - **Exceptions.** Any other run is the baseline with exceptions, each saying that at some turn another
    process ran, or that a slice ended after so many steps. A turn is named by how many messages had been
    handled and how many turns there were since the last one, so that dropping one exception seldom moves
    the others.
  - **Shrinking.** When a run made by `mori test` fails, it runs again with its seed to note its choices,
    and again as the baseline with its exceptions. Then exceptions are dropped, half of them at first and
    at last one by one, for as long as the run still crashes at the same place in the code. Passing runs
    are not recorded, so they cost what they do now.
  - **Limits.** Shrinking stops after 200 tries or 20 million calls, loop steps and turns, and one try
    after 10 times what the failing run took and 10,000 more. These are counts and not times, so one seed
    gives one report on every machine.
  - **The report.** The values, the calls and the trace are those of the simpler run, so that they agree.
    The seed is the one that failed. `--seed` with it shrinks in the same way and shows the same report, so
    the simpler run needs no name of its own.
  - **The trace.** It has one line for each message handled, in the order that handlers ended: who sent it
    to whom, the message, the reply and what it changed in the actor's state, by the fields' names. This
    says all that matters, since only handling a message changes an actor. Handlers still at work when the
    run failed come last, with what they wait for.
  - **What is shown.** A trace of up to 20 lines is shown whole. From a longer one come the lines around
    each exception: from the message before it until the process that was passed over next sends or
    answers one, or 20 lines. For the tellers, one exception is left:

    ```text
    test "money is kept" ... FAILED
      assertion failed: bank.total() == 300
      left:  295
      right: 300
      in run 2 of 500 (seed ef31b48a48e89ae1); `mori test --seed ef31b48a48e89ae1 bank.mori` replays it
      at bank.mori:33:12 in a block
      a simpler run that fails here handles 57 messages, among them:
        11  Teller#4 -> Bank#1    balance("oak") = 100
            here Teller#7 ran before Teller#4 went on
        12  Teller#7 -> Audit#2   note("start")                seen: 3 -> 4
        13  Teller#7 -> Bank#1    balance("moss") = 99
        14  Teller#7 -> Bank#1    put("moss", 94)              accounts["moss"]: 99 -> 94
        15  Teller#7 -> Bank#1    balance("oak") = 100
        16  Teller#7 -> Bank#1    put("oak", 105)              accounts["oak"]: 100 -> 105
        17  main -> Teller#7      move("moss", to: "oak", 5) = true
        18  Teller#7 -> Audit#2   note("end")                  seen: 4 -> 5
        19  Teller#4 -> Bank#1    put("oak", 102)              accounts["oak"]: 105 -> 102
    ```

  - A run with no exceptions left fails even when each call ends before the next begins, and the report says
    so: it is not a race.
  - If the run does not fail in the same way again, the report is as it is now, and says that something
    outside the run changed, such as a `ManualClock` made before `simulate`.
  - What `dbg` writes during the tries is not shown.
- **Consequences:**
  - Seeds mean what they did, since the runs that look for a failure choose as before.
  - In the prototype, 40 seeds of each of three programs gave 83 failures. All of them came back, with 1
    to 4 exceptions left. The largest run, of 607 messages, took 12 tries and 95 ms to shrink.
  - The run is simpler, but not the simplest. Another seed may give a shorter one.
  - A test has no capabilities, so running it more often does no harm. A `simulate` in a script can reach
    files, so `mori run --seed` does not shrink.
  - An actor's Core has to keep the names of its state's fields.
- **Left for later:** leaving out actors that nothing in the failure depends on, such as `Audit` here, and
  shrinking a `forall`'s case together with its schedule.
- **Alternatives:**
  - With the plain scheduler as the baseline, or one that always runs the newest process, the tellers
    failed with no exceptions at all: both start every teller at once. The trace showed eight of them
    interleaved.
  - A trace of each call, start and reply had 2,024 lines where this has 607.

## D0184 · Tests as data, one test by name, and tests in the editor

- **Status:** accepted; Josh approved it
- **Context:** `mori test` prints for people, and runs all of a file's tests. An editor that shows a test's
  result beside it, an agent, and a picture of a race on the web all need the same facts as data. The VS
  Code extension has one command, which restarts the language server.
- **Decision:**
  - `mori test --json` prints one JSON object on a line of its own as each test ends: its `file`, `name`,
    `span`, `outcome`, `cases` and `runs`. One that failed also has its `message`, the `calls` it was in,
    and from a `simulate` its `seed` and `trace` (D0183), whose messages are all there. A file that does
    not check gives an object with its `diagnostics`, as `mori check --json` prints them. As there, fields
    may be added but never change.
  - `mori test --only NAME` runs only the tests with that name, and can be given more than once. It goes
    with `--seed`, `--explore` and `--watch`. No test with that name is an error. A failing `simulate`
    suggests its command with `--only` when the file has other tests.
  - In VS Code, tests are in the editor's own test view and margin, where each can be run, or explored for
    a minute. A failure is shown at its place, with **Replay**, which runs its seed. The language server
    lists the tests in a file, so the extension does not parse Mori.
  - The language server gives inlay hints: the type of a `let`, a `var`, a `for`'s name or a block's
    parameter that has none written, unless the value shows it, as a literal, a constructor or a `spawn`
    does.
  - The playground draws a race from the same trace, with a column for each actor.
- **Consequences:** The trace's shape becomes a promise once `--json` prints it, so D0183 is used for a
  while first.
- **Alternatives:** Buttons above each test, as code lenses, work in more editors, but show no results and
  no list of what failed. They can come later from the same data.

## D0185 · `mori query authority` says who asks for a capability and who is given one

- **Status:** accepted; Josh approved it
- **Context:** A signature shows where a function gets authority (D0103), but seeing it for a whole program
  means reading every signature. For a dependency the question is what this program hands to it.
- **Decision:**
  - `mori query authority [PATH]...` prints two lists for the files here, or those given. The first has
    each function, handler and actor header with a parameter that is a capability or a type that holds one,
    as `Env` does. The second has each call that passes one to another package, by package, with its place.
  - Capabilities are the types a program can get only from `env`: `Fs`, `Dir`, `Net`, `Clock`, `Random`,
    `Stdio`, `Vars`, and `Client`, which is made from a `Net`. A `ManualClock` or a seeded `Random` has
    their type, so it is listed too.
  - Its help says what it cannot see: a block or a `Ref` can carry a capability that its type does not
    show. It is a place to start reading and not a proof.
  - `mori add` prints the public functions of a package that ask for a capability, and for a new version
    those that did not before. It does not ask for approval: only the caller can pass a capability, and a
    function that newly wants one no longer checks where it is called.
- **Consequences:** The dangerous case is still a package that was given a `Net` for one thing and uses it
  for another. The second list says which packages those could be.
- **Alternatives:** Following blocks and `Ref`s through the program would find more, but would need an
  analysis of the whole program, and would still have to guess at values held in state.

## D0186 · `mori debug` steps back by running again

- **Status:** accepted; Josh approved it. It depends on D0183
- **Context:** A simulated run is the same each time, so a debugger can go back in it. The interpreter's
  processes are fibers, whose continuations OCaml can resume only once, so a run cannot be saved in the
  middle and gone back to.
- **Decision:**
  - `mori debug FILE --only NAME` runs the test until a `simulate` fails, or with `--seed` makes that run.
    It shrinks it as `mori test` does, and opens the simpler run.
  - A position in the run is how many messages have been handled, which are the numbers in the trace. Going
    to message `n`, forward or back, runs the same schedule from the start and stops after `n`.
  - At a position it shows each actor: its header, its state by field, the messages in its mailbox, the one
    it is handling, and what it waits for.
  - A breakpoint on a handler stops each time that handler ends.
  - It speaks the Debug Adapter Protocol on standard input and output, in which each actor is a thread, and
    which has stepping back. VS Code and other editors can then show it without a debugger's interface of
    our own.
- **Consequences:**
  - A step back costs as much as the run up to there: about 8 ms in D0183's largest example.
  - Only simulated runs can be debugged. An ordinary run reads real clocks, files and sockets.
- **Left for later:** stepping by line inside a handler and seeing its local names, and a position slider
  with the trace beside it.
- **Alternatives:** Saving each actor's state after each message makes a step back free, and values are
  immutable, so it would be cheap. It cannot go on from there, but could be added to make showing faster.

## D0187 · `mori dev` changes code between messages

- **Status:** accepted; Josh approved it. It amends D0053
- **Context:** D0053 says what happens to an actor's state when `mori dev` reloads its code, for a VM that
  D0103 has since dropped. It covers a change to the actor's own fields. It does not say what else may
  change under a running program. The interpreter's records and variants hold their fields by position, so
  an old value read by code for a new type would give the wrong field.
- **Decision:**
  - `mori dev [FILE]` runs a program as `mori run` does, in the interpreter, and watches its files as
    `--watch` does (D0182). A change that has errors shows them, and the program goes on as it was.
  - A change is reloaded in place when it is to the body of a function, a handler or a constant, to an
    actor's `state` fields, or adds something new. It takes effect between messages. A handler at work
    ends as it began, and the next message gets the new code.
  - Whoever calls a function by its name gets its new code, also from a block made before the reload. So a
    server whose handler is `{ req -> route(req, store) }` uses the new `route` for its next request. The
    text of a block that is already made, a function held as a value, and `main` or a script's statements
    stay as they were, and `mori dev` says so when one of them has changed.
  - An actor whose `state` fields changed is treated as D0053 says.
  - Any other change starts the program again from the beginning, and `mori dev` says which one it was: to
    a type the program declares, to a function's or a message's signature, to an actor's header, or the
    removal of any of them.
- **Consequences:**
  - No value of an old type ever meets code for a new one, and no message arrives that its actor cannot
    handle.
  - Changing a record that an actor's state holds loses all state, though `on upgrade` could have moved it.
    That can be allowed later without breaking this rule for the rest.
  - traffic-light's `on upgrade` runs at last.
- **Alternatives:** Erlang keeps the old and new code side by side and lets each process change over by
  itself. There a value carries its shape with it. Here the checker knows it, and nothing at run time does.
