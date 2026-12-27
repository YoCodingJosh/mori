A method is found through its receiver's type: the type's own `fn T.name(self)`, an
extension, or a protocol's method (D0013, D0038, D0066). Labels pick among methods of one
name, and a `var self` method changes a place (D0029).

  $ cat > methods.mori <<'MORI'
  > type Stack = { items: List[Int] }
  > fn Stack.push(var self, _ n: Int) { self.items.append(n) }
  > fn Stack.top(self) -> Int? { self.items.last() }
  > fn rows() -> List[Int] { [] }
  > fn main_(s: Stack) -> Int {
  >   let t = s.tpo()
  >   let u = "a".replace("b", by: "c")
  >   s.push(1)
  >   rows().append(2)
  >   let size = { v -> v.length() }
  >   0
  > }
  > MORI
  $ mori check methods.mori
  error[E0083]: `Stack` has no method `tpo`
   --> methods.mori:6:13
    |
  6 |   let t = s.tpo()
    |             ^^^ did you mean `top`?
    = help: use `top`
  
  error[E0048]: no method `replace` of `String` takes the labels `(_:by:)`
   --> methods.mori:7:15
    |
  7 |   let u = "a".replace("b", by: "c")
    |               ^^^^^^^
    = note: the candidates are `replace(_:with:)`, `replace(matches:with:)`
    = help: call `replace(_:with:)`
  
  error[E0061]: `s` is not a `var`, so `push` cannot change it
   --> methods.mori:8:3
    |
  5 | fn main_(s: Stack) -> Int {
    |          - bound here
  8 |   s.push(1)
    |   ^ `push` takes `var self`
    = note: only `var` bindings and an actor's `state` fields can be assigned
  
  error[E0085]: `append` changes its receiver, but this value is not stored anywhere
   --> methods.mori:9:3
    |
  9 |   rows().append(2)
    |   ^^^^^^ a temporary value
    = note: a `var self` method changes a place: a `var` binding, an actor's `state` field or `self` in a `var self` method, then any fields and indexes (D0029); bind the value with `var` first
  
  error[E0084]: cannot tell the type of the value `.length()` is used on
    --> methods.mori:10:21
     |
  10 |   let size = { v -> v.length() }
     |                     ^ its type is not known yet here
     = note: methods, fields and indexes are found through the value's type, so that type must be known where they are used; give the binding that holds it a type, or pass a block where a function type is expected
  
  [1]

`?.` reaches a copy of the value inside an option, which is stored nowhere, so it cannot
call a `var self` method, and neither can a call on a value reached through `?.`.

  $ cat > optional.mori <<'MORI'
  > extend Option[Int] {
  >   fn clear(var self) {
  >     self = None
  >   }
  > }
  > type Draft = { lines: List[String]?, mark: Int? }
  > var lines: List[String]? = Some(["intro"])
  > lines?.append("body")
  > var draft: Draft? = None
  > let first = draft?.lines?.remove(at: 0)
  > draft?.mark.clear()
  > lines = lines?.appended("body")
  > MORI
  $ mori check optional.mori
  error[E0099]: `append` changes its receiver, so it cannot be called through `?.`
   --> optional.mori:8:6
    |
  8 | lines?.append("body")
    |      ^^ this reaches a copy of the value inside the option
    |        ------ `append` takes `var self`
    = note: a `var self` method changes a place (D0029), and the value inside an option is not stored in one, so the change would be lost
    = note: call a method that returns a changed copy and store the option back, as `xs = xs?.appended(x)` does for a list, or take the value out with `if let`, change it and store it back
  
  error[E0099]: `remove` changes its receiver, so it cannot be called through `?.`
    --> optional.mori:10:25
     |
  10 | let first = draft?.lines?.remove(at: 0)
     |                         ^^ this reaches a copy of the value inside the option
     |                           ------ `remove` takes `var self`
     = note: a `var self` method changes a place (D0029), and the value inside an option is not stored in one, so the change would be lost
     = note: call a method that returns a changed copy and store the option back, as `xs = xs?.appended(x)` does for a list, or take the value out with `if let`, change it and store it back
  
  error[E0099]: `clear` changes its receiver, so it cannot be called through `?.`
    --> optional.mori:11:6
     |
  11 | draft?.mark.clear()
     |      ^^ this reaches a copy of the value inside the option
     |             ----- `clear` takes `var self`
     = note: a `var self` method changes a place (D0029), and the value inside an option is not stored in one, so the change would be lost
     = note: call a method that returns a changed copy and store the option back, as `xs = xs?.appended(x)` does for a list, or take the value out with `if let`, change it and store it back
  
  [1]

A regex literal's named captures are its matches' fields (D0067), and a binary pattern's
segments name kinds from D0030.

  $ cat > bits.mori <<'MORI'
  > fn version(line: String) -> String? {
  >   let m = /^v(?<major>\d+)(?:\.(?<minor>\d+))?$/.find(line)?
  >   m.mjaor
  > }
  > fn length(packet: Bytes) -> Int {
  >   match packet {
  >     <<len: u16, _: bytes>> -> len.to_int()
  >     <<body: bytes, check: u8>> -> body.length()
  >     _ -> 0
  >   }
  > }
  > MORI
  $ mori check bits.mori
  error[E0050]: `Match` has no field `mjaor`
   --> bits.mori:3:5
    |
  3 |   m.mjaor
    |     ^^^^^ did you mean `major`?
    = note: its fields are `major`, `minor`
    = help: use `major`
  
  error[E0086]: `u16` is not a segment kind
   --> bits.mori:7:12
    |
  7 |     <<len: u16, _: bytes>> -> len.to_int()
    |            ^^^
    = note: a kind wider than a byte names its byte order: `u16be` or `u16le`
    = note: the kinds are `u8`, `i8`, `u16be` to `i64le`, `bytes(n)` and `bytes` (D0030)
  
  error[E0087]: `bytes` takes every byte left, so only the last segment can have it
   --> bits.mori:8:7
    |
  8 |     <<body: bytes, check: u8>> -> body.length()
    |       ^^^^^^^^^^^
    = note: give it a size, `bytes(n)`, or move it to the end (D0030)
  
  [1]

A protocol's function that takes no `self` is not a method, so no value has it.

  $ cat > no-self.mori <<'END'
  > protocol Make { fn make() -> Int }
  > impl Make for Int { fn make() -> Int { 1 } }
  > let n: Int = 3
  > print("#{n.make()}")
  > END
  $ mori check no-self.mori
  error[E0083]: `Int` has no method `make`
   --> no-self.mori:4:12
    |
  4 | print("#{n.make()}")
    |            ^^^^
    = note: `make` takes no `self`, so it is called on the type: `Int.make(...)`
  
  [1]

A field that holds a function is called with parentheses around it, and the fix adds them.

  $ cat > field.mori <<'MORI'
  > type Rule = { apply: (Int) -> Int, name: String }
  > let rule = Rule { apply: { it + 1 }, name: "next" }
  > let maybe = Some(rule)
  > print("#{rule.apply(2)}")
  > print(rule.name())
  > print("#{maybe?.apply(2)}")
  > MORI
  $ mori check field.mori
  error[E0083]: `Rule` has no method `apply`
   --> field.mori:4:15
    |
  4 | print("#{rule.apply(2)}")
    |               ^^^^^
    = note: `apply` is a field that holds a function, not a method
    = help: call it with parentheses around the field
  
  error[E0083]: `Rule` has no method `name`
   --> field.mori:5:12
    |
  5 | print(rule.name())
    |            ^^^^
    = note: `name` is a field, not a method; read it without parentheses
  
  error[E0083]: `Rule` has no method `apply`
   --> field.mori:6:17
    |
  6 | print("#{maybe?.apply(2)}")
    |                 ^^^^^
    = note: `apply` is a field that holds a function, not a method; match on the value to call it
  
  [1]
  $ cat > called.mori <<'MORI'
  > type Rule = { apply: (Int) -> Int }
  > let rule = Rule { apply: { it + 1 } }
  > print("#{(rule.apply)(2)}")
  > MORI
  $ mori run called.mori
  3
