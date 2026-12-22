Many actors on many threads (M18). A built program runs a scheduler thread for each core, or
MORI_THREADS of them (D0111). Here 100,000 relays pass tokens down a chain, each casting to
the next, and a token crosses to another thread whenever an idle one takes the next relay
from a busy one's queue. A relay keeps no stack between messages once 8192 are mapped: the
next process that needs one takes it. Each token carries a payload the script keeps, a
String long enough to be shared, so every relay that forwards it counts it atomically, on
whichever thread it runs (D0112). The output is the same on one thread and on eight, and
every block is freed. CI runs this file again under ThreadSanitizer, which reports nothing.

  $ cat > relay.mori <<'MORI'
  > actor Sink {
  >   state arrived: Int = 0
  >   state hops: Int = 0
  >   state bytes: Int = 0
  > 
  >   on arrive(hops count: Int, payload: String) {
  >     arrived += 1
  >     hops += count
  >     bytes += payload.length()
  >   }
  > 
  >   on arrived() -> Int {
  >     arrived
  >   }
  > 
  >   on totals() -> (Int, Int) {
  >     (hops, bytes)
  >   }
  > }
  > 
  > actor Relay(next: Ref[Relay]?, sink: Ref[Sink]) {
  >   on pass(hops hops: Int, payload payload: String) {
  >     match next {
  >       Some(n) -> n.pass(hops: hops + 1, payload: payload)
  >       None    -> sink.arrive(hops: hops + 1, payload: payload)
  >     }
  >   }
  > }
  > 
  > let relays = 100000
  > let tokens = 8
  > var payload = ""
  > for _ in 0..<16 {
  >   payload = "#{payload}leaf "
  > }
  > let sink = spawn Sink()
  > var first: Ref[Relay]? = None
  > for _ in 0..<relays {
  >   first = Some(spawn Relay(next: first, sink: sink))
  > }
  > if let Some(head) = first {
  >   for _ in 0..<tokens {
  >     head.pass(hops: 0, payload: payload)
  >   }
  > }
  > // The tokens travel while the script waits for them, a millisecond at a time.
  > for _ in 0..<100000 {
  >   break if sink.arrived() == tokens
  >   env.clock.sleep(for: 1ms)
  > }
  > let (hops, bytes) = sink.totals()
  > print("#{sink.arrived()} tokens went through #{relays} relays: #{hops} hops, #{bytes} bytes")
  > MORI
  $ mori build --check-leaks relay.mori
  $ MORI_THREADS=1 ./relay
  8 tokens went through 100000 relays: 800000 hops, 640 bytes
  $ MORI_THREADS=8 ./relay
  8 tokens went through 100000 relays: 800000 hops, 640 bytes

