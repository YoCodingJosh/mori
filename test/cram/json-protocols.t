JSON's two directions are two protocols, `ToJson` and `FromJson`, and `Json` names both (D0153).
An opaque type's values come only from its module, which may check them, so nothing derives a
decoder for one.

  $ cat > derived.mori <<'MORI'
  > opaque type A = String derive(Eq, Json)
  > opaque type B = String derive(ToJson, FromJson)
  > opaque type C = String derive(FromJson, ToJson)
  > opaque type D = String derive(ToJson)
  > type E = { d: D } derive(Json)
  > MORI
  $ mori check derived.mori
  error[E0127]: `A` is opaque, so it does not derive `Json`
   --> derived.mori:1:35
    |
  1 | opaque type A = String derive(Eq, Json)
    |                                   ^^^^ would make a value without its module's check
    = note: decode it with an `impl FromJson for A` whose `from_json` checks the value (D0153)
    = help: derive only `ToJson`
  
  error[E0127]: `B` is opaque, so it does not derive `FromJson`
   --> derived.mori:2:39
    |
  2 | opaque type B = String derive(ToJson, FromJson)
    |                                       ^^^^^^^^ would make a value without its module's check
    = note: decode it with an `impl FromJson for B` whose `from_json` checks the value (D0153)
    = help: derive only `ToJson`
  
  error[E0127]: `C` is opaque, so it does not derive `FromJson`
   --> derived.mori:3:31
    |
  3 | opaque type C = String derive(FromJson, ToJson)
    |                               ^^^^^^^^ would make a value without its module's check
    = note: decode it with an `impl FromJson for C` whose `from_json` checks the value (D0153)
    = help: derive only `ToJson`
  
  error[E0075]: `D` does not implement `FromJson`
   --> derived.mori:5:15
    |
  5 | type E = { d: D } derive(Json)
    |               ^ `derive(Json)` encodes and decodes each field with `Json`
    = note: `D` is opaque, so its module decodes it with an `impl FromJson for D` that checks the value (D0153)
  
  [1]
  $ mori check --json derived.mori | grep -o '"replacement": "[^"]*"'
  "replacement": "ToJson"
  "replacement": ""
  "replacement": ""

Its module writes the decoder, which goes through the module's own check. A failure says where
in the document the value was.

  $ cat > email.mori <<'MORI'
  > import std/json
  > 
  > opaque type Email = String derive(Eq, Show, ToJson)
  > 
  > fn Email.parse(_ text: String) -> Result[Email, String] {
  >   if text.split("@").length() == 2 { Ok(Email(text)) } else { Err("not an email address") }
  > }
  > 
  > impl FromJson for Email {
  >   fn from_json(_ value: json.Value) -> Result[Email, json.Error] {
  >     let text = json.from_value[String](value)?
  >     Email.parse(text).map_err(json.invalid)
  >   }
  > }
  > 
  > type User = { email: Email, tags: List[Email] } derive(Show, Json)
  > 
  > print("#{json.decode[User]("{\"email\":\"a@b\",\"tags\":[\"c@d\"]}")}")
  > print("#{json.decode[User]("{\"email\":\"nope\",\"tags\":[]}")}")
  > print("#{json.decode[User]("{\"email\":\"a@b\",\"tags\":[\"c@d\",\"x\"]}")}")
  > print("#{json.decode[User]("{\"email\":3,\"tags\":[]}")}")
  > MORI
  $ mori run email.mori | tee run.txt
  Ok(User { email: Email("a@b"), tags: [Email("c@d")] })
  Err(email: not an email address)
  Err(tags.[1]: not an email address)
  Err(email: expected a string, found an integer)
  $ mori build --check-leaks email.mori && ./email | diff run.txt -

