Type checking (M6) runs after names resolve. Each value has one type, and Mori has no
implicit conversions; an integer literal takes the integer type its place asks for, but
never becomes a Float or a Decimal (D0031).

  $ cat > mismatch.mori <<'MORI'
  > fn area(w: Float, h: Float) -> Float { w * h }
  > let a = area(2, h: 3.5)
  > let b: Int = "ten"
  > let c: UInt8 = 300
  > MORI
  $ mori check mismatch.mori
  error[E0057]: expected `Float`, found an integer
   --> mismatch.mori:2:14
    |
  2 | let a = area(2, h: 3.5)
    |              ^ an integer literal
    = note: an integer literal has an integer type; a Float is written `2.0` and a Decimal `2d`
    = help: write `2.0`
  
  error[E0057]: expected `Int`, found `String`
   --> mismatch.mori:3:14
    |
  3 | let b: Int = "ten"
    |              ^^^^^ expected `Int`
  
  error[E0060]: `300` does not fit in `UInt8`
   --> mismatch.mori:4:16
    |
  4 | let c: UInt8 = 300
    |                ^^^ `UInt8` holds 0 to 255
  
  [1]

So is a duration past what 64 bits of nanoseconds hold (D0179).

  $ cat > long.mori <<'MORI'
  > let longest = 9223372036854775807ns
  > let hours = 2562047h
  > let past = 9223372036854775808ns
  > let forever = 99999999999h
  > comptime fn limit() -> Duration { 2562048h }
  > MORI
  $ mori check long.mori
  error[E0060]: `9223372036854775808ns` does not fit in `Duration`
   --> long.mori:3:12
    |
  3 | let past = 9223372036854775808ns
    |            ^^^^^^^^^^^^^^^^^^^^^ `Duration` holds up to 9223372036854775807ns, about 292 years
  
  error[E0060]: `99999999999h` does not fit in `Duration`
   --> long.mori:4:15
    |
  4 | let forever = 99999999999h
    |               ^^^^^^^^^^^^ `Duration` holds up to 9223372036854775807ns, about 292 years
  
  error[E0060]: `2562048h` does not fit in `Duration`
   --> long.mori:5:35
    |
  5 | comptime fn limit() -> Duration { 2562048h }
    |                                   ^^^^^^^^ `Duration` holds up to 9223372036854775807ns, about 292 years
  
  [1]

`**` takes a number and an `Int` (D0045). Either the context or a later use can give a
base its type. Time arithmetic only admits the operations in D0042.

  $ cat > powers.mori <<'MORI'
  > let small: UInt8 = 2 ** 3
  > let large: BigInt = 2 ** 100
  > let square = { x -> x ** 2 }
  > let area: Decimal = square(1.50d)
  > let now = env.clock.now()
  > let elapsed: Duration = (now + 1s) - now
  > let count: Int = elapsed * 3 / 1s
  > MORI
  $ mori check powers.mori
  $ cat > operators.mori <<'MORI'
  > fn square[T](x: T) -> T { x ** 2 }
  > let text = "forest" ** 2
  > let power = 2d ** 0.5
  > let later = { x -> x ** 2 }
  > let flag = later(true)
  > let now = env.clock.now()
  > let scaled = now * 3
  > let rest = 5s % 2s
  > MORI
  $ mori check operators.mori > report 2>&1
  [1]
  $ grep -E '^error|-->' report
  error[E0057]: expected a number, found `T`
   --> operators.mori:1:27
  error[E0057]: expected a number, found `String`
   --> operators.mori:2:12
  error[E0057]: expected `Int`, found `Float`
   --> operators.mori:3:19
  error[E0057]: expected a number, found `Bool`
   --> operators.mori:4:20
  error[E0057]: `Instant` does not support `*`
   --> operators.mori:7:18
  error[E0057]: `Duration` does not support `%`
   --> operators.mori:8:15

