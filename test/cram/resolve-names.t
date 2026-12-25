Name resolution (M5) binds every name to its definition. `mori check` reports a name
bound nowhere in sight, with the closest name in scope as a fix. Mori has no `null`.

  $ cat > names.mori <<'MORI'
  > fn area(radius: Float) -> Float {
  >   pi * raduis ** 2
  > }
  > let missing = null
  > MORI
  $ mori check names.mori
  error[E0041]: unknown name `raduis`
   --> names.mori:2:8
    |
  2 |   pi * raduis ** 2
    |        ^^^^^^ did you mean `radius`?
    = help: use `radius`
  
  error[E0041]: unknown name `null`
   --> names.mori:4:15
    |
  4 | let missing = null
    |               ^^^^ Mori has no null
    = note: a value that may be absent has type `T?`, and its absence is `None`
    = help: use `None`
  
  [1]

A function sees items, never a script's top-level bindings (D0012), and only a script's
statements see `env`, `print` and `stdin` (D0060). Each note says why.

  $ cat > script.mori <<'MORI'
  > let width = 60
  > print("ok")
  > fn banner(title: String) -> String {
  >   print(title)
  >   title.pad(width)
  > }
  > MORI
  $ mori check script.mori
  error[E0041]: unknown name `print`
   --> script.mori:4:3
    |
  4 |   print(title)
    |   ^^^^^
    = note: `env`, `print` and `stdin` belong to a script's top-level statements (D0060); pass a function the capability it needs, such as `env.stdio`
  
  error[E0041]: unknown name `width`
   --> script.mori:5:13
    |
  5 |   title.pad(width)
    |             ^^^^^
    = note: `width` is bound by the script's statements, which functions do not see (D0012); declare it with `const` for functions to see it
  
  [1]

A type is looked up among types, and `Self` exists only in a protocol, impl or derive
(D0044). `spawn` takes an actor.

  $ cat > types.mori <<'MORI'
  > type Size = { width: Int, height: Int }
  > fn greet(name: Strng) -> Self { name }
  > let s = spawn Size(width: 1, height: 2)
  > MORI
  $ mori check types.mori
  error[E0042]: unknown type `Strng`
   --> types.mori:2:16
    |
  2 | fn greet(name: Strng) -> Self { name }
    |                ^^^^^ did you mean `String`?
    = help: use `String`
  
  error[E0042]: unknown type `Self`
   --> types.mori:2:26
    |
  2 | fn greet(name: Strng) -> Self { name }
    |                          ^^^^
    = note: `Self` names the type that a protocol, `impl`, `derive` or `extend` block is about (D0044)
  
  error[E0042]: `Size` is a type, not an actor
   --> types.mori:3:15
    |
  3 | let s = spawn Size(width: 1, height: 2)
    |               ^^^^
    = note: `spawn` starts an actor (D0041)
  
  [1]

`self` belongs to methods (D0013); the fix makes the function one.

  $ cat > self.mori <<'MORI'
  > type Point = { x: Int, y: Int }
  > fn Point.sum() -> Int { self.x + self.y }
  > MORI
  $ mori check self.mori
  error[E0054]: `self` outside a method
   --> self.mori:2:25
    |
  2 | fn Point.sum() -> Int { self.x + self.y }
    |                         ^^^^
    = note: only a function whose first parameter is `self` can use it (D0013)
    = help: take `self` as the first parameter
  
  [1]

A block that uses `it` cannot contain another that does (D0009). The fix names the outer
block's parameter, at its brace and at each of its uses.

  $ cat > it.mori <<'MORI'
  > let rows = [[1, 2]]
  > let doubled = rows.map { it.map { it * 2 } + it }
  > MORI
  $ mori check it.mori
  error[E0053]: this `it` is inside another block that uses `it`
   --> it.mori:2:35
    |
  2 | let doubled = rows.map { it.map { it * 2 } + it }
    |                                   ^^
    |                          -- the outer block's `it`
    = note: a block that uses `it` may not contain another that does (D0009)
    = help: name the outer block's parameter `x`
  
  [1]
  $ mori check --json it.mori | grep -E '"(title|replacement)"'
      "title": "`it` in a block inside another that uses `it`",
          "title": "name the outer block's parameter `x`",
              "replacement": " x ->"
              "replacement": "x"
              "replacement": "x"

