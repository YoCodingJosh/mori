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
