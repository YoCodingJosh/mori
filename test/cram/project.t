A `mori.toml` marks a project (D0147), and `mori new` makes one.

  $ mori new forest
  made forest; `cd forest`, then `mori run`
  $ cd forest
  $ find . -type f | sort
  ./.gitignore
  ./mori.toml
  ./src/main.mori
  $ cat mori.toml .gitignore
  [package]
  name = "forest"
  version = "0.1.0"
  /forest
  $ mori check
  $ mori fmt --check
  $ mori run
  Hello, forest!
  $ mori test
  src/main.mori
  test "a greeting names who it is for" ... ok
  1 passed, 0 failed
  $ mori build
  $ ./forest
  Hello, forest!

A name is one that an import could start with, and nothing already there is written over.

  $ mori new Tree-House
  mori new: `Tree-House` cannot name a package: a package's name starts with a lowercase letter, has only lowercase letters, digits and `_`, and is no keyword; try `mori new tree_house`
  [1]
  $ mori new match
  mori new: `match` cannot name a package: a package's name starts with a lowercase letter, has only lowercase letters, digits and `_`, and is no keyword
  [1]
  $ mori new std
  mori new: `std` cannot name a package: a package's name starts with a lowercase letter, has only lowercase letters, digits and `_`, and is no keyword
  [1]
  $ mori new src
  mori new: `src` is the directory a project's code is in, so its binary cannot have that name
  [1]
  $ mori new saved_already && mori new saved_already
  made saved_already; `cd saved_already`, then `mori run`
  mori new: saved_already is already here
  [1]
  $ rm -r saved_already

Every file reads its imports from `src/`, wherever it is and wherever the command runs.

  $ mkdir -p src/lib/deep demo
  $ cat > src/lib/b.mori <<'MORI'
  > module B
  > 
  > pub fn two() -> Int { 2 }
  > MORI
  $ cat > src/lib/a.mori <<'MORI'
  > module A
  > 
  > import lib/b
  > 
  > pub fn four() -> Int { b.two() + b.two() }
  > MORI
  $ cat > src/lib/deep/lone.mori <<'MORI'
  > module Lone
  > 
  > import lib/a
  > 
  > test "five" { assert a.four() + 1 == 5 }
  > MORI
  $ cat > demo/a.mori <<'MORI'
  > import lib/a
  > print("#{a.four()}")
  > MORI
  $ mori check src/lib/a.mori
  $ mori check $PWD/src/lib/a.mori
  $ mori run demo/a.mori
  4
  $ mori test
  src/lib/deep/lone.mori
  test "five" ... ok
  1 passed, 0 failed
  src/main.mori
  test "a greeting names who it is for" ... ok
  1 passed, 0 failed
  $ cd src/lib
  $ mori check a.mori
  $ mori run
  Hello, forest!
  $ mori test deep/lone.mori
  test "five" ... ok
  1 passed, 0 failed
  $ mori query callers two
  a.mori:5:26: in `four`
  a.mori:5:36: in `four`
  $ cd ../..

Without a file, `check` finds a mistake in any module, and says it once.

  $ cp src/lib/b.mori saved
  $ cat > src/lib/b.mori <<'MORI'
  > module B
  > 
  > pub fn two() -> Int { "2" }
  > MORI
  $ cat > src/lib/c.mori <<'MORI'
  > module C
  > 
  > import lib/b
  > 
  > pub fn six() -> Int { b.two() * 3 }
  > MORI
  $ mori check
  error[E0057]: expected `Int`, found `String`
   --> src/lib/b.mori:3:23
    |
  3 | pub fn two() -> Int { "2" }
    |                       ^^^ expected `Int`
  
  [1]
  $ rm src/lib/c.mori

A cycle through the program itself is one, since it is a module like the others.

  $ cat > src/lib/b.mori <<'MORI'
  > module B
  > 
  > import lib/a
  > 
  > pub fn two() -> Int { a.four() }
  > MORI
  $ mori check src/lib/a.mori
  error[E0046]: importing `lib/a` here makes a cycle
   --> src/lib/b.mori:3:8
    |
  3 | import lib/a
    |        ^^^^^
    = note: `lib/a` imports `lib/b` imports `lib/a`
    = note: move what the modules share into a module that neither imports
  
  [1]
  $ mv saved src/lib/b.mori

