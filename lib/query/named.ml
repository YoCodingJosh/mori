(* Finding what a program declares by its name, for a question asked without a position:
   `Store.resolve`, `json.parse`, `parse(_:base:)` or `Show` (D0146). *)

open Mori_resolve
open Mori_types
module Pipeline = Mori_interp.Pipeline

(* A name with the module it is from before it, if [text] has one: `json.parse` for the `parse` of
   `std/json`. *)
let is text ~module_path names =
  List.exists
    (fun name -> text = name || text = Program.qualifier_of module_path ^ "." ^ name)
    names

let is_def text (d : Def.t) =
  is text ~module_path:d.module_path [ Def.qualified_name d; Def.signature d ]

let modules (c : Pipeline.checked) = c.resolved.program.order

(** What can be called by the name [text], in the program's files and the standard library. *)
let callables (c : Pipeline.checked) text =
  let program = c.resolved.program in
  let found = ref [] in
  let add meaning = found := meaning :: !found in
  let def (d : Def.t) =
    match d.kind with
    | Fn _ | Constructor _ | Sigil | Actor _ ->
        if is_def text d || match d.kind with Sigil -> d.name = text | _ -> false then
          add (Query.Definition d)
    | Module _ | Type _ | Protocol | Type_param | Const | Local _ | Field -> ()
  in
  let table t = Hashtbl.iter (fun _ ds -> List.iter def ds) t in
  List.iter
    (fun (m : Program.module_) ->
      table m.values;
      Hashtbl.iter (fun _ d -> def d) m.types;
      Hashtbl.iter (fun _ d -> def d) m.sigils;
      List.iter def m.extensions)
    (modules c);
  Hashtbl.iter (fun _ t -> table t) program.namespaces;
  Option.iter
    (fun (r : Checker.result) ->
      let env = r.env in
      (* An actor's own functions are called within it alone, by their plain names. *)
      List.iter
        (fun (m : Program.module_) ->
          Hashtbl.iter
            (fun _ (owner : Def.t) ->
              let member name = [ owner.name ^ "." ^ name ] in
              Option.iter
                (fun (p : Proto.protocol) ->
                  List.iter
                    (fun (x : Proto.method_) ->
                      if is text ~module_path:owner.module_path (member x.name) then
                        add (Protocol_method (owner, x.name)))
                    p.methods)
                (Hashtbl.find_opt env.protos owner.id);
              List.iter
                (fun (h : Proto.handler) ->
                  if
                    is text ~module_path:owner.module_path
                      (member h.name @ member (Messages.signature h))
                  then add (Handler h))
                (Option.value (Hashtbl.find_opt env.handlers owner.id) ~default:[]))
            m.types)
        (modules c))
    c.typed;
  !found

(** The protocols of the name [text]. *)
let protocols (c : Pipeline.checked) text =
  List.concat_map
    (fun (m : Program.module_) ->
      Hashtbl.fold
        (fun _ (d : Def.t) acc ->
          match d.kind with
          | Protocol when is_def text d -> d :: acc
          | Module _ | Type _ | Protocol | Actor _ | Type_param | Constructor _ | Fn _ | Const
          | Sigil | Local _ | Field ->
              acc)
        m.types [])
    (modules c)

(** The part of [text] that a program using it must have written: `resolve` for `Store.resolve(_:)`.
*)
let word text =
  let text = match String.index_opt text '(' with Some i -> String.sub text 0 i | None -> text in
  match String.rindex_opt text '.' with
  | Some i -> String.sub text (i + 1) (String.length text - i - 1)
  | None ->
      if String.starts_with ~prefix:"~" text then String.sub text 1 (String.length text - 1)
      else text
