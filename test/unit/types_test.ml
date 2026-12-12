(* The type checker's rules, one M6 step at a time: what each binding's type is, which
   programs are errors, and that each error's fix leaves code that checks. *)

open Mori_diag
open Mori_resolve
open Mori_types

let read_file path = In_channel.with_open_bin path In_channel.input_all

(* A program whose project modules are [files], under a source root of "/p". *)
let check_text ?(files = []) text =
  let read path =
    List.find_map
      (fun (name, text) -> if Filename.concat "/p" (name ^ ".mori") = path then Some text else None)
      files
  in
  let r = Resolver.resolve ~read ~root:"/p" ~path:"/p/main.mori" text in
  (r, Checker.check r)

let render (r : Resolver.result) diagnostics =
  let source id = List.find (fun (s : Source.t) -> s.id = id) r.sources in
  String.concat "" (List.map (Render.text ~source) diagnostics)

let diagnostics (r : Resolver.result) (c : Checker.result) =
  Diagnostic.sort (r.diagnostics @ c.diagnostics)

(* Prints the diagnostics, then each binding the main file makes with its type. *)
let types ?files text =
  let r, c = check_text ?files text in
  print_string (render r (diagnostics r c));
  let src = r.main.src in
  let rows =
    Hashtbl.fold
      (fun _ ((span : Span.t), binding) acc ->
        match binding with
        | Program.One ({ site = Some site; kind = Local _ | Const | Fn _; _ } as d)
          when site = span && span.file = src.id -> (
            match Hashtbl.find_opt c.env.values d.id with
            | Some s ->
                let p = Source.position src span.start in
                ( (p.line, p.column),
                  Printf.sprintf "%d:%d %s: %s" p.line p.column d.name
                    (Ty_print.scheme ~here:r.main.path s) )
                :: acc
            | None -> acc)
        | One _ | Overloads _ -> acc)
      r.program.uses []
  in
  List.iter (fun (_, row) -> print_endline row) (List.sort compare rows)

let%expect_test "every corpus file checks cleanly" =
  let files =
    Corpus_test.mori_files "../../examples" @ Corpus_test.mori_files "../../examples/lib"
  in
  List.iter
    (fun path ->
      let r =
        Resolver.resolve
          ~read:(fun p -> Some (read_file p))
          ~root:(Filename.dirname path) ~path (read_file path)
      in
      print_string (render r (diagnostics r (Checker.check r))))
    files;
  Printf.printf "%d files\n" (List.length files);
  [%expect {| 27 files |}]

let%expect_test "every std module checks cleanly" =
  let modules =
    List.map fst Std_sources.all |> List.filter (fun m -> m <> "prelude" && m <> "script")
  in
  let r, c =
    check_text (String.concat "\n" (List.map (fun m -> "import std/" ^ m) modules) ^ "\n")
  in
  print_string (render r (diagnostics r c));
  [%expect {| |}]

(** {1 Step 1: core inference} *)

let%expect_test "literals and the types that syntax builds" =
  types
    {|let a = 1
let b = 2.5
let c = 3.10d
let d = "text"
let e = true
let f = 250ms
let g = [1, 2]
let h = %{ "one" => 1 }
let i = (1, "x")
let j = ()
let k = 0..<10
let l = /a+/
let m: UInt8 = 200
let n = [[1.5]]
let o = []
|};
  [%expect
    {|
    1:5 a: Int
    2:5 b: Float
    3:5 c: Decimal
    4:5 d: String
    5:5 e: Bool
    6:5 f: Duration
    7:5 g: List[Int]
    8:5 h: Map[String, Int]
    9:5 i: (Int, String)
    10:5 j: ()
    11:5 k: Range
    12:5 l: Regex
    13:5 m: UInt8
    14:5 n: List[List[Float]]
    15:5 o: [A] List[A]
    |}]

let%expect_test "a `let` of one name is generalized; a `var` is not" =
  types
    {|let same = { x -> x }
let a = same(1)
let b = same("s")
let pair = { x, y -> (y, x) }
let c = pair(1, "one")
var later = []
later = [1]
|};
  [%expect
    {|
    1:5 same: [A] (A) -> A
    1:14 x: A
    2:5 a: Int
    3:5 b: String
    4:5 pair: [A, B] (A, B) -> (B, A)
    4:14 x: A
    4:17 y: B
    5:5 c: (String, Int)
    6:5 later: List[Int]
    |}]

let%expect_test "functions are called by their signatures, and parameters are rigid inside" =
  types
    {|fn add(_ a: Int, to b: Int) -> Int { a + b }
fn swap[A, B](_ pair: (A, B)) -> (B, A) {
  let (a, b) = pair
  (b, a)
}
fn wrong[T](_ x: T) -> Int { x }
let n = add(1, to: 2)
let s = swap((1, "one"))
let f = add
|};
  [%expect
    {|
    error[E0057]: expected `Int`, found `T`
     --> /p/main.mori:6:30
      |
    6 | fn wrong[T](_ x: T) -> Int { x }
      |                              ^ expected `Int`

    1:4 add: (Int, Int) -> Int
    1:10 a: Int
    1:21 b: Int
    2:4 swap: [A, B] ((A, B)) -> (B, A)
    2:17 pair: (A, B)
    3:8 a: A
    3:11 b: B
    6:4 wrong: [T] (T) -> Int
    6:15 x: T
    7:5 n: Int
    8:5 s: (String, Int)
    9:5 f: (Int, Int) -> Int
    |}]

let%expect_test "a block takes its parameters from the function it is passed to (D0026)" =
  types
    {|fn twice(_ f: (Int) -> Int, start: Int) -> Int { f(f(start)) }
fn run(_ body: () -> String) -> String { body() }
let a = twice({ it * 2 }, start: 3)
let b = twice({ n -> n + 1 }, start: 0)
let c = run { "done" }
let d = twice({ 5 }, start: 1)
let e = 4 |> { it + 1 }
let doubled = { it * 2 }
|};
  [%expect
    {|
    1:4 twice: ((Int) -> Int, Int) -> Int
    1:12 f: (Int) -> Int
    1:29 start: Int
    2:4 run: (() -> String) -> String
    2:10 body: () -> String
    3:5 a: Int
    4:5 b: Int
    4:17 n: Int
    5:5 c: String
    6:5 d: Int
    7:5 e: Int
    8:5 doubled: (Int) -> Int
    |}]

let%expect_test "a block's arity must fit the function expected (D0026)" =
  types
    {|fn fold(_ step: (Int, Int) -> Int) -> Int { step(1, 2) }
fn now(_ f: () -> Int) -> Int { f() }
let a = fold { it }
let b = now { it }
|};
  [%expect
    {|
    error[E0057]: expected `(Int, Int) -> Int`, found `(Int) -> Int`
     --> /p/main.mori:3:14
      |
    3 | let a = fold { it }
      |              ^^^^^^ expected `(Int, Int) -> Int`
      = note: a block for a function of two or more parameters names them: `{ a, b -> ... }` (D0026)

    error[E0057]: expected `() -> Int`, found `(Int) -> Int`
     --> /p/main.mori:4:13
      |
    4 | let b = now { it }
      |             ^^^^^^ expected `() -> Int`
      = note: `it` makes a block take one argument, and a block here takes none (D0026)

    1:4 fold: ((Int, Int) -> Int) -> Int
    1:11 step: (Int, Int) -> Int
    2:4 now: (() -> Int) -> Int
    2:10 f: () -> Int
    3:5 a: Int
    4:5 b: Int
    |}]

let%expect_test "integer literals take their type from context (D0031)" =
  types
    {|let a: UInt8 = 255
let b: UInt8 = 256
let c: Int8 = -128
let d: Float = 2
let e: Decimal = 10
let f = [1, 2] == [3]
let g: BigInt = 99999999999999999999999
let h: Int = 9223372036854775808
|};
  [%expect
    {|
    error[E0060]: `256` does not fit in `UInt8`
     --> /p/main.mori:2:16
      |
    2 | let b: UInt8 = 256
      |                ^^^ `UInt8` holds 0 to 255

    error[E0057]: expected `Float`, found an integer
     --> /p/main.mori:4:16
      |
    4 | let d: Float = 2
      |                ^ an integer literal
      = note: an integer literal has an integer type; a Float is written `2.0` and a Decimal `2d` (D0031)
      = help: write `2.0`

    error[E0057]: expected `Decimal`, found an integer
     --> /p/main.mori:5:18
      |
    5 | let e: Decimal = 10
      |                  ^^ an integer literal
      = note: an integer literal has an integer type; a Float is written `2.0` and a Decimal `2d` (D0031)
      = help: write `10d`

    error[E0060]: `9223372036854775808` does not fit in `Int`
     --> /p/main.mori:8:14
      |
    8 | let h: Int = 9223372036854775808
      |              ^^^^^^^^^^^^^^^^^^^ `Int` holds -9223372036854775808 to 9223372036854775807

    1:5 a: UInt8
    2:5 b: UInt8
    3:5 c: Int8
    4:5 d: Float
    5:5 e: Decimal
    6:5 f: Bool
    7:5 g: BigInt
    8:5 h: Int
    |}]

let%expect_test "a body's value is its last expression; one that returns () ignores it (D0062)" =
  types
    {|fn noisy(_ n: Int) { n + 1 }
fn sum(_ n: Int) -> Int {
  let doubled = n * 2
}
fn early(_ n: Int) -> Int {
  return 0 if n < 0
  if n > 10 { return 10 }
  n
}
fn ends(_ n: Int) -> String { panic("no") }
let a = noisy(1)
|};
  [%expect
    {|
    error[E0057]: expected `Int`, found `()`
     --> /p/main.mori:3:3
      |
    3 |   let doubled = n * 2
      |   ^^^^^^^^^^^^^^^^^^^ expected `Int`
      = note: a body's value is its last expression

    1:4 noisy: (Int) -> ()
    1:12 n: Int
    2:4 sum: (Int) -> Int
    2:10 n: Int
    3:7 doubled: Int
    5:4 early: (Int) -> Int
    5:12 n: Int
    10:4 ends: (Int) -> String
    10:11 n: Int
    11:5 a: ()
    |}]

let%expect_test "branches agree, unless nothing uses their value (D0062)" =
  types
    {|fn pick(_ flag: Bool) -> Int {
  let a = if flag { 1 } else { "one" }
  let b = match flag {
    true -> 1
    false -> 2.5
  }
  let c = if flag { 1 }
  if flag { 1 } else { "one" }
  match flag {
    true -> 1
    false -> "two"
  }
  0
}
|};
  [%expect
    {|
    error[E0057]: expected an integer, found `String`
     --> /p/main.mori:2:32
      |
    2 |   let a = if flag { 1 } else { "one" }
      |                                ^^^^^ expected an integer

    error[E0057]: expected an integer, found `Float`
     --> /p/main.mori:5:14
      |
    5 |     false -> 2.5
      |              ^^^ expected an integer

    1:4 pick: (Bool) -> Int
    1:11 flag: Bool
    2:7 a: Int
    3:7 b: Int
    7:7 c: ()
    |}]

let%expect_test "only a `var` is assigned, and never from inside a block (D0043)" =
  types
    {|fn count(_ xs: List[Int]) -> Int {
  let total = 0
  total = 1
  var seen = 0
  seen += 1
  let bump = { seen = seen + 1 }
  xs = []
  seen
}
|};
  [%expect
    {|
    error[E0061]: `total` is not a `var`, so it cannot be assigned
     --> /p/main.mori:3:3
      |
    2 |   let total = 0
      |       ----- bound here
    3 |   total = 1
      |   ^^^^^ assigned here
      = help: bind it with `var`

    error[E0062]: a block cannot assign `seen`, which it captured
     --> /p/main.mori:6:16
      |
    4 |   var seen = 0
      |       ---- bound outside it
    6 |   let bump = { seen = seen + 1 }
      |                ^^^^ assigned inside a block
      = note: a block captures the values of the bindings it uses (D0043); use a `for` loop, or return the new value from the block

    error[E0061]: `xs` is not a `var`, so it cannot be assigned
     --> /p/main.mori:7:3
      |
    1 | fn count(_ xs: List[Int]) -> Int {
      |            -- bound here
    7 |   xs = []
      |   ^^ assigned here
      = note: only `var` bindings and an actor's `state` fields can be assigned

    1:4 count: (List[Int]) -> Int
    1:12 xs: List[Int]
    2:7 total: Int
    4:7 seen: Int
    6:7 bump: () -> ()
    |}]

let%expect_test "loops, jumps and `let ... else`" =
  types
    {|fn walk(_ xs: List[String]) -> Int {
  for (i, x) in [(1, "a")] {
    continue if x == ""
    break
  }
  for n in 0..=3 {
    let f = { break }
  }
  break
  let Some(first) = xs.get(0) else { let none = true }
  0
}
for x in 5 {}
|};
  [%expect
    {|
    error[E0063]: `break` is not inside a `for`
     --> /p/main.mori:7:15
      |
    7 |     let f = { break }
      |               ^^^^^
      = note: `break` and `continue` belong to the nearest `for` in the same function or block, and cannot leave a block (D0036)

    error[E0063]: `break` is not inside a `for`
     --> /p/main.mori:9:3
      |
    9 |   break
      |   ^^^^^
      = note: `break` and `continue` belong to the nearest `for` in the same function or block, and cannot leave a block (D0036)

    error[E0066]: the `else` of `let ... else` must leave the block
      --> /p/main.mori:10:54
       |
    10 |   let Some(first) = xs.get(0) else { let none = true }
       |                                                      ^ the `else` can reach its end here
       = note: end it with `return`, `break`, `continue` or `panic`, since the pattern's names would be unbound after it

    error[E0057]: `for` cannot iterate an integer
      --> /p/main.mori:13:10
       |
    13 | for x in 5 {}
       |          ^ expected a `List` or a `Range`
       = note: `for` iterates a list's elements or a range's integers (D0020, D0032)

    1:4 walk: (List[String]) -> Int
    1:11 xs: List[String]
    2:8 i: Int
    2:11 x: String
    6:7 n: Int
    7:9 f: [A] () -> A
    10:12 first: _
    10:42 none: Bool
    13:5 x: _
    |}]

let%expect_test "operators: numbers with themselves, time values as D0042 says" =
  types
    {|let a = 1 + 2 * 3
let b = 1.5 / 2.0
let c = 2.0 ** 3
let d = 1s + 250ms
let e = 5s / 1s
let f = 5s * 3
let g = 1 < 2 && !(3 == 4)
let h = "a" =~ /a/
let i = 1 + 2.5
let j = -5
|};
  [%expect
    {|
    error[E0057]: expected an integer, found `Float`
     --> /p/main.mori:9:13
      |
    9 | let i = 1 + 2.5
      |             ^^^ expected an integer

    1:5 a: Int
    2:5 b: Float
    3:5 c: Float
    4:5 d: Duration
    5:5 e: Int
    6:5 f: Duration
    7:5 g: Bool
    8:5 h: Bool
    9:5 i: Int
    10:5 j: Int
    |}]

let%expect_test "pipes call what they name, or insert the first argument (D0025)" =
  types
    {|fn double(_ n: Int) -> Int { n * 2 }
fn add(_ a: Int, to b: Int) -> Int { a + b }
let a = 3 |> double
let b = 3 |> add(to: 4)
let c = "x" |> double
|};
  [%expect
    {|
    error[E0057]: expected `Int`, found `String`
     --> /p/main.mori:5:9
      |
    5 | let c = "x" |> double
      |         ^^^ expected `Int`

    1:4 double: (Int) -> Int
    1:13 n: Int
    2:4 add: (Int, Int) -> Int
    2:10 a: Int
    2:21 b: Int
    3:5 a: Int
    4:5 b: Int
    5:5 c: Int
    |}]

let%expect_test "calls fit the callee's type" =
  types {|let n = 5
let a = n(1)
let f = { x -> x + 1 }
let b = f(1, 2)
|};
  [%expect
    {|
    error[E0059]: an integer is not a function
     --> /p/main.mori:2:9
      |
    2 | let a = n(1)
      |         ^ called here

    error[E0059]: this function takes 1 argument, but 2 are given
     --> /p/main.mori:4:9
      |
    4 | let b = f(1, 2)
      |         ^ its type is `(_) -> _`

    1:5 n: Int
    2:5 a: _
    3:5 f: (Int) -> Int
    3:11 x: Int
    4:5 b: _
    |}]

let%expect_test "type arguments: a generic takes as many as it declares (D0005)" =
  types
    {|import std/json
let a = json.decode[Int]("1")
let b: List[Int, String] = []
let c = json.decode[Int, Int]("1")
let d: Map[String] = %{}
|};
  [%expect
    {|
    error[E0058]: `List` takes 1 type argument, but 2 are given
     --> /p/main.mori:3:8
      |
    3 | let b: List[Int, String] = []
      |        ^^^^^^^^^^^^^^^^^
      = note: write `List[_]`

    error[E0058]: `decode` takes 1 type argument, but 2 are given
     --> /p/main.mori:4:9
      |
    4 | let c = json.decode[Int, Int]("1")
      |         ^^^^^^^^^^^
      = note: write `decode[_]`

    error[E0058]: `Map` takes 2 type arguments, but 1 is given
     --> /p/main.mori:5:8
      |
    5 | let d: Map[String] = %{}
      |        ^^^^^^^^^^^
      = note: write `Map[_, _]`

    2:5 a: Result[Int, json.Error]
    3:5 b: _
    4:5 c: Result[_, json.Error]
    5:5 d: _
    |}]

let%expect_test "constants: inferred, written for `pub`, and never circular (D0052)" =
  types
    {|const width = 60
const half = width / 2
const loop = again + 1
const again = loop
fn margin() -> Int { width - half }
|};
  [%expect
    {|
    error[E0065]: `loop` needs its own value to find its type
     --> /p/main.mori:4:15
      |
    4 | const again = loop
      |               ^^^^
      = note: constants that refer to each other in a cycle have no value (D0052); give one of them a type, or break the cycle

    1:7 width: Int
    2:7 half: Int
    3:7 loop: _
    4:7 again: _
    5:4 margin: () -> Int
    |}]

(** {1 Fixes} *)

let apply text (edits : Diagnostic.edit list) =
  let edits = List.sort (fun (a : Diagnostic.edit) b -> compare b.span.start a.span.start) edits in
  List.fold_left
    (fun text (e : Diagnostic.edit) ->
      String.sub text 0 e.span.start ^ e.replacement
      ^ String.sub text e.span.stop (String.length text - e.span.stop))
    text edits

(* Applies the first fix of each diagnostic and checks the result again, which must come back
   clean. *)
let fixed text =
  let r, c = check_text text in
  let mine =
    List.filter (fun (d : Diagnostic.t) -> d.span.file = r.main.src.id) (diagnostics r c)
  in
  let edits =
    List.concat_map
      (fun (d : Diagnostic.t) -> match d.fixes with fix :: _ -> fix.edits | [] -> [])
      mine
  in
  let text' = apply text edits in
  let r', c' = check_text text' in
  let left = List.map (fun (d : Diagnostic.t) -> d.code.id) (diagnostics r' c') in
  Printf.printf "%s ->\n%s%s\n"
    (String.concat "," (List.map (fun (d : Diagnostic.t) -> d.code.id) mine))
    (String.trim text')
    (match left with [] -> "" | ids -> "\n   STILL " ^ String.concat "," ids)

let%expect_test "fixes leave code that checks" =
  List.iter fixed
    [
      "let a: Float = 2\nlet b: Decimal = 15\n";
      "fn f() -> Int {\n  let n = 1\n  n += 1\n  n\n}\n";
      "type P = { x: Int }\nfn P.reset(self) {\n  self = P { x: 0 }\n}\n";
      "pub const limit = 10\n";
    ];
  [%expect
    {|
    E0057,E0057 ->
    let a: Float = 2.0
    let b: Decimal = 15d
    E0061 ->
    fn f() -> Int {
      var n = 1
      n += 1
      n
    }
    E0061 ->
    type P = { x: Int }
    fn P.reset(var self) {
      self = P { x: 0 }
    }
    E0064 ->
    pub const limit: Int = 10
    |}]

(** {1 Robustness} *)

(* Deleting a span of a corpus file must never make the checker raise. *)
let%test_unit "the checker never raises on edited corpus files" =
  let files = Corpus_test.mori_files "../../examples" in
  let texts = List.map read_file files in
  let gen =
    QCheck2.Gen.(
      let* text = oneof_list texts in
      let n = String.length text in
      let* start = int_bound (n - 1) in
      let* len = int_bound 40 in
      return
        (String.sub text 0 start ^ String.sub text (min n (start + len)) (n - min n (start + len))))
  in
  QCheck2.Test.check_exn
    (QCheck2.Test.make ~count:400 ~name:"check never raises" gen (fun text ->
         ignore (check_text text);
         true))
