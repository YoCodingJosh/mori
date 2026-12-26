Actors, built as run (M17). Each process runs on a stack of its own, so one that waits for
a message, a reply or time keeps its place, and the next ready process runs. A busy one lets
the others run once it has made its slice of calls and loop steps. Built and run, each
program prints the same, standard error and exit status included. Each builds with leak
checks, which also check that only the process whose heap a block is in counts it. A crash
abandons the frames of the handler it ends, so what such a process left is excused.

The interpreter runs one process at a time, and a built program run with `MORI_THREADS=1`
does too, in the same order, so the two print the same. Each case runs again on four
threads (D0111), and prints the same there, but for some whose output
depends on which of two processes that are ready at once runs first, so `ordered` runs
them on one thread only.

  $ both() {
  >   mori run "$1.mori" > run.txt 2>&1; echo "[$?]" >> run.txt
  >   mori build --check-leaks "$1.mori" || return 1
  >   MORI_THREADS=1 ./"$1" > built.txt 2>&1; echo "[$?]" >> built.txt
  >   diff run.txt built.txt || return 1
  >   if [ -z "$one" ]; then
  >     MORI_THREADS=4 ./"$1" > threads.txt 2>&1; echo "[$?]" >> threads.txt
  >     diff built.txt threads.txt || return 1
  >   fi
  >   cat built.txt
  > }
  $ one=
  $ ordered() {
  >   one=1; both "$1"; s=$?; one=; return $s
  > }

An otherwise pure recursion still counts calls towards the process's slice.
It must keep the scheduler ticks in both single- and multithreaded runs.

  $ cat > scheduled.mori <<'MORI'
  > fn ways(_ n: Int) -> Int {
  >   if n <= 1 { n } else { ways(n - 1) + ways(n - 2) }
  > }
  > actor Worker {
  >   on run(_ n: Int) -> Int { ways(n) }
  > }
  > let worker = spawn Worker()
  > print("#{worker.run(12)}")
  > MORI
  $ mori build --release --emit-c scheduled.mori > scheduled.c
  $ sed -n '/_ways(.*) {$/,/^}/p' scheduled.c | grep -c 'mori_tick()'
  1
  $ grep -c 'return .*_recur(' scheduled.c
  0
  [1]
  $ both scheduled
  144
  [0]

A plain send waits until its message is handled, whatever the handler returns, and so `try` and
`async` work on any message (D0148). A handler without `->` replies `()`, not its last value.

  $ cat > created.mori <<'MORI'
  > actor Store {
  >   on save() {
  >     dbg("saved")
  >     "saved".is_empty()
  >   }
  >   on lose() {
  >     panic("the disk is full")
  >   }
  > }
  > let store = spawn Store()
  > store.save()
  > print("201 Created")
  > let reply: () = store.save()
  > let maybe: Ref[Store]? = Some(store)
  > let none: Ref[Store]? = None
  > print("#{maybe?.save() == Some(reply)} #{none?.save() == None}")
  > let saving = [async store.save(), async store.save()]
  > print("#{Task.await_all(saving).length()} saved")
  > print("#{(try store.save()) == Ok(())}")
  > match try store.lose() {
  >   Ok(_) -> print("kept")
  >   Err(e) -> print("not saved: #{e}")
  > }
  > store.save()
  > print("never printed")
  > MORI
  $ both created
  [created.mori:3] "saved" = "saved"
  201 Created
  [created.mori:3] "saved" = "saved"
  [created.mori:3] "saved" = "saved"
  true true
  [created.mori:3] "saved" = "saved"
  [created.mori:3] "saved" = "saved"
  2 saved
  [created.mori:3] "saved" = "saved"
  true
  crash in Store#1 handling lose(): the disk is full
    at created.mori:7:5 in Store.lose()
  not saved: crashed: the disk is full
  crash: the call to Store#1's save() failed: stopped
    at created.mori:24:1
  [101]

A handler takes the state, then the header's values and the message's, and gives back the
state beside its result. A `send` waits for nothing.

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
  $ both counter
  4
  [0]

A protocol's dictionary is a constant computed the first time it is read, and every actor
reads it without counting it (D0108).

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
  $ both defaults
  hello, Ash
  hello, Moss
  [0]

