`mori run` checks a program, lowers it to Core and runs it. A script runs top to bottom.

  $ cat > greet.mori <<'MORI'
  > let names = ["Ada", "Grace"]
  > for name in names {
  >   print("hello, #{name}")
  > }
  > MORI
  $ mori run greet.mori
  hello, Ada
  hello, Grace

A program with errors does not run.

  $ cat > broken.mori <<'MORI'
  > let n: Int = "one"
  > print("never")
  > MORI
  $ mori run broken.mori
  error[E0057]: expected `Int`, found `String`
   --> broken.mori:1:14
    |
  1 | let n: Int = "one"
    |              ^^^^^ expected `Int`
  
  [1]

A crash stops the program with exit code 101 and says where it happened.

  $ cat > crash.mori <<'MORI'
  > let xs = [1, 2, 3]
  > print("first: #{xs[0]}")
  > print("fourth: #{xs[3]}")
  > MORI
  $ mori run crash.mori
  first: 1
  crash: index 3 is out of bounds for a list of length 3
    at crash.mori:3:18
  [101]

A module program starts at `main`. An error it returns is written to standard error
after `error: `, and the program exits with 1 (D0027).

  $ cat > failing.mori <<'MORI'
  > module Failing
  > 
  > pub fn main(env: Env) -> Result[(), String] {
  >   env.stdio.print("working")
  >   Err("out of tea")
  > }
  > MORI
  $ mori run failing.mori
  working
  error: out of tea
  [1]

Arguments after the program reach it as `env.args`.

  $ cat > args.mori <<'MORI'
  > for arg in env.args {
  >   print("got #{arg}")
  > }
  > MORI
  $ mori run args.mori one "two words"
  got one
  got two words

A file with no `main` and no statements runs nothing. `mori run` says so on standard error,
with the command that runs the file's tests when it has any, rather than exit in silence.

  $ cat > 'only tests.mori' <<'MORI'
  > fn double(_ n: Int) -> Int {
  >   n * 2
  > }
  > 
  > test "doubles" {
  >   assert double(2) == 4
  > }
  > 
  > test "doubles zero" {
  >   assert double(0) == 0
  > }
  > MORI
  $ mori run 'only tests.mori'
  mori run: only tests.mori has no `main` and no statements, so nothing ran; its 2 tests run with `mori test 'only tests.mori'`
  $ mori test 'only tests.mori'
  test "doubles" ... ok
  test "doubles zero" ... ok
  2 passed, 0 failed
  $ cat > library.mori <<'MORI'
  > module Library
  > 
  > pub fn double(_ n: Int) -> Int {
  >   n * 2
  > }
  > MORI
  $ mori run library.mori 2>&1 >/dev/null
  mori run: library.mori has no `main` and no statements, so nothing ran

`mori dump core` prints the Core a program lowers to: interpolation shows each value and
concatenates, and a method call is a call with its receiver first.

  $ cat > square.mori <<'MORI'
  > fn square(_ n: Int) -> Int {
  >   n * n
  > }
  > let label = "four"
  > print("#{label} squared is #{square(4)}, #{label.length()} letters")
  > MORI
  $ mori dump core square.mori
  (def @square (fn ((n/1 Int)) (%* n/1 n/1)))
  (main
    (let
      (label/0 String)
      "four"
      (%script.print(_:)
        (%String.concat label/0 " squared is "
          (%Int.show (@square 4))
          ", "
          (%Int.show (%String.length() label/0))
          " letters"))))