A number keeps the digits it was written with for the type that reads it, even when a written
decoder hands it on, and a decoder that looks at it sees a `Float`, as from `json.parse`.

  $ cat > digits.mori <<'MORI'
  > import std/json
  > 
  > // Hands its value on, so the digits have to survive (D0153).
  > type Price = { amount: Decimal, big: UInt64, n: BigInt } derive(Show, Eq)
  > impl FromJson for Price {
  >   fn from_json(_ value: json.Value) -> Result[Self, json.Error] {
  >     let (amount, big, n) = json.from_value[(Decimal, UInt64, BigInt)](value)?
  >     Ok(Price { amount, big, n })
  >   }
  > }
  > impl ToJson for Price {
  >   fn to_json(self) -> json.Value {
  >     json.Array([self.amount.to_json(), self.big.to_json(), self.n.to_json()])
  >   }
  > }
  > 
  > // Looks inside the number it is given.
  > type Half = { f: Float, same: Bool, shown: String } derive(Show)
  > impl FromJson for Half {
  >   fn from_json(_ value: json.Value) -> Result[Half, json.Error] {
  >     match value {
  >       json.Float(f) -> Ok(Half { f: f / 2.0, same: value == json.Float(f) && json.Float(f) == value, shown: "#{value}" })
  >       json.Int(i) -> Ok(Half { f: 0.0, same: false, shown: "int #{i}" })
  >       _        -> Err(json.invalid("not a number"))
  >     }
  >   }
  > }
  > fn via[T: FromJson](_ v: json.Value) -> Result[T, json.Error] { T.from_json(v) }
  > fn round[T: Json + Show](_ t: T) -> String {
  >   let back: Result[T, json.Error] = T.from_json(t.to_json())
  >   "#{json.encode(t)} #{back}"
  > }
  > 
  > print("#{json.decode[List[Price]]("[[1.50,18446744073709551615,123456789012345678901234567890]]")}")
  > match json.decode[Price]("[1.50,18446744073709551615,123456789012345678901234567890]") {
  >   Ok(p) -> print(json.encode(p))
  >   Err(e) -> print("#{e}")
  > }
  > print("#{json.decode[List[Half]]("[1.50, 1e3, 18446744073709551615, 7]")}")
  > print("#{json.decode[Half]("\"x\"")}")
  > print("#{1.50d.to_json()} #{1.50d.to_json() == 1.5d.to_json()}")
  > print(json.encode(%{ 1.50d.to_json() => 1.5d.to_json() }.length()))
  > let v: Result[Int, json.Error] = via(json.Int(4))
  > print("#{v}  #{round([1, 2])} #{round(Some(2.5))} #{round((1, "a", true))}")
  > print("#{Int.from_json(json.String("s"))}")
  > const price: json.Value = 2.50d.to_json()
  > type Raw = { v: json.Value }
  > impl ToJson for Raw { fn to_json(self) -> json.Value { self.v } }
  > print("#{price} #{json.encode(Raw { v: price })} #{json.encode(Raw { v: 1.50d.to_json() })}")
  > MORI
  $ mori run digits.mori | tee run.txt
  Ok([Price { amount: 1.50, big: 18446744073709551615, n: 123456789012345678901234567890 }])
  [1.50,18446744073709551615,123456789012345678901234567890]
  Ok([Half { f: 0.75, same: true, shown: "Float(1.5)" }, Half { f: 500.0, same: true, shown: "Float(1000.0)" }, Half { f: 9.223372036854776e+18, same: true, shown: "Float(1.8446744073709552e+19)" }, Half { f: 0.0, same: false, shown: "int 7" }])
  Err(not a number)
  Float(1.5) true
  1
  Ok(4)  [1,2] Ok([1, 2]) 2.5 Ok(Some(2.5)) [1,"a",true] Ok((1, "a", true))
  Err(expected an integer, found a string)
  Float(2.5) 2.50 1.50
  $ mori build --check-leaks digits.mori && ./digits | diff run.txt -

A type with neither direction is missing `Json`, reported once, where both are needed, and is
missing only the one that is used otherwise.

  $ cat > neither.mori <<'MORI'
  > import std/json
  > 
  > type Plain = { a: Int }
  > type Holds = { plain: Plain, all: List[Plain] } derive(Json)
  > type Writes = { a: Int } derive(ToJson)
  > fn both[T: Json](_ value: T) -> String { json.encode(value) }
  > fn one[T: ToJson](_ value: T) -> Result[T, json.Error] { json.decode(json.encode(value)) }
  > print(both(Plain { a: 1 }))
  > print(both(Writes { a: 1 }))
  > print(json.encode(Plain { a: 1 }))
  > let plain: Result[Plain, json.Error] = json.decode("{}")
  > MORI
  $ mori check neither.mori
  error[E0075]: `Plain` does not implement `Json`
   --> neither.mori:4:23
    |
  4 | type Holds = { plain: Plain, all: List[Plain] } derive(Json)
    |                       ^^^^^ `derive(Json)` encodes and decodes each field with `Json`
    = help: derive `Json`
  
  error[E0075]: `Plain` does not implement `Json`
   --> neither.mori:4:35
    |
  4 | type Holds = { plain: Plain, all: List[Plain] } derive(Json)
    |                                   ^^^^^^^^^^^ `derive(Json)` encodes and decodes each field with `Json`
    = note: `List[Plain]` implements `Json` only when `Plain` does
    = help: derive `Json`
  
  error[E0075]: `T` does not implement `FromJson`
   --> neither.mori:7:63
    |
  7 | fn one[T: ToJson](_ value: T) -> Result[T, json.Error] { json.decode(json.encode(value)) }
    |                                                               ^^^^^^ `decode` needs `T: FromJson`
    = note: a type parameter has only the protocols its bounds name: `[T: FromJson]`
  
  error[E0075]: `Plain` does not implement `Json`
   --> neither.mori:8:7
    |
  8 | print(both(Plain { a: 1 }))
    |       ^^^^ `both` needs `T: Json`
    = help: derive `Json`
  
  error[E0075]: `Writes` does not implement `FromJson`
   --> neither.mori:9:7
    |
  9 | print(both(Writes { a: 1 }))
    |       ^^^^ `both` needs `T: Json`
    = help: derive `FromJson`
  
  error[E0075]: `Plain` does not implement `ToJson`
    --> neither.mori:10:12
     |
  10 | print(json.encode(Plain { a: 1 }))
     |            ^^^^^^ `encode` needs `T: ToJson`
     = help: derive `ToJson`
  
  error[E0075]: `Plain` does not implement `FromJson`
    --> neither.mori:11:45
     |
  11 | let plain: Result[Plain, json.Error] = json.decode("{}")
     |                                             ^^^^^^ `decode` needs `T: FromJson`
     = help: derive `FromJson`
  
  [1]
