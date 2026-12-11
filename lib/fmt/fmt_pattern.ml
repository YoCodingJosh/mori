(* Patterns (grammar §7). *)

open Mori_syntax
open Ast
open Doc
module L = Layout
module Tr = Trivia

(* `n`, `len: u16be` or `rest: bytes(len)`. A number or size keeps its source text. *)
let segment ctx (s : segment_pattern) =
  let value =
    match s.value with
    | Seg_int _ -> text (Leaf.number_at ctx s.span.start)
    | Seg_bind n -> Leaf.name n
    | Seg_wildcard -> text "_"
  in
  match s.kind with
  | None -> value
  | Some { kind_name; size = None } -> value ^^ text ": " ^^ Leaf.name kind_name
  | Some { kind_name; size = Some size } ->
      let size =
        match size with
        | Size_int _ ->
            let lparen = Tr.token_from ctx kind_name.span.stop in
            text (Leaf.number_at ctx lparen.span.stop)
        | Size_name n -> Leaf.name n
      in
      value ^^ text ": " ^^ Leaf.name kind_name ^^ text "(" ^^ size ^^ text ")"

let rec pattern ctx (p : pattern) =
  let comments = L.inline_comments ctx p.span.start in
  comments ^^ pattern_kind ctx p

and pattern_kind ctx (p : pattern) =
  match p.pat with
  | P_wildcard -> text "_"
  | P_bind n -> text n
  | P_literal l -> Leaf.literal ctx p.span l
  | P_constructor { name; args = None } -> Leaf.qualified name
  | P_constructor { name; args = Some args } ->
      Leaf.qualified name ^^ patterns ctx ~opener:"(" ~closer:")" ~stop:(p.span.stop - 1) args
  | P_tuple ps -> patterns ctx ~opener:"(" ~closer:")" ~stop:(p.span.stop - 1) ps
  | P_binary segments ->
      L.delimited ctx ~opener:"<<" ~closer:">>" ~stop:(p.span.stop - 2)
        (List.map (fun (s : segment_pattern) -> L.item s.span (fun () -> segment ctx s)) segments)
  | P_error -> Leaf.ice "Fmt_pattern.pattern: a pattern with a syntax error"

and patterns ctx ~opener ~closer ~stop ps =
  L.delimited ctx ~opener ~closer ~stop
    (List.map (fun (p : pattern) -> L.item p.span (fun () -> pattern ctx p)) ps)
