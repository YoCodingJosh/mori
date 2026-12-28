`within` after a message to an actor says how long the caller waits (D0152). It belongs to the
send, inside `try` and `async`, and its limit is a product, so what follows with `+`, `>` or `??`
works on the answer.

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
  > print("#{(store.add(1) within 1m) + 5}")
  > print("#{(store.add(1) within limit * 1000) + 5}")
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
  $ mori fmt --check store.mori
  $ mori run store.mori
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

A limit is an expression of the run, on the run's clock, so `simulate` replays it. A call without
`within` waits 5 s, and its crash says what changes that. A limit does not reach the calls that
the handler makes, and an actor that has ended fails the call before any limit does.

  $ cat > limits.mori <<'MORI'
  > actor Worker(clock: Clock) {
  >   on work(for span: Duration) -> Int {
  >     clock.sleep(for: span)
  >     42
  >   }
  > }
  > actor Front(worker: Ref[Worker]) {
  >   on ask(for span: Duration) -> Int { worker.work(for: span) within 20s }
  > }
  > simulate(runs: 1) { sim ->
  >   let front = spawn Front(worker: spawn Worker(clock: sim.clock))
  >   let started = sim.clock.now()
  >   print("#{front.ask(for: 19s) within 1m} after #{sim.clock.now() - started}")
  >   print("#{try front.ask(for: 15s) within 1s} after #{sim.clock.now() - started}")
  >   print("#{try front.ask(for: 30s) within 2m} after #{sim.clock.now() - started}")
  >   print("#{try front.ask(for: 1s) within 2m}")
  >   front.ask(for: 15s)
  > }
  > MORI
  $ mori run limits.mori
  42 after 19s
  Err(timed out) after 20s
  Err(crashed: the call to Worker#1's work(for:) timed out after 20s) after 54s
  Err(stopped)
  crash in Front#2 handling ask(for:): the call to Worker#1's work(for:) timed out after 20s
    at limits.mori:8:39 in Front.ask(for:)
  crash: the call to Front#2's ask(for:) failed: stopped
    in run 1 of 1 (seed c3817c016ba4ff30); `mori run --seed c3817c016ba4ff30 limits.mori` replays it
    at limits.mori:17:3 in a block
    at limits.mori:10:1
  [101]

`within` is no keyword. It has its meaning only after a call, on the line where the call ends.

  $ cat > names.mori <<'MORI'
  > type Fence = { within: Int }
  > fn inside(_ x: Int, within: Int) -> Bool { x < within }
  > let within = 3
  > let fence = Fence { within }
  > print("#{inside(2, within)} #{inside(fence.within, within: within)}")
  > MORI
  $ mori run names.mori
  true false

The tree has the limit beside the call, inside `try`.

  $ echo 'let x = try store.get(1) within limit * 2 + 3' > tree.mori
  $ mori parse tree.mori
  (let x (+ (try (within (call (. store get) 1) (* limit 2))) 3))

What nothing waits for takes no limit, and a limit is a `Duration`.

  $ cat > bad.mori <<'MORI'
  > actor Store {
  >   on save() {}
  >   on get(_ k: Int) -> Int? { None }
  > }
  > let store = spawn Store()
  > fn work() {}
  > work() within 1s
  > send store.save() within 1s
  > store.save() within 5
  > let task = async store.save()
  > task.await() within 1s
  > let a = try store.get(1) within 1s?
  > store.missing() within 1s
  > MORI
  $ mori check bad.mori
  error[E0128]: `within` needs a message to an actor
   --> bad.mori:7:8
    |
  7 | work() within 1s
    |        ^^^^^^^^^ this call is not a message
    = note: `within` says how long to wait for an actor to handle a message, as `store.save() within 500ms`; a function always runs to its end
    = help: remove the limit
  
  error[E0128]: `send` does not wait, so it takes no `within`
   --> bad.mori:8:19
    |
  8 | send store.save() within 1s
    |                   ^^^^^^^^^ nothing waits here
    = note: `send` goes on at once, and never learns whether the message was handled; without `send`, the call waits
    = help: remove the limit
  
  error[E0057]: expected `Duration`, found an integer
   --> bad.mori:9:21
    |
  9 | store.save() within 5
    |                     ^ an integer literal
    = note: an integer literal has an integer type; a Float is written `2.0` and a Decimal `2d`
  
  error[E0128]: `within` needs a message to an actor
    --> bad.mori:11:14
     |
  11 | task.await() within 1s
     |              ^^^^^^^^^ this call is not a message
     = note: a task keeps the limit its message was sent with, as `async store.save() within 500ms`
     = help: remove the limit
  
  error[E0069]: `?` needs an `Option` or a `Result`, found `Duration`
    --> bad.mori:12:33
     |
  12 | let a = try store.get(1) within 1s?
     |                                 ^^^
     = note: `?` returns a `None` or an `Err` from the function as it is
     = help: remove the `?`
  
  error[E0083]: `Store` has no handler `missing`
    --> bad.mori:13:7
     |
  13 | store.missing() within 1s
     |       ^^^^^^^
  
  [1]

  $ cat > worse.mori <<'MORI'
  > actor Store {
  >   on get(_ k: Int) -> Int? { None }
  > }
  > let store = spawn Store()
  > let a = store.get(1)? within 1s
  > store within 1s
  > store.get(1)
  >   within 1s
  > MORI
  $ mori check worse.mori
  error[E0022]: expected the end of the statement, found `within`
   --> worse.mori:5:23
    |
  5 | let a = store.get(1)? within 1s
    |                       ^^^^^^
    = note: `within` comes right after a message to an actor, before any `?`, as `(try store.get(key) within 1s)?`
  
  error[E0022]: expected the end of the statement, found `within`
   --> worse.mori:6:7
    |
  6 | store within 1s
    |       ^^^^^^
    = note: `within` comes right after a message to an actor, before any `?`, as `(try store.get(key) within 1s)?`
  
  error[E0041]: unknown name `within`
   --> worse.mori:8:3
    |
  8 |   within 1s
    |   ^^^^^^
  
  error[E0022]: expected the end of the statement, found `1s`
   --> worse.mori:8:10
    |
  8 |   within 1s
    |          ^^
    = note: `within` goes on the line where its call ends
  
  [1]

A fix that adds `?` puts the parentheses that it needs.

  $ cat > unused.mori <<'MORI'
  > actor Store {
  >   on save() -> Result[Int, String] { Ok(1) }
  > }
  > fn both(store: Ref[Store]) -> Result[Int, String] {
  >   store.save()
  >   store.save() within 1s
  >   Ok(2)
  > }
  > MORI
  $ mori check --json unused.mori | grep replacement | tr -s ' '
   "replacement": "?"
   "replacement": "let _ = "
   "replacement": "("
   "replacement": ")?"
   "replacement": "let _ = "

The formatter keeps the limit on the line where the call ends.

  $ cat > long.mori <<'MORI'
  > let x = try some_long_receiver_name.some_long_handler_name(first_argument_value, second_argument_value) within base_limit * 2
  > let y = store.add( 1 )   within    1s   // why
  > let z = (store.a() within 1s).foo() within 1s  *  2 + 3
  > MORI
  $ mori fmt long.mori && cat long.mori
  let x = try some_long_receiver_name.some_long_handler_name(
    first_argument_value,
    second_argument_value,
  ) within base_limit * 2
  let y = store.add(1) within 1s // why
  let z = ((store.a() within 1s).foo() within 1s * 2) + 3

A limit is a product, so a `+` after it adds to the reply. The formatter shows that, and the program
does what it did.

  $ cat > sums.mori <<'MORI'
  > actor Worker {
  >   on estimate() -> Duration {
  >     20ms
  >   }
  > }
  > let worker = spawn Worker()
  > let a = worker.estimate() within 1s + 500ms
  > let b = worker.estimate() within (1s + 500ms)
  > print("#{a} #{b}")
  > MORI
  $ mori run sums.mori
  520ms 20ms
  $ mori fmt sums.mori && grep within sums.mori
  let a = (worker.estimate() within 1s) + 500ms
  let b = worker.estimate() within (1s + 500ms)
  $ mori fmt --check sums.mori && mori run sums.mori
  520ms 20ms
