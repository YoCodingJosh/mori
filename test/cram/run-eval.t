`Mori.eval[T]` checks code as a script whose `env` holds only the capabilities its caller
grants, runs it in a process of its own under a budget, and gives `Ok` with the value of its
last statement or an `EvalError` (D0049, D0085). The M11 gate lists what these show;
plugin-sandbox runs plugins as a host would (run-corpus.t).

host.mori runs each plugin named on its command line, granted standard output only. A plugin
that checks gives its value; one that does not is `Rejected` with every error, each by its
line counted from the plugin's first; one that spends its budget is `OutOfBudget`, and one
that crashes is `Failed` with the crash's message.

  $ cat > host.mori <<'MORI'
  > // Runs each plugin named on the command line with `Mori.eval[String]`, granted standard
  > // output only, and prints what came of it.
  > let dir = env.fs.dir(".").read_only()
  > let budget = Budget { reductions: 100_000, bytes: 16_000_000 }
  > for path in env.args {
  >   match dir.read(path) {
  >     Ok(code) -> print("#{path}: #{Mori.eval[String](code, caps: [Stdio(env.stdio)], budget)}")
  >     Err(e)   -> print("#{path}: #{e}")
  >   }
  > }
  > MORI
  $ cat > answer.mori <<'MORI'
  > print("computing")
  > "#{6 * 7}"
  > MORI
  $ cat > typo.mori <<'MORI'
  > let total: Int = "forty-two"
  > let doubled = totl * 2
  > "#{doubled}"
  > MORI
  $ cat > spin.mori <<'MORI'
  > fn spin(n: Int) -> Int {
  >   spin(n + 1)
  > }
  > "#{spin(0)}"
  > MORI
  $ cat > crash.mori <<'MORI'
  > let primes = [2, 3, 5, 7]
  > "the fifth prime is #{primes[4]}"
  > MORI
  $ cat > never.mori <<'MORI'
  > panic("on purpose")
  > MORI
  $ mori run host.mori answer.mori typo.mori spin.mori crash.mori never.mori
  computing
  answer.mori: Ok("42")
  typo.mori: Err(Rejected([Diagnostic { line: 2, message: "unknown name `totl`" }]))
  spin.mori: Err(OutOfBudget(100000 reductions))
  crash.mori: Err(Failed("index 4 is out of bounds for a list of length 4"))
  never.mori: Err(Failed("on purpose"))

A `return` in a plugin's statements, here inside an `if`, is `Rejected` as well, rather than
ending its host (D0088).

  $ printf 'if true {\n  return "early"\n}\n"late"\n' > exits.mori
  $ mori run host.mori exits.mori
  exits.mori: Err(Rejected([Diagnostic { line: 2, message: "`return` is not inside a function or block" }]))

So is a value of another type that holds an annotation's untracked captures, such as a
written `Regex`, which the host would otherwise read as its `String`.

  $ printf 'let r: Regex = /abc/\nr\n' > pattern.mori
  $ mori run host.mori pattern.mori
  pattern.mori: Err(Rejected([Diagnostic { line: 2, message: "the plugin must end with a `String`, not a `Regex`" }]))

