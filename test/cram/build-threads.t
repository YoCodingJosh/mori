Threads that run no process, and an actor that keeps to one (M18). A built program runs its
processes on a scheduler thread for each core (D0111). A C function declared `blocking fn`
runs on a thread of the blocking pool while only its process waits (D0114), and an actor that
declares `MainThread` runs on the program's main thread, with its C calls, blocking ones
included, while the others run on every core (D0115).

`MainThread` is a protocol with no messages, so an actor declares it as it declares any
other, and the interpreter, which runs every process on one thread, runs the program as it
is.

  $ cat > window.mori <<'MORI'
  > actor Window: MainThread {
  >   state frames: Int = 0
  > 
  >   on frame() -> Int {
  >     frames += 1
  >     frames
  >   }
  > }
  > 
  > let window = spawn Window()
  > var last = 0
  > for _ in 0..<100 {
  >   last = window.frame()
  > }
  > print("#{last} frames")
  > MORI
  $ mori run window.mori
  100 frames
  $ mori build --check-leaks window.mori && ./window
  100 frames

A small C library checks which thread calls it: the one that ran its constructor, before
`main`, is the main thread. It also notes each thread that calls `note_thread`, and naps.

  $ cat > threadcheck.c <<'C'
  > #include <pthread.h>
  > #include <stdbool.h>
  > #include <stdint.h>
  > #include <unistd.h>
  > 
  > static pthread_t main_thread;
  > static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
  > static pthread_t seen[64];
  > static int64_t seen_count;
  > static int napping;
  > 
  > __attribute__((constructor)) static void remember(void) { main_thread = pthread_self(); }
  > 
  > bool on_main_thread(void) { return pthread_equal(pthread_self(), main_thread); }
  > 
  > void note_thread(void) {
  >   pthread_mutex_lock(&lock);
  >   bool known = false;
  >   for (int64_t i = 0; i < seen_count; i++) known = known || pthread_equal(seen[i], pthread_self());
  >   if (!known && seen_count < 64) seen[seen_count++] = pthread_self();
  >   pthread_mutex_unlock(&lock);
  > }
  > 
  > int64_t threads_noted(void) {
  >   pthread_mutex_lock(&lock);
  >   int64_t n = seen_count;
  >   pthread_mutex_unlock(&lock);
  >   return n;
  > }
  > 
  > bool nap(long ms) {
  >   __atomic_store_n(&napping, 1, __ATOMIC_SEQ_CST);
  >   usleep((useconds_t)(ms * 1000));
  >   __atomic_store_n(&napping, 0, __ATOMIC_SEQ_CST);
  >   return on_main_thread();
  > }
  > 
  > bool still_napping(void) { return __atomic_load_n(&napping, __ATOMIC_SEQ_CST) != 0; }
  > C
  $ ${CC:-cc} -c threadcheck.c -o threadcheck.o && ar rcs libthreadcheck.a threadcheck.o

The M18 gate: every call from the window, which keeps to the main thread, comes from the main
thread, while sixteen spinners run on the others, and on the main one between frames. A
blocking call from the window runs on the main thread too, not on the pool. On one thread
everything runs on the main one.

  $ cat > window.mori <<'MORI'
  > extern "C" from "threadcheck" {
  >   fn on_main_thread() -> Bool
  >   fn note_thread()
  >   fn threads_noted() -> Int64
  >   blocking fn nap(ms: CLong) -> Bool
  > }
  > 
  > /// Draws frames: the library it calls must be called from the main thread.
  > actor Window: MainThread {
  >   state frames: Int = 0
  >   state strays: Int = 0
  > 
  >   on frame() -> Int {
  >     frames += 1
  >     if !unsafe { on_main_thread() } {
  >       strays += 1
  >     }
  >     frames
  >   }
  > 
  >   on nap_here() -> Bool {
  >     unsafe { nap(CLong.from(1)) }
  >   }
  > 
  >   on report() -> String {
  >     "#{frames} frames, #{strays} of them off the main thread"
  >   }
  > }
  > 
  > actor Spinner {
  >   on spin(rounds rounds: Int) -> Int {
  >     var total = 0
  >     for i in 0..<rounds {
  >       total += i % 7
  >       if i % 50000 == 0 {
  >         unsafe { note_thread() }
  >       }
  >     }
  >     total
  >   }
  > }
  > 
  > let window = spawn Window()
  > let spinners = (0..<16).map { _ -> spawn Spinner() }
  > let work = spinners.map { async it.spin(rounds: 2000000) }
  > for _ in 0..<500 {
  >   window.frame()
  > }
  > print(window.report())
  > print("a blocking call from the window naps on the main thread: #{window.nap_here()}")
  > let totals = Task.await_all(work)
  > print("#{totals.length()} spinners, on more than one thread: #{unsafe { threads_noted() } > 1}")
  > MORI
  $ CFLAGS="-L. $CFLAGS" mori build --check-leaks window.mori
  $ MORI_THREADS=4 ./window
  500 frames, 0 of them off the main thread
  a blocking call from the window naps on the main thread: true
  16 spinners, on more than one thread: true
  $ ./window | head -2
  500 frames, 0 of them off the main thread
  a blocking call from the window naps on the main thread: true
  $ MORI_THREADS=1 ./window
  500 frames, 0 of them off the main thread
  a blocking call from the window naps on the main thread: true
  16 spinners, on more than one thread: false

