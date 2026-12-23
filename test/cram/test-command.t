`mori test` runs a file's doc examples and tests in file order (D0039, D0040), one line
each, and ends with a count. A `forall` runs 100 cases from a seed taken from the test's
name, so every run draws the same ones.

  $ cat > maths.mori <<'MORI'
  > module Maths
  > 
  > /// Doubles a number.
  > ///
  > /// > double(4)
  > /// 8
  > pub fn double(_ n: Int) -> Int {
  >   n * 2
  > }
  > 
  > test "double is addition" {
  >   forall n: Int, m in [1, 2, 3] {
  >     assert double(n) == n + n
  >     assert double(m) > 0
  >   }
  > }
  > 
  > test "double of zero" {
  >   assert double(0) == 0
  > }
  > MORI
  $ mori test maths.mori
  example at line 5 ... ok
  test "double is addition" ... ok (100 cases)
  test "double of zero" ... ok
  3 passed, 0 failed

An unchanged file still reads the current environment at compile time and
again in the test body. Each invocation must run both.

  $ cat > live.mori <<'MORI'
  > import std/script.{env, print}
  > comptime fn greeting() -> String { env.vars.get("GREETING") ?? "none" }
  > test "live inputs" {
  >   print("#{greeting()} #{env.vars.get("GREETING") ?? "none"}")
  > }
  > MORI
  $ GREETING=hello mori test live.mori
  hello hello
  test "live inputs" ... ok
  1 passed, 0 failed
  $ GREETING=again mori test live.mori
  again again
  test "live inputs" ... ok
  1 passed, 0 failed

A same-size edit to a transitive import changes the result. The failure
still points to the assertion in the unchanged test file. Each following
file gets a fresh program, even if the same path is given twice.

  $ printf 'module Factor\npub fn value() -> Int { 2 }\n' > factor.mori
  $ cat > scale.mori <<'MORI'
  > module Scale
  > import factor
  > pub fn scale(_ n: Int) -> Int { n * factor.value() }
  > MORI
  $ cat > size.mori <<'MORI'
  > import scale.{scale}
  > test "doubles" {
  >   assert scale(3) == 6
  > }
  > MORI
  $ mori test size.mori
  test "doubles" ... ok
  1 passed, 0 failed
  $ printf 'module Factor\npub fn value() -> Int { 3 }\n' > factor.mori
  $ GREETING=next mori test size.mori live.mori live.mori
  test "doubles" ... FAILED
    assertion failed: scale(3) == 6
    left:  9
    right: 6
    at size.mori:3:10
  0 passed, 1 failed
  next next
  test "live inputs" ... ok
  1 passed, 0 failed
  next next
  test "live inputs" ... ok
  1 passed, 0 failed
  [1]

The preloaded and source versions of the prelude must produce the same
candidate order and fix when two protocol methods have different labels.
Checking a second file in the same command uses fresh source ids.

  $ cat > labels.mori <<'MORI'
  > protocol Left { fn pick(self, left x: Int) -> Int }
  > protocol Right { fn pick(self, right x: Int) -> Int }
  > fn choose[T: Left + Right](_ v: T) -> Int { v.pick(wrong: 1) }
  > MORI
  $ mori test labels.mori 2> test.err
  [1]
  $ mori check maths.mori labels.mori 2> check.err
  [1]
  $ diff check.err test.err
  $ grep 'the candidates' test.err
    = note: the candidates are `pick(left:)`, `pick(right:)`

A failing comparison shows both sides. A failing `forall` is shrunk to a smallest case
that still fails, which the report names with the seed. A doc example says what it
expected.

  $ cat > broken.mori <<'MORI'
  > module Broken
  > 
  > /// The last element.
  > ///
  > /// > last_of([1, 2, 3])
  > /// Some(3)
  > pub fn last_of(_ xs: List[Int]) -> Int? {
  >   xs.get(0)
  > }
  > 
  > test "sorted stays sorted" {
  >   forall xs: List[Int] {
  >     assert xs.reversed() == xs
  >   }
  > }
  > 
  > test "crashes" {
  >   let xs = [1]
  >   assert xs[3] == 1
  > }
  > MORI
  $ mori test broken.mori
  example at line 5 ... FAILED
    > last_of([1, 2, 3])
    expected: Some(3)
    found:    Some(1)
    at broken.mori:5:7
  test "sorted stays sorted" ... FAILED
    assertion failed: xs.reversed() == xs
    left:  [1, 0]
    right: [0, 1]
    with xs = [0, 1] (seed 00411e15cafd951b, case 13)
    at broken.mori:13:12 in a forall
    at broken.mori:12:3
  test "crashes" ... FAILED
    index 3 is out of bounds for a list of length 1
    at broken.mori:19:10
  0 passed, 3 failed
  [1]

`mori run` skips tests, and a failed assertion outside one crashes the program.

  $ cat > script.mori <<'MORI'
  > test "never run" {
  >   assert false
  > }
  > let total = 2 + 2
  > assert total == 5
  > MORI
  $ mori run script.mori
  crash: assertion failed: total == 5
    left:  4
    right: 5
    at script.mori:5:8
  [101]

`forall` draws only from types it has generators for (E0093).

  $ cat > points.mori <<'MORI'
  > type Point = { x: Int, y: Int }
  > test "points" {
  >   forall p: Point {
  >     assert p.x == p.x
  >   }
  > }
  > MORI
  $ mori test points.mori
  error[E0093]: `forall` cannot draw values of `Point`
   --> points.mori:3:13
    |
  3 |   forall p: Point {
    |             ^^^^^ no generator for this type
    = note: `forall` draws `Int`, `Float`, `String` and `Bool`, and lists, options and tuples of them (D0039)
    = note: to test other values, draw from a list of them: `x in [a, b, c]`
  
  [1]

A doc example is parsed and checked where it is written, so its errors point into the
doc comment.

  $ cat > typo.mori <<'MORI'
  > module Typo
  > 
  > /// > half(4
  > /// 2
  > pub fn half(_ n: Int) -> Int {
  >   n / 2
  > }
  > MORI
  $ mori test typo.mori
  error[E0018]: this `(` is never closed
   --> typo.mori:3:11
    |
  3 | /// > half(4
    |           ^
    |             - expected `)` here
    = help: insert `)`
  
  [1]
  $ cat > mistyped.mori <<'MORI'
  > module Mistyped
  > 
  > /// > half("four")
  > /// 2
  > pub fn half(_ n: Int) -> Int {
  >   n / 2
  > }
  > MORI
  $ mori test mistyped.mori
  error[E0057]: expected `Int`, found `String`
   --> mistyped.mori:3:12
    |
  3 | /// > half("four")
    |            ^^^^^^ expected `Int`
  
  [1]
