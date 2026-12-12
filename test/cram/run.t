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
