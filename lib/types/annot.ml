(* Written types: what an annotation, a signature or a declaration's field names, read
   through the definitions the resolver bound. A generic type takes exactly as many
   arguments as it declares parameters. A name the resolver could not bind has been
   reported already, so it becomes the error type. *)

open Mori_diag
open Mori_syntax
module Def = Mori_resolve.Def
open Ast

let arity (env : Env.t) (d : Def.t) = Option.value (Hashtbl.find_opt env.arities d.id) ~default:0

(** Reports a generic type or function given the wrong number of type arguments. *)
let wrong_arity (env : Env.t) (d : Def.t) (span : Span.t) ~expected ~given =
  let plural n = if n = 1 then "" else "s" in
  Env.report env
    (Diagnostic.error Codes.type_arity span
       (Printf.sprintf "`%s` takes %d type argument%s, but %d %s given" (Def.qualified_name d)
          expected (plural expected) given
          (if given = 1 then "is" else "are"))
       ~notes:
         [
           (if expected = 0 then Printf.sprintf "`%s` is not generic" (Def.qualified_name d)
            else
              Printf.sprintf "write `%s[%s]`" (Def.qualified_name d)
                (String.concat ", " (List.init expected (fun _ -> "_"))));
         ])

(** The type a named definition makes with [args]. *)
let named (env : Env.t) (d : Def.t) (args : Ty.t list) (span : Span.t) =
  match d.kind with
  | Type_param ->
      Ty.Param
        (Option.value (List.assoc_opt d.id env.restated) ~default:{ Ty.pid = d.id; name = d.name })
  | Type _ when args = [] && Known.is d env.known.dir ->
      (* `Dir` alone can read and write (D0063). *)
      Ty.Con (d, [ Known.con env.known.read_write ])
  | Type _ when args = [] && (Known.is d env.known.regex || Known.is d env.known.match_) ->
      (* Captures that a written type does not track; a signature gives them a parameter
         (Captures.in_signature, D0067). *)
      Ty.Con (d, [ Ty.Error ])
  | Type _ | Protocol | Actor _ ->
      if List.length args = arity env d then Ty.Con (d, args)
      else begin
        wrong_arity env d span ~expected:(arity env d) ~given:(List.length args);
        Ty.Error
      end
  | Module _ | Constructor _ | Fn _ | Const | Sigil | Local _ | Field -> Ty.Error

let rec type_expr (env : Env.t) (t : type_expr) : Ty.t =
  match t.ty with
  | T_named { name; args } -> (
      let args = List.map (type_expr env) args in
      match Env.def_at env name.name.span with
      | Some d -> (
          (* An extend block's `Self` is the type it names, arguments and all (D0044). *)
          match Hashtbl.find_opt env.prog.self_aliases d.id with
          | Some written -> type_expr env written
          | None -> named env d args t.span)
      | None -> Ty.Error)
  | T_option inner -> Known.option env.known (type_expr env inner)
  | T_unit -> Ty.unit
  | T_tuple ts -> Ty.Tuple (List.map (type_expr env) ts)
  | T_function { params; result } -> Ty.Fn (List.map (type_expr env) params, type_expr env result)
  | T_error -> Ty.Error

(** A type parameter list's parameters, by the definitions the resolver made for them. *)
let type_params (env : Env.t) (params : type_param list) =
  List.filter_map
    (fun (p : type_param) ->
      Option.map
        (fun (d : Def.t) -> { Ty.pid = d.id; name = d.name })
        (Env.def_at env p.param_name.span))
    params

(** A type written where an expression goes, as in [json.decode[List[Book]]] (D0005). [T?] there
    parses as [?] applied to [T]. *)
let rec of_expr (env : Env.t) (e : expr) : Ty.t =
  match e.expr with
  | E_constructor q -> (
      match Env.def_at env q.name.span with Some d -> named env d [] q.span | None -> Ty.Error)
  | E_index { target = { expr = E_constructor q; _ }; args } -> (
      let args = List.map (fun (a : arg) -> of_expr env a.value) args in
      match Env.def_at env q.name.span with Some d -> named env d args e.span | None -> Ty.Error)
  | E_try inner -> Known.option env.known (of_expr env inner)
  | E_paren inner -> of_expr env inner
  | E_tuple es -> Ty.Tuple (List.map (of_expr env) es)
  | E_unit -> Ty.unit
  | E_index _ | E_literal _ | E_string _ | E_name _ | E_self | E_todo | E_list _ | E_map _
  | E_record _ | E_block _ | E_if _ | E_match _ | E_binary_literal _ | E_spawn _ | E_unsafe _
  | E_call _ | E_field _ | E_unary _ | E_message _ | E_within _ | E_binary _ | E_error ->
      Ty.Error
