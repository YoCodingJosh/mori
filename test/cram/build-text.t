The prelude's text, byte and list primitives, built as run (M15). Each binary is built with
--check-leaks, so it exits with 102 if any block outlives the program, and CI runs this file
again with AddressSanitizer and UBSan in $CFLAGS.

Strings count and cut in Unicode scalar values, and trim as the interpreter does: `trim`
takes a form feed as space, as OCaml's String.trim does, and `trim_end` does not. Bytes show
as the literal that builds them (D0082), a tuple as its elements' `debug`, and `dbg` writes to
standard error.

  $ cat > text.mori <<'MORI'
  > let s = "  Héllo, wörld \t\n"
  > print("[#{s.trim()}] [#{s.trim_end()}] [#{"\u{c}x\u{c}".trim().length()}]")
  > print("#{"MiXed".lower()} #{"MiXed".upper()} #{"émile".capitalized()} #{"zed".capitalized()}")
  > print("#{"héllo".take(2)} #{"héllo".take(0)} #{"héllo".take(99)} #{"héllo".drop_last(2)} #{"héllo".drop_last(9)}|")
  > print("#{"abc".starts_with("ab")} #{"abc".ends_with("bc")} #{"abc".ends_with("abcd")} #{"".starts_with("")}")
  > print("#{"ab".repeat(3)}|#{"ab".repeat(0)}|#{"ab".repeat(-2)}|")
  > print("#{"a,b,,c".split(",")} #{"héj".split("")} #{"".split(",")} #{"aaa".split("aa")}")
  > print("#{"a-b-c".replace("-", with: "+")} #{"aaa".replace("aa", with: "b")} #{"abc".replace("", with: "x")}")
  > print("#{"one\r\ntwo\n\nthree\n".lines()} #{"".lines()} #{"x\n\r".lines()}")
  > print("#{"3.25".to_float()} #{"-1e3".to_float()} #{"1e".to_float()} #{"abc".to_float()} #{"".to_float()} #{".5".to_float()}")
  > let raw = "héllo".to_utf8()
  > print("#{String.from_utf8(raw)} #{String.from_utf8(Bytes.from_hex("ff") ?? raw)}")
  > print("#{raw.length()} #{raw.take(2)} #{raw.to_hex()} #{Bytes.from_hex("0A ff") ?? raw} #{Bytes.from_hex("0g")}")
  > let t = (1, "two", 3.5)
  > print("#{t} #{(true, [1, 2])} #{()}")
  > let n: Int16 = 300
  > let u: UInt8 = 250
  > let w: UInt64 = 18446744073709551615
  > let i: Int64 = 9223372036854775807
  > print("#{n.to_float()} #{u.wrapping_add(10)} #{w.to_float()} #{i.wrapping_add(1)} #{(-n).to_float()}")
  > let x = dbg(6 * 7)
  > print("#{x}")
  > MORI
  $ mori run text.mori > run.txt 2>&1
  $ mori build --check-leaks text.mori && ./text > built.txt 2>&1 && cat built.txt
  [Héllo, wörld] [  Héllo, wörld] [1]
  mixed MIXED émile Zed
  hé  héllo hél |
  true true false true
  ababab|||
  ["a", "b", "", "c"] ["h", "é", "j"] [""] ["", "a"]
  a+b+c ba abc
  ["one", "two", "", "three"] [] ["x"]
  Some(3.25) Some(-1000.0) None None None Some(0.5)
  Some("héllo") None
  6 <<104, 195>> 68c3a96c6c6f <<10, 255>> None
  (1, "two", 3.5) (true, [1, 2]) ()
  300.0 4 1.8446744073709552e+19 -9223372036854775808 -300.0
  [text.mori:21] 6 * 7 = 42
  42
  $ diff run.txt built.txt

