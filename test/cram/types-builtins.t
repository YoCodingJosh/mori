The prelude's sigils check their literals while compiling (D0024), and a built-in derive
needs each field to have the protocol it derives, given the type's parameters do.

  $ cat > builtins.mori <<'MORI'
  > type Config = { url: Url, version: Version, launch: Date } derive(Eq, Show)
  > let config = Config {
  >   url: ~u"//localhost:8080/",
  >   version: ~v"1.2",
  >   launch: ~d"2027-02-30",
  > }
  > type Inner = { n: Int }
  > type Outer = | Wrap(Inner) derive(Eq)
  > MORI
  $ mori check builtins.mori
  error[E0088]: `//localhost:8080/` has no scheme
   --> builtins.mori:3:8
    |
  3 |   url: ~u"//localhost:8080/",
    |        ^^^^^^^^^^^^^^^^^^^^^ `~u` rejects this text
    = note: a sigil checks its literal while compiling, so a bad one fails the build (D0024)
  
  error[E0088]: `1.2` is not a version written `MAJOR.MINOR.PATCH`
   --> builtins.mori:4:12
    |
  4 |   version: ~v"1.2",
    |            ^^^^^^^ `~v` rejects this text
    = note: a sigil checks its literal while compiling, so a bad one fails the build (D0024)
  
  error[E0088]: `2027-02-30` has no day 30 in month 2
   --> builtins.mori:5:11
    |
  5 |   launch: ~d"2027-02-30",
    |           ^^^^^^^^^^^^^^ `~d` rejects this text
    = note: a sigil checks its literal while compiling, so a bad one fails the build (D0024)
  
  error[E0075]: `Inner` does not implement `Eq`
   --> builtins.mori:8:21
    |
  8 | type Outer = | Wrap(Inner) derive(Eq)
    |                     ^^^^^ `derive(Eq)` compares each field with `Eq`
    = help: derive `Eq`
  
  [1]

An `Instant` has no `Show`, since it counts from when its clock started; showing one,
directly, inside a list, through `dbg` or by a derive, points to the `Duration` between two
(D0082). Comparing instants still works.

  $ cat > instant.mori <<'MORI'
  > type Stamp = { at: Instant } derive(Eq, Show)
  > let start = env.clock.now()
  > print("at #{start}")
  > print("#{[start]}")
  > let again = dbg(env.clock.now())
  > print("#{again >= start} took #{env.clock.now() - start >= 0s}")
  > MORI
  $ mori check instant.mori
  error[E0075]: `Instant` does not implement `Show`
   --> instant.mori:1:20
    |
  1 | type Stamp = { at: Instant } derive(Eq, Show)
    |                    ^^^^^^^ `derive(Show)` shows each field with `Show`
    = note: an `Instant` counts from when its clock started, so it means something only beside another: show the `Duration` between them, such as `clock.now() - start` (D0082)
  
  error[E0075]: `Instant` does not implement `Show`
   --> instant.mori:3:13
    |
  3 | print("at #{start}")
    |             ^^^^^ `#{...}` shows its value with `Show` (D0017)
    = note: an `Instant` counts from when its clock started, so it means something only beside another: show the `Duration` between them, such as `clock.now() - start` (D0082)
  
  error[E0075]: `Instant` does not implement `Show`
   --> instant.mori:4:10
    |
  4 | print("#{[start]}")
    |          ^^^^^^^ `#{...}` shows its value with `Show` (D0017)
    = note: `List[Instant]` implements `Show` only when `Instant` does
    = note: an `Instant` counts from when its clock started, so it means something only beside another: show the `Duration` between them, such as `clock.now() - start` (D0082)
  
  error[E0075]: `Instant` does not implement `Show`
   --> instant.mori:5:13
    |
  5 | let again = dbg(env.clock.now())
    |             ^^^ `dbg` needs `T: Show`
    = note: an `Instant` counts from when its clock started, so it means something only beside another: show the `Duration` between them, such as `clock.now() - start` (D0082)
  
  [1]

