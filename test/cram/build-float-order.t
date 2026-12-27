How Floats compare (D0173), the same in both tiers and on every processor.

  $ both() {
  >   mori run $1.mori > run.txt 2>&1
  >   mori build --check-leaks $1.mori && ./$1 > built.txt 2>&1
  >   diff run.txt built.txt && cat built.txt
  > }

The operators are IEEE 754's: `-0.0` and `0.0` are equal, and each is false when either side is a NaN,
whatever its sign. A generic function's are the same. `min`, `max` and sorting put every NaN last.

  $ cat > pairs.mori <<'MORI'
  > fn mark(holds: Bool, _ name: String) -> String { if holds { name } else { "" } }
  > fn plain(a: Float, b: Float) -> String {
  >   "#{mark(a < b, "<")}#{mark(a <= b, " <=")}#{mark(a > b, ">")}#{mark(a >= b, " >=")}#{mark(a == b, " ==")}"
  > }
  > fn generic[T: Ord + Eq](a: T, b: T) -> String {
  >   "#{mark(a < b, "<")}#{mark(a <= b, " <=")}#{mark(a > b, ">")}#{mark(a >= b, " >=")}#{mark(a == b, " ==")}"
  > }
  > fn least[T: Ord](a: T, b: T) -> T { min(a, b) }
  > fn most[T: Ord](a: T, b: T) -> T { max(a, b) }
  > let nan = 0.0 / 0.0
  > let inf = 1.0 / 0.0
  > let all = [-inf, -1.5, -0.0, 0.0, 1.5, inf, nan, -nan]
  > for a in all {
  >   let row = all.map { b -> plain(a, b) }
  >   print("#{a}: #{row.join("|")}")
  >   if !(row == all.map { b -> generic(a, b) }) { print("check 1 failed") }
  >   print("  #{all.map { b -> min(a, b) }} #{all.map { b -> max(a, b) }}")
  >   if !("#{all.map { b -> least(a, b) }}" == "#{all.map { b -> min(a, b) }}") { print("check 2 failed") }
  >   if !("#{all.map { b -> most(a, b) }}" == "#{all.map { b -> max(a, b) }}") { print("check 3 failed") }
  > }
  > if !(nan < 1.0) && !(nan >= 1.0) { print("neither") }
  > MORI
  $ both pairs
  -Infinity:  <= >= ==|< <=|< <=|< <=|< <=|< <=||
    [-Infinity, -Infinity, -Infinity, -Infinity, -Infinity, -Infinity, -Infinity, -Infinity] [-Infinity, -1.5, -0.0, 0.0, 1.5, Infinity, NaN, NaN]
  -1.5: > >=| <= >= ==|< <=|< <=|< <=|< <=||
    [-Infinity, -1.5, -1.5, -1.5, -1.5, -1.5, -1.5, -1.5] [-1.5, -1.5, -0.0, 0.0, 1.5, Infinity, NaN, NaN]
  -0.0: > >=|> >=| <= >= ==| <= >= ==|< <=|< <=||
    [-Infinity, -1.5, -0.0, -0.0, -0.0, -0.0, -0.0, -0.0] [-0.0, -0.0, -0.0, -0.0, 1.5, Infinity, NaN, NaN]
  0.0: > >=|> >=| <= >= ==| <= >= ==|< <=|< <=||
    [-Infinity, -1.5, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0] [0.0, 0.0, 0.0, 0.0, 1.5, Infinity, NaN, NaN]
  1.5: > >=|> >=|> >=|> >=| <= >= ==|< <=||
    [-Infinity, -1.5, -0.0, 0.0, 1.5, 1.5, 1.5, 1.5] [1.5, 1.5, 1.5, 1.5, 1.5, Infinity, NaN, NaN]
  Infinity: > >=|> >=|> >=|> >=|> >=| <= >= ==||
    [-Infinity, -1.5, -0.0, 0.0, 1.5, Infinity, Infinity, Infinity] [Infinity, Infinity, Infinity, Infinity, Infinity, Infinity, NaN, NaN]
  NaN: |||||||
    [-Infinity, -1.5, -0.0, 0.0, 1.5, Infinity, NaN, NaN] [NaN, NaN, NaN, NaN, NaN, NaN, NaN, NaN]
  NaN: |||||||
    [-Infinity, -1.5, -0.0, 0.0, 1.5, Infinity, NaN, NaN] [NaN, NaN, NaN, NaN, NaN, NaN, NaN, NaN]
  neither