Words after `mori run` that are no `.mori` file are for the project's program.

  $ mv src/main.mori first
  $ cat > src/main.mori <<'MORI'
  > module Main
  > 
  > pub fn main(env: Env) -> Result[(), String] {
  >   env.stdio.print(env.args.join(", "))
  >   Ok(())
  > }
  > MORI
  $ mori run fern moss
  fern, moss
  $ mori run -- --tall
  --tall
  $ mori run src/main.mori ivy
  ivy
  $ rm src/main.mori
  $ mori run
  mori run: this project has no src/main.mori to run
  [1]
  $ mori build
  mori build: this project has no src/main.mori to build
  [1]
  $ mv first src/main.mori

A directory in the binary's way is left alone.

  $ (cd .. && mkdir work && cd work && cp -r ../forest/mori.toml ../forest/src . && mkdir forest && mori build)
  mori build: forest is a directory; name the binary with -o
  [1]

Nor does the binary replace a source, the program's or a module's, however its path is written.

  $ cat > uses_a.mori <<'MORI'
  > import lib/a
  > 
  > print("#{a.four()}")
  > MORI
  $ ln -s src/lib/a.mori alias
  $ cp -r src saved-src
  $ cp uses_a.mori saved-uses
  $ mori build uses_a.mori -o uses_a.mori
  mori build: the binary would replace uses_a.mori; name it with -o
  [1]
  $ mori build uses_a.mori -o ./uses_a.mori
  mori build: the binary would replace uses_a.mori; name it with -o
  [1]
  $ mori build ./uses_a.mori -o "$PWD/uses_a.mori"
  mori build: the binary would replace ./uses_a.mori; name it with -o
  [1]
  $ mori build uses_a.mori -o src/../src/lib/a.mori
  mori build: the binary would replace src/lib/a.mori; name it with -o
  [1]
  $ mori build uses_a.mori -o alias
  mori build: the binary would replace src/lib/a.mori; name it with -o
  [1]
  $ mori build -o ./src/main.mori
  mori build: the binary would replace src/main.mori; name it with -o
  [1]
  $ diff -r src saved-src && diff uses_a.mori saved-uses

A build that fails to link leaves the binary that was there, and nothing beside it.

  $ mori build uses_a.mori -o four && ./four
  4
  $ cat > missing.mori <<'MORI'
  > extern "C" {
  >   fn mori_test_no_such_function() -> Int32
  > }
  > 
  > print("#{unsafe { mori_test_no_such_function() }}")
  > MORI
  $ mv mori.toml kept.toml
  $ mori build missing.mori -o four > failed.txt 2>&1
  [1]
  $ mv kept.toml mori.toml
  $ grep -c "failed with status" failed.txt
  1
  $ ./four
  4
  $ ls -A | grep mori-build
  [1]
  $ rm -r alias saved-src saved-uses uses_a.mori missing.mori failed.txt four