A generic type takes as many type arguments as it declares (D0005), and only a function,
constructor or block can be called.

  $ cat > calls.mori <<'MORI'
  > let counts: Map[String] = %{}
  > let limit = 10
  > let a = limit(3)
  > let add = { x, y -> x + y }
  > let b = add(1)
  > MORI
  $ mori check calls.mori
  error[E0058]: `Map` takes 2 type arguments, but 1 is given
   --> calls.mori:1:13
    |
  1 | let counts: Map[String] = %{}
    |             ^^^^^^^^^^^
    = note: write `Map[_, _]`
  
  error[E0059]: an integer is not a function
   --> calls.mori:3:9
    |
  3 | let a = limit(3)
    |         ^^^^^ called here
  
  error[E0059]: this function takes 2 arguments, but 1 is given
   --> calls.mori:5:9
    |
  5 | let b = add(1)
    |         ^^^ its type is `(_, _) -> _`
  
  [1]

Only a `var` can be assigned, and a block cannot assign what it captured (D0043). The
fixes bind with `var`, or take `var self` (D0029).

  $ cat > assign.mori <<'MORI'
  > type Point = { x: Int }
  > fn Point.reset(self) {
  >   self = Point { x: 0 }
  > }
  > fn count(words: List[String]) -> Int {
  >   let total = 0
  >   for w in words {
  >     total += 1
  >   }
  >   var seen = 0
  >   let bump = { seen = seen + 1 }
  >   total
  > }
  > MORI
  $ mori check assign.mori
  error[E0061]: `self` is not a `var`, so it cannot be assigned
   --> assign.mori:3:3
    |
  2 | fn Point.reset(self) {
    |                ---- bound here
  3 |   self = Point { x: 0 }
    |   ^^^^ assigned here
    = note: a method that changes its receiver takes `var self`
    = help: take `var self`
  
  error[E0061]: `total` is not a `var`, so it cannot be assigned
   --> assign.mori:8:5
    |
  6 |   let total = 0
    |       ----- bound here
  8 |     total += 1
    |     ^^^^^ assigned here
    = help: bind it with `var`
  
  error[E0062]: a block cannot assign `seen`, which it captured
    --> assign.mori:11:16
     |
  10 |   var seen = 0
     |       ---- bound outside it
  11 |   let bump = { seen = seen + 1 }
     |                ^^^^ assigned inside a block
     = note: a block captures the values of the bindings it uses; use a `for` loop, or return the new value from the block
  
  [1]

`break` and `continue` belong to a `for` in the same body (D0036), and the `else` of
`let ... else` must leave.

  $ cat > jumps.mori <<'MORI'
  > fn first(rows: List[Int?]) -> Int {
  >   for row in rows {
  >     let skip = { continue }
  >   }
  >   break
  >   let Some(n) = rows[0] else {
  >     let missing = true
  >   }
  >   n
  > }
  > MORI
  $ mori check jumps.mori
  error[E0063]: `continue` is not inside a `for`
   --> jumps.mori:3:18
    |
  3 |     let skip = { continue }
    |                  ^^^^^^^^
    = note: `break` and `continue` belong to the nearest `for` in the same function or block, and cannot leave a block
  
  error[E0063]: `break` is not inside a `for`
   --> jumps.mori:5:3
    |
  5 |   break
    |   ^^^^^
    = note: `break` and `continue` belong to the nearest `for` in the same function or block, and cannot leave a block
  
  error[E0066]: the `else` of `let ... else` must leave the block
   --> jumps.mori:8:3
    |
  8 |   }
    |   ^ the `else` can reach its end here
    = note: end it with `return`, `finish`, `break`, `continue` or `panic`, since the pattern's names would be unbound after it
  
  [1]

A script's statements are not a function, so a `return` among them, however deeply nested,
has nothing to leave (D0088). One that ends the script can simply go.

  $ cat > early.mori <<'MORI'
  > let lines = stdin.lines().to_list()
  > if lines.is_empty() {
  >   return
  > }
  > for line in lines {
  >   return line.length() if line == "stop"
  > }
  > return lines.length()
  > MORI
  $ mori check early.mori
  error[E0106]: `return` is not inside a function or block
   --> early.mori:3:3
    |
  3 |   return
    |   ^^^^^^
    = note: `return` leaves the nearest function or block, and a script's statements and a test's are in neither
    = note: a script and a test each end after their last statement
  
  error[E0106]: `return` is not inside a function or block
   --> early.mori:6:3
    |
  6 |   return line.length() if line == "stop"
    |   ^^^^^^^^^^^^^^^^^^^^
    = note: `return` leaves the nearest function or block, and a script's statements and a test's are in neither
    = note: a script and a test each end after their last statement
  
  error[E0106]: `return` is not inside a function or block
   --> early.mori:8:1
    |
  8 | return lines.length()
    | ^^^^^^^^^^^^^^^^^^^^^
    = note: `return` leaves the nearest function or block, and a script's statements and a test's are in neither
    = note: a script and a test each end after their last statement
    = help: remove `return`, so the value ends the script
  
  [1]

