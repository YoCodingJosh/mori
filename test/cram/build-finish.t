An actor that ends itself with `finish` (D0168), interpreted and built. As in build-links.t, each
program prints the same run and built, on one thread and on four, and builds with leak checks: what
an actor held is freed as it finishes.

  $ both() {
  >   mori run "$1.mori" > run.txt 2>&1; echo "[$?]" >> run.txt
  >   mori build --check-leaks "$1.mori" || return 1
  >   MORI_THREADS=1 ./"$1" > built.txt 2>&1; echo "[$?]" >> built.txt
  >   diff run.txt built.txt || return 1
  >   MORI_THREADS=4 ./"$1" > threads.txt 2>&1; echo "[$?]" >> threads.txt
  >   diff built.txt threads.txt || return 1
  >   cat built.txt
  > }

`finish` replies, with a value or without one, and what waits behind it fails with `finished`. So
does every later call, and later casts are dropped. A guard that does not hold lets the actor go on.

  $ cat > replies.mori <<'MORI'
  > actor Session(user: String) {
  >   state lines: List[String] = []
  > 
  >   on add(line: String) { lines.append(line) }
  >   on close() -> List[String] { finish lines }
  >   on leave(left: Int) -> String {
  >     finish "bye, #{user}" if left == 0
  >     "#{left} left"
  >   }
  >   on drop() { finish }
  >   on pick(n: Int) -> Int {
  >     for line in lines {
  >       match line.length() - n {
  >         0 -> finish n * 100
  >         _ -> ()
  >       }
  >     }
  >     0
  >   }
  > }
  > 
  > let a = spawn Session(user: "ann")
  > a.add("one")
  > a.add("three")
  > let closing = async a.close()
  > let behind = async a.close()
  > print("#{closing.await()}")
  > print("#{try a.leave(0)}")
  > send a.add("lost")
  > 
  > let b = spawn Session(user: "bo")
  > print("#{b.leave(2)}, #{b.leave(0)}, #{try b.leave(0)}")
  > 
  > let c = spawn Session(user: "cy")
  > print("#{c.drop()} #{try c.drop()}")
  > 
  > let d = spawn Session(user: "di")
  > d.add("three")
  > print("#{d.pick(1)} #{d.pick(5)} #{try d.pick(5)}")
  > 
  > // A plain call to one that finished crashes its caller, as any that fails does.
  > print("#{behind.await()}")
  > MORI
  $ both replies
  ["one", "three"]
  Err(finished)
  2 left, bye, bo, Err(finished)
  () Err(finished)
  0 500 Err(finished)
  crash: the call to Session#1's close() failed: finished
    at replies.mori:42:10
  [101]

The value is computed first, so if that crashes, the actor has crashed and not finished.

  $ cat > value-crashes.mori <<'MORI'
  > actor Store {
  >   on take(xs: List[Int]) -> Int { finish xs[3] }
  > }
  > 
  > let store = spawn Store()
  > print("#{try store.take([1])}")
  > print("#{try store.take([1, 2, 3, 4])}")
  > MORI
  $ both value-crashes
  crash in Store#1 handling take(_:): index 3 is out of bounds for a list of length 1
    at value-crashes.mori:2:42 in Store.take(_:)
  Err(crashed: index 3 is out of bounds for a list of length 1)
  Err(stopped)
  [0]