Each grant puts one capability in the plugin's `env`, under the name `Env` gives it, and a
`Dir` grant is `env.dir`. `print` and `stdin` come with `Stdio`. Without its grant, naming a
capability is an error the check finds, so the plugin never runs. A granted directory reaches
only itself (D0063).

  $ cat > grants.mori <<'MORI'
  > // Runs each plugin named on the command line granted every capability there is, and then
  > // granted none.
  > let dir = env.fs.dir(".")
  > let budget = Budget { reductions: 100_000, bytes: 16_000_000 }
  > let every = [
  >   Stdio(env.stdio),
  >   Clock(env.clock),
  >   Random(env.random),
  >   Net(env.net),
  >   Dir(env.fs.dir("box")),
  > ]
  > for path in env.args {
  >   let code = match dir.read(path) {
  >     Ok(text) -> text
  >     Err(e)   -> panic("#{e}")
  >   }
  >   print("#{path}: #{Mori.eval[String](code, caps: every, budget)}")
  >   print("#{path} with nothing: #{Mori.eval[String](code, caps: [], budget)}")
  > }
  > MORI
  $ mkdir box
  $ cat > stdio.mori <<'MORI'
  > print("first line of input: #{stdin.read_line()}")
  > env.stdio.print("printed through env.stdio")
  > "printed"
  > MORI
  $ cat > clock.mori <<'MORI'
  > let start = env.clock.now()
  > env.clock.sleep(for: 5ms)
  > "slept"
  > MORI
  $ cat > random.mori <<'MORI'
  > import std/random
  > let code = env.random.string(length: 8, from: random.UrlSafe)
  > "a code of #{code.length()} characters"
  > MORI
  $ cat > net.mori <<'MORI'
  > let net = env.net
  > "holds a Net"
  > MORI
  $ cat > dir.mori <<'MORI'
  > let wrote = env.dir.write("note.txt", text: "kept")
  > let read = env.dir.read("note.txt")
  > let outside = env.dir.read("../grants.mori")
  > "#{wrote}, #{read}, #{outside}"
  > MORI
  $ printf 'hello\n' | mori run grants.mori stdio.mori clock.mori random.mori net.mori dir.mori
  first line of input: Some("hello")
  printed through env.stdio
  stdio.mori: Ok("printed")
  stdio.mori with nothing: Err(Rejected([Diagnostic { line: 1, message: "`print` was not granted to this plugin" }, Diagnostic { line: 1, message: "`stdin` was not granted to this plugin" }]))
  clock.mori: Ok("slept")
  clock.mori with nothing: Err(Rejected([Diagnostic { line: 1, message: "`env.clock` was not granted to this plugin" }, Diagnostic { line: 2, message: "`env.clock` was not granted to this plugin" }]))
  random.mori: Ok("a code of 8 characters")
  random.mori with nothing: Err(Rejected([Diagnostic { line: 2, message: "`env.random` was not granted to this plugin" }]))
  net.mori: Ok("holds a Net")
  net.mori with nothing: Err(Rejected([Diagnostic { line: 1, message: "`env.net` was not granted to this plugin" }]))
  dir.mori: Ok("Ok(()), Ok(\"kept\"), Err(../grants.mori is outside box)")
  dir.mori with nothing: Err(Rejected([Diagnostic { line: 1, message: "`env.dir` was not granted to this plugin" }, Diagnostic { line: 2, message: "`env.dir` was not granted to this plugin" }, Diagnostic { line: 3, message: "`env.dir` was not granted to this plugin" }]))
  $ cat box/note.txt
  kept