Search past NULs, skip overlapping separators and keep empty fields. A replacement with
no match can share the input until one of them grows. Try every alignment of a UTF-8
sequence after an ASCII prefix. Check lowercase hex for every prefix of the byte
range, then grow unique and shared hex strings with Unicode text.

  $ cat > scans.mori <<'MORI'
  > let s = "a\u{0}b\u{0}\u{0}森\u{0}"
  > print("#{s.split("\u{0}")} #{s.replace("\u{0}", with: "→")}")
  > let pair = "aababaaba"
  > print("#{pair.split("aba")} #{pair.replace("aba", with: "x")}")
  > print("#{"森森森".split("森森")} #{"zzzz".replace("zz", with: "") == ""}")
  > var copy = s.replace("missing", with: "!")
  > copy = "#{copy}!"
  > print("#{s.split("longer than input")} #{copy.length()}")
  > print("#{stdin.lines().to_list()} #{stdin.read_all().lines()}")
  > for n in 0..=65 {
  >   let prefix = "a".repeat(n)
  >   let bytes = prefix.to_utf8()
  >   let mixed = "#{prefix}é森😀"
  >   if String.from_utf8(bytes) != Some(prefix) || String.from_utf8(mixed.to_utf8()) != Some(mixed) {
  >     print("valid UTF-8 rejected at #{n}")
  >   }
  >   for bad in [<<0x80>>, <<0xC0, 0x80>>, <<0xC2, 0>>, <<0xE0, 0x80, 0x80>>,
  >               <<0xED, 0xA0, 0x80>>, <<0xF4, 0x90, 0x80, 0x80>>, <<0xF0, 0x90, 0x80>>] {
  >     if String.from_utf8(<<bytes: bytes, bad: bytes>>) != None { print("accepted #{bad} at #{n}") }
  >     if String.from_utf8(<<bytes: bytes, bad: bytes, bytes: bytes>>) != None {
  >       print("accepted embedded #{bad} at #{n}")
  >     }
  >   }
  > }
  > let all = (0..<256).fold(<<>>) { acc, i -> <<acc: bytes, i>> }
  > let digits = "0123456789abcdef".chars()
  > let expected = digits.map { hi -> digits.map { lo -> "#{hi}#{lo}" }.join("") }.join("")
  > for n in 0..=256 {
  >   let hex = all.take(n).to_hex()
  >   if hex != expected.take(2 * n) || hex.length() != 2 * n { print("wrong hex at #{n}") }
  > }
  > print("#{Bytes.from_hex(all.to_hex()) == Some(all)}")
  > var grown = <<0xAB, 0x00>>.to_hex()
  > grown = "#{grown}é森😀"
  > let kept = <<0xFF>>.to_hex()
  > let joined = "#{kept}#{grown}"
  > print("#{grown} #{grown.length()} #{joined} #{joined.length()} #{kept} #{kept.length()}")
  > let by_hex = %{kept => all.to_hex()}
  > print("#{by_hex["ff"].length()} #{by_hex["ff"] == expected}")
  > MORI
  $ printf 'one\r\n\nx\000y\n\r' > input
  $ mori run scans.mori < input > run.txt
  $ mori build --check-leaks scans.mori && ./scans < input > built.txt
  $ diff run.txt built.txt
  $ cat built.txt
  ["a", "b", "", "森", ""] a→b→→森→
  ["a", "ba", ""] axbax
  ["", "森"] true
  ["a\u{0}b\u{0}\u{0}森\u{0}"] 8
  ["one", "", "x\u{0}y"] []
  true
  ab00é森😀 7 ffab00é森😀 9 ff 2
  512 true