A link does not carry `finished`, whichever end finishes and whichever came first. A monitor does,
and its actor can finish in `down`. That is how a helper can end with the actor it helps.

  $ cat > ties.mori <<'MORI'
  > actor Worker {
  >   on done() -> Bool { finish true }
  >   on fail() { panic("broken") }
  >   on ok() -> Bool { true }
  > }
  > 
  > actor Owner {
  >   state worker: Ref[Worker] = link(spawn Worker())
  >   on worker() -> Ref[Worker] { worker }
  >   on done() -> Bool { finish true }
  >   on ok() -> Bool { true }
  > }
  > 
  > actor Helper(of: Ref[Worker], out: Stdio) {
  >   state watch: Monitor = monitor(of)
  >   on ok() -> Bool { true }
  >   on down(watch: Monitor, reason: ExitReason) {
  >     out.print("#{watch}: #{reason}")
  >     finish
  >   }
  > }
  > 
  > let first = spawn Owner()
  > let one = first.worker()
  > print("#{first.done()} #{one.ok()}")
  > 
  > let second = spawn Owner()
  > let two = second.worker()
  > print("#{two.done()} #{second.ok()}")
  > print("#{link(two) == two}")
  > 
  > let three = spawn Worker()
  > let helper = spawn Helper(of: three, out: env.stdio)
  > let _ = helper.ok()
  > let _ = three.done()
  > print("#{try helper.ok()}")
  > // One that has finished already is reported at once.
  > let late = spawn Helper(of: three, out: env.stdio)
  > let _ = try late.ok()
  > print("#{try late.ok()}")
  > MORI
  $ both ties
  true true
  true true
  true
  Monitor#1: finished
  Err(finished)
  Monitor#2: finished
  Err(finished)
  [0]

A supervisor lets a child that finished go. It counts no restart, a restart of the others passes over
it, and so does a supervisor that is given it, or that starts again itself.

  $ cat > children.mori <<'MORI'
  > import std/supervisor.{Supervisor, OneForOne, OneForAll, RestForOne}
  > 
  > actor Child(name: String) {
  >   state handled: Int = 0
  >   on count() -> Int {
  >     handled += 1
  >     handled
  >   }
  >   on done() -> String { finish name }
  >   on fail() { panic("broken") }
  > }
  > 
  > for strategy in [OneForOne, OneForAll, RestForOne] {
  >   let a = spawn Child(name: "a")
  >   let b = spawn Child(name: "b")
  >   let c = spawn Child(name: "c")
  >   let app = Supervisor.start(strategy, children: [a, b, c])
  >   let _ = (a.count(), c.count())
  >   print("#{strategy}: #{b.done()}, #{app.restarts()} restarts")
  >   let _ = try a.fail()
  >   print("#{a.count()}, #{try b.count()}, #{c.count()}, #{app.restarts()} restarts")
  > }
  > 
  > let gone = spawn Child(name: "gone")
  > let kept = spawn Child(name: "kept")
  > let _ = gone.done()
  > let inner = Supervisor.start(strategy: OneForOne, children: [gone, kept])
  > let outer = Supervisor.start(strategy: OneForOne, children: [inner])
  > print("#{try gone.count()}, #{kept.count()}, #{inner.restarts()} restarts")
  > for _ in 0..<4 { let _ = try kept.fail() }
  > print("#{try gone.count()}, #{kept.count()}, #{inner.restarts()} and #{outer.restarts()} restarts")
  > MORI
  $ both children 2> /dev/null
  OneForOne: b, 0 restarts
  crash in Child#1 handling fail(): broken
    at children.mori:10:15 in Child.fail()
  1, Err(finished), 2, 1 restarts
  OneForAll: b, 0 restarts
  crash in Child#5 handling fail(): broken
    at children.mori:10:15 in Child.fail()
  1, Err(finished), 1, 1 restarts
  RestForOne: b, 0 restarts
  crash in Child#9 handling fail(): broken
    at children.mori:10:15 in Child.fail()
  1, Err(finished), 1, 1 restarts
  Err(finished), 1, 0 restarts
  crash in Child#14 handling fail(): broken
    at children.mori:10:15 in Child.fail()
  crash in Child#14 handling fail(): broken
    at children.mori:10:15 in Child.fail()
  crash in Child#14 handling fail(): broken
    at children.mori:10:15 in Child.fail()
  crash in Child#14 handling fail(): broken
    at children.mori:10:15 in Child.fail()
  crash in Supervisor#15: more than 3 restarts within 5s
  Err(finished), 1, 1 and 1 restarts
  [0]

