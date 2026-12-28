Limits on calls (D0152), built as run: each program prints the same both ways, standard error
and exit status included.

  $ both() {
  >   mori run "$1.mori" > run.txt 2>&1; echo "[$?]" >> run.txt
  >   mori build --check-leaks "$1.mori" || return 1
  >   ./"$1" > built.txt 2>&1; echo "[$?]" >> built.txt
  >   diff run.txt built.txt && cat built.txt
  > }

  $ cat > store.mori <<'MORI'
  > let clock = env.clock
  > actor Store(clock: Clock) {
  >   state n: Int = 0
  >   on add(_ k: Int) -> Int {
  >     n += k
  >     n
  >   }
  >   on slow(_ d: Duration) -> Int {
  >     clock.sleep(for: d)
  >     n += 100
  >     n
  >   }
  > }
  > let store = spawn Store(clock: clock)
  > let limit = 20ms
  > print("#{store.add(1) within 1m}")
  > print("#{store.add(1) within 1m + 5}")
  > print("#{store.add(1) within limit * 1000 + 5}")
  > print("#{2 * store.add(1) within 1m}")
  > print("#{try store.slow(80ms) within limit}")
  > print("#{try store.slow(1ms) within 1m}")
  > let late = async store.slow(60ms) within limit * 2
  > let fine = async store.slow(1ms) within 2500000h
  > print("#{fine.await()}")
  > print("#{7 |> store.add() within 1m}")
  > let some: Ref[Store]? = Some(store)
  > print("#{some?.add(1) within 1m} #{(some?.add(1) within 1m) ?? 0}")
  > print("#{(try store.add(1) within 0s) == Err(Timeout)} #{store.add(0)}")
  > if store.add(1) within limit * 1000 > 3 { print("head") }
  > let within = 3
  > fn f(within limit: Int) -> Int {
  >   limit + 1
  > }
  > print("#{f(within: within)}")
  > late.await()
  > MORI
  $ both store
  1
  7
  8
  8
  Err(timed out)
  Ok(204)
  404
  411
  Some(412) 413
  true 414
  head
  4
  crash: the call to Store#1's slow(_:) timed out after 40ms
    at store.mori:35:1
  [101]

A handler's name and labels may be long, and the crash has all of them.

  $ cat > long.mori <<'MORI'
  > actor Slow(clock: Clock) {
  >   on answer_the_question_that_was_asked(
  >     with_a_label_that_goes_on a: Int,
  >     and_another_that_goes_on_for_longer_than_the_first b: Int,
  >     and_a_third_so_that_a_line_is_not_enough_for_them c: Int,
  >   ) -> Int {
  >     clock.sleep(for: 1h)
  >     a + b + c
  >   }
  > }
  > let slow = spawn Slow(clock: env.clock)
  > slow.answer_the_question_that_was_asked(
  >   with_a_label_that_goes_on: 1,
  >   and_another_that_goes_on_for_longer_than_the_first: 2,
  >   and_a_third_so_that_a_line_is_not_enough_for_them: 3,
  > ) within 5ms
  > MORI
  $ both long
  crash: the call to Slow#1's answer_the_question_that_was_asked(with_a_label_that_goes_on:and_another_that_goes_on_for_longer_than_the_first:and_a_third_so_that_a_line_is_not_enough_for_them:) timed out after 5ms
    at long.mori:12:1
  [101]

A call that names no limit waits 5 s, and says so. Only the built program waits here;
simulate.t has the interpreter's.

  $ cat > usual.mori <<'MORI'
  > actor Slow(clock: Clock) {
  >   on answer() { clock.sleep(for: 1h) }
  > }
  > spawn Slow(clock: env.clock).answer()
  > MORI
  $ mori build usual.mori && ./usual
  crash: the call to Slow#1's answer() timed out after 5s; `within` after a call sets another limit
    at usual.mori:4:1
  [101]

A limit may be longer than the system lets a program wait at once: macOS stops at three years. Here
nothing but that limit and the input can end the wait.

  $ cat > years.mori <<'MORI'
  > actor Slow(clock: Clock) {
  >   on answer() -> Int {
  >     clock.sleep(for: 2500000h)
  >     1
  >   }
  > }
  > let answer = async spawn Slow(clock: env.clock).answer() within 2500000h
  > print("#{stdin.read_line()}")
  > MORI
  $ mori build years.mori
  $ (sleep 0.3; echo hello) | mori run years.mori
  Some("hello")
  $ (sleep 0.3; echo hello) | ./years
  Some("hello")