Casts, and an actor's wait for its next message, take no lock while no thread stops the others
(D0117). Here 8800 relays in supervised teams of 40 pass tokens down a chain, every sixteenth
hop calls a tally, and the script crashes one relay in each of 60 teams as the tokens pass. Each
crash stops the other threads mid-cast, and a restart ends and starts a life while others cast
to it. A relay restarted in place keeps its mailbox, and its crash held no token, so every
token arrives. CI runs this under ThreadSanitizer too.

  $ cat > storm.mori <<'MORI'
  > import std/supervisor.{Supervisor, OneForOne}
  > 
  > actor Sink {
  >   state arrived: Int = 0
  > 
  >   on arrive(after made: Int) {
  >     arrived += 1
  >   }
  > 
  >   on arrived() -> Int {
  >     arrived
  >   }
  > }
  > 
  > actor Tally {
  >   state seen: Int = 0
  > 
  >   on see() -> Int {
  >     seen += 1
  >     seen
  >   }
  > }
  > 
  > actor Relay(next: Ref[Relay]?, sink: Ref[Sink], tally: Ref[Tally]) {
  >   on pass(_ made: Int) {
  >     if made % 16 == 0 {
  >       let _ = tally.see()
  >     }
  >     match next {
  >       Some(n) -> n.pass(made + 1)
  >       None    -> sink.arrive(after: made + 1)
  >     }
  >   }
  > 
  >   on fail() {
  >     panic("worn out")
  >   }
  > }
  > 
  > let teams = 220
  > let size = 40
  > let rounds = 60
  > let sink = spawn Sink()
  > let tally = spawn Tally()
  > var next: Ref[Relay]? = None
  > var all: List[Ref[Relay]] = []
  > for _ in 0..<teams {
  >   var team: List[Ref[Actor]] = []
  >   for _ in 0..<size {
  >     let relay = spawn Relay(next: next, sink: sink, tally: tally)
  >     next = Some(relay)
  >     all.append(relay)
  >     team.append(relay)
  >   }
  >   let _ = Supervisor.start(strategy: OneForOne, children: team)
  > }
  > if let Some(head) = next {
  >   for round in 0..<rounds {
  >     head.pass(0)
  >     all[(round * 97) % teams * size + round % size].fail()
  >     env.clock.sleep(for: 100us)
  >   }
  > }
  > for _ in 0..<600_000 {
  >   break if sink.arrived() == rounds
  >   env.clock.sleep(for: 1ms)
  > }
  > print("#{sink.arrived()} of #{rounds} tokens arrived, #{tally.see() - 1} calls on the way")
  > MORI
  $ mori build --check-leaks storm.mori
  $ MORI_THREADS=1 ./storm 2>crashes
  60 of 60 tokens arrived, 33000 calls on the way
  $ grep -c "^crash in Relay" crashes
  60
  $ MORI_THREADS=8 ./storm 2>crashes
  60 of 60 tokens arrived, 33000 calls on the way
  $ grep -c "^crash in Relay" crashes
  60

The first worker asks its sibling to crash, then sleeps. On one thread the long timer
is always set before the crash. OneForAll ends that life while the timer is pending.
The next life sleeps on its own, shorter timer and replies. On eight threads a crash
can also race the start of the sleep.

With `busy`, the sibling sleeps briefly before crashing. The first worker now
spends its slices in a bounded loop. On one thread a slice must wake the sibling
when its timer expires. On eight threads a slice may have to stop for a restart
on another thread. Reaching the print would mean the loop finished first.

  $ cat > restart.mori <<'MORI'
  > import std/supervisor.{Supervisor, OneForAll}
  > actor Worker(clock: Clock, busy: Bool, out: Stdio) {
  >   on crash() {
  >     if busy { clock.sleep(for: 1ms) }
  >     panic("restart")
  >   }
  >   on wait(_ other: Ref[Worker]) -> Bool {
  >     other.crash()
  >     if busy {
  >       var total = 0
  >       for i in 0..<100_000_000 { total += i }
  >       out.print("missed restart at #{total}")
  >     } else {
  >       clock.sleep(for: 60s)
  >     }
  >     true
  >   }
  >   on ping() -> Int {
  >     clock.sleep(for: 1ms)
  >     1
  >   }
  > }
  > let busy = env.args.length() > 0
  > var replies = 0
  > for _ in 0..<16 {
  >   let a = spawn Worker(clock: env.clock, busy: busy, out: env.stdio)
  >   let b = spawn Worker(clock: env.clock, busy: busy, out: env.stdio)
  >   let _ = Supervisor.start(strategy: OneForAll, children: [a, b])
  >   let Err(Ended(Stopped)) = try a.wait(b) else { panic("missed restart") }
  >   replies += a.ping()
  > }
  > print("#{replies} replies")
  > MORI
  $ mori build --check-leaks restart.mori
  $ MORI_THREADS=1 ./restart 2>crashes
  16 replies
  $ grep -c "^crash in Worker" crashes
  16
  $ MORI_THREADS=8 ./restart 2>crashes
  16 replies
  $ grep -c "^crash in Worker" crashes
  16
  $ MORI_THREADS=1 ./restart busy 2>crashes
  16 replies
  $ grep -c "^crash in Worker" crashes
  16
  $ MORI_THREADS=8 ./restart busy 2>crashes
  16 replies
  $ grep -c "^crash in Worker" crashes
  16
