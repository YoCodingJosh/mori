Item errors.

Every variant starts with `|`, and a type without variants, a record or `opaque` would
be an alias, which Mori does not have yet.

  $ cat > types.mori <<'EOF'
  > type Shape = Circle(Float) | Square(Float)
  > type Name = String
  > opaque type Email = String
  > type Unit = | Unit
  > EOF
  $ mori parse types.mori
  (type Shape (variants (Circle Float) (Square Float)))
  (type Name (alias String))
  (type opaque Email (alias String))
  (type Unit (variants Unit))
  error[E0031]: every variant starts with `|`
   --> types.mori:1:14
    |
  1 | type Shape = Circle(Float) | Square(Float)
    |              ^^^^^^
    = note: the first variant too, so that variants line up: `type Shape = | Circle | Square`
    = help: insert `|`
  
  error[E0032]: type aliases are not part of Mori yet
   --> types.mori:2:13
    |
  2 | type Name = String
    |             ^^^^^^
    = note: `opaque type T = R` makes a new type over `R`, and a variant type starts with `|`: `type T = | R`
  
  [1]

`pub` marks items, and methods in an `extend` block; members that belong in actors stay
there.

  $ cat > members.mori <<'EOF'
  > pub let limit = 10
  > actor Counter {
  >   pub state count: Int = 0
  >   on bump() { count += 1 }
  > }
  > impl Show for Point {
  >   state shown: Int = 0
  >   on poke() { }
  >   fn show(self) -> String { "point" }
  > }
  > protocol Pinger {
  >   on ping() { }
  > }
  > extern "C" from "m" {
  >   fn cos(x: Float) -> Float { x }
  > }
  > extend Int {
  >   pub fn doubled(self) -> Int { self * 2 }
  > }
  > EOF
  $ mori parse members.mori > /dev/null
  error[E0035]: `pub` does not apply here
   --> members.mori:1:1
    |
  1 | pub let limit = 10
    | ^^^
    = note: `pub` marks items, and methods in an `extend` block
    = help: remove `pub`
  
  error[E0035]: `pub` does not apply here
   --> members.mori:3:3
    |
  3 |   pub state count: Int = 0
    |   ^^^
    = note: `pub` marks items, and methods in an `extend` block
    = help: remove `pub`
  
  error[E0036]: `state` belongs in an actor, not an `impl`
   --> members.mori:7:3
    |
  7 |   state shown: Int = 0
    |   ^^^^^^^^^^^^^^^^^^^^
  
  error[E0036]: a message handler belongs in an actor, not an `impl`
   --> members.mori:8:3
    |
  8 |   on poke() { }
    |   ^^^^^^^^^^^^^
  
  error[E0036]: a message in a protocol has no body
    --> members.mori:12:13
     |
  12 |   on ping() { }
     |             ^^^
  
  error[E0036]: a function in an `extern` block has no body
    --> members.mori:15:29
     |
  15 |   fn cos(x: Float) -> Float { x }
     |                             ^^^^^
  
  [1]

Fixed strings cannot interpolate.

  $ cat > strings.mori <<'EOF'
  > test "sums #{count} items" { assert true }
  > extern "#{abi}" { }
  > match name {
  >   "a#{b}" -> 1
  > }
  > EOF
  $ mori parse strings.mori > /dev/null
  error[E0033]: a test's name cannot interpolate
   --> strings.mori:1:6
    |
  1 | test "sums #{count} items" { assert true }
    |      ^^^^^^^^^^^^^^^^^^^^^
    = note: write `\#{` for a literal `#{`
  
  error[E0033]: an ABI string cannot interpolate
   --> strings.mori:2:8
    |
  2 | extern "#{abi}" { }
    |        ^^^^^^^^
    = note: write `\#{` for a literal `#{`
  
  error[E0033]: a string pattern cannot interpolate
   --> strings.mori:4:3
    |
  4 |   "a#{b}" -> 1
    |   ^^^^^^^
    = note: write `\#{` for a literal `#{`
  
  [1]

`spawn` labels every argument, except a name that equals its label.

  $ cat > spawn.mori <<'EOF'
  > let a = spawn Counter(10)
  > let b = spawn Member(name)
  > let c = spawn Member(name: "ada", 3)
  > EOF
  $ mori parse spawn.mori > /dev/null
  error[E0037]: this argument to `spawn` needs a label
   --> spawn.mori:1:23
    |
  1 | let a = spawn Counter(10)
    |                       ^^
    = note: an actor's header parameters are always passed by label: `spawn Member(name: "ada")`
  
  error[E0037]: this argument to `spawn` needs a label
   --> spawn.mori:3:35
    |
  3 | let c = spawn Member(name: "ada", 3)
    |                                   ^
    = note: an actor's header parameters are always passed by label: `spawn Member(name: "ada")`
  
  [1]

