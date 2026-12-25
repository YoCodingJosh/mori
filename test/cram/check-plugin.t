`mori check --plugin` checks a file as `Mori.eval` checks code (D0085): as a script whose
`env` holds only the capabilities `--grant` names, which imports no project module and,
with `--returns`, must end with a value of that type.

A capability that was not granted is E0103, found while checking, and the note says what the
plugin's `env` holds. `print` and `stdin` come with `Stdio`.

  $ cat > reach.mori <<'MORI'
  > let notes = env.dir.read("notes.txt")
  > let now = env.clock.now()
  > "read #{notes}"
  > MORI
  $ mori check --plugin reach.mori
  error[E0103]: `env.dir` was not granted to this plugin
   --> reach.mori:1:17
    |
  1 | let notes = env.dir.read("notes.txt")
    |                 ^^^
    = note: it was granted nothing
  
  error[E0103]: `env.clock` was not granted to this plugin
   --> reach.mori:2:15
    |
  2 | let now = env.clock.now()
    |               ^^^^^
    = note: it was granted nothing
  
  [1]
  $ mori check --plugin --grant Stdio --grant Dir reach.mori
  error[E0103]: `env.clock` was not granted to this plugin
   --> reach.mori:2:15
    |
  2 | let now = env.clock.now()
    |               ^^^^^
    = note: its `env` holds `stdio`, `dir`
  
  [1]
  $ mori check --grant Dir --grant Clock --returns String reach.mori
  $ printf 'print(stdin.lines()[0])\n' > echo.mori
  $ mori check --plugin echo.mori
  error[E0103]: `print` was not granted to this plugin
   --> echo.mori:1:1
    |
  1 | print(stdin.lines()[0])
    | ^^^^^
    = note: a plugin has `print` and `stdin` when it is granted `Stdio`
  
  error[E0103]: `stdin` was not granted to this plugin
   --> echo.mori:1:7
    |
  1 | print(stdin.lines()[0])
    |       ^^^^^
    = note: a plugin has `print` and `stdin` when it is granted `Stdio`
  
  [1]
  $ mori check --plugin --grant Stdio echo.mori

A plugin whose last statement has another type than `--returns` asks is E0104. A statement
that is not an expression gives `()`, and so does a file with no statements. An integer
literal is quoted as the `Int` it becomes.

  $ printf '6 * 7\n' > answer.mori
  $ mori check --plugin --returns String answer.mori
  error[E0104]: the plugin must end with a `String`, not an `Int`
   --> answer.mori:1:1
    |
  1 | 6 * 7
    | ^^^^^
  
  [1]
  $ mori check --plugin --returns Int64 answer.mori
  $ mori check --plugin --returns 'Option[Int]' answer.mori
  error[E0104]: the plugin must end with an `Int?`, not an `Int`
   --> answer.mori:1:1
    |
  1 | 6 * 7
    | ^^^^^
  
  [1]
  $ printf 'let total = 6 * 7\n' > ends.mori
  $ mori check --plugin --returns 'List[json.Value]' ends.mori
  error[E0104]: the plugin must end with a `List[json.Value]`, not `()`
   --> ends.mori:1:1
    |
  1 | let total = 6 * 7
    | ^^^^^^^^^^^^^^^^^
    = note: it ends with a `let`, which gives `()`; its value is its last expression
  
  [1]
  $ printf '// nothing here\n' > empty.mori
  $ mori check --plugin --returns String empty.mori
  error[E0104]: the plugin must end with a `String`, not `()`
   --> empty.mori:2:1
    |
  2 | 
    | ^
    = note: it has no statements, so its value is `()`; its value is its last expression
  
  [1]

A plugin's value is its last expression, so it cannot `return` one (D0088). The fix removes
the `return`.

  $ printf 'let parts = ["a", "b"]\nreturn parts.join(",")\n' > returns.mori
  $ mori check --plugin --returns String returns.mori
  error[E0106]: `return` is not inside a function or block
   --> returns.mori:2:1
    |
  2 | return parts.join(",")
    | ^^^^^^^^^^^^^^^^^^^^^^
    = note: `return` leaves the nearest function or block, and a script's statements and a test's are in neither (D0088)
    = note: a plugin's value is its last expression
    = help: remove `return`, so the value ends the script
  
  [1]

A written `Regex` leaves its captures untracked, but it is still a `Regex`, never the
`String` asked for.

  $ printf 'let r: Regex = /abc/\nr\n' > pattern.mori
  $ mori check --plugin --returns String pattern.mori
  error[E0104]: the plugin must end with a `String`, not a `Regex`
   --> pattern.mori:2:1
    |
  2 | r
    | ^
  
  [1]
  $ mori check --plugin --returns Regex pattern.mori

A plugin imports standard modules only, since it reads no file it was not granted.

  $ printf 'import lib/secrets\n"x"\n' > imports.mori
  $ mkdir lib && printf 'pub const key = "k"\n' > lib/secrets.mori
  $ mori check --plugin --returns String imports.mori
  error[E0043]: there is no module `lib/secrets`
   --> imports.mori:1:8
    |
  1 | import lib/secrets
    |        ^^^^^^^^^^^
    = note: code that `Mori.eval` runs imports only `std/` modules, since it reads no file
  
  [1]

`--returns` reads its type as a program that imports every standard module would, and stops
at a type it cannot read.

  $ mori check --plugin --returns Config answer.mori
  mori check: --returns Config: unknown type `Config`
  [1]

`--returns` refuses a type `Mori.eval` cannot give, a function or a type that holds one
(E0105).

  $ mori check --plugin --returns '(Int) -> Int' answer.mori
  mori check: --returns (Int) -> Int: `Mori.eval` cannot give `(Int) -> Int`, which is a function
  [1]
  $ mori check --plugin --returns 'List[(String, () -> Int)]' answer.mori
  mori check: --returns List[(String, () -> Int)]: `Mori.eval` cannot give `List[(String, () -> Int)]`, which holds a function
  [1]