A plain string with `{name}` around a name in scope draws a warning, since Mori
interpolates with `#{...}`. A warning alone does not fail the check.

  $ cat > braces.mori <<'MORI'
  > let name = "Ada"
  > print("hello {name}, {nobody} and {}")
  > MORI
  $ mori check braces.mori
  warning[W0001]: `{name}` is plain text in this string
   --> braces.mori:2:14
    |
  2 | print("hello {name}, {nobody} and {}")
    |              ^^^^^^ `name` is in scope
    = note: a string interpolates with `#{...}`
    = help: interpolate `name`
  

A type is not a value, with its arguments or without. Its functions are called on its name
alone, and leaving out the arguments is a fix when that name has the function or is a
constructor.

  $ cat > applied.mori <<'MORI'
  > type Box[T] = { v: T }
  > type Pair[T] = | Pair(T, T)
  > fn Box.make[T](_ v: T) -> Box[T] { Box { v: v } }
  > let a = List[Int]
  > let b = List[Int].foo(1)
  > let c = [1] |> Map[String, Int].foo()
  > let d = Box[Int].make(1)
  > let e = Pair[Int](1, 2)
  > fn f[T](x: T) -> T { T[Int].foo(x) }
  > MORI
  $ mori check applied.mori
  error[E0041]: `List[Int]` is a type, not a value
   --> applied.mori:4:9
    |
  4 | let a = List[Int]
    |         ^^^^^^^^^
    = note: a type's functions are called on its name alone, `List.name(...)`, and its arguments are inferred
  
  error[E0041]: `List[Int]` is a type, not a value
   --> applied.mori:5:9
    |
  5 | let b = List[Int].foo(1)
    |         ^^^^^^^^^
    = note: a type's functions are called on its name alone, `List.name(...)`, and its arguments are inferred
  
  error[E0041]: `Map[String, Int]` is a type, not a value
   --> applied.mori:6:16
    |
  6 | let c = [1] |> Map[String, Int].foo()
    |                ^^^^^^^^^^^^^^^^
    = note: a type's functions are called on its name alone, `Map.name(...)`, and its arguments are inferred
  
  error[E0041]: `Box[Int]` is a type, not a value
   --> applied.mori:7:9
    |
  7 | let d = Box[Int].make(1)
    |         ^^^^^^^^
    = note: a type's functions are called on its name alone, `Box.name(...)`, and its arguments are inferred
    = help: leave out the type arguments
  
  error[E0041]: `Pair[Int]` is a type, not a value
   --> applied.mori:8:9
    |
  8 | let e = Pair[Int](1, 2)
    |         ^^^^^^^^^
    = note: a type's functions are called on its name alone, `Pair.name(...)`, and its arguments are inferred
    = help: leave out the type arguments
  
  error[E0041]: `T[Int]` is a type parameter, not a value
   --> applied.mori:9:22
    |
  9 | fn f[T](x: T) -> T { T[Int].foo(x) }
    |                      ^^^^^^
    = note: a type's functions are called on its name alone, `T.name(...)`, and its arguments are inferred
  
  [1]
  $ mori run applied.mori 2>&1 | grep -c 'internal'
  0
  [1]

A generic function still takes its type arguments, and a list its index.

  $ cat > applies.mori <<'MORI'
  > fn same[T](_ x: T) -> T { x }
  > print("#{same[Int](1)} #{[2, 3][1]}")
  > MORI
  $ mori run applies.mori
  1 3
