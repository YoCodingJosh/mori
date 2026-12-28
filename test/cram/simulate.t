Simulation tests (D0048, D0083). `simulate(runs: n)` runs its block n times, each under a
scheduler of its own that draws every choice from the run's seed: which ready process runs
next, and how long its slice lasts. The M9 gate: a planted race that the plain scheduler
hides fails under some seed, the report names it, and `--seed` replays that run exactly.

The race: each client reads the counter, then writes what it read plus one, so a client
whose read lands between the other's read and write loses an update. The plain scheduler
runs the process that became ready first, and the three pings give the first client time
to finish before the second starts, so a plain run never shows the race.

  $ cat > race.mori <<'MORI'
  > actor Counter {
  >   state count: Int = 0
  > 
  >   on get() -> Int {
  >     count
  >   }
  > 
  >   on set(_ n: Int) {
  >     count = n
  >   }
  > }
  > 
  > actor Client(counter: Ref[Counter]) {
  >   on bump() -> Bool {
  >     let seen = counter.get()
  >     counter.set(seen + 1)
  >     true
  >   }
  > }
  > 
  > actor Noise {
  >   on ping() -> Bool {
  >     true
  >   }
  > }
  > 
  > fn race() -> Int {
  >   let counter = spawn Counter()
  >   let noise = spawn Noise()
  >   let a = spawn Client(counter)
  >   let b = spawn Client(counter)
  >   let first = async a.bump()
  >   noise.ping()
  >   noise.ping()
  >   noise.ping()
  >   let second = async b.bump()
  >   Task.await_all([first, second])
  >   counter.get()
  > }
  > 
  > test "without simulation, the race hides" {
  >   assert race() == 2
  > }
  > 
  > test "no update is lost" {
  >   simulate(runs: 100) { sim ->
  >     assert race() == 2
  >   }
  > }
  > MORI
  $ mori test race.mori
  test "without simulation, the race hides" ... ok
  test "no update is lost" ... FAILED
    assertion failed: race() == 2
    left:  1
    right: 2
    in run 26 of 100 (seed b9c770958d86303f); `mori test --seed b9c770958d86303f race.mori` replays it
    at race.mori:47:12 in a block
    at race.mori:46:3
  1 passed, 1 failed
  [1]
  $ mori test race.mori > first.txt; mori test race.mori > second.txt; cmp first.txt second.txt

Replaying the failing run's seed makes that run alone, with the same choices, so it fails
the same way. `--seed` takes the 16 hex digits the report prints, with or without `0x`.

  $ seed=$(sed -n 's/.*(seed \([0-9a-f]*\)).*/\1/p' first.txt)
  $ mori test --seed "$seed" race.mori > replay.txt; echo "exits with $?"
  exits with 1
  $ cat replay.txt
  test "without simulation, the race hides" ... ok
  test "no update is lost" ... FAILED
    assertion failed: race() == 2
    left:  1
    right: 2
    in run 1 of 1 (seed b9c770958d86303f); `mori test --seed b9c770958d86303f race.mori` replays it
    at race.mori:47:12 in a block
    at race.mori:46:3
  1 passed, 1 failed
  $ mori test --seed "0x$seed" race.mori | cmp - replay.txt
  $ mori test --seed nonsense race.mori 2> error.txt; echo "exits with $?"
  exits with 124
  $ grep -o '`nonsense` is not a seed' error.txt
  `nonsense` is not a seed
  $ mori test --seed 12345678901234567 race.mori 2> error.txt; echo "exits with $?"
  exits with 124
  $ grep -o '`12345678901234567` is not a seed' error.txt
  `12345678901234567` is not a seed

