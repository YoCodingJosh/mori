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

Branching recursion preserves signed arguments and operand order. The sum in
`total(2)` overflows after both children return. Its callers took two left
branches and then a right branch. At the lower bound the first subtraction
fails before either recursive call starts.

  $ cat > branches.mori <<'MORI'
  > fn delta(_ n: Int) -> Int {
  >   return n if n <= 1
  >   delta(n - 2) - delta(n - 1)
  > }
  > fn total(_ n: Int) -> Int {
  >   return 9223372036854775807 if n == 0
  >   return 1 if n == 1
  >   total(n - 2) + total(n - 1)
  > }
  > let lo = -9223372036854775807 - 1
  > print("#{delta(lo)} #{delta(-3)} #{delta(12)} #{total(0)}")
  > let n = if env.args.length() == 0 { 7 } else { lo }
  > print("#{total(n)}")
  > MORI
  $ mori build --release --check-leaks branches.mori
  $ mori run branches.mori > run.txt 2>&1
  [101]
  $ ./branches > built.txt 2>&1
  [101]
  $ diff run.txt built.txt
  $ cat built.txt
  -9223372036854775808 -3 -144 9223372036854775807
  crash: integer overflow
    at branches.mori:8:3 in total(_:)
    at branches.mori:8:18 in total(_:)
    at branches.mori:8:3 in total(_:) (2 times)
    at branches.mori:13:10
  $ mori run branches.mori low > run.txt 2>&1
  [101]
  $ ./branches low > built.txt 2>&1
  [101]
  $ diff run.txt built.txt
  $ tail -3 built.txt
  crash: integer overflow
    at branches.mori:8:9 in total(_:)
    at branches.mori:13:10

A match and two single-call recursions can all use the fast copy. The
product fits through 20. The sum in the parentheses overflows at 5 even
though subtracting the constant would bring it back into range.

  $ cat > guard.mori <<'MORI'
  > fn paths(_ n: Int) -> Int {
  >   match n {
  >     0 -> 2
  >     1 -> 3
  >     _ -> paths(n - 1) + paths(n - 2)
  >   }
  > }
  > fn product(_ n: Int) -> Int {
  >   return 1 if n <= 1
  >   n * product(n - 1)
  > }
  > fn accumulate(_ n: Int) -> Int {
  >   return 0 if n <= 0
  >   accumulate(n - 1) + (n + 9223372036854775803 - 9223372036854775803)
  > }
  > print("#{paths(15)} #{product(20)} #{accumulate(4)}")
  > if env.args.length() == 0 { print("#{product(21)}") }
  > print("#{accumulate(6)}")
  > MORI
  $ mori build --release --emit-c guard.mori | grep -c 'return .*_recur('
  3
  $ mori build --release --check-leaks guard.mori
  $ mori run guard.mori > run.txt 2>&1
  [101]
  $ ./guard > built.txt 2>&1
  [101]
  $ diff run.txt built.txt
  $ cat built.txt
  2584 2432902008176640000 10
  crash: integer overflow
    at guard.mori:10:3 in product(_:)
    at guard.mori:17:38
  $ mori run guard.mori sum > run.txt 2>&1
  [101]
  $ ./guard sum > built.txt 2>&1
  [101]
  $ diff run.txt built.txt
  $ tail -4 built.txt
  crash: integer overflow
    at guard.mori:14:24 in accumulate(_:)
    at guard.mori:14:3 in accumulate(_:)
    at guard.mori:18:10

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

