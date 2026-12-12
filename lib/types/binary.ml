(* Binary literals and patterns (D0030). A segment without a kind is `u8`. An integer kind
   names its size and signedness, and its byte order past one byte: `u16be`, `i32le`. In a
   pattern it binds the sized type, and a number there must fit it; in a literal it takes
   any integer type. `bytes(n)` is exactly `n` bytes, with `n` a number or an integer bound
   earlier in the pattern, and `bytes` is every byte left, so only the last segment has it. *)

open Mori_diag
open Mori_syntax
module Def = Mori_resolve.Def
open Ast

type kind =
  | Integer of string  (** the prelude type it binds, such as [UInt16] *)
  | Rest  (** [bytes]: every byte left *)
  | Sized of segment_size  (** [bytes(n)] *)
  | Unknown  (** reported *)

let integer_kinds =
  [ ("u8", "UInt8"); ("i8", "Int8") ]
  @ List.concat_map
      (fun (bits, unsigned, signed) ->
        List.concat_map
          (fun order -> [ ("u" ^ bits ^ order, unsigned); ("i" ^ bits ^ order, signed) ])
          [ "be"; "le" ])
      [ ("16", "UInt16", "Int16"); ("32", "UInt32", "Int32"); ("64", "UInt64", "Int64") ]

let names = List.map fst integer_kinds @ [ "bytes" ]

let unknown_kind (ctx : Ctx.t) (n : name) =
  let label, fixes =
    Mori_resolve.Hints.did_you_mean n.span (Mori_resolve.Suggest.closest n.text names)
  in
  let byte_order =
    if List.mem_assoc (n.text ^ "be") integer_kinds then
      [
        Printf.sprintf "a kind wider than a byte names its byte order: `%sbe` or `%sle`" n.text
          n.text;
      ]
    else []
  in
  Ctx.report ctx
    (Diagnostic.error Codes.segment_kind n.span
       (Printf.sprintf "`%s` is not a segment kind" n.text)
       ?label ~fixes
       ~notes:
         (byte_order
         @ [ "the kinds are `u8`, `i8`, `u16be` to `i64le`, `bytes(n)` and `bytes` (D0030)" ]))

let sized_only (ctx : Ctx.t) (n : name) (span : Span.t) =
  let at = Span.make ~file:span.file ~start:n.span.stop ~stop:span.stop in
  Ctx.report ctx
    (Diagnostic.error Codes.segment_kind span
       (Printf.sprintf "`%s` takes no size" n.text)
       ~notes:[ "only `bytes(n)` has a size; an integer kind's size is in its name (D0030)" ]
       ~fixes:[ Diagnostic.fix "remove the size" [ Diagnostic.replace at "" ] ])

(** What the kind [k] written at [span] means; [None] is [u8]. *)
let kind (ctx : Ctx.t) ~(span : Span.t) (k : segment_kind option) =
  match k with
  | None -> Integer "UInt8"
  | Some { kind_name; size } -> (
      match (List.assoc_opt kind_name.text integer_kinds, kind_name.text, size) with
      | Some t, _, None -> Integer t
      | Some t, _, Some _ ->
          sized_only ctx kind_name span;
          Integer t
      | None, "bytes", None -> Rest
      | None, "bytes", Some size -> Sized size
      | None, _, _ ->
          unknown_kind ctx kind_name;
          Unknown)

let type_of (ctx : Ctx.t) = function
  | Integer name -> Known.con (Known.integer (Ctx.known ctx) name)
  | Rest | Sized _ -> Known.con (Ctx.known ctx).bytes
  | Unknown -> Ty.Error

let is_integer (ctx : Ctx.t) t =
  match Ty.repr t with
  | Con (d, []) -> Known.is_integer (Ctx.known ctx) d
  | Var { contents = Unbound { literal = true; _ } } | Error -> true
  | Con _ | Tuple _ | Fn _ | Var _ | Param _ -> false

let not_integer (ctx : Ctx.t) (span : Span.t) t ~what =
  Ctx.report ctx
    (Diagnostic.error Codes.mismatched_types span
       (Printf.sprintf "%s takes an integer, found %s" what (Ctx.quoted ctx t))
       ~notes:[ "an integer of any type will do; it must fit the segment (D0030)" ])

let rest_not_last (ctx : Ctx.t) (s : segment_pattern) =
  Ctx.report ctx
    (Diagnostic.error Codes.rest_not_last s.span
       "`bytes` takes every byte left, so only the last segment can have it"
       ~notes:[ "give it a size, `bytes(n)`, or move it to the end (D0030)" ])

(** {1 Patterns} *)

(** Checks a binary pattern's segments, binding each name with its kind's type through [bind]. *)
let pattern (ctx : Ctx.t) ~(bind : Span.t -> Ty.t -> unit) (segments : segment_pattern list) =
  let last = List.length segments - 1 in
  List.iteri
    (fun i (s : segment_pattern) ->
      let k = kind ctx ~span:s.span s.kind in
      (match k with
      | Rest when i < last -> rest_not_last ctx s
      | Sized (Size_name n) -> (
          match Env.def_at ctx.env n.span with
          | Some d -> (
              match Hashtbl.find_opt ctx.env.values d.id with
              | Some { body; _ } when not (is_integer ctx body) ->
                  not_integer ctx n.span body ~what:"the size of `bytes(n)`"
              | Some _ | None -> ())
          | None -> ())
      | Rest | Sized (Size_int _) | Integer _ | Unknown -> ());
      let t = type_of ctx k in
      match s.value with
      | Seg_bind n -> bind n.span t
      | Seg_int text -> (
          match k with
          | Integer _ -> Errors.expect ctx s.span ~expected:t ~found:(Lit.integer ctx s.span text)
          | Rest | Sized _ ->
              Ctx.report ctx
                (Diagnostic.error Codes.mismatched_types s.span
                   "a `bytes` segment matches bytes, not a number"
                   ~notes:[ "a number matches one integer segment, such as `0xCA: u8` (D0030)" ])
          | Unknown -> ())
      | Seg_wildcard -> ())
    segments

(** {1 Literals} *)

(** Checks a binary literal's segments, given [infer] for their values, and returns [Bytes]. *)
let literal (ctx : Ctx.t) ~(infer : expr -> Ty.t) ~(check : expr -> Ty.t -> unit)
    (segments : segment list) =
  List.iter
    (fun (s : segment) ->
      let k =
        kind ctx ~span:s.span (Option.map (fun n -> { kind_name = n; size = None }) s.segment_kind)
      in
      match k with
      | Integer _ ->
          let t = infer s.segment in
          let name = match s.segment_kind with Some n -> n.text | None -> "u8" in
          if not (is_integer ctx t) then
            not_integer ctx s.segment.span t ~what:(Printf.sprintf "a `%s` segment" name)
      | Rest | Sized _ -> check s.segment (type_of ctx k)
      | Unknown -> ignore (infer s.segment))
    segments;
  Known.con (Ctx.known ctx).bytes
