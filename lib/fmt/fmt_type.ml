(* Types (grammar §8) and type parameters. *)

open Mori_syntax
open Ast
open Doc
module L = Layout
module Tr = Trivia

let rec type_ ctx (t : type_expr) =
  let comments = L.inline_comments ctx t.span.start in
  comments ^^ type_kind ctx t

and type_kind ctx (t : type_expr) =
  match t.ty with
  | T_named { name; args = [] } -> Leaf.qualified name
  | T_named { name; args } ->
      Leaf.qualified name ^^ types ctx ~opener:"[" ~closer:"]" ~stop:(t.span.stop - 1) args
  | T_option inner -> type_ ctx inner ^^ text "?"
  | T_unit -> text "()"
  | T_tuple ts -> types ctx ~opener:"(" ~closer:")" ~stop:(t.span.stop - 1) ts
  | T_function { params; result } ->
      let after = match List.rev params with p :: _ -> p.span.stop | [] -> t.span.start + 1 in
      let params = types ctx ~opener:"(" ~closer:")" ~stop:(Tr.closer_from ctx after) params in
      let result = type_ ctx result in
      params ^^ text " -> " ^^ result
  | T_error -> Leaf.ice "Fmt_type.type_: a type with a syntax error"

and types ctx ~opener ~closer ~stop ts =
  L.delimited ctx ~opener ~closer ~stop
    (List.map (fun (t : type_expr) -> L.item t.span (fun () -> type_ ctx t)) ts)

(** [[T: Ord + Hash, U]], or nothing. *)
let type_params ctx (params : type_param list) =
  match List.rev params with
  | [] -> empty
  | last :: _ ->
      let param (tp : type_param) =
        match tp.bounds with
        | [] -> Leaf.name tp.param_name
        | bounds ->
            Leaf.name tp.param_name ^^ text ": " ^^ join (text " + ") (List.map Leaf.name bounds)
      in
      L.delimited ctx ~opener:"[" ~closer:"]"
        ~stop:(Tr.closer_from ctx last.span.stop)
        (List.map (fun (tp : type_param) -> L.item tp.span (fun () -> param tp)) params)