A budget counts reductions, the calls and loop steps a slice counts, and bytes, the memory
the plugin's processes keep: garbage they drop young is free (D0085). A loop that keeps every
value it makes runs out of bytes, one that drops them does not, and either runs out of
reductions under a small enough budget. A constant computed while checking counts too, so a
plugin cannot hide a loop in one.

  $ cat > budgets.mori <<'MORI'
  > // Runs each plugin named on the command line under a small budget of each kind.
  > let dir = env.fs.dir(".")
  > let budgets = [
  >   Budget { reductions: 1_000, bytes: 16_000_000 },
  >   Budget { reductions: 10_000_000, bytes: 1_000_000 },
  > ]
  > for path in env.args {
  >   let code = match dir.read(path) {
  >     Ok(text) -> text
  >     Err(e)   -> panic("#{e}")
  >   }
  >   for budget in budgets {
  >     print("#{path} with #{budget}: #{Mori.eval[String](code, caps: [], budget)}")
  >   }
  > }
  > MORI
  $ cat > count.mori <<'MORI'
  > var total = 0
  > for i in 1..=500 {
  >   total += i
  > }
  > "#{total}"
  > MORI
  $ cat > hoard.mori <<'MORI'
  > var kept: List[Int] = []
  > for i in 0..<1_000_000 {
  >   kept.append(i)
  > }
  > "kept #{kept.length()}"
  > MORI
  $ cat > churn.mori <<'MORI'
  > var last = ""
  > for i in 0..<20_000 {
  >   last = "number #{i}"
  > }
  > last
  > MORI
  $ cat > constant.mori <<'MORI'
  > const forever: Int = spin(0)
  > fn spin(n: Int) -> Int {
  >   spin(n + 1)
  > }
  > "#{forever}"
  > MORI
  $ mori run budgets.mori count.mori hoard.mori churn.mori constant.mori
  count.mori with Budget { reductions: 1000, bytes: 16000000 }: Ok("125250")
  count.mori with Budget { reductions: 10000000, bytes: 1000000 }: Ok("125250")
  hoard.mori with Budget { reductions: 1000, bytes: 16000000 }: Err(OutOfBudget(1000 reductions))
  hoard.mori with Budget { reductions: 10000000, bytes: 1000000 }: Err(OutOfBudget(1000000 bytes))
  churn.mori with Budget { reductions: 1000, bytes: 16000000 }: Err(OutOfBudget(1000 reductions))
  churn.mori with Budget { reductions: 10000000, bytes: 1000000 }: Ok("number 19999")
  constant.mori with Budget { reductions: 1000, bytes: 16000000 }: Err(OutOfBudget(1000 reductions))
  constant.mori with Budget { reductions: 10000000, bytes: 1000000 }: Err(OutOfBudget(10000000 reductions))

A plugin may take exactly as many reductions as its budget allows: this loop takes 500.

  $ cat > edge.mori <<'MORI'
  > let code = "for i in 1..=500 {\n}\n\"done\""
  > for n in [499, 500, 501] {
  >   let budget = Budget { reductions: n, bytes: 16_000_000 }
  >   print("#{n}: #{Mori.eval[String](code, caps: [], budget)}")
  > }
  > MORI
  $ mori run edge.mori
  499: Err(OutOfBudget(499 reductions))
  500: Ok("done")
  501: Ok("done")

The steps a plugin makes count against its budget however they are run. Before a
simulation starts, the steps already made are charged, so its loop sees only what is left,
and the plugin's slice starts again after it. Here five loop steps run in the plugin's
process, then five in a simulation and one call to its block: eleven in all.

  $ cat > nested.mori <<'MORI'
  > let code = "for i in 1..=5 {\n}\nsimulate(runs: 1) { sim -> for j in 1..=5 {\n} }\n42"
  > for n in [10, 11] {
  >   let budget = Budget { reductions: n, bytes: 16_000_000 }
  >   print("#{n}: #{Mori.eval[Int](code, caps: [], budget)}")
  > }
  > MORI
  $ mori run nested.mori
  10: Err(OutOfBudget(10 reductions))
  11: Ok(42)

The value a plugin ends with counts too, so one that ends right after building a string
too large for its budget runs out of bytes, as it would one loop step later.

  $ cat > final.mori <<'MORI'
  > let small = Budget { reductions: 100_000, bytes: 1_000_000 }
  > let prefix = "let x = \"0123456789abcdef\".repeat(15_000)\n"
  > let join = "[x, x, x, x, x, x, x, x].join(\"\")"
  > for code in ["#{prefix}#{join}", "#{prefix}let out = #{join}\nfor _ in 1..=1 { }\nout"] {
  >   match Mori.eval[String](code, caps: [], budget: small) {
  >     Ok(s)  -> print("gave #{s.length()} bytes")
  >     Err(e) -> print("#{e}")
  >   }
  > }
  > MORI
  $ mori run final.mori
  OutOfBudget(1000000 bytes)
  OutOfBudget(1000000 bytes)

A limit can be as large as an `Int` goes, beyond what the runtime counts to. No plugin could
reach it, so it simply never runs out.

  $ cat > largest.mori <<'MORI'
  > let budget = Budget { reductions: 9_223_372_036_854_775_807, bytes: 9_223_372_036_854_775_807 }
  > print("#{Mori.eval[Int]("for i in 1..=10_000 {\n}\n1", caps: [], budget)}")
  > MORI
  $ mori run largest.mori
  Ok(1)

