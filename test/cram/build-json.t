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

For a flat record, the last occurrence of each decoded key wins, even when an
earlier value had the wrong type. Syntax errors anywhere in the input take
precedence over conversion errors. An integer -0 becomes 0.0, while -0.0 keeps
its sign.

  $ cat > flat.mori <<'MORI'
  > import std/json
  > type Flat = { id: Int, name: String, active: Bool, score: Float } derive(Json, Show)
  > for text in [
  >   "{\"id\":9007199254740993,\"name\":\"plain\",\"active\":false,\"score\":-0}",
  >   "{\"score\":-0.0,\"active\":false,\"name\":\"reordered\",\"id\":23}",
  >   "{\"score\":1.5,\"name\":\"drop me\",\"name\":\"last\",\"active\":true}",
  >   "{\"id\":9223372036854775807,\"name\":\"森\\n\\\"\",\"active\":true,\"score\":-2.5e-1}",
  >   " \n { \"score\": 3, \"active\": false, \"na\\u006de\": \"\\ud834\\udd1e\", \"id\": -9223372036854775808 }\t",
  >   "/* comment */ {name:false, ignored:[null,{id:2}], id:1, active:true, score:-0.0, name:\"last\"}",
  >   "{\"id\":2,\"name\":null,\"active\":true,\"score\":-0.0,\"na\\u006de\":\"last\"}",
  >   "{\"id\":1,\"name\":\"first\",\"active\":false,\"score\":2,\"name\":null}",
  >   "{\"score\":true,\"active\":0,\"name\":1,\"id\":2}",
  >   "{\"id\":0,\"name\":\"ok\",\"score\":true}",
  >   "{\"id\":1,\"name\":\"ok\",\"active\":1,\"score\":2}",
  >   "{\"id\":1,\"name\":\"ok\",\"active\":false,\"score\":null}",
  >   "{\"id\":1.0}",
  >   "{\"id\":9223372036854775808}",
  >   "{\"id\":-9223372036854775809}",
  >   "{\"id\":1,\"name\":\"ok\",\"active\":true,\"score\":1e+}",
  >   "{\"id\":1,\"name\":\"ok\",\"active\":true,\"score\":1}\n trailing",
  >   "{\"id\":false,\n \"ignored\":[1,]}",
  >   "{\"id\":1,\n \"name\":\"森\\q\"}",
  > ] {
  >   print("#{json.decode[Flat](text)}")
  > }
  > MORI
  $ mori run flat.mori > run.txt
  $ mori build --check-leaks flat.mori && ./flat > built.txt && cat built.txt
  Ok(Flat { id: 9007199254740993, name: "plain", active: false, score: 0.0 })
  Ok(Flat { id: 23, name: "reordered", active: false, score: -0.0 })
  Err(id: missing)
  Ok(Flat { id: 9223372036854775807, name: "森\n\"", active: true, score: -0.25 })
  Ok(Flat { id: -9223372036854775808, name: "𝄞", active: false, score: 3.0 })
  Ok(Flat { id: 1, name: "last", active: true, score: -0.0 })
  Ok(Flat { id: 2, name: "last", active: true, score: -0.0 })
  Err(name: expected a string, found null)
  Err(name: expected a string, found an integer)
  Err(active: missing)
  Err(active: expected a boolean, found an integer)
  Err(score: expected a number, found null)
  Err(id: expected an integer, found a number)
  Err(id: expected Int, found a number outside it)
  Err(id: expected Int, found a number outside it)
  Err(Line 1, bytes 43-46:
  Expected ',' or '}' but found 'e+}')
  Err(Line 2, bytes 1-9:
  Junk after end of JSON value: 'trailing')
  Err(Line 2, bytes 14-16:
  Invalid token ']}')
  Err(Line 2, bytes 13-16:
  Invalid escape sequence 'q"}')
  $ diff run.txt built.txt