Actors that finish by the thousand while one that lives on is linked to each, and watches and is
watched by each. A caller that has the reply never finds the actor alive.

  $ cat > many.mori <<'MORI'
  > actor Visitor(host: Ref[Host]) {
  >   state data: List[Int] = (0..<50).to_list()
  >   state tie: Ref[Host] = link(host)
  >   state watch: Monitor = monitor(host)
  >   on done() -> Int { finish data.length() }
  >   on down(watch: Monitor, reason: ExitReason) {}
  > }
  > 
  > actor Host {
  >   state left: Int = 0
  >   on meet(v: Ref[Visitor]) { let _ = monitor(v) }
  >   on left() -> Int { left }
  >   on down(watch: Monitor, reason: ExitReason) { if reason == Finished { left += 1 } }
  > }
  > 
  > let host = spawn Host()
  > var alive = 0
  > for _ in 0..<5_000 {
  >   let v = spawn Visitor(host)
  >   host.meet(v)
  >   assert_done(v.done())
  >   alive += match (try v.done()) {
  >     Ok(_)  -> 1
  >     Err(_) -> 0
  >   }
  > }
  > print("alive: #{alive}, left: #{host.left()}")
  > 
  > fn assert_done(n: Int) { panic("#{n}") if n != 50 }
  > MORI
  $ both many
  alive: 0, left: 5000
  [0]

`Supervisor.add` puts a child last among a running supervisor's, and gives it back. From then on it
is restarted as the others are, and one that crashed before is restarted at once.

  $ cat > add.mori <<'MORI'
  > import std/supervisor.{Supervisor, OneForOne, RestForOne}
  > 
  > actor Child(name: String) {
  >   state handled: Int = 0
  >   on count() -> Int {
  >     handled += 1
  >     handled
  >   }
  >   on done() -> String { finish name }
  >   on fail() { panic("broken") }
  >   on add_sibling(app: Ref[Supervisor]) -> Ref[Child] {
  >     Supervisor.add(spawn Child(name: "sibling"), to: app)
  >   }
  > }
  > 
  > fn counts(children: List[Ref[Child]]) -> String {
  >   children.map { "#{try it.count()}" }.join(", ")
  > }
  > 
  > let a = spawn Child(name: "a")
  > let app = Supervisor.start(strategy: RestForOne, children: [a])
  > let b = Supervisor.add(spawn Child(name: "b"), to: app)
  > let c = b.add_sibling(app)
  > print(counts([a, b, c]))
  > let _ = try b.fail()
  > print("#{counts([a, b, c])}, #{app.restarts()} restarts")
  > // Adding one again changes nothing, and one that finished is passed over.
  > print("#{Supervisor.add(b, to: app) == b}")
  > let _ = b.done()
  > let _ = Supervisor.add(b, to: app)
  > let _ = try a.fail()
  > print("#{counts([a, b, c])}, #{app.restarts()} restarts")
  > 
  > let crashed = spawn Child(name: "crashed")
  > let _ = try crashed.fail()
  > print(counts([crashed]))
  > let _ = Supervisor.add(crashed, to: app)
  > print("#{counts([crashed])}, #{app.restarts()} restarts")
  > 
  > // Just spawned, it may not have run yet.
  > let empty = spawn Supervisor()
  > let d = Supervisor.add(spawn Child(name: "d"), to: empty)
  > let _ = try d.fail()
  > print("#{counts([d])}, #{empty.restarts()} restarts")
  > MORI
  $ both add
  Ok(1), Ok(1), Ok(1)
  crash in Child#3 handling fail(): broken
    at add.mori:10:15 in Child.fail()
  Ok(2), Ok(1), Ok(1), 1 restarts
  true
  crash in Child#1 handling fail(): broken
    at add.mori:10:15 in Child.fail()
  Ok(1), Err(finished), Ok(1), 2 restarts
  crash in Child#5 handling fail(): broken
    at add.mori:10:15 in Child.fail()
  Err(stopped)
  Ok(1), 3 restarts
  crash in Child#7 handling fail(): broken
    at add.mori:10:15 in Child.fail()
  Ok(1), 1 restarts
  [0]

