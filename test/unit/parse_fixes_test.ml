(* Syntax fixes must leave code that parses. Each snippet has mistakes whose fixes are
   clear; the test applies the first fix of every diagnostic and parses the result
   again, which must come back clean. *)

open Mori_diag
open Mori_syntax

let parse text = Parser.parse (Source.make ~id:0 ~path:"fix.mori" text)

(* Applies edits from the end of the text backwards, so earlier offsets stay valid. *)
let apply text (edits : Diagnostic.edit list) =
  let edits = List.sort (fun (a : Diagnostic.edit) b -> compare b.span.start a.span.start) edits in
  List.fold_left
    (fun text (e : Diagnostic.edit) ->
      String.sub text 0 e.span.start ^ e.replacement
      ^ String.sub text e.span.stop (String.length text - e.span.stop))
    text edits

let check text =
  let diagnostics = Parser.diagnostics (parse text) in
  let edits =
    List.concat_map
      (fun (d : Diagnostic.t) -> match d.fixes with fix :: _ -> fix.edits | [] -> [])
      diagnostics
  in
  let fixed = apply text edits in
  let codes = List.map (fun (d : Diagnostic.t) -> d.code.id) diagnostics in
  let left = List.map (fun (d : Diagnostic.t) -> d.code.id) (Parser.diagnostics (parse fixed)) in
  Printf.printf "%s -> %s%s\n" (String.concat "," codes) (String.trim fixed)
    (match left with [] -> "" | ids -> "   STILL " ^ String.concat "," ids)

let%expect_test "fixes leave code that parses" =
  List.iter check
    [
      "let a = foo(1, 2\n";
      "let ok = a < b < c\n";
      "let r = 0..10\n";
      "let s = x >> 2\nlet t = y << n + 1\n";
      "let t = (try store.get(key)?)\n";
      "fn f<T>(m: Map<String, List<Int>>) -> int { 1 }\n";
      "if x = 1 { a() }\n";
      "if x { a() }\nelse { b() }\n";
      "match x {\n  A => 1\n}\nlet f = { y => y }\n";
      "type T = A | B(Int)\n";
      "pub let x = 1\n";
      "fn g() {\n  let x = 1\n";
      "let total = price * 2;\n";
      "let date = /(\\d{4})-[z-a]x{5,2}/\nlet rule = /*=)/\n";
      "let anchors = /^*a/\nlet names = /(?<Year>\\d+)/\n";
    ];
  [%expect
    {|
    E0018 -> let a = foo(1, 2)
    E0024 -> let ok = a < b && b < c
    E0025 -> let r = 0..<10
    E0026,E0026 -> let s = x.shr(2)
    let t = y.shl(n + 1)
    E0028 -> let t = ((try store.get(key))?)
    E0027,E0027,E0021 -> fn f[T](m: Map[String, List[Int]]) -> Int { 1 }
    E0017 -> if x == 1 { a() }
    E0034 -> if x { a() } else { b() }
    E0030,E0030 -> match x {
      A -> 1
    }
    let f = { y -> y }
    E0031 -> type T = | A | B(Int)
    E0035 -> let x = 1
    E0018 -> fn g() {
      let x = 1
    }
    E0001 -> let total = price * 2
    E0039,E0039,E0039,E0039,E0039 -> let date = /(?:\d{4})-[a-z]x{2,5}/
    let rule = /\*=\)/
    E0039,E0040 -> let anchors = /^a/
    let names = /(?<year>\d+)/
    |}]

(* Applies the first fix of the first diagnostic that has one, and parses the result again,
   until none is left: what a tool does with fixes that touch. *)
let rec settle ?(rounds = 9) text =
  let fix =
    List.find_map
      (fun (d : Diagnostic.t) -> List.nth_opt d.fixes 0)
      (Parser.diagnostics (parse text))
  in
  match fix with
  | Some fix when rounds > 0 -> settle ~rounds:(rounds - 1) (apply text fix.edits)
  | Some _ | None -> text

let%expect_test "an operator on bits becomes a method on the operand it was on" =
  List.iter
    (fun text ->
      let fixed = settle text in
      Printf.printf "%s -> %s%s\n" text fixed
        (if Parser.diagnostics (parse fixed) = [] then "" else "   STILL WRONG"))
    [
      "a + 1 >> 2";
      "-a >> 2";
      "a >> 2 + 1";
      "a.b[0] << 2 << 3";
      "a & 0xFF == 0";
      "x ^ (x >> 30)";
      "a | b & c";
      "a & b | c ^ d << 1";
      "~a & b";
      "~~a";
      "~(a | b)";
      "~a.b(c)";
      "a & ~b";
      "f(a&1, b|2)";
    ];
  [%expect
    {|
    a + 1 >> 2 -> (a + 1).shr(2)
    -a >> 2 -> (-a).shr(2)
    a >> 2 + 1 -> a.shr(2 + 1)
    a.b[0] << 2 << 3 -> a.b[0].shl(2).shl(3)
    a & 0xFF == 0 -> a.bit_and(0xFF) == 0
    x ^ (x >> 30) -> x.bit_xor((x.shr(30)))
    a | b & c -> a.bit_or(b.bit_and(c))
    a & b | c ^ d << 1 -> a.bit_and(b).bit_or(c.bit_xor(d.shl(1)))
    ~a & b -> a.bit_not().bit_and(b)
    ~~a -> (a.bit_not()).bit_not()
    ~(a | b) -> (a.bit_or(b)).bit_not()
    ~a.b(c) -> a.b(c).bit_not()
    a & ~b -> a.bit_and(b.bit_not())
    f(a&1, b|2) -> f(a.bit_and(1), b.bit_or(2))
    |}]

let%expect_test "habits of other languages become Mori" =
  List.iter check
    [
      "let xs = [\n  1\n  f(2)\n  -3,\n]\n";
      "f(\n  a\n  b: 2\n)\n";
      "match x {\n  Some(n) -> n,\n  None -> 0,\n}\n";
      "match x { A -> 1, B(n) -> n  C -> 3 }\n";
      "actor A {\n  pub fn go(n: Int) { }\n}\n";
      "const MAX_SIZE = 3\nlet s = \"#{MAX_SIZE + 1}\"\nlet t = MAX_SIZE\n";
    ];
  [%expect
    {|
    E0017 -> let xs = [
      1,
      f(2)
      -3,
    ]
    E0017 -> f(
      a,
      b: 2
    )
    E0022,E0022 -> match x {
      Some(n) -> n
      None -> 0
    }
    E0022,E0022 -> match x { A -> 1
    B(n) -> n
    C -> 3 }
    E0035 -> actor A {
      on go(n: Int) { }
    }
    E0017 -> const max_size = 3
    let s = "#{max_size + 1}"
    let t = max_size
    |}]
