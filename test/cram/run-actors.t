Actors (D0041) run on one scheduler, which gives each its turn. An actor is lowered to Core
as its state's initializer and one function per handler, named by its message. Each takes
the state, then the header's values, then the message's, and gives back the state beside
its result, as a `var self` method does (D0029). A field is the state's field, and a
private function is called with the state and the header, so the state it changes comes
back with its result.

  $ cat > counter.mori <<'MORI'
  > actor Counter(step: Int) {
  >   state count: Int = 0
  > 
  >   on bump() -> Int {
  >     add()
  >     count
  >   }
  > 
  >   fn add() {
  >     count += step
  >   }
  > }
  > 
  > let counter = spawn Counter(step: 2)
  > send counter.bump()
  > print("#{counter.bump()}")
  > MORI
  $ mori dump core counter.mori
  (def @Counter.add
    (fn
      ((state/8 State) (step/9 Int))
      (var
        (self/10 State)
        state/8
        (seq
          (let
            (holder/11 _)
            self/10
            (set self/10 (with.count holder/11 (%+ (.count holder/11) step/9))))
          (tuple self/10 ())))))
  (actor @Counter
    (init (fn ((step/6 Int)) (var (count/7 Int) 0 (record State count/7))))
    (on bump()
      (fn
        ((state/1 State) (step/2 Int))
        (var
          (self/3 State)
          state/1
          (seq
            (let
              (changed/4 _)
              (@Counter.add self/3 step/2)
              (seq (set self/3 (.0 changed/4)) (.1 changed/4)))
            (let (result/5 _) (.count self/3) (tuple self/3 result/5)))))))
  (main
    (let
      (counter/0 Ref[Counter])
      (spawn @Counter 2)
      (seq (cast counter/0 bump()) (%script.print(_:) (%Int.show (call counter/0 bump()))))))

