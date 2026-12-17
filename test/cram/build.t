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

And three corpus programs give their .out, built as run.

  $ for p in hello shapes game-of-life; do
  >   cp ../../examples/$p.* .
  >   test -f $p.in || touch $p.in
  >   mori build --check-leaks $p.mori -o $p.bin || continue
  >   ./$p.bin < $p.in > $p.got; echo "$p exited with $?"
  >   cmp -s $p.out $p.got || diff $p.out $p.got
  > done
  hello exited with 0
  shapes exited with 0
  game-of-life exited with 0

A built program crashes as it would run, with the place of the crash, though not yet the
calls that led there.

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
  [101]

Calls are not counted, as `mori run` counts them (D0073): a built program crashes when it
overflows its stack of 1 GiB.

  $ cat > deep.mori <<'MORI'
  > fn forever(_ n: Int) -> Int {
  >   forever(n + 1) + 1
  > }
  > print("before")
  > print("#{forever(0)}")
  > MORI
  $ mori build --check-leaks deep.mori && ./deep
  before
  crash: the stack overflowed
  [101]

A program using something the backend lacks gets E0108 for each missing piece, at its
first use, and no binary. A regex is reported once, as regexes.

  $ cat > lacks.mori <<'MORI'
  > let lines = stdin.lines()
  > let numbered = lines.count { it =~ /\d/ }
  > let words = lines.filter_map { /\w+/.find(it) }
  > print("#{numbered} #{words.length()}")
  > MORI
  $ mori build lacks.mori
  error[E0108]: `mori build` cannot compile regexes yet
   --> lacks.mori:2:30
    |
  2 | let numbered = lines.count { it =~ /\d/ }
    |                              ^^^^^^^^^^ used here
    = note: this is the first use, which needs the primitive `=~`
    = note: `mori run` runs every program; `mori build` compiles more of the language at each milestone of Phase 3 (PLAN.md)
  
  error[E0108]: `mori build` cannot compile `List.filter_map(_:)` yet
   --> lacks.mori:3:13
    |
  3 | let words = lines.filter_map { /\w+/.find(it) }
    |             ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ used here
    = note: `mori run` runs every program; `mori build` compiles more of the language at each milestone of Phase 3 (PLAN.md)
  
  [1]
  $ test -e lacks || echo "no binary"
  no binary

When the missing piece is in code the program did not write, the error points to where the
program reached it: a call into the standard library, or the `derive` that asked for a method.

  $ cat > reached.mori <<'MORI'
  > type Packet = { data: Bytes } derive(Show)
  > let name = "report.txt"
  > print(name.strip_suffix(".txt") ?? name)
  > print("#{Packet { data: name.to_utf8() }}")
  > MORI
  $ mori build reached.mori
  error[E0108]: `mori build` cannot compile `Bytes.debug` yet
   --> reached.mori:1:38
    |
  1 | type Packet = { data: Bytes } derive(Show)
    |                                      ^^^^ reached from here
    = note: it is used in code that this reaches and the program did not write: the standard library, or a derived method
    = note: `mori run` runs every program; `mori build` compiles more of the language at each milestone of Phase 3 (PLAN.md)
  
  error[E0108]: `mori build` cannot compile `Bytes.show` yet
   --> reached.mori:1:38
    |
  1 | type Packet = { data: Bytes } derive(Show)
    |                                      ^^^^ reached from here
    = note: it is used in code that this reaches and the program did not write: the standard library, or a derived method
    = note: `mori run` runs every program; `mori build` compiles more of the language at each milestone of Phase 3 (PLAN.md)
  
  error[E0108]: `mori build` cannot compile `String.drop_last(_:)` yet
   --> reached.mori:3:7
    |
  3 | print(name.strip_suffix(".txt") ?? name)
    |       ^^^^^^^^^^^^^^^^^^^^^^^^^ reached from here
    = note: it is used in code that this reaches and the program did not write: the standard library, or a derived method
    = note: `mori run` runs every program; `mori build` compiles more of the language at each milestone of Phase 3 (PLAN.md)
  
  error[E0108]: `mori build` cannot compile `String.ends_with(_:)` yet
   --> reached.mori:3:7
    |
  3 | print(name.strip_suffix(".txt") ?? name)
    |       ^^^^^^^^^^^^^^^^^^^^^^^^^ reached from here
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
and drops `ys` once it has been shown.

  $ cat > rc.mori <<'MORI'
  > let xs = [1, 2]
  > let ys = xs.map { it * 10 }
  > print("#{xs.length()} #{ys[0]}")
  > MORI
  $ mori dump native rc.mori
  f0 main():
    let lit/0 = 1
    let lit/1 = 2
    let p/2 = (%List.of lit/0 lit/1)
    let closure/7 = (closure f1)
    let p/8 = (%List.map(_:) p/2 closure/7)
    dec closure/7
    let p/9 = (%List.length() p/2)
    dec p/2
    let p/10 = (%Int.show p/9)
    dec p/9
    let lit/11 = " "
    let lit/12 = 0
    let p/13 = (%List.index (borrowed) p/8 lit/12)
    dec lit/12
    let p/14 = (%Int.show p/13)
    dec p/8
    let p/15 = (%String.concat p/10 lit/11 p/14)
    dec p/14
    dec lit/11
    dec p/10
    let p/16 = (%script.print(_:) p/15)
    dec p/15
    return p/16
  
  f1 block([self/3] it/4):
    let lit/5 = 10
    let p/6 = (%* it/4 lit/5)
    dec lit/5
    dec it/4
    return p/6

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

When the C compiler fails, its own messages come first, then the command that failed.

  $ CC=false mori build rc.mori
  mori build: `false` failed with status 1
  [1]