A primitive that builds a value whose size an argument gives, such as `String.repeat`, a
range's `to_list`, `to_fixed`, a `BigInt` power or a random string, charges it before building
it, so a plugin that could not hold it runs out of bytes at once (D0086). A value that grows
from one the plugin holds, as a doubled string does, is stopped by the sample that takes the
plugin over its budget, without waiting for its slice to end. A range's `fold` steps through
its numbers without building their list, so it holds nothing.

  $ cat > sizes.mori <<'MORI'
  > // Runs each plugin named on the command line, granted randomness, under one budget.
  > let dir = env.fs.dir(".")
  > let budget = Budget { reductions: 10_000_000, bytes: 16_000_000 }
  > for path in env.args {
  >   match dir.read(path) {
  >     Ok(code) -> print("#{path}: #{Mori.eval[String](code, caps: [Random(env.random)], budget)}")
  >     Err(e)   -> print("#{path}: #{e}")
  >   }
  > }
  > MORI
  $ cat > doubles.mori <<'MORI'
  > var text = "x"
  > for i in 0..<40 {
  >   text = "#{text}#{text}"
  > }
  > "#{text.length()}"
  > MORI
  $ cat > repeats.mori <<'MORI'
  > "ab".repeat(1_000_000_000_000)
  > MORI
  $ cat > lists.mori <<'MORI'
  > let numbers = (0..<1_000_000_000_000).to_list()
  > "#{numbers.length()}"
  > MORI
  $ cat > places.mori <<'MORI'
  > let pi = 3.14159
  > "#{pi.to_fixed(1_000_000_000_000)}"
  > MORI
  $ cat > power.mori <<'MORI'
  > let big = 2.to_big_int() ** 1_000_000
  > let huge = big ** 1_000_000
  > "done"
  > MORI
  $ cat > code.mori <<'MORI'
  > import std/random
  > env.random.string(length: 1_000_000_000_000, from: random.UrlSafe)
  > MORI
  $ cat > folds.mori <<'MORI'
  > "#{(1..=1_000_000).fold(0, { total, n -> total + n })}"
  > MORI
  $ mori run sizes.mori doubles.mori repeats.mori lists.mori places.mori power.mori code.mori folds.mori
  doubles.mori: Err(OutOfBudget(16000000 bytes))
  repeats.mori: Err(OutOfBudget(16000000 bytes))
  lists.mori: Err(OutOfBudget(16000000 bytes))
  places.mori: Err(OutOfBudget(16000000 bytes))
  power.mori: Err(OutOfBudget(16000000 bytes))
  code.mori: Err(OutOfBudget(16000000 bytes))
  folds.mori: Ok("500000500000")

Even a count beyond the host's integer range is charged before narrowing. The
full inclusive range has one more element than fits in an unsigned 64-bit count.

  $ echo '"a".repeat(9223372036854775807)' > wide-repeat.mori
  $ echo '1.0.to_fixed(9223372036854775807)' > wide-float.mori
  $ echo '1d.to_fixed(9223372036854775807)' > wide-decimal.mori
  $ echo '"#{(-9223372036854775808..=9223372036854775807).to_list()}"' > wide-list.mori
  $ echo '"#{0.00000000000000001d ** 1000000}"' > many-places.mori
  $ cat > wide-random.mori <<'MORI'
  > import std/random
  > env.random.string(length: 9223372036854775807, from: random.UrlSafe)
  > MORI
  $ mori run sizes.mori wide-repeat.mori wide-float.mori wide-decimal.mori wide-list.mori many-places.mori wide-random.mori
  wide-repeat.mori: Err(OutOfBudget(16000000 bytes))
  wide-float.mori: Err(OutOfBudget(16000000 bytes))
  wide-decimal.mori: Err(OutOfBudget(16000000 bytes))
  wide-list.mori: Err(OutOfBudget(16000000 bytes))
  many-places.mori: Err(OutOfBudget(16000000 bytes))
  wide-random.mori: Err(OutOfBudget(16000000 bytes))