A script's `simulate` runs under `mori run`, so its report suggests `mori run --seed`, with
the file and the arguments it was given, each quoted when the shell would split it, and
after `--` when one would read as an option. The command it prints replays that run.

  $ cat > 'script race.mori' <<'MORI'
  > let flags = env.args.length()
  > simulate(runs: 100) { sim ->
  >   assert flags == 0
  > }
  > MORI
  $ mori run 'script race.mori' -- --verbose 'two words' 2> report.txt; echo "exits with $?"
  exits with 101
  $ grep -o '`mori run.*` replays' report.txt
  `mori run --seed c3817c016ba4ff30 -- 'script race.mori' --verbose 'two words'` replays
  $ sh -c "$(sed -n 's/.*`\(mori run[^`]*\)` replays.*/\1/p' report.txt)" 2> replay.txt; echo "exits with $?"
  exits with 101
  $ grep -o 'in run [0-9]* of [0-9]*' replay.txt
  in run 1 of 1

Reading and writing in one message has no race, and passes every run. Two runs of `mori
test` make the same runs, so they print the same report.

  $ cat > safe.mori <<'MORI'
  > actor Counter {
  >   state count: Int = 0
  > 
  >   on incr() {
  >     count += 1
  >   }
  > 
  >   on get() -> Int {
  >     count
  >   }
  > }
  > 
  > actor Client(counter: Ref[Counter]) {
  >   on bump() -> Bool {
  >     counter.incr()
  >     true
  >   }
  > }
  > 
  > test "two clients never lose an update" {
  >   simulate(runs: 1_000) { sim ->
  >     let counter = spawn Counter()
  >     let a = spawn Client(counter)
  >     let b = spawn Client(counter)
  >     Task.await_all([async a.bump(), async b.bump()])
  >     sim.settle()
  >     assert counter.get() == 2
  >   }
  > }
  > MORI
  $ mori test safe.mori
  test "two clients never lose an update" ... ok (1000 runs)
  1 passed, 0 failed
  $ mori test safe.mori > first.txt; mori test safe.mori | cmp - first.txt && echo same
  same

A simulated run keeps time of its own, which starts at zero and moves only when every
process waits, so sleeps and timeouts take no real time and end the same way on every run.
Any clock but a manual one reads it, `sim.clock` among them. A call's 5 s deadline is on
this clock too, so a call to an actor that sleeps longer times out, at once, and one to an
actor that sleeps less is answered.

  $ cat > time.mori <<'MORI'
  > actor Sleeper(clock: Clock) {
  >   on answer(after wait: Duration) -> Int {
  >     clock.sleep(for: wait)
  >     1
  >   }
  > }
  > 
  > test "time moves only when every process waits" {
  >   simulate(runs: 50) { sim ->
  >     let start = sim.clock.now()
  >     sim.clock.sleep(for: 2s)
  >     assert sim.clock.now() - start == 2s
  >   }
  > }
  > 
  > test "a call times out on the run's clock" {
  >   simulate(runs: 50) { sim ->
  >     let sleeper = spawn Sleeper(clock: sim.clock)
  >     let start = sim.clock.now()
  >     assert (try sleeper.answer(after: 1h)) == Err(Timeout)
  >     assert sim.clock.now() - start == 5s
  >     let quick = spawn Sleeper(clock: sim.clock)
  >     assert (try quick.answer(after: 4s)) == Ok(1)
  >     assert sim.clock.now() - start == 9s
  >   }
  > }
  > MORI
  $ mori test time.mori
  test "time moves only when every process waits" ... ok (50 runs)
  test "a call times out on the run's clock" ... ok (50 runs)
  2 passed, 0 failed

The caller stops waiting after 5 s (D0081). The store still finishes the write
at 6 s, so retrying on a timeout could write twice.

  $ cat > store.mori <<'MORI'
  > actor Store(clock: Clock) {
  >   state writes: Int = 0
  >   on put() -> Int {
  >     clock.sleep(for: 6s)
  >     writes += 1
  >     writes
  >   }
  >   on count() -> Int {
  >     writes
  >   }
  > }
  > test "a timeout leaves the write in flight" {
  >   simulate(runs: 50) { sim ->
  >     let store = spawn Store(clock: sim.clock)
  >     let start = sim.clock.now()
  >     assert (try store.put()) == Err(Timeout)
  >     assert sim.clock.now() - start == 5s
  >     sim.settle()
  >     assert sim.clock.now() - start == 6s
  >     assert store.count() == 1
  >   }
  > }
  > MORI
  $ mori test store.mori
  test "a timeout leaves the write in flight" ... ok (50 runs)
  1 passed, 0 failed

