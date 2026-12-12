(* Lexical scopes: a list of frames, innermost first. A module's items and imports form
   one frame and the prelude's names the outermost (D0057, D0061); a script's statements
   see the script names in a frame between them (D0060). Every body, parameter list and
   pattern adds a frame of its own. *)

type kind = Local | Items | Script | Prelude

type frame = {
  values : (string, Def.t list) Hashtbl.t;  (** several only for a function's overloads *)
  types : (string, Def.t) Hashtbl.t;
  kind : kind;
}

type t = frame list

let frame kind = { values = Hashtbl.create 8; types = Hashtbl.create 2; kind }

(** The nearest frame's definitions of [name] in the value namespace, and that frame. *)
let rec find_value (scope : t) name =
  match scope with
  | [] -> None
  | f :: rest -> (
      match Hashtbl.find_opt f.values name with
      | Some (_ :: _ as defs) -> Some (f, defs)
      | Some [] | None -> find_value rest name)

let rec find_type (scope : t) name =
  match scope with
  | [] -> None
  | f :: rest -> (
      match Hashtbl.find_opt f.types name with Some d -> Some (f, d) | None -> find_type rest name)

(** Binds [d] in [frame]'s value namespace, or returns the definition already there. *)
let bind_value frame (d : Def.t) =
  match Hashtbl.find_opt frame.values d.name with
  | Some (first :: _) -> Error first
  | Some [] | None ->
      Hashtbl.replace frame.values d.name [ d ];
      Ok ()

let bind_type frame (d : Def.t) =
  match Hashtbl.find_opt frame.types d.name with
  | Some first -> Error first
  | None ->
      Hashtbl.replace frame.types d.name d;
      Ok ()

(** Every name visible in either namespace, for suggestions. *)
let value_names (scope : t) =
  List.concat_map (fun f -> Hashtbl.fold (fun name _ acc -> name :: acc) f.values []) scope

let type_names (scope : t) =
  List.concat_map (fun f -> Hashtbl.fold (fun name _ acc -> name :: acc) f.types []) scope
