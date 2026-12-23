(* What a file declares, as a tree, for an editor's outline. It needs only syntax, so a file
   with errors has one too. *)

open Mori_diag
open Mori_syntax
open Ast

type kind =
  | Function
  | Method
  | Record
  | Sum  (** a type with variants *)
  | Type  (** any other type *)
  | Variant
  | Field
  | Protocol
  | Actor
  | Implementation  (** an [impl], [derive] or [extend] block *)
  | Constant
  | Test
  | Library  (** an [extern] block *)

type t = {
  title : string;
  kind : kind;
  span : Span.t;
  name : Span.t;  (** within [span], what to select *)
  children : t list;
}

let text (src : Source.t) (span : Span.t) = String.sub src.text span.start (Span.length span)

let leaf kind span (name : name) =
  { title = name.text; kind; span; name = name.span; children = [] }

let of_fn kind span (f : fn_def) =
  match f.fn_name with
  | Fn_plain name -> leaf kind span name
  | Fn_in_type { type_name; name } ->
      { (leaf Method span name) with title = type_name.text ^ "." ^ name.text }
  | Fn_sigil name -> { (leaf kind span name) with title = "~" ^ name.text }

let of_type span (t : type_def) =
  let kind, children =
    match t.type_body with
    | Variants vs -> (Sum, List.map (fun (v : variant) -> leaf Variant v.span v.variant_name) vs)
    | Record fs -> (Record, List.map (fun (f : record_field) -> leaf Field f.span f.field_name) fs)
    | Alias _ | Built_in -> (Type, [])
  in
  { (leaf kind span t.type_name) with children }

let of_member (m : member) =
  match m.member with
  | M_fn f -> Some (of_fn Method m.span f)
  | M_handler h -> Some (leaf Method m.span h.handler_name)
  | M_state { state_name; _ } -> Some (leaf Field m.span state_name)
  | M_type t -> Some (of_type m.span t)
  | M_error -> None

let of_item src (i : item) =
  let members = List.filter_map of_member in
  let block title name ms =
    Some { title; kind = Implementation; span = i.span; name; children = members ms }
  in
  match i.item with
  | I_fn f -> Some (of_fn Function i.span f)
  | I_type t -> Some (of_type i.span t)
  | I_protocol { protocol_name; members = ms; _ } ->
      Some { (leaf Protocol i.span protocol_name) with children = members ms }
  | I_actor { actor_name; members = ms; _ } ->
      Some { (leaf Actor i.span actor_name) with children = members ms }
  | I_impl { protocol; target; members = ms } ->
      block
        (Printf.sprintf "impl %s for %s" (text src protocol.span) (text src target.span))
        protocol.span ms
  | I_derive { derived; target; members = ms } ->
      block (Printf.sprintf "derive %s for %s" derived.text target.text) derived.span ms
  | I_extend { extended; members = ms } ->
      block ("extend " ^ text src extended.span) extended.span ms
  | I_const { const_owner; const_name; _ } ->
      let symbol = leaf Constant i.span const_name in
      Some
        (match const_owner with
        | Some owner -> { symbol with title = owner.text ^ "." ^ const_name.text }
        | None -> symbol)
  | I_test { example = true; _ } | I_error -> None
  | I_test { test_name; name_span; example = false; _ } ->
      Some { title = test_name; kind = Test; span = i.span; name = name_span; children = [] }
  | I_extern { abi; functions; _ } ->
      Some
        {
          title = Printf.sprintf "extern \"%s\"" abi;
          kind = Library;
          span = i.span;
          name = Span.point ~file:src.id i.span.start;
          children = members functions;
        }

(** What [src] declares, in its order. *)
let of_source src =
  let file = (Parser.parse src).file in
  List.filter_map (function Top_item i -> of_item src i | Top_stmt _ -> None) file.top