A supervisor that ends takes the children it was given with it, and one that is restarted takes back only
those it was started with.

  $ cat > add-restart.mori <<'MORI'
  > import std/supervisor.{Supervisor, OneForOne}
  > 
  > actor Child {
  >   on ok() -> Bool { true }
  >   on fail() { panic("broken") }
  > }
  > 
  > let first = spawn Child()
  > let inner = Supervisor.start(strategy: OneForOne, children: [first])
  > let _ = Supervisor.start(strategy: OneForOne, children: [inner])
  > let later = Supervisor.add(spawn Child(), to: inner)
  > for _ in 0..<4 { let _ = try first.fail() }
  > print("#{try first.ok()} #{try later.ok()}")
  > let _ = Supervisor.add(later, to: inner)
  > print("#{try first.ok()} #{try later.ok()}")
  > MORI
  $ both add-restart
  crash in Child#1 handling fail(): broken
    at add-restart.mori:5:15 in Child.fail()
  crash in Child#1 handling fail(): broken
    at add-restart.mori:5:15 in Child.fail()
  crash in Child#1 handling fail(): broken
    at add-restart.mori:5:15 in Child.fail()
  crash in Child#1 handling fail(): broken
    at add-restart.mori:5:15 in Child.fail()
  crash in Supervisor#2: more than 3 restarts within 5s
  crash in Child#4: linked to Supervisor#2, which crashed: more than 3 restarts within 5s
  Ok(true) Err(stopped)
  Ok(true) Ok(true)
  [0]

