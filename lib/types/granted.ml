(* A plugin's `env` holds only the capabilities granted to it (D0049, D0085), so reading
   one of `Env`'s other fields from it gets an error of its own, saying what it holds. *)

open Mori_diag
open Mori_syntax
open Ast
module Def = Mori_resolve.Def
module P = Mori_resolve.Program
module Plugin = Mori_resolve.Plugin

(* Every capability a script can name: the fields of the prelude's [Env], and [dir], which a
   plugin's [env] holds when it is granted a directory. *)
let env_fields (env : Env.t) =
  let prelude =
    match P.find_module env.prog "std/prelude" with
    | Some m -> (
        match Option.bind (Hashtbl.find_opt m.types "Env") Def.record_fields with
        | Some fields -> List.map (fun (d : Def.t) -> d.name) fields
        | None -> [])
    | None -> []
  in
  prelude @ List.map (fun (c : Plugin.capability) -> c.field) Plugin.capabilities

(** Whether reading [field] of a value of type [t] names a capability not granted to the plugin, in
    which case it is reported. *)
let not_granted (ctx : Ctx.t) t (field : name) ~granted =
  match Ty.repr t with
  | Con (d, _) when Plugin.is_env_type d && List.mem field.text (env_fields ctx.env) ->
      let holds =
        match granted with
        | [] -> "it was granted nothing"
        | names -> "its `env` holds " ^ String.concat ", " (List.map (Printf.sprintf "`%s`") names)
      in
      Ctx.report ctx
        (Diagnostic.error Codes.not_granted field.span
           (Printf.sprintf "`env.%s` was not granted to this plugin" field.text)
           ~notes:[ holds ]);
      true
  | Con _ | Tuple _ | Fn _ | Var _ | Param _ | Error -> false