A sort keeps `-0.0` and `0.0` in the order they came. Lists of Floats alone, long ones that sort by
their bytes, and keys beside other elements each have a way of their own.

  $ cat > sorts.mori <<'MORI'
  > import std/random.Random
  > type Row = { x: Float, n: Int } derive(Show, Eq, Ord)
  > type Size =
  >   | Known(Float)
  >   | Unknown
  >   derive(Show, Eq, Ord)
  > let nan = 0.0 / 0.0
  > let few = [nan, 0.0, -1.0, -0.0, -nan, 2.0, 0.0, -0.0]
  > print("#{few.sorted()} #{few.max()} #{few.min()} #{few.take(1).max()}")
  > let rows = few.enumerate().map { (n, x) -> Row { x, n } }
  > print("#{rows.sorted_by { it.x }.map { it.n }} #{rows.sorted_by { (it.x, -it.n) }.map { it.n }}")
  > print("#{rows.sorted().map { it.n }} #{rows.max()}")
  > print("#{few.map(Known).appended(Unknown).sorted()}")
  > print("#{[[nan], [1.0, 2.0], [-nan, 1.0], [1.0]].sorted()}")
  > print("#{(nan, 1) < (-nan, 2)} #{(-0.0, 2) < (0.0, 1)} #{(1.0, 1) < (nan, 0)} #{[nan] <= [nan]} #{[nan] == [nan]}")
  > // Long lists, and one in order but for its end.
  > let rng = Random.seeded(5)
  > for size in [40, 100, 5000] {
  >   let xs = (0..<size).map { _ -> rng.pick([0.0, -0.0, nan, -nan, 1.0, -1.0, rng.float()]) ?? 0.0 }
  >   let tagged = xs.enumerate().map({ (n, x) -> Row { x, n } }).sorted_by { it.x }
  >   let sorted = xs.sorted()
  >   if !("#{sorted}" == "#{tagged.map { it.x }}") { print("check 4 failed") }
  >   if !((1..<size).all_in_order(sorted)) { print("check 5 failed") }
  >   if !("#{sorted.appended(-0.0).sorted().filter { it == 0.0 }}" == "#{sorted.filter({ it == 0.0 }).appended(-0.0)}") { print("check 6 failed") }
  >   print("#{size}: #{sorted.count { it == 0.0 }} zeros, #{sorted.count { it != it }} NaNs")
  > }
  > extend Range {
  >   fn all_in_order(self, _ xs: List[Float]) -> Bool { self.to_list().all({ !(xs[it] < xs[it - 1]) }) }
  > }
  > MORI
  $ both sorts
  [-1.0, 0.0, -0.0, 0.0, -0.0, 2.0, NaN, NaN] Some(NaN) Some(-1.0) Some(NaN)
  [2, 1, 3, 6, 7, 5, 0, 4] [2, 7, 6, 3, 1, 5, 4, 0]
  [2, 1, 3, 6, 7, 5, 0, 4] Some(Row { x: NaN, n: 4 })
  [Known(-1.0), Known(0.0), Known(-0.0), Known(0.0), Known(-0.0), Known(2.0), Known(NaN), Known(NaN), Unknown]
  [[1.0], [1.0, 2.0], [NaN], [NaN, 1.0]]
  true false true true false
  40: 7 zeros, 14 NaNs
  100: 23 zeros, 31 NaNs
  5000: 1355 zeros, 1426 NaNs

In a map every NaN is one key, and so are `-0.0` and `0.0`.

  $ cat > keys.mori <<'MORI'
  > let nan = 0.0 / 0.0
  > var m = %{ nan => 1, 0.0 => 2 }
  > m[-nan] = 3
  > m[-0.0] = 4
  > m[inf_minus_inf()] = m[nan] + 2
  > print("#{m} #{m.get(nan)} #{m.length()}")
  > var pairs = %{ (nan, "a") => 1 }
  > pairs[(-nan, "a")] = 2
  > print("#{pairs} #{%{ nan => 1 } == %{ -nan => 1 }} #{[nan, 1.0, -nan].group_by({ it }).length()}")
  > fn inf_minus_inf() -> Float { 1.0 / 0.0 - 1.0 / 0.0 }
  > MORI
  $ both keys
  {NaN: 5, -0.0: 4} Some(5) 2
  {(NaN, "a"): 2} true 2