A `pub const` writes its type, and constants cannot need each other's values (D0052).

  $ cat > consts.mori <<'MORI'
  > pub const limit = 100
  > const width = height * 2
  > const height = width / 2
  > MORI
  $ mori check consts.mori
  error[E0064]: public constant `limit` has no type
   --> consts.mori:1:11
    |
  1 | pub const limit = 100
    |           ^^^^^
    = note: a `pub const` gives its type, as a public function does
    = help: write its type, `Int`
  
  error[E0065]: `width` needs its own value to find its type
   --> consts.mori:3:16
    |
  3 | const height = width / 2
    |                ^^^^^
    = note: constants that refer to each other in a cycle have no value; give one of them a type, or break the cycle
  
  [1]

A constant in a type's namespace is read as `Money.zero` (D0070). It is for the module's
own types, and shares the namespace with the type's functions.

  $ cat > owned.mori <<'MORI'
  > type Money = { cents: Int }
  > const Money.zero: Money = Money { cents: 0 }
  > fn Money.zero() -> Money { Money.zero }
  > const Int.answer = 42
  > MORI
  $ mori check owned.mori
  error[E0047]: `zero` is defined twice
   --> owned.mori:3:10
    |
  2 | const Money.zero: Money = Money { cents: 0 }
    |             ---- first defined here
  3 | fn Money.zero() -> Money { Money.zero }
    |          ^^^^
    = note: give one of them another name
  
  error[E0055]: `Int` is defined in `std/prelude`, not this module
   --> owned.mori:4:7
    |
  4 | const Int.answer = 42
    |       ^^^
    = note: `const Int.name` is only for the module's own types; another module's constant goes in a plain `const`
  
  [1]
  $ cat > owned-types.mori <<'MORI'
  > type Money = { cents: Int }
  > const Money.zero: Money = Money { cents: 0 }
  > pub const Money.cent = Money { cents: 1 }
  > let total: Money = Money.zero
  > let count: Int = Money.zero
  > let called = Money.zero()
  > MORI
  $ mori check owned-types.mori
  error[E0064]: public constant `cent` has no type
   --> owned-types.mori:3:17
    |
  3 | pub const Money.cent = Money { cents: 1 }
    |                 ^^^^
    = note: a `pub const` gives its type, as a public function does
    = help: write its type, `Money`
  
  error[E0057]: expected `Int`, found `Money`
   --> owned-types.mori:5:18
    |
  5 | let count: Int = Money.zero
    |                  ^^^^^^^^^^ expected `Int`
  
  error[E0059]: `Money` is not a function
   --> owned-types.mori:6:14
    |
  6 | let called = Money.zero()
    |              ^^^^^^^^^^ called here
  
  [1]

`mori query type` prints the type of the expression at a position.

  $ cat > query.mori <<'MORI'
  > fn twice(_ f: (Int) -> Int, start: Int) -> Int { f(f(start)) }
  > let n = twice({ it * 2 }, start: 3)
  > let pairs = [(1, "one")]
  > MORI
  $ mori query type query.mori:2:5
  Int
  $ mori query type query.mori:2:17
  Int
  $ mori query type query.mori:3:14
  (Int, String)
  $ mori query type query.mori:1:51
  Int

