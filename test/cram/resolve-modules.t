Imports resolve against the embedded standard library and the program's source root,
which is the checked file's directory (D0037).

  $ mkdir lib
  $ cat > lib/money.mori <<'MORI'
  > module Money
  > 
  > pub opaque type Money = Int
  > 
  > pub fn Money.cents(_ n: Int) -> Money { Money(n) }
  > fn round(_ n: Int) -> Int { n }
  > MORI

An unknown module gets the closest standard module, and a module named without its
import gets the import.

  $ cat > modules.mori <<'MORI'
  > import std/jsn
  > import lib/mony
  > let value = json.parse("1")
  > MORI
  $ mori check modules.mori
  error[E0043]: there is no module `std/jsn`
   --> modules.mori:1:8
    |
  1 | import std/jsn
    |        ^^^^^^^ did you mean `std/json`?
    = help: import `std/json`
  
  error[E0043]: there is no module `lib/mony`
   --> modules.mori:2:8
    |
  2 | import lib/mony
    |        ^^^^^^^^
    = note: looked for lib/mony.mori
  
  error[E0043]: `json` is not imported
   --> modules.mori:3:13
    |
  3 | let value = json.parse("1")
    |             ^^^^ `std/json` is a standard module
    = help: add `import std/json`
  
  [1]

A name the module does not have gets the closest one it does, and so does a function a
type's namespace does not have. Only `pub` names reach other modules, and an opaque
type's constructor works only in its own (D0023).

  $ cat > members.mori <<'MORI'
  > import std/http.{Reqest, Response}
  > import lib/money.{Money, round}
  > let reply = Response.txt("ok")
  > let price = Money(5)
  > let fine = Money.cents(5)
  > MORI
  $ mori check members.mori
  error[E0044]: `std/http` has no `Reqest`
   --> members.mori:1:18
    |
  1 | import std/http.{Reqest, Response}
    |                  ^^^^^^ did you mean `Request`?
    = help: import `Request`
  
  error[E0045]: `round` is private to `lib/money`
   --> members.mori:2:26
    |
  2 | import lib/money.{Money, round}
    |                          ^^^^^
    = note: only `pub` names can be used outside `lib/money`
  
  error[E0044]: `Response` has no function or constant `txt`
   --> members.mori:3:22
    |
  3 | let reply = Response.txt("ok")
    |                      ^^^ did you mean `text`?
    = help: use `text`
  
  error[E0051]: `Money` is opaque outside `lib/money`
   --> members.mori:4:13
    |
  4 | let price = Money(5)
    |             ^^^^^
    = note: only `lib/money` can build or take apart a `Money`; use the functions it provides
  
  [1]

An import cannot bring in a name the module defines or another import brings in (D0061).

  $ cat > clash.mori <<'MORI'
  > import std/http.{Response}
  > import std/json
  > type Response = { body: String }
  > fn json() {}
  > MORI
  $ mori check clash.mori
  error[E0047]: this module defines `Response` too
   --> clash.mori:1:18
    |
  1 | import std/http.{Response}
    |                  ^^^^^^^^
  3 | type Response = { body: String }
    |      -------- first defined here
    = note: name it through its module instead, or rename one of them
  
  error[E0047]: this module defines `json` too
   --> clash.mori:2:8
    |
  2 | import std/json
    |        ^^^^^^^^
  4 | fn json() {}
    |    ---- first defined here
    = note: name it through its module instead, or rename one of them
  
  [1]

Imports cannot form a cycle.

  $ cat > lib/a.mori <<'MORI'
  > module A
  > import lib/b
  > MORI
  $ cat > lib/b.mori <<'MORI'
  > module B
  > import lib/a
  > MORI
  $ cat > cycle.mori <<'MORI'
  > import lib/a
  > MORI
  $ mori check cycle.mori
  error[E0046]: importing `lib/a` here makes a cycle
   --> lib/b.mori:2:8
    |
  2 | import lib/a
    |        ^^^^^
    = note: `lib/a` imports `lib/b` imports `lib/a`
    = note: move what the modules share into a module that neither imports
  
  [1]

