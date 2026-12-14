A call is bound by its labels, which are part of a function's identity (D0007). A call
whose labels fit no function gets a fix toward the closest one of the same arity.

  $ cat > labels.mori <<'MORI'
  > fn transfer(_ amount: Int, from source: Int, to target: Int) -> Int { amount }
  > let a = transfer(1, form: 2, to: 3)
  > let b = transfer(1, 2, to: 3)
  > let c = transfer(amount: 1, from: 2, to: 3)
  > let d = transfer(1, 2)
  > MORI
  $ mori check labels.mori
  error[E0048]: no `transfer` takes the labels `(_:form:to:)`
   --> labels.mori:2:21
    |
  2 | let a = transfer(1, form: 2, to: 3)
    |                     ^^^^ expected `from:`
    = note: it is declared as `transfer(_:from:to:)`
    = help: call `transfer(_:from:to:)`
  
  error[E0048]: no `transfer` takes the labels `(_:_:to:)`
   --> labels.mori:3:21
    |
  3 | let b = transfer(1, 2, to: 3)
    |                     ^ expected `from:`
    = note: it is declared as `transfer(_:from:to:)`
    = help: call `transfer(_:from:to:)`
  
  error[E0048]: no `transfer` takes the labels `(amount:from:to:)`
   --> labels.mori:4:18
    |
  4 | let c = transfer(amount: 1, from: 2, to: 3)
    |                  ^^^^^^ expected no label
    = note: it is declared as `transfer(_:from:to:)`
    = help: call `transfer(_:from:to:)`
  
  error[E0048]: no `transfer` takes 2 arguments
   --> labels.mori:5:9
    |
  5 | let d = transfer(1, 2)
    |         ^^^^^^^^
    = note: it is declared as `transfer(_:from:to:)`
  
  [1]
  $ mori check --json labels.mori | grep -E '"replacement"'
              "replacement": "from"
              "replacement": "from: "
              "replacement": ""

A bare name may stand for the label of the same name (D0046), the piped value fills the
first parameter and a trailing block the last (D0025), and constructors and `spawn` take
labels the same way.

  $ cat > fits.mori <<'MORI'
  > type Error = | BadChar(String, at: Int)
  > actor Counter(start: Int) {
  >   state count: Int = start
  > }
  > fn put(_ key: String, value: String) {}
  > fn run(times times: Int, _ body: () -> ()) {}
  > let value = "v"
  > put("k", value)
  > "k" |> put(value: "v")
  > run(times: 2) { put("k", value) }
  > let e = BadChar("x", at: 3)
  > let c = spawn Counter(start: 0)
  > let start = 1
  > let d = spawn Counter(start)
  > let f = BadChar("x", 3)
  > MORI
  $ mori check fits.mori
  error[E0048]: no `BadChar` takes the labels `(_:_:)`
    --> fits.mori:15:22
     |
  15 | let f = BadChar("x", 3)
     |                      ^ expected `at:`
     = note: it is declared as `BadChar(_:at:)`
     = help: call `BadChar(_:at:)`
  
  [1]

A bare name that fits two functions is ambiguous; the fix writes its label.

  $ cat > ambiguous.mori <<'MORI'
  > fn put(_ key: String, value: String) {}
  > fn put(_ key: String, _ text: String) {}
  > let value = "v"
  > put("k", value)
  > MORI
  $ mori check ambiguous.mori
  error[E0049]: this call could mean `put(_:value:)` or `put(_:_:)`
   --> ambiguous.mori:4:1
    |
  4 | put("k", value)
    | ^^^
    = note: an argument named like a label may stand for it (D0046), so the call fits both
    = help: call `put(_:value:)`
  
  [1]

A record literal sets its type's fields, and an actor's `State` has one per `state`
(D0053).

  $ cat > fields.mori <<'MORI'
  > type Size = { width: Int, height: Int }
  > let s = Size { width: 3, heigth: 4 }
  > actor Light {
  >   state color: String = "red"
  >   on upgrade(from old: Size) -> State {
  >     State { colour: "red" }
  >   }
  > }
  > MORI
  $ mori check fields.mori
  error[E0050]: `Size` has no field `heigth`
   --> fields.mori:2:26
    |
  2 | let s = Size { width: 3, heigth: 4 }
    |                          ^^^^^^ did you mean `height`?
    = note: its fields are `width`, `height`
    = help: use `height`
  
  error[E0050]: `State` has no field `colour`
   --> fields.mori:6:13
    |
  6 |     State { colour: "red" }
    |             ^^^^^^ did you mean `color`?
    = note: its fields are `color`
    = help: use `color`
  
  [1]

An argument named like its label stands for it (D0046), but not where the label is all
that tells one function from another taking as many arguments: renaming the variable
would call the other one (D0080). The same holds for methods.

  $ cat > deciding.mori <<'MORI'
  > fn insert(_ x: Int, at index: Int) -> String { "at" }
  > fn insert(_ x: Int, after index: Int) -> String { "after" }
  > fn only(_ x: Int, at index: Int) -> Int { x * index }
  > 
  > let at = 1
  > print("#{insert(0, at)} #{insert(0, at: at)} #{only(2, at)}")
  > MORI
  $ mori check deciding.mori
  error[E0102]: write `at:` here, since the label chooses which function is called
   --> deciding.mori:6:20
    |
  6 | print("#{insert(0, at)} #{insert(0, at: at)} #{only(2, at)}")
    |                    ^^ the name `at` stands for the label `at:`
    = note: `insert(_:after:)` takes as many arguments, so renaming `at` would call it instead (D0080)
    = help: write `at:`
  
  [1]
  $ mori check --json deciding.mori | grep -o '"replacement": "[^"]*"'
  "replacement": "at: "

  $ cat > rows.mori <<'MORI'
  > type Row = { cells: List[Int] }
  > 
  > fn Row.put(self, _ x: Int, at index: Int) -> Row { self }
  > fn Row.put(self, _ x: Int, after index: Int) -> Row { self }
  > 
  > let at = 1
  > print("#{Row { cells: [] }.put(0, at).cells}")
  > MORI
  $ mori check rows.mori
  error[E0102]: write `at:` here, since the label chooses which function is called
   --> rows.mori:7:35
    |
  7 | print("#{Row { cells: [] }.put(0, at).cells}")
    |                                   ^^ the name `at` stands for the label `at:`
    = note: `put(_:after:)` takes as many arguments, so renaming `at` would call it instead (D0080)
    = help: write `at:`
  
  [1]