A blocking call parks only its process. On a single scheduler thread, the sleeper's nap runs
on the pool, so the script goes on and the ticker answers while the nap lasts; the nap was
not on the main thread. Declared without `blocking`, the nap would hold the only scheduler
thread, and nothing would tick until it ended.

  $ cat > pool.mori <<'MORI'
  > extern "C" from "threadcheck" {
  >   fn on_main_thread() -> Bool
  >   blocking fn nap(ms: CLong) -> Bool
  >   fn still_napping() -> Bool
  > }
  > 
  > actor Sleeper {
  >   on nap(for ms: Int) -> Bool {
  >     unsafe { nap(CLong.from(ms)) }
  >   }
  > }
  > 
  > actor Ticker {
  >   state ticks: Int = 0
  > 
  >   on tick() -> Int {
  >     ticks += 1
  >     ticks
  >   }
  > }
  > 
  > let sleeper = spawn Sleeper()
  > let ticker = spawn Ticker()
  > let napped = async sleeper.nap(for: 300)
  > for _ in 0..<1000 {
  >   break if unsafe { still_napping() }
  >   env.clock.sleep(for: 1ms)
  > }
  > var during = 0
  > for _ in 0..<5 {
  >   if unsafe { still_napping() } {
  >     during = ticker.tick()
  >   }
  > }
  > print("ticked #{during} times while the nap ran")
  > print("the nap ran on the main thread: #{napped.await()}")
  > MORI
  $ CFLAGS="-L. $CFLAGS" mori build --check-leaks pool.mori
  $ MORI_THREADS=1 ./pool
  ticked 5 times while the nap ran
  the nap ran on the main thread: false
  $ sed 's/  blocking fn nap/  fn nap/' pool.mori > held.mori
  $ CFLAGS="-L. $CFLAGS" mori build --check-leaks held.mori
  $ MORI_THREADS=1 ./held
  ticked 0 times while the nap ran
  the nap ran on the main thread: true

