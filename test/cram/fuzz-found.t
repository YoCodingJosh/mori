Programs that `test/fuzz` made, each of which passed `mori check` and then stopped the compiler
or the program it built with an internal error.

A name that several functions share is no value: only a call's labels choose between them (D0007).

  $ cat > overloaded.mori <<'MORI'
  > import std/http.{Response}
  > fn put(_ key: String) {}
  > fn put(_ key: String, value: String) {}
  > let a = put
  > let b = [put]
  > let c = put.show()
  > let d = put[0]()
  > let e = Response.text
  > let f: (String) -> () = { key -> put(key) }
  > MORI
  $ mori check overloaded.mori
  error[E0049]: `put` could mean `put(_:)` or `put(_:value:)`
   --> overloaded.mori:4:9
    |
  4 | let a = put
    |         ^^^
    = note: a call's labels choose between them (D0007); to use one as a value, call it in a block, as `{ x -> put(x) }`
  
  error[E0049]: `put` could mean `put(_:)` or `put(_:value:)`
   --> overloaded.mori:5:10
    |
  5 | let b = [put]
    |          ^^^
    = note: a call's labels choose between them (D0007); to use one as a value, call it in a block, as `{ x -> put(x) }`
  
  error[E0049]: `put` could mean `put(_:)` or `put(_:value:)`
   --> overloaded.mori:6:9
    |
  6 | let c = put.show()
    |         ^^^
    = note: a call's labels choose between them (D0007); to use one as a value, call it in a block, as `{ x -> put(x) }`
  
  error[E0049]: `put` could mean `put(_:)` or `put(_:value:)`
   --> overloaded.mori:7:9
    |
  7 | let d = put[0]()
    |         ^^^
    = note: a call's labels choose between them (D0007); to use one as a value, call it in a block, as `{ x -> put(x) }`
  
  error[E0049]: `Response.text` could mean `Response.text(_:)` or `Response.text(_:status:)`
   --> overloaded.mori:8:18
    |
  8 | let e = Response.text
    |                  ^^^^
    = note: a call's labels choose between them (D0007); to use one as a value, call it in a block, as `{ x -> Response.text(x) }`
  
  [1]

`?.` comes after a value, type arguments are given once, and braces after a type build a record.

  $ cat > names.mori <<'MORI'
  > import std/json
  > let a = json?.encode(1)
  > let b = json.decode[Int][Int]("1")
  > let c = Int { x: 1 }
  > MORI
  $ mori check names.mori
  error[E0071]: `?.` needs an optional value, but this is a module
   --> names.mori:2:13
    |
  2 | let a = json?.encode(1)
    |             ^^
    = help: use `.`
  
  error[E0041]: `Int` is a type, not a value
   --> names.mori:3:26
    |
  3 | let b = json.decode[Int][Int]("1")
    |                          ^^^
    = note: only constructors are capitalized values
  
  [1]
  $ cat > braces.mori <<'MORI'
  > let c = Int { x: 1 }
  > let d = Show {}
  > MORI
  $ mori check braces.mori
  error[E0057]: `Int` is not a record type
   --> braces.mori:1:9
    |
  1 | let c = Int { x: 1 }
    |         ^^^
    = note: `Point { x: 1 }` builds a record; other values are not made with braces
  
  error[E0057]: `Show` is not a record type
   --> braces.mori:2:9
    |
  2 | let d = Show {}
    |         ^^^^
    = note: `Point { x: 1 }` builds a record; other values are not made with braces
  
  [1]

A `Ref` to what is no actor has no messages, and a match of an unknown regex no captures.

  $ cat > refs.mori <<'MORI'
  > fn f[T](a: Ref[Int?], b: Ref[(Int, Int)], c: Ref[T]) {
  >   a.go()
  >   try b.go()
  >   send c.go()
  > }
  > let text = "a".replace(matches: todo) { "#{it.inner}" }
  > MORI
  $ mori check refs.mori
  error[E0083]: `Int?` has no handler `go`
   --> refs.mori:2:5
    |
  2 |   a.go()
    |     ^^
    = note: a `Ref` sends messages to an actor, or to a protocol of them (D0041)
  
  error[E0083]: `(Int, Int)` has no handler `go`
   --> refs.mori:3:9
    |
  3 |   try b.go()
    |         ^^
    = note: a `Ref` sends messages to an actor, or to a protocol of them (D0041)
  
  error[E0083]: `T` has no handler `go`
   --> refs.mori:4:10
    |
  4 |   send c.go()
    |          ^^
    = note: a `Ref` sends messages to an actor, or to a protocol of them (D0041)
  
  hole[H0001]: `todo` needs a value of type `Regex`
   --> refs.mori:6:33
    |
  6 | let text = "a".replace(matches: todo) { "#{it.inner}" }
    |                                 ^^^^ expected Regex
  
  error[E0050]: `Match` has no field `inner`
   --> refs.mori:6:47
    |
  6 | let text = "a".replace(matches: todo) { "#{it.inner}" }
    |                                               ^^^^^
    = note: which regex this `Match` comes from is not known here, so neither are its captures; read them where the regex literal is in view (D0067)
  
  [1]