A task from `async` keeps its call's deadline, and a reply that comes after it is dropped,
however late the task is awaited (D0087). So a reply at 4 s counts when the task is awaited
at 7 s, and one at 6 s does not, though it too came before the await.

  $ cat > late.mori <<'MORI'
  > actor Worker(clock: Clock) {
  >   on answer(after delay: Duration) -> Int {
  >     clock.sleep(for: delay)
  >     42
  >   }
  > }
  > // Sends a call answered after `reply_after`, and awaits it after `await_after`.
  > fn read(clock: Clock, reply_after: Duration, await_after: Duration) -> Int {
  >   let worker = spawn Worker(clock)
  >   let task = async worker.answer(after: reply_after)
  >   clock.sleep(for: await_after)
  >   task.await()
  > }
  > simulate(runs: 1) { sim ->
  >   print("answered at 4 s, awaited at 7 s: #{read(sim.clock, reply_after: 4s, await_after: 7s)}")
  >   print("answered at 6 s, awaited at 7 s: #{read(sim.clock, reply_after: 6s, await_after: 7s)}")
  > }
  > MORI
  $ mori run late.mori
  answered at 4 s, awaited at 7 s: 42
  crash: the call to Worker#2's answer(after:) timed out after 5s; `within` after a call sets another limit
    in run 1 of 1 (seed c3817c016ba4ff30); `mori run --seed c3817c016ba4ff30 late.mori` replays it
    at late.mori:12:3 in read(_:reply_after:await_after:)
    at late.mori:16:45 in a block
    at late.mori:14:1
  [101]

`Task.await_all` awaits its tasks in order, but waiting for one gives the others no more
time. Here the first task is sent at 2 s and answered at 6 s, within its deadline. The
second was sent at 0 s, so its answer, also at 6 s, comes a second too late.

  $ cat > batch.mori <<'MORI'
  > actor Worker(clock: Clock) {
  >   on answer(after delay: Duration) -> Int {
  >     clock.sleep(for: delay)
  >     42
  >   }
  > }
  > simulate(runs: 1) { sim ->
  >   let early = spawn Worker(clock: sim.clock)
  >   let later = spawn Worker(clock: sim.clock)
  >   let missed = async early.answer(after: 6s)
  >   sim.clock.sleep(for: 2s)
  >   let kept = async later.answer(after: 4s)
  >   print("#{Task.await_all([kept, missed])}")
  > }
  > MORI
  $ mori run batch.mori
  crash: the call to Worker#1's answer(after:) timed out after 5s; `within` after a call sets another limit
    in run 1 of 1 (seed c3817c016ba4ff30); `mori run --seed c3817c016ba4ff30 batch.mori` replays it
    at batch.mori:13:12 in a block
    at batch.mori:7:1
  [101]

`sim.settle()` returns once every other process is idle: none has a message to handle,
and none waits for time. Here the relay passes the line on as a cast, so nothing tells the
test when the log has it, and the relay's echo waits a second first.

  $ cat > settle.mori <<'MORI'
  > actor Log {
  >   state lines: List[String] = []
  > 
  >   on add(_ line: String) {
  >     lines.append(line)
  >   }
  > 
  >   on all() -> List[String] {
  >     lines
  >   }
  > }
  > 
  > actor Relay(next: Ref[Log], clock: Clock) {
  >   on pass(_ line: String) {
  >     send next.add(line)
  >     clock.sleep(for: 1s)
  >     send next.add("echo: #{line}")
  >   }
  > }
  > 
  > test "settle waits for casts and sleeps" {
  >   simulate(runs: 100) { sim ->
  >     let log = spawn Log()
  >     let relay = spawn Relay(next: log, clock: sim.clock)
  >     send relay.pass("hello")
  >     sim.settle()
  >     assert log.all() == ["hello", "echo: hello"]
  >   }
  > }
  > MORI
  $ mori test settle.mori
  test "settle waits for casts and sleeps" ... ok (100 runs)
  1 passed, 0 failed

