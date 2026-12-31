Small values held as their fields (D0135). A constructor's value, a record or a tuple that is
only taken apart, changed, passed around a loop or returned needs no block, so the compiler
makes none. This program puts one in every place it can be: returned through `?`, matched on,
updated in a loop, put in a list after all, given by a closure, and made by generic code.

  $ cat > fields.mori <<'MORI'
  > type Fail =
  >   | Neg(Int)
  >   | Text(String)
  >   | Both(Int, String)
  >   | Empty
  >   derive(Eq, Show)
  > 
  > type Vec = { x: Float, y: Float, z: Float } derive(Eq, Show)
  > type Stats = { count: Int, names: List[String], best: Option[String] } derive(Eq, Show)
  > type Tree =
  >   | Leaf
  >   | Node(Tree, Int, Tree)
  > 
  > type Turn =
  >   | North
  >   | East
  >   | South
  >   | West
  >   derive(Eq, Show)
  > 
  > fn check(_ n: Int) -> Result[Int, Fail] {
  >   if n < 0 { return Err(Neg(n)) }
  >   if n == 7 { return Err(Text("seven #{n}")) }
  >   if n == 8 { return Err(Both(n, "eight")) }
  >   if n == 9 { return Err(Empty) }
  >   Ok(n * 2)
  > }
  > 
  > fn twice(_ n: Int) -> Result[Int, Fail] {
  >   let a = check(n)?
  >   let b = check(a)?
  >   Ok(a + b)
  > }
  > 
  > fn told(_ r: Result[Int, Fail]) -> String {
  >   match r {
  >     Ok(v) -> "ok #{v}"
  >     Err(Neg(n)) -> "neg #{n}"
  >     Err(Text(t)) -> "text #{t}"
  >     Err(Both(n, t)) -> "both #{n} #{t}"
  >     Err(Empty) -> "empty"
  >   }
  > }
  > 
  > fn split(_ xs: List[Int]) -> (List[Int], List[Int]) {
  >   var a: List[Int] = []
  >   var b: List[Int] = []
  >   for x in xs {
  >     if x % 2 == 0 { a = a.appended(x) } else { b = b.appended(x) }
  >   }
  >   (a, b)
  > }
  > 
  > fn divmod(_ a: Int, _ b: Int) -> (Int, Int) { (a / b, a % b) }
  > 
  > fn label(_ n: Int) -> (String, Float) {
  >   if n > 2 { return ("big", 1.5) }
  >   ("small #{n}", n.to_float())
  > }
  > 
  > fn along(_ t: Float) -> Vec { Vec { x: t, y: t * 2.0, z: 1.0 } }
  > 
  > fn length(_ t: Float) -> Float {
  >   let v = along(t)
  >   let w = along(v.y)
  >   (v.x * w.x + v.y * w.y + v.z * w.z).sqrt()
  > }
  > 
  > fn walk(_ n: Int) -> Vec {
  >   var v = Vec { x: 0.0, y: 0.0, z: 0.0 }
  >   for i in 0..<n {
  >     v.x = v.x + 1.0
  >     if i % 2 == 0 { v = { ..v, y: v.y + v.x } }
  >   }
  >   v
  > }
  > 
  > fn gather(_ n: Int) -> Stats {
  >   var s = Stats { count: 0, names: [], best: None }
  >   for i in 0..<n {
  >     s.count = s.count + 1
  >     s.names = s.names.appended("n#{i}")
  >     if i % 3 == 1 { s.best = Some("best #{i}") }
  >   }
  >   s
  > }
  > 
  > fn largest(_ xs: List[Int]) -> Option[Int] {
  >   var best: Option[Int] = None
  >   for x in xs {
  >     match best {
  >       None -> { best = Some(x) }
  >       Some(b) -> { if x > b { best = Some(x) } }
  >     }
  >   }
  >   best
  > }
  > 
  > fn longest(_ xs: List[String]) -> Option[String] {
  >   var best: Option[String] = None
  >   for x in xs {
  >     match best {
  >       None -> { best = Some(x) }
  >       Some(b) -> { if x.length() > b.length() { best = Some(x) } }
  >     }
  >   }
  >   best
  > }
  > 
  > fn wrap[T](_ x: T, _ yes: Bool) -> Option[T] { if yes { Some(x) } else { None } }
  > 
  > fn grow(_ t: Tree, _ n: Int) -> Tree {
  >   match t {
  >     Leaf -> Node(Leaf, n, Leaf)
  >     Node(l, v, r) -> if n < v { Node(grow(l, n), v, r) } else { Node(l, v, grow(r, n)) }
  >   }
  > }
  > 
  > fn pop(_ t: Tree) -> Option[(Int, Tree)] {
  >   match t {
  >     Leaf -> None
  >     Node(Leaf, v, r) -> Some((v, r))
  >     Node(l, v, r) -> match pop(l) {
  >       Some((least, rest)) -> Some((least, Node(rest, v, r)))
  >       None -> None
  >     }
  >   }
  > }
  > 
  > fn turn(_ t: Turn) -> Turn {
  >   match t {
  >     North -> East
  >     East -> South
  >     South -> West
  >     West -> North
  >   }
  > }
  > 
  > fn facing(_ n: Int) -> Turn {
  >   var t = North
  >   for _ in 0..<n { t = turn(t) }
  >   t
  > }
  > 
  > fn small(_ n: Int) -> Result[UInt8, String] {
  >   if n > 255 { return Err("#{n} is too big") }
  >   Ok(UInt8.from(n))
  > }
  > 
  > fn half(_ x: Float) -> Option[Float] { if x > 1.0 { Some(x / 2.0) } else { None } }
  > 
  > fn halves(_ x: Float) -> Int {
  >   var n = 0
  >   var at = x
  >   for _ in 0..<1000 {
  >     match half(at) {
  >       Some(y) -> { at = y }
  >       None -> { return n }
  >     }
  >     n = n + 1
  >   }
  >   n
  > }
  > 
  > fn many(_ n: Int) -> (Int, String, Float, List[Int], Bool) { (n, "#{n}", 0.5, [n, n], n > 1) }
  > 
  > fn always(_ n: Int) -> Result[Int, String] { Ok(n + 1) }
  > 
  > fn kept(_ n: Int) -> List[Result[Int, Fail]] {
  >   var out: List[Result[Int, Fail]] = []
  >   for i in 0..<n {
  >     let r = check(i)
  >     match r {
  >       Ok(v) -> { if v > 4 { out = out.appended(r) } }
  >       Err(_) -> { out = out.appended(r) }
  >     }
  >   }
  >   out
  > }
  > 
  > fn again(_ n: Int) -> (Result[Int, Fail], String) {
  >   let r = twice(n)
  >   let t = told(r)
  >   (r, t)
  > }
  > 
  > fn said(_ n: Int) -> String {
  >   let (r, t) = again(n)
  >   match r {
  >     Ok(_) -> t
  >     Err(_) -> "failed: #{t}"
  >   }
  > }
  > 
  > pub fn main(env: Env) -> Result[(), String] {
  >   for n in [-1, 0, 3, 4, 7, 8, 9] {
  >     env.stdio.print("#{n}: #{told(twice(n))} #{said(n)}")
  >   }
  >   let (even, odd) = split([1, 2, 3, 4, 5])
  >   env.stdio.print("#{even} #{odd} #{divmod(17, 5)}")
  >   let (q, r) = divmod(29, 4)
  >   env.stdio.print("#{q} #{r}")
  >   for n in 1..=3 {
  >     let (s, f) = label(n)
  >     env.stdio.print("#{s} #{f + 0.25}")
  >   }
  >   env.stdio.print("#{length(1.5)} #{walk(5)} #{walk(5).y}")
  >   let s = gather(6)
  >   env.stdio.print("#{s.count} #{s.names} #{s.best}")
  >   env.stdio.print("#{gather(2)}")
  >   env.stdio.print("#{largest([3, 9, 2])} #{largest([])} #{longest(["a", "ccc", "bb"])}")
  >   match wrap(4611686018427387905, true) {
  >     Some(n) -> env.stdio.print("wide #{n}")
  >     None -> env.stdio.print("none")
  >   }
  >   match wrap("text", false) {
  >     Some(n) -> env.stdio.print(n)
  >     None -> env.stdio.print("none")
  >   }
  >   var t = Leaf
  >   for n in [5, 2, 8, 1, 9, 3] { t = grow(t, n) }
  >   for _ in 0..<7 {
  >     match pop(t) {
  >       Some((least, rest)) -> {
  >         env.stdio.print("least #{least}")
  >         t = rest
  >       }
  >       None -> env.stdio.print("no more")
  >     }
  >   }
  >   env.stdio.print("#{facing(5)} #{facing(2) == South} #{small(200)} #{small(300)}")
  >   match small(77) {
  >     Ok(b) -> env.stdio.print("byte #{b.wrapping_add(200)}")
  >     Err(e) -> env.stdio.print(e)
  >   }
  >   env.stdio.print("#{halves(100.0)} #{many(2)}")
  >   let (a, b, c, d, e) = many(3)
  >   env.stdio.print("#{a} #{b} #{c} #{d} #{e}")
  >   match always(4) {
  >     Ok(n) -> env.stdio.print("always #{n}")
  >     Err(e) -> env.stdio.print(e)
  >   }
  >   for r in kept(11) { env.stdio.print("kept #{told(r)}") }
  >   let checks = [1, -5, 8].map({ n -> check(n) })
  >   env.stdio.print("#{checks}")
  >   let fs = [1, 2].map({ n -> divmod(n * 10, 3) })
  >   env.stdio.print("#{fs}")
  >   Ok(())
  > }
  > MORI
  $ mori run fields.mori > run.txt
  $ mori build --check-leaks fields.mori && ./fields > built.txt
  $ diff run.txt built.txt
  $ cat built.txt
  -1: neg -1 failed: neg -1
  0: ok 0 ok 0
  3: ok 18 ok 18
  4: both 8 eight failed: both 8 eight
  7: text seven 7 failed: text seven 7
  8: both 8 eight failed: both 8 eight
  9: empty failed: empty
  [2, 4] [1, 3, 5] (3, 2)
  7 1
  small 1 1.25
  small 2 2.25
  big 1.75
  4.847679857416329 Vec { x: 5.0, y: 9.0, z: 0.0 } 9.0
  6 ["n0", "n1", "n2", "n3", "n4", "n5"] Some("best 4")
  Stats { count: 2, names: ["n0", "n1"], best: Some("best 1") }
  Some(9) None Some("ccc")
  wide 4611686018427387905
  none
  least 1
  least 2
  least 3
  least 5
  least 8
  least 9
  no more
  East true Ok(200) Err("300 is too big")
  byte 21
  7 (2, "2", 0.5, [2, 2], true)
  3 3 0.5 [3, 3] true
  always 5
  kept ok 6
  kept ok 8
  kept ok 10
  kept ok 12
  kept text seven 7
  kept both 8 eight
  kept empty
  kept ok 20
  [Ok(2), Err(Neg(-5)), Err(Both(8, "eight"))]
  [(3, 1), (6, 2)]

