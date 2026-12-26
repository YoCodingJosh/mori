Code that runs while compiling (D0033): a call to a `comptime fn` from ordinary code runs
in the compiler, and the program holds its value as data, which `mori dump core` shows.

  $ cat > squares.mori <<'MORI'
  > comptime fn squares(upto: Int) -> List[Int] {
  >   (1..=upto).map { it * it }
  > }
  > const greeting = "hello, forest".capitalized()
  > print("#{squares(4)} #{greeting}")
  > MORI
  $ mori run squares.mori
  [1, 4, 9, 16] Hello, forest
  $ mori dump core squares.mori
  (def @greeting "Hello, forest")
  (def @Show[Int]
    (tuple (fn ((show0/0 _)) (%Int.show show0/0)) (fn ((debug0/1 _)) (%Int.debug debug0/1))))
  (def @Show[List]
    (fn
      ((show/2 _))
      (tuple
        (fn ((show0/3 _)) (%List.show show/2 show0/3))
        (fn ((debug0/4 _)) (%List.debug show/2 debug0/4)))))
  (main
    (%script.print(_:)
      (%String.concat ((.0 (@Show[List] @Show[Int])) (%List.of 1 4 9 16)) " " @greeting)))

Literal constants, including the prelude's pi, have the same values in a
comptime call and in ordinary code. The call folds to true in Core.

  $ cat > literals.mori <<'MORI'
  > const ratio: Float = 1.25
  > const enabled = true
  > const greeting = "hi\n"
  > const path = r"hi\n"
  > const delay = 2s
  > const nothing = ()
  > comptime fn matches(_ x: Float) -> Bool {
  >   enabled && x == 1.25 && pi > 3.0 && greeting != path && delay == 2000ms && nothing == ()
  > }
  > let _ = (enabled, ratio, pi, greeting, path, delay, nothing)
  > if matches(ratio) { print("matched") }
  > MORI
  $ mori run literals.mori
  matched
  $ mori dump core literals.mori
  (def @enabled true)
  (def @ratio 0x1.4p+0)
  (def @pi 0x1.921fb54442d18p+1)
  (def @greeting "hi\n")
  (def @path "hi\\n")
  (def @delay 2000000000ns)
  (def @nothing ())
  (main
    (let
      (scrutinee/0 _)
      (tuple @enabled @ratio @pi @greeting @path @delay @nothing)
      (if true (%script.print(_:) "matched") ())))

Arguments to a comptime call must be constants (E0094).

  $ cat > runtime.mori <<'MORI'
  > comptime fn checked(_ n: Int) -> Int {
  >   panic("too big") if n > 9
  >   n
  > }
  > fn twice(_ input: Int) -> Int {
  >   checked(input) * 2
  > }
  > print("#{twice(3)}")
  > MORI
  $ mori check runtime.mori
  error[E0094]: `checked` runs while compiling, so its arguments must be constants
   --> runtime.mori:6:11
    |
  6 |   checked(input) * 2
    |           ^^^^^ not known until the program runs
    = note: a `comptime` call takes literals, sigils, named constants, and constructors and list, map, tuple and record literals made of them (D0033)
  
  [1]

A panic or crash while compiling fails the build at the call (E0095), as does a constant
that overflows.

  $ cat > catalog.mori <<'MORI'
  > comptime fn catalog(skus: List[String]) -> List[String] {
  >   panic("no products") if skus.is_empty()
  >   skus
  > }
  > const huge = 9223372036854775807 + 1
  > print("#{catalog([])} #{huge}")
  > MORI
  $ mori check catalog.mori
  error[E0095]: constant `huge` failed while compiling: integer overflow
   --> catalog.mori:5:14
    |
  5 | const huge = 9223372036854775807 + 1
    |              ^^^^^^^^^^^^^^^^^^^^^^^ this runs while compiling
    = note: a constant is computed while compiling, so its failure fails the build (D0052)
  
  error[E0095]: `catalog` failed while compiling: no products
   --> catalog.mori:6:10
    |
  6 | print("#{catalog([])} #{huge}")
    |          ^^^^^^^^^^^ this runs while compiling
    = note: a `comptime` call runs in the compiler, so its failure fails the build (D0033)
    = note: it failed at catalog.mori:2:3 in catalog(_:)
  
  [1]

A program's own sigil is a `comptime fn ~name` (D0024): its `Ok` is the literal's value,
and its `Err` fails the build at the literal (E0088).

  $ cat > ports.mori <<'MORI'
  > comptime fn ~port(text: String) -> Result[Int, String] {
  >   let Some(n) = text.to_int() else { return Err("`#{text}` is not a number") }
  >   return Err("port #{n} is outside 1-65535") if n < 1 || n > 65535
  >   Ok(n)
  > }
  > print("#{~port"8080"}")
  > MORI
  $ mori run ports.mori
  8080
  $ cat >> ports.mori <<'MORI'
  > print("#{~port"99999"}")
  > MORI
  $ mori check ports.mori
  error[E0088]: port 99999 is outside 1-65535
   --> ports.mori:7:10
    |
  7 | print("#{~port"99999"}")
    |          ^^^^^^^^^^^^ `~port` rejects this text
    = note: a sigil checks its literal while compiling, so a bad one fails the build (D0024)
  
  [1]

