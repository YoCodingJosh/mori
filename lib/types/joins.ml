(* `+` between strings or lists, which most languages join that way. Mori's `+` is arithmetic
   (D0045): strings are joined by interpolating them in one and lists by `append(all:)` or
   `appended(all:)`, or `flatten` for several (D0169). A sum of
   several is reported once, with a fix that rewrites all of it. *)

open Mori_diag
open Mori_syntax
open Ast

(** Whether a value of type [t] is one that other languages join with `+`. *)
let joinable (ctx : Ctx.t) t =
  let k = Ctx.known ctx in
  match Ty.repr t with
  | Con (d, []) -> Known.is d k.string
  | Con (d, [ _ ]) -> Known.is d k.list
  | Con _ | Tuple _ | Fn _ | Var _ | Param _ | Error -> false

let is_string (ctx : Ctx.t) t =
  match Ty.repr t with
  | Con (d, []) -> Known.is d (Ctx.known ctx).string
  | Con _ | Tuple _ | Fn _ | Var _ | Param _ | Error -> false

(* The string literal that [e] is, inside any parentheses. *)
let rec literal (e : expr) =
  match e.expr with
  | E_literal (L_string _) | E_string _ -> Some e
  | E_paren inner -> literal inner
  | E_literal
      ( L_raw_string _ | L_int _ | L_float _ | L_decimal _ | L_duration _ | L_bool _ | L_regex _
      | L_sigil _ )
  | E_name _ | E_constructor _ | E_self | E_todo | E_unit | E_tuple _ | E_list _ | E_map _
  | E_record _ | E_block _ | E_if _ | E_match _ | E_binary_literal _ | E_spawn _ | E_unsafe _
  | E_call _ | E_index _ | E_field _ | E_try _ | E_unary _ | E_message _ | E_within _ | E_binary _
  | E_error ->
      None

(** Whether [e] is written as a string: `count + " items"` joins text, though a number is first. *)
let is_text e = Option.is_some (literal e)

let source (ctx : Ctx.t) (s : Span.t) = String.sub ctx.m.src.text s.start (s.stop - s.start)

(* [e] as it goes inside the one string: what a string holds, or `#{e}` for anything else. *)
let within ctx (e : expr) =
  match literal e with
  | Some s ->
      let text = source ctx s.span in
      (* An unfinished program may end right after the first quote. *)
      if String.length text < 2 then "" else String.sub text 1 (String.length text - 2)
  | None -> Printf.sprintf "#{%s}" (source ctx e.span)

(* Whether a method can be called on [e] as it is written, without parentheses around it. *)
let takes_method (e : expr) =
  match e.expr with
  | E_name _ | E_self | E_paren _ | E_list _ | E_call _ | E_index _ | E_field _ -> true
  | E_literal _ | E_string _ | E_constructor _ | E_todo | E_unit | E_tuple _ | E_map _ | E_record _
  | E_block _ | E_if _ | E_match _ | E_binary_literal _ | E_spawn _ | E_unsafe _ | E_try _
  | E_unary _ | E_message _ | E_within _ | E_binary _ | E_error ->
      false

(* The lists [operands], written [texts], as one: with `+=`, a statement that changes [into]. *)
let joined_lists ?into operands texts =
  let flattened texts = "[" ^ String.concat ", " texts ^ "].flatten()" in
  match (into, operands, texts) with
  | Some place, _ :: _, [ _; more ] -> Printf.sprintf "%s.append(all: %s)" place more
  | Some place, _ :: _, _ :: more -> Printf.sprintf "%s.append(all: %s)" place (flattened more)
  | None, [ first; _ ], [ a; b ] when takes_method first ->
      Printf.sprintf "%s.appended(all: %s)" a b
  | _ -> flattened texts

(** Reports the sum of [operands], which [whole] spans. [left] is the first one's type and [span]
    the `+`; [into] is the place that `+=` changes. *)
let report (ctx : Ctx.t) ~(span : Span.t) ~whole ~left ?into (operands : expr list) =
  let strings = is_string ctx left || List.exists is_text operands in
  let texts = List.map (fun (e : expr) -> source ctx e.span) operands in
  let into = Option.map (source ctx) into in
  let written =
    if strings then
      let assigned = match into with Some place -> place ^ " = " | None -> "" in
      assigned ^ "\"" ^ String.concat "" (List.map (within ctx) operands) ^ "\""
    else joined_lists ?into operands texts
  in
  (* A string over several lines, or one in triple quotes, would need its line breaks written
     another way. *)
  let one_line = not (List.exists (fun t -> String.contains t '\n') texts) in
  let triple = List.exists (String.starts_with ~prefix:"\"\"\"") texts in
  let fixes =
    if one_line && not (strings && triple) then
      [ Diagnostic.fix (Printf.sprintf "write `%s`" written) [ Diagnostic.replace whole written ] ]
    else []
  in
  let what, note =
    if strings then ("strings", "strings are joined by interpolating them in one: `\"#{a}#{b}\"`")
    else ("lists", "`a.appended(all: b)` joins two lists, and `[a, b, c].flatten()` joins more")
  in
  Ctx.report ctx
    (Diagnostic.error Codes.missing_impl span
       (Printf.sprintf "`+` adds numbers and does not join %s" what)
       ~label:"`+` calls `Add` (D0045)" ~notes:[ note ] ~fixes)