A function gives its result as fields, one set for each constructor it may give, when a caller
takes it apart. What `twice` gives is passed on, and `walk`'s record is shown whole, so they give
blocks.

  $ mori dump native fields.mori | grep -E '^f[0-9]+ (check|twice|label|along|walk|wrap|pop|always|small|half|again)\(' |
  > sed -E 's#/[0-9]+##g; s/^f[0-9]+ //'
  twice(n:int):
  label(n:int) -> (tuple value float):
  walk(n:int):
  wrap(x yes:imm) -> (con#0 value)|(con#1):
  pop(t) -> (con#0 value)|(con#1):
  small(n:int) -> (con#0 uint8)|(con#1 value):
  always(n:int) -> (con#0 int):
  check(n:int) -> (con#0 int)|(con#1 value):
  again(n:int) -> (tuple value value):
  along(t:float) -> (record float float float):
  half(x:float) -> (con#0 float)|(con#1):

An `Ok` returned through each call is a tag and a number, and no block is made for it or for
the number.

  $ cat > step.mori <<'MORI'
  > type Failure = | Low(Int)
  > 
  > fn step(_ depth: Int, _ x: UInt64) -> Result[UInt64, Failure] {
  >   if x == 0 { return Err(Low(depth)) }
  >   if depth == 0 { return Ok(x) }
  >   let inner = step(depth - 1, x.wrapping_mul(3))?
  >   Ok(inner.bit_xor(x))
  > }
  > 
  > match step(3, 5) {
  >   Ok(n) -> print("#{n}")
  >   Err(Low(depth)) -> print("low at #{depth}")
  > }
  > MORI
  $ mori build step.mori && ./step
  160
  $ mori dump native step.mori | grep -A 40 ' step(' | sed -E 's#/[0-9]+##g'
  f1 step(depth:int x:uint64) -> (con#0 uint64)|(con#1 value):
    let lit:uint64 = 0
    let p:imm = (%== x lit)
    if p:
      let made = (con#0 depth)
      let made:(con#1 value) = (con#1 made)
      return made
    else:
      jump L1()
    join L1():
      let lit:int = 0
      let p:imm = (%== depth lit)
      if p:
        let made:(con#0 uint64) = (con#0 x)
        return made
      else:
        jump L2()
      join L2():
        let lit:int = 1
        let p:int = (%- depth lit)
        let lit:uint64 = 3
        let p:uint64 = (%UInt64.wrapping_mul(_:) x lit)
        let r:(con#0 uint64)|(con#1 value) = (call f1 p p)
        switch r:
        case #0:
          let field:uint64 = r.0
          let token = (reset r)
          dec token
          jump L3(field)
        case #1:
          return r
        join L3(result:uint64):
          let p:uint64 = (%UInt64.bit_xor(_:) result x)
          let made:(con#0 uint64) = (con#0 p)
          return made

A list in a record held so is still changed in place: the record gives it up first (D0128).

  $ cat > gather.mori <<'MORI'
  > type Seen = { words: List[Int], sum: Int }
  > 
  > fn gather(_ n: Int) -> Seen {
  >   var seen = Seen { words: [], sum: 0 }
  >   for i in 0..<n {
  >     seen.words = seen.words.appended(i)
  >     seen.sum = seen.sum + i
  >   }
  >   seen
  > }
  > 
  > let seen = gather(100000)
  > print("#{seen.words.length()} #{seen.sum}")
  > MORI
  $ mori build --check-leaks gather.mori && ./gather
  100000 4999950000
  $ mori dump native gather.mori | grep -A 22 ' gather(' | sed -E 's#/[0-9]+##g'
  f1 gather(n:int) -> (record value int):
    let p = (%List.of)
    let lit:int = 0
    let made:(record value int) = (record p lit)
    let lit:int = 0
    let empty:imm = (%>= lit n)
    if empty:
      jump L1(made)
    else:
      let one:int = 1
      let last:int = (%- n one)
      jump L2(lit made)
      join L2(i:int seen:(record value int)):
        let field = seen.0
        let seen:(record value int) = (vacate seen.0 field)
        let p = (%List.appended(_:) field i)
        let updated:(record value int) = (update seen.0 p)
        let field:int = updated.1
        let p:int = (%+ field i)
        let updated:(record value int) = (update updated.1 p)
        jump L3(updated)
        join L3(seen:(record value int)):
          let at_end:imm = (%== i last)

A function takes such a value as its fields too, when all its callers have it so, and a
built-in that gives an `Option` makes no block for it: `ages.get(k)` gives the value or nothing.
A function used as a value, and one that shows or stores what it takes, still takes a block.

  $ cat > passed.mori <<'MORI'
  > type Vec = { x: Float, y: Float } derive(Show)
  > type Name = { first: String, last: String, age: Int } derive(Show)
  > type Shape =
  >   | Circle(Float)
  >   | Rect(Float, Float)
  >   | Dot
  >   derive(Show)
  > 
  > fn plus(_ a: Vec, _ b: Vec) -> Vec { Vec { x: a.x + b.x, y: a.y + b.y } }
  > fn times(_ a: Vec, _ k: Float) -> Vec { Vec { x: a.x * k, y: a.y * k } }
  > fn size(_ a: Vec) -> Float { (a.x * a.x + a.y * a.y).sqrt() }
  > 
  > fn area(_ s: Shape) -> Float {
  >   match s {
  >     Circle(r) -> r * r * 3.0
  >     Rect(w, h) -> w * h
  >     Dot -> 0.0
  >   }
  > }
  > 
  > fn full(_ n: Name) -> String { "#{n.first} #{n.last}" }
  > fn older(_ n: Name, _ by: Int) -> Name { { ..n, age: n.age + by } }
  > fn name(_ i: Int) -> Name { Name { first: "f#{i}", last: "l#{i}", age: i } }
  > 
  > fn both(_ i: Int) -> String {
  >   let n = name(i)
  >   let a = full(n)
  >   let m = older(n, 3)
  >   "#{a} #{full(n)} #{m.age} #{n.last} #{full(m)}"
  > }
  > 
  > fn drain(_ s: (Int, String), _ left: Int) -> String {
  >   let (n, t) = s
  >   if left == 0 { return "#{n} #{t}" }
  >   drain((n + left, "#{t}#{left}"), left - 1)
  > }
  > 
  > fn swap(_ p: (String, String), _ left: Int) -> String {
  >   let (a, b) = p
  >   if left == 0 { return "#{a}|#{b}" }
  >   swap((b, a), left - 1)
  > }
  > 
  > fn orElse(_ o: Option[Int], _ d: Int) -> Int {
  >   match o {
  >     Some(n) -> n
  >     None -> d
  >   }
  > }
  > 
  > fn describe(_ r: Result[Int, String]) -> String {
  >   match r {
  >     Ok(n) -> "got #{n}"
  >     Err(e) -> "no: #{e}"
  >   }
  > }
  > 
  > fn parse(_ t: String) -> Result[Int, String] {
  >   let n = t.to_int().ok_or("bad #{t}")?
  >   if n > 100 { return Err("big") }
  >   Ok(n)
  > }
  > 
  > fn sum(_ ts: List[String]) -> Result[Int, String] {
  >   var total = 0
  >   for t in ts { total = total + parse(t)? }
  >   Ok(total)
  > }
  > 
  > fn show(_ o: Option[Int]) -> String { "#{o}" }
  > 
  > pub fn main(env: Env) -> Result[(), String] {
  >   env.stdio.print("#{size(plus(times(Vec { x: 1.0, y: 2.0 }, 2.0), Vec { x: 1.0, y: -4.0 }))}")
  >   let v = plus(Vec { x: 1.0, y: 2.0 }, Vec { x: 0.5, y: 0.5 })
  >   env.stdio.print("#{v} #{size(v)}")
  >   env.stdio.print("#{area(Circle(2.0))} #{area(Rect(2.0, 3.5))} #{area(Dot)}")
  >   let shapes = [Circle(1.0), Dot, Rect(1.0, 1.0)]
  >   env.stdio.print("#{shapes.map(area)} #{shapes.map({ s -> area(s) })}")
  >   env.stdio.print(both(4))
  >   env.stdio.print(drain((0, "a"), 5))
  >   env.stdio.print(swap(("left", "right"), 3))
  >   let ages = %{"ann" => 31, "bob" => 42}
  >   let words = %{"a" => "apple", "b" => "bear"}
  >   for k in ["ann", "bob", "cat"] {
  >     match ages.get(k) {
  >       Some(n) -> env.stdio.print("#{k} #{n + 1}")
  >       None -> env.stdio.print("no #{k}")
  >     }
  >   }
  >   match words.get("b") {
  >     Some(w) -> env.stdio.print(w)
  >     None -> env.stdio.print("?")
  >   }
  >   match words.get("z") {
  >     Some(w) -> env.stdio.print(w)
  >     None -> env.stdio.print("?")
  >   }
  >   env.stdio.print("#{words.get("a")} #{orElse(ages.get("ann"), 0)} #{orElse(ages.get("x"), -1)}")
  >   let ints = [5, 3, 9]
  >   let floats = [1.5, 0.5]
  >   let bytes: List[UInt8] = [7, 200]
  >   let texts = ["one", "three"]
  >   let empty: List[Float] = []
  >   for i in [-1, 0, 1, 2, 3] {
  >     match ints.get(i) { Some(n) -> env.stdio.print("i#{n}")
  >       None -> env.stdio.print("i-")
  >     }
  >     match floats.get(i) { Some(n) -> env.stdio.print("f#{n + 0.25}")
  >       None -> env.stdio.print("f-")
  >     }
  >     match bytes.get(i) { Some(n) -> env.stdio.print("b#{n.wrapping_add(100)}")
  >       None -> env.stdio.print("b-")
  >     }
  >     match texts.get(i) { Some(n) -> env.stdio.print("t#{n}")
  >       None -> env.stdio.print("t-")
  >     }
  >   }
  >   match empty.last() { Some(n) -> env.stdio.print("#{n}")
  >     None -> env.stdio.print("empty")
  >   }
  >   match floats.last() { Some(n) -> env.stdio.print("#{n * 2.0}")
  >     None -> env.stdio.print("empty")
  >   }
  >   match texts.last() { Some(n) -> env.stdio.print(n)
  >     None -> env.stdio.print("empty")
  >   }
  >   match bytes.max() { Some(n) -> env.stdio.print("max #{n}")
  >     None -> env.stdio.print("none")
  >   }
  >   match floats.min() { Some(n) -> env.stdio.print("min #{n + 1.0}")
  >     None -> env.stdio.print("none")
  >   }
  >   match ints.index_of(9) { Some(n) -> env.stdio.print("at #{n}")
  >     None -> env.stdio.print("none")
  >   }
  >   match ints.find({ n -> n > 100 }) { Some(n) -> env.stdio.print("found #{n}")
  >     None -> env.stdio.print("none")
  >   }
  >   match "2.5".to_float() { Some(x) -> env.stdio.print("#{x * 2.0}")
  >     None -> env.stdio.print("none")
  >   }
  >   match "x9".to_int() { Some(x) -> env.stdio.print("#{x * 2}")
  >     None -> env.stdio.print("not a number")
  >   }
  >   match "4611686018427387905".to_int() { Some(x) -> env.stdio.print("wide #{x}")
  >     None -> env.stdio.print("none")
  >   }
  >   match /\w\d+/.find("ab12") { Some(m) -> env.stdio.print(m.text())
  >     None -> env.stdio.print("none")
  >   }
  >   env.stdio.print("#{describe(sum(["1", "2", "39"]))} #{describe(sum(["1", "x"]))} #{describe(sum(["101"]))}")
  >   env.stdio.print("#{ints.get(1)} #{floats.get(1)} #{bytes.get(1)} #{ints.last()} #{"7".to_int()} #{show("8".to_int())}")
  >   env.stdio.print("#{ints.get(0).map({ n -> n * 2 })} #{ints.get(7).map({ n -> n * 2 })}")
  >   let kept = [ints.get(0), ints.get(9)]
  >   env.stdio.print("#{kept}")
  >   Ok(())
  > }
  > MORI
  $ mori run passed.mori > run.txt
  $ mori build --check-leaks passed.mori && ./passed > built.txt
  $ diff run.txt built.txt
  $ cat built.txt
  3.0
  Vec { x: 1.5, y: 2.5 } 2.9154759474226504
  12.0 7.0 0.0
  [3.0, 0.0, 1.0] [3.0, 0.0, 1.0]
  f4 l4 f4 l4 7 l4 f4 l4
  15 a54321
  right|left
  ann 32
  bob 43
  no cat
  bear
  ?
  Some("apple") 31 -1
  i-
  f-
  b-
  t-
  i5
  f1.75
  b107
  tone
  i3
  f0.75
  b44
  tthree
  i9
  f-
  b-
  t-
  i-
  f-
  b-
  t-
  empty
  1.0
  three
  max 200
  min 1.5
  at 2
  none
  5.0
  not a number
  wide 4611686018427387905
  b12
  got 42 no: bad x no: big
  Some(3) Some(0.5) Some(200) Some(9) Some(7) Some(8)
  Some(10) None
  [Some(5), None]

One that only reads its parameter borrows the fields, marked `&`, as it would a block.

  $ mori dump native passed.mori | grep -E '^f[0-9]+ (plus|times|area|drain|swap|orElse|show|describe|full|older|parse|name)\(' | grep -v self |
  > sed -E 's#/[0-9]+##g; s/^f[0-9]+ //'
  times(a:(record float float) k:float) -> (record float float):
  plus(a:(record float float) b:(record float float)):
  area(&s) -> float:
  drain(s:(tuple int value) left:int):
  swap(p:(tuple value value) left:int):
  orElse(&o:(con#0 value)|(con#1) d:int) -> int:
  describe(&r:(con#0 int)|(con#1 value)):
  show(o):
  name(i:int) -> (record value value int):
  full(&n:(record value value int)):
  older(n:(record value value int) by:int) -> (record value value int):
  parse(&t) -> (con#0 int)|(con#1 value):

What two callers hold in different ways, here a plain `Int` and one read from a map, meets as a
Mori value. Then the function owns it, so that the number made one for the call is dropped.

  $ cat > mixed.mori <<'MORI'
  > fn turn(_ a: Int?, _ b: Int?, _ left: Int) -> Int {
  >   if left == 0 {
  >     return match a {
  >       Some(n) -> n
  >       None -> -1
  >     }
  >   }
  >   turn(b, a, left - 1)
  > }
  > 
  > let wide = %{"a" => 4611686018427387905}
  > print("#{turn("4611686018427387906".to_int(), wide.get("a"), 3)} #{turn(None, wide.get("b"), 4)}")
  > MORI
  $ mori build --check-leaks mixed.mori && ./mixed
  4611686018427387905 -1
  $ mori dump native mixed.mori | grep ' turn(' | sed -E 's#/[0-9]+##g'
  f1 turn(a:(con#0 value)|(con#1) b:(con#0 value)|(con#1) left:int) -> int:

Several Int fields can share a tag test. The first shift leaves the original list alone.
The second keeps one element shared and crosses the small Int limits in both directions.

  $ cat > points.mori <<'MORI'
  > type Point = { x: Int, y: Int, dx: Int, dy: Int } derive(Show)
  > fn shift(_ points: List[Point]) -> List[Point] {
  >   var ps = points
  >   for i in 0..<ps.length() {
  >     let p = ps[i]
  >     let x = p.x + p.dx
  >     let y = p.y + p.dy
  >     ps[i] = Point { x, y, dx: -p.dx, dy: -p.dy }
  >   }
  >   ps
  > }
  > let edge = 4611686018427387903
  > let original = [
  >   Point { x: 4, y: -8, dx: 1, dy: 3 },
  >   Point { x: 0, y: 2, dx: edge + 1, dy: 1 },
  >   Point { x: -8, y: 10, dx: -1, dy: 0 },
  >   Point { x: edge, y: -edge - 1, dx: 1, dy: -1 },
  >   Point { x: edge + 1, y: 0, dx: -2, dy: edge + 3 },
  > ]
  > let first = shift(original)
  > print("#{original} #{first}")
  > let kept = first[0]
  > let second = shift(first)
  > print("#{kept} #{second}")
  > MORI
  $ mori build --emit-c points.mori | grep -c 'mori_is_small(MORI_FIELDS'
  2
  $ mori run points.mori > run.txt
  $ mori build --check-leaks points.mori && ./points > built.txt
  $ diff run.txt built.txt

A checked operation between two reads still crashes at its own site.

  $ cat > overflow.mori <<'MORI'
  > type Pair = { x: Int, y: Int }
  > fn read(_ ps: List[Pair]) -> Int {
  >   let p = ps[0]
  >   let first = p.x * 4
  >   first + p.y
  > }
  > print("#{read([Pair { x: 4611686018427387903, y: -1 }])}")
  > MORI
  $ mori run overflow.mori > run.txt 2>&1
  [101]
  $ mori build --release --check-leaks overflow.mori
  $ ./overflow > built.txt 2>&1
  [101]
  $ diff run.txt built.txt && head -2 built.txt
  crash: integer overflow
    at overflow.mori:4:15 in read(_:)

Several passes over the same prefix can keep the records as plain Int fields.
Exercise both sides of the pass threshold, empty prefixes, untouched suffixes,
a wide integer, an alias of the list and two shared elements. Each counter
takes part in the calculation.

  $ cat > sweep.mori <<'MORI'
  > type Pair = { x: Int, y: Int } derive(Show)
  > fn visit(_ a: List[Pair], _ n: Int, _ passes: Int) -> List[Pair] {
  >   var ps = a
  >   for step in 0..<passes {
  >     for i in 0..<n {
  >       let p = ps[i]
  >       var x = p.x + i
  >       let y = p.y + step
  >       if x < 0 { x = -x }
  >       ps[i] = Pair { x, y }
  >     }
  >   }
  >   ps
  > }
  > let large = 4611686018427387903
  > let p = Pair { x: -large, y: large }
  > let original = [p, p, Pair { x: large + 10, y: -large - 100 }]
  > for passes in [0, 2, 7, 8, 12] {
  >   for n in [-1, 0, 1, 2, 3] {
  >     let first = visit(original, n, passes)
  >     let kept = first[1]
  >     let second = visit(first, n, passes)
  >     print("#{original} #{kept} #{second}")
  >   }
  > }
  > MORI
  $ mori build --emit-c sweep.mori | grep -c 'records = '
  1
  $ mori run sweep.mori > expected
  $ mori build --check-leaks sweep.mori && ./sweep > actual
  $ diff expected actual

With a changing prefix or a read of a neighbor, a visit needs its ordinary
list operations. The list's own length, however, is invariant.

  $ sed 's/0\.\.<n/0..<ps.length()/' sweep.mori > whole.mori
  $ mori build --emit-c whole.mori | grep -c 'records = '
  1
  $ mori run whole.mori > expected
  $ mori build --check-leaks whole.mori && ./whole > actual
  $ diff expected actual
  $ sed 's/0\.\.<n/0..<step/' sweep.mori > changing.mori
  $ sed 's/let p = ps\[i\]/let p = ps[0]/' sweep.mori > neighbor.mori
  $ for f in changing neighbor; do mori build --emit-c "$f.mori" | grep -c 'records = ' || true; done
  0
  0

Overflow in a later pass and a read past the end still fail at the same
source sites. The bounds failure takes the ordinary path.

  $ sed '/^let large/,$d' sweep.mori > wide.mori
  $ echo 'print("#{visit([Pair { x: 0, y: 9223372036854775797 }], 1, 20)}")' >> wide.mori
  $ sed 's/1, 20/2, 20/' wide.mori > short.mori
  $ for f in wide short; do
  >   mori run "$f.mori" > expected 2>&1 || test "$?" = 101 || exit 1
  >   mori build --release --check-leaks "$f.mori" || exit 1
  >   "./$f" > actual 2>&1 || test "$?" = 101 || exit 1
  >   diff expected actual || exit 1
  >   head -1 actual
  > done
  crash: integer overflow
  crash: index 1 is out of bounds for a list of length 1
