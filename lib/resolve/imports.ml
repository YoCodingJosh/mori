(* Each module's items frame: its own items, then what each import brings in. `import
   std/json` binds `json` for qualified access, and `import std/http.{Request}` binds
   `Request` itself (D0037). An imported name may not clash with one the module defines
   or another import brings in (D0061), and only `pub` names can be imported. *)

open Mori_diag
open Mori_syntax
module P = Program

let clash prog ~(here : P.module_) ~(span : Span.t) name (first : Def.t) =
  let message =
    match first.kind with
    | Module path ->
        Printf.sprintf "`%s` already names the module `%s`" name (Def.written_path path)
    | Type _ | Protocol | Actor _ | Type_param | Constructor _ | Fn _ | Const | Sigil | Local _
    | Field ->
        if first.module_path = here.path then Printf.sprintf "this module defines `%s` too" name
        else Printf.sprintf "`%s` is already imported from `%s`" name (Def.module_name first)
  in
  P.report prog
    (Diagnostic.error Codes.duplicate_definition span message
       ~labels:
         (Option.to_list (Option.map (fun s -> Diagnostic.label s "first defined here") first.site))
       ~notes:[ "name it through its module instead, or rename one of them" ])

(* Whether [a] and [b] are overloads that one module declares, whose labels it has checked (D0007). *)
let overloads (a : Def.t) (b : Def.t) =
  match (a.kind, b.kind) with
  | Fn _, Fn _ -> a.module_path = b.module_path
  | ( ( Module _ | Type _ | Protocol | Actor _ | Type_param | Constructor _ | Fn _ | Const | Sigil
      | Local _ | Field ),
      _ ) ->
      false

(* Binds an imported definition, unless the frame already has that very definition. *)
let bind prog ~here (frame : Scope.frame) ~(span : Span.t) (d : Def.t) =
  let existing =
    match d.kind with
    | Type _ | Protocol | Actor _ | Type_param ->
        Option.to_list (Hashtbl.find_opt frame.types d.name)
    | Module _ | Constructor _ | Fn _ | Const | Sigil | Local _ | Field ->
        P.values_of frame.values d.name
  in
  if List.exists (fun (e : Def.t) -> e.id = d.id) existing then ()
  else
    match existing with
    | first :: _ when not (List.for_all (overloads d) existing) ->
        clash prog ~here ~span d.name first
    | [] | _ :: _ -> (
        match d.kind with
        | Type _ | Protocol | Actor _ | Type_param -> Hashtbl.replace frame.types d.name d
        | Module _ | Constructor _ | Fn _ | Const | Sigil | Local _ | Field ->
            Hashtbl.replace frame.values d.name (P.values_of frame.values d.name @ [ d ]))

let private_name prog (target : P.module_) (name : Ast.name) =
  P.report prog
    (Diagnostic.error Codes.private_item name.span
       (Printf.sprintf "`%s` is private to `%s`" name.text (Def.written_path target.path))
       ~notes:
         [
           Printf.sprintf "only `pub` names can be used outside `%s`" (Def.written_path target.path);
         ])

let not_found prog (target : P.module_) (name : Ast.name) =
  let public =
    Hashtbl.fold (fun n (d : Def.t) acc -> if d.pub then n :: acc else acc) target.types []
  in
  let public =
    Hashtbl.fold
      (fun n ds acc -> if List.exists (fun (d : Def.t) -> d.pub) ds then n :: acc else acc)
      target.values public
  in
  let suggestion = Suggest.closest name.text public in
  P.report prog
    (Diagnostic.error Codes.not_in_module name.span
       (Printf.sprintf "`%s` has no `%s`" (Def.written_path target.path) name.text)
       ?label:(Option.map (Printf.sprintf "did you mean `%s`?") suggestion)
       ~fixes:
         (Option.to_list
            (Option.map
               (fun s ->
                 Diagnostic.fix (Printf.sprintf "import `%s`" s) [ Diagnostic.replace name.span s ])
               suggestion)))

(** Looks up [name] among [target]'s definitions for a use in [from], reporting a name that is
    missing or private. *)
let member prog ~(from : P.module_) (target : P.module_) (name : Ast.name) =
  match P.defined_in target name.text with
  | [] ->
      not_found prog target name;
      []
  | defs -> (
      match List.filter (fun (d : Def.t) -> d.pub || target.path = from.path) defs with
      | [] ->
          private_name prog target name;
          []
      | visible -> visible)

let import_one prog (m : P.module_) (frame : Scope.frame) (import : Ast.import) =
  match P.find_module prog (Load.target prog m import) with
  | None -> () (* [Load] reported it *)
  | Some target -> (
      match import.names with
      | None ->
          let qualifier = P.qualifier_of target.path in
          let d = P.def prog m ~site:(Load.path_span import) qualifier (Module target.path) in
          P.use prog (Load.path_span import) (One d);
          bind prog ~here:m frame ~span:(Load.path_span import) d
      | Some names ->
          List.iter
            (fun (name : Ast.name) ->
              let defs = member prog ~from:m target name in
              if defs <> [] then P.use prog name.span (Overloads defs);
              List.iter (bind prog ~here:m frame ~span:name.span) defs)
            names)

(** The items frame of [m]: its own items and its imports. *)
let frame prog (m : P.module_) =
  let frame = Scope.frame Items in
  Hashtbl.iter (fun name d -> Hashtbl.replace frame.types name d) m.types;
  Hashtbl.iter (fun name ds -> Hashtbl.replace frame.values name ds) m.values;
  List.iter (import_one prog m frame) m.file.imports;
  frame

(* What D0037 asks a module's header to say: [lib/string-ext] holds [module StringExt]. *)
let expected_header path =
  P.qualifier_of path |> String.split_on_char '-'
  |> List.concat_map (String.split_on_char '_')
  |> List.map String.capitalize_ascii |> String.concat ""

(** Checks that a project module's header, if it has one, names it after its file (D0037). The file
    a program runs from is held to it too, so importing that file later changes nothing. *)
let check_name prog (m : P.module_) =
  let expected = expected_header m.path in
  match m.file.module_name with
  | Some n when n.text <> expected ->
      P.report prog
        (Diagnostic.error Codes.module_header n.span
           (Printf.sprintf "the module in `%s.mori` is named `%s`" (Def.written_path m.path) n.text)
           ~label:(Printf.sprintf "expected `%s`" expected)
           ~notes:[ "a module's header names it after its file, in UpperCamelCase" ]
           ~fixes:
             [
               Diagnostic.fix
                 (Printf.sprintf "name it `%s`" expected)
                 [ Diagnostic.replace n.span expected ];
             ])
  | Some _ | None -> ()

(** Checks that a project module [import] reads has a header: a file without one is a script. *)
let check_importable prog (import : Ast.import) (m : P.module_) =
  match m.file.module_name with
  | Some _ -> ()
  | None ->
      let expected = expected_header m.path in
      let start = Span.point ~file:m.src.id 0 in
      P.report prog
        (Diagnostic.error Codes.module_header (Load.path_span import)
           (Printf.sprintf "`%s.mori` has no `module` header, so it cannot be imported"
              (Def.written_path m.path))
           ~notes:[ "a file without a header is a script, and only a module can be imported" ]
           ~fixes:
             [
               Diagnostic.fix
                 (Printf.sprintf "add `module %s`" expected)
                 [ Diagnostic.replace start (Printf.sprintf "module %s\n\n" expected) ];
             ])
