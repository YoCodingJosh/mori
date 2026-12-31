A list's method given a block becomes the loop it stands for (D0132), and no program can tell:
every method, on lists and ranges, with a block that has captured, that is in another block,
that leaves early and that prints, says the same as the interpreter.

  $ cat > walks.mori <<'MORI'
  > fn double(_ n: Int) -> Int { n * 2 }
  > fn is_even(_ n: Int) -> Bool { n % 2 == 0 }
  > fn adder(_ n: Int) -> (Int) -> Int { { x -> x + n } }
  > fn each_with(_ xs: List[Int], _ f: (Int) -> Int) -> List[Int] { xs.map(f) }
  > fn first_big(_ xs: List[Int]) -> Int? {
  >   // Leaves the function from after a walk.
  >   let Some(n) = xs.find { x -> x > 2 } else { return None }
  >   Some(n * 10)
  > }
  > type Shape =
  >   | Circle(Float)
  >   | Square(Float)
  >   | Dot
  > 
  > fn area(_ s: Shape) -> Float? {
  >   match s {
  >     Circle(r) -> Some(3.0 * r * r)
  >     Square(a) -> if a > 0.0 { Some(a * a) } else { None }
  >     Dot -> None
  >   }
  > }
  > 
  > fn show(_ env: Env, _ xs: List[Int]) {
  >   let out = env.stdio
  >   let base = xs.length() * 100
  >   out.print("#{xs}")
  >   out.print("  map #{xs.map { x -> x + base }} #{xs.map(double)} #{each_with(xs, adder(3))}")
  >   out.print("  filter #{xs.filter { x -> x % 2 == 1 }} #{xs.filter(is_even)}")
  >   out.print("  fold #{xs.fold(base) { a, x -> a * 3 + x }} #{xs.fold("") { s, x -> "#{s}<#{x}>" }}")
  >   out.print("  count #{xs.count { x -> x > 2 }} find #{xs.find { x -> x > 2 }} #{first_big(xs)}")
  >   out.print("  all #{xs.all { x -> x < 9 }} any #{xs.any { x -> x == 2 }} #{xs.all(is_even)}")
  >   out.print("  some #{xs.filter_map { x -> if x > 1 { Some("n#{x}") } else { None } }}")
  >   let halves = xs.filter_map { x -> x.half_if_even() }
  >   out.print("  halves #{halves} floats #{xs.map { x -> x.to_float() / 2.0 }}")
  >   // A block in a block, using what both have.
  >   out.print("  table #{xs.map { x -> xs.map { y -> x * y + base } }}")
  >   out.print("  sums #{xs.map { x -> xs.filter { y -> y != x }.fold(x) { a, y -> a + y } }}")
  >   // One block used twice stays a block.
  >   let f = { x -> x - base }
  >   out.print("  twice #{xs.map(f)} #{xs.reversed().map(f)}")
  >   var log: List[String] = []
  >   for x in xs { log.append(xs.map { y -> "#{y - x}" }.join(",")) }
  >   out.print("  log #{log}")
  > }
  > 
  > extend Int {
  >   fn half_if_even(self) -> String? {
  >     return None if self % 2 == 1
  >     Some("#{self / 2}")
  >   }
  > }
  > 
  > pub fn main(env: Env) -> Result[(), String] {
  >   let out = env.stdio
  >   show(env, [])
  >   show(env, [2])
  >   show(env, [3, 1, 2, 5, 4])
  >   let low = -2
  >   out.print("#{(low..=2).map { x -> x * x }} #{(low..<low).map { x -> x }} #{(1..<6).filter(is_even)}")
  >   out.print("#{(1..=10).fold(1) { a, x -> a * x }} #{(1..=3).map { x -> (0..<x).map { y -> (x, y) } }}")
  >   out.print("#{(5..<9).filter { x -> x != 7 }.map(double)} #{(3..=1).fold("none") { s, x -> "#{s}#{x}" }}")
  >   let shapes = [Circle(1.5), Dot, Square(2.0), Square(-1.0)]
  >   out.print("#{shapes.filter_map(area)} #{shapes.filter_map { s -> area(s) }} #{shapes.count { s -> area(s) == None }}")
  >   let words = ["pear", "fig", "apple"]
  >   out.print("#{words.map { w -> w.length() }} #{words.find { w -> w.length() == 3 }} #{words.filter { w -> w > "b" }}")
  >   let pairs = words.map { w -> (w, w.length()) }
  >   out.print("#{pairs.filter { (_, n) -> n > 3 }.map { (w, _) -> w }} #{words}")
  >   // A block that leaves early from inside a loop of its own.
  >   let found = words.map { w ->
  >     for i in 0..<w.length() {
  >       if i == 2 { return "#{w} has three" }
  >     }
  >     w
  >   }
  >   out.print("#{found}")
  >   // What a block prints comes in the same order as ever.
  >   let printed = [1, 2, 3].map { x ->
  >     out.print("map #{x}")
  >     x + 1
  >   }.filter { x ->
  >     out.print("filter #{x}")
  >     x > 2
  >   }
  >   out.print("#{printed}")
  >   Ok(())
  > }
  > MORI
  $ mori run walks.mori | tee run.out
  []
    map [] [] []
    filter [] []
    fold 0 
    count 0 find None None
    all true any false true
    some []
    halves [] floats []
    table []
    sums []
    twice [] []
    log []
  [2]
    map [102] [4] [5]
    filter [] [2]
    fold 302 <2>
    count 0 find None None
    all true any true true
    some ["n2"]
    halves ["1"] floats [1.0]
    table [[104]]
    sums [2]
    twice [-98] [-98]
    log ["0"]
  [3, 1, 2, 5, 4]
    map [503, 501, 502, 505, 504] [6, 2, 4, 10, 8] [6, 4, 5, 8, 7]
    filter [3, 1, 5] [2, 4]
    fold 121807 <3><1><2><5><4>
    count 3 find Some(3) Some(30)
    all true any true false
    some ["n3", "n2", "n5", "n4"]
    halves ["1", "2"] floats [1.5, 0.5, 1.0, 2.5, 2.0]
    table [[509, 503, 506, 515, 512], [503, 501, 502, 505, 504], [506, 502, 504, 510, 508], [515, 505, 510, 525, 520], [512, 504, 508, 520, 516]]
    sums [15, 15, 15, 15, 15]
    twice [-497, -499, -498, -495, -496] [-496, -495, -498, -499, -497]
    log ["0,-2,-1,2,1", "2,0,1,4,3", "1,-1,0,3,2", "-2,-4,-3,0,-1", "-1,-3,-2,1,0"]
  [4, 1, 0, 1, 4] [] [2, 4]
  3628800 [[(1, 0)], [(2, 0), (2, 1)], [(3, 0), (3, 1), (3, 2)]]
  [10, 12, 16] none
  [6.75, 4.0] [6.75, 4.0] 2
  [4, 3, 5] Some("fig") ["pear", "fig"]
  ["pear", "apple"] ["pear", "fig", "apple"]
  ["pear has three", "fig has three", "apple has three"]
  map 1
  map 2
  map 3
  filter 2
  filter 3
  filter 4
  [3, 4]
  $ mori build --check-leaks walks.mori && ./walks | diff run.out -
  $ mori build --release walks.mori && ./walks | diff run.out -

A crash's trace has the block's place and the method's call, whether the block became part of
the function around it or the method was given a function by name.

  $ cat > traces.mori <<'MORI'
  > fn risky(_ n: Int) -> Int { 100 / n }
  > fn nested(_ xs: List[Int]) -> List[List[Int]] {
  >   xs.map { x -> xs.map { y -> 100 / (x - y - 1) } }
  > }
  > fn named(_ xs: List[Int]) -> List[Int] { xs.map(risky) }
  > fn picked(_ xs: List[Int]) -> List[Int] { xs.filter { x -> risky(x) > 1 } }
  > fn total(_ xs: List[Int]) -> Int { xs.fold(0) { a, x -> a + risky(x) } }
  > fn after(_ xs: List[Int]) -> Int {
  >   let n = xs.count { x -> x > 1 }
  >   risky(n)
  > }
  > actor Runner {
  >   on run(_ which: Int) -> Int {
  >     match which {
  >       0 -> nested([3, 2, 1]).length()
  >       1 -> named([1, 0]).length()
  >       2 -> picked([1, 0]).length()
  >       3 -> total([1, 0])
  >       _ -> after([1, 0])
  >     }
  >   }
  > }
  > pub fn main(env: Env) -> Result[(), String] {
  >   for which in 0..=4 {
  >     let r = spawn Runner()
  >     env.stdio.print("#{which}: #{try r.run(which)}")
  >   }
  >   Ok(())
  > }
  > MORI
  $ mori run traces.mori 2>&1 | tee run.out
  crash in Runner#1 handling run(_:): division by zero
    at traces.mori:3:31 in a block
    at traces.mori:3:17 in a block
    at traces.mori:3:3 in nested(_:)
    at traces.mori:15:12 in Runner.run(_:)
  0: Err(crashed: division by zero)
  crash in Runner#2 handling run(_:): division by zero
    at traces.mori:1:29 in risky(_:)
    at traces.mori:5:42 in named(_:)
    at traces.mori:16:12 in Runner.run(_:)
  1: Err(crashed: division by zero)
  crash in Runner#3 handling run(_:): division by zero
    at traces.mori:1:29 in risky(_:)
    at traces.mori:6:60 in a block
    at traces.mori:6:43 in picked(_:)
    at traces.mori:17:12 in Runner.run(_:)
  2: Err(crashed: division by zero)
  crash in Runner#4 handling run(_:): division by zero
    at traces.mori:1:29 in risky(_:)
    at traces.mori:7:61 in a block
    at traces.mori:7:36 in total(_:)
    at traces.mori:14:5 in Runner.run(_:)
  3: Err(crashed: division by zero)
  crash in Runner#5 handling run(_:): division by zero
    at traces.mori:1:29 in risky(_:)
    at traces.mori:10:3 in after(_:)
    at traces.mori:14:5 in Runner.run(_:)
  4: Err(crashed: division by zero)
  $ mori build --check-leaks traces.mori && ./traces 2>&1 | diff run.out -

A loop over a list that a built-in makes, which no variable names, steps through it as it does
through any other. A constant that is only a literal is read as that literal.

  $ cat > builtins.mori <<'MORI'
  > const width: Int = 10
  > const huge: Int = 9007199254740993000
  > const scale: Float = 0.5
  > const byte: UInt8 = 200
  > const label: String = "row"
  > const lit: Bool = true
  > 
  > pub fn main(env: Env) -> Result[(), String] {
  >   let out = env.stdio
  >   var seen = 0
  >   for line in "one\ntwo\n\nfour".lines() {
  >     seen = seen + line.length()
  >   }
  >   for c in "héllo".chars() {
  >     if c == "l" { seen = seen + 100 }
  >   }
  >   for part in "a,b,,c".split(",") {
  >     out.print("<#{part}>")
  >   }
  >   for b in "ab\u{e9}".to_utf8().to_list() {
  >     if b > byte { seen = seen + 1000 }
  >   }
  >   for w in [3.5, 1.25].sorted_by({ x -> x }) {
  >     out.print("#{w * scale}")
  >   }
  >   for n in [1, 2, 3, 4].filter({ it % 2 == 0 }) {
  >     seen = seen + n * width
  >   }
  >   for (at, name) in ["x", "y"].enumerate() {
  >     out.print("#{at}#{name}")
  >   }
  >   for key in %{ "k" => 1, "l" => 2 }.keys() {
  >     out.print("#{key.upper()}#{label}")
  >   }
  >   for c in "".chars() {
  >     out.print(c)
  >   }
  >   out.print("#{seen} #{huge} #{lit} #{byte} #{label.length()}")
  >   for w in [1.5, 2.5].map({ it * 2.0 }).take(1) {
  >     out.print("#{w}")
  >   }
  >   Ok(())
  > }
  > MORI
  $ mori run builtins.mori > run.txt
  $ mori build --check-leaks builtins.mori && ./builtins | diff run.txt - && cat run.txt
  <a>
  <b>
  <>
  <c>
  0.625
  1.75
  0x
  1y
  Krow
  Lrow
  270 9007199254740993000 true 200 3
  3.0

Walking bytes directly evaluates the source once and reads unsigned values.
Reassigning the source leaves the walk intact, and a byte can escape into a map.

  $ cat > byte_walk.mori <<'MORI'
  > fn observed(_ env: Env, _ data: Bytes) -> Bytes {
  >   env.stdio.print("source")
  >   data
  > }
  > fn first_high(_ data: Bytes) -> UInt8? {
  >   for b in data.to_list() {
  >     if b.to_int() >= 128 { return Some(b) }
  >   }
  >   None
  > }
  > pub fn main(env: Env) -> Result[(), String] {
  >   var source = <<0, 1, 0x80, 0xff, 2, 3>>
  >   var saved: Map[Int, UInt8] = %{}
  >   for b in observed(env, source).to_list() {
  >     source = <<7>>
  >     continue if b.to_int() == 1
  >     break if b.to_int() == 2
  >     saved[b.to_int()] = b
  >   }
  >   env.stdio.print("#{source.to_hex()} #{saved} #{first_high(<<>>)} #{first_high(<<0, 0xff, 3>>)}")
  >   Ok(())
  > }
  > MORI
  $ mori run byte_walk.mori > expected
  $ mori build --check-leaks byte_walk.mori && ./byte_walk > actual
  $ diff expected actual

  $ cat > byte_sum.mori <<'MORI'
  > var total = 0
  > for b in <<0, 0x80, 0xff>>.to_list() { total += b.to_int() }
  > print("#{total}")
  > MORI
  $ mori build --emit-c byte_sum.mori | grep -oE 'mori_(byte_at|p_bytes_to_list)\(' | sort -u
  mori_byte_at(

A numeric filter retains a prefix of a private buffer. The last rejected
element must stay out of that prefix. Test a named predicate, an early return,
full and sparse outputs, append after shrinking, and the order of effects.

  $ cat > raw_filter.mori <<'MORI'
  > fn nonnegative(_ n: Int8) -> Bool { n >= 0 }
  > fn selected(_ xs: List[UInt64], _ low: UInt64) -> List[UInt64] {
  >   xs.filter { x ->
  >     if x < low { return false }
  >     x.bit_and(1) == 1
  >   }
  > }
  > pub fn main(env: Env) -> Result[(), String] {
  >   let out = env.stdio
  >   let ints: List[Int8] = [-128, 127, 0, -1]
  >   out.print("#{ints.filter(nonnegative)} #{ints}")
  >   let words: List[UInt64] = [0, 0xffffffffffffffff, 3, 4, 7, 8]
  >   out.print("#{selected(words, 4)} #{selected([], 0)}")
  >   let xs = (0..<128).map { i -> UInt16.from(i) }
  >   var few = xs.filter { x -> x == 7 || x == 126 }
  >   let alias = few
  >   few.append(9)
  >   var none = xs.filter { _ -> false }
  >   none.append(5)
  >   let all = xs.filter { _ -> true }
  >   out.print("#{few} #{alias} #{none} #{all == xs}")
  >   let floats = [1.5, -0.0, 2.0, -5.0, 3.5]
  >   let result = floats.filter { x ->
  >     out.print("keep? #{x}")
  >     x >= 0.0
  >   }.map { x ->
  >     out.print("map #{x}")
  >     x * 2.0
  >   }.fold(0.0) { a, b -> a + b }
  >   out.print("#{result} #{floats}")
  >   Ok(())
  > }
  > MORI
  $ mori run raw_filter.mori > expected
  $ mori build --emit-c raw_filter.mori | grep -oE 'mori_list_filter_(put|end)\(' | sort -u
  mori_list_filter_end(
  mori_list_filter_put(
  $ mori build --check-leaks raw_filter.mori && ./raw_filter > actual
  $ diff expected actual
  $ mori build --release raw_filter.mori && ./raw_filter > actual
  $ diff expected actual
