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