Joining a temporary singleton keeps its string alive. Reuse the separator
and parts after joining, including empty fields at both ends and in the middle.

  $ cat > join.mori <<'MORI'
  > let empty: List[String] = []
  > let sep = "\u{0}😀".repeat(2)
  > let word = ["é\u{0}森".repeat(2)].join(sep)
  > let parts = ["", word, "", word, ""]
  > let joined = parts.join(sep)
  > let bytes = joined.to_utf8()
  > print("#{empty.join(sep).length()} #{word.to_utf8().to_hex()} #{joined.length()} #{bytes.length()}")
  > print("#{String.from_utf8(bytes) == Some(joined)} #{joined.split(sep) == parts} #{parts.join("") == word.repeat(2)}")
  > MORI
  $ mori run join.mori > run.txt
  $ mori build --check-leaks join.mori && ./join > built.txt && cat built.txt
  0 c3a900e6a3aec3a900e6a3ae 28 64
  true true true
  $ diff run.txt built.txt

Read the UTF-8 bytes of a join on both sides of the frame buffer limit.
Preserve other joined bytes beyond the loop, including the embedded zero.

  $ cat > join_bytes.mori <<'MORI'
  > var kept: List[Bytes] = []
  > for n in [0, 1, 2, 3, 4, 5, 6, 7, 8, 123, 124, 125, 126, 127, 128, 1024, 1] {
  >   let parts = ["x".repeat(n), "é"]
  >   let bytes = parts.join("\u{0}").to_utf8()
  >   var sum = 0
  >   for b in bytes.to_list() { sum += b.to_int() }
  >   if sum != n * 120 + 364 || bytes.length() != n + 3 { panic("bad join at #{n}") }
  >   kept.append(parts.join("\u{0}").to_utf8())
  > }
  > print("#{kept.map { it.length() }} #{kept[1].to_hex()}")
  > MORI
  $ mori run join_bytes.mori > expected
  $ mori build --check-leaks join_bytes.mori && ./join_bytes > actual
  $ diff expected actual
  $ mori build --emit-c join_bytes.mori | grep -oE 'mori_(list_join_local|p_list_join|p_string_to_utf8|p_bytes_to_list)\('
  mori_list_join_local(
  mori_p_list_join(
  mori_p_string_to_utf8(

Hex used only for length and comparison can use temporary storage. Cross the
64-byte input boundary in both directions and keep other results past the loop.

  $ cat > local_hex.mori <<'MORI'
  > var saved: List[String] = []
  > for n in [0, 63, 64, 65, 1] {
  >   let hex = "z".repeat(n).to_utf8().to_hex()
  >   if hex.length() == 2 * n && hex == "7a".repeat(n) { saved.append(<<n>>.to_hex()) }
  > }
  > print("#{saved}")
  > MORI
  $ mori run local_hex.mori > run.txt
  $ mori build --check-leaks local_hex.mori && ./local_hex > built.txt && cat built.txt
  ["00", "3f", "40", "41", "01"]
  $ diff run.txt built.txt
  $ mori build --emit-c local_hex.mori | grep -oE 'mori_(p_bytes_to_hex|bytes_to_hex_local)\('
  mori_bytes_to_hex_local(
  mori_p_bytes_to_hex(

A fast loop can compare strings by a function that assumes their addresses
identify unchanging bytes. Keep its changing operand out of the frame buffer.

  $ cat > indexed_hex.mori <<'MORI'
  > let inputs = [<<1>>, <<2>>, <<1>>, <<3>>, <<1>>]
  > var matches = 0
  > for i in 0..<inputs.length() {
  >   let text: String = inputs[i].to_hex()
  >   let target: String = "01"
  >   if text == target { matches += 1 }
  > }
  > print("#{matches}")
  > MORI
  $ mori build --release indexed_hex.mori && ./indexed_hex
  3
  $ mori build --emit-c indexed_hex.mori | grep -oE 'mori_(strings_equal_in_loop|bytes_to_hex_local)\('
  mori_strings_equal_in_loop(

Iterating directly over `lines()` keeps empty lines between separators and drops
a final empty line after stripping CR. Reassigning the source cannot change the
remaining lines, and a closure can keep its own line after the loop ends.

  $ cat > lines.mori <<'MORI'
  > for text in ["", "\n", "\r\n", "\r", "a\r", "b\n\r", "\n\n", "é\u{0}森\r\n\n😀\rx\n"] {
  >   var lines: List[String] = []
  >   for line in text.lines() { lines.append(line) }
  >   print("#{lines}")
  > }
  > var source = "one:skip:two:stop:three".replace(":", with: "\n")
  > var kept: List[() -> String] = []
  > for line in source.lines() {
  >   source = line
  >   continue if line == "skip"
  >   break if line == "stop"
  >   kept.append({ line })
  > }
  > print("#{kept.map { it() }} #{source}")
  > MORI
  $ mori run lines.mori > run.txt
  $ mori build --check-leaks lines.mori && ./lines > built.txt && cat built.txt
  []
  [""]
  [""]
  []
  ["a"]
  ["b"]
  ["", ""]
  ["é\u{0}森", "", "😀\rx"]
  ["one", "two"] stop
  $ diff run.txt built.txt

A list's methods give lists of their own, and `remove(at:)` changes a list nothing else holds
in place. Sorting is stable, and `max` and `min` keep the first of equal elements. An index
outside the list crashes where `mori run` crashes.

  $ cat > lists.mori <<'MORI'
  > let xs = [5, 3, 8, 1, 9, 2]
  > let words = ["pear", "fig", "apple", "kiwi", "banana"]
  > print("#{xs.take(2)} #{xs.take(-1)} #{xs.take(99)} #{xs.drop(4)} #{xs.drop_last(4)} #{xs.reversed()}")
  > print("#{xs.last()} #{[0].drop(1).last()} #{xs.appended(7)} #{xs}")
  > print("#{xs.filter { it > 4 }} #{words.filter_map { if it.length() > 3 { Some(it.upper()) } else { None } }}")
  > print("#{xs.find { it > 5 }} #{xs.find { it > 50 }} #{xs.all { it > 0 }} #{xs.any { it > 8 }} #{xs.any { it > 9 }}")
  > print("#{xs.zip(words)} #{words.contains("fig")} #{words.contains("plum")} #{xs.max()} #{xs.min()} #{words.max()}")
  > print("#{[[1, 2], [], [3]].flatten()} #{words.sorted_by { it.length() }} #{xs.sorted_by { -it }}")
  > var ys = words
  > let gone = ys.remove(at: 1)
  > print("#{gone} #{ys} #{words}")
  > var zs = [10, 20, 30]
  > let first = zs.remove(at: 0)
  > print("#{first} #{zs}")
  > print("#{(1..=10).filter { it % 3 == 0 }} #{(1..<5).fold(0) { a, b -> a + b }} #{(3..<6).to_list()} #{(5..<5).to_list()}")
  > let pairs = [(2, "b"), (1, "z"), (2, "a"), (1, "y")]
  > print("#{pairs.sorted_by { (k, _) -> k }}")
  > print("#{zs.remove(at: 5)}")
  > MORI
  $ mori run lists.mori > run.txt 2>&1
  [101]
  $ mori build --check-leaks lists.mori && ./lists > built.txt 2>&1
  [101]
  $ cat built.txt
  [5, 3] [] [5, 3, 8, 1, 9, 2] [9, 2] [5, 3] [2, 9, 1, 8, 3, 5]
  Some(2) None [5, 3, 8, 1, 9, 2, 7] [5, 3, 8, 1, 9, 2]
  [5, 8, 9] ["PEAR", "APPLE", "KIWI", "BANANA"]
  Some(8) None true true false
  [(5, "pear"), (3, "fig"), (8, "apple"), (1, "kiwi"), (9, "banana")] true false Some(9) Some(1) Some("pear")
  [1, 2, 3] ["fig", "pear", "kiwi", "apple", "banana"] [9, 8, 5, 3, 2, 1]
  fig ["pear", "apple", "kiwi", "banana"] ["pear", "fig", "apple", "kiwi", "banana"]
  10 [20, 30]
  [3, 6, 9] 10 [3, 4, 5] []
  [(1, "z"), (1, "y"), (2, "b"), (2, "a")]
  crash: index 5 is out of bounds for a list of length 2
    at lists.mori:18:10
  $ diff run.txt built.txt

The smallest and largest tagged Ints order by their signed words, even through generic
code. Writing a wider Int invalidates that shortcut. Floats keep their own order and
equal Decimals keep the first spelling.

  $ cat > limits.mori <<'MORI'
  > fn limits[T: Ord](xs: List[T]) -> (T?, T?) { (xs.min(), xs.max()) }
  > let empty: List[Int] = []
  > print("#{limits(empty)} #{limits([42])} #{limits([2, -3, -3, 2])}")
  > var xs = (0..<33).map { it - 16 }
  > xs[2] = -4611686018427387904
  > xs[32] = 4611686018427387903
  > print("#{limits(xs)}")
  > let saved = xs
  > xs[3] = -9223372036854775808
  > xs[10] = 9223372036854775807
  > print("#{limits(xs)} #{limits(saved)}")
  > print("#{limits([0.0, -0.0])} #{limits([3d, 3.00d])} #{limits([true, false])}")
  > MORI
  $ mori run limits.mori > run.txt
  $ mori build --check-leaks limits.mori && ./limits > built.txt && cat built.txt
  (None, None) (Some(42), Some(42)) (Some(-3), Some(2))
  (Some(-4611686018427387904), Some(4611686018427387903))
  (Some(-9223372036854775808), Some(9223372036854775807)) (Some(-4611686018427387904), Some(4611686018427387903))
  (Some(0.0), Some(0.0)) (Some(3), Some(3)) (Some(false), Some(true))
  $ diff run.txt built.txt

Joining to a string that nothing else holds grows it in place (D0124). A copy taken before
keeps its text, as do a string joined to itself, one in a list or a map, and one sent to an
actor, whose copy has none of the sender's spare room.

  $ cat > grow.mori <<'MORI'
  > actor Keeper {
  >   state text: String = ""
  >   on add(_ more: String) { text = "#{text}#{more}" }
  >   on text() -> String { text }
  > }
  > var s = ""
  > for i in 0..<40 { s = "#{s}#{i}," }
  > let snapshot = s
  > s = "#{s}end"
  > let twice = "#{s}#{s}"
  > print("#{snapshot}\n#{s}\n#{twice.length()}")
  > let keeper = spawn Keeper()
  > for i in 0..<12 {
  >   s = "#{s}é#{i}"
  >   keeper.add(s)
  >   s = "#{s}!"
  > }
  > let kept = keeper.text()
  > print("#{kept.length()} #{"#{kept}?".length()} #{s}")
  > fn wrap(s: String, times n: Int) -> String { if n == 0 { s } else { wrap("#{s}<#{s.length()}>", times: n - 1) } }
  > let words = ["a", "b"]
  > print("#{words.map { wrap(it, times: 3) }} #{words} #{"#{words[0]}#{words[1]}#{words[0]}"}")
  > var parts = ["x"]
  > for i in 0..<5 { parts[0] = "#{parts[0]}#{i}" }
  > let m = %{s => 1}
  > s = "#{s}more"
  > print("#{parts} #{m.get(s)} #{m.keys().map { it.length() }} #{s.length()}")
  > MORI
  $ mori run grow.mori > run.txt
  $ mori build --check-leaks grow.mori && ./grow > built.txt
  $ cat built.txt
  0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31,32,33,34,35,36,37,38,39,
  0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31,32,33,34,35,36,37,38,39,end
  226
  1581 1582 0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31,32,33,34,35,36,37,38,39,endé0!é1!é2!é3!é4!é5!é6!é7!é8!é9!é10!é11!
  ["a<1><4><7>", "b<1><4><7>"] ["a", "b"] aba
  ["x01234"] None [151] 155
  $ diff run.txt built.txt