A test is no function or block, so it has nothing to return from (D0088).

  $ cat > returns.mori <<'MORI'
  > test "ends early" {
  >   if 1 < 2 { return }
  >   assert [1, 2].map { return it * 2 } == [2, 4]
  > }
  > MORI
  $ mori check returns.mori
  error[E0106]: `return` is not inside a function or block
   --> returns.mori:2:14
    |
  2 |   if 1 < 2 { return }
    |              ^^^^^^
    = note: `return` leaves the nearest function or block, and a script's statements and a test's are in neither (D0088)
    = note: a script and a test each end after their last statement
  
  [1]

These are right, and work alike interpreted and built. `dbg` is a function like any other. A
comptime call's result has methods. JSON has a form for `()` in a record, whose reading made a
built program read memory that was not its own.

  $ cat > works.mori <<'MORI'
  > import std/json
  > comptime fn squares(upto: Int) -> List[Int] {
  >   (1..=upto).map { it * it }
  > }
  > type Row = { id: Int, note: () } derive(Json, Show)
  > print("#{squares(4).length()} #{squares(4)} #{squares(3).map { it + 1 }}")
  > print("#{(dbg)(1)} #{2 |> dbg} #{3 |> dbg()} #{[4].map(dbg)}")
  > print(json.encode(Row { id: 1, note: () }))
  > print("#{json.decode[Row]("{\"id\":1,\"note\":[]}")}")
  > print("#{json.decode[Row]("{\"id\":1,\"note\":null}")}")
  > MORI
  $ mori run works.mori
  4 [1, 4, 9, 16] [2, 5, 10]
  [works.mori:7] dbg = 1
  [works.mori:7] 2 = 2
  [works.mori:7] 3 = 3
  [works.mori:7] dbg = 4
  1 2 3 [4]
  {"id":1,"note":[]}
  Ok(Row { id: 1, note: () })
  Err(note: expected an array, found null)
  $ mori build -o works works.mori
  $ ./works
  4 [1, 4, 9, 16] [2, 5, 10]
  [works.mori:7] dbg = 1
  [works.mori:7] 2 = 2
  [works.mori:7] 3 = 3
  [works.mori:7] dbg = 4
  1 2 3 [4]
  {"id":1,"note":[]}
  Ok(Row { id: 1, note: () })
  Err(note: expected an array, found null)

A power too large to hold ends the program at once.

  $ cat > power.mori <<'MORI'
  > let big = 2.to_big_int() ** 1_000_000
  > print("#{big == big}")
  > print("#{big ** 1_000_000 == big}")
  > MORI
  $ mori run power.mori
  true
  crash: out of memory
    at power.mori:3:10
  [101]
  $ mori build -o power power.mori
  $ ./power
  true
  crash: out of memory
    at power.mori:3:10
  [101]

A generic function takes values of two types whose shapes are alike but for how many fields they
have, as a pair and a triple are, or `None` and `Err`.

  $ cat > shapes.mori <<'MORI'
  > type Point = { x: Int, y: Int }
  > type Dot = { x: Int }
  > fn choose[T](_ first: Bool, _ x: T, _ y: T) -> T {
  >   if first { x } else { y }
  > }
  > let (a, b) = choose(true, (1, 2), (3, 4))
  > let (c, d, e) = choose(false, (1, 2, 3), (4, 5, 6))
  > print("#{a + b} #{c + d + e}")
  > let n: Int? = choose(false, Some(1), None)
  > let r: Result[Int, String] = choose(false, Ok(1), Err("no"))
  > match (n, r) {
  >   (None, Err(e)) -> print(e)
  >   _ -> print("something")
  > }
  > let p = choose(true, Point { x: 1, y: 2 }, Point { x: 3, y: 4 })
  > let q = choose(false, Dot { x: 5 }, Dot { x: 6 })
  > print("#{p.x + p.y} #{q.x}")
  > MORI
  $ mori run shapes.mori
  3 15
  no
  3 6
  $ mori build -o shapes shapes.mori
  $ ./shapes
  3 15
  no
  3 6

A crash's trace joins calls that read alike, though one is at `total(n - 1) + ...` and the rest at
the `total(n - 1)` in it.

  $ cat > total.mori <<'MORI'
  > fn total(n: Int) -> Int {
  >   return 0 if n <= 0
  >   total(n - 1) + (n - 9_223_372_036_854_775_803)
  > }
  > print("#{total(4)}")
  > MORI
  $ mori run total.mori
  crash: integer overflow
    at total.mori:3:3 in total(_:) (3 times)
    at total.mori:5:10
  [101]
  $ mori build -o total total.mori
  $ ./total
  crash: integer overflow
    at total.mori:3:3 in total(_:) (3 times)
    at total.mori:5:10
  [101]
