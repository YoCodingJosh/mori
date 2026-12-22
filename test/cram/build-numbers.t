Decimals and BigInts, built as run (M15). The runtime computes them as the interpreter's
Decimal and Z do (D0072): a Decimal keeps its places through `+`, `-` and `*`, divides to
at most 20 places, rounding half to even, and equals another of the same value whatever
their places, as a map's key too. Literals are static blocks the compiler writes.

  $ cat > numbers.mori <<'MORI'
  > let price = 12.50d
  > let qty = 3.to_decimal()
  > let total = price * qty
  > print("#{price} #{qty} #{total} #{total.places()} #{price + 0.005d} #{price - 20d} #{-price}")
  > print("#{1d / 3d} #{2d / 3d} #{10d / 4d} #{1.00d / 8d} #{7.5d % 2d} #{-7.5d % 2d} #{(-1d) / 3d}")
  > print("#{0d == 0.00d} #{1.10d == 1.1d} #{1.1d < 1.11d} #{[3.5d, 1.25d, 2d].sum()} #{[3.5d, 1.25d, 2d].max()}")
  > print("#{12.5d.to_fixed(2)} #{2.345d.to_fixed(2)} #{2.355d.to_fixed(2)} #{(-2.345d).to_fixed(2)} #{0.5d.to_fixed(0)} #{1.5d.to_fixed(0)} #{99.995d.to_fixed(-1)}")
  > print("#{"-12.50".to_decimal()} #{" 7 ".to_decimal()} #{"1.".to_decimal()} #{".5".to_decimal()} #{"1e5".to_decimal()} #{"+0.010".to_decimal()}")
  > print("#{0.001d} #{-0.001d} #{100000000000000000000000000000.5d * 3d} #{12_000.50d}")
  > var seen = %{1.0d => "one"}
  > seen[1.00d] = "uno"
  > seen[2d] = "two"
  > print("#{seen} #{seen.length()} #{seen.get(2.000d)}")
  > let big = 2.to_big_int() ** 100
  > let small = 7.to_big_int()
  > print("#{big} #{-big} #{big / small} #{big % small} #{(-big) / small} #{(-big) % small} #{big * big - big}")
  > print("#{big > small} #{big == 2.to_big_int() ** 100} #{small ** 0} #{(0 - 3).to_big_int() ** 3}")
  > let huge: BigInt = 123456789012345678901234567890
  > let part: BigInt = 1234567890123
  > let zero: BigInt = 0
  > print("#{huge} #{huge / part} #{huge % part} #{zero} #{-zero} #{huge * zero}")
  > print("#{1d / 0d}")
  > MORI
  $ mori run numbers.mori > run.txt 2>&1
  [101]
  $ mori build --check-leaks numbers.mori && ./numbers > built.txt 2>&1
  [101]
  $ cat built.txt
  12.50 3 37.50 2 12.505 -7.50 -12.50
  0.33333333333333333333 0.66666666666666666667 2.5 0.125 1.5 -1.5 -0.33333333333333333333
  true true true 6.75 Some(3.5)
  12.50 2.34 2.36 -2.34 0 2 100
  Some(-12.50) Some(7) None None None Some(0.010)
  0.001 -0.001 300000000000000000000000000001.5 12000.50
  {1.00: "uno", 2: "two"} 2 Some("two")
  1267650600228229401496703205376 -1267650600228229401496703205376 181092942889747057356671886482 2 -181092942889747057356671886482 -2 1606938044258990275541962092339894951921974764381296132096000
  true true 1 -27
  123456789012345678901234567890 100000000000036999 1123867907013 0 0 0
  crash: division by zero
    at numbers.mori:22:10
  $ diff run.txt built.txt

