(* What the checker asks of a call to `Mori.eval[T]` in the program that makes it (D0086): [T]
   holds no function. A function a plugin gave back would run in its caller's process, outside
   the plugin's budget and with the capabilities granted to it, long after the plugin ended. *)

open Mori_diag
module Def = Mori_resolve.Def

(** Whether [d] is the prelude's `Mori.eval`. *)
let is_eval (d : Def.t) =
  d.module_path = "std/prelude" && d.name = "eval"
  &&
  match d.kind with
  | Fn { owner = Some "Mori"; _ } -> true
  | Fn _ | Local _ | Module _ | Type _ | Protocol | Actor _ | Type_param | Constructor _ | Const
  | Sigil | Field ->
      false

(** The first function type in [t], through tuples and type arguments. No standard type has a
    function inside it otherwise, so a plugin can build no other value that holds one. *)
let rec function_in t =
  match Ty.repr t with
  | Fn _ as f -> Some f
  | Tuple ts -> List.find_map function_in ts
  | Con (_, args) -> List.find_map function_in args
  | Var _ | Param _ | Error -> None

(* The [T] of `Mori.eval`'s type [t] where it is used: [(String, ...) -> Result[T, EvalError]]. *)
let asked t =
  match Ty.repr t with
  | Fn (_, result) -> (
      match Ty.repr result with
      | Con (_, t :: _) -> Some t
      | Con _ | Tuple _ | Fn _ | Var _ | Param _ | Error -> None)
  | Con _ | Tuple _ | Var _ | Param _ | Error -> None

(** Why `Mori.eval` cannot give [asked], if it holds a function, with [asked] as module [here]
    writes it. *)
let cannot_give ~here asked =
  Option.map
    (fun f ->
      Printf.sprintf "`Mori.eval` cannot give `%s`, %s" (Ty_print.to_string ~here asked)
        (if f == Ty.repr asked then "which is a function" else "which holds a function"))
    (function_in asked)

let report (ctx : Ctx.t) ~(span : Span.t) asked =
  Option.iter
    (fun message ->
      Ctx.report ctx
        (Diagnostic.error Codes.eval_function span message
           ~notes:
             [
               "a function a plugin gave would run in this process, outside the plugin's budget \
                and with the capabilities granted to it (D0086)";
             ]))
    (cannot_give ~here:(Ctx.here ctx) asked)

(** Checks, once the types of the item settle, the [T] of `Mori.eval` used at [span] with type [t].
*)
let check (ctx : Ctx.t) ~span t =
  ctx.env.later <- (fun () -> Option.iter (report ctx ~span) (asked t)) :: ctx.env.later
