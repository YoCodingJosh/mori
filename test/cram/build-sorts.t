A list is sorted by numbers that stand for its keys (D0137): short lists by merging, those of 64
or more by the numbers' bytes, and keys that share a number by the keys themselves. Each kind of
key is checked here against `<`, equal keys keep their order, and the interpreter agrees.

  $ cat > sorts.mori <<'MORI'
  > type P = { name: String, x: Float, n: Int } derive(Show)
  > type Level =
  >   | Low
  >   | Mid
  >   | High
  >   derive(Show, Eq, Ord)
  > type Tag =
  >   | None1
  >   | One(Int)
  >   | Two(String)
  >   derive(Show, Eq, Ord)
  > type Key = { x: Float, s: String } derive(Show, Eq, Ord)
  > 
  > fn mix(_ n: Int) -> Int {
  >   let a = n.wrapping_mul(-7046029254386353131).wrapping_add(7774)
  >   a.bit_xor(a.shr(29)).wrapping_mul(-4658895280553007687)
  > }
  > 
  > fn hash(_ xs: List[String]) -> Int { xs.fold(7) { h, x -> h.wrapping_mul(31).wrapping_add(x.length()).wrapping_add(x.to_int() ?? 3) } }
  > 
  > fn text(_ i: Int) -> String {
  >   let parts = ["", "a", "ab", "user_name_", "\0", "\0\0", "zebra", "é", "日本", "same-eight"]
  >   let p = parts[mix(i) % 10 + 0 - (if mix(i) % 10 < 0 { mix(i) % 10 * 2 } else { 0 })]
  >   "#{p}#{if i % 3 == 0 { "" } else { "#{mix(i) % 50}" }}"
  > }
  > 
  > fn negated(_ n: Int) -> Int { -n }
  > 
  > fn check[K: Ord](_ keys: List[(K, Int)]) -> Bool {
  >   var ok = true
  >   for i in 1..<keys.length() {
  >     let (a, i1) = keys[i - 1]
  >     let (b, i2) = keys[i]
  >     if a > b || (!(a < b) && i1 >= i2) { ok = false }
  >   }
  >   ok
  > }
  > 
  > pub fn main(env: Env) -> Result[(), String] {
  >   let out = env.stdio
  >   for n in [0, 1, 2, 3, 8, 9, 20, 32, 33, 63, 64, 65, 300] {
  >     let ints = (0..<n).map { i -> (mix(i), i) }
  >     let small = (0..<n).map { i -> (mix(i) % 100, i) }
  >     let words = (0..<n).map { i -> (text(i), i) }
  >     let floats = (0..<n).map { i -> ((mix(i) % 1000).to_float() / 8.0, i) }
  >     let u64s = (0..<n).map { i -> (UInt64.from(mix(i).bit_and(9223372036854775807)).wrapping_mul(2), i) }
  >     let i8s = (0..<n).map { i -> (Int8.from(mix(i) % 128), i) }
  >     let levels = (0..<n).map { i -> (if mix(i) % 3 == 0 { Low } else if mix(i) % 3 == 1 { High } else { Mid }, i) }
  >     let tags = (0..<n).map { i -> (if mix(i) % 3 == 0 { None1 } else if mix(i) % 3 == 1 { One(mix(i) % 5) } else { Two(text(i)) }, i) }
  >     let bools = (0..<n).map { i -> (mix(i) % 2 == 0, i) }
  >     let pairs = (0..<n).map { i -> ((mix(i) % 7, text(i)), i) }
  >     let recs = (0..<n).map { i -> (Key { x: (mix(i) % 5).to_float(), s: text(i) }, i) }
  >     let lists = (0..<n).map { i -> ((0..<i % 4).map { j -> mix(i + j) % 3 }, i) }
  >     let bigs = (0..<n).map { i -> (mix(i).to_big_int() * mix(i + 1).to_big_int(), i) }
  >     let near = (0..<n).map { i -> (if i > n - 5 { mix(i) % 50 } else { i }, i) }
  >     let down = (0..<n).map { i -> (n - i, i) }
  >     let oks = [
  >       check(ints.sorted_by { (k, _) -> k }),
  >       check(small.sorted_by { (k, _) -> k }),
  >       check(words.sorted_by { (k, _) -> k }),
  >       check(floats.sorted_by { (k, _) -> k }),
  >       check(u64s.sorted_by { (k, _) -> k }),
  >       check(i8s.sorted_by { (k, _) -> k }),
  >       check(levels.sorted_by { (k, _) -> k }),
  >       check(tags.sorted_by { (k, _) -> k }),
  >       check(bools.sorted_by { (k, _) -> k }),
  >       check(pairs.sorted_by { (k, _) -> k }),
  >       check(recs.sorted_by { (k, _) -> k }),
  >       check(lists.sorted_by { (k, _) -> k }),
  >       check(bigs.sorted_by { (k, _) -> k }),
  >       check(near.sorted_by { (k, _) -> k }),
  >       check(down.sorted_by { (k, _) -> k }),
  >       check(ints.sorted_by { it }),
  >     ]
  >     let alone = [
  >       "#{hash(ints.map({ (k, _) -> k }).sorted_by({ it }).map({ "#{it}" }))}",
  >       "#{hash(ints.map({ (k, _) -> k }).sorted_by({ -(it / 2) }).map({ "#{it}" }))}",
  >       "#{hash(small.map({ (k, _) -> k }).sorted_by({ it }).map({ "#{it}" }))}",
  >       "#{hash(small.map({ (k, _) -> k }).sorted_by(negated).map({ "#{it}" }))}",
  >       "#{hash(words.map({ (k, _) -> k }).sorted_by({ it }))}",
  >       "#{hash(floats.map({ (k, _) -> k }).sorted_by({ it }).map({ "#{it}" }))}",
  >       "#{hash(floats.map({ (k, _) -> k }).sorted_by({ -it }).map({ "#{it}" }))}",
  >       "#{hash(u64s.map({ (k, _) -> k }).sorted_by({ it }).map({ "#{it}" }))}",
  >       "#{hash(i8s.map({ (k, _) -> k }).sorted_by({ it }).map({ "#{it}" }))}",
  >       "#{hash(near.map({ (k, _) -> k }).sorted_by({ it }).map({ "#{it}" }))}",
  >       "#{hash(down.map({ (k, _) -> k }).sorted_by({ it }).map({ "#{it}" }))}",
  >     ]
  >     out.print("#{n} #{oks.all({ it })} #{alone.join(" ")}")
  >   }
  >   let odd = [0.0, -0.0, 1.0 / 0.0, -1.0 / 0.0, 0.0 / 0.0, -1.5, 2.5, -(0.0 / 0.0), 1.0e-300]
  >   out.print("#{odd.sorted_by { it }} #{odd.sorted_by { -it }}")
  >   let ps = ["bob", "al", "bobby", "al"].enumerate().map { (i, s) -> P { name: s, x: i.to_float() / 2.0, n: i } }
  >   out.print("#{ps.sorted_by { it.name }.map { "#{it.name}#{it.n}" }} #{ps.sorted_by { -it.x }.map { it.n }}")
  >   out.print("#{[3s, 1m, 2ms].sorted_by { it }}")
  >   out.print("#{[(2, "b"), (2, "a"), (1, "z")].sorted_by { it }} #{[true, false, true].sorted_by { it }}")
  >   let by: (Int) -> Int = if env.args.length() == 0 { { n -> n % 3 } } else { { n -> n } }
  >   out.print("#{[5, 4, 3, 2, 1, 0].sorted_by(by)}")
  >   let xs = [3, 1, 2]
  >   out.print("#{xs.sorted_by { it }} #{xs} #{xs.sorted_by { it }.appended(9)}")
  >   out.print("#{[1, 0, 2].sorted_by { 10 / it }}")
  >   Ok(())
  > }
  > MORI
  $ mori run sorts.mori > run.txt 2>&1
  [101]
  $ mori build --check-leaks sorts.mori && ./sorts > built.txt 2>&1
  [101]
  $ diff run.txt built.txt
  $ cut -d ' ' -f 1-2 run.txt | head -13
  0 true
  1 true
  2 true
  3 true
  8 true
  9 true
  20 true
  32 true
  33 true
  63 true
  64 true
  65 true
  300 true
  $ tail -n +14 run.txt
  [-Infinity, -1.5, 0.0, -0.0, 1e-300, 2.5, Infinity, NaN, NaN] [Infinity, 2.5, 1e-300, 0.0, -0.0, -1.5, -Infinity, NaN, NaN]
  ["al1", "al3", "bob0", "bobby2"] [3, 2, 1, 0]
  [2ms, 3s, 1m]
  [(1, "z"), (2, "a"), (2, "b")] [false, true, true]
  [3, 0, 4, 1, 5, 2]
  [1, 2, 3] [3, 1, 2] [1, 2, 3, 9]
  crash: division by zero
    at sorts.mori:100:38 in a block
    at sorts.mori:100:16 in main(_:)

The keys are found in a loop, so a key that is a number is never a block, and a key's function
is called for each element in order, as its crash's trace shows.

  $ cat > keys.mori <<'MORI'
  > fn ranked(xs: List[Float]) -> List[Float] { xs.sorted_by { x -> -x } }
  > print("#{ranked([1.5, 3.5, 2.5])}")
  > MORI
  $ mori dump native keys.mori | grep -E 'sorted|fill' | sed -E 's#/[0-9]+##g'
        let out = (%List.fill out p)
      let p = (%List.sorted_by_keys xs keys)

The identity block can use the input itself as its keys. The trace stays, and the input
is still available afterwards. Compare every word on both sides of the prefix sort's
size limits. Three words per prefix fit the two held back plus the next one. A fourth
can require a shift, and a seventeenth forces a fallback to sorting by bytes.

  $ cat > prefixes.mori <<'MORI'
  > fn ordered(xs: List[UInt64]) -> List[UInt64] { xs.sorted_by { x -> x } }
  > for (n, groups) in [(1023, 1024), (1024, 1024), (4095, 256), (4096, 256), (4097, 256),
  >                     (6144, 2048), (6145, 2048), (8192, 4096), (8193, 4096), (2048, 1)] {
  >   let xs = (0..<n).map { i ->
  >     let prefix = UInt64.from((997 * i) % groups)
  >     let low = if groups == 1 { i % 31 } else { n - i }
  >     prefix.shl(52).bit_or(UInt64.from(low))
  >   }
  >   let sorted = ordered(xs)
  >   print("#{sorted} #{xs[0]} #{xs[n - 1]}")
  > }
  > MORI
  $ mori dump native prefixes.mori | sed -n '/^f[0-9]* ordered(/,/^$/p' | grep -E 'trace|sorted|fill' | sed -E 's#/[0-9]+##g'
    let depth:int = (%trace.enter)
      let left = (%trace.leave depth)
      let p = (%List.sorted_by_keys xs keys)
  $ mori run prefixes.mori > run.txt
  $ mori build --check-leaks prefixes.mori && ./prefixes > built.txt
  $ diff -q run.txt built.txt

In a program with actors the block has to count a call per element.

  $ cat > ticking.mori <<'MORI'
  > actor Worker {
  >   on ordered(xs: List[UInt64]) -> List[UInt64] { xs.sorted_by { x -> x } }
  > }
  > let worker = spawn Worker()
  > print("#{worker.ordered([3, 2, 1])}")
  > MORI
  $ mori dump native ticking.mori | grep -E 'sorted|fill' | sed -E 's#/[0-9]+##g'
        let out = (%List.fill out x)
      let p = (%List.sorted_by_keys xs keys)