Division is Knuth's algorithm D. Quotients and remainders of numbers of up to nine 32-bit
limbs, of either sign, agree with the interpreter's.

  $ cat > divide.mori <<'MORI'
  > fn next(_ s: Int) -> Int {
  >   s * 48271 % 2147483647
  > }
  > 
  > fn build(_ seed: Int, _ limbs: Int) -> BigInt {
  >   var n = 0.to_big_int()
  >   var s = seed
  >   for _ in 0..<limbs {
  >     s = next(s)
  >     n = n * 4294967296.to_big_int() + (s * 2 + s % 2).to_big_int()
  >   }
  >   n
  > }
  > 
  > var s = 12345
  > var acc = 0.to_big_int()
  > for i in 0..<400 {
  >   s = next(s)
  >   let a = build(s, 1 + s % 9)
  >   s = next(s)
  >   let b = build(s, 1 + s % 5)
  >   let sa = if s % 3 == 0 { -a } else { a }
  >   let sb = if s % 5 == 0 { -b } else { b }
  >   if b > 0.to_big_int() {
  >     let q = sa / sb
  >     let r = sa % sb
  >     acc = acc + q * 3.to_big_int() + r
  >     if i % 40 == 0 {
  >       print("#{sa} / #{sb} = #{q} r #{r} #{q * sb + r == sa}")
  >     }
  >     if q * sb + r != sa {
  >       print("MISMATCH #{sa} #{sb}")
  >     }
  >   }
  > }
  > print("#{acc}")
  > var d = 1.000d
  > for i in 1..<60 {
  >   d = d * 1.07d / (i.to_decimal() + 0.5d) + 3.25d
  > }
  > print("#{d} #{d.to_fixed(5)} #{d.places()}")
  > MORI
  $ mori run divide.mori > run.txt 2>&1
  $ mori build --check-leaks divide.mori && ./divide > built.txt 2>&1
  $ diff run.txt built.txt
  $ grep -c true built.txt
  10

Integer powers check the base's width. Decimal powers keep every place, and
raising a value to zero produces one even when the base is zero.

  $ cat > powers.mori <<'MORI'
  > let x: Int8 = -2
  > let y: UInt64 = 2
  > let z: UInt8 = 3 ** 5
  > print("#{x ** 7} #{y ** 63} #{z} #{x ** 0}")
  > print("#{1.20d ** 2} #{(-1.50d) ** 3} #{0.00d ** 0} #{(-2.0) ** -3}")
  > print("#{2 ** 3 ** 2} #{-2 ** 2} #{(-2) ** 2}")
  > print("#{z ** 2}")
  > MORI
  $ mori run powers.mori > run.txt 2>&1
  [101]
  $ mori build --check-leaks powers.mori && ./powers > built.txt 2>&1
  [101]
  $ cat built.txt
  -128 9223372036854775808 243 1
  1.4400 -3.375000 1 -0.125
  512 -4 4
  crash: integer overflow
    at powers.mori:7:10
  $ diff run.txt built.txt

  $ echo 'print("#{1.20d ** -1}")' > negative.mori
  $ mori run negative.mori > run.txt 2>&1
  [101]
  $ mori build --check-leaks negative.mori && ./negative > built.txt 2>&1
  [101]
  $ cat built.txt
  crash: Decimal power -1 is out of range
    at negative.mori:1:10
  $ diff run.txt built.txt

Precision must fit before conversion to the host's integer type.

  $ echo 'print(2d.to_fixed(9223372036854775807))' > precision.mori
  $ mori run precision.mori > run.txt 2>&1
  [101]
  $ mori build --check-leaks precision.mori && ./precision > built.txt 2>&1
  [101]
  $ cat built.txt
  crash: out of memory
    at precision.mori:1:7
  $ diff run.txt built.txt

