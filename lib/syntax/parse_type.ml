(* Types (grammar §8) and the type parameters of items. *)

open Mori_diag
open Ast
module P = Parse_ctx
module C = Parse_common

let make p ty start : type_expr = { ty; span = P.span_from p start; id = P.fresh_id p }

(* Lowercase type names from other languages, and the Mori type each means. *)
let foreign_names =
  [
    ("int", "Int");
    ("integer", "Int");
    ("string", "String");
    ("str", "String");
    ("bool", "Bool");
    ("boolean", "Bool");
    ("float", "Float");
    ("double", "Float");
  ]

let lowercase_type p name (span : Span.t) =
  let fixes =
    match List.assoc_opt name foreign_names with
    | Some mori -> [ Diagnostic.fix ("write `" ^ mori ^ "`") [ Diagnostic.replace span mori ] ]
    | None -> []
  in
  P.syntax_error p
    (Diagnostic.error Codes.expected_type span ~fixes
       ~notes:[ "type names are capitalized, such as `Int` or `List[String]`" ]
       (Printf.sprintf "expected a type, found `%s`" name))

(* Records an edit that turns angle brackets into square ones. *)
let angle_edit p span text =
  match p.P.angle_edits with
  | Some edits -> p.P.angle_edits <- Some (Diagnostic.replace span text :: edits)
  | None -> Ice.fail "Parse_type.angle_edit: not inside angle brackets"

(* The closing `>` of an angle list. A `>>` closes this list and the one around it. *)
let close_angle p =
  if p.P.pending_gt > 0 then p.P.pending_gt <- p.P.pending_gt - 1
  else
    match P.kind p with
    | Punct Gt -> angle_edit p (P.advance p).span "]"
    | Punct Binary_close ->
        angle_edit p (P.advance p).span "]]";
        p.P.pending_gt <- p.P.pending_gt + 1
    | _ -> C.expected p "`>`"

(** Parses [<item, ...>] as people write type arguments elsewhere, and reports it once, for the
    outermost list, with a fix that uses brackets. *)
let angle_list p item =
  let lt = P.advance p in
  let outermost = Option.is_none p.P.angle_edits in
  if outermost then p.P.angle_edits <- Some [];
  angle_edit p lt.span "[";
  let items =
    P.nested p (fun () ->
        let rec loop acc =
          let acc = item p :: acc in
          if P.eat p Comma then loop acc else List.rev acc
        in
        loop [])
  in
  close_angle p;
  if outermost then (
    let edits = Option.value p.P.angle_edits ~default:[] in
    p.P.angle_edits <- None;
    p.P.pending_gt <- 0;
    P.report p
      (Diagnostic.error Codes.angle_brackets (P.span_from p lt.span.start)
         "type arguments go in `[ ]`, not `< >`"
         ~fixes:[ Diagnostic.fix "use `[` and `]`" (List.rev edits) ]));
  items

let rec type_ p : type_expr =
  let start = P.start_of p in
  let inner = atom p in
  if P.at p Question && P.continues p then begin
    ignore (P.advance p);
    make p (T_option inner) start
  end
  else inner

and atom p =
  let start = P.start_of p in
  match C.qualified p with
  | Some name -> named p start name
  | None -> (
      match P.kind p with
      | Keyword Self ->
          let t = P.advance p in
          named p start { qualifier = None; name = { text = "Self"; span = t.span }; span = t.span }
      | Lower name ->
          let t = P.advance p in
          lowercase_type p name t.span;
          make p T_error start
      | Punct Lparen -> parenthesized p start
      | _ ->
          C.expected ~code:Codes.expected_type p "a type";
          make p T_error start)

and named p start name =
  let args =
    if P.at p Lbracket && P.continues p then
      let opener = (P.advance p).span in
      fst (C.delimited p ~opener ~close:Token.Rbracket type_)
    else if P.at p Lt && P.continues p then angle_list p type_
    else []
  in
  make p (T_named { name; args }) start

(* `()`, a tuple `(A, B)`, or a function type `(A, B) -> C`. *)
and parenthesized p start =
  let opener = (P.advance p).span in
  let types, _ = C.delimited p ~opener ~close:Token.Rparen type_ in
  if P.at p Arrow then begin
    ignore (P.advance p);
    let result = type_ p in
    make p (T_function { params = types; result }) start
  end
  else
    match types with
    | [] -> make p T_unit start
    | [ only ] ->
        C.expected p "`->` after a parenthesized type";
        only
    | _ -> make p (T_tuple types) start

(** {1 Type parameters} *)

(* [T], or [T: Eq + Show]. *)
let type_param p : type_param option =
  let start = P.start_of p in
  Option.map
    (fun param_name ->
      let bounds =
        if P.eat p Colon then
          let rec loop acc =
            let acc =
              match C.upper_name p ~what:"a protocol" with Some n -> n :: acc | None -> acc
            in
            if P.eat p Plus then loop acc else List.rev acc
          in
          loop []
        else []
      in
      { param_name; bounds; span = P.span_from p start })
    (C.upper_name p ~what:"a type parameter")

(** The type parameters after a name, if any: [[T, U: Eq]]. *)
let type_params p =
  if P.at p Lbracket then
    let opener = (P.advance p).span in
    List.filter_map Fun.id (fst (C.delimited p ~opener ~close:Token.Rbracket type_param))
  else if P.at p Lt then List.filter_map Fun.id (angle_list p type_param)
  else []
