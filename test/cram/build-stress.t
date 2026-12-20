Many actors on many threads (M18). A built program runs a scheduler thread for each core, or
MORI_THREADS of them (D0111). Here 100,000 relays pass tokens down a chain, each casting to
the next, and a token crosses to another thread whenever an idle one takes the next relay
from a busy one's queue. A relay keeps no stack between messages once 8192 are mapped: the
next process that needs one takes it. The output is the same on one thread and on eight, and
every block is freed. CI runs this file again under ThreadSanitizer, which reports nothing.

  $ cat > relay.mori <<'MORI'
  > actor Sink {
  >   state arrived: Int = 0
  >   state hops: Int = 0
  > 
  >   on arrive(hops count: Int) {
  >     arrived += 1
  >     hops += count
  >   }
  > 
  >   on arrived() -> Int {
  >     arrived
  >   }
  > 
  >   on hops() -> Int {
  >     hops
  >   }
  > }
  > 
  > actor Relay(next: Ref[Relay]?, sink: Ref[Sink]) {
  >   on pass(hops hops: Int) {
  >     match next {
  >       Some(n) -> n.pass(hops: hops + 1)
  >       None    -> sink.arrive(hops: hops + 1)
  >     }
  >   }
  > }
  > 
  > let relays = 100000
  > let tokens = 8
  > let sink = spawn Sink()
  > var first: Ref[Relay]? = None
  > for _ in 0..<relays {
  >   first = Some(spawn Relay(next: first, sink: sink))
  > }
  > if let Some(head) = first {
  >   for _ in 0..<tokens {
  >     head.pass(hops: 0)
  >   }
  > }
  > // The tokens travel while the script waits for them, a millisecond at a time.
  > for _ in 0..<100000 {
  >   break if sink.arrived() == tokens
  >   env.clock.sleep(for: 1ms)
  > }
  > print("#{sink.arrived()} tokens went through #{relays} relays: #{sink.hops()} hops")
  > MORI
  $ mori build --check-leaks relay.mori
  $ MORI_THREADS=1 ./relay
  8 tokens went through 100000 relays: 800000 hops
  $ MORI_THREADS=8 ./relay
  8 tokens went through 100000 relays: 800000 hops