Floats a program computes with are C's doubles (Rep, D0123): `==` is IEEE 754's and the
orderings its total order, a NaN's sign included; a multiplication and an addition round
separately; and a list's, a record's and a closure's Floats change only where they should.
The first rows order NaNs, whose sign the processor picks, so they are only compared.

  $ cat > floats.mori <<'MORI'
  > type P = { x: Float, y: Float, n: Int } derive(Show)
  > fn norm(p: P) -> Float { (p.x * p.x + p.y * p.y).sqrt() }
  > fn pick(a: Float, b: Float, first: Bool) -> Float { if first { a } else { b } }
  > fn total(xs: List[Float]) -> Float {
  >   var t = 0.0
  >   for x in xs { t += x }
  >   t
  > }
  > fn count(n: Int, acc: Float) -> Float { if n == 0 { acc } else { count(n - 1, acc: acc + 0.1) } }
  > fn name(x: Float) -> String {
  >   match x { 0.0 -> "zero"
  >     1.5 -> "one and a half"
  >     _ -> "other" }
  > }
  > let nan = 0.0 / 0.0
  > let inf = 1.0 / 0.0
  > let all = [0.0, -0.0, 1.5, -1.5, nan, -nan, inf, -inf, 0.1 + 0.2]
  > for a in all {
  >   let row = all.map { b -> "#{a < b} #{a <= b} #{a > b} #{a >= b} #{a == b} #{a != b} #{min(a, b)} #{max(a, b)}" }
  >   print("#{a}: #{row.join(" | ")} #{name(a)} #{-a}")
  > }
  > let p = P { x: 3.0, y: 4.0, n: 2 }
  > let q = { ..p, x: p.x * 2.0 }
  > print("#{norm(p)} #{norm(q)} #{p.x} #{q.x} #{p.y == q.y}")
  > print("#{pick(p.x, b: q.x, first: true)} #{pick(1.5, b: 2.5, first: false)}")
  > print("#{total(all.take(4))} #{total([])} #{count(1000, acc: 0.0)}")
  > var grid = [[1.0, 2.0], [3.0, 4.0]]
  > let before = grid
  > grid[1][0] += 0.5
  > grid[0][1] = grid[1][0] * grid[1][1]
  > var shared = grid[0]
  > shared[0] = 9.0
  > let kept = shared[0]
  > shared[0] = 10.0
  > print("#{before} #{grid} #{shared} #{kept}")
  > var r = p
  > let old = r
  > r.x += 1.0
  > let mid = r.x
  > r.x += 1.0
  > print("#{old} #{r} #{mid}")
  > print("#{7.5 % 2.0} #{-7.5 % 2.0} #{2.0 ** 10} #{2.0 ** -1} #{(7).to_float() / 2.0}")
  > fn f(x: Float) -> Float { x * 2.0 + 1.0 }
  > print("#{f(1.5)} #{all.map(f)} #{[3.5, 1.25, 2.0].sorted_by { it }} #{[3.5, 1.25].sum()}")
  > let m = %{1.5 => "a", 0.0 => "z"}
  > print("#{m.get(-0.0)} #{m.get(1.0 + 0.5)}")
  > var best: Float? = None
  > for x in [2.0, 7.0, 3.0] { if let Some(b) = best { if x > b { best = Some(x) } } else { best = Some(x) } }
  > print("#{best} #{1.1 * 1.1 + 0.1} #{(0.1 + 0.7) * 10.0}")
  > MORI
  $ mori run floats.mori > run.txt
  $ mori build --check-leaks floats.mori && ./floats > built.txt
  $ tail -n +10 built.txt
  5.0 7.211102550927978 3.0 6.0 true
  3.0 2.5
  0.0 0.0 99.9999999999986
  [[1.0, 2.0], [3.0, 4.0]] [[1.0, 14.0], [3.5, 4.0]] [10.0, 14.0] 9.0
  P { x: 3.0, y: 4.0, n: 2 } P { x: 5.0, y: 4.0, n: 2 } 4.0
  1.5 -1.5 1024.0 0.5 3.5
  4.0 [1.0, 1.0, 4.0, -2.0, NaN, NaN, Infinity, -Infinity, 1.6] [1.25, 2.0, 3.5] 4.75
  Some("z") Some("a")
  Some(7.0) 1.3100000000000003 7.999999999999999
  $ diff run.txt built.txt

A Float that is only moved stays the block it was, as `swap`'s fields do, and one that is
computed with is a double, marked `:float`.

  $ cat > rep.mori <<'MORI'
  > type P = { x: Float, y: Float }
  > fn swap(p: P) -> P { P { x: p.y, y: p.x } }
  > fn area(p: P) -> Float { p.x * p.y }
  > print("#{area(swap(P { x: 2.0, y: 3.0 }))}")
  > MORI
  $ mori dump native rep.mori | grep -A 9 -E 'swap|area'
  f1 swap(p/0):
    let field/1 = borrow p/0.1
    let field/2 = borrow p/0.0
    let token/15 = (reset p/0 field/1 field/2)
    let made/3 = (reuse token/15 record field/1 field/2)
    return made/3
  
  f2 area(&p/4) -> float:
    let field/5:float = p/4.0
    let field/6:float = p/4.1
    let p/7:float = (%* field/5 field/6)
    return p/7