A `match` compiles to a decision tree (Maranget). Here the tuple splits into its parts,
and the second arm is reached from two leaves, once for each first part, so it becomes a
join point that both jump to rather than code written twice.

  $ cat > tree.mori <<'MORI'
  > fn describe(_ pair: (Int?, Int?)) -> String {
  >   match pair {
  >     (Some(a), Some(b)) -> "both: #{a + b}"
  >     (_, None) -> "no second"
  >     (None, Some(b)) -> "second: #{b}"
  >   }
  > }
  > print(describe((Some(1), Some(2))))
  > print(describe((Some(1), None)))
  > print(describe((None, Some(2))))
  > MORI
  $ mori run tree.mori
  both: 3
  no second
  second: 2
  $ mori dump core tree.mori
  (def @describe
    (fn
      ((pair/0 (Int?, Int?)))
      (join k5
        ()
        "no second"
        (let
          (part0/8 _)
          (.0 pair/0)
          (let
            (part1/9 _)
            (.1 pair/0)
            (switch part0/8
              (Some#0
                (let
                  (part0/10 _)
                  (.0 part0/8)
                  (switch part1/9
                    (Some#0
                      (let
                        (part0/11 _)
                        (.0 part1/9)
                        (let
                          (a/1 Int)
                          part0/10
                          (let (b/2 Int) part0/11 (%String.concat "both: " (%Int.show (%+ a/1 b/2)))))))
                    (None#1 (jump k5)))))
              (None#1
                (switch part1/9
                  (None#1 (jump k5))
                  (Some#0
                    (let
                      (part0/12 _)
                      (.0 part1/9)
                      (let (b/3 Int) part0/12 (%String.concat "second: " (%Int.show b/3)))))))))))))
  (main
    (seq
      (%script.print(_:) (@describe (tuple (Some 1) (Some 2))))
      (seq
        (%script.print(_:) (@describe (tuple (Some 1) (None))))
        (%script.print(_:) (@describe (tuple (None) (Some 2)))))))

A regex pattern finds its first match and binds its captures; one in an optional group
is a `String?` (D0067).

  $ cat > orders.mori <<'MORI'
  > for line in ["ship 3 tea", "ship 12", "return mug"] {
  >   match line {
  >     /^ship (?<count>\d+)(?: (?<item>\w+))?$/ -> print("#{count} of #{item ?? "anything"}")
  >     _ -> print("not an order: #{line}")
  >   }
  > }
  > MORI
  $ mori run orders.mori
  3 of tea
  12 of anything
  not an order: return mug

`?` returns a `None` or an `Err` from the function, `?.` reaches through an option,
and `??` gives a default.

  $ cat > options.mori <<'MORI'
  > fn first_word_length(_ text: String) -> Int? {
  >   let words = text.split(" ")
  >   let word = words.get(0)?
  >   Some(word.length())
  > }
  > print("#{first_word_length("forest path") ?? -1}")
  > let none: String? = None
  > print("#{none?.length() ?? 0}")
  > MORI
  $ mori run options.mori
  6
  0

Assigning to a place rebuilds what holds it, and a `var self` method gives back its
changed receiver (D0029).

  $ cat > places.mori <<'MORI'
  > type Shelf = { name: String, counts: List[Int] }
  > var shelf = Shelf { name: "tea", counts: [1, 2, 3] }
  > shelf.counts[1] = 20
  > shelf.counts[2] += 5
  > shelf.counts.append(4)
  > print("#{shelf.name}: #{shelf.counts}")
  > MORI
  $ mori run places.mori
  tea: [1, 20, 8, 4]

`List.any`, `all`, `find`, `contains` and `index_of` search the vector's leaves and tail in
order, without copying it first. Each stops at the first element that settles it, so here
the predicate never reaches the zero at the end.

  $ cat > any.mori <<'MORI'
  > test "searches stop at the first match and reach the tail when needed" {
  >   for n in [0, 1, 31, 32, 33, 1_024, 1_025, 1_057, 32_770] {
  >     let values = (0..<n).to_list()
  >     for target in [0, n / 2, n - 1] {
  >       let found: Int? = if n > 0 { Some(target) } else { None }
  >       assert values.any { it == target } == (n > 0)
  >       assert values.all { it != target } == (n == 0)
  >       assert values.find { it == target } == found
  >       assert values.contains(target) == (n > 0)
  >       assert values.index_of(target) == found
  >     }
  >     assert values.any { it == n } == false
  >     assert values.all { it < n }
  >     assert values.find { it == n } == None
  >     assert values.index_of(n) == None
  >   }
  >   let down = (0..<65).to_list().reversed()
  >   assert down.any { 64 / it > 0 }
  >   assert down.all { 64 / it == 0 } == false
  >   assert down.find { 64 / it > 0 } == Some(64)
  > }
  > MORI
  $ mori test any.mori
  test "searches stop at the first match and reach the tail when needed" ... ok
  1 passed, 0 failed

A body that returns `()`, a block whose type returns `()`, and an `if` or `match` whose
type is `()`, as one without `else`, give `()` even when they end in a value (D0062). An
`if` or `match` used for its value still gives it.

  $ cat > unit-bodies.mori <<'MORI'
  > fn ignored() {
  >   3
  > }
  > fn branches(n: Int) {
  >   match n {
  >     0 -> "zero"
  >     _ -> n
  >   }
  > }
  > let quiet: () -> () = { 4 }
  > let no_else = if true { 5 }
  > print("#{ignored() == ()} #{branches(0) == ()} #{quiet() == ()} #{no_else == ()}")
  > let kept = if true { 1 } else { 2 }
  > print("#{kept}")
  > MORI
  $ mori run unit-bodies.mori
  warning[W0007]: this does nothing, since its value is never used
   --> unit-bodies.mori:2:3
    |
  2 |   3
    |   ^ only gives a value
    = note: use the value or remove it, or drop it on purpose with `let _ = ...`
  
  warning[W0007]: this does nothing, since its value is never used
   --> unit-bodies.mori:6:10
    |
  6 |     0 -> "zero"
    |          ^^^^^^ only gives a value
    = note: use the value or remove it, or drop it on purpose with `let _ = ...`
  
  warning[W0007]: this does nothing, since its value is never used
   --> unit-bodies.mori:7:10
    |
  7 |     _ -> n
    |          ^ only gives a value
    = note: use the value or remove it, or drop it on purpose with `let _ = ...`
  
  warning[W0007]: this does nothing, since its value is never used
    --> unit-bodies.mori:10:25
     |
  10 | let quiet: () -> () = { 4 }
     |                         ^ only gives a value
     = note: use the value or remove it, or drop it on purpose with `let _ = ...`
  
  warning[W0007]: this does nothing, since its value is never used
    --> unit-bodies.mori:11:25
     |
  11 | let no_else = if true { 5 }
     |                         ^ only gives a value
     = note: use the value or remove it, or drop it on purpose with `let _ = ...`
  
  true true true true
  1

An assignment or a `var self` call computes the place's indexes, then its value or
arguments, and only then reads the place and stores into it, so a change the value makes
to the same variable is kept (D0075). A `return` in a `var self` method computes its value
before it returns `self`.

  $ cat > place-order.mori <<'MORI'
  > type Queues = { pending: List[Int], done: List[Int] }
  > var q = Queues { pending: [1, 2, 3], done: [] }
  > q.done.append(q.pending.remove(at: 0))
  > q.done = [q.pending.remove(at: 0)]
  > print("#{q.pending} #{q.done}")
  > 
  > type Tally = { total: Int, left: List[Int] }
  > fn Tally.add_ten(var self) -> Int {
  >   self.total += 10
  >   1
  > }
  > var t = Tally { total: 0, left: [5, 6] }
  > t.total += t.left.remove(at: 0)
  > t.total += t.add_ten()
  > print("#{t.total} #{t.left}")
  > 
  > type Board = { order: List[Int], rows: List[List[Int]] }
  > var b = Board { order: [1, 0], rows: [[], []] }
  > b.rows[b.order.remove(at: 0)].append(7)
  > print("#{b.order} #{b.rows}")
  > 
  > type Stack = { items: List[Int] }
  > fn Stack.pop(var self) -> Int {
  >   return self.items.remove(at: 0)
  > }
  > var s = Stack { items: [1, 2] }
  > print("#{s.pop()} #{s.items}")
  > MORI
  $ mori run place-order.mori
  [3] [2]
  16 [6]
  [0] [[], [7]]
  1 [2]

A nonempty separator matches left to right without overlap. Splitting at the empty
string returns scalars, and replacing it leaves the input alone.

  $ cat > pieces.mori <<'MORI'
  > print("#{"aaaaa".split("aa")} #{"aaaaa".replace("aa", with: "b")}")
  > print("#{"|a||".split("|")} #{"".split("|")}")
  > print("#{"🌳森".split("")} #{"🌳森".replace("", with: "x")} #{"".split("")}")
  > MORI
  $ mori run pieces.mori
  ["", "", "a"] bba
  ["", "a", "", ""] [""]
  ["🌳", "森"] 🌳森 []
