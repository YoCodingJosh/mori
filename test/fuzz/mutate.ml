(* Small changes to a program that mostly keep its syntax: an expression put inside another, or
   swapped for one from elsewhere, a type for a type, a statement dropped or repeated. Most give a
   program with an ordinary mistake in it, which the checker must report; the rest must run. *)

open Mori_diag
open Mori_syntax

(* Where a program's expressions, types and statements are. *)
type places = { exprs : Span.t array; types : Span.t array; stmts : Span.t array }

let places (file : Ast.file) =
  let exprs = ref [] and types = ref [] and stmts = ref [] in
  let m =
    {
      Ast_map.span = Fun.id;
      on_expr =
        (fun m e ->
          exprs := e.span :: !exprs;
          Ast_map.expr m e);
      on_type =
        (fun m t ->
          types := t.span :: !types;
          Ast_map.type_expr m t);
      on_stmts =
        (fun m ss ->
          List.iter (fun (s : Ast.stmt) -> stmts := s.span :: !stmts) ss;
          Ast_map.stmts m ss);
    }
  in
  let members = List.iter (fun x -> ignore (Ast_map.member m x)) in
  let ty t = ignore (m.on_type m t) in
  let item (i : Ast.item) =
    stmts := i.span :: !stmts;
    match i.item with
    | I_fn f -> ignore (Ast_map.fn_def m f)
    | I_type t -> ignore (Ast_map.type_def m t)
    | I_protocol { members = ms; _ } | I_derive { members = ms; _ } -> members ms
    | I_impl { protocol; target; members = ms } ->
        ty protocol;
        ty target;
        members ms
    | I_extend { extended; members = ms } ->
        ty extended;
        members ms
    | I_actor { header; members = ms; _ } ->
        List.iter (fun p -> ignore (Ast_map.param m p)) (Option.value header ~default:[]);
        members ms
    | I_test { test_body; _ } -> ignore (Ast_map.body m test_body)
    | I_const { annot; value; _ } ->
        Option.iter ty annot;
        Option.iter (fun e -> ignore (m.on_expr m e)) value
    | I_extern { functions; _ } -> members functions
    | I_error -> ()
  in
  List.iter
    (function Ast.Top_item i -> item i | Top_stmt s -> ignore (m.on_stmts m [ s ]))
    file.top;
  let array spans = Array.of_list (List.rev (List.filter (fun s -> Span.length s > 0) !spans)) in
  { exprs = array exprs; types = array types; stmts = array stmts }

(* What an expression becomes, where `$` stands for it. *)
let wraps =
  [|
    "$[0]"; "$[$]"; "$[\"a\"]"; "$[Int]"; "$[0, 1]"; "$.foo(1)"; "$.foo"; "$.length()"; "$.first()";
    "$.show()"; "$.map { it }"; "$.map { x -> x }"; "$?.length()"; "$?"; "$ ?? $"; "$ ?? 1"; "-$";
    "!$"; "($)"; "($, $)"; "[$]"; "[$, $]"; "%{ $ => $ }"; "Some($)"; "Ok($)"; "Err($)"; "{ $ }";
    "{ x -> $ }"; "{ it }"; "$()"; "$($)"; "$ { it }"; "$ |> $"; "$ |> { it }"; "$ == $"; "$ < $";
    "$ + $"; "$ + 1"; "$ * 2.0"; "$ / 0"; "$ ** 2"; "$ % $"; "$ && $"; "$..<$"; "0..=$"; "\"#{$}\"";
    "if true { $ } else { $ }"; "if $ { 1 } else { 2 }"; "if let Some(x) = $ { x } else { $ }";
    "match $ { x -> x }"; "match $ { Some(x) -> x\n None -> $ }"; "match $ { (a, b) -> a\n _ -> $ }";
    "try $"; "async $"; "send $"; "$.await()"; "$ within 1ms"; "try $ within 1ms"; "$ =~ /a/";
    "$ as Int"; "$.0"; "<<$: u8>>"; "<<$: bytes>>"; "dbg($)"; "unsafe { $ }"; "$.get(0)";
    "$.to_json()"; "$.clone()"; "{ return $ }"; "$.append($)"; "{ var x = $\n x = $\n x }";
    "{ let x = $\n x }"; "{ let (a, b) = $\n a }"; "for x in $ { x }"; "$.sort()"; "$.sum()";
    "forall { (x: Int) -> $ }"; "panic(\"#{$}\")"; "$.fold($, { a, b -> a })"; "simulate(runs: 2) { $ }";
  |]
  [@ocamlformat "disable"]

(* What an expression is swapped for. *)
let atoms =
  [|
    "5"; "-1"; "0"; "2.5"; "2d"; "3s"; "true"; "\"abc\""; "\"\""; "'a'"; "()"; "todo"; "None";
    "Some(1)"; "Ok(1)"; "Err(\"no\")"; "[]"; "[1, 2]"; "[[1]]"; "%{}"; "%{ \"a\" => 1 }"; "(1, 2)";
    "0..<3"; "/a(?<x>b)/"; "<<1, 2>>"; "{ it }"; "{ a, b -> a }"; "{ }"; "it"; "self"; "print"; "env";
    "env.clock"; "Int"; "List"; "Self"; "T"; "9223372036854775807"; "~d\"2026-01-02\""; "List[Int]";
    "UInt8.from(3)"; "Some"; "Ok"; "return"; "[None]"; "Some(None)"; "[{ it }]"; "[print]"; "1.0 / 0.0";
  |]
  [@ocamlformat "disable"]

let types =
  [|
    "Int"; "String"; "Float"; "Decimal"; "Bool"; "()"; "Bytes"; "Duration"; "UInt8"; "BigInt";
    "List[Int]"; "List"; "Int[Int]"; "Map[String, Int]"; "Map[Float, Int]"; "Int?"; "Int??";
    "(Int, String)"; "(Int) -> Int"; "() -> ()"; "Result[Int, String]"; "Range"; "Self"; "T"; "Nope";
    "Eq"; "Show"; "List[Self]"; "Ref[Actor]"; "Task[Int]"; "Regex"; "Env"; "List[() -> Int]";
  |]
  [@ocamlformat "disable"]

let pick r a = a.(Random.State.int r (Array.length a))
let text_at text (s : Span.t) = String.sub text s.start (Span.length s)

let splice text (s : Span.t) by =
  String.sub text 0 s.start ^ by ^ String.sub text s.stop (String.length text - s.stop)

(* [pattern] with [by] at each `$`. *)
let fill pattern by = String.concat by (String.split_on_char '$' pattern)

let change r ~other text (file : Ast.file) =
  let p = places file in
  let on places by =
    if Array.length places = 0 then text
    else
      let s = pick r places in
      splice text s (by (text_at text s))
  in
  let another places () = if Array.length places = 0 then "x" else text_at text (pick r places) in
  let roll = Random.State.int r 100 in
  if roll < 45 then on p.exprs (fill (pick r wraps))
  else if roll < 58 then on p.exprs (fun _ -> pick r atoms)
  else if roll < 70 then on p.exprs (fun _ -> another p.exprs ())
  else if roll < 78 then on p.types (fun _ -> pick r types)
  else if roll < 83 then on p.types (fun _ -> another p.types ())
  else if roll < 88 then on p.stmts (fun _ -> "")
  else if roll < 92 then on p.stmts (fun s -> s ^ "\n" ^ s)
  else if roll < 96 then on p.stmts (fun s -> s ^ "\n" ^ another p.stmts ())
  else on p.stmts (fun s -> s ^ "\n" ^ other)

(* One of [seeds] with one to three changes. *)
let changed r seeds =
  let rec go text left =
    if left = 0 then text
    else
      let { Parser.file; _ } = Parser.parse (Source.make ~id:0 ~path:"main.mori" text) in
      go (change r ~other:(pick r seeds) text file) (left - 1)
  in
  go (pick r seeds) (1 + Random.State.int r 3)

(** Program number [n] of those that [seed] gives: by turns a changed one of [seeds] and one made
    from the prelude's functions. The same numbers give the same program. *)
let program ~(seeds : Seeds.t) ~seed n =
  let r = Random.State.make [| seed; n |] in
  if Random.State.bool r then changed r seeds.programs else Typed.program r seeds.fns