A crashed actor is idle too, so settling does not check that actors survived. A failed
`assert` in an actor crashes that actor alone, and the test fails only when the crash
reaches it: here through a link. A test that expects the crash monitors the actor instead.

  $ cat > survived.mori <<'MORI'
  > actor Worker {
  >   on check() {
  >     assert 1 == 2
  >   }
  > }
  > 
  > actor Watcher {
  >   state downs: Int = 0
  > 
  >   on watch(_ w: Ref[Worker]) {
  >     let _ = monitor(w)
  >   }
  > 
  >   on down(watch: Monitor, reason: ExitReason) {
  >     downs += 1
  >   }
  > 
  >   on downs() -> Int {
  >     downs
  >   }
  > }
  > 
  > test "an unlinked worker's crash passes unseen" {
  >   simulate(runs: 1) { sim ->
  >     send spawn Worker().check()
  >     sim.settle()
  >   }
  > }
  > 
  > test "a linked worker's crash fails the test" {
  >   simulate(runs: 1) { sim ->
  >     send link(spawn Worker()).check()
  >     sim.settle()
  >   }
  > }
  > 
  > test "a monitored worker's crash is the behavior checked" {
  >   simulate(runs: 1) { sim ->
  >     let worker = spawn Worker()
  >     let watcher = spawn Watcher()
  >     watcher.watch(worker)
  >     sim.settle()
  >     send worker.check()
  >     sim.settle()
  >     assert watcher.downs() == 1
  >   }
  > }
  > MORI
  $ mori test survived.mori
  test "an unlinked worker's crash passes unseen" ... ok (1 run)
  crash in Worker#1 handling check(): assertion failed: 1 == 2
    left:  1
    right: 2
    at survived.mori:3:12 in Worker.check()
  test "a linked worker's crash fails the test" ... FAILED
    linked to Worker#1, which crashed: assertion failed: 1 == 2
    left:  1
    right: 2
    in run 1 of 1 (seed 131315c26dd7b358); `mori test --seed 131315c26dd7b358 survived.mori` replays it
    at survived.mori:32:10
  test "a monitored worker's crash is the behavior checked" ... ok (1 run)
  2 passed, 1 failed
  [1]

An actor's crash report waits until its run is over, and goes to standard error only if
the run failed, so runs that crash an actor on purpose stay quiet. Here every run crashes
the actor, and the call queued behind the crash fails with its reason (D0081), as the
first test expects, so it passes quietly. The second does not expect it, so its first run
fails, and that run's report shows.

  $ cat > crashes.mori <<'MORI'
  > actor Fragile {
  >   on poke() {
  >     panic("poked")
  >   }
  > 
  >   on alive() -> Bool {
  >     true
  >   }
  > }
  > 
  > test "a crash the test expects" {
  >   simulate(runs: 20) { sim ->
  >     let fragile = spawn Fragile()
  >     send fragile.poke()
  >     assert (try fragile.alive()) == Err(Ended(Crashed("poked")))
  >   }
  > }
  > 
  > test "a crash the test does not expect" {
  >   simulate(runs: 20) { sim ->
  >     let fragile = spawn Fragile()
  >     send fragile.poke()
  >     assert fragile.alive()
  >   }
  > }
  > MORI
  $ mori test crashes.mori
  test "a crash the test expects" ... ok (20 runs)
  crash in Fragile#1 handling poke(): poked
    at crashes.mori:3:5 in Fragile.poke()
  test "a crash the test does not expect" ... FAILED
    the call to Fragile#1's alive() failed: crashed: poked
    in run 1 of 20 (seed 89205283be529f37); `mori test --seed 89205283be529f37 crashes.mori` replays it
    at crashes.mori:23:12 in a block
    at crashes.mori:20:3
  1 passed, 1 failed
  [1]

