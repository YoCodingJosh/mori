`mori build --explain-loops` says which loops that add up Float searches run several at a time,
and why others do not (D0141).

  $ cat > loops.mori <<'MORI'
  > const most: Int = 50
  > 
  > fn steps(cr: Float, ci: Float, limit: Int) -> Int {
  >   var x = 0.0
  >   var y = 0.0
  >   for i in 0..<limit {
  >     return i if x * x + y * y > 4.0
  >     let next = x * x - y * y + cr
  >     y = 2.0 * x * y + ci
  >     x = next
  >   }
  >   limit
  > }
  > 
  > fn halvings(_ start: Float, _ limit: Int) -> Int {
  >   var x = start
  >   for i in 0..<limit {
  >     return i if x < 1.0
  >     x = x / 2.0
  >   }
  >   limit
  > }
  > 
  > fn roots(_ start: Float, _ limit: Int) -> Int {
  >   var x = start
  >   for i in 0..<limit {
  >     return i if x < 1.5
  >     x = x.sqrt()
  >   }
  >   limit
  > }
  > 
  > fn first(_ limit: Int, _ start: Float) -> Int {
  >   var x = start
  >   for i in 0..<limit {
  >     return i if x > 9.0
  >     x += 1.0
  >   }
  >   limit
  > }
  > 
  > fn sums(_ n: Int) -> Int {
  >   let at = n.to_float() * 0.01
  >   var total = 0
  >   for j in 0..<n { total += steps(at, ci: j.to_float() * 0.01, limit: 200) }
  >   for j in 0..<n { total += steps(at, ci: j.to_float() * 0.01, limit: most) }
  >   for j in 0..<n { total += steps(at, ci: j.to_float() * 0.01, limit: n) }
  >   for j in 0..<n { total += steps(at, ci: j.to_float() * 0.01, limit: 1000) }
  >   for j in 0..<n { total += halvings(j.to_float(), 60) }
  >   for j in 0..<n { total += roots(j.to_float(), 60) }
  >   for j in 0..<n { total += first(60, j.to_float()) }
  >   for j in 0..<n { total += 2 * steps(at, ci: j.to_float() * 0.01, limit: 200) }
  >   for j in 0..<n { total += steps(total.to_float(), ci: j.to_float() * 0.01, limit: 200) }
  >   for j in 0..<n {
  >     if j % 2 == 0 { total += steps(at, ci: j.to_float(), limit: 200) }
  >   }
  >   for j in 0..<n {
  >     break if total > 100000
  >     total += steps(at, ci: j.to_float() * 0.01, limit: 200)
  >   }
  >   for x in [0.1, 0.2, 0.3] { total += steps(x, ci: 0.0, limit: 200) }
  >   total
  > }
  > 
  > print("#{sums(40)}")
  > MORI
  $ mori build --explain-loops loops.mori
  loops.mori:45:29 in sums(_:): batched: `steps` runs 8 at a time
  loops.mori:46:29 in sums(_:): batched: `steps` runs 8 at a time
  loops.mori:47:29 in sums(_:): not batched: the limit is not written as a number, or a constant that is one
  loops.mori:48:29 in sums(_:): not batched: the limit is not from 1 to 256
  loops.mori:49:29 in sums(_:): not batched: `halvings` uses `/`, and only `+`, `-` and `*` are batched
  loops.mori:50:29 in sums(_:): not batched: `roots` uses `Float.sqrt()`, and only `+`, `-` and `*` are batched
  loops.mori:51:29 in sums(_:): not batched: `first` takes more than Floats and then a limit
  loops.mori:52:33 in sums(_:): not batched: the loop does more than compute Floats for the call and add its result to a total
  loops.mori:53:29 in sums(_:): not batched: the call depends on the total so far
  loops.mori:55:30 in sums(_:): not batched: the loop does more than compute Floats for the call and add its result to a total
  loops.mori:59:14 in sums(_:): not batched: the loop does more than compute Floats for the call and add its result to a total
  loops.mori:61:39 in sums(_:): not batched: the loop does not simply step through a range to its end
  $ ls
  loops.mori

It says what the C does: the loops it calls batched are those with a batch in them.

  $ mori build --explain-loops loops.mori | grep -c ': batched'
  2
  $ mori build --emit-c loops.mori | grep -c 'MORI_SEARCH('
  2
  $ mori run loops.mori > run.txt
  $ mori build --check-leaks loops.mori && ./loops | diff run.txt -

A program that calls C has none, since C can see how Floats are computed.

  $ { printf 'extern "C" from "m" {\n  fn cbrt(_ x: Float) -> Float\n}\n'; cat loops.mori; } > calls.mori
  $ echo 'print("#{unsafe { cbrt(8.0) }}")' >> calls.mori
  $ mori build --explain-loops calls.mori | sed 's/.*: not/not/' | sort | uniq -c | sed 's/^ *//'
  12 not batched: the program uses C functions, which could see Floats computed ahead of time

A program without such a loop says so, as does a file that cannot be built.

  $ echo 'print("hi")' > hi.mori
  $ mori build --explain-loops hi.mori
  no loop adds up Float searches
  $ echo 'print(1)' > wrong.mori
  $ mori build --explain-loops wrong.mori 2>&1 | head -1
  error[E0057]: expected `String`, found an integer