A list of Floats holds their doubles in place of blocks (D0126). Whatever reads one, generic
code and an opaque type over Float included, finds the Floats that `mori run` does.

  $ cat > lists.mori <<'MORI'
  > import std/json
  > 
  > opaque type Meters = Float derive(Eq, Show)
  > type P = { xs: List[Float], n: Int } derive(Eq, Show, Json)
  > 
  > fn pick[T](xs: List[T], _ i: Int) -> T { xs[i] }
  > fn put[T](xs: List[T], _ i: Int, _ x: T) -> List[T] {
  >   var ys = xs
  >   ys[i] = x
  >   ys
  > }
  > fn swap_all[T](xs: List[T]) -> List[T] {
  >   var ys = xs
  >   let n = ys.length()
  >   for i in 0..<n {
  >     ys[i] = xs[n - 1 - i]
  >   }
  >   ys
  > }
  > fn same[T: Eq](xs: List[T], _ ys: List[T]) -> Int {
  >   var n = 0
  >   for i in 0..<xs.length() {
  >     if xs[i] == ys[i] { n += 1 }
  >   }
  >   n
  > }
  > 
  > let a = [3.5, -1.0, 2.25, 0.0, -0.0, 2.25]
  > print("#{a} #{pick(a, 2)} #{put(a, 0, 9.5)} #{a}")
  > print("#{swap_all(a)} #{swap_all([1, 2, 3])} #{swap_all(["a", "b"])} #{same(a, swap_all(a))}")
  > print("#{a.sorted_by { it }} #{a.sorted_by { -it }} #{a.min()} #{a.max()} #{a.sum()}")
  > print("#{a.map { it * 2.0 }} #{a.filter { it > 0.0 }} #{a.reversed()} #{a.index_of(2.25)}")
  > print("#{a.contains(-0.0)} #{a.get(0)} #{a.last()} #{a.get(9)} #{a.get(1)} #{a.take(3)} #{a.drop(4)}")
  > print("#{a.zip(a.reversed())} #{a.enumerate()} #{[a, [], [1.5]].flatten()}")
  > print("#{a.fold(0.0) { x, y -> x + y }} #{a.any { it == 2.25 }} #{a.all { it > 0.0 }}")
  > print("#{a.filter_map { if it > 0.0 { Some(it / 2.0) } else { None } }} #{a.find { it < 0.0 }}")
  > print("#{a == [3.5, -1.0, 2.25, 0.0, 0.0, 2.25]} #{a == a.map { it + 1.0 }} #{[1.0] < [1.0, 2.0]}")
  > 
  > var b: List[Float] = []
  > for i in 0..<10 { b.append(i.to_float() / 4.0) }
  > let kept = b
  > b[3] = 100.0
  > let gone = b.remove(at: 1)
  > print("#{b} #{gone} #{kept}")
  > for i in 1..<b.length() { b[i] = b[i] + b[i - 1] }
  > print("#{b}")
  > for x in b { print("#{x}") }
  > 
  > let kv = %{ "k" => 1.5, "l" => 2.5 }
  > let m = %{ [1.0, 2.0] => "a", [0.0] => "z" }
  > print("#{m.get([1.0, 2.0])} #{m.get([-0.0])} #{kv.values()}")
  > print("#{a.group_by { it > 0.0 }}")
  > let ms = [Meters(1.5), Meters(2.5)]
  > print("#{ms} #{ms[1]} #{pick(ms, 0)} #{swap_all(ms)}")
  > let p = P { xs: a, n: 1 }
  > print("#{json.encode(p)} #{json.decode[P](json.encode(p))}")
  > 
  > actor Mean {
  >   state seen: List[Float] = []
  > 
  >   on add(_ xs: List[Float]) -> Float {
  >     seen = [seen, xs].flatten()
  >     seen.sum() / seen.length().to_float()
  >   }
  > 
  >   on all() -> List[Float] { seen }
  > }
  > let mean = spawn Mean()
  > let sent = [1.0, 2.0, 6.0]
  > print("#{mean.add(sent)} #{mean.add([3.0])} #{sent} #{mean.all()}")
  > MORI
  $ mori run lists.mori > run.txt
  $ mori build --check-leaks lists.mori
  $ ./lists > built.txt
  $ diff run.txt built.txt
  $ head -3 built.txt
  [3.5, -1.0, 2.25, 0.0, -0.0, 2.25] 2.25 [9.5, -1.0, 2.25, 0.0, -0.0, 2.25] [3.5, -1.0, 2.25, 0.0, -0.0, 2.25]
  [2.25, -0.0, 0.0, 2.25, -1.0, 3.5] [3, 2, 1] ["b", "a"] 0
  [-1.0, -0.0, 0.0, 2.25, 2.25, 3.5] [3.5, 2.25, 2.25, 0.0, -0.0, -1.0] Some(-1.0) Some(3.5) 7.0

A loop over such lists reads and writes the doubles themselves, with one check before it.

  $ cat > smooth.mori <<'MORI'
  > fn smooth(xs: List[Float]) -> List[Float] {
  >   var out = xs
  >   for i in 1..<(xs.length() - 1) { out[i] = (xs[i - 1] + xs[i] + xs[i + 1]) / 3.0 }
  >   out
  > }
  > print("#{smooth([3.0, 0.0, 6.0, 9.0])}")
  > MORI
  $ mori build smooth.mori && ./smooth
  [3.0, 3.0, 5.0, 9.0]
  $ mori build --emit-c smooth.mori | grep -c -E 'aux == MORI_DOUBLES|mori_double_at|= mori_double_bits'
  6
