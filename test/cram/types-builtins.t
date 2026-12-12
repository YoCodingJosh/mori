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