A constant that reads itself, through a function it calls, has no value yet: reading it
crashes, which fails the build like any crash while compiling.

  $ cat > circular.mori <<'MORI'
  > const width = measure()
  > fn measure() -> Int { width + 1 }
  > print("#{width}")
  > MORI
  $ mori check circular.mori
  error[E0095]: constant `width` failed while compiling: `width` is read while its value is being computed
   --> circular.mori:1:15
    |
  1 | const width = measure()
    |               ^^^^^^^^^ this runs while compiling
    = note: a constant is computed while compiling, so its failure fails the build (D0052)
    = note: it failed at circular.mori:2:23 in measure()
    = note: called at circular.mori:1:15 in measure()
  
  [1]

Code that never ends is stopped (D0155), and the error says where it was. What would run after it
does not, so `twice`, which needs the same value, says nothing.

  $ cat > endless.mori <<'MORI'
  > fn spin(_ n: Int) -> Int {
  >   spin((n + 1) % 7)
  > }
  > fn start(_ xs: List[Int]) -> Int {
  >   xs.map { spin(it) }.sum()
  > }
  > const speed = start([1, 2]) + 1
  > const twice = speed * 2
  > print("#{speed} #{twice}")
  > MORI
  $ mori check endless.mori
  error[E0095]: constant `speed` had not finished after 50 million steps
   --> endless.mori:7:15
    |
  7 | const speed = start([1, 2]) + 1
    |               ^^^^^^^^^^^^^^^^^ this runs while compiling
    = note: code that runs while compiling has a limit, so that code that never ends cannot hang the compiler (D0155)
    = note: it was still in spin(_:)
    = note: called at endless.mori:5:12 in a block
    = note: called at endless.mori:5:3 in start(_:)
  
  [1]

A long loop is stopped as recursion is.

  $ cat > long.mori <<'MORI'
  > comptime fn total() -> Int {
  >   var t = 0
  >   for i in 0..<9000000000 { t = (t + i) % 7 }
  >   t
  > }
  > print("#{total()}")
  > MORI
  $ mori check long.mori
  error[E0095]: `total` had not finished after 50 million steps
   --> long.mori:6:10
    |
  6 | print("#{total()}")
    |          ^^^^^^^ this runs while compiling
    = note: code that runs while compiling has a limit, so that code that never ends cannot hang the compiler (D0155)
    = note: it was still in total()
  
  [1]

So is one that makes few steps, each of them slow (D0167).

  $ cat > slow.mori <<'MORI'
  > const slow = slow_steps()
  > fn slow_steps() -> Int {
  >   let x: BigInt = 3 ** 1_000_000
  >   for _ in 0..<100_000 { let _y = x * x }
  >   1
  > }
  > print("#{slow}")
  > MORI
  $ mori check slow.mori
  error[E0095]: constant `slow` had not finished after 50 million steps
   --> slow.mori:1:14
    |
  1 | const slow = slow_steps()
    |              ^^^^^^^^^^^^ this runs while compiling
    = note: code that runs while compiling has a limit, so that code that never ends cannot hang the compiler (D0155)
    = note: it was still in slow_steps()
  
  [1]

Memory runs out as steps do, before a value that would be too large is made and within a step or
so of one that grows.

  $ cat > doubles.mori <<'MORI'
  > fn double(_ s: String) -> String { double("#{s}#{s}") }
  > const trees = double("tree")
  > print(trees)
  > MORI
  $ mori check doubles.mori
  error[E0095]: constant `trees` used more than 1 GB of memory
   --> doubles.mori:2:15
    |
  2 | const trees = double("tree")
    |               ^^^^^^^^^^^^^^ this runs while compiling
    = note: code that runs while compiling has a limit, so that code that never ends cannot hang the compiler (D0155)
    = note: it was still in double(_:)
  
  [1]
  $ cat > huge.mori <<'MORI'
  > const row = "ab".repeat(1_000_000_000_000)
  > print(row)
  > MORI
  $ mori check huge.mori
  error[E0095]: constant `row` used more than 1 GB of memory
   --> huge.mori:1:13
    |
  1 | const row = "ab".repeat(1_000_000_000_000)
    |             ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^ this runs while compiling
    = note: code that runs while compiling has a limit, so that code that never ends cannot hang the compiler (D0155)
  
  [1]