A crash ends only the actor that crashed. The call it was handling fails, and so does a
call sent after it ended. A call that fails inside a handler crashes that handler's actor.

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
  $ both crash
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
  $ ordered cascade
  crash in Parser#1 starting: division by zero
    at cascade.mori:2:21 in Parser
  crash in Front#2 handling handle(_:): the call to Parser#1's parse(_:) failed: stopped
    at cascade.mori:11:5 in Front.handle(_:)
  front: crashed: the call to Parser#1's parse(_:) failed: stopped
  [0]

A crash inside a callback, here `List.map`'s, has the handler's calls in its trace and no
others: each process keeps its own.

  $ cat > callback.mori <<'MORI'
  > actor Divider {
  >   on split(_ total: Int, among counts: List[Int]) -> List[Int] {
  >     counts.map { total / it }
  >   }
  > }
  > 
  > let d = spawn Divider()
  > print("#{d.split(12, among: [1, 2, 3])}")
  > match try d.split(12, among: [4, 0]) {
  >   Ok(parts) -> print("#{parts}")
  >   Err(why)  -> print("split failed: #{why}")
  > }
  > MORI
  $ both callback
  [12, 6, 4]
  crash in Divider#1 handling split(_:among:): division by zero
    at callback.mori:3:18 in a block
    at callback.mori:3:5 in Divider.split(_:among:)
  split failed: crashed: division by zero
  [0]

A spinner that never stops cannot starve the rest, since self tail calls count. A sleep on a
manual clock waits until another process moves it, and one that nothing can end crashes
where it sleeps.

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
  $ ordered busy
  still answering while the spinner spins
  advanced to 2s
  woke at 4s
  one, two
  [0]

  $ cat > stuck.mori <<'MORI'
  > import std/time.{ManualClock}
  > 
  > let time = spawn ManualClock()
  > print("sleeping on a clock nothing moves")
  > time.clock().sleep(for: 1s)
  > print("not reached")
  > MORI
  $ both stuck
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
  $ both starve
  main woke
  [0]

A `Ref` to a protocol reaches whichever actor it refers to; one sender's messages arrive in
order; a `Ref` shows as its actor's name and number, and equals only itself.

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
  $ both paths
  [12, 102]
  Some(22) None
  bump 1; double 1; bump 5; double 5; cast; cast; plain; plain
  Tally#1 Tally#2 true false
  [0]

A sleep on the program's clock lets the others run, the main process included, and
`Task.await_all` gives the results in the tasks' order.

  $ cat > naps.mori <<'MORI'
  > actor Napper(clock: Clock, name: String) {
  >   state naps: Int = 0
  > 
  >   on nap(for span: Duration) -> String {
  >     let start = clock.now()
  >     clock.sleep(for: span)
  >     naps += 1
  >     "#{name} slept #{naps} time(s), long enough: #{clock.now() - start >= span}"
  >   }
  > }
  > 
  > let a = spawn Napper(clock: env.clock, name: "a")
  > let b = spawn Napper(clock: env.clock, name: "b")
  > let tasks = [async a.nap(for: 30ms), async b.nap(for: 10ms), async a.nap(for: 10ms)]
  > var sum = 0
  > for i in 0..<100000 {
  >   sum += i
  > }
  > print("main counted to #{sum} meanwhile")
  > print(Task.await_all(tasks).join("\n"))
  > MORI
  $ both naps
  main counted to 4999950000 meanwhile
  a slept 1 time(s), long enough: true
  b slept 1 time(s), long enough: true
  a slept 2 time(s), long enough: true
  [0]

A call times out 5 seconds after it was sent (D0087). The reply that comes later is
dropped, and the actor goes on to its next message.

  $ cat > late.mori <<'MORI'
  > import std/time.{ManualClock}
  > 
  > actor Slow(clock: Clock) {
  >   on answer() -> Int {
  >     clock.sleep(for: 1s)
  >     42
  >   }
  > }
  > 
  > let time = spawn ManualClock()
  > let slow = spawn Slow(clock: time.clock())
  > match try slow.answer() {
  >   Ok(n)    -> print("first: #{n}")
  >   Err(why) -> print("first: #{why}")
  > }
  > let second = async slow.answer()
  > time.advance(by: 1s)
  > time.advance(by: 1s)
  > print("second: #{second.await()}")
  > MORI
  $ ordered late
  first: timed out
  second: 42
  [0]

