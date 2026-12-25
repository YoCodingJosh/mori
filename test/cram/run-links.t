Links, monitors and supervisors (D0047, D0084), on the plain scheduler, so each run takes
the same turns and the crash reports on standard error come in the same order. The M10 gate
lists what these show; chat-room runs them under simulation (run-corpus.t).

A link ties two lives: when either ends, the other ends with the same reason. Its crash report
says which actor it was linked to, and where the link was made. Here `b`'s crash ends `a`,
which made the link, and `c`'s crash ends `d`, which it linked to. Linking to an actor that
has already ended crashes the caller at once.

  $ cat > links.mori <<'MORI'
  > actor Worker(name: String) {
  >   on pair(with other: Ref[Worker]) -> Bool {
  >     link(other)
  >     true
  >   }
  > 
  >   on fail() -> Bool {
  >     panic("#{name} failed")
  >   }
  > 
  >   on ping() -> String {
  >     "#{name} is alive"
  >   }
  > }
  > 
  > let a = spawn Worker(name: "a")
  > let b = spawn Worker(name: "b")
  > a.pair(with: b)
  > print("#{try b.fail()}")
  > print("#{try a.ping()}")
  > let c = spawn Worker(name: "c")
  > let d = spawn Worker(name: "d")
  > c.pair(with: d)
  > print("#{try c.fail()}")
  > print("#{try d.ping()}")
  > let e = spawn Worker(name: "e")
  > print("#{try e.pair(with: a)}")
  > print("#{try e.ping()}")
  > MORI
  $ mori run links.mori
  crash in Worker#2 handling fail(): b failed
    at links.mori:8:5 in Worker.fail()
  crash in Worker#1: linked to Worker#2, which crashed: b failed
    at links.mori:3:5
  Err(crashed: b failed)
  Err(stopped)
  crash in Worker#3 handling fail(): c failed
    at links.mori:8:5 in Worker.fail()
  crash in Worker#4: linked to Worker#3, which crashed: c failed
    at links.mori:3:5
  Err(crashed: c failed)
  Err(stopped)
  crash in Worker#5 handling pair(with:): cannot link to Worker#1, which has already ended: crashed: b failed
    at links.mori:3:5 in Worker.pair(with:)
  Err(crashed: cannot link to Worker#1, which has already ended: crashed: b failed)
  Err(stopped)

The main program can link too, and when the link ends it, the run crashes where the link was
made.

  $ cat > main-link.mori <<'MORI'
  > actor Worker {
  >   on fail() {
  >     panic("gone")
  >   }
  > 
  >   on ping() -> Bool {
  >     true
  >   }
  > }
  > 
  > let c = spawn Worker()
  > let d = spawn Worker()
  > link(c)
  > c.fail()
  > print("#{d.ping()}")
  > print("never printed")
  > MORI
  $ mori run main-link.mori
  crash in Worker#1 handling fail(): gone
    at main-link.mori:3:5 in Worker.fail()
  crash: linked to Worker#1, which crashed: gone
    at main-link.mori:13:1
  [101]

A monitor asks for `down` when an actor ends, with how it ended. `demonitor` cancels one, so
the second worker's crash goes unreported, and watching an actor that has already ended
reports it at once. Monitors are numbered in the order the run makes them.

  $ cat > monitors.mori <<'MORI'
  > actor Worker {
  >   on fail() -> Bool {
  >     panic("worn out")
  >   }
  > 
  >   on ping() -> Bool {
  >     true
  >   }
  > }
  > 
  > actor Watcher {
  >   state seen: List[String] = []
  >   state last: Monitor? = None
  > 
  >   on watch(_ w: Ref[Worker]) -> Monitor {
  >     let m = monitor(w)
  >     last = Some(m)
  >     m
  >   }
  > 
  >   on unwatch(_ m: Monitor) {
  >     demonitor(m)
  >   }
  > 
  >   on down(watch: Monitor, reason: ExitReason) {
  >     seen.append("#{watch}: #{reason}")
  >   }
  > 
  >   on seen() -> List[String] {
  >     seen
  >   }
  > }
  > 
  > let watcher = spawn Watcher()
  > let w1 = spawn Worker()
  > let w2 = spawn Worker()
  > let m1 = watcher.watch(w1)
  > let m2 = watcher.watch(w2)
  > print("#{m1} and #{m2}, equal: #{m1 == m2}")
  > watcher.unwatch(m2)
  > let _ = try w1.fail()
  > let _ = try w2.fail()
  > print("#{watcher.seen()}")
  > // Watching an actor that has already ended reports it at once.
  > watcher.watch(w1)
  > print("#{watcher.seen()}")
  > MORI
  $ mori run monitors.mori
  Monitor#1 and Monitor#2, equal: false
  crash in Worker#2 handling fail(): worn out
    at monitors.mori:3:5 in Worker.fail()
  crash in Worker#3 handling fail(): worn out
    at monitors.mori:3:5 in Worker.fail()
  ["Monitor#1: crashed: worn out"]
  ["Monitor#1: crashed: worn out", "Monitor#3: crashed: worn out"]

`demonitor` also takes back a `down` its watcher has not handled yet.

  $ cat > taken-back.mori <<'MORI'
  > actor Worker {
  >   on fail() -> Bool {
  >     panic("worn out")
  >   }
  > }
  > 
  > // It monitors, then lets the worker crash before it handles `down`, then cancels the monitor:
  > // the `down` already in its mailbox is taken back.
  > actor Watcher {
  >   state seen: Int = 0
  > 
  >   on run(_ w: Ref[Worker]) -> Int {
  >     let m = monitor(w)
  >     let _ = try w.fail()
  >     demonitor(m)
  >     seen
  >   }
  > 
  >   on down(watch: Monitor, reason: ExitReason) {
  >     seen += 1
  >   }
  > 
  >   on seen() -> Int {
  >     seen
  >   }
  > }
  > 
  > let watcher = spawn Watcher()
  > print("#{watcher.run(spawn Worker())}")
  > print("#{watcher.seen()}")
  > MORI
  $ mori run taken-back.mori 2> /dev/null
  0
  0

Any process can cancel a monitor, not only its watcher, and the `down` is taken back all
the same. Here the watcher sleeps on a manual clock while the worker crashes, the main
program cancels the monitor, and only then does the watcher wake.

  $ cat > cancelled-elsewhere.mori <<'MORI'
  > import std/time.{ManualClock}
  > 
  > actor Worker {
  >   on fail() -> Bool {
  >     panic("worn out")
  >   }
  > }
  > 
  > actor Watcher {
  >   state seen: Int = 0
  > 
  >   on watch(_ w: Ref[Worker]) -> Monitor {
  >     monitor(w)
  >   }
  > 
  >   on block(_ clock: Clock) {
  >     clock.sleep(for: 1s)
  >   }
  > 
  >   on down(watch: Monitor, reason: ExitReason) {
  >     seen += 1
  >   }
  > 
  >   on seen() -> Int {
  >     seen
  >   }
  > }
  > 
  > let watcher = spawn Watcher()
  > let worker = spawn Worker()
  > let m = watcher.watch(worker)
  > let time = spawn ManualClock()
  > send watcher.block(time.clock())
  > let _ = try worker.fail()
  > demonitor(m)
  > time.advance(by: 1s)
  > print("#{watcher.seen()}")
  > MORI
  $ mori run cancelled-elsewhere.mori 2> /dev/null
  0

Only an actor with a `down` handler can monitor; the main program takes no messages at all.

  $ cat > main-monitor.mori <<'MORI'
  > actor Worker {
  >   on ping() -> Bool {
  >     true
  >   }
  > }
  > 
  > let m = monitor(spawn Worker())
  > MORI
  $ mori run main-monitor.mori
  crash: the main program takes no messages, so it cannot monitor an actor
    at main-monitor.mori:7:9
  [101]

The checker sees a `monitor` call inside an actor, but not one in a function the actor
calls. So the runtime checks that the actor's `down` takes what it sends, and a `down` of
other types crashes the actor at `monitor`, rather than receiving a `Monitor` as an `Int`.

  $ cat > helper-monitor.mori <<'MORI'
  > actor Worker {
  >   on ping() -> Bool {
  >     true
  >   }
  > }
  > fn watch(_ w: Ref[Worker]) -> Monitor {
  >   monitor(w)
  > }
  > actor Tally {
  >   state total: Int = 0
  >   on start(_ w: Ref[Worker]) -> Monitor {
  >     watch(w)
  >   }
  >   on down(watch: Int, reason: String) {
  >     total += watch
  >   }
  > }
  > let tally = spawn Tally()
  > print("#{try tally.start(spawn Worker())}")
  > MORI
  $ mori run helper-monitor.mori
  crash in Tally#1 handling start(_:): Tally's `down` does not take a `Monitor` and an `ExitReason`, so it cannot monitor an actor
    at helper-monitor.mori:7:3 in watch(_:)
    at helper-monitor.mori:12:5 in Tally.start(_:)
  Err(crashed: Tally's `down` does not take a `Monitor` and an `ExitReason`, so it cannot monitor an actor)

A supervisor restarts a crashed child in place: the same `Ref` and mailbox, with its state
made again. `OneForOne` restarts the child that crashed, `OneForAll` every child, and
`RestForOne` the crashed child and those listed after it. Each `bump()` here is sent after
the crash, so it reaches the restarted counter, which counts from one again. A child listed
twice keeps its first place: in `c, b, a, c`, `c` comes before `b`, so `RestForOne` leaves
its count alone.

  $ cat > strategies.mori <<'MORI'
  > import std/supervisor.{Supervisor, Strategy, OneForOne, OneForAll, RestForOne}
  > 
  > actor Counter(name: String) {
  >   state count: Int = 0
  > 
  >   on bump() -> Int {
  >     count += 1
  >     count
  >   }
  > 
  >   on fail() {
  >     panic("#{name} failed")
  >   }
  > }
  > 
  > fn trial(_ strategy: Strategy, repeated: Bool) -> String {
  >   let a = spawn Counter(name: "a")
  >   let b = spawn Counter(name: "b")
  >   let c = spawn Counter(name: "c")
  >   let children: List[Ref[Actor]] = if repeated { [c, b, a, c] } else { [a, b, c] }
  >   let order = if repeated { "c, b, a, c" } else { "a, b, c" }
  >   let app = Supervisor.start(strategy, children: children)
  >   for counter in [a, b, c] {
  >     counter.bump()
  >   }
  >   send b.fail()
  >   // Sent after the crash, but reaches the restarted counter.
  >   let counts = [a.bump(), b.bump(), c.bump()]
  >   "#{strategy} over #{order}: #{counts}, #{app.restarts()} restart"
  > }
  > 
  > print(trial(OneForOne, repeated: false))
  > print(trial(OneForAll, repeated: false))
  > print(trial(RestForOne, repeated: false))
  > print(trial(RestForOne, repeated: true))
  > MORI
  $ mori run strategies.mori
  crash in Counter#2 handling fail(): b failed
    at strategies.mori:12:5 in Counter.fail()
  OneForOne over a, b, c: [2, 1, 2], 1 restart
  crash in Counter#6 handling fail(): b failed
    at strategies.mori:12:5 in Counter.fail()
  OneForAll over a, b, c: [1, 1, 1], 1 restart
  crash in Counter#10 handling fail(): b failed
    at strategies.mori:12:5 in Counter.fail()
  RestForOne over a, b, c: [2, 1, 1], 1 restart
  crash in Counter#14 handling fail(): b failed
    at strategies.mori:12:5 in Counter.fail()
  RestForOne over c, b, a, c: [1, 1, 2], 1 restart

A sibling that `OneForAll` stops and restarts has not crashed: the call it was handling fails
with `stopped`, and so does its monitor's `down`.

  $ cat > stopped.mori <<'MORI'
  > import std/supervisor.{Supervisor, OneForAll}
  > 
  > actor Worker {
  >   on fail() -> Bool {
  >     panic("worn out")
  >   }
  > 
  >   on ping() -> Bool {
  >     true
  >   }
  > }
  > 
  > actor Watcher {
  >   state seen: List[String] = []
  > 
  >   on watch(_ w: Ref[Worker]) -> Bool {
  >     let _ = monitor(w)
  >     true
  >   }
  > 
  >   on down(watch: Monitor, reason: ExitReason) {
  >     seen.append("#{reason}")
  >   }
  > 
  >   on seen() -> List[String] {
  >     seen
  >   }
  > }
  > 
  > let crashing = spawn Worker()
  > let sibling = spawn Worker()
  > let _ = Supervisor.start(strategy: OneForAll, children: [crashing, sibling])
  > let watcher = spawn Watcher()
  > watcher.watch(crashing)
  > watcher.watch(sibling)
  > print("#{try crashing.fail()}")
  > print("#{sibling.ping()}")
  > print("#{watcher.seen()}")
  > MORI
  $ mori run stopped.mori
  crash in Worker#1 handling fail(): worn out
    at stopped.mori:5:5 in Worker.fail()
  Err(crashed: worn out)
  true
  ["crashed: worn out", "stopped"]

Stopping a sibling can end the supervisor itself, when the sibling is linked to it. The
supervisor then restarts no one, and the calls queued for its children fail at once rather
than wait for a life that will not come. When the supervisor has a supervisor of its own,
that one restarts it, and the new life takes the children again and restarts them.

  $ cat > workers.mori <<'MORI'
  > module Workers
  > 
  > pub actor Worker {
  >   on fail() -> Bool {
  >     panic("gone")
  >   }
  > 
  >   on pair(with other: Ref[Actor]) -> Bool {
  >     link(other)
  >     true
  >   }
  > 
  >   on ping() -> Bool {
  >     true
  >   }
  > }
  > MORI
  $ cat > unsupervised.mori <<'MORI'
  > import std/supervisor.{Supervisor, OneForAll}
  > import workers.{Worker}
  > 
  > let a = spawn Worker()
  > let b = spawn Worker()
  > let team = Supervisor.start(strategy: OneForAll, children: [a, b])
  > b.pair(with: team)
  > let failing = async a.fail()
  > let queued = async a.ping()
  > print("#{try team.restarts()} #{try a.ping()} #{try b.ping()}")
  > queued.await()
  > MORI
  $ mori run unsupervised.mori
  crash in Worker#1 handling fail(): gone
    at workers.mori:5:5 in Worker.fail()
  Err(stopped) Err(stopped) Err(stopped)
  crash: the call to Worker#1's ping() failed: crashed: gone
    at unsupervised.mori:11:1
  [101]
  $ cat > supervised.mori <<'MORI'
  > import std/supervisor.{Supervisor, OneForAll, OneForOne}
  > import workers.{Worker}
  > 
  > let a = spawn Worker()
  > let b = spawn Worker()
  > let team = Supervisor.start(strategy: OneForAll, children: [a, b])
  > let top = Supervisor.start(strategy: OneForOne, children: [team])
  > b.pair(with: team)
  > let _ = try a.fail()
  > print("#{try top.restarts()} #{try team.restarts()} #{try a.ping()} #{try b.ping()}")
  > MORI
  $ mori run supervised.mori
  crash in Worker#1 handling fail(): gone
    at workers.mori:5:5 in Worker.fail()
  Ok(1) Ok(2) Ok(true) Ok(true)

A supervisor makes at most 3 restarts within 5 seconds. The fourth crash ends it instead, and
the child is not restarted.

  $ cat > limit.mori <<'MORI'
  > import std/supervisor.{Supervisor, OneForOne}
  > 
  > actor Flaky {
  >   on fail() {
  >     panic("flaked")
  >   }
  > 
  >   on ping() -> Bool {
  >     true
  >   }
  > }
  > 
  > let flaky = spawn Flaky()
  > let app = Supervisor.start(strategy: OneForOne, children: [flaky])
  > for _ in 1..=3 {
  >   send flaky.fail()
  > }
  > print("after 3 crashes: #{try flaky.ping()}, #{app.restarts()} restarts")
  > send flaky.fail()
  > print("after 4: #{try flaky.ping()}, supervisor: #{try app.restarts()}")
  > MORI
  $ mori run limit.mori
  crash in Flaky#1 handling fail(): flaked
    at limit.mori:5:5 in Flaky.fail()
  crash in Flaky#1 handling fail(): flaked
    at limit.mori:5:5 in Flaky.fail()
  crash in Flaky#1 handling fail(): flaked
    at limit.mori:5:5 in Flaky.fail()
  after 3 crashes: Ok(true), 3 restarts
  crash in Flaky#1 handling fail(): flaked
    at limit.mori:5:5 in Flaky.fail()
  crash in Supervisor#2: more than 3 restarts within 5s
  after 4: Err(crashed: flaked), supervisor: Err(stopped)

`Supervisor.start` takes its children before it returns, so it restarts at once a child that
has already ended, and a child listed twice is supervised once. A child has one supervisor,
and giving it a second crashes the caller.

  $ cat > early.mori <<'MORI'
  > import std/supervisor.{Supervisor, OneForOne}
  > 
  > actor Flaky {
  >   state calls: Int = 0
  > 
  >   on fail() -> Bool {
  >     panic("flaked")
  >   }
  > 
  >   on ping() -> Int {
  >     calls += 1
  >     calls
  >   }
  > }
  > 
  > let flaky = spawn Flaky()
  > print("#{try flaky.fail()}")
  > let app = Supervisor.start(strategy: OneForOne, children: [flaky, flaky])
  > print("#{try flaky.ping()}, #{app.restarts()} restart")
  > let other = Supervisor.start(strategy: OneForOne, children: [flaky])
  > print("#{try other.restarts()}")
  > print("#{try flaky.ping()}")
  > MORI
  $ mori run early.mori
  crash in Flaky#1 handling fail(): flaked
    at early.mori:7:5 in Flaky.fail()
  Err(crashed: flaked)
  Ok(1), 1 restart
  crash: Flaky#1 already has a supervisor, Supervisor#2
    at early.mori:20:13
  [101]

Links belong to one life (D0047). Each worker below has its own supervisor, and `a` links to
`b`. When `a` crashes, the link ends `b`, and each supervisor restarts its own; when `b`
crashes again, the link from `a`'s old life is gone, so `a` carries on.

  $ cat > lives.mori <<'MORI'
  > import std/supervisor.{Supervisor, OneForOne}
  > 
  > actor Worker(name: String) {
  >   state lives: Int = 1
  > 
  >   on pair(with other: Ref[Worker]) -> Bool {
  >     link(other)
  >     true
  >   }
  > 
  >   on fail() -> Bool {
  >     panic("#{name} failed")
  >   }
  > 
  >   on ping() -> String {
  >     "#{name} is alive"
  >   }
  > }
  > 
  > // Each worker has a supervisor of its own. `a` links to `b`, so when `a` crashes the link ends
  > // `b` too, and each supervisor restarts its own. The link belonged to those lives: when `b`
  > // crashes again, `a`'s new life is not linked to it, and carries on.
  > let a = spawn Worker(name: "a")
  > let b = spawn Worker(name: "b")
  > let for_a = Supervisor.start(strategy: OneForOne, children: [a])
  > let for_b = Supervisor.start(strategy: OneForOne, children: [b])
  > a.pair(with: b)
  > print("#{try a.fail()}")
  > print("#{a.ping()}, #{b.ping()}; restarts: #{for_a.restarts()} and #{for_b.restarts()}")
  > print("#{try b.fail()}")
  > print("#{a.ping()}, #{b.ping()}; restarts: #{for_a.restarts()} and #{for_b.restarts()}")
  > MORI
  $ mori run lives.mori
  crash in Worker#1 handling fail(): a failed
    at lives.mori:12:5 in Worker.fail()
  crash in Worker#2: linked to Worker#1, which crashed: a failed
    at lives.mori:7:5
  Err(crashed: a failed)
  a is alive, b is alive; restarts: 1 and 1
  crash in Worker#2 handling fail(): b failed
    at lives.mori:12:5 in Worker.fail()
  Err(crashed: b failed)
  a is alive, b is alive; restarts: 1 and 2

A supervisor can be the child of another. When the inner one passes its limit it ends, and
its child with it; the outer one restarts it, and its new life takes its child again at once,
restarting it, so the next call reaches the child.

  $ cat > tree.mori <<'MORI'
  > import std/supervisor.{Supervisor, OneForOne}
  > 
  > actor Flaky {
  >   state calls: Int = 0
  > 
  >   on fail() -> Bool {
  >     panic("flaked")
  >   }
  > 
  >   on ping() -> Int {
  >     calls += 1
  >     calls
  >   }
  > }
  > 
  > // The inner supervisor gives up on its fourth restart in 5 seconds and crashes, which ends
  > // its child too. The outer supervisor restarts it in place, and its new life restarts the child.
  > let flaky = spawn Flaky()
  > let inner = Supervisor.start(strategy: OneForOne, children: [flaky])
  > let outer = Supervisor.start(strategy: OneForOne, children: [inner])
  > for _ in 1..=4 {
  >   let _ = try flaky.fail()
  > }
  > print("flaky: #{try flaky.ping()}; inner: #{inner.restarts()}; outer: #{outer.restarts()}")
  > MORI
  $ mori run tree.mori
  crash in Flaky#1 handling fail(): flaked
    at tree.mori:7:5 in Flaky.fail()
  crash in Flaky#1 handling fail(): flaked
    at tree.mori:7:5 in Flaky.fail()
  crash in Flaky#1 handling fail(): flaked
    at tree.mori:7:5 in Flaky.fail()
  crash in Flaky#1 handling fail(): flaked
    at tree.mori:7:5 in Flaky.fail()
  crash in Supervisor#2: more than 3 restarts within 5s
  flaky: Ok(1); inner: 1; outer: 1
