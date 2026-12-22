The native JSON reader matches the interpreter for object order, duplicate members,
Unicode escapes, numbers outside Int and malformed documents.

  $ cat > reader.mori <<'MORI'
  > import std/json
  > for text in [
  >   "{\"b\":1, \"a\":[null, true, -2.0e-3], \"b\":3}",
  >   "/* comment */ {a_2: \"\\u00e9\\ud834\\udd1e\"}",
  >   "[-9223372036854775808,9223372036854775807,9223372036854775808]",
  >   " ",
  >   "{\"x\":\n  [3, 4, ]}",
  >   "{\"a\": \"\\q\"}",
  >   "\"\\ud800\"",
  >   "[1",
  >   "1.0 trailing",
  > ] {
  >   print("#{json.parse(text)}")
  > }
  > MORI
  $ mori run reader.mori > run.txt
  $ mori build --check-leaks reader.mori && ./reader > built.txt && cat built.txt
  Ok(Object({"b": Int(3), "a": Array([Null, Bool(true), Float(-0.002)])}))
  Ok(Object({"a_2": String("é𝄞")}))
  Ok(Array([Int(-9223372036854775808), Int(9223372036854775807), Float(9.223372036854776e+18)]))
  Err(Blank input data)
  Err(Line 2, bytes 9-11:
  Invalid token ']}')
  Err(Line 1, bytes 8-11:
  Invalid escape sequence 'q"}')
  Err(Line 1, bytes 7-8:
  Missing escape sequence representing low surrogate for code point beyond U+FFFF '"')
  Err(Line 1, bytes 1-2:
  Unexpected end of input)
  Err(Line 1, bytes 4-12:
  Junk after end of JSON value: 'trailing')
  $ diff run.txt built.txt

Derived Json checks fields in declaration order and reports the first failure at its
path. A constructor can take any number of fields (D0074). The decoder keeps every
digit for exact numbers and checks integer map keys for collisions (D0076, D0090).

  $ cat > conversions.mori <<'MORI'
  > import std/json
  > type Order = {
  >   name: String,
  >   units: UInt64,
  >   price: Decimal,
  >   codes: List[Int],
  >   note: String?,
  > } derive(Eq, Show, Json)
  > type Change =
  >   | Empty
  >   | Add(Order)
  >   | Replace(Int, String, Int, String, Bool)
  >   derive(Eq, Show, Json)
  > let order = Order {
  >   name: "森 \"\\\n\t\u{0}\u{8}\u{c}\r",
  >   units: 18446744073709551615,
  >   price: 1000000000000000.01d,
  >   codes: [1, 2],
  >   note: None,
  > }
  > let changes = [Empty, Add(order), Replace(1, "x", 2, "y", false)]
  > let text = json.encode(changes)
  > print(text)
  > print("#{json.decode[List[Change]](text) == Ok(changes)}")
  > for input in [
  >   "{\"Add\":{\"name\":\"a\"}}",
  >   "{\"Add\":{\"units\":true,\"name\":1}}",
  >   "{\"Replace\":[1,\"x\",2,3,true]}",
  >   "{\"Replace\":[]}",
  >   "\"Other\"",
  > ] {
  >   print("#{json.decode[Change](input)}")
  > }
  > let data: Map[BigInt, (Decimal, UInt8?)] = %{ 1234567890123456789012345 => (0.10d, Some(7)) }
  > let saved = json.encode(data)
  > print("#{saved} #{json.decode[Map[BigInt, (Decimal, UInt8?)]](saved) == Ok(data)}")
  > for input in ["{\"1\":true,\"01\":false}", "{\"1\":true,\"1\":false}", "{\"256\":false}"] {
  >   print("#{json.decode[Map[UInt8, Bool]](input)}")
  > }
  > print("#{json.decode[()](json.encode(()))}")
  > for input in ["1.5e2", "-2.50E-3", "1e1001", "1.00", "1.5", "-1", "18446744073709551616"] {
  >   print("#{input}: #{json.decode[Decimal](input)} #{json.decode[UInt64](input)}")
  > }
  > print("#{json.from_value[Float](json.Int(1))}")
  > print("#{json.decode[List[(String, Int)]]("[[\"a\", 3],[\"b\", false]]")}")
  > MORI
  $ mori run conversions.mori > run.txt
  $ mori build --check-leaks conversions.mori && ./conversions > built.txt && cat built.txt
  ["Empty",{"Add":{"name":"森 \"\\\n\t\u0000\b\f\r","units":18446744073709551615,"price":1000000000000000.01,"codes":[1,2],"note":null}},{"Replace":[1,"x",2,"y",false]}]
  true
  Err(Add.units: missing)
  Err(Add.name: expected a string, found an integer)
  Err(Replace.3: expected a string, found an integer)
  Err(Replace: expected 5 fields, found 0)
  Err(`Other` is not one of Empty, Add, Replace)
  {"1234567890123456789012345":[0.10,7]} true
  Err(01: expected each key once, found the same key as "1")
  Ok({1: false})
  Err(256: expected UInt8, found a number outside it)
  Ok(())
  1.5e2: Ok(150) Err(expected an integer, found a number)
  -2.50E-3: Ok(-0.00250) Err(expected an integer, found a number)
  1e1001: Err(expected a Decimal, found a number whose exponent is outside -1000 to 1000) Err(expected an integer, found a number)
  1.00: Ok(1.00) Err(expected an integer, found a number)
  1.5: Ok(1.5) Err(expected an integer, found a number)
  -1: Ok(-1) Err(expected UInt64, found a number outside it)
  18446744073709551616: Ok(18446744073709551616) Err(expected UInt64, found a number outside it)
  Ok(1.0)
  Err([1].[1]: expected an integer, found a boolean)
  $ diff run.txt built.txt

A quote, backslash or control byte at every position in a scanning block, in both keys
and values. Include escaped and literal non-ASCII, a short tail, and a malformed escape
after a long unescaped span. The encoder must leave DEL and all multibyte scalars intact.

  $ cat > spans.mori <<'MORI'
  > import std/json
  > type Row = { name: String, weight: Float, points: List[Float] } derive(Json, Eq)
  > for n in 0..=65 {
  >   let prefix = "a".repeat(n)
  >   for suffix in ["", "\"", "\\", "\n", "\u{0}", "\u{1f}", "\u{7f}", "森", "😀", "\\\""] {
  >     let s = "#{prefix}#{suffix}#{prefix}"
  >     let rows = [Row { name: s, weight: 1.25, points: [1.0, -0.5] }]
  >     let data = %{ s => rows }
  >     let text = json.encode(data)
  >     if json.decode[Map[String, List[Row]]](text) != Ok(data) { panic("round trip at #{n}") }
  >     print(text)
  >   }
  >   print("#{json.parse("\"#{prefix}\\u00e9\\ud834\\udd1e\"")}")
  >   print("#{json.parse("\"#{prefix}\\q\"")}")
  >   print("#{json.parse("\"#{prefix}")}")
  > }
  > MORI
  $ mori run spans.mori > run.txt
  $ mori build --check-leaks spans.mori && ./spans > built.txt
  $ diff run.txt built.txt