Each actor in a chain of 200 waits for the next one's reply, each on its own stack.

  $ cat > chain.mori <<'MORI'
  > actor Link(next: Ref[Link]?, depth: Int) {
  >   on depth() -> Int {
  >     match next {
  >       Some(n) -> n.depth() + 1
  >       None    -> depth
  >     }
  >   }
  > }
  > 
  > var last: Ref[Link]? = None
  > for i in 0..<200 {
  >   last = Some(spawn Link(next: last, depth: i))
  > }
  > match last {
  >   Some(l) -> print("the chain is #{l.depth()} links long")
  >   None    -> print("no chain")
  > }
  > MORI
  $ both chain
  the chain is 199 links long
  [0]

A value that crosses to another process leaves nothing the sender still counts: what the
sender held alone moves, and what it shares with something it keeps is copied. That holds
for messages, replies, closures and a long chain of constructors, and for a Task sent on to
an actor that awaits a call it did not make.

  $ cat > kept.mori <<'MORI'
  > type Chain =
  >   | Link(Int, Chain)
  >   | End
  > 
  > type Order = { id: Int, items: List[String], notes: Map[String, String] }
  > 
  > fn chain(_ n: Int) -> Chain {
  >   var c = End
  >   for i in 0..<n {
  >     c = Link(i, c)
  >   }
  >   c
  > }
  > 
  > fn sum(_ c: Chain) -> Int { added(c, 0) }
  > 
  > fn added(_ c: Chain, _ total: Int) -> Int {
  >   match c {
  >     Link(i, next) -> added(next, total + i)
  >     End -> total
  >   }
  > }
  > 
  > actor Keeper {
  >   state orders: List[Order] = []
  > 
  >   on keep(_ order: Order) -> List[Order] {
  >     var mine = order
  >     mine.items.append("stamped")
  >     orders.append(mine)
  >     orders
  >   }
  > 
  >   on run(_ f: (Int) -> Int, _ x: Int) -> Int { f(x) }
  > 
  >   on add(_ c: Chain) -> Int { sum(c) }
  > 
  >   on numbers(_ big: BigInt, _ d: Decimal, _ f: Float, _ t: Duration) -> String {
  >     "#{big * 2} #{d + 1.5d} #{f * 2.0} #{t + 1s}"
  >   }
  > }
  > 
  > actor Waiter {
  >   on wait(_ t: Task[List[Order]]) -> Int { t.await().length() }
  > }
  > 
  > let k = spawn Keeper()
  > let order = Order { id: 1, items: ["tea", "cake"], notes: %{"table" => "4"} }
  > 
  > // The sender keeps `order`, so what arrives is a copy: the Keeper's change stays its own.
  > let kept = k.keep(order)
  > print("#{kept[0].items} #{order.items}")
  > 
  > // The sender gives the second order up, so it moves.
  > let moved = k.keep({ id: 2, items: ["soup"], notes: %{} })
  > print("#{moved.length()} #{moved[1].items} #{moved[1].notes}")
  > 
  > // The reply shares the Keeper's state, so the reply is copied too, and changing it here
  > // leaves the Keeper's alone.
  > var mine = moved
  > mine.append({ id: 3, items: [], notes: %{} })
  > print("#{mine.length()} #{k.keep({ id: 4, items: [], notes: %{} }).length()}")
  > 
  > let base = [10, 20, 30]
  > print("#{k.run({ x -> x + base.length() }, 5)} #{base}")
  > 
  > let long = chain(100000)
  > print("#{k.add(long)} #{sum(long)}")
  > print("#{k.add(chain(100000))}")
  > 
  > let big: BigInt = 2 ** 70
  > print(k.numbers(big, 0.25d, 1.5, 2s))
  > 
  > // A task sent on: the Waiter awaits a call it did not make.
  > let w = spawn Waiter()
  > let t = async k.keep({ id: 5, items: ["jam"], notes: %{"by" => "w"} })
  > print("#{w.wait(t)} #{t.await().length()}")
  > MORI
  $ both kept
  ["tea", "cake", "stamped"] ["tea", "cake"]
  2 ["soup", "stamped"] {}
  3 3
  8 [10, 20, 30]
  4999950000 4999950000
  4999950000
  2361183241434822606848 1.75 3.0 3s
  4 4
  [0]

