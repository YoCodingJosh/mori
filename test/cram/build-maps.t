Maps, built as run (M15). A map keeps its entries in insertion order, as the interpreter's
does; setting a key it has keeps the key's place, and removing one closes the gap. Two
keys are one when the interpreter's key order says so: `0.0` and `-0.0` are one key, and a
map or a tuple can be a key. A map nothing else holds is changed in place; `before` still
sees the map as it was. A missing key crashes as `mori run` does.

  $ cat > maps.mori <<'MORI'
  > var stock = %{"apple" => 3, "pear" => 0, "fig" => 12}
  > stock["kiwi"] = 7
  > stock["apple"] = 4
  > print("#{stock} #{stock.length()} #{stock["fig"]} #{stock.get("plum")} #{stock.get("pear")}")
  > print("#{stock.keys()} #{stock.values()} #{stock.entries()}")
  > let before = stock
  > let gone = stock.remove("pear")
  > let none = stock.remove("plum")
  > print("#{gone} #{none} #{stock} #{before}")
  > for (name, count) in stock.entries() {
  >   print("#{name}=#{count}")
  > }
  > let empty: Map[String, Int] = %{}
  > for (name, _) in empty.entries() {
  >   print(name)
  > }
  > print("#{empty} #{empty.length()} #{empty == %{}} #{stock == before} #{stock == %{"fig" => 12, "apple" => 4, "kiwi" => 7}}")
  > let by_len = ["pear", "fig", "apple", "kiwi", "plum", "banana"].group_by { it.length() }
  > print("#{by_len}")
  > let pairs = Map.from_list([(1, "one"), (2, "two"), (1, "uno")])
  > print("#{pairs} #{pairs[1]}")
  > var floats = %{0.0 => "zero"}
  > floats[-0.0] = "negative zero"
  > print("#{floats} #{floats.length()}")
  > var nested = %{(1, "a") => [1, 2], (2, "b") => []}
  > nested[(1, "a")] = [3]
  > print("#{nested} #{nested.get((2, "b"))}")
  > var big: Map[Int, Int] = %{}
  > for i in 0..<1000 {
  >   big[i * 7 % 1000] = i
  > }
  > var sum = 0
  > for (k, v) in big.entries() {
  >   sum += k * v
  > }
  > print("#{big.length()} #{sum} #{big[999]}")
  > print("#{stock["plum"]}")
  > MORI
  $ mori run maps.mori > run.txt 2>&1
  [101]
  $ mori build --check-leaks maps.mori && ./maps > built.txt 2>&1
  [101]
  $ cat built.txt
  {"apple": 4, "pear": 0, "fig": 12, "kiwi": 7} 4 12 None Some(0)
  ["apple", "pear", "fig", "kiwi"] [4, 0, 12, 7] [("apple", 4), ("pear", 0), ("fig", 12), ("kiwi", 7)]
  Some(0) None {"apple": 4, "fig": 12, "kiwi": 7} {"apple": 4, "pear": 0, "fig": 12, "kiwi": 7}
  apple=4
  fig=12
  kiwi=7
  {} 0 true false true
  {4: ["pear", "kiwi", "plum"], 3: ["fig"], 5: ["apple"], 6: ["banana"]}
  {1: "uno", 2: "two"} uno
  {-0.0: "negative zero"} 1
  {(1, "a"): [3], (2, "b"): []} Some([])
  1000 261762500 857
  crash: key "plum" is not in the map
    at maps.mori:37:10
  $ diff run.txt built.txt