A loop can use temporary storage for the line and decoded fields when only
scalars leave the iteration. A saved name needs its own reference. Include
invalid rows and strings on both sides of the temporary buffer sizes.

  $ cat > local.mori <<'MORI'
  > import std/json
  > type Item = { id: Int, name: String, ok: Bool, score: Float } derive(Json)
  > fn total(_ text: String) -> Int {
  >   var result = 0
  >   for line in text.lines() {
  >     let Ok(item) = json.decode[Item](line) else { continue }
  >     if item.ok && item.score > 0.0 {
  >       result += item.name.length() + item.id
  >     }
  >   }
  >   result
  > }
  > fn save(_ text: String) -> List[String] {
  >   var names: List[String] = []
  >   for line in text.lines() {
  >     let Ok(item) = json.decode[Item](line) else { continue }
  >     names.append(item.name)
  >   }
  >   names
  > }
  > let first = Item { id: 1, name: "森\n", ok: true, score: 1.25 }
  > let second = { ..first, id: 2, name: "🙂" }
  > let text = "#{json.encode(first)}\n{}\n#{json.encode(second)}"
  > print("#{total(text)} #{save(text)}")
  > for n in [0, 126, 127, 128, 129, 254, 255, 256, 257, 2048] {
  >   let row = json.encode({ ..first, name: "#{"a".repeat(n)}\n" })
  >   if total(row) != n + 2 { panic("length at #{n}") }
  > }
  > MORI
  $ mori run local.mori > run.txt
  $ mori build --check-leaks local.mori && ./local > built.txt && cat built.txt
  6 ["森\n", "🙂"]
  $ diff run.txt built.txt
  $ mori build --emit-c local.mori | grep -oE 'mori_(p_json_decode|json_decode_local)\('
  mori_json_decode_local(
  mori_p_json_decode(

Check the exact spelling of every escaped control byte. Force the output to
grow with six-byte escapes, then append multibyte text to the encoded string.

  $ cat > quote.mori <<'MORI'
  > import std/json
  > let bytes = (0..<32).fold(<<>>) { acc, i -> <<acc: bytes, i>> }
  > let Some(controls) = String.from_utf8(bytes) else { panic("invalid controls") }
  > print(json.encode(controls))
  > var text = json.encode("\u{1a}".repeat(257))
  > if text != "\"#{"\\u001a".repeat(257)}\"" { panic("wrong escapes") }
  > print("#{text.length()}")
  > text = "#{text}é森😀"
  > print("#{text.length()}")
  > let long = "x".repeat(65536)
  > let mixed = "#{long}森#{long}\n"
  > print("#{json.encode(long).length()} #{json.encode(mixed).length()}")
  > for data in [%{ "森" => ["x"] }, %{ "k" => ["😀", "x"] }] {
  >   let encoded = json.encode(data)
  >   print("#{encoded} #{encoded.length()}")
  > }
  > MORI
  $ mori run quote.mori > run.txt
  $ mori build --check-leaks quote.mori && ./quote > built.txt && cat built.txt
  "\u0000\u0001\u0002\u0003\u0004\u0005\u0006\u0007\b\t\n\u000b\f\r\u000e\u000f\u0010\u0011\u0012\u0013\u0014\u0015\u0016\u0017\u0018\u0019\u001a\u001b\u001c\u001d\u001e\u001f"
  1544
  1547
  65538 131077
  {"森":["x"]} 11
  {"k":["😀","x"]} 15
  $ diff run.txt built.txt

A generic encoder can use the same frame buffer for a short result each
time. Cross its 127-byte limit both before and during escaping, and keep
other encodings beyond the loop. Numbers still need boxing at the call.

  $ cat > local_encode.mori <<'MORI'
  > import std/json
  > fn same[T: Json](_ value: T, _ expected: String) -> Bool {
  >   let actual = json.encode(value)
  >   actual == expected && actual.length() == expected.length()
  > }
  > var saved: List[String] = []
  > for n in [0, 118, 119, 120, 124, 125, 126, 1] {
  >   let prefix = "x".repeat(n)
  >   let input = "#{prefix}\u{0}"
  >   let want = "\"#{prefix}\\u0000\""
  >   if !same(input, want) || json.decode[String](want) != Ok(input) { panic("escape at #{n}") }
  >   saved.append(json.encode("#{n}"))
  > }
  > if !same(["森", "😀"], "[\"森\",\"😀\"]") { panic("array") }
  > print("#{saved} #{json.decode[String]("42")}")
  > fn int_len(_ n: Int) -> Int { json.encode(n).length() }
  > fn float_ok(_ n: Float) -> Bool { json.encode(n) == "1.5" }
  > print("#{int_len(42)} #{int_len(9223372036854775807)} #{float_ok(1.5)}")
  > MORI
  $ mori run local_encode.mori > run.txt
  $ mori build --check-leaks local_encode.mori && ./local_encode > built.txt && cat built.txt
  ["\"0\"", "\"118\"", "\"119\"", "\"120\"", "\"124\"", "\"125\"", "\"126\"", "\"1\""] Err(expected a string, found an integer)
  2 19 true
  $ diff run.txt built.txt
  $ mori build --emit-c local_encode.mori | grep -oE 'mori_(p_json_encode|json_encode_local)\(' | sort -u
  mori_json_encode_local(
  mori_p_json_encode(

A quote, backslash or control byte at every position in a scanning block, in both keys
and values. Include escaped and literal non-ASCII, a short tail, and a malformed escape
after a long unescaped span. Compare the encoded bytes and Unicode scalar counts
for standalone strings and nested records.

  $ cat > spans.mori <<'MORI'
  > import std/json
  > type Row = { name: String, weight: Float, points: List[Float] } derive(Json, Eq)
  > type Entry = { id: Int, label: String, ok: Bool, note: String } derive(Json, Eq)
  > for n in 0..=65 {
  >   let prefix = "a".repeat(n)
  >   for suffix in ["", "\"", "\\", "\n", "\u{0}", "\u{1f}", "\u{7f}", "森", "😀", "\\\"", "\n森\\é"] {
  >     let s = "#{prefix}#{suffix}#{prefix}"
  >     let entry = Entry { id: n, label: s, ok: n % 2 == 0, note: "#{s}!" }
  >     if json.decode[Entry](json.encode(entry)) != Ok(entry) { panic("entry at #{n}") }
  >     let rows = [Row { name: s, weight: 1.25, points: [1.0, -0.5] }]
  >     let data = %{ s => rows }
  >     let text = json.encode(data)
  >     if json.decode[Map[String, List[Row]]](text) != Ok(data) { panic("round trip at #{n}") }
  >     let quoted = json.encode(s)
  >     print("#{quoted} #{quoted.length()} #{text} #{text.length()}")
  >   }
  >   print("#{json.parse("\"#{prefix}\\u00e9\\ud834\\udd1e\"")}")
  >   print("#{json.parse("\"#{prefix}\\q\"")}")
  >   print("#{json.parse("\"#{prefix}")}")
  > }
  > MORI
  $ mori run spans.mori > run.txt
  $ mori build --check-leaks spans.mori && ./spans > built.txt
  $ diff run.txt built.txt
