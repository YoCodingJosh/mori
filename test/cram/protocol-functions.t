A protocol's function may leave out `self`, when it makes a value instead of taking one. It is
called on a type that implements the protocol, or on a type parameter with the bound (D0153).
Inside the protocol, an `impl` or a derive, `Self` is that type.

  $ cat > parsed.mori <<'MORI'
  > protocol Parsed {
  >   fn from_text(_ text: String) -> Result[Self, String]
  >   fn blank() -> Self
  >   fn or_blank(_ text: String) -> Self {
  >     match Self.from_text(text) {
  >       Ok(v) -> v
  >       Err(_) -> Self.blank()
  >     }
  >   }
  >   fn again(self) -> Self { Self.blank() }
  > }
  > type N = { n: Int } derive(Show, Eq)
  > type W = { w: String } derive(Show)
  > impl Parsed for N {
  >   fn from_text(_ text: String) -> Result[N, String] { text.to_int().ok_or("no: #{text}").map { n -> N { n } } }
  >   fn blank() -> N { N { n: 0 } }
  > }
  > impl Parsed for W {
  >   fn from_text(_ text: String) -> Result[Self, String] { Ok(W { w: text }) }
  >   fn blank() -> W { W { w: "" } }
  > }
  > fn read[T: Parsed](_ text: String) -> Result[T, String] { T.from_text(text) }
  > fn all[T: Parsed](_ texts: List[String]) -> List[T] { texts.map(T.or_blank) }
  > pub fn main(env: Env) -> Result[(), String] {
  >   env.stdio.print("#{N.from_text("4")} #{N.from_text("x")} #{N.blank()} #{N { n: 3 }.again()}")
  >   env.stdio.print("#{["1", "b"].map(N.or_blank)}")
  >   let a: Result[W, String] = read("hi")
  >   let b = read[N]("7")
  >   env.stdio.print("#{a} #{b} #{all[N](["1", "z"])} #{"12" |> N.from_text} #{"13" |> N.from_text()}")
  >   Ok(())
  > }
  > MORI
  $ mori run parsed.mori | tee run.txt
  Ok(N { n: 4 }) Err("no: x") N { n: 0 } N { n: 0 }
  [N { n: 1 }, N { n: 0 }]
  Ok(W { w: "hi" }) Ok(N { n: 7 }) [N { n: 1 }, N { n: 0 }] Ok(N { n: 12 }) Ok(N { n: 13 })
  $ mori build --check-leaks parsed.mori && ./parsed | diff run.txt -

Within a derive, the type has the protocol too, so its functions can call one another.

  $ cat > titled.mori <<'MORI'
  > protocol Titled {
  >   fn title() -> String
  >   fn both(self) -> String
  >   fn twice(self) -> String
  > }
  > derive Titled for T {
  >   fn title() -> String { "a title" }
  >   fn both(self) -> String { "#{T.title()}, #{Self.title()}" }
  >   fn twice(self) -> String { "#{self.both()}, twice" }
  > }
  > type Page = { n: Int } derive(Titled)
  > print("#{Page { n: 1 }.twice()}, #{Page.title()}")
  > MORI
  $ mori run titled.mori
  a title, a title, twice, a title

An `impl` writes the function as its protocol declares it, a type without the protocol does not
have the function, and neither does a value.

  $ cat > bad.mori <<'MORI'
  > protocol Parsed { fn from_text(_ text: String, base: Int) -> Result[Self, String] }
  > type N = { n: Int }
  > type M = { n: Int }
  > impl Parsed for N { fn from_text(_ text: String) -> Result[N, String] { Err(text) } }
  > impl Parsed for M {}
  > fn read[T](_ text: String) -> Result[T, String] { T.from_text(text, base: 2) }
  > fn read_bound[T: Parsed](_ text: String) -> Result[T, String] { T.from_txt(text, base: 2) }
  > let a = N.from_text("a")
  > let b = String.from_text("a", base: 2)
  > let c = N { n: 1 }.from_text("a", base: 2)
  > let d = send N.from_text("a", base: 1)
  > MORI
  $ mori check bad.mori
  error[E0079]: `from_text` does not match its declaration in `Parsed`
   --> bad.mori:4:24
    |
  4 | impl Parsed for N { fn from_text(_ text: String) -> Result[N, String] { Err(text) } }
    |                        ^^^^^^^^^
    = note: `Parsed` declares `fn from_text(text: String, base: Int) -> Result[N, String]`
  
  error[E0077]: this `impl` of `Parsed` is missing `from_text`
   --> bad.mori:5:6
    |
  5 | impl Parsed for M {}
    |      ^^^^^^
    = note: an `impl` writes each method its protocol declares without a body
    = help: add the missing methods
  
  error[E0044]: `T` has no function or constant `from_text`
   --> bad.mori:6:53
    |
  6 | fn read[T](_ text: String) -> Result[T, String] { T.from_text(text, base: 2) }
    |                                                     ^^^^^^^^^
    = note: `from_text` is a function of `Parsed`; a type parameter has it with the bound `[T: Parsed]`
  
  error[E0044]: `T` has no function or constant `from_txt`
   --> bad.mori:7:67
    |
  7 | fn read_bound[T: Parsed](_ text: String) -> Result[T, String] { T.from_txt(text, base: 2) }
    |                                                                   ^^^^^^^^ did you mean `from_text`?
    = help: use `from_text`
  
  error[E0048]: no function `from_text` of `N` takes the labels `(_:)`
   --> bad.mori:8:11
    |
  8 | let a = N.from_text("a")
    |           ^^^^^^^^^
    = note: it is declared as `from_text(_:base:)`
  
  error[E0044]: `String` has no function or constant `from_text`
   --> bad.mori:9:16
    |
  9 | let b = String.from_text("a", base: 2)
    |                ^^^^^^^^^
    = note: `from_text` is a function of `Parsed`, which `String` does not implement
  
  error[E0083]: `N` has no method `from_text`
    --> bad.mori:10:20
     |
  10 | let c = N { n: 1 }.from_text("a", base: 2)
     |                    ^^^^^^^^^
     = note: `from_text` takes no `self`, so it is called on the type: `N.from_text(...)`
  
  error[E0090]: `send` needs a message to an actor
    --> bad.mori:11:14
     |
  11 | let d = send N.from_text("a", base: 1)
     |              ^^^^^^^^^^^^^^^^^^^^^^^^^ not a message
     = note: `send`, `try` and `async` work on a message to an actor's handler, as `try store.get(key)` (D0041)
     = help: remove `send`
  
  [1]
  $ mori check --json bad.mori | grep -o '"replacement": "[^"]*"'
  "replacement": "  fn from_text(text: String, base: Int) -> Result[M, String] {\n    todo\n  }\n"
  "replacement": "from_text"
  "replacement": ""

A query finds the function that each call means, and where it is called.

  $ cat > asked.mori <<'MORI'
  > protocol Blank { fn blank() -> Self }
  > type Leaf = { n: Int }
  > impl Blank for Leaf { fn blank() -> Leaf { Leaf { n: 0 } } }
  > fn make[T: Blank]() -> T { T.blank() }
  > let leaf: Leaf = make()
  > let other = Leaf.blank()
  > MORI
  $ mori query def asked.mori:4:31
  asked.mori:1:10: method `Blank.blank`
  $ mori query def asked.mori:6:18
  asked.mori:1:10: method `Blank.blank`
  $ mori query callers Blank.blank asked.mori
  asked.mori:4:30: in `make`
  asked.mori:6:18: in the script
