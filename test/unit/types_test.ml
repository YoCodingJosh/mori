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
  [%expect
    {|
    hole[H0001]: `todo` needs a value of type `Light`
      --> ../../examples/traffic-light.mori:86:5
       |
    86 |     todo
       |     ^^^^ expected Light
       = in scope: light: Light
       = candidates: light.next(), Red, Green, Yellow, FlashingRed

    38 files
    |}]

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
    warning[W0007]: this does nothing, since its value is never used
     --> /p/main.mori:1:22
      |
    1 | fn noisy(_ n: Int) { n + 1 }
      |                      ^^^^^ only gives a value
      = note: use the value or remove it, or drop it on purpose with `let _ = ...`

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

    warning[W0007]: this does nothing, since its value is never used
     --> /p/main.mori:7:21
      |
    7 |   let c = if flag { 1 }
      |                     ^ only gives a value
      = note: use the value or remove it, or drop it on purpose with `let _ = ...`

    warning[W0007]: this does nothing, since its value is never used
     --> /p/main.mori:8:13
      |
    8 |   if flag { 1 } else { "one" }
      |             ^ only gives a value
      = note: use the value or remove it, or drop it on purpose with `let _ = ...`

    warning[W0007]: this does nothing, since its value is never used
     --> /p/main.mori:8:24
      |
    8 |   if flag { 1 } else { "one" }
      |                        ^^^^^ only gives a value
      = note: use the value or remove it, or drop it on purpose with `let _ = ...`

    warning[W0007]: this does nothing, since its value is never used
      --> /p/main.mori:10:13
       |
    10 |     true -> 1
       |             ^ only gives a value
       = note: use the value or remove it, or drop it on purpose with `let _ = ...`

    warning[W0007]: this does nothing, since its value is never used
      --> /p/main.mori:11:14
       |
    11 |     false -> "two"
       |              ^^^^^ only gives a value
       = note: use the value or remove it, or drop it on purpose with `let _ = ...`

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
       = note: end it with `return`, `finish`, `break`, `continue` or `panic`, since the pattern's names would be unbound after it

    error[E0057]: `for` cannot iterate an integer
      --> /p/main.mori:13:10
       |
    13 | for x in 5 {}
       |          ^ expected a `List`, a `Range` or a `Stream`
       = note: `for` iterates a list's elements, a range's integers or a stream's values (D0020, D0032, D0169)

    1:4 walk: (List[String]) -> Int
    1:11 xs: List[String]
    2:8 i: Int
    2:11 x: String
    6:7 n: Int
    7:9 f: [A] () -> A
    10:12 first: String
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

(** {1 Step 2: data} *)

let%expect_test "variants: constructors are functions of their fields, and patterns take them apart"
    =
  types
    {|type Shape =
  | Circle(radius: Float)
  | Rect(w: Float, h: Float)
  | Dot
type Pair[A, B] = | Pair(A, B)
fn area(_ s: Shape) -> Float {
  match s {
    Circle(r) -> r * r
    Rect(w, h) -> w * h
    Dot -> 0.0
  }
}
let c = Circle(2.0)
let r = Rect(1.0, h: 2.0)
let p = Pair(1, "one")
let Pair(n, word) = p
let make = Rect
let none: Int? = None
let ok: Result[Int, String] = Ok(1)
|};
  [%expect
    {|
    6:4 area: (Shape) -> Float
    6:11 s: Shape
    8:12 r: Float
    9:10 w: Float
    9:13 h: Float
    13:5 c: Shape
    14:5 r: Shape
    15:5 p: Pair[Int, String]
    16:10 n: Int
    16:13 word: String
    17:5 make: (Float, Float) -> Shape
    18:5 none: Int?
    19:5 ok: Result[Int, String]
    |}]

let%expect_test "a constructor pattern matches each field" =
  types
    {|type Shape =
  | Circle(radius: Float)
  | Dot
fn size(_ s: Shape) -> Int {
  match s {
    Circle -> 1
    Dot(x) -> 0
  }
}
fn first(_ s: Shape) -> Float {
  match s {
    Circle(r, extra) -> r
    Dot -> 0.0
  }
}
|};
  [%expect
    {|
    error[E0072]: `Circle` has 1 field, but the pattern gives 0
     --> /p/main.mori:6:5
      |
    6 |     Circle -> 1
      |     ^^^^^^
      = note: a constructor pattern matches each field; `_` ignores one
      = help: match its fields: `(_)`

    error[E0072]: `Dot` has 0 fields, but the pattern gives 1
     --> /p/main.mori:7:5
      |
    7 |     Dot(x) -> 0
      |     ^^^^^^
      = note: a constructor pattern matches each field; `_` ignores one
      = help: remove the parentheses

    error[E0072]: `Circle` has 1 field, but the pattern gives 2
      --> /p/main.mori:12:5
       |
    12 |     Circle(r, extra) -> r
       |     ^^^^^^^^^^^^^^^^
       = note: a constructor pattern matches each field; `_` ignores one

    4:4 size: (Shape) -> Int
    4:11 s: Shape
    7:9 x: _
    10:4 first: (Shape) -> Float
    10:12 s: Shape
    12:12 r: _
    12:15 extra: _
    |}]

let%expect_test "records: literals give every field, updates copy the rest, reads take a field" =
  types
    {|type Point = { x: Int, y: Int }
type Box[T] = { items: List[T], label: String }
let p = Point { x: 1, y: 2 }
let q = { ..p, y: 5 }
let x = q.x
let b = Box { items: [1.5], label: "floats" }
let first = b.items
let e = Box { items: [], label: "empty" }
let typed: Point = { x: 0, y: 0 }
fn origin() -> Point { { x: 0, y: 0 } }
fn shift(_ p: Point, by dx: Int) -> Point {
  let x = p.x + dx
  { ..p, x }
}
|};
  [%expect
    {|
    3:5 p: Point
    4:5 q: Point
    5:5 x: Int
    6:5 b: Box[Float]
    7:5 first: List[Float]
    8:5 e: [A] Box[A]
    9:5 typed: Point
    10:4 origin: () -> Point
    11:4 shift: (Point, Int) -> Point
    11:12 p: Point
    11:25 dx: Int
    12:7 x: Int
    |}]

let%expect_test "record errors: missing, unknown and misplaced fields" =
  types
    {|type Point = { x: Int, y: Int }
let a = Point { x: 1 }
let p = Point { x: 1, y: 2 }
let b = { ..p, z: 3 }
let c = p.z
let d = 5.name
let e = { x: 1, y: 2 }
let f = { ..5, x: 1 }
let g = Point { x: "one", y: 2 }
|};
  [%expect
    {|
    error[E0067]: `Point` is missing field `y`
     --> /p/main.mori:2:9
      |
    2 | let a = Point { x: 1 }
      |         ^^^^^
      = note: a record literal gives every field; `{ ..base, field: value }` copies the rest

    error[E0050]: `Point` has no field `z`
     --> /p/main.mori:4:16
      |
    4 | let b = { ..p, z: 3 }
      |                ^
      = note: its fields are `x`, `y`

    error[E0050]: `Point` has no field `z`
     --> /p/main.mori:5:11
      |
    5 | let c = p.z
      |           ^
      = note: its fields are `x`, `y`

    error[E0050]: an integer has no field `name`
     --> /p/main.mori:6:11
      |
    6 | let d = 5.name
      |           ^^^^
      = note: only records have fields; a method call takes parentheses: `x.name()`

    error[E0068]: cannot tell which record type this builds
     --> /p/main.mori:7:9
      |
    7 | let e = { x: 1, y: 2 }
      |         ^^^^^^^^^^^^^^
      = note: `{ field: value }` builds the record type its place expects (D0004); elsewhere, name the type: `Point { x: 1 }`
      = help: write `Point {`

    error[E0057]: expected a record, found an integer
     --> /p/main.mori:8:13
      |
    8 | let f = { ..5, x: 1 }
      |             ^ the base of a record update
      = note: `{ ..base, field: value }` copies a record with some fields changed

    error[E0057]: expected `Int`, found `String`
     --> /p/main.mori:9:20
      |
    9 | let g = Point { x: "one", y: 2 }
      |                    ^^^^^ expected `Int`

    2:5 a: Point
    3:5 p: Point
    4:5 b: Point
    5:5 c: _
    6:5 d: _
    7:5 e: _
    8:5 f: _
    9:5 g: Point
    |}]