Compile-time code's memory is the plugin's, as its time is: this constant keeps a million
numbers while it is computed, though it gives only their count. What the compiler allocates
while checking the plugin is not counted.

  $ cat > hoards.mori <<'MORI'
  > const count: Int = hoard().length()
  > fn hoard() -> List[Int] {
  >   var kept: List[Int] = []
  >   for i in 0..<1_000_000 {
  >     kept.append(i)
  >   }
  >   kept
  > }
  > "kept #{count} while compiling"
  > MORI
  $ mori run sizes.mori hoards.mori
  hoards.mori: Err(OutOfBudget(16000000 bytes))

A plugin keeps nothing of what it gave once its caller has it, even when its actors' records
outlive it. So a plugin that runs others and drops what they give holds none of it, and 160
results of a megabyte each fit a budget of 16.

  $ cat > megabyte.mori <<'MORI'
  > "0123456789abcdef".repeat(62_500)
  > MORI
  $ cat > megabyte-actor.mori <<'MORI'
  > actor Echo {
  >   on ok() -> Bool {
  >     true
  >   }
  > }
  > let _ = (spawn Echo()).ok()
  > "0123456789abcdef".repeat(62_500)
  > MORI
  $ cat > dropper.mori <<'MORI'
  > // Runs each plugin 80 times and drops what it gives.
  > let budget = Budget { reductions: 100_000, bytes: 16_000_000 }
  > var given: List[String] = []
  > for path in ["megabyte.mori", "megabyte-actor.mori"] {
  >   let code = match env.dir.read(path) {
  >     Ok(text) -> text
  >     Err(e)   -> panic("#{e}")
  >   }
  >   var count = 0
  >   for _ in 1..=80 {
  >     count += match Mori.eval[String](code, caps: [], budget) {
  >       Ok(_)  -> 1
  >       Err(_) -> 0
  >     }
  >   }
  >   given.append("#{path} gave #{count}")
  > }
  > given.join(", ")
  > MORI
  $ cat > drops.mori <<'MORI'
  > let dir = env.fs.dir(".")
  > let code = match dir.read("dropper.mori") {
  >   Ok(text) -> text
  >   Err(e)   -> panic("#{e}")
  > }
  > let budget = Budget { reductions: 10_000_000, bytes: 16_000_000 }
  > print("#{Mori.eval[String](code, caps: [Dir(dir)], budget)}")
  > MORI
  $ mori run drops.mori
  Ok("megabyte.mori gave 80, megabyte-actor.mori gave 80")

The actors a plugin spawns belong to it, spend its budget, and stop when it ends, whether it
gives a value, runs out of budget or has an actor crash. A plugin can give its caller an
actor's reference, but by then the actor has stopped. The crash report of a plugin's actor
places it in the plugin's code, `plugin.mori`.

  $ cat > actors.mori <<'MORI'
  > // Each plugin spawns actors. Whatever its statements end with, its actors stop with it.
  > import std/time
  > 
  > let dir = env.fs.dir(".")
  > let budget = Budget { reductions: 100_000, bytes: 16_000_000 }
  > for path in env.args {
  >   let code = match dir.read(path) {
  >     Ok(text) -> text
  >     Err(e)   -> panic("#{e}")
  >   }
  >   match Mori.eval[Ref[time.ManualClock]](code, caps: [Stdio(env.stdio)], budget) {
  >     Ok(clock) -> {
  >       let now = match try clock.now() {
  >         Ok(_)    -> "it answers"
  >         Err(why) -> "its call fails: #{why}"
  >       }
  >       print("#{path}: gave #{clock}; #{now}")
  >     }
  >     Err(e)    -> print("#{path}: #{e}")
  >   }
  > }
  > MORI
  $ cat > gives.mori <<'MORI'
  > import std/time
  > let clock = spawn time.ManualClock()
  > clock.advance(by: 5s)
  > clock.advance(by: 1s)
  > clock
  > MORI
  $ cat > busy.mori <<'MORI'
  > import std/time
  > actor Spinner {
  >   on spin(n: Int) -> Int {
  >     var total = 0
  >     for i in 0..<n {
  >       total += i
  >     }
  >     total
  >   }
  > }
  > let s = spawn Spinner()
  > print("spun #{s.spin(1_000)}")
  > print("spun #{s.spin(1_000_000)}")
  > spawn time.ManualClock()
  > MORI
  $ cat > broken.mori <<'MORI'
  > import std/time
  > actor Divider {
  >   on divide(n: Int) -> Int {
  >     100 / n
  >   }
  > }
  > let d = spawn Divider()
  > print("#{try d.divide(0)}")
  > spawn time.ManualClock()
  > MORI
  $ mori run actors.mori gives.mori busy.mori broken.mori
  gives.mori: gave ManualClock#2; its call fails: stopped
  spun 499500
  busy.mori: OutOfBudget(100000 reductions)
  crash in Divider#6 handling divide(_:): division by zero
    at plugin.mori:4:5 in Divider.divide(_:)
  Err(crashed: division by zero)
  broken.mori: gave ManualClock#7; its call fails: stopped

