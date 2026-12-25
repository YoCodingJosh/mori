(* Loading modules: reading, parsing and collecting each one, then the modules it
   imports, depth first. A `std/` path reads the embedded standard library (D0057) and
   any other path a file under the source root (D0037), or under that of a package (D0149). The path stack catches import
   cycles, which D0037 forbids; the prelude is not an import, so its own imports of std
   modules make no cycle. *)

open Mori_diag
open Mori_syntax
module P = Program

let std_prefix = "std/"
let std_name path = String.sub path 4 (String.length path - 4)

(* The package named [name] that a loaded module is in. The program's own is known even outside a
   project, where it has no manifest and depends on nothing. *)
let own prog =
  match prog.P.packages with
  | Some { own = Ok own; _ } -> own
  | Some { own = Error _; _ } | None ->
      { Package.name = ""; root = prog.P.root; depends = []; uses = [ Ffi; Unsafe ] }

let package prog name =
  if name = "" then Ok (own prog)
  else
    match prog.P.packages with
    | Some set -> set.find name
    | None -> Ice.fail "Load.package: `%s` is in no project" name

(* A module's file, for one of the project's or of a package's. A root of "." adds nothing, so
   messages show `lib/a.mori`. *)
let module_file (p : Package.t) path =
  if p.root = "." then path ^ ".mori" else Filename.concat p.root (path ^ ".mori")

(* Where an import leads. *)
type found = { text : string; file : string; package : string }

(* A std module's embedded text, or a project module's file. *)
let read_file (p : Package.t) ~read path =
  if String.starts_with ~prefix:std_prefix path then
    List.assoc_opt (std_name path) Std_sources.all
    |> Option.map (fun text ->
        { text; file = "stdlib/" ^ std_name path ^ ".mori"; package = "std" })
  else
    let file = module_file p (snd (Package.split path)) in
    read file |> Option.map (fun text -> { text; file; package = p.name })

(* Code that `Mori.eval` checks has a std/script of its own, whose `env` holds only what was
   granted to it (D0085). *)
let read_source prog p ~read path =
  match prog.P.plugin with
  | Some plugin when path = "std/script" ->
      Some { text = plugin.script; file = "stdlib/script.mori"; package = "std" }
  | Some _ | None -> read_file p ~read path

(* Each C struct an extern block declares becomes a type item of its own after the block,
   marked as a C struct and public when the block is (D0109, D0118). So the passes that read
   types see it as any record type; the block keeps its functions. *)
let hoist_c_structs (file : Ast.file) =
  let hoist = function
    | Ast.Top_item ({ item = I_extern block; pub; _ } as i) ->
        let structs, functions =
          List.partition_map
            (fun (m : Ast.member) ->
              match m.member with
              | M_type t ->
                  Either.Left
                    (Ast.Top_item
                       {
                         item = I_type { t with c_struct = true };
                         span = m.span;
                         id = m.id;
                         docs = m.docs;
                         pub;
                       })
              | M_fn _ | M_handler _ | M_state _ | M_error -> Right m)
            block.functions
        in
        Ast.Top_item { i with item = I_extern { block with functions } } :: structs
    | (Top_item _ | Top_stmt _) as top -> [ top ]
  in
  { file with top = List.concat_map hoist file.top }

(* A package's manifest says whether it calls C or has `unsafe` code, which `mori add` asks about, so
   code that the manifest does not mention is an error (D0149). *)
let undeclared_uses prog ~package:name tokens =
  if name <> "std" && Option.is_some prog.P.packages then
    match package prog name with
    | Error _ -> ()
    | Ok p ->
        List.iter
          (fun (use, span) ->
            if not (List.mem use p.uses) then
              let word = Package.use_name use in
              P.report prog
                (Diagnostic.error Codes.undeclared_use span
                   (match use with
                   | Package.Ffi -> "`mori.toml` does not say that this package calls C"
                   | Unsafe -> "`mori.toml` does not say that this package has `unsafe` code")
                   ~notes:
                     [
                       Printf.sprintf
                         "under `[package]`, `uses = [\"%s\"]` says so, and `mori add` asks before \
                          it installs such a package (D0149)"
                         word;
                     ]))
          (Package.uses_of tokens)

(* The new module's tables are empty until [Collect] fills them. With [examples], its doc
   examples join it as tests (D0040). *)
let make prog ~path ~package ~examples src =
  let result = Parser.parse src in
  List.iter (P.report prog) (Parser.diagnostics result);
  undeclared_uses prog ~package result.tokens;
  let result = { result with file = hoist_c_structs result.file } in
  let file =
    if not examples then result.file
    else
      let tests, diagnostics = Doc_examples.items src result.file ~first_id:result.next_id in
      List.iter (P.report prog) diagnostics;
      { result.file with top = result.file.top @ List.map (fun i -> Ast.Top_item i) tests }
  in
  {
    P.path;
    package;
    src;
    file;
    std = package = "std";
    types = Hashtbl.create 16;
    values = Hashtbl.create 32;
    sigils = Hashtbl.create 2;
    extensions = [];
    items = Scope.frame Items;
    imports = [];
  }