Imports come first, after the `module` header.

  $ cat > order.mori <<'EOF'
  > module Pricing
  > fn total() -> Int { 1 }
  > import std/json
  > module Again
  > EOF
  $ mori parse order.mori > /dev/null
  error[E0038]: imports come before items and statements
   --> order.mori:3:1
    |
  3 | import std/json
    | ^^^^^^^^^^^^^^^
  
  error[E0038]: the `module` header must come first
   --> order.mori:4:1
    |
  4 | module Again
    | ^^^^^^^^^^^^
  
  [1]

A missing name is an error. A function that ends its line without a body parses, since
the standard library declares built-ins that way (D0057); `mori check` rejects one
anywhere else.

  $ cat > missing.mori <<'EOF'
  > fn (x: Int) -> Int { x }
  > fn later() -> Int
  > type = | A
  > fn last() { 1 }
  > EOF
  $ mori parse missing.mori
  <error>
  (fn later (params) (-> Int))
  <error>
  (fn last (params) (body 1))
  error[E0017]: expected a function name, found `(`
   --> missing.mori:1:4
    |
  1 | fn (x: Int) -> Int { x }
    |    ^
  
  error[E0017]: expected a type name, found `=`
   --> missing.mori:3:6
    |
  3 | type = | A
    |      ^
  
  [1]

The standard library declares built-ins without bodies (D0057): a type with no `=`, a
function with no body and a constant with a type and no value. Each ends its line.

  $ cat > builtins.mori <<'EOF'
  > pub type List[T]
  > pub fn List.length(self) -> Int
  > pub fn print(_ text: String)
  > pub const stdin: Stdio
  > EOF
  $ mori parse builtins.mori
  (type pub List (type-params T) built-in)
  (fn pub List.length (params self) (-> Int))
  (fn pub print (params (_ text String)))
  (const pub stdin Stdio)

A constant may live in a type's namespace, as a function may (D0070).

  $ cat > owned.mori <<'EOF'
  > const Money.zero: Money = Money { cents: 0 }
  > pub const Int.max: Int
  > EOF
  $ mori parse owned.mori
  (const Money.zero Money (record Money (cents 0)))
  (const pub Int.max Int)

What `pub fn` means in an actor is a handler.

  $ cat > handler.mori <<'MORI'
  > actor Counter {
  >   state n: Int = 0
  >   pub fn add(_ by: Int) { n = n + by }
  >   pub on total() -> Int { n }
  > }
  > MORI
  $ mori parse handler.mori
  (actor Counter
    (state n Int 0)
    (fn pub add (params (_ by Int)) (body (= n (+ n by))))
    (on pub total (params) (-> Int) (body n)))
  error[E0035]: `pub` does not apply here
   --> handler.mori:3:3
    |
  3 |   pub fn add(_ by: Int) { n = n + by }
    |   ^^^
    = note: `pub` marks items, and methods in an `extend` block
    = note: other code sends an actor messages, which its `on` handlers take; its `fn`s are its own
    = help: make it a handler, `on`
  
  error[E0035]: `pub` does not apply here
   --> handler.mori:4:3
    |
  4 |   pub on total() -> Int { n }
    |   ^^^
    = note: `pub` marks items, and methods in an `extend` block
    = help: remove `pub`
  
  [1]

A label may be a keyword that elsewhere starts a statement. In a list of one item per line it
starts its line, and so does the `var` of `var self`.

  $ cat > labels.mori <<'MORI'
  > type Loan = | Lent(
  >   return: Int,
  >   for: Int,
  > )
  > fn wait(
  >   for time: Int,
  >   return value: Int,
  > ) -> Int {
  >   wait(
  >     time,
  >     return: 2,
  >   )
  > }
  > fn List.fill(
  >   var self,
  >   type kind: Int,
  > ) {}
  > extern "C" {
  >   fn size(
  >     var w: CInt,
  >     var _ h: CInt,
  >     var for d: CInt,
  >   )
  > }
  > MORI
  $ mori parse labels.mori
  (type Loan (variants (Lent (return: Int) (for: Int))))
  (fn wait (params (for time Int) (return value Int)) (-> Int) (body (call wait time (return: 2))))
  (fn List.fill (params (var self) (type kind Int)) (body))
  (extern "C" (fn size (params (var w CInt) (var _ h CInt) (var for d CInt))))