Each point in a row can escape on a different iteration. The first two points
below would escape at 2 and 3, respectively, if the multiply and add in the
update of y were fused. At exactly radius 2 the search must continue.
The second search uses Float's total order, including both zeros and NaNs.
In the third a hit becomes a miss on the next step. It must stay finished,
even in a range whose final index is the largest Int.
The last sum reads its own previous result, so only its first call adds 7.
Its iterations must stay sequential.

  $ cp ../../bench/mandelbrot.mori .
  $ cat > searches.mori <<'MORI'
  > import mandelbrot.{steps}
  > fn row(_ cr: Float, _ width: Int) -> Int {
  >   var total = 0
  >   for j in 0..<width {
  >     total += steps(cr, ci: j.to_float() * 0.125 - 0.993009555593394, limit: 7)
  >   }
  >   total
  > }
  > fn cross(_ start: Float, _ rate: Float, _ limit: Int) -> Int {
  >   var x = start
  >   for i in 0..<limit {
  >     return i if x > -0.0
  >     x += rate
  >   }
  >   limit
  > }
  > fn crossings(_ start: Float, _ width: Int) -> Int {
  >   var total = 0
  >   for j in 0..<width {
  >     total += cross(start, j.to_float() * 0.125 - 1.0, 7)
  >   }
  >   total
  > }
  > fn flip(_ start: Float, _ limit: Int) -> Int {
  >   var x = start
  >   for i in 0..<limit {
  >     return i if x < 0.0
  >     x = -x
  >   }
  >   limit
  > }
  > fn flips(_ lo: Int, _ hi: Int) -> Int {
  >   var total = 0
  >   for j in lo..=hi {
  >     total += flip(j.to_float(), 5)
  >   }
  >   total
  > }
  > fn dependent(_ width: Int) -> Int {
  >   var total = 0
  >   for j in 0..<width {
  >     total += cross(total.to_float() - 1.0, j.to_float() * 0.125, 7)
  >   }
  >   total
  > }
  > let left = steps(-1.5, ci: 0.993009555593394, limit: 7)
  > let right = steps(0.9, ci: 0.4809481501645897, limit: 7)
  > print("#{left} #{right}")
  > for limit in [-1, 0, 1, 2, 3, 7] {
  >   print("#{steps(-2.0, ci: 0.0, limit: limit)} #{steps(2.0, ci: 0.0, limit: limit)}")
  > }
  > let nan = 0.0 / 0.0
  > let high = if nan > 0.0 { nan } else { -nan }
  > for width in [0, 1, 2, 3, 7, 8, 9, 15, 16, 17, 31] {
  >   let zeros = "#{crossings(-0.0, width)} #{crossings(0.0, width)}"
  >   let nans = "#{crossings(-high, width)} #{crossings(high, width)}"
  >   print("#{row(-1.5, width)} #{crossings(-0.5, width)} #{zeros} #{nans}")
  > }
  > print("#{flips(-4, 12)} #{flips(9223372036854775791, 9223372036854775807)} #{dependent(17)}")
  > MORI
  $ mori build --release --emit-c searches.mori | grep -c 'vi count'
  3
  $ mori run searches.mori > run.txt
  $ mori build --release --check-leaks searches.mori && ./searches > built.txt
  $ diff run.txt built.txt
  $ head -7 built.txt
  3 2
  -1 -1
  0 0
  1 1
  2 2
  3 2
  7 2
  $ tail -2 built.txt
  83 90 79 0 217 0
  13 17 7

The first three points each take three steps. The first two additions fit,
then the third must overflow at the addition in the row and keep its caller.

  $ cat > row-overflow.mori <<'MORI'
  > import mandelbrot.{steps}
  > fn row(_ cr: Float, _ width: Int) -> Int {
  >   var total = 9223372036854775800
  >   for j in 0..<width {
  >     total += steps(cr, ci: j.to_float() * 0.125 - 0.993009555593394, limit: 7)
  >   }
  >   total
  > }
  > print("#{row(-1.5, 2)}")
  > print("#{row(-1.5, 17)}")
  > MORI
  $ mori run row-overflow.mori > run.txt 2>&1
  [101]
  $ mori build --release --check-leaks row-overflow.mori
  $ ./row-overflow > built.txt 2>&1
  [101]
  $ diff run.txt built.txt
  $ cat built.txt
  9223372036854775806
  crash: integer overflow
    at row-overflow.mori:5:5 in row(_:_:)
    at row-overflow.mori:10:10

A record's Float is a double in its field (D0127), so `swap` moves doubles, as `area`
computes with them. Each is marked `:float`.

  $ cat > rep.mori <<'MORI'
  > type P = { x: Float, y: Float }
  > fn swap(p: P) -> P { P { x: p.y, y: p.x } }
  > fn area(p: P) -> Float { p.x * p.y }
  > print("#{area(swap(P { x: 2.0, y: 3.0 }))}")
  > MORI
  $ mori dump native rep.mori | grep -A 9 -E 'swap|area'
  f1 swap(p/0):
    let field/1:float = p/0.1
    let field/2:float = p/0.0
    let token/15 = (reset p/0)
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

