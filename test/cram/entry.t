A module program starts at `pub fn main(env: Env) -> Result[(), E]` (D0027). The runtime
calls `main`, so its shape is checked where it is declared (E0121) rather than where it is
called.

  $ cat > hello.mori <<'MORI'
  > module Hello
  > 
  > pub fn main(env: Env) {
  >   env.stdio.print("hello")
  > }
  > MORI
  $ mori check hello.mori
  error[E0121]: a program's `main` must be `pub fn main(env: Env) -> Result[(), E]`
   --> hello.mori:3:8
    |
  3 | pub fn main(env: Env) {
    |        ^^^^ this one returns `()`
    = note: the runtime gives `main` the root capabilities, and an `Err` from it is shown and ends the program with status 1 (D0027)
    = help: give `main` the signature a program starts with
  
  [1]
  $ mori run hello.mori
  error[E0121]: a program's `main` must be `pub fn main(env: Env) -> Result[(), E]`
   --> hello.mori:3:8
    |
  3 | pub fn main(env: Env) {
    |        ^^^^ this one returns `()`
    = note: the runtime gives `main` the root capabilities, and an `Err` from it is shown and ends the program with status 1 (D0027)
    = help: give `main` the signature a program starts with
  
  [1]
  $ mori build hello.mori
  error[E0121]: a program's `main` must be `pub fn main(env: Env) -> Result[(), E]`
   --> hello.mori:3:8
    |
  3 | pub fn main(env: Env) {
    |        ^^^^ this one returns `()`
    = note: the runtime gives `main` the root capabilities, and an `Err` from it is shown and ends the program with status 1 (D0027)
    = help: give `main` the signature a program starts with
  
  [1]

A `main` that takes nothing gets the parameter too, in one fix.

  $ cat > empty.mori <<'MORI'
  > module Empty
  > 
  > pub fn main() {}
  > MORI
  $ mori check empty.mori
  error[E0121]: a program's `main` must be `pub fn main(env: Env) -> Result[(), E]`
   --> empty.mori:3:8
    |
  3 | pub fn main() {}
    |        ^^^^ this one takes no parameters and returns `()`
    = note: the runtime gives `main` the root capabilities, and an `Err` from it is shown and ends the program with status 1 (D0027)
    = help: give `main` the signature a program starts with
  
  [1]

There is no clear edit for one that gives something back, that takes something else, that is
generic, or that is no function.

  $ cat > count.mori <<'MORI'
  > module Count
  > 
  > pub fn main(env: Env, name: String) -> Int { name.length() }
  > MORI
  $ mori check count.mori
  error[E0121]: a program's `main` must be `pub fn main(env: Env) -> Result[(), E]`
   --> count.mori:3:8
    |
  3 | pub fn main(env: Env, name: String) -> Int { name.length() }
    |        ^^^^ this one takes 2 parameters and returns `Int`
    = note: the runtime gives `main` the root capabilities, and an `Err` from it is shown and ends the program with status 1 (D0027)
  
  [1]
  $ cat > generic.mori <<'MORI'
  > module Generic
  > 
  > pub fn main[E: Show](env: Env) -> Result[(), E] { Ok(()) }
  > MORI
  $ mori check generic.mori
  error[E0121]: a program's `main` must be `pub fn main(env: Env) -> Result[(), E]`
   --> generic.mori:3:8
    |
  3 | pub fn main[E: Show](env: Env) -> Result[(), E] { Ok(()) }
    |        ^^^^ this one is generic
    = note: the runtime gives `main` the root capabilities, and an `Err` from it is shown and ends the program with status 1 (D0027)
  
  [1]
  $ cat > constant.mori <<'MORI'
  > module Constant
  > 
  > pub const main: Int = 3
  > MORI
  $ mori check constant.mori
  error[E0121]: a program's `main` must be `pub fn main(env: Env) -> Result[(), E]`
   --> constant.mori:3:11
    |
  3 | pub const main: Int = 3
    |           ^^^^ this one is not a function
    = note: the runtime gives `main` the root capabilities, and an `Err` from it is shown and ends the program with status 1 (D0027)
  
  [1]

A program starts at one `main`, not at an overload.

  $ cat > two.mori <<'MORI'
  > module Two
  > 
  > pub fn main(env: Env) -> Result[(), String] { Ok(()) }
  > pub fn main(env: Env, name: String) -> Result[(), String] { Err(name) }
  > MORI
  $ mori check two.mori
  error[E0121]: a program's `main` must be `pub fn main(env: Env) -> Result[(), E]`
   --> two.mori:4:8
    |
  4 | pub fn main(env: Env, name: String) -> Result[(), String] { Err(name) }
    |        ^^^^ this one is another `main`
    = note: the runtime gives `main` the root capabilities, and an `Err` from it is shown and ends the program with status 1 (D0027)
  
  [1]

The runtime shows an `Err`, so the error must have `Show`.

  $ cat > unshown.mori <<'MORI'
  > module Unshown
  > 
  > type Failure = { code: Int }
  > pub fn main(env: Env) -> Result[(), Failure] { Err(Failure { code: 3 }) }
  > MORI
  $ mori check unshown.mori
  error[E0075]: `Failure` does not implement `Show`
   --> unshown.mori:4:26
    |
  4 | pub fn main(env: Env) -> Result[(), Failure] { Err(Failure { code: 3 }) }
    |                          ^^^^^^^^^^^^^^^^^^^ the runtime shows the error `main` returns
    = help: derive `Show`
  
  [1]

A script may have a function named `main`, and so may a module that a program imports: neither
starts there.

  $ mkdir lib
  $ cat > lib/tool.mori <<'MORI'
  > module Tool
  > 
  > pub fn main(times: Int) -> Int { times * 2 }
  > MORI
  $ cat > script.mori <<'MORI'
  > import lib/tool
  > fn main() -> Int { 21 }
  > print("#{tool.main(main())}")
  > MORI
  $ mori run script.mori
  42
