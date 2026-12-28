(* The M4 gate's corpus checks, and the formatter's rules on small examples. *)

open Mori_diag

let format ?(path = "test.mori") text =
  match Mori_fmt.Formatter.format (Source.make ~id:0 ~path text) with
  | Ok out -> out
  | Error ds ->
      let src = Source.make ~id:0 ~path text in
      String.concat "" (List.map (Render.text ~source:(fun _ -> src)) ds)

let%expect_test "every corpus and stdlib file is committed formatted" =
  let files =
    Corpus_test.mori_files "../../examples"
    @ Corpus_test.mori_files "../../examples/lib"
    @ Corpus_test.mori_files "../../stdlib"
  in
  List.iter
    (fun path ->
      let text = In_channel.with_open_bin path In_channel.input_all in
      if format ~path text <> text then Printf.printf "not formatted: %s\n" path)
    files;
  Printf.printf "%d files\n" (List.length files);
  [%expect {| 46 files |}]

(* Prints [text] formatted, and says so if formatting that again fails or changes it. *)
let show text =
  let out = format text in
  print_string out;
  match Mori_fmt.Formatter.format (Source.make ~id:0 ~path:"test.mori" text) with
  | Error _ -> ()
  | Ok _ ->
      let again = format out in
      if again <> out then Printf.printf "formatted again:\n%s" again

let%expect_test "spacing is canonical" =
  show "fn f( a :Int,b:Int )->Int{ a+b*2 }\nlet m=%{\"a\"=>1}\nlet r=Point{x:1,y}\nlet u={..r,x:3}";
  [%expect
    {|
    fn f(a: Int, b: Int) -> Int {
      a + b * 2
    }
    let m = %{ "a" => 1 }
    let r = Point { x: 1, y }
    let u = { ..r, x: 3 }
    |}]

let%expect_test "literals keep their source text" =
  show
    "let n = 1_000_000 + 0xCA_FE\nlet s = \"tab\\t#{ n }\\u{1F332}\"\nlet d = 19.99d\nlet t = 250ms";
  [%expect
    {|
    let n = 1_000_000 + 0xCA_FE
    let s = "tab\t#{n}\u{1F332}"
    let d = 19.99d
    let t = 250ms
    |}]

let%expect_test "consecutive arms line up their arrows" =
  show
    "match t {\n\
    \  Plus -> \"+\"\n\
    \  Number(n) -> \"#{n}\"\n\
    \  Open -> {\n\
    \    a()\n\
    \    b()\n\
    \  }\n\
    \  Close -> \")\"\n\
    \  _ -> \"?\"\n\
     }";
  [%expect
    {|
    match t {
      Plus      -> "+"
      Number(n) -> "#{n}"
      Open      -> {
        a()
        b()
      }
      Close -> ")"
      _     -> "?"
    }
    |}]

(* A comment before an arm's arrow moves to the end of its line, which stays one line, so the arm
   still lines up with the rest, as it does when formatted again. *)
let%expect_test "an arm whose comment moves to the end of the line still lines up" =
  show "match x {\n  Some(v) // why\n -> v\n  None -> 0\n}";
  [%expect {|
    match x {
      Some(v) -> v // why
      None    -> 0
    }
    |}]

let%expect_test "a long call hugs its last argument" =
  show
    "let hit = Some(Hit { method: m.method, path: m.path, status: m.status.to_int()?, millis: \
     m.millis.to_int()? })";
  [%expect
    {|
    let hit = Some(Hit {
      method: m.method,
      path: m.path,
      status: m.status.to_int()?,
      millis: m.millis.to_int()?,
    })
    |}]

let%expect_test "a long signature breaks its parameters first" =
  show
    "fn settle(request: Request, using accounts: Map[String, Account]) -> Result[(Account, \
     Account), Refusal] {\n\
    \  todo\n\
     }";
  [%expect
    {|
    fn settle(
      request: Request,
      using accounts: Map[String, Account],
    ) -> Result[(Account, Account), Refusal] {
      todo
    }
    |}]

let%expect_test "a method chain fills its line, and a block breaks where it stands" =
  show
    "fn f() {\n\
    \  self.items.enumerate().map { (index, item) -> \"#{index + 1}. [#{item.mark()}] \
     #{item.title}\" }.join(\"\\n\")\n\
    \  words.enumerate().map { (index, word) -> if index > 0 && small.contains(word) { word } else \
     { word.capitalized() } }.join(\" \")\n\
     }";
  [%expect
    {|
    fn f() {
      self.items.enumerate().map { (index, item) -> "#{index + 1}. [#{item.mark()}] #{item.title}" }
        .join("\n")
      words.enumerate().map { (index, word) ->
        if index > 0 && small.contains(word) { word } else { word.capitalized() }
      }.join(" ")
    }
    |}]