An imported module's header names it after its file, and a file without one is a script,
which cannot be imported. The fixes edit the imported file.

  $ cat > lib/inflect.mori <<'MORI'
  > module Inflection
  > MORI
  $ cat > lib/plain.mori <<'MORI'
  > pub fn f() {}
  > MORI
  $ cat > headers.mori <<'MORI'
  > import lib/inflect
  > import lib/plain
  > MORI
  $ mori check headers.mori
  error[E0056]: `lib/plain.mori` has no `module` header, so it cannot be imported
   --> headers.mori:2:8
    |
  2 | import lib/plain
    |        ^^^^^^^^^
    = note: a file without a header is a script, and only a module can be imported
    = help: add `module Plain`
  
  error[E0056]: the module in `lib/inflect.mori` is named `Inflection`
   --> lib/inflect.mori:1:8
    |
  1 | module Inflection
    |        ^^^^^^^^^^ expected `Inflect`
    = note: a module's header names it after its file, in UpperCamelCase
    = help: name it `Inflect`
  
  [1]
  $ mori check --json headers.mori | grep -E '"(title|replacement)"'
      "title": "module header that does not match its file",
          "title": "add `module Plain`",
              "replacement": "module Plain\n\n"
      "title": "module header that does not match its file",
          "title": "name it `Inflect`",
              "replacement": "Inflect"

The file a program runs from is held to the same rule, so importing it later changes
nothing. Without a header it is a script, which is fine.

  $ cat > bank-transfer.mori <<'MORI'
  > module Bank
  > MORI
  $ mori check bank-transfer.mori
  error[E0056]: the module in `bank-transfer.mori` is named `Bank`
   --> bank-transfer.mori:1:8
    |
  1 | module Bank
    |        ^^^^ expected `BankTransfer`
    = note: a module's header names it after its file, in UpperCamelCase
    = help: name it `BankTransfer`
  
  [1]
  $ printf 'let x = 1\n' > loose-script.mori
  $ mori check loose-script.mori

`fn T.name` is for the module's own types, and `extend` for another module's (D0013).
An extension cannot add a method its type already has (D0038).

  $ cat > owners.mori <<'MORI'
  > import lib/money.{Money}
  > type Point = { x: Int, y: Int }
  > fn String.shout(self) -> String { self }
  > extend Point {
  >   fn norm(self) -> Int { 0 }
  > }
  > extend Money {
  >   fn cents(_ n: Int) -> Money { Money.cents(n) }
  > }
  > MORI
  $ mori check owners.mori
  error[E0055]: `String` is defined in `std/prelude`, not this module
   --> owners.mori:3:4
    |
  3 | fn String.shout(self) -> String { self }
    |    ^^^^^^
    = note: `fn String.name` is only for the module's own types; add methods to another module's type with `extend String { ... }`
    = help: move it into `extend String`
  
  error[E0055]: `Point` is defined in this module
   --> owners.mori:4:8
    |
  4 | extend Point {
    |        ^^^^^
    = note: `extend` is for another module's type; write this module's methods as `fn Point.name(self, ...)`
    = help: write them as `fn Point.name`
  
  error[E0047]: `Money` already has `Money.cents(_:)`
   --> owners.mori:8:6
    |
  8 |   fn cents(_ n: Int) -> Money { Money.cents(n) }
    |      ^^^^^
    = note: an extension adds methods a type does not have
  
  [1]

Overloads are functions of their own that share a name (D0007), so an import of the name brings
in each. Another module's function of that name still clashes.

  $ mkdir -p over/lib
  $ cat > over/lib/pad.mori <<'MORI'
  > module Pad
  > 
  > pub fn pad(_ text: String) -> String { pad(text, with: " ") }
  > pub fn pad(_ text: String, with fill: String) -> String { "#{fill}#{text}" }
  > MORI
  $ cat > over/lib/other.mori <<'MORI'
  > module Other
  > 
  > pub fn pad(_ n: Int) -> Int { n }
  > MORI
  $ cat > over/main.mori <<'MORI'
  > import lib/pad.{pad}
  > 
  > print(pad("a"))
  > print(pad("a", with: "-"))
  > MORI
  $ mori run over/main.mori
   a
  -a
  $ { head -1 over/main.mori; echo 'import lib/other.{pad}'; tail -n +2 over/main.mori; } > over/both.mori
  $ mv over/both.mori over/main.mori
  $ mori check over/main.mori
  error[E0047]: `pad` is already imported from `lib/pad`
   --> over/main.mori:2:19
    |
  2 | import lib/other.{pad}
    |                   ^^^
    = note: name it through its module instead, or rename one of them
  
  [1]
