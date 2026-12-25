Protocols run through dictionaries (D0071). A derived `Show` writes the code that builds
the value, quoting strings inside it, and an option shows its value's `debug`.

  $ cat > show.mori <<'MORI'
  > type Ship = | Ship(String, count: Int) | Empty derive(Show)
  > type Point = { x: Int, y: Int } derive(Show)
  > print("#{Ship("TEA-01", count: 9)} #{Empty} #{Point { x: 1, y: 2 }}")
  > let found: String? = Some("tea")
  > print("#{found} #{[found, None]} #{["a", "b"]} #{(1, "one")}")
  > MORI
  $ mori run show.mori
  Ship("TEA-01", count: 9) Empty Point { x: 1, y: 2 }
  Some("tea") [Some("tea"), None] ["a", "b"] (1, "one")

A written impl gives a protocol's methods, and a default method calls them through the
impl's own dictionary. A generic function takes a dictionary for each bound.

  $ cat > measured.mori <<'MORI'
  > protocol Named {
  >   fn name(self) -> String
  >   fn greeting(self) -> String {
  >     "hello, #{self.name()}"
  >   }
  > }
  > type Cat = { called: String }
  > impl Named for Cat {
  >   fn name(self) -> String {
  >     self.called
  >   }
  > }
  > fn greet_all[T: Named](_ all: List[T]) -> String {
  >   all.map { it.greeting() }.join("; ")
  > }
  > print(greet_all([Cat { called: "Tom" }, Cat { called: "Mog" }]))
  > MORI
  $ mori run measured.mori
  hello, Tom; hello, Mog
  $ mori dump core measured.mori
  (def @greet_all
    (fn
      ((named_T/0 _) (all/1 List[T]))
      (%List[String].join(_:) (%List.map(_:) all/1 (fn ((it/2 T)) ((.1 named_T/0) it/2))) "; ")))
  (def @Named[Cat]
    (tuple
      (fn ((self/3 Cat)) (.called self/3))
      (fn ((greeting0/4 _)) (@Named.greeting @Named[Cat] greeting0/4))))
  (def @Named.greeting
    (fn ((self_dict/5 _) (self/6 Self)) (%String.concat "hello, " ((.0 self_dict/5) self/6))))
  (main (%script.print(_:) (@greet_all @Named[Cat] (%List.of (record Cat "Tom") (record Cat "Mog")))))

Operators on a program's own types call the operator protocols (D0045); `==` and the
orderings compare structurally, so a derived `Ord` orders constructors as declared.

  $ cat > money.mori <<'MORI'
  > type Money = { cents: Int } derive(Eq, Ord)
  > impl Add for Money {
  >   fn plus(self, other: Money) -> Money {
  >     Money { cents: self.cents + other.cents }
  >   }
  > }
  > impl Show for Money {
  >   fn show(self) -> String {
  >     "$#{self.cents / 100}.#{self.cents % 100}"
  >   }
  > }
  > type Size = | Small | Large derive(Eq, Ord)
  > let total = Money { cents: 150 } + Money { cents: 275 }
  > print("#{total} #{total == Money { cents: 425 }} #{Small < Large} #{max(Small, Large) == Large}")
  > MORI
  $ mori run money.mori
  $4.25 true true true

`json.encode` and `json.from_value` use a derived `Json`, which checks fields in
declaration order and says which one failed.

  $ cat > books.mori <<'MORI'
  > import std/json
  > type Book = { title: String, year: Int, rating: Float?, tags: List[String] } derive(Json)
  > print(json.encode(Book { title: "Dune", year: 1965, rating: Some(4.4), tags: ["sf"] }))
  > print(json.encode(Book { title: "Draft", year: 2026, rating: None, tags: [] }))
  > let bad = json.parse("{\"title\": \"Dune\", \"year\": \"old\", \"tags\": []}")
  > match bad {
  >   Ok(value) -> match json.from_value[Book](value) {
  >     Ok(book) -> print(book.title)
  >     Err(error) -> print("#{error}")
  >   }
  >   Err(error) -> print("#{error}")
  > }
  > MORI
  $ mori run books.mori
  {"title":"Dune","year":1965,"rating":4.4,"tags":["sf"]}
  {"title":"Draft","year":2026,"rating":null,"tags":[]}
  year: expected an integer, found a string

A variant type's JSON is its constructor's name, or an object from the name to its field
or its fields' array, and an opaque type's is its value's (D0074).

  $ cat > variants.mori <<'MORI'
  > import std/json
  > 
  > type Shape =
  >   | Dot
  >   | Line(Int)
  >   | Span(Int, Int)
  >   derive(Eq, Show, Json)
  > 
  > opaque type Code = String derive(Eq, Show, ToJson)
  > 
  > for shape in [Dot, Line(2), Span(1, 4)] {
  >   let text = json.encode(shape)
  >   let back: Result[Shape, json.Error] = json.decode(text)
  >   print("#{text} #{back}")
  > }
  > let r: Result[Int, String] = Ok(3)
  > print("#{json.encode(r)} #{json.encode(Code("x7"))}")
  > for text in ["\"Nope\"", "{\"Line\": \"2\"}", "{\"Span\": [1]}", "\"Line\"", "{\"Dot\": 1}"] {
  >   let back: Result[Shape, json.Error] = json.decode(text)
  >   print("#{text} -> #{back}")
  > }
  > MORI
  $ mori run variants.mori
  "Dot" Ok(Dot)
  {"Line":2} Ok(Line(2))
  {"Span":[1,4]} Ok(Span(1, 4))
  {"Ok":3} "x7"
  "Nope" -> Err(`Nope` is not one of Dot, Line, Span)
  {"Line": "2"} -> Err(Line: expected an integer, found a string)
  {"Span": [1]} -> Err(Span: expected 2 fields, found 1)
  "Line" -> Err(Line: its fields are missing)
  {"Dot": 1} -> Err(Dot: takes no fields, so it is written as a string)

