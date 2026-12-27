Records are nominal (design: Data). A literal gives every field, and a field read names
one the type has. `{ field: value }` takes its type from its place (D0004).

  $ cat > records.mori <<'MORI'
  > type Point = { x: Int, y: Int }
  > let a = Point { x: 1 }
  > let p = Point { x: 1, y: 2 }
  > let b = { ..p, z: 3 }
  > let c = p.yy
  > let d = { x: 1, y: 2 }
  > let e: Point = { x: 1, y: 2 }
  > MORI
  $ mori check records.mori
  error[E0067]: `Point` is missing field `y`
   --> records.mori:2:9
    |
  2 | let a = Point { x: 1 }
    |         ^^^^^
    = note: a record literal gives every field; `{ ..base, field: value }` copies the rest
  
  error[E0050]: `Point` has no field `z`
   --> records.mori:4:16
    |
  4 | let b = { ..p, z: 3 }
    |                ^
    = note: its fields are `x`, `y`
  
  error[E0050]: `Point` has no field `yy`
   --> records.mori:5:11
    |
  5 | let c = p.yy
    |           ^^
    = note: its fields are `x`, `y`
  
  error[E0068]: cannot tell which record type this builds
   --> records.mori:6:9
    |
  6 | let d = { x: 1, y: 2 }
    |         ^^^^^^^^^^^^^^
    = note: `{ field: value }` builds the record type its place expects (D0004); elsewhere, name the type: `Point { x: 1 }`
    = help: write `Point {`
  
  [1]

A constructor pattern matches each of the constructor's fields.

  $ cat > patterns.mori <<'MORI'
  > type Shape =
  >   | Circle(radius: Float)
  >   | Rect(w: Float, h: Float)
  >   | Dot
  > fn area(s: Shape) -> Float {
  >   match s {
  >     Circle -> 0.0
  >     Rect(w) -> w
  >     Dot(size) -> 0.0
  >   }
  > }
  > MORI
  $ mori check patterns.mori
  error[E0072]: `Circle` has 1 field, but the pattern gives 0
   --> patterns.mori:7:5
    |
  7 |     Circle -> 0.0
    |     ^^^^^^
    = note: a constructor pattern matches each field; `_` ignores one
    = help: match its fields: `(_)`
  
  error[E0072]: `Rect` has 2 fields, but the pattern gives 1
   --> patterns.mori:8:5
    |
  8 |     Rect(w) -> w
    |     ^^^^^^^
    = note: a constructor pattern matches each field; `_` ignores one
  
  error[E0072]: `Dot` has 0 fields, but the pattern gives 1
   --> patterns.mori:9:5
    |
  9 |     Dot(size) -> 0.0
    |     ^^^^^^^^^
    = note: a constructor pattern matches each field; `_` ignores one
    = help: remove the parentheses
  
  [1]

`?` unwraps an `Option` or a `Result` and returns the failure from the function as it
is, so the function must return the same kind, with the same error type.

  $ cat > try.mori <<'MORI'
  > type Problem = | Bad(String)
  > fn parse(text: String) -> Result[Int, Problem] { Err(Bad(text)) }
  > fn find(key: String) -> Int? { None }
  > fn total(a: String) -> Int {
  >   parse(a)?
  > }
  > fn lookup(key: String) -> Result[Int, Problem] {
  >   let n = find(key)?
  >   Ok(n)
  > }
  > fn twice(n: Int) -> Int? {
  >   Some(n? * 2)
  > }
  > fn renamed(text: String) -> Result[Int, String] {
  >   Ok(parse(text)?)
  > }
  > MORI
  $ mori check try.mori
  error[E0070]: `?` on a `Result` in a function that returns `Int`
   --> try.mori:5:3
    |
  5 |   parse(a)?
    |   ^^^^^^^^^
    = note: `?` returns a `None` or an `Err` from the function as it is (design: No null, no exceptions)
    = note: a function that uses `?` returns an `Option` or a `Result`
  
  error[E0070]: `?` on an `Option` in a function that returns `Result[Int, Problem]`
   --> try.mori:8:11
    |
  8 |   let n = find(key)?
    |           ^^^^^^^^^^
    = note: `?` returns a `None` or an `Err` from the function as it is (design: No null, no exceptions)
    = note: turn the option into a result first, with `match` or `let ... else`
  
  error[E0069]: `?` needs an `Option` or a `Result`, found `Int`
    --> try.mori:12:8
     |
  12 |   Some(n? * 2)
     |        ^^
     = note: `?` returns a `None` or an `Err` from the function as it is (design: No null, no exceptions)
     = help: remove the `?`
  
  error[E0057]: expected `String`, found `Problem`
    --> try.mori:15:6
     |
  15 |   Ok(parse(text)?)
     |      ^^^^^^^^^^^ expected `String`
     = note: `?` passes the error on unchanged; convert it first with `.map_err(...)`
  
  [1]

