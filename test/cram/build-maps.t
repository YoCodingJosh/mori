Maps, built as run (M15). A map keeps its entries in insertion order, as the interpreter's
does. Setting a key it has keeps the key's place, and reinsertion goes last. Two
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

A String's remembered position can point into a different map, a removed prefix, a gap
or an entry that moved. Separately allocated equal keys can use the same entry. Keep
the old map alive through a write and share a long key with another process.

  $ cat > text-keys.mori <<'MORI'
  > fn key(_ i: Int) -> String { "key\u{0}森#{i}" }
  > let keys = (0..<128).map { i -> key(i) }
  > var a: Map[String, Int] = %{}
  > var b: Map[String, Int] = %{}
  > for i in 0..<128 { a[keys[i]] = i }
  > for i in 0..<128 { b[keys[127 - i]] = i }
  > for i in 0..<128 {
  >   if a[keys[i]] != i || b.get(keys[i]) != Some(127 - i) { panic("wrong map") }
  > }
  > let old = a
  > for i in 0..<128 {
  >   let k = key(i)
  >   a[k] = (a.get(k) ?? 0) + 1
  > }
  > print("#{old[keys[3]]} #{a[keys[3]]} #{a.keys() == keys}")
  > for i in [0, 2] {
  >   let k = keys[i]
  >   let value = a[k]
  >   a.remove(k)
  >   if a.get(k) != None { panic("deleted") }
  >   a[k] = value
  > }
  > let last = keys[127]
  > print("#{a[last]} #{a.keys().last() == Some(keys[2])}")
  > for i in 3..<120 { a.remove(keys[i]) }
  > a[last] = a[last] + 1
  > print("#{a.length()} #{a[last]} #{old[last]}")
  > actor Reader {
  >   on read(_ k: String, _ items: Map[String, String]) -> String {
  >     var copy = items
  >     copy[k] = "#{items[k]}!"
  >     copy[k]
  >   }
  > }
  > let reader = spawn Reader()
  > let long = "森".repeat(128)
  > var labels = %{long => key(1)}
  > let changed = reader.read(long, labels)
  > labels[long] = labels[long]
  > print("#{changed == "#{key(1)}!"} #{labels[long] == key(1)}")
  > MORI
  $ mori run text-keys.mori > run.txt
  $ mori build --check-leaks text-keys.mori && ./text-keys > built.txt && cat built.txt
  3 4 true
  128 true
  11 129 127
  true true
  $ diff run.txt built.txt

Repeated reads and writes of a dynamic string should only probe the table at insertion.

  $ cat > word.mori <<'MORI'
  > let key = "key-#{env.args[0]}"
  > var counts: Map[String, Int] = %{}
  > for i in 0..<1000 { counts[key] = (counts.get(key) ?? 0) + 1 }
  > print("#{counts[key]}")
  > MORI
  $ CFLAGS="$CFLAGS -DMORI_COUNT_PROBES" mori build --check-leaks word.mori && ./word Mori 2> probes.txt
  1000
  $ cat probes.txt
  probes: 1

Positions past the end of the 16-bit hint still use the full table. A key from
a small map can keep a hint pointing at a different entry in the large one.
Keep this large native fixture out of the interpreter's mutation corpus.

  $ cat > many-keys.mori <<'NATIVE'
  > let keys = (0..<65538).map { i -> "key-#{i}" }
  > var small: Map[String, Int] = %{}
  > var large: Map[String, Int] = %{}
  > small[keys[65536]] = 42
  > for i in 0..<keys.length() { large[keys[i]] = i }
  > for i in 65534..<keys.length() {
  >   let k = keys[i]
  >   large[k] = (large.get(k) ?? 0) + 1
  >   if large[k] != i + 1 { panic("wrong position") }
  > }
  > print("#{large.length()} #{large[keys[0]]} #{small[keys[65536]]}")
  > NATIVE
  $ mori build --check-leaks many-keys.mori && ./many-keys
  65538 0 42

Removing an entry leaves the others in order. These Int keys hash to the last slot of
the initial table, so the probe chain wraps around. After deleting the head, updating
the next key must look past the gap. Then share the map and delete from the middle.
Reinsertion goes at the end. A map with gaps is still a key.

Keep 128 live entries through many deletions and insertions, then remove every third
entry. Send the result to an actor and keep a snapshot while draining the original,
so both copying across heaps and copying on first write have to skip the gaps.

  $ cat > deletion.mori <<'MORI'
  > import std/json
  > var m = %{ 8 => "a", 16 => "b", 21 => "c", 29 => "d" }
  > let first = m.remove(8)
  > m[16] = "B"
  > let snapshot = m
  > let middle = m.remove(21)
  > let missing = m.remove(21)
  > m[8] = "A"
  > print("#{first} #{middle} #{missing} #{m[29]}")
  > print("#{snapshot} #{m.keys()} #{m.values()}")
  > print(json.encode(m))
  > let other = %{ 29 => "d", 21 => "c", 16 => "B" }
  > let table = %{ snapshot => 1 }
  > print("#{snapshot == other} #{table.get(other)}")
  > actor Reader {
  >   on inspect(_ items: Map[String, List[Int]]) -> List[(String, List[Int])] {
  >     if items["k2050"] != [2050] { panic("wrong value after send") }
  >     items.entries()
  >   }
  > }
  > var queue: Map[String, List[Int]] = %{}
  > for i in 0..<128 {
  >   queue["k#{i}"] = [i]
  > }
  > for i in 0..<2048 {
  >   let Some(old) = queue.remove("k#{i}") else { panic("missing entry") }
  >   if old != [i] { panic("wrong entry") }
  >   queue["k#{i + 128}"] = [i + 128]
  > }
  > for (k, v) in queue.entries() {
  >   if v[0] % 3 == 0 { queue.remove(k) }
  > }
  > let reader = spawn Reader()
  > let sent = reader.inspect(queue)
  > let expected = (2048..<2176).filter { it % 3 != 0 }.map { ("k#{it}", [it]) }
  > let saved = queue
  > for k in queue.keys() {
  >   queue.remove(k)
  > }
  > print("#{sent == expected} #{saved.entries() == expected} #{queue.length()}")
  > queue["new"] = [1]
  > print("#{queue} #{queue["new"]}")
  > MORI
  $ mori run deletion.mori > run.txt
  $ mori build --check-leaks deletion.mori && ./deletion > built.txt && cat built.txt
  Some("a") Some("c") None d
  {16: "B", 21: "c", 29: "d"} [16, 29, 8] ["B", "d", "A"]
  {"16":"B","29":"d","8":"A"}
  true Some(1)
  true true 0
  {"new": [1]} [1]
  $ diff run.txt built.txt

Consecutive Int keys can start below zero and cross it. Copy a map with a
missing first key and a hole to another heap. Its snapshot must still work
as a key after updates and reinsertion in a different order.

The endpoints of the tagged range are distinct, and an offset of 2^32 must
never wrap to the first entry. A key past the upper endpoint needs a block.
Drain a map, refill it at a different starting key, then compare compaction
of a consecutive suffix with compaction of a sparse sequence.

  $ cat > consecutive.mori <<'MORI'
  > actor Reader {
  >   on read(_ m: Map[Int, String]) -> String {
  >     "#{m.keys()} #{m[0]} #{m.get(-1)}"
  >   }
  > }
  > var m: Map[Int, String] = %{}
  > for i in 0..<6 { m[i - 3] = "v#{i}" }
  > m.remove(-3)
  > m.remove(-1)
  > let saved = m
  > let reader = spawn Reader()
  > print(reader.read(m))
  > m[0] = "new"
  > m[3] = "next"
  > m[-1] = "back"
  > m[-3] = "last"
  > print("#{m.keys()} #{m[0]} #{saved[0]}")
  > let backwards = %{2 => "v5", 1 => "v4", 0 => "v3", -2 => "v1"}
  > let table = %{saved => 42}
  > print("#{saved == backwards} #{table.get(backwards)}")
  > let lo = -4611686018427387904
  > let hi = 4611686018427387903
  > let low = %{lo => 1, lo + 1 => 2}
  > print("#{low[lo]} #{low.get(lo - 1)} #{low.get(lo + 4294967296)} #{low.get(hi)}")
  > var ends = %{hi - 1 => 1, hi => 2}
  > print("#{ends.get(lo)} #{ends.get(hi - 1 - 4294967296)} #{ends.get(hi + 1)}")
  > ends[lo] = 3
  > ends[hi + 1] = 4
  > print("#{ends[hi]} #{ends[lo]} #{ends[hi + 1]} #{ends.length()}")
  > var suffix = %{hi - 1 => 1, hi => 2}
  > suffix.remove(hi)
  > suffix.remove(hi - 1)
  > for i in 0..<96 { suffix[i - 96] = i }
  > for i in 0..<65 { suffix.remove(i - 96) }
  > suffix[0] = 96
  > print("#{suffix.length()} #{suffix.get(hi)} #{suffix[-31]} #{suffix[-1]} #{suffix[0]}")
  > var sparse: Map[Int, Int] = %{}
  > for i in 0..<96 { sparse[i] = i }
  > for i in 0..<96 {
  >   if i < 35 || i % 2 == 0 { sparse.remove(i) }
  > }
  > print("#{sparse.length()} #{sparse[35]} #{sparse.get(36)} #{sparse[37]} #{sparse[95]}")
  > sparse[36] = 100
  > print("#{sparse.keys().drop(29)} #{sparse[36]}")
  > MORI
  $ mori run consecutive.mori > run.txt
  $ mori build --check-leaks consecutive.mori && ./consecutive > built.txt && cat built.txt
  [-2, 0, 1, 2] v3 None
  [-2, 0, 1, 2, 3, -1, -3] new v3
  true Some(42)
  1 None None None
  None None None
  2 3 4 4
  32 None 65 95 96
  31 35 None 37 95
  [93, 95, 36] 100
  $ diff run.txt built.txt

Drain 5,000 consecutive keys at each end of the tagged range. After 2,516
deletions, the removed prefix outnumbers live entries by exactly 32. Keep
a snapshot there. Both misses must leave it alone. Removing the penultimate
key leaves an interior hole in the copy. An update keeps its position and
reinsertion goes last, even when a wide key follows.

  $ cat > drain.mori <<'MORI'
  > let lo = -4611686018427387904
  > let hi = 4611686018427387903
  > var edge = %{hi - 1 => 1, hi => 2}
  > let first = edge.remove(hi - 1) ?? 0
  > edge[hi + 1] = 3
  > edge[hi - 1] = 4
  > print("#{first} #{edge.keys() == [hi, hi + 1, hi - 1]} #{edge[hi + 1]}")
  > for base in [lo, hi - 4999] {
  >   var m: Map[Int, Int] = %{}
  >   for i in 0..<5000 { m[base + i] = i + 1 }
  >   for i in 0..<2516 {
  >     let old = m.remove(base + i) ?? 0
  >     if old != i + 1 { panic("wrong value at #{i}") }
  >   }
  >   let saved = m
  >   let miss = m.remove(base) ?? 0
  >   let beyond = if base == lo { lo - 1 } else { hi + 1 }
  >   let outside = m.remove(beyond) ?? 0
  >   let extreme = if base == lo { 9223372036854775807 } else { -9223372036854775808 }
  >   if m.remove(extreme) != None { panic("wide key wrapped") }
  >   let hole = m.remove(base + 4998) ?? 0
  >   let again = m.remove(base + 4998) ?? 0
  >   m[base + 2516] = -1
  >   m[base + 4998] = -2
  >   m[base] = -3
  >   m[beyond] = -4
  >   print("#{miss} #{outside} #{hole} #{again}")
  >   var order = (2516..<4998).map { base + it }
  >   for k in [base + 4999, base + 4998, base, beyond] { order.append(k) }
  >   print("#{m.keys() == order} #{m[base + 2516]} #{m[base + 4999]} #{m[beyond]}")
  >   for k in order {
  >     let old = m.remove(k) ?? 0
  >     if old == 0 { panic("missing key #{k}") }
  >   }
  >   print("#{m.length()} #{saved.entries() == (2516..<5000).map { (base + it, it + 1) }}")
  > }
  > MORI
  $ mori run drain.mori > run.txt
  $ mori build --release --check-leaks drain.mori && ./drain > built.txt && cat built.txt
  1 true 3
  0 0 4999 0
  true -1 5000 -4
  0 true
  0 0 4999 0
  true -1 5000 -4
  0 true
  $ diff run.txt built.txt

`remove` with `??` evaluates the default only on a miss, even for a stored None.
Keeping or discarding the Option must also leave the map updated.

  $ cat > removed.mori <<'MORI'
  > var ints = %{ 1 => 9223372036854775807 }
  > let wide = ints.remove(1) ?? ints[2]
  > let missing = ints.remove(1) ?? -1
  > print("#{wide} #{missing} #{ints.length()}")
  > var floats = %{ 1 => 1.25 }
  > print("#{floats.remove(1) ?? 0.0} #{floats.remove(1) ?? 0.0}")
  > var options: Map[Int, Int?] = %{ 1 => None, 2 => Some(3) }
  > let present = options.remove(1) ?? Some(4)
  > let absent = options.remove(1) ?? Some(4)
  > let saved = options.remove(2)
  > options[2] = Some(5)
  > options.remove(2)
  > print("#{present} #{absent} #{saved} #{options.length()}")
  > var names = %{ 1 => ["oak"] }
  > let held = names.remove(1)
  > var extracted = held ?? []
  > extracted[0] = "pine"
  > print("#{held} #{extracted}")
  > MORI
  $ mori run removed.mori > run.txt
  $ mori build --check-leaks removed.mori && ./removed > built.txt && cat built.txt
  9223372036854775807 -1 0
  1.25 0.0
  None Some(4) Some(Some(3)) 0
  Some(["oak"]) ["pine"]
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

What `remove` gives is held as its fields until something needs an Option (D0135), whatever the
map holds: sized integers, records, strings or Floats, in a map that is shared or not. The two
ways to go over a text's lines agree as well.

  $ cat > taken.mori <<'MORI'
  > type P = { x: Float, y: Float }
  > 
  > fn pull(_ m: Map[Int, UInt64], _ k: Int) -> (Map[Int, UInt64], Option[UInt64]) {
  >   var rest = m
  >   let got = rest.remove(k)
  >   (rest, got)
  > }
  > 
  > var bits: Map[Int, UInt64] = %{}
  > for i in 0..<100 { bits[i] = UInt64.from(i).wrapping_mul(UInt64.from(2654435761)) }
  > let kept = bits
  > var acc = UInt64.from(0)
  > for i in 0..<100 {
  >   if i % 3 == 0 {
  >     match bits.remove(i) {
  >       Some(b) -> { acc = acc.bit_xor(b) }
  >       None -> print("missing")
  >     }
  >   }
  > }
  > print("#{acc} #{bits.length()} #{kept.length()}")
  > let (rest, got) = pull(bits, 4)
  > print("#{got.show()} #{rest.length()} #{bits.length()}")
  > let (_, none) = pull(bits, 3)
  > print(none.show())
  > 
  > var points: Map[Int, P] = %{}
  > for i in 0..<50 { points[i] = P { x: i.to_float(), y: 0.5 } }
  > var sum = 0.0
  > for i in 0..<60 {
  >   let p = points.remove(i) ?? P { x: 1.0, y: 1.0 }
  >   sum = sum + p.x * p.y
  > }
  > print("#{sum} #{points.length()}")
  > 
  > var held: List[Option[String]] = []
  > var names = %{ "a" => "one", "b" => "two" }
  > held.append(names.remove("a"))
  > held.append(names.remove("a"))
  > print("#{held.show()} #{names.show()}")
  > 
  > var floats: Map[Int, Float] = %{ 1 => 1.5, 2 => 2.5 }
  > print("#{floats.remove(2).show()} #{floats.values().sorted_by { it }.show()}")
  > 
  > let total = "3\n4\n\n5\r\n".lines().filter { it.length() > 0 }.map { it.to_int() ?? 0 }.fold(0, { a, b -> a + b })
  > var walked = 0
  > for line in "3\n4\n\n5\r\n".lines() { walked += line.to_int() ?? 100 }
  > print("#{total} #{walked}")
  > MORI
  $ mori run taken.mori > run.txt
  $ mori build --check-leaks taken.mori && ./taken > built.txt
  $ cat built.txt
  93690009267 66 100
  Some(10617743044) 65 66
  None
  622.5 0
  [Some("one"), None] {"b": "two"}
  Some(2.5) [1.5]
  12 112
  $ diff run.txt built.txt
