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