A crash linked to the process that runs a plugin's statements ends the plugin at once, with
the link's crash as its `Failed`. Another process's timer, an hour away here, does not
delay it.

  $ cat > linked.mori <<'MORI'
  > actor Timer(clock: Clock) {
  >   on start() {
  >     clock.sleep(for: 1h)
  >   }
  > }
  > let code = """
  >   actor Part {
  >     on fail() -> Int {
  >       panic("broken")
  >     }
  >   }
  >   let part = link(spawn Part())
  >   let _ = try part.fail()
  >   0
  >   """
  > let budget = Budget { reductions: 1_000, bytes: 1_000_000 }
  > simulate(runs: 1) { sim ->
  >   let start = sim.clock.now()
  >   let timer = spawn Timer(clock: sim.clock)
  >   send timer.start()
  >   print("#{Mori.eval[Int](code, caps: [], budget)} after #{sim.clock.now() - start}")
  > }
  > MORI
  $ mori run linked.mori
  Err(Failed("linked to Part#3, which crashed: broken")) after 0s

A plugin also stops when the process that runs it ends. Here a crash linked to the actor that
waits for a plugin ends that actor, and the plugin with it, so nothing more is spun while the
main program's loop runs.

  $ cat > spinner.mori <<'MORI'
  > fn spin(_ n: Int, out: Stdio) -> Int {
  >   if n % 1_000 == 0 {
  >     out.print("spun #{n}")
  >   }
  >   spin(n + 1, out: out)
  > }
  > "#{spin(0, out: env.stdio)}"
  > MORI
  $ cat > caller.mori <<'MORI'
  > // An actor runs a plugin that never ends, and a crash linked to the actor stops it while it
  > // waits: the plugin stops with it.
  > actor Runner(stdio: Stdio) {
  >   on run(_ code: String) -> String {
  >     let budget = Budget { reductions: 1_000_000_000, bytes: 16_000_000 }
  >     "#{Mori.eval[String](code, caps: [Stdio(stdio)], budget)}"
  >   }
  >   on pair(with other: Ref[Breaker]) {
  >     link(other)
  >   }
  > }
  > 
  > actor Breaker {
  >   on fail() {
  >     // Long enough for the plugin to start, since each process runs a slice at a time.
  >     var n = 0
  >     for i in 0..<5_000 {
  >       n += i
  >     }
  >     panic("broken on purpose")
  >   }
  > }
  > 
  > let code = match env.fs.dir(".").read("spinner.mori") {
  >   Ok(text) -> text
  >   Err(e)   -> panic("#{e}")
  > }
  > let r = spawn Runner(stdio: env.stdio)
  > let b = spawn Breaker()
  > r.pair(with: b)
  > send r.run(code)
  > send b.fail()
  > print("#{try r.run("\"again\"")}")
  > // Were the plugin still running, it would print here while this loop runs.
  > var total = 0
  > for i in 0..<20_000 {
  >   total += i
  > }
  > print("done")
  > MORI
  $ mori run caller.mori
  spun 0
  spun 1000
  spun 2000
  spun 3000
  crash in Breaker#2 handling fail(): broken on purpose
    at caller.mori:20:5 in Breaker.fail()
  crash in Runner#1: linked to Breaker#2, which crashed: broken on purpose
    at caller.mori:9:5
  Err(crashed: broken on purpose)
  done

