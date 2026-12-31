D0073's traces include direct calls, a function passed as a value, and a block
called back by a primitive. The block was called from the map. The runtime's
own call of a module's main has no site to show.

  $ cat > trace.mori <<'MORI'
  > module Trace
  > fn invoke(_ f: (Int) -> Int, _ n: Int) -> Int { f(n) }
  > fn left(_ n: Int) -> Int {
  >   panic("two\nlines") if n == 0
  >   right(n - 1)
  > }
  > fn right(_ n: Int) -> Int { left(n - 1) }
  > fn down(_ n: Int) -> Int {
  >   if n == 0 { [1][2] } else { down(n - 1) }
  > }
  > pub fn main(env: Env) -> Result[(), String] {
  >   let n = match env.args.get(0) {
  >     None -> 2
  >     Some("deep") -> 30
  >     Some("key") -> %{"short" => 1}["x".repeat(1500)]
  >     Some(_) -> down(1000001)
  >   }
  >   let result = [n].map { invoke(left, it) }
  >   env.stdio.print("#{result}")
  >   Ok(())
  > }
  > MORI
  $ mori build --check-leaks trace.mori
  $ ./trace
  crash: two
    lines
    at trace.mori:4:3 in left(_:)
    at trace.mori:7:29 in right(_:)
    at trace.mori:5:3 in left(_:)
    at trace.mori:2:49 in invoke(_:_:)
    at trace.mori:18:26 in a block
    at trace.mori:18:16 in main(_:)
  [101]

Mutual recursion leaves distinct lines. Keep the same two ends as the interpreter.

  $ mori run trace.mori deep >run.txt 2>&1
  [101]
  $ ./trace deep >built.txt 2>&1
  [101]
  $ diff run.txt built.txt
  $ tail -5 built.txt
    ... 14 more calls
    at trace.mori:5:3 in left(_:)
    at trace.mori:2:49 in invoke(_:_:)
    at trace.mori:18:26 in a block
    at trace.mori:18:16 in main(_:)

The key and its message survive even when they run past a kilobyte.

  $ mori run trace.mori key >run.txt 2>&1
  [101]
  $ ./trace key >built.txt 2>&1
  [101]
  $ diff run.txt built.txt

A self tail call restarts its function without adding another frame (D0020).

  $ ./trace tail
  crash: index 2 is out of bounds for a list of length 1
    at trace.mori:9:15 in down(_:)
    at trace.mori:12:11 in main(_:)
  [101]

The argument can be small enough for the fast copy while the remaining call
budget is too small. Keep the last allowed frame and the full repeated site.

  $ cat > depth.mori <<'MORI'
  > fn count(_ n: Int) -> Int {
  >   return 0 if n == 0
  >   count(n - 1) + 1
  > }
  > print("#{count(999999)}")
  > print("#{count(1000000)}")
  > MORI
  $ mori build --release --check-leaks depth.mori
  $ ./depth
  999999
  crash: the stack overflowed: more than 1000000 calls inside one another
    at depth.mori:3:3 in count(_:) (1000000 times)
    at depth.mori:6:10
  [101]

A short recursion propagating a Result can expose one step per positive
literal count. The second call shares the last two steps of the first.
Zero, larger and dynamic counts still call the original function. A crash
at zero sees the caller and each of the three calls that led to it.

  $ cat > count.mori <<'MORI'
  > fn add(_ x: Int, _ n: Int) -> Result[Int, String] {
  >   if n == 0 {
  >     if x < 0 { return Err("bad #{x}") }
  >     if x == 0 { panic("zero") }
  >     return Ok(x)
  >   }
  >   let inner = add(x, n - 1)?
  >   Ok(inner + n)
  > }
  > let x = env.args.get(0)?.to_int() ?? 1
  > print("#{add(x, 3)}")
  > print("#{add(-1, 2)}")
  > print("#{add(x, 0)}")
  > print("#{add(x, 13)}")
  > print("#{add(2, x)}")
  > MORI
  $ mori build --release --emit-c count.mori | grep -c '^static .*_down_add(.*) {'
  3
  $ mori build --release --check-leaks count.mori
  $ ./count 5
  Ok(11)
  Err("bad -1")
  Ok(5)
  Ok(96)
  Ok(17)
  $ mori run count.mori 0 >run.txt 2>&1
  [101]
  $ ./count 0 >built.txt 2>&1
  [101]
  $ diff run.txt built.txt

A different step size or a binding used again after the guard keeps the
original body. The nonzero arm can still return an error.

  $ cat > skip.mori <<'MORI'
  > fn skip(_ n: Int) -> Result[Int, String] {
  >   if n == 0 { return Ok(1) }
  >   if n < 0 { return Err("negative") }
  >   let inner = skip(n - 2)?
  >   Ok(inner + n)
  > }
  > fn use_test(_ n: Int) -> Result[Int, String] {
  >   let zero = 0
  >   let done = n == zero
  >   if done { return Ok(2) }
  >   let inner = use_test(n - 1)?
  >   if done { return Err("done") }
  >   Ok(inner + n + zero)
  > }
  > print("#{skip(4)}")
  > print("#{skip(3)}")
  > print("#{use_test(4)}")
  > MORI
  $ mori build --release --emit-c skip.mori | grep -c '^static .*_down_'
  0
  [1]
  $ mori build --release --check-leaks skip.mori
  $ ./skip
  Ok(7)
  Err("negative")
  Ok(12)
