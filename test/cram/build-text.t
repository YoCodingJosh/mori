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
