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