let%expect_test "a long pipeline puts each step on its own line" =
  show
    "let book = header.zip(row).map { (name, text) -> (name, cell_value(text)) } |> Map.from_list \
     |> json.Object |> json.from_value[Book]";
  [%expect
    {|
    let book = header.zip(row).map { (name, text) -> (name, cell_value(text)) }
      |> Map.from_list
      |> json.Object
      |> json.from_value[Book]
    |}]

let%expect_test "comments stay with their code" =
  show
    "fn f() { // opens\n\
    \  // above\n\
    \  let x = foo(a, // after a\n\
    \    b) // ends\n\n\n\
    \  // before y\n\
    \  y\n\
    \  // closes\n\
     }\n\
     type T = // what T is\n\
    \  | A // first\n\
    \  | B";
  [%expect
    {|
    fn f() { // opens
      // above
      let x = foo(
        a, // after a
        b,
      ) // ends

      // before y
      y
      // closes
    }
    type T = // what T is
      | A // first
      | B
    |}]

(* A comment before a segment of a broken chain stays at the end of the line above it,
   rather than moving down a segment each time the chain is formatted. *)
let%expect_test "comments in a broken chain keep their lines" =
  let text =
    "fn f() {\n\
    \  text.replace(matches: /a/) { \"<strong>#{it.text()}</strong>\" }\n\
     // own line\n\
    \    .replace(matches: /b/) { \"<em>#{it.text()}</em>\" } // after b\n\
    \    .replace(matches: /c/) { link -> \"<a>#{link.text()}</a>\" }\n\
     }"
  in
  let once = format text in
  print_string once;
  if format once <> once then print_endline "formatting again changes it";
  [%expect
    {|
    fn f() {
      text.replace(matches: /a/) { "<strong>#{it.text()}</strong>" } // own line
        .replace(matches: /b/) { "<em>#{it.text()}</em>" } // after b
        .replace(matches: /c/) { link -> "<a>#{link.text()}</a>" }
    }
    |}]