A mistake crashes the caller, and the supervisor goes on.

  $ cat > add-mistakes.mori <<'MORI'
  > import std/supervisor.{Supervisor, OneForOne}
  > 
  > actor Child {
  >   on ok() -> Bool { true }
  >   on fail() { panic("broken") }
  > }
  > 
  > actor Adder {
  >   on add(child: Ref[Child], app: Ref[Supervisor]) { let _ = Supervisor.add(child, to: app) }
  >   on nest(child: Ref[Supervisor], app: Ref[Supervisor]) {
  >     let _ = Supervisor.add(child, to: app)
  >   }
  > }
  > 
  > let child = spawn Child()
  > let app = Supervisor.start(strategy: OneForOne, children: [child])
  > let other = Supervisor.start(strategy: OneForOne, children: [])
  > print("#{try (spawn Adder()).add(child, app: other)}")
  > print("#{try (spawn Adder()).nest(app, app: app)}")
  > let _ = Supervisor.add(other, to: app)
  > print("#{try (spawn Adder()).nest(app, app: other)}")
  > for _ in 0..<4 { let _ = try child.fail() }
  > print("#{try (spawn Adder()).add(spawn Child(), app: app)}")
  > MORI
  $ both add-mistakes
  crash in Adder#4 handling add(_:app:): Child#1 already has a supervisor, Supervisor#2
    at add-mistakes.mori:9:61 in Adder.add(_:app:)
  Err(crashed: Child#1 already has a supervisor, Supervisor#2)
  crash in Adder#5 handling nest(_:app:): Supervisor#2 cannot be in its own care, through Supervisor#2
    at add-mistakes.mori:11:13 in Adder.nest(_:app:)
  Err(crashed: Supervisor#2 cannot be in its own care, through Supervisor#2)
  crash in Adder#6 handling nest(_:app:): Supervisor#2 cannot be in its own care, through Supervisor#3
    at add-mistakes.mori:11:13 in Adder.nest(_:app:)
  Err(crashed: Supervisor#2 cannot be in its own care, through Supervisor#3)
  crash in Child#1 handling fail(): broken
    at add-mistakes.mori:5:15 in Child.fail()
  crash in Child#1 handling fail(): broken
    at add-mistakes.mori:5:15 in Child.fail()
  crash in Child#1 handling fail(): broken
    at add-mistakes.mori:5:15 in Child.fail()
  crash in Child#1 handling fail(): broken
    at add-mistakes.mori:5:15 in Child.fail()
  crash in Supervisor#2: more than 3 restarts within 5s
  crash in Supervisor#3: linked to Supervisor#2, which crashed: more than 3 restarts within 5s
  crash in Adder#7 handling add(_:app:): cannot add a child to Supervisor#2, which has already ended: crashed: more than 3 restarts within 5s
    at add-mistakes.mori:9:61 in Adder.add(_:app:)
  Err(crashed: cannot add a child to Supervisor#2, which has already ended: crashed: more than 3 restarts within 5s)
  [0]

A pool whose sessions come and go. One that crashes is restarted among those that finished.

  $ cat > pool.mori <<'MORI'
  > import std/supervisor.{Supervisor, OneForAll}
  > 
  > actor Session(id: Int) {
  >   state data: List[Int] = (0..<50).to_list()
  >   on done() -> Int { finish id }
  >   on fail() { panic("broken") }
  > }
  > 
  > let pool = Supervisor.start(strategy: OneForAll, children: [])
  > var total = 0
  > for id in 0..<5_000 {
  >   let session = Supervisor.add(spawn Session(id), to: pool)
  >   if id == 3_000 { let _ = try session.fail() }
  >   total += session.done()
  > }
  > print("#{total}, #{pool.restarts()} restarts")
  > MORI
  $ both pool
  crash in Session#3002 handling fail(): broken
    at pool.mori:6:15 in Session.fail()
  12497500, 1 restarts
  [0]

Only a handler's own body can `finish`.

  $ cat > outside.mori <<'MORI'
  > actor Session {
  >   state first: Int = match 1 {
  >     1 -> finish
  >     _ -> 2
  >   }
  > 
  >   fn leave() { finish }
  > 
  >   on close(xs: List[Int]) {
  >     let _ = xs.map { finish if it == 0 }
  >     leave()
  >   }
  > 
  >   on typed() -> Int { finish "text" }
  >   on empty() -> Int { finish }
  > }
  > 
  > fn helper() { finish }
  > finish 3
  > MORI
  $ mori check outside.mori
  error[E0130]: `finish` is not in a handler's own body
   --> outside.mori:3:10
    |
  3 |     1 -> finish
    |          ^^^^^^
    = note: `finish` replies to the message being handled and ends the actor, so only the handler can do it, and not a block or a private function (D0168)
  
  error[E0130]: `finish` is not in a handler's own body
   --> outside.mori:7:16
    |
  7 |   fn leave() { finish }
    |                ^^^^^^
    = note: `finish` replies to the message being handled and ends the actor, so only the handler can do it, and not a block or a private function (D0168)
  
  error[E0130]: `finish` is not in a handler's own body
    --> outside.mori:10:22
     |
  10 |     let _ = xs.map { finish if it == 0 }
     |                      ^^^^^^
     = note: `finish` replies to the message being handled and ends the actor, so only the handler can do it, and not a block or a private function (D0168)
  
  error[E0057]: expected `Int`, found `String`
    --> outside.mori:14:30
     |
  14 |   on typed() -> Int { finish "text" }
     |                              ^^^^^^ expected `Int`
  
  error[E0057]: expected `Int`, found `()`
    --> outside.mori:15:23
     |
  15 |   on empty() -> Int { finish }
     |                       ^^^^^^ expected `Int`
  
  error[E0130]: `finish` is not in a handler's own body
    --> outside.mori:18:15
     |
  18 | fn helper() { finish }
     |               ^^^^^^
     = note: `finish` replies to the message being handled and ends the actor, so only the handler can do it, and not a block or a private function (D0168)
  
  error[E0130]: `finish` is not in a handler's own body
    --> outside.mori:19:1
     |
  19 | finish 3
     | ^^^^^^^^
     = note: `finish` replies to the message being handled and ends the actor, so only the handler can do it, and not a block or a private function (D0168)
  
  [1]