A `Result` that nothing uses is a warning, since its `Err` would go unnoticed (D0078). The
fixes propagate the error with `?`, where the function returns the same kind of error, and
drop the value on purpose with `let _ =`, where it is a statement. The program still runs.

  $ cat > unused.mori <<'MORI'
  > fn save(_ n: Int) -> Result[(), String] {
  >   if n < 0 { Err("negative") } else { Ok(()) }
  > }
  > 
  > fn both() -> Result[Int, String] {
  >   save(1)
  >   save(2)?
  >   let _ = save(3)
  >   Ok(1)
  > }
  > 
  > fn each(_ ns: List[Int]) -> Int? {
  >   for n in ns {
  >     match n {
  >       0 -> save(n)
  >       _ -> ()
  >     }
  >   }
  >   ns.get(0)
  > }
  > 
  > save(-1)
  > each([0, 1])
  > print("saved")
  > MORI
  $ mori run unused.mori
  warning[W0004]: this `Result[(), String]` is never used, so an `Err` would go unnoticed
   --> unused.mori:6:3
    |
  6 |   save(1)
    |   ^^^^^^^ its value is dropped
    = note: handle it with `?`, `match` or `if let`, or drop it with `let _ = ...`
    = help: propagate the error with `?`
    = help: drop it on purpose
  
  warning[W0004]: this `Result[(), String]` is never used, so an `Err` would go unnoticed
    --> unused.mori:15:12
     |
  15 |       0 -> save(n)
     |            ^^^^^^^ its value is dropped
     = note: handle it with `?`, `match` or `if let`, or drop it with `let _ = ...`
  
  warning[W0004]: this `Result[(), String]` is never used, so an `Err` would go unnoticed
    --> unused.mori:22:1
     |
  22 | save(-1)
     | ^^^^^^^^ its value is dropped
     = note: handle it with `?`, `match` or `if let`, or drop it with `let _ = ...`
     = help: drop it on purpose
  
  saved
  $ mori check --json unused.mori | grep -o '"replacement": "[^"]*"'
  "replacement": "?"
  "replacement": "let _ = "
  "replacement": "let _ = "

A statement that only gives a value does nothing, and gets W0007 (D0165): at its top is an operator,
a literal, a name, a field, an index or a block. Each statement here but the last few is one.

  $ cat > idle.mori <<'MORI'
  > type Point = { x: Int }
  > let p = Point { x: 1 }
  > let xs = [3, 1, 2]
  > xs.length() == 3
  > (p.x + 1)
  > !xs.is_empty()
  > 4
  > "#{xs}"
  > (1, 2)
  > %{ "a" => 1 }
  > Point { x: 2 }
  > { it + 1 }
  > <<1>>
  > xs
  > None
  > p.x
  > xs[0]
  > xs.is_empty() || true
  > match p.x {
  >   1 -> "one"
  >   _ -> ()
  > }
  > // These may be made for their effect, or say that they do nothing.
  > fn ready() -> Bool { true }
  > fn count(_ xs: List[Int]) -> Int { xs.length() }
  > xs.length()
  > xs.is_empty() || ready()
  > (ready())
  > xs |> count
  > ()
  > let _ = xs[0]
  > MORI
  $ mori check idle.mori 2>&1 | grep -E '^ *[0-9]+ \||^error'
  4 | xs.length() == 3
  5 | (p.x + 1)
  6 | !xs.is_empty()
  7 | 4
  8 | "#{xs}"
  9 | (1, 2)
  10 | %{ "a" => 1 }
  11 | Point { x: 2 }
  12 | { it + 1 }
  13 | <<1>>
  14 | xs
  15 | None
  16 | p.x
  17 | xs[0]
  18 | xs.is_empty() || true
  20 |   1 -> "one"

