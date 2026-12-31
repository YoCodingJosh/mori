`mori build` compiles a program to C and has the C compiler make a binary of it (D0094).
Each binary here is built with --check-leaks, so it exits with 102 if any block outlives
the program. CI runs this file a second time with AddressSanitizer and UBSan in $CFLAGS.

The M13 gate: the three CPU benchmarks print what `mori run` prints in bench.t.

  $ cp ../../bench/fibonacci.mori ../../bench/loops.mori ../../bench/levenshtein.mori .
  $ mori build --check-leaks fibonacci.mori && ./fibonacci 20
  10945
  $ mori build --check-leaks loops.mori && ./loops 40 1 100
  1750
  $ mori build --check-leaks levenshtein.mori && ./levenshtein kitten sitting saturday sunday
  times: 12
  min_distance: 3

The three M13 corpus programs also run in build-corpus.t.

A built program crashes as it would run, with the place of the crash and the calls
that led there.

  $ cat > crash.mori <<'MORI'
  > fn pick(_ xs: List[Int], _ i: Int) -> Int {
  >   xs[i]
  > }
  > print("#{pick([1, 2, 3], 1)}")
  > print("#{pick([1, 2, 3], 3)}")
  > MORI
  $ mori run crash.mori
  2
  crash: index 3 is out of bounds for a list of length 3
    at crash.mori:2:3 in pick(_:_:)
    at crash.mori:5:10
  [101]
  $ mori build --check-leaks crash.mori && ./crash
  2
  crash: index 3 is out of bounds for a list of length 3
    at crash.mori:2:3 in pick(_:_:)
    at crash.mori:5:10
  [101]

Recursion that never ends hits D0073's limit. Consecutive calls from one place have
one line, with their count.

  $ cat > deep.mori <<'MORI'
  > fn forever(_ n: Int) -> Int {
  >   forever(n + 1) + 1
  > }
  > print("before")
  > print("#{forever(0)}")
  > MORI
  $ mori build --check-leaks deep.mori && ./deep
  before
  crash: the stack overflowed: more than 1000000 calls inside one another
    at deep.mori:2:3 in forever(_:) (1000000 times)
    at deep.mori:5:10
  [101]

A program using something the backend lacks gets E0108 for each missing piece, at its
first use, and no binary. Simulating twice is reported once.

  $ cat > lacks.mori <<'MORI'
  > let lines = stdin.lines().to_list()
  > simulate(runs: 1) { _ -> () }
  > let answers = lines.map { Mori.eval[Int](it, caps: [], budget: Budget { reductions: 1000, bytes: 100000 }) }
  > simulate(runs: 2) { _ -> () }
  > print("#{lines.length()} #{answers.length()}")
  > MORI
  $ mori build lacks.mori
  error[E0108]: `mori build` cannot compile `simulate(runs:_:)` yet
   --> lacks.mori:2:1
    |
  2 | simulate(runs: 1) { _ -> () }
    | ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ used here
    = note: `mori run` runs every program; `mori build` compiles more of the language at each milestone of Phase 3 (PLAN.md)
  
  error[E0108]: `mori build` cannot compile `Mori.eval` yet
   --> lacks.mori:3:27
    |
  3 | let answers = lines.map { Mori.eval[Int](it, caps: [], budget: Budget { reductions: 1000, bytes: 100000 }) }
    |                           ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ used here
    = note: this is the first use, which needs the primitive `Mori.eval(_:caps:budget:)`
    = note: `mori run` runs every program; `mori build` compiles more of the language at each milestone of Phase 3 (PLAN.md)
  
  [1]
  $ test -e lacks || echo "no binary"
  no binary

When the missing piece is in code the program did not write, the error points to where the
program reached it: here the `derive` that asked for a method, since a derived `Show` shows
a `Limit`, which only the interpreter's plugins have.

  $ cat > reached.mori <<'MORI'
  > type Outcome = { run: Int, limit: Limit } derive(Show)
  > 
  > let outcomes: List[Outcome] = []
  > print("#{outcomes}")
  > MORI
  $ mori build reached.mori
  error[E0108]: `mori build` cannot compile `Limit.debug` yet
   --> reached.mori:1:50
    |
  1 | type Outcome = { run: Int, limit: Limit } derive(Show)
    |                                                  ^^^^ reached from here
    = note: it is used in code that this reaches and the program did not write: the standard library, or a derived method
    = note: `mori run` runs every program; `mori build` compiles more of the language at each milestone of Phase 3 (PLAN.md)
  
  error[E0108]: `mori build` cannot compile `Limit.show` yet
   --> reached.mori:1:50
    |
  1 | type Outcome = { run: Int, limit: Limit } derive(Show)
    |                                                  ^^^^ reached from here
    = note: it is used in code that this reaches and the program did not write: the standard library, or a derived method
    = note: `mori run` runs every program; `mori build` compiles more of the language at each milestone of Phase 3 (PLAN.md)
  
  [1]

A library has no `main` and no statements, so there is nothing to build.

  $ printf 'module Lib\n\npub fn twice(_ n: Int) -> Int { n * 2 }\n' > lib.mori
  $ mori build lib.mori
  mori build: lib.mori has no `main` and no statements, so there is nothing to build
  [1]

`mori dump native` prints the program as the backend's Nir, with the reference counts that
Rc added. `map` borrows `xs`, so `xs` lives on to `length()`, its last use, and is dropped
there; each value is dropped after its last use, and none is counted up, as no value here is
used twice. `ys[0]` is only shown while `ys` is held, so Borrow reads it without counting it,
and drops `ys` once it has been shown. An `Int`, such as the length, is a plain integer, marked
`:int`, which is never counted (Rep).

  $ cat > rc.mori <<'MORI'
  > let xs = ["a", "b"]
  > let ys = xs.map { "#{it}!" }
  > print("#{xs.length()} #{ys[0]}")
  > MORI
  $ mori dump native rc.mori
  f0 main():
    let lit/0 = "a"
    let lit/1 = "b"
    let p/2 = (%List.of lit/0 lit/1)
    let depth/16:int = (%trace.enter)
    let out/17 = (%List.room_for p/2)
    let empty/21:imm = (%iter.empty p/2)
    if empty/21:
      jump L1(out/17)
    else:
      let first/22:int = (%iter.first p/2)
      let last/23:int = (%iter.last p/2)
      jump L2(first/22 out/17)
      join L2(i/18:int out/19):
        let x/24 = (%iter.at p/2 i/18)
        let lit/5 = "!"
        let p/6 = (%String.concat x/24 lit/5)
        dec lit/5
        let out/25 = (%List.fill out/19 p/6)
        jump L3(out/25)
        join L3(out/20):
          let at_end/26:imm = (%== i/18 last/23)
          if at_end/26:
            jump L1(out/20)
          else:
            let succ/27:int = (%iter.succ i/18)
            jump L2(succ/27 out/20)
    join L1(p/8):
      let left/28 = (%trace.leave depth/16)
      dec left/28
      let p/9:int = (%List.length() p/2)
      dec p/2
      let p/10 = (%Int.show p/9)
      let lit/11 = " "
      let lit/12:int = 0
      let p/13 = (%List.index (borrowed) p/8 lit/12)
      let p/14 = (%String.concat p/10 lit/11 p/13)
      dec p/8
      dec lit/11
      let p/15 = (%script.print(_:) p/14)
      dec p/14
      return p/15