A record keeps the Floats among its first 16 fields as doubles (D0127), and a field declared
with a type parameter as a value, whatever the parameter stands for. Comparing, hashing,
decoding, sending and changing records, and a compile-time constant that is one, find the
Floats that `mori run` does.

  $ cat > records.mori <<'MORI'
  > import std/json
  > 
  > opaque type Meters = Float derive(Eq, Show)
  > type P = { x: Float, name: String, y: Float } derive(Eq, Show, Json, Ord)
  > type Pair[T] = { a: T, b: Float, c: T } derive(Eq, Show)
  > type Line = { from: P, to: P, width: Float, marks: List[Float], long: Meters } derive(Eq, Show)
  > type Wide = { f0: Float, f1: Float, f2: Float, f3: Float, f4: Float, f5: Float, f6: Float, f7: Float, f8: Float, f9: Float, f10: Float, f11: Float, f12: Float, f13: Float, f14: Float, f15: Float, f16: Float, f17: Float, f18: Float, f19: Float, name: String } derive(Eq, Show, Json)
  > 
  > fn wide(_ x: Float) -> Wide { Wide { f0: x + 0.0, f1: x + 1.0, f2: x + 2.0, f3: x + 3.0, f4: x + 4.0, f5: x + 5.0, f6: x + 6.0, f7: x + 7.0, f8: x + 8.0, f9: x + 9.0, f10: x + 10.0, f11: x + 11.0, f12: x + 12.0, f13: x + 13.0, f14: x + 14.0, f15: x + 15.0, f16: x + 16.0, f17: x + 17.0, f18: x + 18.0, f19: x + 19.0, name: "w" } }
  > fn swap(_ p: P) -> P { P { x: p.y, name: p.name, y: p.x } }
  > fn flip[T](_ p: Pair[T]) -> Pair[T] { Pair { a: p.c, b: -p.b, c: p.a } }
  > fn kept(_ x: Float, _ n: Int) -> P { if n == 0 { P { x: x, name: "k", y: x } } else { kept(x, n - 1) } }
  > comptime fn origin() -> P { P { x: 0.5, name: "o", y: -0.0 } }
  > const start: P = origin()
  > 
  > let p = P { x: 1.5, name: "p", y: 2.5 }
  > let q = { ..p, x: p.x + p.y }
  > print("#{p} #{q} #{swap(p)} #{swap(swap(p)) == p} #{p == q} #{p < q} #{q < p}")
  > print("#{kept(9.25, 3)} #{start} #{swap(start)}")
  > print("#{flip(Pair { a: 1.0, b: 2.0, c: 3.0 })} #{flip(Pair { a: "l", b: 2.0, c: "r" })}")
  > let line = Line { from: p, to: q, width: 0.25, marks: [1.0, 2.0], long: Meters(7.5) }
  > var moved = line
  > moved.from.x = 100.0
  > moved.to.y += 1.0
  > moved.width *= 2.0
  > moved.long = Meters(8.5)
  > print("#{line}")
  > print("#{moved} #{moved == line}")
  > let w = wide(0.5)
  > let v = { ..w, f3: 33.0, f15: 15.15, f16: 16.16, f19: 19.19 }
  > print("#{w}")
  > print("#{v} #{v == w} #{v.f15 + v.f16}")
  > print("#{json.encode(p)} #{json.decode[P](json.encode(q))} #{json.decode[Wide](json.encode(v)) == Ok(v)}")
  > print("#{json.decode[P]("{\"x\":1.5,\"name\":2,\"y\":2.5}")}")
  > let zero = P { x: 0.0, name: "z", y: 1.0 }
  > let m = %{ zero => "zero", p => "p" }
  > print("#{m.get({ ..zero, x: -0.0 })} #{m.get(p)} #{m.get(q)}")
  > var ps = (0..<5).map { i -> P { x: (7 * i % 5).to_float(), name: "n#{i}", y: 0.5 } }
  > ps[2].x = 9.0
  > for i in 0..<4 { ps[i] = { ..ps[i + 1], y: ps[i].x } }
  > print("#{ps} #{ps.sorted_by { it.x }.map { it.name }} #{ps.max()} #{ps.map { it.y }.sum()}")
  > 
  > actor Track {
  >   state last: P = P { x: 0.0, name: "none", y: 0.0 }
  >   state far: Float = 0.0
  > 
  >   on move(_ to: P) -> P {
  >     let old = last
  >     last = to
  >     last.x += 1.0
  >     far += to.x
  >     old
  >   }
  > 
  >   on seen() -> (P, Float) { (last, far) }
  > }
  > let track = spawn Track()
  > print("#{track.move(p)} #{track.move(q)} #{track.seen()} #{p}")
  > MORI
  $ mori run records.mori > run.txt
  $ mori build --check-leaks records.mori
  $ ./records > built.txt
  $ diff run.txt built.txt
  $ head -3 built.txt
  P { x: 1.5, name: "p", y: 2.5 } P { x: 4.0, name: "p", y: 2.5 } P { x: 2.5, name: "p", y: 1.5 } true false true false
  P { x: 9.25, name: "k", y: 9.25 } P { x: 0.5, name: "o", y: -0.0 } P { x: -0.0, name: "o", y: 0.5 }
  Pair { a: 3.0, b: -2.0, c: 1.0 } Pair { a: "r", b: -2.0, c: "l" }