A plugin's own `Mori.eval` spends its budget, however large a budget it grants. A plugin
that waits for something that never happens fails, and its caller goes on. `T` is the
caller's type: one the plugin cannot name, such as the caller's `Config`, fits only a value
of every type, an integer literal takes the integer type asked for, and code with no
statements gives `()`. A plugin imports standard modules only, since it reads no file it was
not granted.

  $ cat > nested.mori <<'MORI'
  > let inner = Budget { reductions: 1_000_000_000, bytes: 16_000_000 }
  > let spin = "fn spin(n: Int) -> Int {\n  spin(n + 1)\n}\n\"\#{spin(0)}\""
  > "inner: #{Mori.eval[String](spin, caps: [], budget: inner)}"
  > MORI
  $ cat > stuck.mori <<'MORI'
  > import std/time
  > let clock = spawn time.ManualClock()
  > clock.clock().sleep(for: 1s)
  > "woke"
  > MORI
  $ cat > edges.mori <<'MORI'
  > type Config = { name: String } derive(Show)
  > 
  > let dir = env.fs.dir(".")
  > let budget = Budget { reductions: 100_000, bytes: 16_000_000 }
  > let nested_code = match dir.read("nested.mori") {
  >   Ok(text) -> text
  >   Err(e)   -> panic("#{e}")
  > }
  > let stuck_code = match dir.read("stuck.mori") {
  >   Ok(text) -> text
  >   Err(e)   -> panic("#{e}")
  > }
  > 
  > // A plugin's own `Mori.eval` counts against its budget, however much it grants the inner one.
  > let nested = Mori.eval[String](nested_code, caps: [], budget)
  > print("nested: #{nested}")
  > 
  > // A plugin that waits for something that never happens fails, and its caller goes on.
  > let stuck = Mori.eval[String](stuck_code, caps: [], budget)
  > print("stuck: #{stuck}")
  > 
  > // A type the plugin cannot name fits only a value of every type.
  > let none = Mori.eval[Config?]("None", caps: [], budget)
  > print("none: #{none}")
  > let some = Mori.eval[Config?]("Some(1)", caps: [], budget)
  > print("some: #{some}")
  > let empty = Mori.eval[List[Config]]("[]", caps: [], budget)
  > print("empty list: #{empty}")
  > 
  > // An integer literal takes the integer type asked for, and a statement gives `()`.
  > let wide = Mori.eval[Int64]("40 + 2", caps: [], budget)
  > print("Int64: #{wide}")
  > let unit = Mori.eval[()]("let x = 1", caps: [], budget)
  > print("(): #{unit}")
  > let nothing = Mori.eval[String]("", caps: [], budget)
  > print("no code: #{nothing}")
  > 
  > // Standard modules import; nothing else does, since a plugin reads no file it was not granted.
  > let std = Mori.eval[String]("import std/json\njson.Null.show()", caps: [], budget)
  > print("std: #{std}")
  > let project = Mori.eval[String]("import lib/secrets\n\"read\"", caps: [], budget)
  > print("project: #{project}")
  > MORI
  $ mori run edges.mori
  nested: Err(OutOfBudget(100000 reductions))
  stuck: Err(Failed("it waits for something that will never happen: every process that could wake it is waiting too"))
  none: Ok(None)
  some: Err(Rejected([Diagnostic { line: 1, message: "the plugin must end with a `Config?`, not an `Int?`" }]))
  empty list: Ok([])
  Int64: Ok(42)
  (): Ok(())
  no code: Err(Rejected([Diagnostic { line: 1, message: "the plugin must end with a `String`, not `()`" }]))
  std: Ok("Null")
  project: Err(Rejected([Diagnostic { line: 1, message: "there is no module `lib/secrets`" }]))