`?.` and `??` need an optional value on their left.

  $ cat > optional.mori <<'MORI'
  > type Address = { city: String }
  > type Customer = { address: Address? }
  > fn city(c: Customer?) -> String { c?.address?.city ?? "unknown" }
  > fn plain(a: Address) -> String { a?.city }
  > fn count(n: Int) -> Int { n ?? 0 }
  > MORI
  $ mori check optional.mori
  error[E0071]: `?.` needs an optional value, found `Address`
   --> optional.mori:4:34
    |
  4 | fn plain(a: Address) -> String { a?.city }
    |                                  ^
    = note: a value of type `T?` may be `None`; other values are always there
    = help: use `.`
  
  error[E0071]: `??` needs an optional value, found `Int`
   --> optional.mori:5:27
    |
  5 | fn count(n: Int) -> Int { n ?? 0 }
    |                           ^
    = note: a value of type `T?` may be `None`; other values are always there
    = help: remove the `??` and its default
  
  [1]

`m[key]` is always a value, so a default for it means `m.get(key)`.

  $ cat > counts.mori <<'MORI'
  > var counts: Map[String, Int] = %{}
  > for word in ["a", "b", "a"] {
  >   counts[word] = (counts[word] ?? 0) + 1
  > }
  > MORI
  $ mori check counts.mori
  error[E0071]: `??` needs an optional value, found `Int`
   --> counts.mori:3:19
    |
  3 |   counts[word] = (counts[word] ?? 0) + 1
    |                   ^^^^^^^^^^^^
    = note: a value of type `T?` may be `None`; other values are always there
    = note: `m[key]` is always a value, and crashes when `m` has no such key
    = help: use `.get(...)`, which gives an optional
    = help: remove the `??` and its default
  
  [1]

`+` joins neither strings nor lists (D0045). A sum of several is one error, whose fix rewrites
all of it as Mori writes it.

  $ cat > joins.mori <<'MORI'
  > fn joins(name: String, ages: List[Int]) -> String {
  >   let greeting = "Hello, " + name + "!"
  >   let counted = ages.length() + " of " + (name + "s")
  >   let more = ages + [1, 2] + ages
  >   var text = ""
  >   text += name + ": " + ages[0]
  >   var kept = [1]
  >   kept += more
  >   let total = ages[0] + 1 + ages[1]
  >   let shown = """
  >     #{name}
  >     """ + name
  >   text
  > }
  > MORI
  $ mori check joins.mori
  error[E0075]: `+` adds numbers and does not join strings
   --> joins.mori:2:35
    |
  2 |   let greeting = "Hello, " + name + "!"
    |                                   ^ `+` calls `Add` (D0045)
    = note: strings are joined by interpolating them in one: `"#{a}#{b}"`
    = help: write `"Hello, #{name}!"`
  
  error[E0075]: `+` adds numbers and does not join strings
   --> joins.mori:3:40
    |
  3 |   let counted = ages.length() + " of " + (name + "s")
    |                                        ^ `+` calls `Add` (D0045)
    = note: strings are joined by interpolating them in one: `"#{a}#{b}"`
    = help: write `"#{ages.length()} of #{name}s"`
  
  error[E0075]: `+` adds numbers and does not join lists
   --> joins.mori:4:28
    |
  4 |   let more = ages + [1, 2] + ages
    |                            ^ `+` calls `Add` (D0045)
    = note: `a.appended(all: b)` joins two lists, and `[a, b, c].flatten()` joins more
    = help: write `[ages, [1, 2], ages].flatten()`
  
  error[E0075]: `+` adds numbers and does not join strings
   --> joins.mori:6:3
    |
  6 |   text += name + ": " + ages[0]
    |   ^^^^ `+` calls `Add` (D0045)
    = note: strings are joined by interpolating them in one: `"#{a}#{b}"`
    = help: write `text = "#{text}#{name}: #{ages[0]}"`
  
  error[E0075]: `+` adds numbers and does not join lists
   --> joins.mori:8:3
    |
  8 |   kept += more
    |   ^^^^ `+` calls `Add` (D0045)
    = note: `a.appended(all: b)` joins two lists, and `[a, b, c].flatten()` joins more
    = help: write `kept.append(all: more)`
  
  error[E0075]: `+` adds numbers and does not join strings
    --> joins.mori:12:9
     |
  12 |     """ + name
     |         ^ `+` calls `Add` (D0045)
     = note: strings are joined by interpolating them in one: `"#{a}#{b}"`
  
  [1]

Two lists are joined by a method of the first, in parentheses where it needs them.

  $ cat > two.mori <<'MORI'
  > let a = [1]
  > let b = a + [2]
  > var c = a
  > c += a + b
  > MORI
  $ mori check two.mori 2>&1 | grep help
    = help: write `a.appended(all: [2])`
    = help: write `c.append(all: [a, b].flatten())`
