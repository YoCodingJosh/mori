(* Binary literals and patterns (D0030). Each lowers to one primitive call with a spec, a
   string the runtime reads, so `mori dump core` shows the layout as it was written:

   - a literal's spec lists each segment's kind, as `u8,u16be,bytes`, and its values follow
     as arguments;
   - a pattern's spec lists each segment as its kind and what it does: `=202` must match,
     `?` binds, `_` skips. `bytes(n)` takes `n` bytes, and `bytes(@i)` as many as segment
     [i] read, so a size can be a name bound earlier in the pattern. The call gives [Some]
     of a tuple of what the segments bind, or [None]. *)

open Mori_syntax
open Ast
module L = Lctx

let kind_text (k : name option) = match k with Some k -> k.text | None -> "u8"

(** A binary literal: [segments] are each segment's kind and lowered value. *)
let literal span (segments : (name option * Ir.expr) list) =
  let spec = String.concat "," (List.map (fun (k, _) -> kind_text k) segments) in
  L.prim span "Bytes.build" (L.string span spec :: List.map snd segments)

let index_of name earlier =
  let rec go i = function
    | [] -> None
    | (n, _) :: rest -> if n = Some name then Some i else go (i + 1) rest
  in
  go 0 earlier

(** A binary pattern. *)
let pattern (ctx : L.t) span (segments : segment_pattern list) : Decision.pat =
  (* The names bound so far, by segment, so `bytes(size)` finds its size's segment. *)
  let rec specs earlier = function
    | [] -> []
    | (s : segment_pattern) :: rest ->
        let kind =
          match s.kind with
          | None -> "u8"
          | Some { kind_name; size = None } -> kind_name.text
          | Some { kind_name; size = Some (Size_int n) } -> Printf.sprintf "%s(%s)" kind_name.text n
          | Some { kind_name; size = Some (Size_name n) } -> (
              match index_of n.text (List.rev earlier) with
              | Some i -> Printf.sprintf "%s(@%d)" kind_name.text i
              | None ->
                  Mori_diag.Ice.fail "Lbinary.pattern: size `%s` is bound by no earlier segment"
                    n.text)
        in
        let action, bound =
          match s.value with
          | Seg_int n -> ("=" ^ n, None)
          | Seg_wildcard -> ("_", None)
          | Seg_bind n -> (
              match L.def_at ctx n.span with
              | Some d ->
                  let ty =
                    match Hashtbl.find_opt ctx.st.env.values d.id with
                    | Some s -> s.body
                    | None -> Mori_types.Ty.Error
                  in
                  ("?", Some (n.text, L.bind ctx d ty))
              | None -> Mori_diag.Ice.fail "Lbinary.pattern: `%s` has no definition" n.text)
        in
        let name = Option.map fst bound in
        (kind ^ action, Option.map snd bound) :: specs ((name, ()) :: earlier) rest
  in
  let segs = specs [] segments in
  let spec = String.concat "," (List.map fst segs) in
  Pred
    {
      check = (fun occ -> L.prim span "Bytes.match" [ occ; L.string span spec ]);
      binds = List.filter_map (fun (_, v) -> Option.map (fun v -> Decision.Any (Some v)) v) segs;
    }