A run's actors belong to it. One spawned outside the run cannot be reached from inside,
since its own run waits for this one to finish. A run count below one is a mistake.

  $ cat > outside.mori <<'MORI'
  > actor Store {
  >   on get() -> Int {
  >     1
  >   }
  > }
  > 
  > test "an actor from outside the run" {
  >   let store = spawn Store()
  >   simulate(runs: 10) { sim ->
  >     assert store.get() == 1
  >   }
  > }
  > 
  > test "no runs" {
  >   simulate(runs: 0) { sim -> () }
  > }
  > MORI
  $ mori test outside.mori
  test "an actor from outside the run" ... FAILED
    Store#1 was spawned outside this simulated run, so nothing in the run can reach it
    in run 1 of 10 (seed fb4c69fc0d2b344f); `mori test --seed fb4c69fc0d2b344f outside.mori` replays it
    at outside.mori:10:12 in a block
    at outside.mori:9:3
  test "no runs" ... FAILED
    `simulate` needs at least one run, not 0
    at outside.mori:15:3
  0 passed, 2 failed
  [1]

Tasks and monitors belong to their run as well. Waiting inside a run for a task whose call
went to an actor outside it crashes, since that actor cannot answer until the run ends, and
the task is left as it was for its own run to await. Monitors made by different runs never
compare equal, though each run numbers its own from one, and a run cannot cancel one made
outside it.

  $ cat > across.mori <<'MORI'
  > actor Counter {
  >   on tick() -> Int {
  >     1
  >   }
  > }
  > 
  > actor Reader {
  >   on read(_ task: Task[Int]) {
  >     let _ = task.await()
  >   }
  > }
  > 
  > actor Watcher {
  >   on watch(_ c: Ref[Counter]) -> Monitor {
  >     monitor(c)
  >   }
  >   on down(watch: Monitor, reason: ExitReason) {}
  > }
  > 
  > test "a task from outside the run" {
  >   let task = async spawn Counter().tick()
  >   simulate(runs: 1) { sim ->
  >     let _ = task.await()
  >   }
  > }
  > 
  > test "the task is left for its own run" {
  >   let task = async spawn Counter().tick()
  >   simulate(runs: 1) { sim ->
  >     send spawn Reader().read(task)
  >     sim.settle()
  >   }
  >   assert task.await() == 1
  > }
  > 
  > test "monitors of different runs" {
  >   let first = spawn Watcher().watch(spawn Counter())
  >   simulate(runs: 1) { sim ->
  >     assert spawn Watcher().watch(spawn Counter()) != first
  >     demonitor(first)
  >   }
  > }
  > MORI
  $ mori test across.mori
  test "a task from outside the run" ... FAILED
    Counter#1's tick() was called outside this simulated run, so its reply cannot come until the run ends
    in run 1 of 1 (seed bc198007a8d5d72c); `mori test --seed bc198007a8d5d72c across.mori` replays it
    at across.mori:23:13 in a block
    at across.mori:22:3
  test "the task is left for its own run" ... ok (1 run)
  test "monitors of different runs" ... FAILED
    Monitor#1 was made outside this simulated run, so nothing in the run can cancel it
    in run 1 of 1 (seed 6e6e74536c45cfe5); `mori test --seed 6e6e74536c45cfe5 across.mori` replays it
    at across.mori:40:5 in a block
    at across.mori:38:3
  1 passed, 2 failed
  [1]

A run's end frees the actors it leaves waiting. Kept, those of this test's runs would need more
memory than it may use here, on a system that can limit it: macOS cannot.

  $ cat > many.mori <<'MORI'
  > actor Idle {
  >   on ask() -> Int { 1 }
  > }
  > 
  > test "actors left waiting" {
  >   simulate(runs: 400_000) { sim ->
  >     let idle = spawn Idle()
  >     assert idle.ask() == 1
  >   }
  > }
  > MORI
  $ (ulimit -d 200000 2> /dev/null; mori test many.mori)
  test "actors left waiting" ... ok (400000 runs)
  1 passed, 0 failed