let path_text (import : Ast.import) =
  String.concat "/" (List.map (fun (n : Ast.name) -> n.text) import.path)

let path_span (import : Ast.import) =
  match (import.path, List.rev import.path) with
  | first :: _, last :: _ -> Span.cover first.span last.span
  | [], _ | _, [] -> import.span

(* The module that [import] names in the package [p]: one of its own, or of a package it lists. *)
let in_package (p : Package.t) path =
  match String.index_opt path '/' with
  | Some i when List.mem (String.sub path 0 i) p.depends -> "@" ^ path
  | _ when String.starts_with ~prefix:std_prefix path -> path
  | Some _ | None -> Package.own_module p path

(** The path of the module that [import] names in [m] (Package). *)
let target prog (m : P.module_) import =
  let path = path_text import in
  if m.std then path
  else match package prog m.package with Ok p -> in_package p path | Error _ -> path

let std_modules () = List.map (fun (name, _) -> std_prefix ^ name) Std_sources.all

let unknown_module prog (p : Package.t) (import : Ast.import) id =
  let span = path_span import in
  let path = Def.written_path id in
  let suggestion =
    if String.starts_with ~prefix:std_prefix path then Suggest.closest path (std_modules ())
    else None
  in
  P.report prog
    (Diagnostic.error Codes.unknown_module span
       (Printf.sprintf "there is no module `%s`" path)
       ?label:(Option.map (Printf.sprintf "did you mean `%s`?") suggestion)
       ~fixes:
         (Option.to_list
            (Option.map
               (fun s ->
                 Diagnostic.fix (Printf.sprintf "import `%s`" s) [ Diagnostic.replace span s ])
               suggestion))
       ~notes:
         (if String.starts_with ~prefix:std_prefix path then []
          else if Option.is_some prog.P.plugin then
            [ "code that `Mori.eval` runs imports only `std/` modules, since it reads no file" ]
          else
            Printf.sprintf "looked for %s" (module_file p (snd (Package.split id)))
            ::
            (match prog.P.packages with
            | Some { own = Error why; _ } when p.name = "" -> [ why ]
            | Some _ | None -> [])))

let unusable prog (import : Ast.import) (t : Package.trouble) =
  match import.path with
  | first :: _ -> P.report prog (Diagnostic.error t.code first.span t.problem ~notes:t.notes)
  | [] -> Ice.fail "Load.unusable: an import of a package has a path"

let cycle prog (import : Ast.import) ~stack path =
  (* [stack] runs from the importing module back to the first one loaded. *)
  let rec upto acc = function
    | [] -> acc
    | p :: rest -> if p = path then p :: acc else upto (p :: acc) rest
  in
  let chain = upto [] stack @ [ path ] in
  P.report prog
    (Diagnostic.error Codes.import_cycle (path_span import)
       (Printf.sprintf "importing `%s` here makes a cycle" (Def.written_path path))
       ~notes:
         [
           String.concat " imports "
             (List.map (fun p -> Printf.sprintf "`%s`" (Def.written_path p)) chain);
           "move what the modules share into a module that neither imports";
         ])

(** Loads the module at [path] and everything it imports, unless already loaded. [stack] holds the
    paths being loaded, innermost first. *)
let rec load prog ~read ~stack ?import path =
  match P.find_module prog path with
  | Some m ->
      if List.mem path stack then Option.iter (fun i -> cycle prog i ~stack path) import;
      Some m
  | None -> (
      match package prog (fst (Package.split path)) with
      | Error trouble ->
          Option.iter (fun i -> unusable prog i trouble) import;
          None
      | Ok p -> (
          match read_source prog p ~read path with
          | None ->
              Option.iter (fun i -> unknown_module prog p i path) import;
              None
          | Some { text; file; package } ->
              let src = Source.make ~id:(P.fresh_file prog) ~path:file text in
              Some (add prog ~read ~stack ~path ~package src)))

(** Adds an already-read module, such as the file being checked, and loads its imports. *)
and add ?(examples = false) prog ~read ~stack ~path ~package src =
  let m = make prog ~path ~package ~examples src in
  Hashtbl.replace prog.P.modules path m;
  prog.order <- m :: prog.order;
  Collect.module_ prog m;
  let stack = path :: stack in
  m.imports <-
    List.filter_map
      (fun (import : Ast.import) -> load prog ~read ~stack ~import (target prog m import))
      m.file.imports;
  m
