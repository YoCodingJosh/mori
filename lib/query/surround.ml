(* The call or record literal around a place in a file, found in its syntax tree. *)

open Mori_diag
open Mori_syntax
open Ast

(** Calls [f] on every expression in [file], outer ones first. *)
let iter_exprs f (file : file) =
  let on_expr m e =
    f e;
    Ast_map.expr m e
  in
  let m = { (Ast_map.respan Fun.id) with on_expr } in
  let members = List.iter (fun member -> ignore (Ast_map.member m member)) in
  let item (i : item) =
    match i.item with
    | I_fn fn -> ignore (Ast_map.fn_def m fn)
    | I_protocol { members = ms; _ }
    | I_impl { members = ms; _ }
    | I_derive { members = ms; _ }
    | I_extend { members = ms; _ }
    | I_actor { members = ms; _ }
    | I_extern { functions = ms; _ } ->
        members ms
    | I_test { test_body; _ } -> ignore (Ast_map.body m test_body)
    | I_const { value; _ } -> Option.iter (fun v -> ignore (on_expr m v)) value
    | I_type _ | I_error -> ()
  in
  List.iter (function Top_item i -> item i | Top_stmt s -> ignore (Ast_map.stmt m s)) file.top

(** {1 Calls} *)

(** What a call calls: a function by an expression, or an actor that `spawn` starts. *)
type callee = Called of expr | Spawned of qualified

type call = {
  callee : callee;
  args : arg list;
  piped : bool;  (** whether [|>] gives the first argument (D0025) *)
  start : int;  (** right after its `(` *)
  stop : int;  (** at its `)`, or where that should be *)
}

(* Skips what may come between a call's last argument and its `)`. *)
let rec skip_gap (text : string) i =
  if i >= String.length text then i
  else
    match text.[i] with
    | ' ' | '\t' | '\r' | '\n' | ',' -> skip_gap text (i + 1)
    | '/' when i + 1 < String.length text && text.[i + 1] = '/' ->
        skip_gap text
          (Option.value (String.index_from_opt text i '\n') ~default:(String.length text))
    | _ -> i

let call_of (src : Source.t) callee ~callee_stop ~piped args =
  Option.map
    (fun paren ->
      let last = List.fold_left (fun _ (a : arg) -> a.span.stop) (paren + 1) args in
      { callee; args; piped; start = paren + 1; stop = skip_gap src.text last })
    (String.index_from_opt src.text (min callee_stop (String.length src.text)) '(')

(* What may be around a place: a call's parentheses, or code in braces, whose statements are not
   the arguments of a call outside. *)
type around = In_call of call | In_braces

(** The innermost call whose parentheses hold [offset]. *)
let call_at (src : Source.t) file ~offset =
  let best = ref None in
  let consider start stop what =
    if start <= offset && offset <= stop then
      match !best with
      | Some (length, _) when length < stop - start -> ()
      | Some _ | None -> best := Some (stop - start, what)
  in
  let braces (span : Span.t) = consider (span.start + 1) (span.stop - 1) In_braces in
  let piped = Hashtbl.create 4 in
  let call (e : expr) callee ~callee_stop args =
    Option.iter
      (fun c -> consider c.start c.stop (In_call c))
      (call_of src callee ~callee_stop ~piped:(Hashtbl.mem piped e.id) args)
  in
  iter_exprs
    (fun e ->
      match e.expr with
      | E_binary { op = Pipe; right; _ } -> Hashtbl.replace piped right.id ()
      | E_call { callee; args; trailing } ->
          Option.iter (call e (Called callee) ~callee_stop:callee.span.stop) args;
          Option.iter (fun (b : block) -> braces b.span) trailing
      | E_spawn { actor; args } -> call e (Spawned actor) ~callee_stop:actor.span.stop args
      | E_block _ | E_if _ | E_match _ | E_unsafe _ -> braces e.span
      | E_literal _ | E_string _ | E_name _ | E_constructor _ | E_self | E_todo | E_unit | E_paren _
      | E_tuple _ | E_list _ | E_map _ | E_record _ | E_binary_literal _ | E_index _ | E_field _
      | E_try _ | E_unary _ | E_message _ | E_within _ | E_binary _ | E_error ->
          ())
    file;
  match !best with Some (_, In_call c) -> Some c | Some (_, In_braces) | None -> None

(** {1 Records} *)

(** The record literal with a field whose name starts at [start]: the literal, and the names of its
    other fields. *)
let record_at file ~start =
  let found = ref None in
  iter_exprs
    (fun e ->
      match e.expr with
      | E_record { fields; _ } ->
          let here, others =
            List.partition (fun (f : field_init) -> f.field.span.start = start) fields
          in
          if here <> [] then
            found := Some (e, List.map (fun (f : field_init) -> f.field.text) others)
      | E_literal _ | E_string _ | E_name _ | E_constructor _ | E_self | E_todo | E_unit | E_paren _
      | E_tuple _ | E_list _ | E_map _ | E_block _ | E_if _ | E_match _ | E_binary_literal _
      | E_spawn _ | E_unsafe _ | E_call _ | E_index _ | E_field _ | E_try _ | E_unary _
      | E_message _ | E_within _ | E_binary _ | E_error ->
          ())
    file;
  !found