let%expect_test "`?` unwraps an option or a result, and returns the failure as it is" =
  types
    {|type Problem = | Bad(String)
fn parse(_ text: String) -> Result[Int, Problem] { Err(Bad(text)) }
fn find(_ key: String) -> Int? { None }
fn sum(_ a: String, _ b: String) -> Result[Int, Problem] {
  let x = parse(a)?
  let y = parse(b)?
  Ok(x + y)
}
fn look(_ key: String) -> String? {
  let n = find(key)?
  Some("#{n}")
}
fn mixed(_ key: String) -> Result[Int, Problem] {
  let n = find(key)?
  Ok(n)
}
fn plain(_ key: String) -> Int {
  let n = parse(key)?
  n
}
fn number(_ n: Int) -> Int? {
  Some(n?)
}
fn other(_ text: String) -> Result[Int, String] {
  let n = parse(text)?
  Ok(n)
}
let top = parse("1")?
let block = { parse("2")? }
|};
  [%expect
    {|
    error[E0070]: `?` on an `Option` in a function that returns `Result[Int, Problem]`
      --> /p/main.mori:14:11
       |
    14 |   let n = find(key)?
       |           ^^^^^^^^^^
       = note: `?` returns a `None` or an `Err` from the function as it is (design: No null, no exceptions)
       = note: turn the option into a result first, with `match` or `let ... else`

    error[E0070]: `?` on a `Result` in a function that returns `Int`
      --> /p/main.mori:18:11
       |
    18 |   let n = parse(key)?
       |           ^^^^^^^^^^^
       = note: `?` returns a `None` or an `Err` from the function as it is (design: No null, no exceptions)
       = note: a function that uses `?` returns an `Option` or a `Result`

    error[E0069]: `?` needs an `Option` or a `Result`, found `Int`
      --> /p/main.mori:22:8
       |
    22 |   Some(n?)
       |        ^^
       = note: `?` returns a `None` or an `Err` from the function as it is (design: No null, no exceptions)
       = help: remove the `?`

    error[E0057]: expected `String`, found `Problem`
      --> /p/main.mori:25:11
       |
    25 |   let n = parse(text)?
       |           ^^^^^^^^^^^ expected `String`
       = note: `?` passes the error on unchanged; convert it first with `.map_err(...)`

    error[E0070]: `?` on a `Result` in code that is not in a function
      --> /p/main.mori:28:11
       |
    28 | let top = parse("1")?
       |           ^^^^^^^^^^^
       = note: `?` returns a `None` or an `Err` from the function as it is (design: No null, no exceptions)
       = note: a function that uses `?` returns an `Option` or a `Result`

    error[E0057]: expected `Result[_, Problem]`, found `Int`
      --> /p/main.mori:29:15
       |
    29 | let block = { parse("2")? }
       |               ^^^^^^^^^^^ expected `Result[_, Problem]`

    2:4 parse: (String) -> Result[Int, Problem]
    2:12 text: String
    3:4 find: (String) -> Int?
    3:11 key: String
    4:4 sum: (String, String) -> Result[Int, Problem]
    4:10 a: String
    4:23 b: String
    5:7 x: Int
    6:7 y: Int
    9:4 look: (String) -> String?
    9:11 key: String
    10:7 n: Int
    13:4 mixed: (String) -> Result[Int, Problem]
    13:12 key: String
    14:7 n: Int
    17:4 plain: (String) -> Int
    17:12 key: String
    18:7 n: Int
    21:4 number: (Int) -> Int?
    21:13 n: Int
    24:4 other: (String) -> Result[Int, String]
    24:12 text: String
    25:7 n: Int
    28:5 top: Int
    29:5 block: [A] () -> Result[A, Problem]
    |}]

let%expect_test "`?.` reads through an option, and `??` gives a default" =
  types
    {|type Address = { city: String, zip: String? }
type Customer = { address: Address? }
type Order = { customer: Customer? }
fn city(_ o: Order) -> String {
  o.customer?.address?.city ?? "unknown"
}
fn zip(_ o: Order) -> String? { o.customer?.address?.zip }
fn plain(_ a: Address) -> String { a?.city }
fn fallback(_ n: Int) -> Int { n ?? 0 }
fn chained(_ a: Int?, _ b: Int?) -> Int { a ?? b ?? 0 }
fn wrong(_ a: Int?) -> Int { a ?? "zero" }
|};
  [%expect
    {|
    error[E0071]: `?.` needs an optional value, found `Address`
     --> /p/main.mori:8:36
      |
    8 | fn plain(_ a: Address) -> String { a?.city }
      |                                    ^
      = note: a value of type `T?` may be `None`; other values are always there
      = help: use `.`

    error[E0071]: `??` needs an optional value, found `Int`
     --> /p/main.mori:9:32
      |
    9 | fn fallback(_ n: Int) -> Int { n ?? 0 }
      |                                ^
      = note: a value of type `T?` may be `None`; other values are always there
      = help: remove the `??` and its default

    error[E0057]: expected `Int`, found `String`
      --> /p/main.mori:11:35
       |
    11 | fn wrong(_ a: Int?) -> Int { a ?? "zero" }
       |                                   ^^^^^^ expected `Int`

    4:4 city: (Order) -> String
    4:11 o: Order
    7:4 zip: (Order) -> String?
    7:10 o: Order
    8:4 plain: (Address) -> String
    8:12 a: Address
    9:4 fallback: (Int) -> Int
    9:15 n: Int
    10:4 chained: (Int?, Int?) -> Int
    10:14 a: Int?
    10:25 b: Int?
    11:4 wrong: (Int?) -> Int
    11:12 a: Int?
    |}]

(** {1 Step 3: patterns} *)

let diagnostics_only ?files text =
  let r, c = check_text ?files text in
  print_string (render r (diagnostics r c))

