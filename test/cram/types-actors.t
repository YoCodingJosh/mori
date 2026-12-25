A send to an actor waits until its message is handled (D0148); `send`, `try` and `async`
change how a message goes (D0041). An actor handles every
message of the protocols it declares, and `down` when it monitors (D0047).

  $ cat > actors.mori <<'MORI'
  > protocol Listener {
  >   on hear(line: String)
  > }
  > actor Member: Listener {
  > }
  > actor Store {
  >   state items: Map[String, String] = %{}
  >   on get(_ key: String) -> String? { items.get(key) }
  >   on put(_ key: String, value: String) { items[key] = value }
  >   on clear() -> () { items = %{} }
  > }
  > actor Room {
  >   on join(_ member: Ref[Actor]) { monitor(member) }
  > }
  > let store = spawn Store()
  > let saved = try store.put("a", value: "b")
  > let cleared = async store.clear()
  > let size = try "forest".length()
  > MORI
  $ mori check actors.mori
  error[E0091]: `Member` does not handle `hear(_:)`, which `Listener` declares
   --> actors.mori:4:15
    |
  4 | actor Member: Listener {
    |               ^^^^^^^^ declared here
    = note: an actor handles every message of each protocol it declares (D0041)
    = help: add the handlers
  
  error[E0092]: `Room` monitors an actor, but has no `down` handler
    --> actors.mori:13:35
     |
  13 |   on join(_ member: Ref[Actor]) { monitor(member) }
     |                                   ^^^^^^^ monitored here
     = note: the runtime sends `down` when a monitored actor ends, and an actor that monitors handles it (D0047)
     = help: add the handler
  
  error[E0090]: `try` needs a message to an actor
    --> actors.mori:18:16
     |
  18 | let size = try "forest".length()
     |                ^^^^^^^^^^^^^^^^^ not a message
     = note: `send`, `try` and `async` work on a message to an actor's handler, as `try store.get(key)` (D0041)
     = help: remove `try`
  
  [1]

The runtime sends `down(_:reason:)`, so a `down` handler has those labels as well as a
`Monitor`, an `ExitReason` and no result. Its local names are free: the fix keeps `why`
and labels it `reason`.

  $ cat > downs.mori <<'MORI'
  > actor Pool {
  >   on watch(_ worker: Ref[Actor]) { monitor(worker) }
  >   on down(m: Monitor, why: ExitReason) {}
  > }
  > actor Tally {
  >   state total: Int = 0
  >   on watch(_ worker: Ref[Actor]) { monitor(worker) }
  >   on down(watch: Int, reason: String) { total += watch }
  > }
  > MORI
  $ mori check downs.mori
  error[E0092]: this `down` is `down(_:why:)`, but the runtime sends `down(_:reason:)`
   --> downs.mori:3:6
    |
  3 |   on down(m: Monitor, why: ExitReason) {}
    |      ^^^^ this is `on down(m: Monitor, why: ExitReason)`
    = note: the runtime sends `on down(watch: Monitor, reason: ExitReason)` (D0047)
    = help: label it as the runtime sends it
  
  error[E0092]: `down` takes the monitor and the reason its actor ended
   --> downs.mori:8:6
    |
  8 |   on down(watch: Int, reason: String) { total += watch }
    |      ^^^^ this is `on down(watch: Int, reason: String)`
    = note: the runtime sends `on down(watch: Monitor, reason: ExitReason)` (D0047)
  
  [1]

An actor's private function runs inside the actor, so its own code only calls it, and not
from inside a block (D0077): a function value or a block can leave the actor, and calling
it there would reach the actor's state from outside.

  $ cat > helpers.mori <<'MORI'
  > actor Counter {
  >   state count: Int = 0
  > 
  >   fn add(_ n: Int) -> Int {
  >     count += n
  >     count
  >   }
  > 
  >   on callback() -> (Int) -> Int {
  >     add
  >   }
  > 
  >   on each(_ xs: List[Int]) -> List[Int] {
  >     xs.map { add(it) }
  >   }
  > 
  >   on total(_ xs: List[Int]) -> Int {
  >     for x in xs {
  >       add(x)
  >     }
  >     5 |> add
  >   }
  > }
  > MORI
  $ mori check helpers.mori
  error[E0101]: `add` runs inside `Counter`, so it can only be called
    --> helpers.mori:10:5
     |
  10 |     add
     |     ^^^ used as a value
     = note: a function value can leave the actor, and calling it there would change `Counter`'s state from outside (D0077)
     = note: code outside the actor sends it a message instead, whose handler calls `add`
  
  error[E0101]: a block cannot call `add`, which runs inside `Counter`
    --> helpers.mori:14:14
     |
  14 |     xs.map { add(it) }
     |              ^^^ called inside a block
     = note: a block can leave the actor, as a value or in a message, so it cannot reach `Counter`'s state (D0043, D0077)
     = note: use a `for` loop, or call `add` outside the block
  
  [1]

A plain send waits until its message is handled, even when the handler returns nothing, so the
last line of a script is handled too (D0148).

  $ cat > ends.mori <<'MORI'
  > actor Logger(out: Stdio) {
  >   on log(_ message: String) {
  >     out.print(message)
  >   }
  > 
  >   on flush() -> Bool {
  >     true
  >   }
  > }
  > 
  > let logger = spawn Logger(out: env.stdio)
  > logger.log("first")
  > logger.log("done")
  > MORI
  $ mori check ends.mori
  $ mori run ends.mori
  first
  done
  $ cat > waits.mori <<'MORI'
  > actor Logger(out: Stdio) {
  >   on log(_ message: String) {
  >     out.print(message)
  >   }
  > 
  >   on flush() -> Bool {
  >     true
  >   }
  > }
  > 
  > let logger = spawn Logger(out: env.stdio)
  > logger.log("first")
  > if logger.flush() {
  >   send logger.log("done")
  > }
  > logger.flush()
  > MORI
  $ mori check waits.mori
  $ mori run waits.mori
  first
  done

A message to an actor's own function gets the fix that makes it a handler.

  $ cat > own.mori <<'MORI'
  > actor Counter {
  >   state n: Int = 0
  >   fn add(_ by: Int) { n = n + by }
  >   on total() -> Int { n }
  > }
  > let counter = spawn Counter()
  > send counter.add(1)
  > MORI
  $ mori check own.mori
  error[E0083]: `Counter` has no handler `add`
   --> own.mori:7:14
    |
  7 | send counter.add(1)
    |              ^^^
    = note: `fn add` is the actor's own, which only its code can call (D0041)
    = help: make `add` a handler, `on add(...)`
  
  [1]