A String or Bytes of 64 bytes or more that the sender keeps is shared rather than copied: its
count becomes atomic, and each process that holds it counts it (D0112). Neither kind changes
once made, so a sender that goes on to build a longer string builds a new one. The last
process to let go of a shared value frees it, wherever it is: on four threads, the sends and
the frees run on different ones. A reply the actor also keeps is shared too.

  $ cat > large.mori <<'MORI'
  > actor Keeper {
  >   state text: String = ""
  >   state raw: Bytes = "".to_utf8()
  > 
  >   on keep(_ given: String, raw bytes: Bytes) {
  >     text = given
  >     raw = bytes
  >   }
  > 
  >   on echo(_ given: String) -> String {
  >     given
  >   }
  > 
  >   on text() -> String {
  >     text
  >   }
  > 
  >   on kept() -> (Int, Int, Bool) {
  >     (text.length(), raw.length(), String.from_utf8(raw) == Some(text))
  >   }
  > 
  >   on forget() {
  >     text = ""
  >     raw = "".to_utf8()
  >   }
  > }
  > 
  > fn forest(_ trees: Int) -> String {
  >   var long = ""
  >   for _ in 0..<trees {
  >     long = "#{long}forest "
  >   }
  >   long
  > }
  > 
  > var long = forest(12)
  > let raw = long.to_utf8()
  > let keepers = [spawn Keeper(), spawn Keeper(), spawn Keeper()]
  > for k in keepers {
  >   k.keep(long, raw: raw)
  > }
  > let back = keepers[0].echo(long)
  > print("#{long.length()} #{back.length()} #{back == long}")
  > long = "#{long}and moss"
  > print("#{keepers.map { it.kept() }} #{long.length()}")
  > for k in keepers {
  >   k.forget()
  > }
  > print("#{keepers[1].echo(back).length()} #{keepers.map { it.kept() }}")
  > keepers[2].keep(forest(10), raw: forest(10).to_utf8())
  > let reply = keepers[2].text()
  > keepers[2].forget()
  > print("#{reply.length()} #{reply == forest(10)}")
  > MORI
  $ both large
  84 84 true
  [(84, 84, true), (84, 84, true), (84, 84, true)] 92
  84 [(0, 0, true), (0, 0, true), (0, 0, true)]
  70 true
  [0]

A block built in a bigger one's memory has room for more than it holds (Reuse). Its copy in
another actor's heap has room for what it holds alone, so building something bigger there
takes new memory: it once wrote past the copy's end.

  $ cat > smaller.mori <<'MORI'
  > type Big = { a: Int, b: Int, c: Int, d: Int, e: Int }
  > type Small =
  >   | Keep(Int)
  >   | Gone
  >   derive(Show)
  > 
  > fn shrink(_ b: Big) -> Small { Keep(b.a + b.b) }
  > fn turned(_ s: Small) -> Small {
  >   match s {
  >     Keep(n) -> shrink(Big { a: n, b: n + 1, c: n + 2, d: n + 3, e: n + 4 })
  >     Gone -> Gone
  >   }
  > }
  > 
  > actor Taker {
  >   state kept: List[Small] = []
  >   on take(_ s: Small) { kept = [s] }
  >   on turn() {
  >     let s = kept.remove(at: 0)
  >     kept = [turned(s)]
  >   }
  >   on show() -> String { "#{kept}" }
  > }
  > 
  > pub fn main(env: Env) -> Result[(), String] {
  >   let n = env.args.length()
  >   let t = spawn Taker()
  >   let small = shrink(Big { a: n, b: 1, c: 2, d: 3, e: 4 })
  >   send t.take(small)
  >   send t.turn()
  >   env.stdio.print("#{t.show()} #{small}")
  >   Ok(())
  > }
  > MORI
  $ mori build --check-leaks smaller.mori && ./smaller
  [Keep(3)] Keep(1)