Mistakes in `mori.toml` are reported by the commands that read it, not by those given a file.

  $ cp mori.toml saved.toml
  $ cat > mori.toml <<'TOML'
  > edition = "1"
  > [package]
  > name = "Tree-House" # the name
  > versoin = "1.0"
  > [dependencies]
  > shapes = { git = "https://example.com/shapes" }
  > TOML
  $ mori check
  error[E0123]: `edition` is in no table
   --> mori.toml:1:1
    |
  1 | edition = "1"
    | ^^^^^^^
    = note: what describes the package goes after a `[package]` line
  
  error[E0123]: `Tree-House` cannot name a package
   --> mori.toml:3:8
    |
  3 | name = "Tree-House" # the name
    |        ^^^^^^^^^^^^
    = note: a package's name starts with a lowercase letter, has only lowercase letters, digits and `_`, and is no keyword
    = help: name it `tree_house`
  
  error[E0123]: `mori.toml` has no key `versoin`
   --> mori.toml:4:1
    |
  4 | versoin = "1.0"
    | ^^^^^^^ did you mean `version`?
    = note: it may have `name`, `version` and `uses`
    = help: use `version`
  
  error[E0123]: this package has no `version`
   --> mori.toml:6:10
    |
  6 | shapes = { git = "https://example.com/shapes" }
    |          ^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^^
  
  [1]
  $ mori check src/main.mori
  $ cat > mori.toml <<'TOML'
  > [package]
  > name = ["forest"]
  > version = "1.02.0"
  > TOML
  $ mori test
  error[E0123]: `name` should be a string
   --> mori.toml:2:8
    |
  2 | name = ["forest"]
    |        ^^^^^^^^^^
  
  error[E0123]: `1.02.0` is not a version
   --> mori.toml:3:11
    |
  3 | version = "1.02.0"
    |           ^^^^^^^^
    = note: a version is three numbers, as `1.2.0`
  
  [1]
  $ printf '[package]\nname = "forest"\n' > mori.toml
  $ mori run
  error[E0123]: `[package]` has no `version`
   --> mori.toml:1:2
    |
  1 | [package]
    |  ^^^^^^^
  
  [1]
  $ : > mori.toml
  $ mori build
  error[E0123]: `mori.toml` has no `[package]` table
   --> mori.toml:1:1
    |
  1 | 
    | ^
  
  [1]
  $ cat > mori.toml <<'TOML'
  > [package]
  > name = forest
  > name = "forest
  > version = "0.1.0" "0.2.0"
  > a.b = "c"
  > d = "\q"
  > e = "\u12"
  > f = ["g" "h"]
  > g
  > [package
  > [package]
  > name = "\u66f8\U0001F332"
  > name = 'forest'
  > TOML
  $ mori fmt --check
  error[E0122]: `forest` is not a string
   --> mori.toml:2:8
    |
  2 | name = forest
    |        ^^^^^^
    = note: a value in `mori.toml` is a string, a list or a table
    = help: put it in quotes
  
  error[E0122]: this string is never closed
   --> mori.toml:3:8
    |
  3 | name = "forest
    |        ^^^^^^^
  
  error[E0122]: expected the end of the line, found `"`
   --> mori.toml:4:19
    |
  4 | version = "0.1.0" "0.2.0"
    |                   ^
  
  error[E0122]: `mori.toml` has no dotted keys; use a `[table]`
   --> mori.toml:5:1
    |
  5 | a.b = "c"
    | ^^
  
  error[E0122]: unknown escape in a string
   --> mori.toml:6:6
    |
  6 | d = "\q"
    |      ^^
  
  error[E0122]: expected 4 hex digits of a character
   --> mori.toml:7:6
    |
  7 | e = "\u12"
    |      ^^
  
  error[E0122]: expected `,` or `]`, found `"`
   --> mori.toml:8:10
    |
  8 | f = ["g" "h"]
    |          ^
  
  error[E0122]: expected `=` after `g`, found the end of the line
   --> mori.toml:9:2
    |
  9 | g
    |  ^
  
  error[E0122]: expected `]` after `package`, found the end of the line
    --> mori.toml:10:9
     |
  10 | [package
     |         ^
  
  error[E0122]: `[package]` is given twice
    --> mori.toml:11:2
     |
   1 | [package]
     |  ------- first given here
  11 | [package]
     |  ^^^^^^^
  
  error[E0122]: `name` is given twice
    --> mori.toml:13:1
     |
  12 | name = "\u66f8\U0001F332"
     | ---- first given here
  13 | name = 'forest'
     | ^^^^
  
  [1]
  $ mv saved.toml mori.toml

A project needs code, and without a project a command needs a file.

  $ rm -r src
  $ mori check
  mori check: src has no `.mori` files
  [1]
  $ cd ..
  $ mori check
  mori check: give one or more files, or run it in a project, which has a `mori.toml`
  [1]
  $ mori run
  mori run: give the program to run, or run it in a project, which has a `mori.toml`
  [1]
  $ mori build
  mori build: give the program to build, or run it in a project, which has a `mori.toml`
  [1]
  $ mori test
  mori test: give one or more files, or run it in a project, which has a `mori.toml`
  [1]