Only a list and a map have an index, and it is one value. A string and bytes have a list of
their parts to index instead, though not to assign to.

  $ cat > index.mori <<'MORI'
  > let word = "abc"
  > let a = word[0]
  > let b = word.to_utf8()[0]
  > let c = 5[0]
  > let d = (1, 2)[0]
  > let e = Some([1])[0]
  > fn twice(x: Int) -> Int { x * 2 }
  > let f = twice[0]
  > fn first[T](xs: T) -> Int { xs[0] }
  > let h = [[1]][0, 0]
  > let i = %{ "a" => 1 }[]
  > let j = { x -> x[0] }
  > var text = "abc"
  > text[0] = "x"
  > var n = 5
  > n[0] += 1
  > MORI
  $ mori check index.mori
  error[E0129]: `String` has no index
   --> index.mori:2:9
    |
  2 | let a = word[0]
    |         ^^^^
    = note: `.chars()` gives a list with one string per character (D0018)
    = help: index `.chars()`
  
  error[E0129]: `Bytes` has no index
   --> index.mori:3:9
    |
  3 | let b = word.to_utf8()[0]
    |         ^^^^^^^^^^^^^^
    = note: `.to_list()` gives a list with each byte as a `UInt8`
    = help: index `.to_list()`
  
  error[E0129]: an integer has no index
   --> index.mori:4:9
    |
  4 | let c = 5[0]
    |         ^
    = note: only a list and a map have one: `xs[0]` and `m[key]`
  
  error[E0129]: `(_, _)` has no index
   --> index.mori:5:9
    |
  5 | let d = (1, 2)[0]
    |         ^^^^^^
    = note: a pattern takes a tuple apart: `let (first, second) = pair`
  
  error[E0129]: `List[_]?` has no index
   --> index.mori:6:9
    |
  6 | let e = Some([1])[0]
    |         ^^^^^^^^^
    = note: it may hold no value; take the value out first, with `if let Some(x) = ...` or `?`
  
  error[E0129]: `(Int) -> Int` has no index
   --> index.mori:8:9
    |
  8 | let f = twice[0]
    |         ^^^^^
    = note: parentheses call a function: `f(x)`
  
  error[E0129]: `T` has no index
   --> index.mori:9:29
    |
  9 | fn first[T](xs: T) -> Int { xs[0] }
    |                             ^^
    = note: only a list and a map have one: `xs[0]` and `m[key]`
  
  error[E0129]: an index of `List[List[_]]` is one value, but 2 are given
    --> index.mori:10:14
     |
  10 | let h = [[1]][0, 0]
     |              ^^^^^^
     = note: a list takes a position and a map a key; a list inside a list takes an index of its own, as `rows[0][1]`
  
  error[E0129]: an index of `Map[String, _]` is one value, but none is given
    --> index.mori:11:22
     |
  11 | let i = %{ "a" => 1 }[]
     |                      ^^
     = note: a list takes a position and a map a key; a list inside a list takes an index of its own, as `rows[0][1]`
  
  error[E0084]: cannot tell the type of the value `[...]` is used on
    --> index.mori:12:16
     |
  12 | let j = { x -> x[0] }
     |                ^ its type is not known yet here
     = note: methods, fields and indexes are found through the value's type, so that type must be known where they are used; give the binding that holds it a type, or pass a block where a function type is expected
  
  error[E0129]: `String` has no index
    --> index.mori:14:1
     |
  14 | text[0] = "x"
     | ^^^^
     = note: `String` is never changed in place; make a new one and assign that
  
  error[E0129]: an integer has no index
    --> index.mori:16:1
     |
  16 | n[0] += 1
     | ^
     = note: only a list and a map have one: `xs[0]` and `m[key]`
  
  [1]

  $ cat > indexed.mori <<'MORI'
  > var rows = [[1, 2], [3]]
  > rows[0][1] += 1
  > var ages = %{ "ada" => 36 }
  > ages["bo"] = 7
  > print("#{rows} #{ages["bo"]} #{"abc".chars()[0]} #{[[4]].map { it[0] }}")
  > MORI
  $ mori run indexed.mori
  [[1, 3], [3]] 7 a [4]
