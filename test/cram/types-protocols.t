A protocol need, such as `Show` for interpolation (D0017) or `Eq` for `==` (D0045), is
met by an impl, a derive, or a built-in type's protocols (D0064). A type without it is an
error, with a fix that derives it.

  $ cat > needs.mori <<'MORI'
  > type Point = { x: Int, y: Int }
  > fn describe(p: Point) -> String { "at #{p}" }
  > fn same(a: Point, b: Point) -> Bool { a == b }
  > fn dedup[T: Eq](xs: List[T]) -> List[T] { xs }
  > fn unbounded[T](a: T, b: T) -> Bool { a == b }
  > let points = dedup([Point { x: 1, y: 2 }])
  > fn unused() -> Bool {
  >   let eq = { a, b -> a == b }
  >   true
  > }
  > MORI
  $ mori check needs.mori
  error[E0075]: `Point` does not implement `Show`
   --> needs.mori:2:41
    |
  2 | fn describe(p: Point) -> String { "at #{p}" }
    |                                         ^ `#{...}` shows its value with `Show` (D0017)
    = help: derive `Show`
  
  error[E0075]: `Point` does not implement `Eq`
   --> needs.mori:3:41
    |
  3 | fn same(a: Point, b: Point) -> Bool { a == b }
    |                                         ^^ `==` compares with `Eq` (D0045)
    = help: derive `Eq`
  
  error[E0075]: `T` does not implement `Eq`
   --> needs.mori:5:41
    |
  5 | fn unbounded[T](a: T, b: T) -> Bool { a == b }
    |                                         ^^ `==` compares with `Eq` (D0045)
    = note: a type parameter has only the protocols its bounds name: `[T: Eq]`
  
  error[E0075]: `Point` does not implement `Eq`
   --> needs.mori:6:14
    |
  6 | let points = dedup([Point { x: 1, y: 2 }])
    |              ^^^^^ `dedup` needs `T: Eq`
    = help: derive `Eq`
  
  error[E0076]: cannot tell which type's `Eq` to use here
   --> needs.mori:8:24
    |
  8 |   let eq = { a, b -> a == b }
    |                        ^^ `==` compares with `Eq` (D0045)
    = note: nothing here fixes the type; give a binding or a parameter its type
  
  [1]

