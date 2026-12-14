A crash prints where it happened, then where each call it was inside was made, innermost
first, each with the function it is in. A module's `main` is called by the runtime, so the
trace ends at the line in `main`.

  $ cat > shop.mori <<'MORI'
  > module Shop
  > 
  > type Cart = { prices: List[Int] }
  > 
  > fn Cart.item(self, at index: Int) -> Int {
  >   self.prices[index]
  > }
  > 
  > fn Cart.total(self) -> Int {
  >   var sum = 0
  >   for i in 0..=self.prices.length() {
  >     sum += self.item(at: i)
  >   }
  >   sum
  > }
  > 
  > pub fn main(env: Env) -> Result[(), String] {
  >   let cart = Cart { prices: [3, 4, 5] }
  >   env.stdio.print("#{cart.total()}")
  >   Ok(())
  > }
  > MORI
  $ mori run shop.mori
  crash: index 3 is out of bounds for a list of length 3
    at shop.mori:6:3 in Cart.item(at:)
    at shop.mori:12:12 in Cart.total()
    at shop.mori:19:22 in main(_:)
  [101]

A function a built-in calls back, such as `map`'s block, was called from where the
program called the built-in. A script's statements show no function.

  $ cat > scaled.mori <<'MORI'
  > fn scale(_ n: Int) -> Int {
  >   n * 4_611_686_018_427_387_904
  > }
  > 
  > let scaled = [0, 1, 2].map { n -> scale(n) }
  > print("#{scaled}")
  > MORI
  $ mori run scaled.mori
  crash: integer overflow
    at scaled.mori:2:3 in scale(_:)
    at scaled.mori:5:35 in a block
    at scaled.mori:5:14
  [101]

Recursion repeats a line, which the trace writes once with a count. Recursion that never
ends crashes once a million calls are open (D0073).

  $ cat > deep.mori <<'MORI'
  > fn down(_ n: Int) -> Int {
  >   panic("reached the bottom") if n == 0
  >   down(n - 1) + 1
  > }
  > 
  > print("#{down(100)}")
  > MORI
  $ mori run deep.mori
  crash: reached the bottom
    at deep.mori:2:3 in down(_:)
    at deep.mori:3:3 in down(_:) (100 times)
    at deep.mori:6:10
  [101]

  $ cat > forever.mori <<'MORI'
  > fn forever(_ n: Int) -> Int {
  >   forever(n + 1) + 1
  > }
  > 
  > print("#{forever(0)}")
  > MORI
  $ mori run forever.mori
  crash: the stack overflowed: more than 1000000 calls inside one another
    at forever.mori:2:3 in forever(_:) (1000000 times)
    at forever.mori:5:10
  [101]

A function's call to itself in tail position starts it again in the same frame (D0020),
so each of these runs past the limit: a generic function's dictionary, a function that
gives `()`, a call at the end of `||`, a method, and `return` from inside a loop. Every
argument is computed before any replaces a parameter, as `fib` needs. A crash inside one
shows the function once.

  $ cat > tail.mori <<'MORI'
  > fn fib(_ n: Int, _ a: Int, _ b: Int) -> Int {
  >   if n == 0 { a } else { fib(n - 1, b, a + b) }
  > }
  > 
  > fn last[T: Show](_ xs: List[T], at i: Int, shown: String) -> String {
  >   return shown if i >= xs.length()
  >   last(xs, at: i + 1, shown: "#{xs[i]}")
  > }
  > 
  > fn tick(_ n: Int) {
  >   if n > 0 {
  >     tick(n - 1)
  >   }
  > }
  > 
  > fn odd(_ n: Int) -> Bool {
  >   n == 1 || (n > 1 && odd(n - 2))
  > }
  > 
  > type Counter = { start: Int }
  > 
  > fn Counter.down(self, _ n: Int) -> Int {
  >   match n {
  >     0 -> self.start
  >     _ -> self.down(n - 1)
  >   }
  > }
  > 
  > fn spin(_ n: Int) -> Int {
  >   for _ in 0..<2 {
  >     return spin(n - 1) if n > 0
  >   }
  >   n
  > }
  > 
  > fn down(_ n: Int) -> Int {
  >   if n == 0 { [1][2] } else { down(n - 1) }
  > }
  > 
  > let deep = 1000001
  > tick(deep)
  > print("#{fib(90, 0, 1)} #{last((0..<deep).map { it }, at: 0, shown: "")}")
  > print("#{odd(2 * deep + 1)} #{Counter { start: 5 }.down(deep)} #{spin(deep)}")
  > print("#{down(deep)}")
  > MORI
  $ mori run tail.mori
  2880067194370816120 1000000
  true 5 0
  crash: index 2 is out of bounds for a list of length 1
    at tail.mori:37:15 in down(_:)
    at tail.mori:44:10
  [101]

A `var self` method's call to itself on `self` is in tail position too: it gives back the
call's changed `self` and value as they are. One that ends with another method, a call
through a field of `self`, or a call on another variable still keeps what each changed.

  $ cat > tally.mori <<'MORI'
  > type Tally = { count: Int, log: List[Int] }
  > 
  > fn Tally.add(var self, _ n: Int) {
  >   if n > 0 {
  >     self.count += 1
  >     self.add(n - 1)
  >   }
  > }
  > 
  > fn Tally.drain(var self, _ n: Int) -> Int {
  >   for _ in 0..<2 {
  >     return self.drain(n - 1) if n > 0
  >   }
  >   self.count
  > }
  > 
  > fn Tally.note(var self, _ n: Int) -> Int {
  >   self.log.append(n)
  >   self.count += n
  >   self.count
  > }
  > 
  > fn Tally.twice(var self, _ n: Int) -> Int {
  >   self.note(n)
  >   self.note(n)
  > }
  > 
  > fn Tally.first(var self) -> Int {
  >   self.log.remove(at: 0)
  > }
  > 
  > fn Tally.other(var self, _ n: Int) -> Int {
  >   var other = Tally { count: 100, log: [] }
  >   other.note(n)
  > }
  > 
  > var t = Tally { count: 0, log: [] }
  > t.add(1000001)
  > print("#{t.count} #{t.drain(1000001)}")
  > print("#{t.twice(5)} #{t.log} #{t.first()} #{t.log} #{t.other(7)} #{t.count} #{t.log}")
  > MORI
  $ mori run tally.mori
  1000001 1000001
  1000011 [5, 5] 5 [5] 107 1000011 [5]

A crash in a derived function points into the derive, at the field's copy (D0034).

  $ cat > ratio.mori <<'MORI'
  > protocol Ratio {
  >   fn ratios(self) -> List[Int]
  > }
  > 
  > derive Ratio for T {
  >   fn ratios(self) -> List[Int] {
  >     var out: List[Int] = []
  >     comptime for field in T.fields {
  >       out.append(100 / field.get(self))
  >     }
  >     out
  >   }
  > }
  > 
  > type Mix = { a: Int, b: Int } derive(Ratio)
  > 
  > print("#{Mix { a: 4, b: 0 }.ratios()}")
  > MORI
  $ mori run ratio.mori
  crash: division by zero
    at ratio.mori:9:18 in Mix.ratios (impl Ratio)
    at ratio.mori:17:10
  [101]