A value read out of a list or a record without counting it is still there when it is used,
even when the container is read out of another one, is updated, or is let go (Borrow).

  $ cat > reads.mori <<'MORI'
  > type Cell = { label: String, value: Int }
  > type Grid = { rows: List[List[Cell]] }
  > fn total(_ g: Grid) -> Int {
  >   var sum = 0
  >   for r in 0..<g.rows.length() {
  >     for c in 0..<g.rows[r].length() {
  >       sum += g.rows[r][c].value
  >     }
  >   }
  >   sum
  > }
  > fn first_label(_ g: Grid) -> String {
  >   let row = g.rows[0]
  >   let cell = row[0]
  >   cell.label
  > }
  > fn relabel(_ g: Grid) -> Grid {
  >   var rows = g.rows
  >   let keep = rows[0][0]
  >   rows[0] = [Cell { label: "new", value: 100 }]
  >   { rows: [rows[0], [keep]] }
  > }
  > fn swap_first(_ xs: List[String]) -> List[String] {
  >   var ys = xs
  >   let a = ys[0]
  >   let b = ys[1]
  >   ys[0] = b
  >   ys[1] = a
  >   ys
  > }
  > let g = Grid { rows: [[Cell { label: "a", value: 1 }, Cell { label: "b", value: 2 }], [Cell { label: "c", value: 3 }]] }
  > print("#{total(g)} #{first_label(g)}")
  > let h = relabel(g)
  > print("#{total(h)} #{first_label(h)} #{h.rows[1][0].label} #{first_label(g)}")
  > let words = ["x", "y", "z"]
  > print("#{swap_first(words).join(",")} #{words.join(",")}")
  > var names = ["p", "q"]
  > let first = names[0]
  > names[0] = "r"
  > print("#{first} #{names[0]} #{"é".chars() == ["é"]} #{"ab".chars() == ["a", "b"]}")
  > MORI
  $ mori run reads.mori > run.txt
  $ mori build --check-leaks reads.mori && ./reads > built.txt && cat built.txt
  6 a
  101 new a a
  y,x,z x,y,z
  p r true true
  $ diff run.txt built.txt

A variable whose type is `Int` is a plain 64-bit integer (Rep, D0095), tagged where a list, a
closure or a generic function holds it. An `Int` beyond 63 bits is a block of its own when
tagged, and the checked arithmetic crashes where the interpreter's does.

  $ cat > ints.mori <<'MORI'
  > fn add(_ a: Int, _ b: Int) -> Int { a + b }
  > fn add_one(_ n: Int) -> Int { n + 1 }
  > fn pick(_ xs: List[Int], _ i: Int) -> Int { xs[i] }
  > fn sign(_ n: Int) -> String {
  >   match n {
  >     0 -> "zero"
  >     4611686018427387904 -> "wide"
  >     _ -> if n < 0 { "negative" } else { "positive" }
  >   }
  > }
  > fn total(_ xs: List[Int]) -> Int {
  >   var sum = 0
  >   for x in xs { sum += x }
  >   sum
  > }
  > let big = 4611686018427387903
  > let wide = big + 1
  > var xs = [1, big, wide]
  > xs[0] = wide + 5
  > print("#{xs[0]} #{xs[1] + 1} #{pick(xs, 2) - 1}")
  > print("#{sign(0)} #{sign(wide)} #{sign(-wide)} #{sign(3)}")
  > print("#{add(wide, -wide)} #{min(wide, big)} #{max(-wide, 0)} #{total([wide, -big, 2])}")
  > let halves = xs.map { it / 2 }
  > print("#{halves} #{xs.map(add_one)} #{-7 / 2} #{-7 % 2} #{7 % -1} #{2 ** 10} #{(-2) ** 63}")
  > let n = -9223372036854775807 - 1
  > print("#{n} #{n / 1} #{n == wide * -2} #{n % -1}")
  > print("#{total([wide, big, wide])}")
  > MORI
  $ mori run ints.mori > run.txt 2>&1
  [101]
  $ mori build --check-leaks ints.mori && ./ints > built.txt 2>&1
  [101]
  $ cat built.txt
  4611686018427387909 4611686018427387904 4611686018427387903
  zero wide negative positive
  0 4611686018427387903 0 3
  [2305843009213693954, 2305843009213693951, 2305843009213693952] [4611686018427387910, 4611686018427387904, 4611686018427387905] -3 -1 0 1024 -9223372036854775808
  -9223372036854775808 -9223372036854775808 true 0
  crash: integer overflow
    at ints.mori:13:17 in total(_:)
    at ints.mori:27:10
  $ diff run.txt built.txt

A list known to hold no block is copied and freed without counting its elements (D0095).
Writing a block into one, here an `Int` beyond 63 bits, in place or into a shared copy, by
`xs[i] = x` or `append`, makes it a list like any other again, so nothing leaks and
nothing is freed twice.

  $ cat > flat.mori <<'MORI'
  > let big = 4611686018427387904
  > var xs = (0..<5).map { it }
  > let kept = xs
  > xs[0] = big
  > let again = xs
  > xs[1] = big + 1
  > xs[2] = 7
  > var ws = (0..<3).map { it * 2 }
  > ws.append(big + 2)
  > let held = ws
  > ws[0] = 9
  > var vs = [10, 20, 30]
  > vs[1] = big + 3
  > vs[2] = 31
  > let wide = (0..<4).map { big + it }
  > var ms = wide.map { it - big }
  > let before = ms
  > ms[3] = big
  > print("#{kept} #{again} #{xs}")
  > print("#{held} #{ws} #{vs}")
  > print("#{wide} #{before} #{ms}")
  > MORI
  $ mori run flat.mori > run.txt
  $ mori build --check-leaks flat.mori && ./flat > built.txt && cat built.txt
  [0, 1, 2, 3, 4] [4611686018427387904, 1, 2, 3, 4] [4611686018427387904, 4611686018427387905, 7, 3, 4]
  [0, 2, 4, 4611686018427387906] [9, 2, 4, 4611686018427387906] [10, 4611686018427387907, 31]
  [4611686018427387904, 4611686018427387905, 4611686018427387906, 4611686018427387907] [0, 1, 2, 3] [0, 1, 2, 4611686018427387904]
  $ diff run.txt built.txt