Independent batches give the same answers as the serial kernels (bench.t) with one
or several threads.

  $ cp ../../bench/*.mori .
  $ doc='{"id":2,"name":"Mori","active":true,"note":"森"}'
  $ mori build --check-leaks parallel.mori
  $ for t in 1 4; do
  >   MORI_THREADS=$t ./parallel 8 pairs 森 林 森
  >   MORI_THREADS=$t ./parallel 3 grid 20
  >   MORI_THREADS=$t ./parallel 3 json 7 "$doc"
  > done
  times: 6
  min_distance: 0
  33118
  14
  times: 6
  min_distance: 0
  33118
  14

Compare odd widths with the serial interpreter, including a row shorter than
the worker count and a grid that distributes unevenly across the workers.

  $ mori build --release --check-leaks mandelbrot.mori
  $ check_grid() {
  >   mori run mandelbrot.mori "$1" > run.txt || return 1
  >   ./mandelbrot "$1" > built.txt && diff run.txt built.txt || return 1
  >   for t in 1 4; do
  >     MORI_THREADS=$t ./parallel 8 grid "$1" > built.txt && diff run.txt built.txt || return 1
  >   done
  > }
  $ check_grid 1 && check_grid 7 && check_grid 9 && check_grid 17 && check_grid 31

Two actors print their progress at the end of each row. On one thread
the order must match the interpreter across slices, including searches
that hit on the last test and those that use the full limit.

  $ cat > progress.mori <<'MORI'
  > import mandelbrot.{steps}
  > actor Probe(out: Stdio) {
  >   on run(_ id: String) -> Int {
  >     var total = 0
  >     for row in 0..<100 {
  >       for j in 0..<33 {
  >         total += steps(row.to_float() * 0.02 - 1.5, ci: j.to_float() * 0.0625 - 1.0, limit: 99)
  >       }
  >       out.print("#{id} #{row} #{total}")
  >     }
  >     total
  >   }
  > }
  > let a = spawn Probe(out: env.stdio)
  > let b = spawn Probe(out: env.stdio)
  > let jobs = [async a.run("a"), async b.run("b")]
  > print("#{Task.await_all(jobs)}")
  > MORI
  $ mori build --release --emit-c progress.mori | grep -c 'mori_ticks('
  1
  $ mori run progress.mori > run.txt
  $ mori build --release --check-leaks progress.mori
  $ MORI_THREADS=1 ./progress > built.txt
  $ diff run.txt built.txt
  $ tail -1 built.txt
  [140893, 140893]

The first nonempty random draw may run on any worker. Check the alphabet
and length of each result without relying on a particular draw order.

  $ cat > draws.mori <<'MORI'
  > import std/random.{Random, UrlSafe}
  > actor Draw(rng: Random) {
  >   on run() -> String { rng.string(length: 64, from: UrlSafe) }
  > }
  > print(env.random.string(length: 0, from: UrlSafe).length().show())
  > let workers = (0..<32).map { _ -> spawn Draw(rng: env.random) }
  > let jobs = workers.map { async it.run() }
  > let results = Task.await_all(jobs)
  > print("#{results.filter { it.length() == 64 && it =~ /^[A-Za-z0-9_-]+$/ }.length()}")
  > MORI
  $ mori build --check-leaks draws.mori
  $ MORI_THREADS=1 ./draws
  0
  32
  $ MORI_THREADS=8 ./draws
  0
  32

Keep a loopback socket waiting while a ring passes messages.

  $ mori build --check-leaks ring.mori
  $ MORI_THREADS=1 ./ring 4 2 10 listen
  2 tokens made 20 hops around 4 actors
  $ MORI_THREADS=4 ./ring 4 2 10 listen
  2 tokens made 20 hops around 4 actors

A request that has been answered leaves alone what it linked to (D0178), which may be at work on another
thread, or be finishing there itself.

  $ cat > busy.mori <<'MORI'
  > import std/http.{Client, Response, Server}
  > 
  > actor Busy {
  >   state n: Int = 0
  >   on spin(_ k: Int) {
  >     for i in 0..<k { n = (n + i) % 1_000_003 }
  >   }
  >   on leave() { finish }
  > }
  > 
  > actor Asker(net: Net, port: Int) {
  >   on ask(_ k: Int) -> Int {
  >     let client = Client.new(net)
  >     var ok = 0
  >     for _ in 0..<k {
  >       match client.get("http://localhost:#{port}/") {
  >         Ok(r) -> { if r.status.code == 200 { ok += 1 } }
  >         Err(_) -> ()
  >       }
  >     }
  >     ok
  >   }
  > }
  > 
  > let Ok(server) = Server.start(env.net, port: 0) { _ ->
  >   let busy = spawn Busy()
  >   link(busy)
  >   for _ in 0..<20 { send busy.spin(300) }
  >   send busy.leave()
  >   Response.text("ok")
  > } else { panic("no server") }
  > let askers = (0..<6).map { _ -> spawn Asker(net: env.net, port: server.port()) }
  > print("#{Task.await_all(askers.map { async it.ask(80) within 1m })}")
  > server.stop()
  > MORI
  $ mori build busy.mori
  $ for _ in 1 2 3; do MORI_THREADS=8 timeout 60 ./busy 2>&1 | tail -3; done
  [80, 80, 80, 80, 80, 80]
  [80, 80, 80, 80, 80, 80]
  [80, 80, 80, 80, 80, 80]

A life's end may take others with it that are running on other threads, which have to stop first. Here a
supervisor gives up as it starts, because more of its children had crashed than it may restart, after it
took others that are at work.

  $ cat > gives-up.mori <<'MORI'
  > import std/supervisor.{OneForOne, Supervisor}
  > 
  > actor Busy {
  >   state n: Int = 0
  >   on spin(_ k: Int) {
  >     for i in 0..<k {
  >       n = (n + i) % 1_000_003
  >     }
  >   }
  > }
  > 
  > actor Broken {
  >   on fail() {
  >     panic("broken")
  >   }
  > }
  > 
  > actor Starter {
  >   on start() {
  >     let broken = (0..<4).map { _ -> spawn Broken() }
  >     for b in broken {
  >       let _ = try b.fail()
  >     }
  >     let busy = (0..<4).map { _ -> spawn Busy() }
  >     for b in busy {
  >       for _ in 0..<20 {
  >         send b.spin(300)
  >       }
  >     }
  >     // It takes the busy ones, and then has more to restart than it may.
  >     let _ = Supervisor.start(strategy: OneForOne, children: [
  >       busy[0],
  >       busy[1],
  >       busy[2],
  >       busy[3],
  >       broken[0],
  >       broken[1],
  >       broken[2],
  >       broken[3],
  >     ])
  >   }
  > }
  > 
  > var failed = 0
  > for _ in 0..<50 {
  >   let four = (0..<4).map { _ -> spawn Starter() }
  >   for s in four {
  >     send s.start()
  >   }
  >   for s in four {
  >     match try s.start() within 1m {
  >       Ok(_)  -> ()
  >       Err(_) -> { failed += 1 }
  >     }
  >   }
  > }
  > print("#{failed} starts failed")
  > MORI
  $ mori build gives-up.mori
  $ for _ in 1 2 3; do MORI_THREADS=8 timeout 60 ./gives-up 2> err; grep -c Sanitizer err || true; done
  200 starts failed
  0
  200 starts failed
  0
  200 starts failed
  0

Actors here end in every way there is, tied together in every way there is, while other threads hold
their Refs, call them and give up on them. Then the run ends in the middle of it.

  $ cat > tangle.mori <<'MORI'
  > import std/supervisor.{OneForOne, Supervisor}
  > 
  > actor Node(board: Ref[Board]) {
  >   state held: List[Ref[Node]] = []
  >   state sum: Int = 0
  > 
  >   on spin(_ k: Int) {
  >     for i in 0..<k {
  >       sum = (sum + i) % 1_000_003
  >     }
  >   }
  > 
  >   on sum(after k: Int) -> Int {
  >     for i in 0..<k {
  >       sum = (sum + i) % 1_000_003
  >     }
  >     sum
  >   }
  > 
  >   on hold(_ other: Ref[Node]) {
  >     held.append(other)
  >   }
  > 
  >   on tie(_ other: Ref[Node]) {
  >     link(other)
  >   }
  > 
  >   on watch(_ other: Ref[Node]) {
  >     let m = monitor(other)
  >     if sum % 3 == 0 { demonitor(m) }
  >   }
  > 
  >   on fail() {
  >     panic("broken")
  >   }
  > 
  >   on close() -> Int {
  >     finish sum
  >   }
  > 
  >   on down(_ m: Monitor, reason: ExitReason) {
  >     sum += 1
  >   }
  > }
  > 
  > /// Keeps a few of the others' nodes, so that those who use them did not make them.
  > actor Board {
  >   state nodes: List[Ref[Node]] = []
  > 
  >   on swap(_ n: Ref[Node]) -> Ref[Node]? {
  >     nodes.append(n)
  >     if nodes.length() > 8 { Some(nodes.remove(at: 0)) } else { None }
  >   }
  > 
  >   on clear() {
  >     nodes = []
  >   }
  > }
  > 
  > actor Driver(board: Ref[Board], seed: Int) {
  >   on drive(_ rounds: Int) -> Int {
  >     for i in 0..<rounds {
  >       let pick = (i * 7 + seed * 13) % 12
  >       let a = spawn Node(board: board)
  >       let b = spawn Node(board: board)
  >       let c = spawn Node(board: board)
  >       let _ = try a.hold(b)
  >       let _ = try b.watch(c)
  >       send a.spin(400)
  >       send c.spin(400)
  >       if pick % 2 == 0 { let _ = try a.tie(c) }
  >       if pick % 3 == 0 {
  >         let app = Supervisor.start(strategy: OneForOne, children: [b])
  >         let _ = try b.fail()
  >         let _ = app.restarts()
  >       }
  >       if let Some(n) = board.swap(c) {
  >         send n.hold(a)
  >         let _ = try n.sum(after: 2_000) within 20us
  >         if pick % 4 == 1 { let _ = try n.fail() }
  >         let _ = try n.close()
  >       }
  >       let _ = try a.close()
  >       let _ = try b.close()
  >     }
  >     rounds
  >   }
  > }
  > 
  > let board = spawn Board()
  > let drivers = (0..<6).map { spawn Driver(board: board, seed: it) }
  > let done = drivers.map { async it.drive(150) within 1m }
  > print("#{Task.await_all(done).sum()}")
  > // And the run ends while they are at it.
  > for d in drivers {
  >   send d.drive(100_000)
  > }
  > env.clock.sleep(for: 30ms)
  > print("over")
  > MORI
  $ mori build tangle.mori
  $ for n in 2 8 8; do MORI_THREADS=$n timeout 60 ./tangle 2> err; grep 'Sanitizer\|internal error' err || true; done
  900
  over
  900
  over
  900
  over