Two maps are equal when they hold the same entries, in any order, so a map is found again
as a key by another map with its entries.

  $ cat > keys.mori <<'MORI'
  > let a = %{2 => "b", 1 => "a"}
  > let b = %{1 => "a", 2 => "b"}
  > let c = %{1 => "a", 3 => "c"}
  > print("#{a == b} #{a != c}")
  > var sets = %{a => 1}
  > sets[b] = 2
  > sets[c] = 3
  > print("#{sets} #{sets[%{1 => "a", 3 => "c"}]}")
  > var descending: Map[Int, Int] = %{}
  > var ascending: Map[Int, Int] = %{}
  > for i in 0..<512 {
  >   descending[512 - i] = i
  >   ascending[i + 1] = 511 - i
  > }
  > let table = %{descending => 1}
  > print("#{table.get(ascending)} #{descending.keys().take(2)}")
  > MORI
  $ mori run keys.mori > run.txt 2>&1
  $ mori build --check-leaks keys.mori && ./keys > built.txt 2>&1 && cat built.txt
  true true
  {{1: "a", 2: "b"}: 2, {1: "a", 3: "c"}: 3} 3
  Some(1) [512, 511]
  $ diff run.txt built.txt

Keys compare by value. An equal replacement keeps its position and supplies the
new key as well as the new value, including when grouping a list. Hashing an empty
exclusive range never subtracts from the smallest Int.

  $ cat > groups.mori <<'MORI'
  > let lo = -9223372036854775807 - 1
  > let keys = %{(lo..<lo) => "empty", (1..=3) => "three"}
  > print("#{keys[0..<0]} #{keys[1..<4]}")
  > print("#{[1.0d, 3.0d, 1.00d].group_by { it }}")
  > print("#{[1..<3, 1..=2].group_by { it }.keys()}")
  > MORI
  $ mori run groups.mori > run.txt
  $ mori build --check-leaks groups.mori && ./groups > built.txt && cat built.txt
  empty three
  {1.00: [1.0, 1.00], 3.0: [3.0]}
  [1..=2]
  $ diff run.txt built.txt

A missing compound key crashes at the lookup without needing a Show implementation.

  $ cat > missing.mori <<'MORI'
  > let m = %{(1, 2) => "ok"}
  > print(m[(2, 1)])
  > MORI
  $ mori run missing.mori
  crash: key is not in the map
    at missing.mori:2:7
  [101]
  $ mori build --check-leaks missing.mori && ./missing
  crash: key is not in the map
    at missing.mori:2:7
  [101]

`sorted_by` keeps the order of equal keys, with small Ints as keys and with others, on
lists shorter and longer than the runs it sorts by insertion.

  $ cat > sorting.mori <<'MORI'
  > let pairs = (0..<100).map { i -> (i, (i * 37 + 11) % 16) }
  > fn ordered(xs: List[(Int, Int)]) -> Bool {
  >   xs.zip(xs.drop(1)).all { (a, b) ->
  >     let (i, x) = a
  >     let (j, y) = b
  >     x < y || (x == y && i < j)
  >   }
  > }
  > for n in [0, 1, 2, 7, 8, 9, 15, 16, 17, 18, 33, 100] {
  >   let some = pairs.take(n)
  >   let by_int = some.sorted_by { (_, x) -> x }
  >   let by_text = some.sorted_by { (_, x) -> "#{100 + x}" }
  >   let by_pair = some.reversed().sorted_by { (i, x) -> (x, i) }
  >   let again = by_int.sorted_by { (_, x) -> x }
  >   print("#{n} #{ordered(by_int)} #{by_int == by_text} #{by_int == by_pair} #{by_int == again}")
  > }
  > let wide = [3, 9223372036854775807, -1, -9223372036854775807, 0, 4611686018427387904, 3]
  > print("#{wide.sorted_by { it }}")
  > print("#{wide.sorted_by { -it }}")
  > MORI
  $ mori run sorting.mori > run.txt
  $ mori build --check-leaks sorting.mori && ./sorting > built.txt
  $ cat built.txt
  0 true true true true
  1 true true true true
  2 true true true true
  7 true true true true
  8 true true true true
  9 true true true true
  15 true true true true
  16 true true true true
  17 true true true true
  18 true true true true
  33 true true true true
  100 true true true true
  [-9223372036854775807, -1, 0, 3, 3, 4611686018427387904, 9223372036854775807]
  [9223372036854775807, 4611686018427387904, 3, 3, 0, -1, -9223372036854775807]
  $ diff run.txt built.txt