A `for` loop that reads and writes lists at its counter, plus or minus a constant, runs
without bounds checks when a test as it starts shows every index inside its list, each list
it writes unique and holding no block, and each it reads `Int`s from holding none
(Bounds, D0097). Otherwise, as for `fill(ones, ...)`, whose list is shared, it runs as
before. A write that makes its list hold a block, here an `Int` beyond 63 bits, finishes
the loop in the checked copy, and an index past the end crashes where it did.

  $ cat > bounds.mori <<'MORI'
  > fn sums(_ xs: List[Int]) -> List[Int] {
  >   var out = xs.map { it }
  >   for i in 1..<out.length() {
  >     out[i] = out[i - 1] + xs[i]
  >   }
  >   out
  > }
  > fn fill[T](_ xs: List[T], from start: Int, with v: T) -> List[T] {
  >   var ys = xs
  >   for i in start..<ys.length() {
  >     ys[i] = v
  >   }
  >   ys
  > }
  > fn repeats(_ words: List[String]) -> List[Int] {
  >   var seen = words.map { 0 }
  >   for i in 1..<words.length() {
  >     seen[i] = if words[i] == words[i - 1] { seen[i - 1] + 1 } else { seen[i - 1] }
  >   }
  >   seen
  > }
  > let big = 2305843009213693952
  > let ones = [1, 2, 3].map { it }
  > print("#{sums(ones)} #{sums([1, 1, 1].map { it * big })} #{ones}")
  > print("#{fill(ones, from: 1, with: 9)} #{ones} #{fill([1, 2, 3], from: 0, with: 2 * big)}")
  > print("#{fill(["a", "b"], from: 1, with: "c")} #{fill(ones, from: 3, with: 0)}")
  > print("#{repeats(["ab", "ab", "abc", "x", "x", "", "", "é", "é", "ab"])}")
  > var ahead = [1, 2, 3]
  > for i in 0..<ahead.length() {
  >   ahead[i] = ahead[i + 1]
  > }
  > MORI
  $ mori build --emit-c bounds.mori | sed -n '/^static mv f1_sums(.*{$/,/^}/p' | grep -A5 '^  if (MORI_LIKELY(v[0-9]*_i <= '
    if (MORI_LIKELY(v12_i <= v11_last
        && mori_unique(v13_out) && MORI_BLOCK(v13_out)->aux == MORI_FLAT
        && MORI_BLOCK(v0_xs)->aux == MORI_FLAT
        && mori_span(v12_i, v11_last, 0, v0_xs)
        && mori_span(v12_i, v11_last, -1, v13_out)
        && mori_span(v12_i, v11_last, 0, v13_out))) {
  $ mori run bounds.mori > run.txt
  crash: index 3 is out of bounds for a list of length 3
    at bounds.mori:30:14
  [101]
  $ mori build --check-leaks bounds.mori && ./bounds > built.txt; cat built.txt
  crash: index 3 is out of bounds for a list of length 3
    at bounds.mori:30:14
  [1, 3, 6] [2305843009213693952, 4611686018427387904, 6917529027641081856] [1, 2, 3]
  [1, 9, 9] [1, 2, 3] [4611686018427387904, 4611686018427387904, 4611686018427387904]
  ["a", "c"] [1, 2, 3]
  [0, 1, 1, 1, 2, 2, 3, 3, 4, 4]
  $ diff run.txt built.txt

The loop's first check cannot cover a list that gains a second reference before a write,
even on a path to `break`. A write at a boxed index (the closure's parameter) can put a
wide Int into a flat list. A replacement list can change both its contents and its length.

  $ cat > rebind.mori <<'MORI'
  > var xs = [1, 2]
  > var snapshot = [0]
  > for i in 0..<2 {
  >   if i == 1 {
  >     snapshot = xs
  >     xs[i] = 9
  >     break
  >   }
  > }
  > print("#{xs} #{snapshot}")
  > let sums = [0].map { n ->
  >   var items = [1, 2]
  >   var total = 0
  >   for i in 0..<2 {
  >     items[n] = 4611686018427387904
  >     total += items[i]
  >   }
  >   total
  > }
  > print("#{sums}")
  > var row = [1, 2, 3]
  > for i in 0..<3 {
  >   print("#{row[i]}")
  >   row = [4, 4611686018427387904]
  > }
  > MORI
  $ mori run rebind.mori > run.txt
  crash: index 2 is out of bounds for a list of length 2
    at rebind.mori:23:12
  [101]
  $ mori build --check-leaks rebind.mori && ./rebind > built.txt
  crash: index 2 is out of bounds for a list of length 2
    at rebind.mori:23:12
  [101]
  $ cat built.txt
  [1, 9] [1, 2]
  [4611686018427387906]
  1
  4611686018427387904
  $ diff run.txt built.txt

An index can use the same terms many times. Expanding this one as a tree would visit
`a0` over a billion times. Bounds recognizes the constant offset by visiting each binding
once.

  $ cat > index.mori <<'MORI'
  > let xs = [42]
  > for i in 0..<1 {
  >   let a0 = 0
  > MORI
  $ awk 'BEGIN {for (i = 1; i <= 30; i++) printf "  let a%d = a%d + a%d\n", i, i-1, i-1}' >> index.mori
  $ cat >> index.mori <<'MORI'
  >   print("#{xs[i + a30]}")
  > }
  > MORI
  $ mori build --emit-c index.mori > index.c
  $ grep -q 'mori_span(' index.c

A nonnegative mask bounds both the read and the write. A short list or a shared
one still takes the checked path, as does a write that stores a wide Int. Subtracting
from a masked index can take it below zero.

  $ cat > masked.mori <<'MORI'
  > fn writes(_ xs: List[Int], _ n: Int) -> List[Int] {
  >   var ys = xs
  >   for i in 0..<n {
  >     let j = (i * 7).bit_and(3)
  >     ys[j] = ys[j] + i
  >   }
  >   ys
  > }
  > if env.args.length() == 0 {
  >   let old = [1, 2, 3, 4]
  >   print("#{writes([0, 0, 0, 0], 8)} #{writes(old, 2)} #{old}")
  >   print("#{writes([0, 0, 0, 4611686018427387903], 6)}")
  > } else if env.args.get(0) == Some("short") {
  >   print("#{writes([0, 0, 0], 4)}")
  > } else {
  >   let xs = [10, 20, 30, 40]
  >   for i in 0..<4 { print("#{xs[i.bit_and(3) - 1]}") }
  > }
  > MORI
  $ mori build --emit-c masked.mori | grep -c 'mori_span(0, 0, 3, '
  1
  $ mori run masked.mori > run.txt
  $ mori build --check-leaks masked.mori && ./masked > built.txt && cat built.txt
  [4, 10, 8, 6] [1, 2, 3, 5] [1, 2, 3, 4]
  [4, 3, 2, 4611686018427387909]
  $ diff run.txt built.txt
  $ ./masked short
  crash: index 3 is out of bounds for a list of length 3
    at masked.mori:5:13 in writes(_:_:)
    at masked.mori:14:12
  [101]
  $ ./masked subtract
  crash: index -1 is out of bounds for a list of length 4
    at masked.mori:17:29
  [101]

A loop that reads and writes Ints through changing indices still checks each
access. Compare and swap at both ends of the tagged range, with a shared
list and with boxed integers. Adding one to the largest tagged integer
must return to the general loop at the next statement.

  $ cat > chase.mori <<'MORI'
  > fn reorder(_ items: List[Int], _ start: Int, _ steps: Int) -> List[Int] {
  >   var xs = items
  >   var k = start
  >   for i in 0..<steps {
  >     let j = (k * 3 + 1) % 7
  >     let a = xs[k]
  >     let b = xs[j]
  >     if a > b {
  >       xs[k] = b
  >       xs[j] = a
  >     }
  >     k = j
  >   }
  >   xs
  > }
  > fn add(_ input: List[Int], _ steps: Int) -> List[Int] {
  >   var xs = input
  >   var k = 1
  >   for i in 0..<steps {
  >     let old = xs[k]
  >     k = 3 - k
  >     xs[k] = old + 1
  >   }
  >   xs
  > }
  > if env.args.get(0) == Some("read") {
  >   print("#{reorder([2, 8, -9], 0, 4)}")
  > } else if env.args.get(0) == Some("write") {
  >   print("#{add([0, 1], 4)}")
  > } else {
  >   let high = 4611686018427387903
  >   let low = -4611686018427387904
  >   let shared = [high, low, 2, 1, 0, -2, -1]
  >   print("#{reorder(shared, 0, 8)} #{shared}")
  >   print("#{reorder([high, low, 2, 1, 0, -2, -1], 0, 8)}")
  >   print("#{reorder([high + 1, low - 1, 2, 1, 0, -2, -1], 0, 8)}")
  >   print("#{add([0, high, 0], 4)}")
  > }
  > MORI
  $ mori build --emit-c chase.mori > chase.c
  $ grep -c 'mori_list_check(' chase.c
  6
  $ grep -c '(int64_t)word[0-9]* > (int64_t)word' chase.c
  1
  $ mori run chase.mori > expected
  $ mori build --check-leaks chase.mori && ./chase > actual
  $ diff expected actual
  $ ./chase read
  crash: index 4 is out of bounds for a list of length 3
    at chase.mori:7:13 in reorder(_:_:_:)
    at chase.mori:27:12
  [101]
  $ ./chase write
  crash: index 2 is out of bounds for a list of length 2
    at chase.mori:22:5 in add(_:_:)
    at chase.mori:29:12
  [101]

Descend a tree stored as a list. The hint for descendants cannot turn an
early exit or an absent right sibling into a bad read. An invalid parent
must still fail at the first offending operation in the original loop.

  $ cat > tree.mori <<'MORI'
  > fn descend(_ items: List[Int], _ start: Int, _ end: Int) -> List[Int] {
  >   var xs = items
  >   var k = start
  >   for i in 0..<12 {
  >     let left = k * 2 + 1
  >     if left >= end { break }
  >     let j = if left + 1 < end && xs[left] > xs[left + 1] { left + 1 } else { left }
  >     xs[k] = xs[j]
  >     k = j
  >   }
  >   xs
  > }
  > let start = match env.args.get(0) {
  >   Some("negative") -> -1
  >   Some("overflow") -> 9223372036854775807
  >   _ -> 0
  > }
  > print("#{descend([9, -3, 1, 0, -6, 4], start, 6)}")
  > print("#{descend([2, 3], 0, 2)} #{descend([3], 1, 1)}")
  > print("#{descend((0..<512).map { i -> -i }, 0, 512)[0]}")
  > MORI
  $ mori build --emit-c tree.mori | grep -c '__builtin_prefetch'
  1
  $ mori run tree.mori > expected
  $ mori build --check-leaks tree.mori && ./tree > actual
  $ diff expected actual
  $ ./tree negative
  crash: index -1 is out of bounds for a list of length 6
    at tree.mori:7:34 in descend(_:_:_:)
    at tree.mori:18:10
  [101]
  $ ./tree overflow
  crash: integer overflow
    at tree.mori:5:16 in descend(_:_:_:)
    at tree.mori:18:10
  [101]

A single masked store can run four steps together, including repeated indices.
Check each possible tail length, a shared list, negative counters and both limits
of the tagged representation. The first multiplication that overflows and the
first invalid index must still report their original sites.

  $ cat > scatter.mori <<'MORI'
  > fn scatter(_ input: List[Int], _ start: Int, _ end: Int) -> List[Int] {
  >   var xs = input
  >   for i in start..=end { xs[(i * 3).bit_and(7)] = i }
  >   xs
  > }
  > fn repeat(_ start: Int, _ end: Int) -> List[Int] {
  >   var xs = [0, 1, 2, 3]
  >   for i in start..=end { xs[i.bit_and(2)] = i }
  >   xs
  > }
  > if env.args.get(0) == Some("overflow") {
  >   print("#{scatter([0,1,2,3,4,5,6,7], 3074457345618258597, 3074457345618258613)}")
  > } else if env.args.get(0) == Some("short") {
  >   print("#{scatter([0,1,2], 0, 30)}")
  > } else {
  >   let old = [0,1,2,3,4,5,6,7]
  >   print("#{scatter(old, -4, 15)} #{old}")
  >   for n in 0..=19 {
  >     print("#{scatter([0,1,2,3,4,5,6,7], -7, n - 8)} #{repeat(-7, n - 8)}")
  >   }
  >   print("#{repeat(4611686018427387896, 4611686018427387907)}")
  >   print("#{repeat(-4611686018427387908, -4611686018427387890)}")
  > }
  > MORI
  $ mori build --emit-c scatter.mori | grep -c 'mori_list_store_masked('
  2
  $ mori run scatter.mori > expected
  $ mori build --check-leaks scatter.mori && ./scatter > built
  $ diff expected built
  $ ./scatter overflow
  crash: integer overflow
    at scatter.mori:3:30 in scatter(_:_:_:)
    at scatter.mori:12:12
  [101]
  $ ./scatter short
  crash: index 3 is out of bounds for a list of length 3
    at scatter.mori:3:26 in scatter(_:_:_:)
    at scatter.mori:14:12
  [101]

A match that takes apart a value nothing else holds builds its result in the same memory
(Reuse, D0096). `bump` reads the fields of `c` without counting them, and resets `c`: if
nothing else holds it, its other fields are dropped and the new link is built in its cell; if
`c` is shared, the reset counts the fields it read and lets `c` go.

  $ cat > reuse.mori <<'MORI'
  > type Chain =
  >   | Link(String, Chain)
  >   | End
  > fn bump(_ c: Chain) -> Chain {
  >   match c {
  >     Link(s, rest) -> Link("#{s}!", bump(rest))
  >     End -> End
  >   }
  > }
  > fn head(_ c: Chain) -> String {
  >   match c {
  >     Link(s, _) -> s
  >     End -> ""
  >   }
  > }
  > print(head(bump(Link("a", End))))
  > MORI
  $ mori dump native reuse.mori | sed -n '/bump(/,/^$/p'
  f1 bump(c/0):
    switch c/0:
    case #0:
      let field/1 = borrow c/0.0
      let field/2 = borrow c/0.1
      let token/18 = (reset c/0 field/1 field/2)
      let lit/3 = "!"
      let p/4 = (%String.concat field/1 lit/3)
      dec lit/3
      let r/5 = (call f1 field/2)
      let made/6 = (reuse token/18 con#0 p/4 r/5)
      return made/6
    case #1:
      dec c/0
      let made/7 = (con#1)
      return made/7
  

Sharing decides which path a reset takes, so the same functions run on values that are and
are not shared, and nothing leaks.

  $ cat > shared.mori <<'MORI'
  > type Chain =
  >   | Link(String, Chain)
  >   | End
  > type Tree =
  >   | Node(Tree, Int, Tree)
  >   | Leaf
  > type Pair = { left: String, right: String }
  > fn shout(_ c: Chain) -> Chain {
  >   match c {
  >     Link(s, rest) -> Link("#{s}!", shout(rest))
  >     End -> End
  >   }
  > }
  > fn keep_last(_ c: Chain) -> String {
  >   match c {
  >     Link(s, End) -> s
  >     Link(_, rest) -> keep_last(rest)
  >     End -> "none"
  >   }
  > }
  > fn show(_ c: Chain) -> String {
  >   match c {
  >     Link(s, rest) -> "#{s} #{show(rest)}"
  >     End -> "."
  >   }
  > }
  > fn insert(_ t: Tree, _ k: Int) -> Tree {
  >   match t {
  >     Leaf -> Node(Leaf, k, Leaf)
  >     Node(l, v, r) -> if k < v { Node(insert(l, k), v, r) } else if k > v { Node(l, v, insert(r, k)) } else { t }
  >   }
  > }
  > fn walk(_ t: Tree) -> String {
  >   match t {
  >     Node(l, v, r) -> "#{walk(l)}#{v} #{walk(r)}"
  >     Leaf -> ""
  >   }
  > }
  > fn swap(_ p: Pair) -> Pair {
  >   let l = p.left
  >   let r = p.right
  >   Pair { left: r, right: l }
  > }
  > fn first_of(_ c: Chain) -> Chain {
  >   match c {
  >     Link(s, _) -> Link(s, End)
  >     End -> End
  >   }
  > }
  > var c = End
  > for w in ["a", "b", "c"] { c = Link(w, c) }
  > let loud = shout(c)
  > print("#{show(c)} #{show(loud)} #{keep_last(loud)} #{show(shout(shout(loud)))}")
  > var t = Leaf
  > for k in [5, 3, 8, 1, 4, 7, 9, 3] { t = insert(t, k) }
  > let before = t
  > t = insert(t, 6)
  > print("#{walk(before)}| #{walk(t)}.")
  > let p = Pair { left: "x", right: "y" }
  > let q = swap(p)
  > print("#{q.left}#{q.right} #{p.left}#{p.right} #{swap(swap(q)).left}")
  > print(show(first_of(c)))
  > MORI
  $ mori run shared.mori > run.txt
  $ mori build --check-leaks shared.mori && ./shared > built.txt && cat built.txt
  c b a . c! b! a! . a! c!!! b!!! a!!! .
  1 3 4 5 7 8 9 | 1 3 4 5 6 7 8 9 .
  yx xy y
  c .
  $ diff run.txt built.txt

A parameter that its function only looks at is borrowed, marked `&` (Params, D0096): the
caller keeps its reference through the call, so passing a list down a recursion counts
nothing. One the function takes apart and then builds a block after stays owned, so its
memory can be reused, as `bump`'s is above. A function used as a value drops what it borrowed
once it returns, and an `Int` passed where a generic function borrows is tagged for the call.

  $ cat > borrow.mori <<'MORI'
  > fn count(_ xs: List[String], _ word: String, _ i: Int, _ n: Int) -> Int {
  >   return n if i == xs.length()
  >   count(xs, word, i + 1, if xs[i] == word { n + 1 } else { n })
  > }
  > fn shorter(_ a: List[String], _ b: List[String]) -> Int {
  >   return shorter(b, a) if b.length() < a.length()
  >   a.length()
  > }
  > fn same[T: Eq](_ a: T, _ b: T) -> Bool { a == b }
  > fn label(_ s: String) -> String { "<#{s}>" }
  > fn first(_ xs: List[String]) -> String { xs[0] }
  > let words = ["a", "b", "a", "c"]
  > let more = ["a", "b", "a", "c", "d"]
  > print("#{count(words, "a", 0, 0)} #{shorter(more, words)} #{shorter(words, more)}")
  > let wide = 4611686018427387903 + 1
  > print("#{same(wide, wide + 0)} #{same(wide, 3)} #{same("x", "x")}")
  > print("#{words.map(label)} #{first(words)} #{[words, more].map(first)}")
  > MORI
  $ mori dump native borrow.mori | grep '^f[1-5] '
  f1 count(&xs/0 &word/1 i/2:int n/3:int) -> int:
  f2 shorter(&a/13 &b/14) -> int:
  f3 same(&eq_T/19 &a/20 &b/21) -> imm:
  f4 label(&s/23):
  f5 first(&xs/27):
  $ mori run borrow.mori > run.txt
  $ mori build --check-leaks borrow.mori && ./borrow > built.txt && cat built.txt
  2 4 4
  true false true
  ["<a>", "<b>", "<a>", "<c>"] a ["a", "a"]
  $ diff run.txt built.txt

When the C compiler fails, its own messages come first, then the command that failed.

  $ CC=false mori build rc.mori
  mori build: `false` failed with status 1
  [1]

Two reads of one field give independent values, even when the record is unique and
the runtime can hand its reference to one of them (D0096).

  $ cat > fields.mori <<'MORI'
  > type Cell = { row: List[Int] }
  > let c = Cell { row: [1, 2] }
  > var a = c.row
  > let b = c.row
  > a[0] = 42
  > print("#{a[0]} #{b[0]}")
  > MORI
  $ mori run fields.mori > run.txt
  $ mori build --check-leaks fields.mori && ./fields > built.txt && cat built.txt
  42 1
  $ diff run.txt built.txt

A range ending before the smallest Int is empty, whether written at the loop or
passed as a value. A nonempty range may start or finish at either extreme (D0032).

  $ cat > endpoints.mori <<'MORI'
  > let hi = 9223372036854775807
  > let lo = -hi - 1
  > let empty = lo..<lo
  > for n in 0..<lo {
  >   print("unexpected #{n}")
  > }
  > for n in empty {
  >   print("unexpected #{n}")
  > }
  > print("#{empty == (0..<0)} #{empty.contains(lo)} #{empty.to_list()} #{empty.map { it }}")
  > print("#{(lo..<(lo + 2)).to_list()} #{((hi - 1)..=hi).to_list()}")
  > print("#{(lo..=hi).contains(hi)} #{(lo..=hi).contains(lo)}")
  > MORI
  $ mori run endpoints.mori > run.txt
  $ mori build --check-leaks endpoints.mori && ./endpoints > built.txt && cat built.txt
  true false [] []
  [-9223372036854775808, -9223372036854775807] [9223372036854775806, 9223372036854775807]
  true true
  $ diff run.txt built.txt

The full range has 2^64 elements. Its count must never wrap to zero when building a list.

  $ cat > huge.mori <<'MORI'
  > let hi = 9223372036854775807
  > let lo = -hi - 1
  > print("#{(lo..=hi).map { it }.length()}")
  > MORI
  $ mori run huge.mori
  crash: out of memory
    at huge.mori:3:10
  [101]
  $ mori build --check-leaks huge.mori && ./huge
  crash: out of memory
    at huge.mori:3:10
  [101]

Slice counts clamp before conversion to a machine index. Strings count scalars and
Bytes count bytes. Updating a slice leaves the source intact, even for a whole slice.

  $ cat > slices.mori <<'MORI'
  > let hi = 9223372036854775807
  > let lo = -hi - 1
  > let s = "森🌳x"
  > let bytes = s.to_utf8()
  > let xs = [s, "tree", "leaf"]
  > for n in [lo, -1, 0, 1, 2, 3, hi] {
  >   print("#{s.take(n)}|#{s.drop_last(n)}|#{bytes.take(n).length()}|#{xs.take(n).length()}|#{xs.drop(n).length()}|#{xs.drop_last(n).length()}")
  > }
  > print("#{bytes.take(3).to_list()}|#{s.repeat(3)}|#{s.repeat(lo)}|#{"".repeat(hi)}")
  > print("#{s.pad_right(lo)}|#{s.pad_right(4)}|#{1.5.to_fixed(lo)}|#{1.5d.to_fixed(lo)}")
  > var copy = xs.take(hi)
  > var tail = xs.drop(1)
  > copy[1] = "new"
  > tail[0] = "other"
  > print("#{xs} #{copy} #{tail}")
  > let wide = [hi, lo, 1].drop_last(1)
  > print("#{wide} #{wide.take(1).sum()}")
  > MORI
  $ mori run slices.mori > run.txt
  $ mori build --check-leaks slices.mori && ./slices > built.txt && cat built.txt
  |森🌳x|0|0|3|3
  |森🌳x|0|0|3|3
  |森🌳x|0|0|3|3
  森|森🌳|1|1|2|2
  森🌳|森|2|2|1|1
  森🌳x||3|3|0|0
  森🌳x||8|3|0|0
  [230, 163, 174]|森🌳x森🌳x森🌳x||
  森🌳x|森🌳x |2|2
  ["森🌳x", "tree", "leaf"] ["森🌳x", "new", "leaf"] ["other", "leaf"]
  [9223372036854775807, -9223372036854775808] 9223372036854775807
  $ diff run.txt built.txt

Two UInt32s can have a product beyond the largest signed 64-bit number. Overflow
still crashes at the multiplication.

  $ cat > product.mori <<'MORI'
  > let n: UInt32 = 4294967295
  > print("#{n * n}")
  > MORI
  $ mori run product.mori
  crash: integer overflow
    at product.mori:2:10
  [101]
  $ mori build --check-leaks product.mori && ./product
  crash: integer overflow
    at product.mori:2:10
  [101]

The runtime's compiled C is kept between builds (D0125), one entry for each compiler and set
of flags. A build with a kept runtime compiles only the program, which `$CC` here counts.

  $ cat > counting-cc <<SH
  > #!/bin/sh
  > for a in "\$@"; do if [ "\$a" = -c ]; then echo compiled >> "\$COUNT"; fi; done
  > exec ${CC:-cc} "\$@"
  > SH
  $ chmod +x counting-cc
  $ counted() {
  >   : > count.txt
  >   COUNT="$PWD/count.txt" CC="$PWD/counting-cc" MORI_CACHE_DIR="$PWD/cache" mori build "$@" rc.mori
  >   ./rc
  >   if [ "$(wc -l < count.txt)" -eq 1 ]; then echo "the program"; else echo "everything"; fi
  > }
  $ counted
  2 a!
  everything
  $ counted
  2 a!
  the program
  $ counted --check-leaks
  2 a!
  everything
  $ ls cache | wc -l | tr -d ' '
  2

A damaged entry is made again, and one long unused goes when another is made. Change
a compiler flag explicitly, since on Darwin --release changes only the linker flags.

  $ for f in cache/runtime-*/rt_core.c.o; do echo damaged > "$f"; done
  $ counted 2>&1
  2 a!
  everything
  $ counted
  2 a!
  the program
  $ touch -t 202001010000 cache/runtime-*
  $ CFLAGS="$CFLAGS -DMORI_CACHE_TEST" counted --release
  2 a!
  everything
  $ ls cache | wc -l | tr -d ' '
  1

With an empty `$MORI_CACHE_DIR`, or one that cannot be made, nothing is kept.

  $ MORI_CACHE_DIR= mori build rc.mori && ./rc
  2 a!
  $ MORI_CACHE_DIR=rc.mori/cache mori build rc.mori && ./rc
  2 a!

An element changed and stored back where it was is changed in place (Vacate, D0128): its
list gives it up first, when nothing else holds either.

  $ cat > nested.mori <<'MORI'
  > type P = { n: Int, tags: List[Int] }
  > fn mark(_ grid: List[List[Int]], _ r: Int, _ c: Int) -> List[List[Int]] {
  >   var out = grid
  >   out[r][c] = 7
  >   out
  > }
  > fn tag(_ p: P) -> P {
  >   var out = p
  >   out.tags[0] = 7
  >   out
  > }
  > print("#{mark([[1], [2]], 1, 0)} #{tag(P { n: 1, tags: [1] }).tags}")
  > MORI
  $ mori dump native nested.mori | grep vacate
    let grid/62 = (vacate grid/0 r/1 p/3)
    let p/63:(record int value) = (vacate p/8.1 field/9)
  $ mori build nested.mori && ./nested
  [[1], [7]] [7]

An append makes no tuple of the list and `()`, and a list nothing else holds grows where it
is. One that something else holds is copied first, whatever it is a list of.

  $ cat > append.mori <<'MORI'
  > fn squares(_ n: Int) -> List[Int] {
  >   var out: List[Int] = []
  >   for i in 0..<n { out.append(i * i) }
  >   out
  > }
  > fn twice[T](_ xs: List[T], _ x: T) -> List[List[T]] {
  >   var a = xs
  >   a.append(x)
  >   var b = a
  >   b.append(x)
  >   a.append(x)
  >   a.append(x)
  >   [xs, a, b]
  > }
  > print("#{squares(6)}")
  > print("#{twice([], 1)} #{twice([1], 9223372036854775807)}")
  > print("#{twice([], 1.5)} #{twice([0.5], 1.5)}")
  > print("#{twice([], "a")} #{twice([["a"]], ["b", "c"])}")
  > MORI
  $ mori dump native append.mori | sed -n '/squares/,/^$/p'
  f1 squares(n/0:int):
    let p/1 = (%List.of)
    let lit/4:int = 0
    let empty/5:imm = (%>= lit/4 n/0)
    if empty/5:
      jump L1(p/1)
    else:
      let one/6:int = 1
      let last/7:int = (%- n/0 one/6)
      jump L2(lit/4 p/1)
      join L2(i/8:int out/9):
        let p/13:int = (%* i/8 i/8)
        let appended/14 = (%List.appended(_:) out/9 p/13)
        jump L3(appended/14)
        join L3(out/10):
          let at_end/11:imm = (%== i/8 last/7)
          if at_end/11:
            jump L1(out/10)
          else:
            let succ/12:int = (%iter.succ i/8)
            jump L2(succ/12 out/10)
    join L1(out/2):
      return out/2
  
  $ mori run append.mori
  [0, 1, 4, 9, 16, 25]
  [[], [1, 1, 1], [1, 1]] [[1], [1, 9223372036854775807, 9223372036854775807, 9223372036854775807], [1, 9223372036854775807, 9223372036854775807]]
  [[], [1.5, 1.5, 1.5], [1.5, 1.5]] [[0.5], [0.5, 1.5, 1.5, 1.5], [0.5, 1.5, 1.5]]
  [[], ["a", "a", "a"], ["a", "a"]] [[["a"]], [["a"], ["b", "c"], ["b", "c"], ["b", "c"]], [["a"], ["b", "c"], ["b", "c"]]]
  $ mori build --check-leaks append.mori && ./append
  [0, 1, 4, 9, 16, 25]
  [[], [1, 1, 1], [1, 1]] [[1], [1, 9223372036854775807, 9223372036854775807, 9223372036854775807], [1, 9223372036854775807, 9223372036854775807]]
  [[], [1.5, 1.5, 1.5], [1.5, 1.5]] [[0.5], [0.5, 1.5, 1.5, 1.5], [0.5, 1.5, 1.5]]
  [[], ["a", "a", "a"], ["a", "a"]] [[["a"]], [["a"], ["b", "c"], ["b", "c"], ["b", "c"]], [["a"], ["b", "c"], ["b", "c"]]]

Whatever does hold it still sees what it had: two variables for one element, one element in
several places, and a list or record kept from before the change.

  $ cat > places.mori <<'MORI'
  > type P = { x: Float, n: Int, tags: List[String] } derive(Eq, Show)
  > type Q = { p: P, rows: List[List[Int]], name: String } derive(Eq, Show)
  > 
  > fn trade(_ ps: List[P], _ i: Int, _ j: Int) -> List[P] {
  >   var out = ps
  >   let a = out[i]
  >   let b = out[j]
  >   out[i] = { ..a, x: a.x + b.x, n: b.n }
  >   out[j] = { ..b, x: b.x * 2.0, n: a.n }
  >   out
  > }
  > fn bump(_ q: Q) -> Q {
  >   var r = q
  >   r.p.x += 1.0
  >   r.p.tags[0] = "t#{r.p.n}"
  >   r.rows[1][0] += 5
  >   r.rows[0] = r.rows[1]
  >   r.rows[1][1] = 99
  >   r.p.tags.append(r.name)
  >   r
  > }
  > let ps = (0..<4).map { i -> P { x: i.to_float() + 0.5, n: i, tags: ["a", "b"] } }
  > print("#{trade(ps, 0, 1)}")
  > print("#{trade(ps, 2, 2)}")
  > print("#{ps}")
  > let same = ps[3]
  > var all = [same, same, same]
  > all[1].x = 50.0
  > all[1].tags[0] = "z"
  > let held = all[1]
  > all[1].x = 60.0
  > all[1] = { ..all[1], n: 7, x: all[1].x + held.x }
  > print("#{all} #{same} #{held}")
  > let q = Q { p: ps[0], rows: [[1, 2], [3, 4]], name: "q" }
  > let q1 = bump(q)
  > let q2 = bump(q1)
  > print("#{q}")
  > print("#{q1}")
  > print("#{q2} #{q2 == q1}")
  > var grid = (0..<3).map { r -> (0..<3).map { c -> (r * c).to_float() } }
  > let before = grid
  > for r in 0..<3 { for c in 0..<3 { grid[r][c] = grid[r][c] + grid[c][r] + 0.5 } }
  > grid[0] = grid[2]
  > grid[0][0] = -1.0
  > print("#{grid} #{before}")
  > let (lo, hi) = (1.5 + ps[1].x, 2)
  > let ((s, t), u) = (("s", lo), hi)
  > print("#{lo} #{hi} #{s} #{t} #{u}")
  > 
  > actor Board {
  >   state cells: List[P] = []
  >   state kept: List[List[P]] = []
  > 
  >   on add(_ p: P) { cells.append(p) }
  >   on touch(_ i: Int) -> P {
  >     cells[i].x += 1.0
  >     cells[i].tags[1] = "touched"
  >     kept.append(cells)
  >     cells[i].n = 100
  >     cells[i]
  >   }
  >   on all() -> (List[P], List[List[P]]) { (cells, kept) }
  > }
  > let board = spawn Board()
  > for p in ps { board.add(p) }
  > print("#{board.touch(1)} #{board.touch(1)}")
  > print("#{board.all()} #{ps}")
  > MORI
  $ mori run places.mori > run.txt
  $ mori build --check-leaks places.mori
  $ ./places > built.txt
  $ diff run.txt built.txt
  $ head -3 built.txt
  [P { x: 2.0, n: 1, tags: ["a", "b"] }, P { x: 3.0, n: 0, tags: ["a", "b"] }, P { x: 2.5, n: 2, tags: ["a", "b"] }, P { x: 3.5, n: 3, tags: ["a", "b"] }]
  [P { x: 0.5, n: 0, tags: ["a", "b"] }, P { x: 1.5, n: 1, tags: ["a", "b"] }, P { x: 5.0, n: 2, tags: ["a", "b"] }, P { x: 3.5, n: 3, tags: ["a", "b"] }]
  [P { x: 0.5, n: 0, tags: ["a", "b"] }, P { x: 1.5, n: 1, tags: ["a", "b"] }, P { x: 2.5, n: 2, tags: ["a", "b"] }, P { x: 3.5, n: 3, tags: ["a", "b"] }]

A block built right before it is stored in a list takes the memory of the element it replaces
(D0134), when nothing else holds the list or that element. One of up to four fields is not
built at all: its fields are written over that element's (D0136), here by a `_set`.

  $ cat > elements.mori <<'MORI'
  > const width: Int = 10
  > const scale: Float = 0.5
  > 
  > type Item = { id: Int, name: String, weight: Float } derive(Show)
  > 
  > type Row = { a: Int, b: String, c: Float, d: Int, e: Int } derive(Show)
  > 
  > type Shape =
  >   | Dot
  >   | Circle(Int)
  >   | Box(Int, Int, String)
  >   derive(Show)
  > 
  > fn renamed(_ items: List[Item]) -> List[Item] {
  >   var made = items
  >   for i in 0..<made.length() {
  >     let old = made[i]
  >     made[i] = Item { id: old.id + width, name: "#{old.name}!", weight: old.weight * scale }
  >   }
  >   made
  > }
  > 
  > actor Board {
  >   state items: List[Item] = []
  > 
  >   on put(_ all: List[Item]) {
  >     items = all
  >   }
  > 
  >   on bump(_ at: Int) -> Item {
  >     let old = items[at]
  >     items[at] = Item { id: old.id * 2, name: "#{old.name}#{at}", weight: old.weight }
  >     items[at]
  >   }
  > }
  > 
  > pub fn main(env: Env) -> Result[(), String] {
  >   let out = env.stdio
  >   // The list is shared, then the program's alone, then one element is held elsewhere.
  >   let first = (0..<4).map { i -> Item { id: i, name: "n#{i}", weight: i.to_float() } }
  >   let second = renamed(first)
  >   out.print("#{first} #{second}")
  >   var mine = renamed(second)
  >   let kept = mine[1]
  >   for round in 0..<3 {
  >     for i in 0..<mine.length() {
  >       mine[i] = Item { id: round, name: "#{mine[i].name}#{mine[0].name}", weight: 1.5 }
  >     }
  >   }
  >   out.print("#{kept} #{mine.length()} #{mine[1].name.length()} #{mine[3].id}")
  > 
  >   // Constructors with more fields, fewer and none, over each other.
  >   var shapes = [Dot, Circle(1), Box(1, 2, "a"), Circle(4)]
  >   for i in 0..<4 {
  >     shapes[i] = Box(i, i * i, "#{shapes[i]}")
  >   }
  >   out.print("#{shapes}")
  >   for i in 0..<4 {
  >     shapes[i] = Circle(i)
  >   }
  >   shapes[2] = Dot
  >   for i in 0..<4 {
  >     shapes[i] = Box(i, 0, "b#{i}")
  >   }
  >   out.print("#{shapes}")
  > 
  >   // Tuples, and a list in a list.
  >   var pairs = [("a", 1), ("b", 2)]
  >   let (letter, _) = pairs[1]
  >   pairs[0] = (letter, 3)
  >   out.print("#{pairs}")
  >   var grid = (0..<2).map { y -> (0..<2).map { x -> Item { id: x, name: "#{y}", weight: 0.0 } } }
  >   for y in 0..<2 {
  >     for x in 0..<2 {
  >       grid[y][x] = Item { id: grid[y][x].id + y * width, name: grid[1][1].name, weight: scale }
  >     }
  >   }
  >   out.print("#{grid}")
  > 
  >   let board = spawn Board()
  >   send board.put(second)
  >   out.print("#{board.bump(2)} #{board.bump(2)} #{second[2]}")
  > 
  >   // More fields than are held outside a block (D0135).
  >   var rows = (0..<3).map { i -> Row { a: i, b: "r#{i}", c: 1.0, d: i, e: i } }
  >   let row = rows[1]
  >   for i in 0..<3 {
  >     rows[i] = Row { a: rows[i].e, b: "#{rows[i].b}#{row.b}", c: 2.0, d: i * i, e: rows[i].a }
  >   }
  >   out.print("#{rows} #{row}")
  > 
  >   mine[9] = Item { id: 0, name: "none", weight: 0.0 }
  >   Ok(())
  > }
  > MORI
  $ mori dump native elements.mori | grep -c take_room
  1
  $ mori build --emit-c elements.mori | grep -cE '= loose[0-9]+_set\('
  9
  $ mori run elements.mori > run.txt 2>&1
  [101]
  $ mori build --check-leaks elements.mori
  $ ./elements > built.txt 2>&1
  [101]
  $ diff run.txt built.txt && cat run.txt
  [Item { id: 0, name: "n0", weight: 0.0 }, Item { id: 1, name: "n1", weight: 1.0 }, Item { id: 2, name: "n2", weight: 2.0 }, Item { id: 3, name: "n3", weight: 3.0 }] [Item { id: 10, name: "n0!", weight: 0.0 }, Item { id: 11, name: "n1!", weight: 0.5 }, Item { id: 12, name: "n2!", weight: 1.0 }, Item { id: 13, name: "n3!", weight: 1.5 }]
  Item { id: 21, name: "n1!!", weight: 0.25 } 4 60 2
  [Box(0, 0, "Dot"), Box(1, 1, "Circle(1)"), Box(2, 4, "Box(1, 2, \"a\")"), Box(3, 9, "Circle(4)")]
  [Box(0, 0, "b0"), Box(1, 0, "b1"), Box(2, 0, "b2"), Box(3, 0, "b3")]
  [("b", 3), ("b", 2)]
  [[Item { id: 0, name: "1", weight: 0.5 }, Item { id: 1, name: "1", weight: 0.5 }], [Item { id: 10, name: "1", weight: 0.5 }, Item { id: 11, name: "1", weight: 0.5 }]]
  Item { id: 24, name: "n2!2", weight: 1.0 } Item { id: 48, name: "n2!22", weight: 1.0 } Item { id: 12, name: "n2!", weight: 1.0 }
  [Row { a: 0, b: "r0r1", c: 2.0, d: 0, e: 0 }, Row { a: 1, b: "r1r1", c: 2.0, d: 1, e: 1 }, Row { a: 2, b: "r2r1", c: 2.0, d: 4, e: 2 }] Row { a: 1, b: "r1", c: 1.0, d: 1, e: 1 }
  crash: index 9 is out of bounds for a list of length 4
    at elements.mori:92:3 in main(_:)