let%expect_test "a `match` covers every value, and names what it misses" =
  diagnostics_only
    {|type Shape =
  | Circle(Float)
  | Rect(Float, Float)
  | Dot
fn area(_ s: Shape) -> Float {
  match s {
    Circle(r) -> r * r
    Rect(w, h) -> w * h
  }
}
fn both(_ a: Bool, _ b: Bool) -> Int {
  match (a, b) {
    (true, true) -> 1
    (false, _) -> 0
  }
}
fn nested(_ s: Shape?) -> Int {
  match s {
    Some(Circle(_)) -> 1
    None -> 0
  }
}
fn number(_ n: Int) -> String {
  match n {
    0 -> "zero"
    1 -> "one"
  }
}
fn fine(_ r: Result[Shape, String]) -> Int {
  match r {
    Ok(Circle(_)) -> 1
    Ok(Rect(_, _)) -> 2
    Ok(Dot) -> 3
    Err(_) -> 4
  }
}
|};
  [%expect
    {|
    error[E0073]: `match` does not cover `Dot`
     --> /p/main.mori:6:9
      |
    6 |   match s {
      |         ^ not every value has an arm
      = note: `match` has an arm for every value (design: Data); `todo` marks one still to write
      = help: add an arm for each

    error[E0073]: `match` does not cover `(true, false)`
      --> /p/main.mori:12:9
       |
    12 |   match (a, b) {
       |         ^^^^^^ not every value has an arm
       = note: `match` has an arm for every value (design: Data); `todo` marks one still to write
       = help: add an arm for each

    error[E0073]: `match` does not cover `Some(Rect(_, _))` and `Some(Dot)`
      --> /p/main.mori:18:9
       |
    18 |   match s {
       |         ^ not every value has an arm
       = note: `match` has an arm for every value (design: Data); `todo` marks one still to write
       = help: add an arm for each

    error[E0073]: `match` does not cover `_`
      --> /p/main.mori:24:9
       |
    24 |   match n {
       |         ^ not every value has an arm
       = note: `match` has an arm for every value (design: Data); `todo` marks one still to write
       = help: add an arm for each
    |}]

let%expect_test "an arm that earlier arms cover never matches" =
  diagnostics_only
    {|fn sign(_ n: Int) -> Int {
  match n {
    0 -> 0
    x -> 1
    0 -> 2
  }
}
fn flags(_ p: (Bool, Bool)) -> Int {
  match p {
    (true, _) -> 1
    (false, _) -> 0
    (true, true) -> 2
  }
}
|};
  [%expect
    {|
    warning[W0002]: this arm never matches
     --> /p/main.mori:5:5
      |
    5 |     0 -> 2
      |     ^ the arms before it match every value it does
      = help: remove the arm

    warning[W0002]: this arm never matches
      --> /p/main.mori:12:5
       |
    12 |     (true, true) -> 2
       |     ^^^^^^^^^^^^ the arms before it match every value it does
       = help: remove the arm
    |}]

let%expect_test "a catch-all over this package's variant type draws a warning (D0019)" =
  diagnostics_only
    {|type Token =
  | Plus
  | Minus
  | Star
  | Number(Int)
fn describe(_ t: Token) -> String {
  match t {
    Plus -> "plus"
    _ -> "other"
  }
}
fn named(_ t: Token) -> String {
  match t {
    Number(n) -> "#{n}"
    other -> "op"
  }
}
fn optional(_ t: Token?) -> Bool {
  match t {
    Some(Plus) -> true
    _ -> false
  }
}
fn text(_ s: String) -> Int {
  match s {
    "a" -> 1
    _ -> 0
  }
}
|};
  [%expect
    {|
    warning[W0003]: a catch-all arm over `Token` would hide a new variant
     --> /p/main.mori:9:5
      |
    9 |     _ -> "other"
      |     ^ this covers `Minus`, `Star` and `Number(_)`
      = note: when `Token` gains a variant, a `match` that names each one stops compiling until it handles the new one; a catch-all takes it silently (D0019)
      = help: write an arm for each

    warning[W0003]: a catch-all arm over `Token` would hide a new variant
      --> /p/main.mori:15:5
       |
    15 |     other -> "op"
       |     ^^^^^ this covers `Plus`, `Minus` and `Star`
       = note: when `Token` gains a variant, a `match` that names each one stops compiling until it handles the new one; a catch-all takes it silently (D0019)
    |}]

let%expect_test "`let`, `var`, `for` and block parameters take patterns that cannot fail (D0016)" =
  diagnostics_only
    {|type Money = | Money(Int)
type Shape = | Circle(Float) | Dot
fn f(_ m: Money, _ s: Shape, _ xs: List[Int?], _ o: Int?) -> Int {
  let Money(amount) = m
  let (a, b) = (1, 2)
  let Circle(r) = s
  var Some(n) = o
  for Some(x) in xs {}
  let g = { Circle(r) -> r }
  amount
}
|};
  [%expect
    {|
    error[E0074]: `let` needs a pattern that cannot fail
     --> /p/main.mori:6:7
      |
    6 |   let Circle(r) = s
      |       ^^^^^^^^^ this does not match `Dot`
      = note: `let`, `var`, `for` and block parameters bind names, tuples and the one constructor of a type; a pattern that can fail belongs in `match`, `if let` or `let ... else` (D0016)
      = help: write `let ... else`

    error[E0074]: `var` needs a pattern that cannot fail
     --> /p/main.mori:7:7
      |
    7 |   var Some(n) = o
      |       ^^^^^^^ this does not match `None`
      = note: `let`, `var`, `for` and block parameters bind names, tuples and the one constructor of a type; a pattern that can fail belongs in `match`, `if let` or `let ... else` (D0016)

    error[E0074]: `for` needs a pattern that cannot fail
     --> /p/main.mori:8:7
      |
    8 |   for Some(x) in xs {}
      |       ^^^^^^^ this does not match `None`
      = note: `let`, `var`, `for` and block parameters bind names, tuples and the one constructor of a type; a pattern that can fail belongs in `match`, `if let` or `let ... else` (D0016)

    error[E0074]: a block parameter needs a pattern that cannot fail
     --> /p/main.mori:9:13
      |
    9 |   let g = { Circle(r) -> r }
      |             ^^^^^^^^^ this does not match `Dot`
      = note: `let`, `var`, `for` and block parameters bind names, tuples and the one constructor of a type; a pattern that can fail belongs in `match`, `if let` or `let ... else` (D0016)
    |}]

(** {1 Step 4: protocols} *)

let rec evidence_text = function
  | Proto.By_impl (i, []) -> describe_impl i
  | By_impl (i, subs) ->
      describe_impl i ^ " given " ^ String.concat ", " (List.map evidence_text subs)
  | By_bound p -> "the bound on " ^ p.name
  | Assumed -> "assumed"

and describe_impl (i : Proto.impl) =
  let target = Ty_print.to_string ~here:"main" i.target in
  match i.source with
  | Written _ -> "impl for " ^ target
  | Derived _ -> "derived for " ^ target
  | Built_in -> "built in for " ^ target

(* Prints the diagnostics, then how each protocol need in the main file was met. *)
let evidence text =
  let r, c = check_text text in
  print_string (render r (diagnostics r c));
  let src = r.main.src in
  let rows =
    Hashtbl.fold
      (fun (file, offset) (_, (protocol : Mori_resolve.Def.t), ev) acc ->
        if file = src.id then
          let p = Source.position src offset in
          ( (p.line, p.column, protocol.name),
            Printf.sprintf "%d:%d %s: %s" p.line p.column protocol.name (evidence_text ev) )
          :: acc
        else acc)
      c.env.evidence []
  in
  List.iter (fun (_, row) -> print_endline row) (List.sort compare rows)

let%expect_test "operators, interpolation and bounds find their impls, and record how" =
  evidence
    {|type Money = | Money(Int)
impl Add for Money {
  fn plus(self, other: Money) -> Money {
    let Money(a) = self
    let Money(b) = other
    Money(a + b)
  }
}
impl Multiply[Int] for Money {
  fn times(self, factor: Int) -> Money {
    let Money(a) = self
    Money(a * factor)
  }
}
impl Show for Money {
  fn show(self) -> String { "money" }
}
type Point = { x: Int, y: Int } derive(Eq)
fn same[T: Eq](_ a: T, _ b: T) -> Bool { a == b }
fn total(_ m: Money) -> Money { m + m * 3 }
fn text(_ m: Money, _ xs: List[Int]) -> String { "#{m} #{xs} #{(1, true)}" }
fn points(_ p: Point) -> Bool { same(p, p) && [p] == [p] }
|};
  [%expect
    {|
    18:19 Eq: built in for Int
    18:27 Eq: built in for Int
    19:44 Eq: the bound on T
    20:35 Add: impl for Money
    20:39 Multiply: impl for Money
    21:53 Show: impl for Money
    21:58 Show: built in for List[T] given built in for Int
    21:64 Show: built in for (Int, Bool) given built in for Int, built in for Bool
    22:33 Eq: derived for Point
    22:51 Eq: built in for List[T] given derived for Point
    |}]

let%expect_test "a type without the protocol a need names is an error, with a derive to add" =
  diagnostics_only
    {|type Point = { x: Int, y: Int }
type Shape = | Dot derive(Eq)
fn show_it(_ p: Point) -> String { "#{p}" }
fn compare(_ a: Point, _ b: Point) -> Bool { a == b }
fn add(_ a: Point, _ b: Point) -> Point { a + b }
fn order(_ a: Shape, _ b: Shape) -> Bool { a < b }
fn dedup[T: Eq](_ xs: List[T]) -> List[T] { xs }
fn unbounded[T](_ a: T, _ b: T) -> Bool { a == b }
let pts = dedup([Point { x: 1, y: 2 }])
let fns = [{ 1 }] == [{ 2 }]
|};
  [%expect
    {|
    error[E0075]: `Point` does not implement `Show`
     --> /p/main.mori:3:39
      |
    3 | fn show_it(_ p: Point) -> String { "#{p}" }
      |                                       ^ `#{...}` shows its value with `Show` (D0017)
      = help: derive `Show`

    error[E0075]: `Point` does not implement `Eq`
     --> /p/main.mori:4:48
      |
    4 | fn compare(_ a: Point, _ b: Point) -> Bool { a == b }
      |                                                ^^ `==` compares with `Eq` (D0045)
      = help: derive `Eq`

    error[E0075]: `Point` does not implement `Add`
     --> /p/main.mori:5:45
      |
    5 | fn add(_ a: Point, _ b: Point) -> Point { a + b }
      |                                             ^ `+` calls `Add` (D0045)

    error[E0075]: `Shape` does not implement `Ord`
     --> /p/main.mori:6:46
      |
    6 | fn order(_ a: Shape, _ b: Shape) -> Bool { a < b }
      |                                              ^ `<` compares with `Ord` (D0045)
      = help: derive `Ord`

    error[E0075]: `T` does not implement `Eq`
     --> /p/main.mori:8:45
      |
    8 | fn unbounded[T](_ a: T, _ b: T) -> Bool { a == b }
      |                                             ^^ `==` compares with `Eq` (D0045)
      = note: a type parameter has only the protocols its bounds name: `[T: Eq]`

    error[E0075]: `Point` does not implement `Eq`
     --> /p/main.mori:9:11
      |
    9 | let pts = dedup([Point { x: 1, y: 2 }])
      |           ^^^^^ `dedup` needs `T: Eq`
      = help: derive `Eq`

    error[E0075]: `() -> _` does not implement `Eq`
      --> /p/main.mori:10:19
       |
    10 | let fns = [{ 1 }] == [{ 2 }]
       |                   ^^ `==` compares with `Eq` (D0045)
       = note: `List[() -> _]` implements `Eq` only when `() -> _` does
    |}]

let%expect_test "impls give each method their protocol declares, as it declares it" =
  diagnostics_only
    {|protocol Measured {
  fn area(self) -> Float
  fn label(self) -> String { "shape" }
  fn scaled(self, by factor: Float) -> Self
}
type Square = | Square(Float)
impl Measured for Square {
  fn area(self) -> Int { 1 }
  fn aera(self) -> Float { 1.0 }
}
type Circle = | Circle(Float)
impl Measured for Circle {
  fn area(self) -> Float { 1.0 }
  fn scaled(self, factor: Float) -> Circle { self }
}
impl Show for Int {
  fn show(self) -> String { "int" }
}
impl Measured for Circle {
  fn area(self) -> Float { 2.0 }
  fn scaled(self, by factor: Float) -> Circle { self }
}
impl Square for Circle {}
fn f[T: Square](_ t: T) -> T { t }
|};
  [%expect
    {|
    error[E0077]: this `impl` of `Measured` is missing `scaled`
     --> /p/main.mori:7:6
      |
    7 | impl Measured for Square {
      |      ^^^^^^^^
      = note: an `impl` writes each method its protocol declares without a body
      = help: add the missing methods

    error[E0079]: `area` does not match its declaration in `Measured`
     --> /p/main.mori:8:6
      |
    8 |   fn area(self) -> Int { 1 }
      |      ^^^^
      = note: `Measured` declares `fn area(self) -> Float`

    error[E0078]: `aera` is not a method of `Measured`
     --> /p/main.mori:9:6
      |
    9 |   fn aera(self) -> Float { 1.0 }
      |      ^^^^ did you mean `area`?
      = note: an `impl` holds its protocol's methods; put other methods in an `extend` block (D0038)
      = help: use `area`

    error[E0079]: `scaled` does not match its declaration in `Measured`
      --> /p/main.mori:14:6
       |
    14 |   fn scaled(self, factor: Float) -> Circle { self }
       |      ^^^^^^
       = note: `Measured` declares `fn scaled(self, by factor: Float) -> Circle`

    error[E0080]: this package owns neither `Show` nor `Int`
      --> /p/main.mori:16:15
       |
    16 | impl Show for Int {
       |               ^^^
       = note: an `impl` belongs to the package that defines its protocol or its type, so two packages cannot both implement one protocol for one type

    error[E0081]: `Circle` already implements `Measured`
      --> /p/main.mori:19:19
       |
    12 | impl Measured for Circle {
       |                   ------ first implemented here
    19 | impl Measured for Circle {
       |                   ^^^^^^
       = note: a type implements a protocol once for each argument (D0044)

    error[E0082]: `Square` is a type, not a protocol
      --> /p/main.mori:23:6
       |
    23 | impl Square for Circle {}
       |      ^^^^^^
       = note: `impl P for T` implements a protocol `P`

    error[E0082]: `Square` is a type, not a protocol
      --> /p/main.mori:24:9
       |
    24 | fn f[T: Square](_ t: T) -> T { t }
       |         ^^^^^^
       = note: a type parameter's bounds name protocols: `[T: Ord]`
    |}]

let%expect_test "a need on a type nothing fixes waits for a use, and is an error if none comes" =
  types
    {|fn f() -> Bool {
  let eq = { a, b -> a == b }
  eq("x", "y")
}
fn g() -> Bool {
  let eq = { a, b -> a == b }
  true
}
|};
  [%expect
    {|
    error[E0076]: cannot tell which type's `Eq` to use here
     --> /p/main.mori:6:24
      |
    6 |   let eq = { a, b -> a == b }
      |                        ^^ `==` compares with `Eq` (D0045)
      = note: nothing here fixes the type; give a binding or a parameter its type

    1:4 f: () -> Bool
    2:7 eq: (String, String) -> Bool
    2:14 a: String
    2:17 b: String
    5:4 g: () -> Bool
    6:7 eq: (_, _) -> Bool
    6:14 a: _
    6:17 b: _
    |}]

(** {1 Step 5: methods, captures and binaries} *)

let%expect_test "an http method outside the list is `Other`, which a match must cover (D0050)" =
  diagnostics_only
    {|import std/http.{Method, Get, Post, Put, Patch, Delete, Head, Options}
fn name(m: Method) -> String {
  match m {
    Get -> "GET"
    Post -> "POST"
    Put -> "PUT"
    Patch -> "PATCH"
    Delete -> "DELETE"
    Head -> "HEAD"
    Options -> "OPTIONS"
  }
}
|};
  [%expect
    {|
    error[E0073]: `match` does not cover `http.Other(_)`
     --> /p/main.mori:3:9
      |
    3 |   match m {
      |         ^ not every value has an arm
      = note: `match` has an arm for every value (design: Data); `todo` marks one still to write
      = help: add an arm for each
    |}]

let%expect_test "`Self` in an extend block is the extended type, arguments and all (D0044)" =
  types
    {|extend List[Int] {
  fn doubled(self) -> Self {
    self.map { it * 2 }
  }
}
extend Map[K, V] {
  fn merged[K: Eq](self, with other: Self) -> Self {
    var all = self
    for (k, v) in other.entries() { all[k] = v }
    all
  }
}
let d = [1, 2].doubled()
let m = %{ "a" => 1 }.merged(with: %{ "b" => 2 })
|};
  [%expect
    {|
    2:6 doubled: (List[Int]) -> List[Int]
    2:14 self: List[Int]
    7:6 merged: [K, V] (Map[K, V], Map[K, V]) -> Map[K, V]
    7:20 self: Map[K, V]
    7:31 other: Map[K, V]
    8:9 all: Map[K, V]
    9:10 k: K
    9:13 v: V
    13:5 d: List[Int]
    14:5 m: Map[String, Int]
    |}]

let%expect_test "a method is found through its receiver's type, and labels pick among them" =
  types
    {|type Stack = { items: List[Int] }
fn Stack.top(self) -> Int? { self.items.last() }
fn Stack.push(var self, _ n: Int) { self.items.append(n) }
fn Stack.peek(self, at index: Int) -> Int? { self.items.get(index) }
fn Stack.peek(self, from_top depth: Int) -> Int? { self.items.get(self.items.length() - depth) }
fn f() -> Int {
  var s = Stack { items: [] }
  s.push(1)
  let words = "a b".split(" ").map { it.length() }
  let firsts = [[1], [2]].flatten()
  let joined = ["a"].join(", ")
  s.peek(at: 0) ?? s.peek(from_top: 1) ?? 0
}
|};
  [%expect
    {|
    2:10 top: (Stack) -> Int?
    2:14 self: Stack
    3:10 push: (Stack, Int) -> ()
    3:15 self: Stack
    3:27 n: Int
    4:10 peek: (Stack, Int) -> Int?
    4:15 self: Stack
    4:24 index: Int
    5:10 peek: (Stack, Int) -> Int?
    5:15 self: Stack
    5:30 depth: Int
    6:4 f: () -> Int
    7:7 s: Stack
    9:7 words: List[Int]
    10:7 firsts: List[Int]
    11:7 joined: String
    |}]

let%expect_test
    "methods of a generic type see its parameters, and may restate them with bounds (D0066)" =
  types
    {|type Box[T] = | Box(T)
fn Box.get(self) -> T {
  let Box(x) = self
  x
}
fn Box.holds[T: Eq](self, _ x: T) -> Bool { self.get() == x }
type Opaque = | Opaque
fn f(b: Box[Int]) -> Bool { b.holds(b.get()) }
fn g(b: Box[Opaque]) -> Bool { b.holds(Opaque) }
fn h(xs: List[Int], ys: List[Float]) -> Float { xs.sum().to_float() + ys.sum() }
|};
  [%expect
    {|
    error[E0075]: `Opaque` does not implement `Eq`
     --> /p/main.mori:9:34
      |
    9 | fn g(b: Box[Opaque]) -> Bool { b.holds(Opaque) }
      |                                  ^^^^^ `holds` needs `T: Eq`
      = help: derive `Eq`

    2:8 get: [T] (Box[T]) -> T
    2:12 self: Box[T]
    3:11 x: T
    6:8 holds: [T] (Box[T], T) -> Bool
    6:21 self: Box[T]
    6:29 x: T
    8:4 f: (Box[Int]) -> Bool
    8:6 b: Box[Int]
    9:4 g: (Box[Opaque]) -> Bool
    9:6 b: Box[Opaque]
    10:4 h: (List[Int], List[Float]) -> Float
    10:6 xs: List[Int]
    10:21 ys: List[Float]
    |}]

let%expect_test "method errors: unknown, mislabeled, on an unknown type, or changing a non-place" =
  diagnostics_only
    {|type P = { x: Int, f: (Int) -> Int }
fn P.bump(var self) { self.x += 1 }
fn P.get(self) -> Int { self.x }
fn f(p: P) -> Int {
  let n = p.gte()
  let m = p.x()
  let s = "a".replace("b", by: "c")
  let q = P { x: 1, f: { it } }
  q.bump()
  P { x: 1, f: { it } }.bump()
  let g = { v -> v.size() }
  1.lenght()
}
|};
  [%expect
    {|
    error[E0083]: `P` has no method `gte`
     --> /p/main.mori:5:13
      |
    5 |   let n = p.gte()
      |             ^^^ did you mean `get`?
      = help: use `get`

    error[E0083]: `P` has no method `x`
     --> /p/main.mori:6:13
      |
    6 |   let m = p.x()
      |             ^
      = note: `x` is a field, not a method; read it without parentheses

    error[E0048]: no method `replace` of `String` takes the labels `(_:by:)`
     --> /p/main.mori:7:15
      |
    7 |   let s = "a".replace("b", by: "c")
      |               ^^^^^^^
      = note: the candidates are `replace(_:with:)`, `replace(matches:with:)`
      = help: call `replace(_:with:)`

    error[E0061]: `q` is not a `var`, so `bump` cannot change it
     --> /p/main.mori:9:3
      |
    8 |   let q = P { x: 1, f: { it } }
      |       - bound here
    9 |   q.bump()
      |   ^ `bump` takes `var self`
      = help: bind it with `var`

    error[E0085]: `bump` changes its receiver, but this value is not stored anywhere
      --> /p/main.mori:10:3
       |
    10 |   P { x: 1, f: { it } }.bump()
       |   ^^^^^^^^^^^^^^^^^^^^^ a temporary value
       = note: a `var self` method changes a place: a `var` binding, an actor's `state` field or `self` in a `var self` method, then any fields and indexes (D0029); bind the value with `var` first

    error[E0084]: cannot tell the type of the value `.size()` is used on
      --> /p/main.mori:11:18
       |
    11 |   let g = { v -> v.size() }
       |                  ^ its type is not known yet here
       = note: methods, fields and indexes are found through the value's type, so that type must be known where they are used; give the binding that holds it a type, or pass a block where a function type is expected

    error[E0083]: `Int` has no method `lenght`
      --> /p/main.mori:12:5
       |
    12 |   1.lenght()
       |     ^^^^^^
    |}]

let%expect_test "protocol methods: through an impl, a bound, or `Self` in a default" =
  diagnostics_only
    {|protocol Area {
  fn area(self) -> Float
  fn double(self) -> Float { self.area() * 2.0 }
}
type Sq = { side: Float }
impl Area for Sq {
  fn area(self) -> Float { self.side * self.side }
}
fn total[T: Area](_ xs: List[T]) -> Float { xs.map { it.area() }.sum() }
fn f(s: Sq) -> Float { s.double() + total([s]) + 1.0.area() }
|};
  [%expect
    {|
    error[E0083]: `Float` has no method `area`
      --> /p/main.mori:10:54
       |
    10 | fn f(s: Sq) -> Float { s.double() + total([s]) + 1.0.area() }
       |                                                      ^^^^
    |}]

let%expect_test "extensions are methods where their module is visible (D0038)" =
  diagnostics_only
    ~files:
      [
        ( "lib/shout",
          "module Shout\n\nextend String {\n  pub fn shout(self) -> String { self.upper() }\n}\n" );
        ("lib/other", "module Other\n\nimport lib/shout\n");
      ]
    {|import lib/other
fn f() -> String { "a".shout() }
|};
  [%expect
    {|
    error[E0083]: `String` has no method `shout`
     --> /p/main.mori:2:24
      |
    2 | fn f() -> String { "a".shout() }
      |                        ^^^^^
      = note: `lib/shout` adds `shout` in an `extend` block; import it to use it (D0038)
    |}]

let%expect_test "regex captures are typed fields, optional where a match may skip them (D0067)" =
  types
    {|fn f(line: String) -> String? {
  let r = /(?<key>\w+)(?:=(?<value>\w*))?|(?<flag>-\w)/
  let m = r.find(line)?
  let key = m.key
  let value = m.value
  let all = r.find_all(line).map { it.text() }
  let swapped = line.replace(matches: /(?<a>\w)(?<b>\w)/) { "#{it.b}#{it.a}" }
  match line {
    /^(?<word>\w+)(?<rest>.*)?$/ -> Some(word)
    _ -> m.vaule
  }
}
fn first(_ r: Regex, in text: String) -> Match? { r.find(text) }
fn g() -> String? { first(/(?<n>\d+)/, in: "a1")?.n }
fn h(_ m: Match) -> String { m.n }
|};
  [%expect
    {|
    error[E0050]: `Match` has no field `vaule`
      --> /p/main.mori:10:12
       |
    10 |     _ -> m.vaule
       |            ^^^^^ did you mean `value`?
       = note: its fields are `key`, `value`, `flag`
       = help: use `value`

    error[E0050]: `Match` has no field `n`
      --> /p/main.mori:15:32
       |
    15 | fn h(_ m: Match) -> String { m.n }
       |                                ^
       = note: this `Match` comes from whichever regex the caller passes, so its captures are not known here; read them where the regex literal is in view (D0067)

    1:4 f: (String) -> String?
    1:6 line: String
    2:7 r: Regex
    3:7 m: Match
    4:7 key: String?
    5:7 value: String?
    6:7 all: List[String]
    7:7 swapped: String
    9:10 word: String
    9:22 rest: String?
    13:4 first: (Regex, String) -> Match?
    13:12 r: Regex
    13:25 text: String
    14:4 g: () -> String?
    15:4 h: (Match) -> String
    15:8 m: Match
    |}]

let%expect_test "binary patterns bind sized integers and bytes (D0030)" =
  types
    {|fn f(packet: Bytes) -> Int {
  match packet {
    <<0xCA, 0xFE, version: u8, len: u16be, body: bytes(len), rest: bytes>> ->
      version.to_int() + len.to_int() + body.length() + rest.length()
    <<n: i32le, _: bytes>> -> n.to_int()
    <<300, x: u24, _: bytes, y>> -> 0
    _ -> 0
  }
}
fn g(n: Int, tail: Bytes) -> Bytes { <<1, n: u16be, tail: bytes, "x": u8>> }
|};
  [%expect
    {|
    error[E0060]: `300` does not fit in `UInt8`
     --> /p/main.mori:6:7
      |
    6 |     <<300, x: u24, _: bytes, y>> -> 0
      |       ^^^ `UInt8` holds 0 to 255

    error[E0086]: `u24` is not a segment kind
     --> /p/main.mori:6:15
      |
    6 |     <<300, x: u24, _: bytes, y>> -> 0
      |               ^^^
      = note: the kinds are `u8`, `i8`, `u16be` to `i64le`, `bytes(n)` and `bytes` (D0030)

    error[E0087]: `bytes` takes every byte left, so only the last segment can have it
     --> /p/main.mori:6:20
      |
    6 |     <<300, x: u24, _: bytes, y>> -> 0
      |                    ^^^^^^^^
      = note: give it a size, `bytes(n)`, or move it to the end (D0030)

    error[E0057]: a `u8` segment takes an integer, found `String`
      --> /p/main.mori:10:66
       |
    10 | fn g(n: Int, tail: Bytes) -> Bytes { <<1, n: u16be, tail: bytes, "x": u8>> }
       |                                                                  ^^^
       = note: an integer of any type will do; it must fit the segment (D0030)

    1:4 f: (Bytes) -> Int
    1:6 packet: Bytes
    3:19 version: UInt8
    3:32 len: UInt16
    3:44 body: Bytes
    3:62 rest: Bytes
    5:7 n: Int32
    6:12 x: _
    6:30 y: UInt8
    10:4 g: (Int, Bytes) -> Bytes
    10:6 n: Int
    10:14 tail: Bytes
    |}]

(** {1 Step 6: built-in sigils and derives} *)

let%expect_test "the prelude's sigils check their text while compiling (D0024)" =
  let show name check texts =
    List.iter
      (fun text ->
        Printf.printf "~%s\"%s\": %s\n" name text
          (match check text with Ok () -> "ok" | Error message -> message))
      texts
  in
  show "d" Sigils.date
    [
      "2027-01-01";
      "2028-02-29";
      "2027-02-29";
      "1900-02-29";
      "2000-02-29";
      "2027-13-01";
      "2027-04-31";
      "27-1-1";
      "";
    ];
  show "v" Sigils.version
    [ "1.2.0"; "0.0.0"; "1.4.0-rc.1+build.5"; "1.02.0"; "1.2"; "1.2.3-"; "v1.2.3" ];
  show "u" Sigils.url
    [
      "http://localhost:8080/";
      "https://example.com/a?b#c";
      "mailto:ada@example.com";
      "http://[::1]:80/";
      "forest";
      "http://";
      "http://host:99999/";
      "http://a b/";
      "1http://x";
    ];
  [%expect
    {|
    ~d"2027-01-01": ok
    ~d"2028-02-29": ok
    ~d"2027-02-29": `2027-02-29` has no day 29 in month 2
    ~d"1900-02-29": `1900-02-29` has no day 29 in month 2
    ~d"2000-02-29": ok
    ~d"2027-13-01": `2027-13-01` has no month 13
    ~d"2027-04-31": `2027-04-31` has no day 31 in month 4
    ~d"27-1-1": `27-1-1` is not a date written `YYYY-MM-DD`
    ~d"": `` is not a date written `YYYY-MM-DD`
    ~v"1.2.0": ok
    ~v"0.0.0": ok
    ~v"1.4.0-rc.1+build.5": ok
    ~v"1.02.0": `1.02.0` has a leading zero in `02`
    ~v"1.2": `1.2` is not a version written `MAJOR.MINOR.PATCH`
    ~v"1.2.3-": `1.2.3-` is not a version written `MAJOR.MINOR.PATCH`
    ~v"v1.2.3": `v1.2.3` is not a version written `MAJOR.MINOR.PATCH`
    ~u"http://localhost:8080/": ok
    ~u"https://example.com/a?b#c": ok
    ~u"mailto:ada@example.com": ok
    ~u"http://[::1]:80/": ok
    ~u"forest": `forest` has no scheme
    ~u"http://": `http://` has no host
    ~u"http://host:99999/": `http://host:99999/` has no valid port
    ~u"http://a b/": `http://a b/` has a space in it
    ~u"1http://x": `1http://x` has no scheme
    |}]

let%expect_test "a built-in derive needs each field to have the protocol, given the parameters do" =
  diagnostics_only
    {|type Handler = { name: String, run: (Int) -> Int } derive(Show)
type Inner = { n: Int }
type Outer = | Wrap(Inner) | Plain(Int) derive(Eq, Ord)
type Box[T] = | Box(T) | Pair(T, List[T]) derive(Eq, Ord, Show, Json)
type Tree = | Leaf | Node(Tree, Int, Tree) derive(Eq, Show)
opaque type Id = Int derive(Eq, Show)
type Problem = | Bad(Inner) derive(IntoResponse)
fn f(a: Box[Int], b: Tree) -> Bool { a < a && b == b && "#{a}" != "" }
|};
  [%expect
    {|
    error[E0075]: `(Int) -> Int` does not implement `Show`
     --> /p/main.mori:1:37
      |
    1 | type Handler = { name: String, run: (Int) -> Int } derive(Show)
      |                                     ^^^^^^^^^^^^ `derive(Show)` shows each field with `Show`

    error[E0075]: `Inner` does not implement `Ord`
     --> /p/main.mori:3:21
      |
    3 | type Outer = | Wrap(Inner) | Plain(Int) derive(Eq, Ord)
      |                     ^^^^^ `derive(Ord)` orders by each field with `Ord`
      = help: derive `Ord`

    error[E0075]: `Inner` does not implement `Eq`
     --> /p/main.mori:3:21
      |
    3 | type Outer = | Wrap(Inner) | Plain(Int) derive(Eq, Ord)
      |                     ^^^^^ `derive(Eq)` compares each field with `Eq`
      = help: derive `Eq`

    error[E0075]: `Inner` does not implement `Show`
     --> /p/main.mori:7:22
      |
    7 | type Problem = | Bad(Inner) derive(IntoResponse)
      |                      ^^^^^ `derive(IntoResponse)` shows each field with `Show` in its answer (D0050)
      = help: derive `Show`
    |}]

(** {1 Step 7: actors} *)

let%expect_test "a send is a call whatever its handler returns, and `send` a cast (D0041, D0148)" =
  types
    {|protocol Counter {
  on incr(by step: Int) -> Int
}
actor Tally(start: Int): Counter {
  state n: Int = start
  on incr(by step: Int) -> Int {
    n += step
    n
  }
  on reset() { n = 0 }
}
let t = spawn Tally(start: 1)
let called = t.incr(by: 2)
let nothing = t.reset()
let reset = try t.reset()
let resetting = async t.reset()
let sent = send t.incr(by: 1)
let tried = try t.incr(by: 1)
let task = async t.incr(by: 1)
let counter: Ref[Counter] = t
let any: List[Ref[Actor]] = [t, counter]
let via = counter.incr(by: 3)
let waited = task.await()
let all = Task.await_all([async t.incr(by: 1), task])
|};
  [%expect
    {|
    4:13 start: Int
    5:9 n: Int
    6:14 step: Int
    12:5 t: Ref[Tally]
    13:5 called: Int
    14:5 nothing: ()
    15:5 reset: Result[(), CallError]
    16:5 resetting: Task[()]
    17:5 sent: ()
    18:5 tried: Result[Int, CallError]
    19:5 task: Task[Int]
    20:5 counter: Ref[Counter]
    21:5 any: List[Ref[Actor]]
    22:5 via: Int
    23:5 waited: Int
    24:5 all: List[Int]
    |}]

let%expect_test "message errors: unknown handlers and keywords without messages" =
  diagnostics_only
    {|actor Store {
  state items: Map[String, String] = %{}
  on get(_ key: String) -> String? { items.get(key) }
  on put(_ key: String, value: String) { items[key] = value }
  on upgrade(from old: Int) -> State { State { items: %{} } }
}
let s = spawn Store()
let a = s.gte("k")
let b = s.put("k", to: "v")
let c = async s.put("k", to: "v")
let d = send "k".length()
let e = s.upgrade(from: 1)
let f: Ref[Actor] = s
let g = f.get("k")
|};
  [%expect
    {|
    error[E0083]: `Store` has no handler `gte`
     --> /p/main.mori:8:11
      |
    8 | let a = s.gte("k")
      |           ^^^ did you mean `get`?
      = help: use `get`

    error[E0048]: no handler `put` of `Store` takes the labels `(_:to:)`
     --> /p/main.mori:9:11
      |
    9 | let b = s.put("k", to: "v")
      |           ^^^
      = note: it is declared as `put(_:value:)`
      = help: send `put(_:value:)`

    error[E0048]: no handler `put` of `Store` takes the labels `(_:to:)`
      --> /p/main.mori:10:17
       |
    10 | let c = async s.put("k", to: "v")
       |                 ^^^
       = note: it is declared as `put(_:value:)`
       = help: send `put(_:value:)`

    error[E0090]: `send` needs a message to an actor
      --> /p/main.mori:11:14
       |
    11 | let d = send "k".length()
       |              ^^^^^^^^^^^^ not a message
       = note: `send`, `try` and `async` work on a message to an actor's handler, as `try store.get(key)` (D0041)
       = help: remove `send`

    error[E0083]: `Store` has no handler `upgrade`
      --> /p/main.mori:12:11
       |
    12 | let e = s.upgrade(from: 1)
       |           ^^^^^^^
       = note: only the runtime sends `upgrade`, during hot reload (D0053)

    error[E0083]: `Actor` has no handler `get`
      --> /p/main.mori:14:11
       |
    14 | let g = f.get("k")
       |           ^^^
       = note: a `Ref[Actor]` takes no messages; it can be linked, monitored and supervised (D0047)
    |}]

let%expect_test "actors handle their protocols' messages, and `down` when they monitor (D0047)" =
  diagnostics_only
    {|protocol Listener {
  on hear(line: String)
}
actor Member: Listener {
  on hear(line: Int) {}
}
actor Deaf: Listener {
}
actor Watcher {
  on watch(_ r: Ref[Actor]) { monitor(r) }
}
actor Careful {
  on watch(_ r: Ref[Actor]) { monitor(r) }
  on down(watch: Monitor, reason: String) {}
}
let m: Ref[Listener] = spawn Watcher()
|};
  [%expect
    {|
    error[E0091]: `hear` is not the `hear` that `Listener` declares
     --> /p/main.mori:5:6
      |
    5 |   on hear(line: Int) {}
      |      ^^^^ this is `on hear(line: Int)`
      = note: `Listener` declares `on hear(line: String)`

    error[E0091]: `Deaf` does not handle `hear(_:)`, which `Listener` declares
     --> /p/main.mori:7:13
      |
    7 | actor Deaf: Listener {
      |             ^^^^^^^^ declared here
      = note: an actor handles every message of each protocol it declares (D0041)
      = help: add the handlers

    error[E0092]: `Watcher` monitors an actor, but has no `down` handler
      --> /p/main.mori:10:31
       |
    10 |   on watch(_ r: Ref[Actor]) { monitor(r) }
       |                               ^^^^^^^ monitored here
       = note: the runtime sends `down` when a monitored actor ends, and an actor that monitors handles it (D0047)
       = help: add the handler

    error[E0092]: `down` takes the monitor and the reason its actor ended
      --> /p/main.mori:14:6
       |
    14 |   on down(watch: Monitor, reason: String) {}
       |      ^^^^ this is `on down(watch: Monitor, reason: String)`
       = note: the runtime sends `on down(watch: Monitor, reason: ExitReason)` (D0047)

    error[E0057]: expected `Ref[Listener]`, found `Ref[Watcher]`
      --> /p/main.mori:16:24
       |
    16 | let m: Ref[Listener] = spawn Watcher()
       |                        ^^^^^^^^^^^^^^^ expected `Ref[Listener]`
       = note: `Watcher` does not declare `Listener`; an actor converts to the protocols it lists after `:` (D0041)
    |}]

(** {1 Step 8: holes} *)

let%expect_test "holes report their type, the values that fit and candidates (D0069)" =
  diagnostics_only
    {|fn largest[T: Ord](items: List[T], fallback: T) -> T {
  todo
}
fn find(names: List[String], wanted: String) -> String? {
  let wanted = wanted.trim()
  todo
}
type Grid = { cells: List[Int] }
fn Grid.total(self) -> Int {
  let count = self.cells.length()
  todo
}
fn later() {
  let x = todo
}
fn pair() -> (Int, String) {
  todo
}
let name = "forest"
let size: Int = todo
|};
  [%expect
    {|
    hole[H0001]: `todo` needs a value of type `T`
     --> /p/main.mori:2:3
      |
    2 |   todo
      |   ^^^^ expected T
      = in scope: fallback: T

    hole[H0001]: `todo` needs a value of type `String?`
     --> /p/main.mori:6:3
      |
    6 |   todo
      |   ^^^^ expected String?
      = in scope: names: List[String]
      = candidates: names.first(), names.last(), names.max(), names.min(), None

    hole[H0001]: `todo` needs a value of type `Int`
      --> /p/main.mori:11:3
       |
    11 |   todo
       |   ^^^^ expected Int
       = in scope: count: Int, self: Grid
       = candidates: self.total()

    hole[H0001]: `todo` stands for a value whose type nothing here fixes yet
      --> /p/main.mori:14:11
       |
    14 |   let x = todo
       |           ^^^^ any type fits here so far

    hole[H0001]: `todo` needs a value of type `(Int, String)`
      --> /p/main.mori:17:3
       |
    17 |   todo
       |   ^^^^ expected (Int, String)

    hole[H0001]: `todo` needs a value of type `Int`
      --> /p/main.mori:20:17
       |
    20 | let size: Int = todo
       |                 ^^^^ expected Int
       = in scope: name: String
       = candidates: name.length()
    |}]

let%expect_test "holes suggest a var self method only where its receiver can change (D0043)" =
  diagnostics_only
    {|fn pick(items: List[Int], at: Int) -> Int {
  var copy = items
  let get: () -> Int = { todo + at }
  todo
}
|};
  [%expect
    {|
    hole[H0001]: `todo` needs a value of type `Int`
     --> /p/main.mori:3:26
      |
    3 |   let get: () -> Int = { todo + at }
      |                          ^^^^ expected Int
      = in scope: copy: List[Int], at: Int, items: List[Int]
      = candidates: copy.length(), copy.sum(), items.length(), items.sum()

    hole[H0001]: `todo` needs a value of type `Int`
     --> /p/main.mori:4:3
      |
    4 |   todo
      |   ^^^^ expected Int
      = in scope: copy: List[Int], at: Int, items: List[Int]
      = candidates: copy.length(), copy.remove(at: at), copy.sum(), items.length(), items.sum()
    |}]

let%expect_test "a hole whose type is an error is silent, as the error says enough" =
  diagnostics_only {|fn broken() -> Bool {
  let z = "a".nope()
  z == todo
}
|};
  [%expect
    {|
    error[E0083]: `String` has no method `nope`
     --> /p/main.mori:2:15
      |
    2 |   let z = "a".nope()
      |               ^^^^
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
  (* A fix may leave a `todo` to fill in, whose hole is no error. *)
  let left =
    List.filter_map
      (fun (d : Diagnostic.t) -> if Diagnostic.is_error d then Some d.code.id else None)
      (diagnostics r' c')
  in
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
      "type S = | Circle(r: Int) | Dot\n\
       fn f(_ s: S) -> Int {\n\
      \  match s {\n\
      \    Circle -> 1\n\
      \    Dot(x) -> 0\n\
      \  }\n\
       }\n";
      "type P = { width: Int, height: Int }\n\
       let p = P { width: 1, height: 2 }\n\
       let a = p.widht\n\
       let e = { width: 1, height: 2 }\n";
      "type S = | A | B | C\nfn f(_ s: S) -> Int {\n  match s {\n    A -> 1\n  }\n}\n";
      "type S = | A | B | C\nfn f(_ s: S) -> Int {\n  match s {\n    A -> 1\n    _ -> 0\n  }\n}\n";
      "fn f(_ n: Int) -> Int {\n  match n {\n    x -> 1\n    0 -> 2\n  }\n}\n";
      "fn f(_ o: Int?) -> Int {\n  let Some(n) = o\n  n\n}\n";
      "type P = { x: Int }\nfn f(_ p: P) -> String { \"#{p}\" }\n";
      "type P = { x: Int } derive(Show)\nfn f(_ p: P) -> Bool { p == p }\n";
      "protocol M {\n\
      \  fn area(self) -> Float\n\
      \  fn name(self, at depth: Int) -> String\n\
       }\n\
       type S = | S(Float)\n\
       impl M for S {\n\
       }\n";
      "type A = { x: Int }\n\
       fn f(_ a: A, _ n: Int) -> Int? {\n\
      \  let b = a?.x\n\
      \  Some(n?)\n\
       }\n\
       fn g(_ n: Int) -> Int { n ?? 0 }\n";
      "type P = { x: Int }\n\
       fn P.bump(var self) { self.x += 1 }\n\
       fn f(_ p: P) -> String {\n\
      \  let q = p\n\
      \  q.bump()\n\
      \  \"a\".replace(\"b\", by: \"c\")\n\
       }\n";
      "fn f(_ s: String) -> Int { s.lenght() }\n";
      "type Inner = { n: Int }\ntype Outer = | Wrap(Inner) derive(Eq)\n";
      "protocol L {\n  on hear(line: String)\n  on count() -> Int\n}\nactor A: L {\n}\n";
      "actor W {\n  on watch(_ r: Ref[Actor]) { monitor(r) }\n}\n";
      "type Money = { cents: Int }\npub const Money.cent = Money { cents: 1 }\n";
      "actor S {\n\
      \  on put(_ k: String) {}\n\
       }\n\
       let s = spawn S()\n\
       let t = try s.put(\"k\")\n\
       let u = send \"k\".length()\n";
      "fn f(_ b: Bytes) -> Int {\n\
      \  match b {\n\
      \    <<n: u16b, _: bytes>> -> n.to_int()\n\
      \    _ -> 0\n\
      \  }\n\
       }\n";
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
    E0072,E0072 ->
    type S = | Circle(r: Int) | Dot
    fn f(_ s: S) -> Int {
      match s {
        Circle(_) -> 1
        Dot -> 0
      }
    }
    E0050,E0068 ->
    type P = { width: Int, height: Int }
    let p = P { width: 1, height: 2 }
    let a = p.width
    let e = P { width: 1, height: 2 }
    E0073 ->
    type S = | A | B | C
    fn f(_ s: S) -> Int {
      match s {
        A -> 1
        B -> todo
        C -> todo
      }
    }
    W0003 ->
    type S = | A | B | C
    fn f(_ s: S) -> Int {
      match s {
        A -> 1
        B -> 0
        C -> 0
      }
    }
    W0002 ->
    fn f(_ n: Int) -> Int {
      match n {
        x -> 1
      }
    }
    E0074 ->
    fn f(_ o: Int?) -> Int {
      let Some(n) = o else { panic("no match") }
      n
    }
    E0075 ->
    type P = { x: Int } derive(Show)
    fn f(_ p: P) -> String { "#{p}" }
    E0075 ->
    type P = { x: Int } derive(Show, Eq)
    fn f(_ p: P) -> Bool { p == p }
    E0077 ->
    protocol M {
      fn area(self) -> Float
      fn name(self, at depth: Int) -> String
    }
    type S = | S(Float)
    impl M for S {
      fn area(self) -> Float {
        todo
      }

      fn name(self, at depth: Int) -> String {
        todo
      }
    }
    E0071,E0069,E0071 ->
    type A = { x: Int }
    fn f(_ a: A, _ n: Int) -> Int? {
      let b = a.x
      Some(n)
    }
    fn g(_ n: Int) -> Int { n }
    E0061,E0048 ->
    type P = { x: Int }
    fn P.bump(var self) { self.x += 1 }
    fn f(_ p: P) -> String {
      var q = p
      q.bump()
      "a".replace("b", with: "c")
    }
    E0083 ->
    fn f(_ s: String) -> Int { s.length() }
    E0075 ->
    type Inner = { n: Int } derive(Eq)
    type Outer = | Wrap(Inner) derive(Eq)
    E0091 ->
    protocol L {
      on hear(line: String)
      on count() -> Int
    }
    actor A: L {
      on hear(line: String) {
        todo
      }

      on count() -> Int {
        todo
      }
    }
    E0092 ->
    actor W {
      on watch(_ r: Ref[Actor]) { monitor(r) }

      on down(watch: Monitor, reason: ExitReason) {
        todo
      }
    }
    E0064 ->
    type Money = { cents: Int }
    pub const Money.cent: Money = Money { cents: 1 }
    E0090 ->
    actor S {
      on put(_ k: String) {}
    }
    let s = spawn S()
    let t = try s.put("k")
    let u = "k".length()
    E0086 ->
    fn f(_ b: Bytes) -> Int {
      match b {
        <<n: u16be, _: bytes>> -> n.to_int()
        _ -> 0
      }
    }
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
