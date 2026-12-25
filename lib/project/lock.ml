(* `mori.lock` (D0149): exactly which packages a project uses, so that everyone who works on it has
   the same. `mori add` writes it. *)

open Mori_diag

let file = "mori.lock"

type origin =
  | Git of { url : string; commit : string; hash : string  (** of its files (Tree) *) }
  | Folder of string  (** from the project's directory; it is used where it is *)

type entry = {
  name : string;
  version : Version.t;
  origin : origin;
  uses : Mori_resolve.Package.use list;  (** what was agreed to when it was added *)
}

type t = entry list

let entry_text e =
  let field key text = Printf.sprintf "%s = \"%s\"\n" key text in
  let origin =
    match e.origin with
    | Git { url; commit; hash } -> field "git" url ^ field "commit" commit ^ field "hash" hash
    | Folder path -> field "path" path
  in
  let uses =
    match e.uses with
    | [] -> ""
    | uses ->
        let name u = Printf.sprintf "\"%s\"" (Mori_resolve.Package.use_name u) in
        Printf.sprintf "uses = [%s]\n" (String.concat ", " (List.map name uses))
  in
  Printf.sprintf "\n[%s]\n%s%s%s" e.name (field "version" (Version.to_string e.version)) origin uses

let text (t : t) =
  "# `mori add` writes this file. Commit it, so that everyone gets these exact packages.\n"
  ^ String.concat "" (List.map entry_text (List.sort (fun a b -> compare a.name b.name) t))

(** The entries that [text] has, or [None] when it is not what {!text} writes. *)
let read text : t option =
  let tables, wrong = Toml.parse (Source.make ~id:0 ~path:file text) in
  let entry (t : Toml.table) =
    let value key =
      List.find_map
        (fun (e : Toml.entry) -> if e.key = key then Some e.value.value else None)
        t.entries
    in
    let field key = match value key with Some (String s) -> Some s | _ -> None in
    let origin =
      match (field "git", field "commit", field "hash", field "path") with
      | Some url, Some commit, Some hash, None -> Some (Git { url; commit; hash })
      | None, None, None, Some path -> Some (Folder path)
      | _ -> None
    in
    let use (v : Toml.value) =
      match v.value with String s -> Mori_resolve.Package.use_of_name s | List _ | Table _ -> None
    in
    let uses = match value "uses" with Some (List vs) -> List.filter_map use vs | _ -> [] in
    match (Manifest.is_name t.name, Option.bind (field "version") Version.of_string, origin) with
    | true, Some version, Some origin -> Some { name = t.name; version; origin; uses }
    | _ -> None
  in
  let entries = List.map entry tables in
  if wrong <> [] || List.mem None entries then None else Some (List.filter_map Fun.id entries)