An `impl` writes each method its protocol declares without a body, as declared, and
nothing else. It belongs to the package of its protocol or type, and a type implements
a protocol once.

  $ cat > impls.mori <<'MORI'
  > protocol Measured {
  >   fn area(self) -> Float
  >   fn label(self) -> String { "shape" }
  >   fn scaled(self, by factor: Float) -> Self
  > }
  > type Square = | Square(Float)
  > impl Measured for Square {
  >   fn area(self) -> Int { 1 }
  >   fn aera(self) -> Float { 1.0 }
  > }
  > type Circle = | Circle(Float) derive(Show)
  > impl Measured for Circle {
  >   fn area(self) -> Float { 1.0 }
  >   fn scaled(self, factor: Float) -> Circle { self }
  > }
  > impl Show for Circle {
  >   fn show(self) -> String { "circle" }
  > }
  > impl Show for Int {
  >   fn show(self) -> String { "int" }
  > }
  > impl Square for Circle {}
  > fn largest[T: Square](t: T) -> T { t }
  > MORI
  $ mori check impls.mori
  error[E0077]: this `impl` of `Measured` is missing `scaled`
   --> impls.mori:7:6
    |
  7 | impl Measured for Square {
    |      ^^^^^^^^
    = note: an `impl` writes each method its protocol declares without a body
    = help: add the missing methods
  
  error[E0079]: `area` does not match its declaration in `Measured`
   --> impls.mori:8:6
    |
  8 |   fn area(self) -> Int { 1 }
    |      ^^^^
    = note: `Measured` declares `fn area(self) -> Float`
  
  error[E0078]: `aera` is not a method of `Measured`
   --> impls.mori:9:6
    |
  9 |   fn aera(self) -> Float { 1.0 }
    |      ^^^^ did you mean `area`?
    = note: an `impl` holds its protocol's methods; put other methods in an `extend` block (D0038)
    = help: use `area`
  
  error[E0079]: `scaled` does not match its declaration in `Measured`
    --> impls.mori:14:6
     |
  14 |   fn scaled(self, factor: Float) -> Circle { self }
     |      ^^^^^^
     = note: `Measured` declares `fn scaled(self, by factor: Float) -> Circle`
  
  error[E0081]: `Circle` already implements `Show`
    --> impls.mori:16:15
     |
  11 | type Circle = | Circle(Float) derive(Show)
     |                                      ---- first implemented here
  16 | impl Show for Circle {
     |               ^^^^^^
     = note: a type implements a protocol once for each argument (D0044)
  
  error[E0080]: this package owns neither `Show` nor `Int`
    --> impls.mori:19:15
     |
  19 | impl Show for Int {
     |               ^^^
     = note: an `impl` belongs to the package that defines its protocol or its type, so two packages cannot both implement one protocol for one type
  
  error[E0082]: `Square` is a type, not a protocol
    --> impls.mori:22:6
     |
  22 | impl Square for Circle {}
     |      ^^^^^^
     = note: `impl P for T` implements a protocol `P`
  
  error[E0082]: `Square` is a type, not a protocol
    --> impls.mori:23:15
     |
  23 | fn largest[T: Square](t: T) -> T { t }
     |               ^^^^^^
     = note: a type parameter's bounds name protocols: `[T: Ord]`
  
  [1]

An `impl`'s method takes `var self` exactly when its protocol's does, since a call through
the protocol stores the changed receiver back only then (D0029). A missing method's stub
copies the declaration, `var self` included.

  $ cat > receivers.mori <<'MORI'
  > protocol Counter {
  >   fn value(self) -> Int
  >   fn bump(var self, by step: Int)
  > }
  > type Tally = { n: Int }
  > impl Counter for Tally {
  >   fn value(var self) -> Int {
  >     self.n
  >   }
  >   fn bump(self, by step: Int) {}
  > }
  > type Empty = { n: Int }
  > impl Counter for Empty {}
  > MORI
  $ mori check receivers.mori
  error[E0079]: `value` does not match its declaration in `Counter`
   --> receivers.mori:7:12
    |
  7 |   fn value(var self) -> Int {
    |            ^^^^^^^^ `var self` changes the receiver
    = note: `Counter` declares `fn value(self) -> Int`
    = note: a call through `Counter` does not store a changed receiver back (D0029), so `value` cannot change it
    = help: take `self`
  
  error[E0079]: `bump` does not match its declaration in `Counter`
    --> receivers.mori:10:11
     |
  10 |   fn bump(self, by step: Int) {}
     |           ^^^^ `self` cannot change the receiver
     = note: `Counter` declares `fn bump(var self, by step: Int)`
     = note: a call through `Counter` stores the receiver `bump` gives back (D0029), so it takes `var self` even if it leaves the receiver unchanged
     = help: take `var self`
  
  error[E0077]: this `impl` of `Counter` is missing `value`, `bump`
    --> receivers.mori:13:6
     |
  13 | impl Counter for Empty {}
     |      ^^^^^^^
     = note: an `impl` writes each method its protocol declares without a body
     = help: add the missing methods
  
  [1]
  $ mori check --json receivers.mori | grep -o '"replacement": "[^"]*"'
  "replacement": ""
  "replacement": "var "
  "replacement": "  fn value(self) -> Int {\n    todo\n  }\n\n  fn bump(var self, by step: Int) {\n    todo\n  }\n"

The compiler writes `Json`'s and `IntoResponse`'s methods for each type, so a type gets
them by `derive`; an `impl` of either is an error whose fix derives it instead. Uses of
the protocol then report nothing more.

  $ cat > hand.mori <<'MORI'
  > import std/json
  > 
  > type Point = { x: Int, y: Int } derive(Eq)
  > 
  > impl Json for Point {}
  > 
  > type Plain = { a: Int }
  > 
  > impl IntoResponse for Plain {}
  > 
  > print(json.encode(Point { x: 1, y: 2 }))
  > MORI
  $ mori check hand.mori
  error[E0100]: `Json` is not implemented by hand
   --> hand.mori:5:6
    |
  5 | impl Json for Point {}
    |      ^^^^ a name for `ToJson` and `FromJson`
    = note: write an `impl` of each: `to_json` in `ToJson`'s and `from_json` in `FromJson`'s (D0153)
    = help: derive `Json` instead
  
  error[E0100]: `IntoResponse` is not implemented by hand
   --> hand.mori:9:6
    |
  9 | impl IntoResponse for Plain {}
    |      ^^^^^^^^^^^^ the compiler writes `IntoResponse`'s methods
    = note: `derive(IntoResponse)` on a type's declaration writes them from its fields or cases (D0057)
    = help: derive `IntoResponse` instead
  
  [1]
  $ mori check --json hand.mori | grep -o '"replacement": "[^"]*"'
  "replacement": ", Json"
  "replacement": ""
  "replacement": " derive(IntoResponse)"
  "replacement": ""

A map is `Json` only when its keys are `JsonKey`, which `String` and the integer types are
(D0076). Nothing else implements it, by `impl` or by `derive`.

  $ cat > keys.mori <<'MORI'
  > import std/json
  > 
  > type Spot = { x: Int } derive(Json)
  > 
  > impl JsonKey for Spot {}
  > 
  > type Other = { y: Int } derive(JsonKey)
  > 
  > fn save[K: Json, V: Json](_ m: Map[K, V]) -> String {
  >   json.encode(m)
  > }
  > 
  > let weights: Map[Float, Int] = %{ 1.5 => 2 }
  > print(json.encode(weights))
  > MORI
  $ mori check keys.mori
  error[E0100]: `JsonKey` is not implemented by hand
   --> keys.mori:5:6
    |
  5 | impl JsonKey for Spot {}
    |      ^^^^^^^ the compiler writes `JsonKey`'s methods
    = note: only `String` and the integer types implement `JsonKey` (D0076)
  
  error[E0097]: nothing derives `JsonKey`
   --> keys.mori:7:32
    |
  7 | type Other = { y: Int } derive(JsonKey)
    |                                ^^^^^^^ asks for a derive that does not exist
    = note: only `String` and the integer types implement `JsonKey` (D0076)
  
  error[E0075]: `K` does not implement `JsonKey`
    --> keys.mori:10:8
     |
  10 |   json.encode(m)
     |        ^^^^^^ `encode` needs `T: ToJson`
     = note: `Map[K, V]` implements `ToJson` only when `K` implements `JsonKey`
     = note: a JSON object's members are named by strings, so a map's keys must be `String` or an integer type (D0076)
     = note: a type parameter has only the protocols its bounds name: `[K: JsonKey]`
  
  error[E0075]: `Float` does not implement `JsonKey`
    --> keys.mori:14:12
     |
  14 | print(json.encode(weights))
     |            ^^^^^^ `encode` needs `T: ToJson`
     = note: `Map[Float, Int]` implements `ToJson` only when `Float` implements `JsonKey`
     = note: a JSON object's members are named by strings, so a map's keys must be `String` or an integer type (D0076)
  
  [1]