(* A comment after an operator stays there, with the operand on the next line. Moved to the end
   of the operand's line, it would leave the group, which formatting again would join up. *)
let%expect_test "a comment after an operator keeps its line" =
  let text =
    "fn f() {\n\
    \  if a == // equals\n\
     0 { g() }\n\
    \  let x = a + 2 ** // power\n\
     b + // plus\n\
     1\n\
    \  let y = a ?? // or\n\
     b\n\
    \  for i in 0..< // below\n\
     9 { g() }\n\
    \  h(a + // last\n\
     1)\n\
     }"
  in
  let once = format text in
  print_string once;
  if format once <> once then print_endline "formatting again changes it";
  [%expect
    {|
    fn f() {
      if a == // equals
        0 {
        g()
      }
      let x = a +
        2 ** // power
          b + // plus
        1
      let y = a // or
        ?? b
      for i in 0..< // below
        9 {
        g()
      }
      h(
        a + // last
          1,
      )
    }
    |}]

let%expect_test "a triple-quoted string moves with its line" =
  show
    "fn f() {\n      print(\"\"\"\n        <p>\n          #{x}\n\n        </p>\n        \"\"\")\n}";
  [%expect
    {|
    fn f() {
      print("""
        <p>
          #{x}

        </p>
        """)
    }
    |}]

let%expect_test "built-in declarations keep their shape" =
  show
    "pub type  Map[K,V]\npub fn Map.from_list( _ pairs:List[(K,V)])->Map[K,V]\npub const env :Env";
  [%expect
    {|
    pub type Map[K, V]
    pub fn Map.from_list(_ pairs: List[(K, V)]) -> Map[K, V]
    pub const env: Env
    |}]

let%expect_test "a constant in a type's namespace keeps its owner (D0070)" =
  show "const  Money . zero :Money=Money { cents: 0 }";
  [%expect {| const Money.zero: Money = Money { cents: 0 } |}]

let%expect_test "a file with errors is not formatted" =
  show "fn f( {";
  [%expect
    {|
    error[E0018]: this `(` is never closed
     --> test.mori:1:5
      |
    1 | fn f( {
      |     ^
      |        - expected `)` here
      = help: insert `)`

    error[E0017]: expected a parameter, such as `name: Type`, found `{`
     --> test.mori:1:7
      |
    1 | fn f( {
      |       ^
    |}]

(* The parser once took such a keyword for a statement, so it refused the formatter's output. *)
let%expect_test "a keyword label may start a line" =
  show
    {|fn wait(for time: Duration, on clock: Clock,

return value: Int) { wait(time, on: clock,

return: value) }|};
  [%expect
    {|
    fn wait(
      for time: Duration,
      on clock: Clock,

      return value: Int,
    ) {
      wait(
        time,
        on: clock,

        return: value,
      )
    }
    |}]

(* Each comment moves to the end of a line that the layout ends anyway. Moved, it must not break the
   code around it, which would no longer hold it when formatted again. *)
let%expect_test "a comment inside an expression moves to the end of its line" =
  show "let y = xs.sum() / xs. // why\nlength().to_float()";
  show "let y = a(1) && !self // why\n  .name.ends_with(\"x\")";
  show
    "let outcomes = jobs.map { async workers[(it.id - 1) % workers. // why\n\
     length()].run(it) within 1m }";
  show "assert ada. // why\ntranscript() == [\n\n1]";
  show "let x // why\n = 1";
  show "let s = ( // why\n\"\"\"\n  a\n  \"\"\")";
  show "let r = f(a. // why\nb, Hit { x: 1 })";
  [%expect
    {|
    let y = xs.sum() /
      xs // why
        .length().to_float()
    let y = a(1) && !self.name.ends_with("x") // why
    let outcomes = jobs.map {
      async workers[
        (it.id - 1) % workers.length(), // why
      ].run(it) within 1m
    }
    assert ada.transcript() == [1] // why
    let x = 1 // why
    let s = ("""
      a
      """) // why
    let r = f(a.b, Hit { // why
      x: 1,
    })
    |}]

let%expect_test "a limit on a call is set apart from what is added to the call's result" =
  show "let a = w.estimate() within 1s + 500ms";
  show "let b = w.estimate() within (1s + 500ms)";
  show "let c = (w.estimate() within 1s) + 500ms";
  show "let d = w.estimate() within 1s - 500ms";
  show "let e = w.estimate() within 2 * 1s + 1s * 3";
  show "let f = w.estimate() within 2 * 1s";
  show "let g = 1s + w.estimate() within 1s + 500ms";
  show "let h = 500ms + w.estimate() within 1s";
  show "let i = 2 * w.count() within 1s + 1";
  show "let j = -w.count() within 1s + 2 ** w.count() within 1s - 1";
  show "let k = try w.estimate() within 1s + 500ms";
  show "let l = async w.estimate() within 1s + 500ms";
  show "let m = w.count() within 1s == 3 && w.count() within 1s < 4";
  show "let o = w.estimate() within 1s + // why\n 500ms";
  show "let p = w.estimate() within // why\n 1s + 500ms";
  show
    "let q = workers.first_available().estimate(of: \"a rather long name\") within limit * 2 + \
     another_rather_long_name + 500ms";
  [%expect
    {|
    let a = (w.estimate() within 1s) + 500ms
    let b = w.estimate() within (1s + 500ms)
    let c = (w.estimate() within 1s) + 500ms
    let d = (w.estimate() within 1s) - 500ms
    let e = (w.estimate() within 2 * 1s) + 1s * 3
    let f = w.estimate() within 2 * 1s
    let g = 1s + (w.estimate() within 1s) + 500ms
    let h = 500ms + w.estimate() within 1s
    let i = (2 * w.count() within 1s) + 1
    let j = (-w.count() within 1s) + (2 ** w.count() within 1s) - 1
    let k = (try w.estimate() within 1s) + 500ms
    let l = (async w.estimate() within 1s) + 500ms
    let m = w.count() within 1s == 3 && w.count() within 1s < 4
    let o = (w.estimate() within 1s) + // why
      500ms
    let p = (w.estimate() within 1s) + 500ms // why
    let q = (workers.first_available().estimate(of: "a rather long name") within limit * 2) +
      another_rather_long_name +
      500ms
    |}]

let%expect_test "a comment before a bracket or a brace moves past it" =
  show "pub // why\nfn List.append(var self, _ item: T) {}";
  show "actor Tally // why\n{\n  state n: Int = 0\n}";
  show "extern \"C\" {\n  fn a(c: CInt) // why\n  = \"A\"\n  fn b()\n}";
  show "type A =\n  | Go\n  | // why\n  Size";
  [%expect
    {|
    pub fn List.append(var self, _ item: T) {} // why
    actor Tally { // why
      state n: Int = 0
    }
    extern "C" {
      fn a(c: CInt) = "A" // why
      fn b()
    }
    type A =
      | Go
      | Size // why
    |}]

let%expect_test "a comment above a call in a chain keeps the call on its own line" =
  show "let x = names // all\n  .filter { it != \"\" } // some\n  .map { it.trim() }";
  [%expect
    {|
    let x = names // all
      .filter { it != "" } // some
      .map { it.trim() }
    |}]

let%expect_test "a comment in a call's last argument leaves it at the parentheses" =
  show "f(a, Hit {\n  x: 1, // why\n  y: 2 })";
  show "f(a, // why\n  Hit { x: 1, y: 2 })";
  show "f(a\n// one\n, // two\n\n// three\nb)";
  [%expect
    {|
    f(a, Hit {
      x: 1, // why
      y: 2,
    })
    f(
      a, // why
      Hit { x: 1, y: 2 },
    )
    f(
      a,
      // one
      // two
      // three
      b,
    )
    |}]
