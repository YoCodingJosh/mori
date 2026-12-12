(* Patterns bind names into the frame of the scope they guard (D0061): a `let`'s body, a
   match arm, a `for` loop or a block. A regex literal binds its named captures, and a
   binary segment's size names a segment bound earlier in the same pattern. *)

open Mori_diag
open Mori_syntax
open Ast

(* The named captures of a regex literal at [span], as bindings in a match arm. *)
let captures ctx frame ~(span : Span.t) pattern =
  let regex = Regex.parse ~file:span.file ~offset:(span.start + 1) pattern in
  List.iter
    (fun (c : Regex.capture) ->
      ignore (Ctx.bind_value ctx frame ~span:c.span c.name (Local { var = false })))
    regex.captures

let rec pattern (ctx : Ctx.t) frame ~var (p : pattern) =
  match p.pat with
  | P_wildcard | P_error -> ()
  | P_bind name -> ignore (Ctx.bind_value ctx frame ~span:p.span name (Local { var }))
  | P_literal (L_regex { pattern = text; _ }) -> captures ctx frame ~span:p.span text
  | P_literal (L_sigil { sigil; _ }) -> Names.sigil ctx sigil p.span
  | P_literal
      (L_int _ | L_float _ | L_decimal _ | L_duration _ | L_bool _ | L_string _ | L_raw_string _) ->
      ()
  | P_constructor { name; args } ->
      ignore (Names.constructor ctx name);
      Option.iter (List.iter (pattern ctx frame ~var)) args
  | P_tuple ps -> List.iter (pattern ctx frame ~var) ps
  | P_binary segments -> List.iter (segment ctx frame ~var) segments

(* A size names a segment bound earlier in the same pattern, so it resolves before this
   segment binds its own name. *)
and segment ctx frame ~var (s : segment_pattern) =
  (match s.kind with
  | Some { size = Some (Size_name n); _ } -> ignore (Names.value_name ctx n.text n.span)
  | Some { size = Some (Size_int _) | None; _ } | None -> ());
  match s.value with
  | Seg_bind n -> ignore (Ctx.bind_value ctx frame ~span:n.span n.text (Local { var }))
  | Seg_int _ | Seg_wildcard -> ()
