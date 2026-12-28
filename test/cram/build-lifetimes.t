What outlives an actor that has ended (D0177): Refs, replies, monitors, links and supervisors that
still name it, while its record's place goes to other actors. Each of them must go on naming the one
that ended, and none may reach another. As in build-finish.t, the program prints the same run and
built, on one thread and on eight, and the build checks for leaks, a finished actor that is still kept
at the end included.

  $ cat > held.mori <<'MORI'
  > import std/supervisor.{OneForOne, Supervisor}
  > 
  > actor Session(name: String) {
  >   state visits: Int = 0
  > 
  >   on visit() -> Int {
  >     visits += 1
  >     visits
  >   }
  > 
  >   on fail() {
  >     panic("broken")
  >   }
  > 
  >   on close() -> String {
  >     finish "#{name} after #{visits}"
  >   }
  > }
  > 
  > actor Slow(clock: Clock) {
  >   on answer() -> List[String] {
  >     clock.sleep(for: 60ms)
  >     ["too", "late"]
  >   }
  > 
  >   on ok() -> Bool {
  >     true
  >   }
  > }
  > 
  > /// Asks, and gives up before the answer comes.
  > actor Hasty(slow: Ref[Slow]) {
  >   on ask() -> String {
  >     let late = try slow.answer() within 5ms
  >     finish "#{late}"
  >   }
  > }
  > 
  > /// Starts a call whose reply others wait for, and is gone before it comes.
  > actor Starter(slow: Ref[Slow]) {
  >   on start() -> Task[List[String]] {
  >     finish async slow.answer()
  >   }
  > }
  > 
  > actor Watcher {
  >   state seen: List[String] = []
  > 
  >   on watch(_ s: Ref[Session]) -> Monitor {
  >     monitor(s)
  >   }
  > 
  >   on seen() -> List[String] {
  >     seen
  >   }
  > 
  >   on leave() {
  >     finish
  >   }
  > 
  >   on down(_ m: Monitor, reason: ExitReason) {
  >     seen.append("#{reason}")
  >   }
  > }
  > 
  > /// Makes and ends enough actors that every record and place given back has gone to another.
  > fn churn() {
  >   for i in 0..<300 {
  >     let s = spawn Session(name: "other")
  >     panic("another answered") if s.close() != "other after 0"
  >   }
  > }
  > 
  > // A Ref kept across the churn still names the one that finished, and no other.
  > let old = spawn Session(name: "old")
  > let shown = "#{old}"
  > let _ = old.visit()
  > print(old.close())
  > churn()
  > let new = spawn Session(name: "new")
  > send old.visit()
  > print("#{try old.visit()} #{new.visit()} #{old == new} #{"#{old}" == shown}")
  > var named: Map[Ref[Session], String] = %{}
  > named[old] = "old"
  > named[new] = "new"
  > churn()
  > print("#{named.get(old)} #{named.get(new)}")
  > 
  > // The reply comes after the caller has given up, and after it has gone.
  > let slow = spawn Slow(clock: env.clock)
  > print(spawn_and_ask(slow))
  > churn()
  > let reply = (spawn Starter(slow: slow)).start()
  > churn()
  > print("#{slow.ok()} #{reply.await()}")
  > 
  > fn spawn_and_ask(_ slow: Ref[Slow]) -> String {
  >   let hasty = spawn Hasty(slow: slow)
  >   hasty.ask()
  > }
  > 
  > // A monitor outlives both ends.
  > let watcher = spawn Watcher()
  > let first = spawn Session(name: "first")
  > let second = spawn Session(name: "second")
  > let on_first = watcher.watch(first)
  > let on_second = watcher.watch(second)
  > print(first.close())
  > churn()
  > print("#{watcher.seen()}")
  > watcher.leave()
  > churn()
  > demonitor(on_first)
  > demonitor(on_second)
  > print(second.close())
  > 
  > // A supervisor starts a child again when it crashes, but not once it has finished, whatever took its
  > // place meanwhile.
  > let app = Supervisor.start(strategy: OneForOne, children: [])
  > let crashes = Supervisor.add(spawn Session(name: "crashes"), to: app)
  > let _ = crashes.visit()
  > print("#{try crashes.fail()} #{crashes.visit()} #{app.restarts()}")
  > let done = Supervisor.add(spawn Session(name: "done"), to: app)
  > print(done.close())
  > churn()
  > for _ in 0..<20 {
  >   let child = Supervisor.add(spawn Session(name: "child"), to: app)
  >   panic("another answered") if child.close() != "child after 0"
  > }
  > print("#{try done.visit()} #{app.restarts()} #{crashes.visit()}")
  > MORI
  $ mori run held.mori > run.txt 2>&1
  $ mori build --check-leaks held.mori
  $ for n in 1 8; do MORI_THREADS=$n ./held > built.txt 2>&1 || echo "[$?]"; diff run.txt built.txt; done
  $ cat run.txt
  old after 1
  Err(finished) 1 false true
  Some("old") Some("new")
  Err(timed out)
  true ["too", "late"]
  first after 0
  ["finished"]
  second after 0
  crash in Session#1810 handling fail(): broken
    at held.mori:12:5 in Session.fail()
  Err(crashed: broken) 1 1
  done after 0
  Err(finished) 1 2

A supervised actor that finishes is never started again, however the run is scheduled.

  $ cat > session_test.mori <<'MORI'
  > import std/supervisor.{OneForOne, Supervisor}
  > 
  > actor Session {
  >   state visits: Int = 0
  > 
  >   on visit() {
  >     visits += 1
  >   }
  > 
  >   on close() -> Int {
  >     finish visits
  >   }
  > }
  > 
  > test "closing a session is final" {
  >   simulate(runs: 100) { sim ->
  >     let app = Supervisor.start(strategy: OneForOne, children: [])
  >     let session = Supervisor.add(spawn Session(), to: app)
  >     session.visit()
  >     assert session.close() == 1
  >     assert (try session.visit()) == Err(Ended(Finished))
  >     assert app.restarts() == 0
  >   }
  > }
  > MORI
  $ mori test session_test.mori
  test "closing a session is final" ... ok (100 runs)
  1 passed, 0 failed
