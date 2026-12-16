A `match` covers every value (design: Data). The error names the values no arm matches,
and its fix adds an arm for each, holding a `todo`.

  $ cat > shapes.mori <<'MORI'
  > type Shape =
  >   | Circle(Float)
  >   | Rect(Float, Float)
  >   | Dot
  > fn area(s: Shape) -> Float {
  >   match s {
  >     Circle(r) -> r * r
  >     Rect(w, h) -> w * h
  >   }
  > }
  > fn both(a: Bool, b: Bool) -> Int {
  >   match (a, b) {
  >     (true, true) -> 1
  >     (false, _) -> 0
  >   }
  > }
  > MORI
  $ mori check shapes.mori
  error[E0073]: `match` does not cover `Dot`
   --> shapes.mori:6:9
    |
  6 |   match s {
    |         ^ not every value has an arm
    = note: `match` has an arm for every value (design: Data); `todo` marks one still to write
    = help: add an arm for each
  
  error[E0073]: `match` does not cover `(true, false)`
    --> shapes.mori:12:9
     |
  12 |   match (a, b) {
     |         ^^^^^^ not every value has an arm
     = note: `match` has an arm for every value (design: Data); `todo` marks one still to write
     = help: add an arm for each
  
  [1]

An arm that earlier arms cover never matches, and a catch-all over this package's own
variant type would hide a new variant (D0019). Both are warnings.

  $ cat > arms.mori <<'MORI'
  > type Token = | Plus | Minus | Star
  > fn sign(n: Int) -> String {
  >   match n {
  >     0 -> "zero"
  >     x -> "some"
  >     1 -> "one"
  >   }
  > }
  > fn describe(t: Token) -> String {
  >   match t {
  >     Plus -> "plus"
  >     _ -> "other"
  >   }
  > }
  > MORI
  $ mori check arms.mori
  warning[W0002]: this arm never matches
   --> arms.mori:6:5
    |
  6 |     1 -> "one"
    |     ^ the arms before it match every value it does
    = help: remove the arm
  
  warning[W0003]: a catch-all arm over `Token` would hide a new variant
    --> arms.mori:12:5
     |
  12 |     _ -> "other"
     |     ^ this covers `Minus` and `Star`
     = note: when `Token` gains a variant, a `match` that names each one stops compiling until it handles the new one; a catch-all takes it silently (D0019)
     = help: write an arm for each
  

`let`, `var`, `for` and block parameters bind patterns that cannot fail (D0016).

  $ cat > binds.mori <<'MORI'
  > type Money = | Money(Int)
  > fn first(xs: List[Int?], price: Money, o: Int?) -> Int {
  >   let Money(amount) = price
  >   let Some(n) = o
  >   for Some(x) in xs {}
  >   n
  > }
  > MORI
  $ mori check binds.mori
  error[E0074]: `let` needs a pattern that cannot fail
   --> binds.mori:4:7
    |
  4 |   let Some(n) = o
    |       ^^^^^^^ this does not match `None`
    = note: `let`, `var`, `for` and block parameters bind names, tuples and the one constructor of a type; a pattern that can fail belongs in `match`, `if let` or `let ... else` (D0016)
    = help: write `let ... else`
  
  error[E0074]: `for` needs a pattern that cannot fail
   --> binds.mori:5:7
    |
  5 |   for Some(x) in xs {}
    |       ^^^^^^^ this does not match `None`
    = note: `let`, `var`, `for` and block parameters bind names, tuples and the one constructor of a type; a pattern that can fail belongs in `match`, `if let` or `let ... else` (D0016)
  
  [1]

A written `Regex` or `Match` does not track its captures, but that is no error, so a
`match` over a value that holds one is still checked for coverage.

  $ cat > written.mori <<'MORI'
  > fn describe(strict: Bool) -> String {
  >   let r: Regex = /a+/
  >   match (r, strict) {
  >     (_, true) -> "strict"
  >   }
  > }
  > MORI
  $ mori check written.mori
  error[E0073]: `match` does not cover `(_, false)`
   --> written.mori:3:9
    |
  3 |   match (r, strict) {
    |         ^^^^^^^^^^^ not every value has an arm
    = note: `match` has an arm for every value (design: Data); `todo` marks one still to write
    = help: add an arm for each
  
  [1]