`dbg` works in a plugin as anywhere, writing to standard error with the plugin's line.

  $ cat > dbg.mori <<'MORI'
  > let budget = Budget { reductions: 1_000, bytes: 1_000_000 }
  > print("#{Mori.eval[Int]("dbg(6 * 7)", caps: [], budget)}")
  > MORI
  $ mori run dbg.mori
  [plugin.mori:1] 6 * 7 = 42
  Ok(42)

A caller that grants one kind of capability twice, or gives a budget less than 1, crashes at
its call.

  $ cat > twice.mori <<'MORI'
  > let budget = Budget { reductions: 1_000, bytes: 1_000_000 }
  > print("#{Mori.eval[String]("\"ok\"", caps: [Stdio(env.stdio), Stdio(env.stdio)], budget)}")
  > MORI
  $ mori run twice.mori
  crash: `Stdio` is granted twice, but a plugin's `env` holds one of each capability
    at twice.mori:2:10
  [101]
  $ cat > zero.mori <<'MORI'
  > let budget = Budget { reductions: 0, bytes: 1_000_000 }
  > print("#{Mori.eval[String]("\"ok\"", caps: [], budget)}")
  > MORI
  $ mori run zero.mori
  crash: a budget's `reductions` must be at least 1, not 0
    at zero.mori:2:10
  [101]

`T` cannot be a function or hold one (E0105, D0086): a function a plugin gave would run in
its caller's process, outside its budget, with the capabilities granted to it. A type the
caller defines may hold one, since no plugin can build it, and so may a type parameter.

  $ cat > asks.mori <<'MORI'
  > type Handler = { run: (Int) -> Int }
  > 
  > let budget = Budget { reductions: 1_000, bytes: 1_000_000 }
  > let double: Result[(Int) -> Int, EvalError] = Mori.eval("{ n -> n * 2 }", caps: [], budget)
  > let steps: Result[List[(String, (Int) -> Bool)], EvalError] = Mori.eval("[]", caps: [], budget)
  > let handler = Mori.eval[Handler]("None", caps: [], budget)
  > let names = Mori.eval[List[String]]("[]", caps: [], budget)
  > 
  > fn run[T](code: String) -> Result[T, EvalError] {
  >   Mori.eval[T](code, caps: [], budget: Budget { reductions: 1_000, bytes: 1_000_000 })
  > }
  > MORI
  $ mori check asks.mori
  error[E0105]: `Mori.eval` cannot give `(Int) -> Int`, which is a function
   --> asks.mori:4:52
    |
  4 | let double: Result[(Int) -> Int, EvalError] = Mori.eval("{ n -> n * 2 }", caps: [], budget)
    |                                                    ^^^^
    = note: a function a plugin gave would run in this process, outside the plugin's budget and with the capabilities granted to it (D0086)
  
  error[E0105]: `Mori.eval` cannot give `List[(String, (Int) -> Bool)]`, which holds a function
   --> asks.mori:5:68
    |
  5 | let steps: Result[List[(String, (Int) -> Bool)], EvalError] = Mori.eval("[]", caps: [], budget)
    |                                                                    ^^^^
    = note: a function a plugin gave would run in this process, outside the plugin's budget and with the capabilities granted to it (D0086)
  
  [1]

`Mori.eval` named as a value takes its `T` where it is named. When nothing fixes it there,
it is a type parameter, which no function fits either.

  $ cat > later.mori <<'MORI'
  > let budget = Budget { reductions: 1_000, bytes: 1_000_000 }
  > let later = Mori.eval
  > let f: Result[(Int) -> Int, EvalError] = later("{ n -> n }", caps: [], budget)
  > match f {
  >   Ok(_)  -> print("got a function")
  >   Err(e) -> print("#{e}")
  > }
  > MORI
  $ mori run later.mori
  Rejected([Diagnostic { line: 1, message: "the plugin must end with an `A`, not a `(_) -> _`" }])
