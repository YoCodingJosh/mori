Random values (D0169), interpreted and built. A seeded source gives the same ones in both, on one
thread and on four, and in a release build.

  $ both() {
  >   mori run "$1.mori" > run.txt 2>&1; echo "[$?]" >> run.txt
  >   for how in --check-leaks --release; do
  >     mori build $how "$1.mori" || return 1
  >     for threads in 1 4; do
  >       MORI_THREADS=$threads ./"$1" > built.txt 2>&1; echo "[$?]" >> built.txt
  >       diff run.txt built.txt || return 1
  >     done
  >   done
  >   cat run.txt
  > }

A seeded source is SplitMix64: from 1234567, its published first values are 6457827717110365317,
3203168211198807973 and 9817491932198370423. A draw that nothing uses still moves it on.

  $ cat > seeded.mori <<'MORI'
  > import std/random.{Random, UrlSafe}
  > 
  > let known = Random.seeded(1234567)
  > print("#{known.int(in: 0..=9_223_372_036_854_775_807)}")
  > print("#{known.int(in: 0..=9_223_372_036_854_775_807)}")
  > 
  > let skips = Random.seeded(1234567)
  > skips.int(in: 0..=1)
  > let _ = skips.float()
  > let same = Random.seeded(1234567)
  > for _ in 0..<2 { same.float() }
  > print("#{skips.int(in: 1..=1_000_000) == same.int(in: 1..=1_000_000)}")
  > 
  > let r = Random.seeded(-7)
  > let whole = (-9_223_372_036_854_775_807 - 1)..=9_223_372_036_854_775_807
  > print("#{(0..<3).map { _ -> r.int(in: whole) }}")
  > print("#{(0..<12).map { _ -> r.int(in: 1..=6) }} #{r.int(in: 5..<6)}")
  > print("#{(0..<3).map { _ -> r.float() }}")
  > print(r.string(length: 25, from: UrlSafe))
  > print("#{r.pick(["oak", "elm", "ash"])} #{r.pick([1.5, 2.5])}")
  > let none: List[Int] = []
  > print("#{r.pick(none)} #{r.shuffled(none)}")
  > let trees = ["oak", "elm", "ash", "yew"]
  > print("#{r.shuffled(trees)} #{r.shuffled([0.5, 1.5, 2.5])} #{trees}")
  > 
  > // A copy is the same source.
  > let copy = r
  > print("#{copy.int(in: 1..=1_000)} #{r.int(in: 1..=1_000)}")
  > MORI
  $ both seeded
  6457827717110365317
  3203168211198807973
  true
  [-1432680812548839056, -394077222061632854, 7507852293014095377]
  [3, 2, 6, 1, 4, 2, 2, 1, 4, 3, 6, 5] 5
  [0.03401975219226827, 0.7647299317017042, 0.41064712460672004]
  TJo-1YfrysazKM13OEFiqpN8z
  Some("elm") Some(1.5)
  None []
  ["oak", "elm", "yew", "ash"] [2.5, 1.5, 0.5] ["oak", "elm", "ash", "yew"]
  560 816
  [0]

Each value is as likely as the others, from either source, and stays in its range. 60,000 draws put
10,000 on each face of a die, give or take, and each order of three things comes up as often.

  $ cat > fair.mori <<'MORI'
  > import std/random.Random
  > 
  > fn near(_ counts: List[Int], _ expected: Int) -> Bool {
  >   counts.all { it > expected - expected / 10 && it < expected + expected / 10 }
  > }
  > 
  > fn fair(_ rng: Random) -> String {
  >   let faces = (0..<60_000).map { _ -> rng.int(in: 1..=6) }.group_by { it }
  >   let halves = (0..<20_000).map { _ -> rng.float() }
  >   let inside = halves.all { it >= 0.0 && it < 1.0 }
  >   let low = halves.count { it < 0.5 }
  >   let orders = (0..<30_000).map { _ -> rng.shuffled(["a", "b", "c"]).join("") }.group_by { it }
  >   let dice = faces.length() == 6 && near(faces.values().map { it.length() }, 10_000)
  >   let mixed = orders.length() == 6 && near(orders.values().map { it.length() }, 5_000)
  >   "#{dice} #{inside} #{near([low], 10_000)} #{mixed}"
  > }
  > 
  > print(fair(env.random))
  > print(fair(Random.seeded(1)))
  > MORI
  $ both fair
  true true true true
  true true true true
  [0]

An empty range has nothing to draw.

  $ cat > empty.mori <<'MORI'
  > print("#{env.random.int(in: 1..<1)}")
  > MORI
  $ both empty
  crash: there is no number to draw from an empty range
    at empty.mori:1:10
  [101]

Actors that share a source share its values: no two draw the same one, and none is lost.

  $ cat > shared.mori <<'MORI'
  > import std/random.Random
  > 
  > actor Draw(rng: Random) {
  >   on run(times: Int) -> List[Int] {
  >     (0..<times).map { _ -> rng.int(in: 0..=9_223_372_036_854_775_807) }
  >   }
  > }
  > 
  > let rng = Random.seeded(42)
  > let workers = (0..<8).map { _ -> spawn Draw(rng) }
  > let drawn = Task.await_all(workers.map { async it.run(2_000) }).flatten().sorted_by { it }
  > let alone = Random.seeded(42)
  > let expected = (0..<16_000).map { _ -> alone.int(in: 0..=9_223_372_036_854_775_807) }
  > print("#{drawn == expected.sorted_by { it }}")
  > MORI
  $ both shared
  true
  [0]

A plugin needs a grant for the secure source, and none for a seeded one.

  $ cat > host.mori <<'MORI'
  > let budget = Budget { reductions: 100_000, bytes: 1_000_000 }
  > let seeded = "import std/random.Random\nRandom.seeded(7).int(in: 1..=6)"
  > print("#{Mori.eval[Int](seeded, caps: [], budget)}")
  > print("#{Mori.eval[Int]("env.random.int(in: 1..=1)", caps: [], budget)}")
  > print("#{Mori.eval[Int]("env.random.int(in: 1..=1)", caps: [Random(env.random)], budget)}")
  > MORI
  $ mori run host.mori
  Ok(5)
  Err(Rejected([Diagnostic { line: 1, message: "`env.random` was not granted to this plugin" }]))
  Ok(1)