A line that starts with `-` does not continue the one before it, so the fix moves the `-` up. One
that starts with `[` or `(` does not either.

  $ cat > minus.mori <<'MORI'
  > let total = 10 // trees
  >   - 4 * 2
  > var left = total
  > left = left
  >   - total
  >   - 1
  > let row = [5, 6]
  >   [1]
  > let same = total
  >   (left)
  > print("#{total} #{left} #{row} #{same}")
  > MORI
  $ mori run minus.mori
  warning[W0007]: this does nothing, since its value is never used
   --> minus.mori:2:3
    |
  2 |   - 4 * 2
    |   ^^^^^^^ only gives a value
    = note: a newline ends a statement, so `-` starts a new one here
    = help: continue the line before, with the `-` at its end
  
  warning[W0007]: this does nothing, since its value is never used
   --> minus.mori:5:3
    |
  5 |   - total
    |   ^^^^^^^ only gives a value
    = note: a newline ends a statement, so `-` starts a new one here
    = help: continue the line before, with the `-` at its end
  
  warning[W0007]: this does nothing, since its value is never used
   --> minus.mori:6:3
    |
  6 |   - 1
    |   ^^^ only gives a value
    = note: a newline ends a statement, so `-` starts a new one here
    = help: continue the line before, with the `-` at its end
  
  warning[W0007]: this does nothing, since its value is never used
   --> minus.mori:8:3
    |
  8 |   [1]
    |   ^^^ only gives a value
    = note: a newline ends a statement, so `[` starts a new one here
  
  warning[W0007]: this does nothing, since its value is never used
    --> minus.mori:10:3
     |
  10 |   (left)
     |   ^^^^^^ only gives a value
     = note: a newline ends a statement, so `(` starts a new one here
  
  10 10 [5, 6] 10
  $ mori check --json minus.mori > found.json
  $ python3 - <<'PY'
  > import json
  > text = open("minus.mori").read()
  > edits = [e for d in json.load(open("found.json")) for f in d["fixes"] for e in f["edits"]]
  > for e in sorted(edits, key=lambda e: -e["span"]["start"]["offset"]):
  >     text = text[:e["span"]["start"]["offset"]] + e["replacement"] + text[e["span"]["end"]["offset"]:]
  > open("moved.mori", "w").write(text)
  > PY
  $ head -6 moved.mori
  let total = 10 - // trees
    4 * 2
  var left = total
  left = left -
    total -
    1
  $ mori run moved.mori 2> /dev/null
  2 -1 [5, 6] 2

When the value above such a line is the one that goes unused, the warning is there, with the same fix
(D0171).

  $ cat > above.mori <<'MORI'
  > fn last(n: Int) -> Int {
  >   n
  >     - 1
  > }
  > fn pair(n: Int) -> List[Int] {
  >   n
  >   [1, n]
  > }
  > print("#{last(5)} #{pair(5)}")
  > MORI
  $ mori run above.mori
  warning[W0007]: this does nothing, since its value is never used
   --> above.mori:2:3
    |
  2 |   n
    |   ^ only gives a value
    = note: a newline ends a statement, so `-` starts a new one after this
    = help: continue this line, with the `-` at its end
  
  warning[W0007]: this does nothing, since its value is never used
   --> above.mori:6:3
    |
  6 |   n
    |   ^ only gives a value
    = note: a newline ends a statement, so `[` starts a new one after this
  
  -1 [1, 5]

A statement that comes after `return`, `finish`, `break`, `continue` or `panic` in the same block never
runs, and gets W0008 (D0171). Only the first is reported.

  $ cat > never.mori <<'MORI'
  > fn returned(n: Int) -> Int {
  >   return n
  >     - 1
  > }
  > fn first(xs: List[Int]) -> Int {
  >   for x in xs {
  >     if x > 1 {
  >       continue
  >       print_nothing(x)
  >     }
  >     break
  >     x
  >     let y = x
  >   }
  >   panic("none")
  >   0
  > }
  > actor Counter {
  >   on stop() -> Int {
  >     finish 3
  >     1
  >   }
  > }
  > let block = { n ->
  >   return n
  >   n + 1
  > }
  > print("#{returned(5)} #{block(1)}")
  > // Each statement here can be reached.
  > fn print_nothing(n: Int) {
  >   return if n > 3
  >   let Some(x) = [n].first() else { return }
  >   if x > 2 { return }
  >   let _ = x - 1
  > }
  > MORI
  $ mori run never.mori
  warning[W0008]: this never runs, since `return` comes before it
   --> never.mori:3:5
    |
  3 |     - 1
    |     ^^^ never reached
    = note: a newline ends a statement, so `-` starts a new one here
    = help: continue the line before, with the `-` at its end
  
  warning[W0008]: this never runs, since `continue` comes before it
   --> never.mori:9:7
    |
  9 |       print_nothing(x)
    |       ^^^^^^^^^^^^^^^^ never reached
  
  warning[W0008]: this never runs, since `break` comes before it
    --> never.mori:12:5
     |
  12 |     x
     |     ^ never reached
  
  warning[W0008]: this never runs, since `panic` comes before it
    --> never.mori:16:3
     |
  16 |   0
     |   ^ never reached
  
  warning[W0008]: this never runs, since `finish` comes before it
    --> never.mori:21:5
     |
  21 |     1
     |     ^ never reached
  
  warning[W0008]: this never runs, since `return` comes before it
    --> never.mori:26:3
     |
  26 |   n + 1
     |   ^^^^^ never reached
  
  5 1