A protocol's `var self` method changes the place it is called on, whether the call names
the type or goes through a bound (D0029).

  $ cat > counter.mori <<'MORI'
  > protocol Counter {
  >   fn value(self) -> Int
  >   fn bump(var self, by step: Int)
  > }
  > type Tally = { n: Int }
  > impl Counter for Tally {
  >   fn value(self) -> Int {
  >     self.n
  >   }
  >   fn bump(var self, by step: Int) {
  >     self.n += step
  >   }
  > }
  > fn bumped[T: Counter](c: T) -> Int {
  >   var d = c
  >   d.bump(by: 2)
  >   d.bump(by: 3)
  >   d.value()
  > }
  > var t = Tally { n: 1 }
  > t.bump(by: 10)
  > print("#{t.value()} #{bumped(t)} #{t.value()}")
  > MORI
  $ mori run counter.mori
  11 16 11

A tuple, `()` included, compares, orders, shows and converts to JSON when its elements do
(D0064). Its JSON form is an array of its elements, and `()`'s is `[]`.

  $ cat > tuples.mori <<'MORI'
  > import std/json
  > print("#{()} #{Some(())} #{((), 1)} #{("a", (2, 3.5))}")
  > print("#{() == ()} #{() <= ()} #{((), 1) == ((), 1)} #{((1, 2), 3) < ((1, 3), 0)}")
  > print("#{json.encode(())} #{json.encode(("hi", 123))} #{json.encode([(1, (true, "x"))])}")
  > let unit: Result[(), json.Error] = json.decode("[]")
  > let nested: Result[List[(Int, (Bool, String))], json.Error] = json.decode("[[1, [true, \"x\"]]]")
  > print("#{unit} #{nested}")
  > for text in ["[\"hi\", 1]", "[\"hi\"]", "[\"hi\", \"no\"]", "{}"] {
  >   let pair: Result[(String, Int), json.Error] = json.decode(text)
  >   print("#{text} -> #{pair}")
  > }
  > MORI
  $ mori run tuples.mori
  () Some(()) ((), 1) ("a", (2, 3.5))
  true true true true
  [] ["hi",123] [[1,[true,"x"]]]
  Ok(()) Ok([(1, (true, "x"))])
  ["hi", 1] -> Ok(("hi", 1))
  ["hi"] -> Err(expected 2 elements, found 1)
  ["hi", "no"] -> Err([1]: expected an integer, found a string)
  {} -> Err(expected an array, found an object)

A map is a JSON object whose members its keys name, in the map's order (D0076). An integer
key's name is its digits, and decoding reads it back with the key type's own checks.

  $ cat > maps.mori <<'MORI'
  > import std/json
  > 
  > fn save[K: JsonKey, V: Json](_ m: Map[K, V]) -> String {
  >   json.encode(m)
  > }
  > 
  > let ids: Map[Int, String] = %{ 10 => "oak", 9 => "elm", -3 => "ash" }
  > let back: Result[Map[Int, String], json.Error] = json.decode(save(ids))
  > print("#{save(ids)} #{back == Ok(ids)} #{save(%{ "a" => [1] })}")
  > let big: Map[BigInt, UInt64] = %{ 123456789012345678901234567890 => 18446744073709551615 }
  > let big_back: Result[Map[BigInt, UInt64], json.Error] = json.decode(json.encode(big))
  > print("#{json.encode(big)} #{big_back == Ok(big)}")
  > for text in ["{\"7\": true}", "{\"300\": true}", "{\"seven\": true}", "{\"7\": 1}"] {
  >   let small: Result[Map[UInt8, Bool], json.Error] = json.decode(text)
  >   print("#{text} -> #{small}")
  > }
  > MORI
  $ mori run maps.mori
  {"10":"oak","9":"elm","-3":"ash"} true {"a":[1]}
  {"123456789012345678901234567890":18446744073709551615} true
  {"7": true} -> Ok({7: true})
  {"300": true} -> Err(300: expected UInt8, found a number outside it)
  {"seven": true} -> Err(seven: expected an integer as the member's name)
  {"7": 1} -> Err(7: expected a boolean, found an integer)

Two member names can spell one integer key, as "1" and "01" do. Neither is dropped in
silence: the second is an error that names both (D0090). A name written twice is one member
of the object `json.parse` reads, and the last value written is the member's.

  $ cat > respelled.mori <<'MORI'
  > import std/json
  > for text in ["{\"1\": \"oak\", \"2\": \"ash\", \"01\": \"elm\"}", "{\"1\": \"oak\", \"1\": \"elm\"}"] {
  >   let trees: Result[Map[Int, String], json.Error] = json.decode(text)
  >   print("#{text} -> #{trees}")
  > }
  > let nested: Result[Map[String, Map[Int64, Bool]], json.Error] =
  >   json.decode("{\"a\": {\"7\": true, \"-0\": true, \"0\": false}}")
  > print("#{nested}")
  > MORI
  $ mori run respelled.mori
  {"1": "oak", "2": "ash", "01": "elm"} -> Err(01: expected each key once, found the same key as "1")
  {"1": "oak", "1": "elm"} -> Ok({1: "elm"})
  Err(a.0: expected each key once, found the same key as "-0")
