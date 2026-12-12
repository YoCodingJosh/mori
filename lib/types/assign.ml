(* Assignment. A place starts at a `var` binding, an actor's `state` field, or `self` in a
   `var self` method (grammar §5, D0029), and a block cannot assign a binding it captured
   (D0043). `a += b` is `a = a + b` (D0045). The expression checker passes in [infer] and
   [check]. *)

open Mori_diag
open Mori_syntax
module Def = Mori_resolve.Def
open Ast

(* The binding a place starts at. The parser has rejected any other place (E0029). *)
let rec root (e : expr) =
  match e.expr with
  | E_name _ | E_self -> Some e
  | E_index { target; _ } | E_field { target; _ } | E_paren target -> root target
  | E_literal _ | E_string _ | E_constructor _ | E_todo | E_unit | E_tuple _ | E_list _ | E_map _
  | E_record _ | E_block _ | E_if _ | E_match _ | E_binary_literal _ | E_spawn _ | E_unsafe _
  | E_call _ | E_try _ | E_unary _ | E_message _ | E_binary _ | E_error ->
      None

let is_ident c = Chars.is_ident_char c

(* The `let` keyword right before a binding's name, which the fix turns into `var`. *)
let let_before (text : string) (site : Span.t) =
  let i = ref (site.start - 1) in
  while !i >= 0 && (text.[!i] = ' ' || text.[!i] = '\t') do
    decr i
  done;
  let start = !i - 2 in
  if start >= 0 && String.sub text start 3 = "let" && (start = 0 || not (is_ident text.[start - 1]))
  then Some (Span.make ~file:site.file ~start ~stop:(start + 3))
  else None

let not_var (ctx : Ctx.t) (d : Def.t) (span : Span.t) =
  let site = Option.to_list d.site in
  let fixes, notes =
    match (d.kind, d.site) with
    | Local _, Some site when d.name = "self" ->
        ( [
            Diagnostic.fix "take `var self`"
              [ Diagnostic.replace (Span.point ~file:site.file site.start) "var " ];
          ],
          [ "a method that changes its receiver takes `var self` (D0029)" ] )
    | Local _, Some site -> (
        match let_before ctx.m.src.text site with
        | Some keyword ->
            ([ Diagnostic.fix "bind it with `var`" [ Diagnostic.replace keyword "var" ] ], [])
        | None -> ([], [ "only `var` bindings and an actor's `state` fields can be assigned" ]))
    | ( ( Local _ | Module _ | Type _ | Protocol | Actor _ | Type_param | Constructor _ | Fn _
        | Const | Sigil | Field ),
        _ ) ->
        ([], [ "only `var` bindings and an actor's `state` fields can be assigned" ])
  in
  Ctx.report ctx
    (Diagnostic.error Codes.not_var span
       (Printf.sprintf "`%s` is not a `var`, so it cannot be assigned" d.name)
       ~label:"assigned here"
       ~labels:(List.map (fun s -> Diagnostic.label s "bound here") site)
       ~notes ~fixes)

let captured (ctx : Ctx.t) (d : Def.t) (span : Span.t) =
  Ctx.report ctx
    (Diagnostic.error Codes.captured_assignment span
       (Printf.sprintf "a block cannot assign `%s`, which it captured" d.name)
       ~label:"assigned inside a block"
       ~labels:(List.map (fun s -> Diagnostic.label s "bound outside it") (Option.to_list d.site))
       ~notes:
         [
           "a block captures the values of the bindings it uses (D0043); use a `for` loop, or \
            return the new value from the block";
         ])

(** Checks that [place] can be assigned. *)
let assignable (ctx : Ctx.t) (place : expr) =
  match root place with
  | None -> ()
  | Some r -> (
      match Env.def_at ctx.env r.span with
      | None -> ()
      | Some d -> (
          match d.kind with
          | Local { var = true } ->
              let bound = Option.value (Hashtbl.find_opt ctx.env.depths d.id) ~default:0 in
              if bound < ctx.depth then captured ctx d r.span
          | Local { var = false }
          | Module _ | Type _ | Protocol | Actor _ | Type_param | Constructor _ | Fn _ | Const
          | Sigil | Field ->
              not_var ctx d r.span))

let check (ctx : Ctx.t) (place : expr) (op : assign_op) (value : expr)
    ~(infer : Ctx.t -> expr -> Ty.t) ~(check : Ctx.t -> expr -> Ty.t -> unit) =
  let t = infer ctx place in
  assignable ctx place;
  let arithmetic (op : binary_op) =
    let right =
      {
        Ops.check = (fun t -> check ctx value t);
        infer = (fun () -> infer ctx value);
        span = value.span;
      }
    in
    let result = Ops.arithmetic ctx op ~span:place.span ~left:t right in
    Errors.expect ctx value.span ~expected:t ~found:result
  in
  match op with
  | Assign -> check ctx value t
  | Add_assign -> arithmetic Add
  | Sub_assign -> arithmetic Sub
  | Mul_assign -> arithmetic Mul
  | Div_assign -> arithmetic Div
