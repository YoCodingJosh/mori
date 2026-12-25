(* Type annotations: the types a signature, binding or record field names, and the type
   parameters a generic item takes, whose bounds may name each other. *)

open Mori_syntax
open Ast

let rec type_expr ctx (t : type_expr) =
  match t.ty with
  | T_named { name; args } ->
      ignore (Names.type_name ctx name);
      List.iter (type_expr ctx) args
  | T_option t -> type_expr ctx t
  | T_unit | T_error -> ()
  | T_tuple ts -> List.iter (type_expr ctx) ts
  | T_function { params; result } ->
      List.iter (type_expr ctx) params;
      type_expr ctx result

(** The definition a named type refers to, for [impl] and [extend] targets. *)
let named_type ctx (t : type_expr) =
  match t.ty with
  | T_named { name; args } ->
      List.iter (type_expr ctx) args;
      Names.type_name ctx name
  | T_option _ | T_unit | T_error | T_tuple _ | T_function _ ->
      type_expr ctx t;
      None

let bound ctx (n : name) =
  ignore (Names.type_name ctx { qualifier = None; name = n; span = n.span })

(** Binds [params] in [frame], then resolves their bounds, which may name each other. *)
let type_params (ctx : Ctx.t) frame (params : type_param list) =
  List.iter
    (fun (p : type_param) ->
      ignore (Ctx.bind_type ctx frame ~span:p.param_name.span p.param_name.text Type_param))
    params;
  List.iter (fun (p : type_param) -> List.iter (bound ctx) p.bounds) params

let not_a_type (ctx : Ctx.t) (span : Mori_diag.Span.t) =
  Ctx.report ctx
    (Mori_diag.Diagnostic.error Mori_diag.Codes.unknown_type span "expected a type here"
       ~notes:[ "the brackets after a generic function or type hold types (D0005)" ])

(** A type written where an expression goes, as in [json.decode[List[Book]]]. *)
let rec of_expr (ctx : Ctx.t) (e : expr) =
  match e.expr with
  | E_constructor q -> ignore (Names.type_name ctx q)
  | E_index { target = { expr = E_constructor q; _ }; args } ->
      ignore (Names.type_name ctx q);
      List.iter (fun (a : arg) -> of_expr ctx a.value) args
  | E_try inner | E_paren inner -> of_expr ctx inner
  | E_tuple es -> List.iter (of_expr ctx) es
  | E_unit | E_error -> ()
  | E_index _ | E_literal _ | E_string _ | E_name _ | E_self | E_todo | E_list _ | E_map _
  | E_record _ | E_block _ | E_if _ | E_match _ | E_binary_literal _ | E_spawn _ | E_unsafe _
  | E_call _ | E_field _ | E_unary _ | E_message _ | E_within _ | E_binary _ ->
      not_a_type ctx e.span
