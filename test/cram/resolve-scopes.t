A nested block may reuse a name, which shadows it to the end of that block, but one scope
binds a name once (D0061).

  $ cat > shadow.mori <<'MORI'
  > fn clean(line: String) -> String {
  >   let line = line.trim()
  >   for part in line.split(",") {
  >     let line = part
  >   }
  >   line
  > }
  > MORI
  $ mori check shadow.mori

  $ cat > twice.mori <<'MORI'
  > fn total(items: List[Int], items: Int) -> Int {
  >   let sum = 0
  >   let sum = 1
  >   match (sum, sum) {
  >     (x, x) -> x
  >   }
  > }
  > fn parse(_ text: String) -> Int { 0 }
  > fn parse(_ text: String) -> Int { 1 }
  > fn parse(_ text: String, base: Int) -> Int { 2 }
  > type Shape = | Circle(Float)
  > type Shape = | Square(Float)
  > type Round = | Circle(Float)
  > MORI
  $ mori check twice.mori
  error[E0047]: `items` is already bound in this scope
   --> twice.mori:1:28
    |
  1 | fn total(items: List[Int], items: Int) -> Int {
    |                            ^^^^^
    |          ----- first bound here
    = note: a nested block may reuse a name, but one scope binds it once (D0061)
  
  error[E0047]: `sum` is already bound in this scope
   --> twice.mori:3:7
    |
  2 |   let sum = 0
    |       --- first bound here
  3 |   let sum = 1
    |       ^^^
    = note: a nested block may reuse a name, but one scope binds it once (D0061)
  
  error[E0047]: `x` is already bound in this scope
   --> twice.mori:5:9
    |
  5 |     (x, x) -> x
    |         ^
    |      - first bound here
    = note: a nested block may reuse a name, but one scope binds it once (D0061)
  
  error[E0047]: `parse(_:)` is defined twice
   --> twice.mori:9:4
    |
  8 | fn parse(_ text: String) -> Int { 0 }
    |    ----- first defined here
  9 | fn parse(_ text: String) -> Int { 1 }
    |    ^^^^^
    = note: give one of them another name
  
  error[E0047]: `Shape` is defined twice
    --> twice.mori:12:6
     |
  11 | type Shape = | Circle(Float)
     |      ----- first defined here
  12 | type Shape = | Square(Float)
     |      ^^^^^
     = note: give one of them another name
  
  error[E0047]: `Circle(_:)` is defined twice
    --> twice.mori:13:16
     |
  11 | type Shape = | Circle(Float)
     |                ------ first defined here
  13 | type Round = | Circle(Float)
     |                ^^^^^^
     = note: two types in one module cannot share a constructor name (D0014); give one of them another name
  
  [1]

Only the standard library declares built-ins without bodies (D0057). The fix fills a
function, handler or constant with a hole.

  $ cat > builtins.mori <<'MORI'
  > fn area(radius: Float) -> Float
  > const limit: Int
  > type Handle
  > actor Clock {
  >   on now() -> Int
  > }
  > MORI
  $ mori check builtins.mori
  error[E0052]: function `area` has no body
   --> builtins.mori:1:4
    |
  1 | fn area(radius: Float) -> Float
    |    ^^^^
    = note: only the standard library declares built-ins, which the runtime provides (D0057)
    = help: fill it in with a hole
  
  error[E0052]: constant `limit` has no value
   --> builtins.mori:2:7
    |
  2 | const limit: Int
    |       ^^^^^
    = note: only the standard library declares built-ins, which the runtime provides (D0057)
    = help: fill it in with a hole
  
  error[E0052]: type `Handle` has no definition
   --> builtins.mori:3:6
    |
  3 | type Handle
    |      ^^^^^^
    = note: only the standard library declares built-ins, which the runtime provides (D0057)
  
  error[E0052]: handler `now` has no body
   --> builtins.mori:5:6
    |
  5 |   on now() -> Int
    |      ^^^
    = note: only the standard library declares built-ins, which the runtime provides (D0057)
    = help: fill it in with a hole
  
  [1]