An actor is lowered even when a protocol's default method is waiting to be lowered too.

  $ cat > defaults.mori <<'MORI'
  > protocol Named {
  >   fn name(self) -> String
  >   fn greeting(self) -> String {
  >     "hello, #{self.name()}"
  >   }
  > }
  > 
  > type Cat = { called: String }
  > 
  > impl Named for Cat {
  >   fn name(self) -> String {
  >     self.called
  >   }
  > }
  > 
  > actor Greeter {
  >   on greet(_ cat: Cat) -> String {
  >     cat.greeting()
  >   }
  > }
  > 
  > print(Cat { called: "Ash" }.greeting())
  > let greeter = spawn Greeter()
  > print(greeter.greet(Cat { called: "Moss" }))
  > MORI
  $ mori dump core defaults.mori | grep '^(actor'
  (actor @Greeter
  $ mori run defaults.mori
  hello, Ash
  hello, Moss

A crash ends only the actor that crashed. Its report goes to standard error, and the call
it was handling fails: with `try` the caller gets `Err(Ended(Crashed(reason)))`, which
shows as `crashed: REASON` (D0058). A call sent after the actor ended fails with
`stopped`, and a cast to it is dropped. Other actors keep running. A plain call that fails
crashes its caller with a report naming the actor, the message and the span.

  $ cat > crash.mori <<'MORI'
  > actor Counter {
  >   state count: Int = 0
  > 
  >   on bump() -> Int {
  >     count += 1
  >     count
  >   }
  > }
  > 
  > actor Fragile {
  >   on divide(_ n: Int, by d: Int) -> Int {
  >     n / d
  >   }
  > 
  >   on poke() {
  >     panic("poked")
  >   }
  > }
  > 
  > let counter = spawn Counter()
  > let fragile = spawn Fragile()
  > print("#{fragile.divide(6, by: 3)}")
  > match try fragile.divide(1, by: 0) {
  >   Ok(n)    -> print("got #{n}")
  >   Err(why) -> print("divide failed: #{why}")
  > }
  > print("counter: #{counter.bump()}")
  > match try fragile.divide(6, by: 2) {
  >   Ok(n)    -> print("got #{n}")
  >   Err(why) -> print("after the crash: #{why}")
  > }
  > send fragile.poke()
  > print("counter: #{counter.bump()}")
  > print("#{fragile.divide(1, by: 1)}")
  > print("not reached")
  > MORI
  $ mori run crash.mori
  2
  crash in Fragile#2 handling divide(_:by:): division by zero
    at crash.mori:12:5 in Fragile.divide(_:by:)
  divide failed: crashed: division by zero
  counter: 1
  after the crash: stopped
  counter: 2
  crash: the call to Fragile#2's divide(_:by:) failed: stopped
    at crash.mori:34:10
  [101]

A crash while the actor starts its state ends it before its first message, so a later
call finds it stopped. A call that fails inside a handler crashes that handler's actor, and
its own caller sees why.

  $ cat > cascade.mori <<'MORI'
  > actor Parser {
  >   state seen: Int = 1 / 0
  > 
  >   on parse(_ text: String) -> Int {
  >     seen
  >   }
  > }
  > 
  > actor Front(parser: Ref[Parser]) {
  >   on handle(_ text: String) -> Int {
  >     parser.parse(text) + 1
  >   }
  > }
  > 
  > let front = spawn Front(parser: spawn Parser())
  > match try front.handle("x") {
  >   Ok(n)    -> print("#{n}")
  >   Err(why) -> print("front: #{why}")
  > }
  > MORI
  $ mori run cascade.mori
  crash in Parser#1 starting: division by zero
    at cascade.mori:2:21 in Parser
  crash in Front#2 handling handle(_:): the call to Parser#1's parse(_:) failed: stopped
    at cascade.mori:11:5 in Front.handle(_:)
  front: crashed: the call to Parser#1's parse(_:) failed: stopped

A busy actor cannot starve the rest: every call and loop step counts, and an actor that
has made enough lets the others run. The spinner never stops, and the program ends anyway
when its script does. `async` sends without waiting, and `Task.await_all` gives the results
in the tasks' order. A sleep on a manual clock waits until another process moves it.

  $ cat > busy.mori <<'MORI'
  > import std/time.{ManualClock}
  > 
  > actor Spinner {
  >   /// Never returns: it calls itself forever, in constant stack (D0020).
  >   on spin() {
  >     forever(0)
  >   }
  > 
  >   fn forever(_ n: Int) {
  >     forever(n + 1)
  >   }
  > }
  > 
  > actor Echo {
  >   on echo(_ text: String) -> String {
  >     text
  >   }
  > }
  > 
  > actor Waiter(clock: Clock) {
  >   state start: Instant = clock.now()
  > 
  >   on wait(for span: Duration) -> String {
  >     clock.sleep(for: span)
  >     "woke at #{clock.now() - start}"
  >   }
  > }
  > 
  > let spinner = spawn Spinner()
  > let echo = spawn Echo()
  > send spinner.spin()
  > print(echo.echo("still answering while the spinner spins"))
  > 
  > let time = spawn ManualClock()
  > let waiter = spawn Waiter(clock: time.clock())
  > let start = time.now()
  > let woken = async waiter.wait(for: 3s)
  > time.advance(by: 2s)
  > print("advanced to #{time.now() - start}")
  > time.advance(by: 2s)
  > print(woken.await())
  > 
  > let tasks = [async echo.echo("one"), async echo.echo("two")]
  > print(Task.await_all(tasks).join(", "))
  > MORI
  $ mori run busy.mori
  still answering while the spinner spins
  advanced to 2s
  woke at 4s
  one, two

A sleep that only another process could end, when every process is waiting, would never
end, so it crashes where it sleeps.

  $ cat > stuck.mori <<'MORI'
  > import std/time.{ManualClock}
  > 
  > let time = spawn ManualClock()
  > print("sleeping on a clock nothing moves")
  > time.clock().sleep(for: 1s)
  > print("not reached")
  > MORI
  $ mori run stuck.mori
  sleeping on a clock nothing moves
  crash: this sleep never ends: it waits for a manual clock to move, and every process that could move it is waiting too
    at stuck.mori:5:1
  [101]

A busy actor that never waits does not keep a sleeping process asleep: the end of each slice
wakes those whose time has come, before it looks for a process to run.

  $ cat > starve.mori <<'MORI'
  > actor Spinner {
  >   on spin() { spin_forever(0) }
  > 
  >   fn spin_forever(_ n: Int) { spin_forever(n + 1) }
  > }
  > 
  > let s = spawn Spinner()
  > send s.spin()
  > env.clock.sleep(for: 10ms)
  > print("main woke")
  > MORI
  $ mori run starve.mori
  main woke

A `Ref` to a protocol reaches whichever actor it refers to. `?.` sends only when there is
a `Ref`. A private function can be piped to, and called inside another's arguments. Messages
from one sender arrive in the order they were sent, so the cast's notes come before the
call that reads them. A `Ref` shows as its actor's name and number, and equals only itself
(D0064).

  $ cat > paths.mori <<'MORI'
  > protocol Counts {
  >   on bump(by step: Int) -> Int
  > }
  > 
  > actor Tally(start: Int): Counts {
  >   state total: Int = start
  >   state log: List[String] = []
  > 
  >   on bump(by step: Int) -> Int {
  >     note("bump #{step}")
  >     total = add(double(step))
  >     total
  >   }
  > 
  >   on history() -> String {
  >     log.join("; ")
  >   }
  > 
  >   on note_twice(_ text: String) {
  >     text |> note
  >     note(text)
  >   }
  > 
  >   fn double(_ n: Int) -> Int {
  >     note("double #{n}")
  >     n * 2
  >   }
  > 
  >   fn add(_ n: Int) -> Int {
  >     total + n
  >   }
  > 
  >   fn note(_ text: String) {
  >     log.append(text)
  >   }
  > }
  > 
  > fn bump_all(_ counters: List[Ref[Counts]]) -> List[Int] {
  >   counters.map { it.bump(by: 1) }
  > }
  > 
  > let a = spawn Tally(start: 10)
  > let b = spawn Tally(start: 100)
  > print("#{bump_all([a, b])}")
  > let maybe: Ref[Tally]? = Some(a)
  > let none: Ref[Tally]? = None
  > print("#{maybe?.bump(by: 5)} #{none?.bump(by: 5)}")
  > send a.note_twice("cast")
  > a.note_twice("plain")
  > print(a.history())
  > print("#{a} #{b} #{a == a} #{a == b}")
  > MORI
  $ mori run paths.mori
  [12, 102]
  Some(22) None
  bump 1; double 1; bump 5; double 5; cast; cast; plain; plain
  Tally#1 Tally#2 true false

Scheduling is deterministic: two runs of each actor program in the corpus print the same
thing, standard error included.

  $ ex=$(cd ../../examples && pwd)
  $ twice() {
  >   for i in 1 2; do
  >     (cd "$(mktemp -d)" && env -i "$(command -v mori)" run "$ex/$1.mori" < "$ex/$1.in" > "$OLDPWD/$1.$i" 2>&1)
  >   done
  >   cmp -s "$1.1" "$1.2" || { echo "$1 differs between runs:"; diff "$1.1" "$1.2"; }
  > }
  $ twice rate-limiter
  $ twice kv-store
  $ twice job-queue
  $ twice traffic-light
