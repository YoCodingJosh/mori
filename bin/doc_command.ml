(* `mori doc`: the project's reference (D0158), as a folder of pages or as JSON.

   It writes only into a folder that is new, empty or its own. A list of what it wrote, kept in the
   folder, is how it knows its own, and which pages of modules that are gone to remove. *)

open Mori_diag
open Mori_doc

(* What to document, and the folder its pages go to unless the command says. *)
type subject = {
  name : string;
  version : string;
  modules : Reference.module_ list;
  folder : string;
}

let refuse message =
  Printf.eprintf "mori doc: %s\n%!" message;
  Error 1

let ( let* ) = Result.bind

(** {1 What there is to document} *)

let of_project () =
  let* project, _, manifest =
    Project_command.project ~wanted:"give `--std` for the standard library" "doc"
  in
  let src = Mori_project.Project.from_here (Mori_project.Project.src project) in
  let* files = Project_command.files ~command:"doc" { name = manifest.name; src } in
  let* checked =
    Check_command.programs (Mori_query.Workspace.entry_points ~read:Check_command.read files)
  in
  let sources = List.concat_map (fun (c : Check_command.checked) -> c.resolved.sources) checked in
  let diagnostics =
    Check_command.once ~sources
      (List.concat_map (fun (c : Check_command.checked) -> c.diagnostics) checked)
  in
  if List.exists Diagnostic.is_error diagnostics then begin
    Report.print Human ~sources diagnostics;
    Error 1
  end
  else
    Ok
      {
        name = manifest.name;
        version = Mori_project.Version.to_string manifest.version;
        modules =
          Reference.of_programs
            ~wanted:(fun m -> m.package = "" && not m.std)
            (List.map (fun (c : Check_command.checked) -> c.resolved) checked);
        folder = Mori_project.Project.(from_here (Filename.concat project.dir "doc"));
      }

(* A program that imports all of it has all of it. *)
let of_std () =
  let imports =
    List.filter_map
      (fun (name, _) ->
        if name = "prelude" || name = "script" then None else Some ("import std/" ^ name))
      Mori_resolve.Std_sources.all
  in
  let resolved =
    Mori_resolve.Resolver.resolve
      ~read:(fun _ -> None)
      ~root:"." ~path:"std.mori"
      (String.concat "\n" imports ^ "\n")
  in
  if List.exists Diagnostic.is_error resolved.diagnostics then
    Ice.fail "Doc_command.of_std: the standard library does not resolve";
  {
    name = "std";
    version = Build_info.version;
    modules = Reference.of_programs ~wanted:(fun m -> m.std) [ resolved ];
    folder = "std-doc";
  }

(** {1 Writing pages} *)

let list_file = ".mori-doc"
let list_header = "Written by `mori doc`, which removes the files below when it runs again."

(* The files an earlier run left in [dir], or [None] if it is not a folder of ours. A name that
   leads out of the folder was not written by us. *)
let written_before dir =
  match In_channel.with_open_bin (Filename.concat dir list_file) In_channel.input_all with
  | exception Sys_error _ -> None
  | text -> (
      let inside name =
        name <> "" && Filename.is_relative name
        && List.for_all
             (fun part -> part <> ".." && part <> "." && part <> "")
             (String.split_on_char '/' name)
      in
      match String.split_on_char '\n' text with
      | header :: names when header = list_header -> Some (List.filter inside names)
      | _ -> None)

let is_free dir =
  match Sys.readdir dir with
  | names -> names = [||]
  | exception Sys_error _ -> not (Sys.file_exists dir)

let write dir (name, text) =
  let path = Filename.concat dir name in
  Directory.make (Filename.dirname path);
  Out_channel.with_open_bin path (fun oc -> output_string oc text)

(* The folder a project's pages go to by default is made again at will, so git need not keep it.
   One that someone chose may be there to be kept. *)
let write_pages ~chosen dir files =
  let files = if chosen then files else (".gitignore", "*\n") :: files in
  let* before =
    match written_before dir with
    | Some names -> Ok names
    | None when is_free dir -> Ok []
    | None ->
        refuse
          (Printf.sprintf
             "%s has files that `mori doc` did not write; give another folder with `-o`" dir)
  in
  match
    List.iter
      (fun name ->
        let path = Filename.concat dir name in
        if (not (List.mem_assoc name files)) && Sys.file_exists path then Sys.remove path)
      before;
    (* First, so that a run that stops half way still leaves a folder of ours. *)
    write dir (list_file, String.concat "\n" (list_header :: List.map fst files) ^ "\n");
    List.iter (write dir) files
  with
  | () -> Ok ()
  | exception Sys_error why -> refuse why

let run ~json ~std output =
  let result =
    let* subject = if std then Ok (of_std ()) else of_project () in
    let { name; version; modules; folder } = subject in
    if modules = [] then refuse "nothing here is `pub`, so there is nothing to document"
    else if json then begin
      print_string (Doc_json.text ~name ~version modules);
      Ok ()
    end
    else
      (* The standard library's own pages have it beside them. *)
      let elsewhere = if std then [] else (of_std ()).modules in
      let dir = Option.value output ~default:folder in
      let* () =
        write_pages ~chosen:(Option.is_some output) dir
          (Pages.files ~name ~version ~std:elsewhere modules)
      in
      Printf.printf "wrote %s, on %d %s\n"
        (Filename.concat dir "index.html")
        (List.length modules)
        (if List.length modules = 1 then "module" else "modules");
      Ok ()
  in
  match result with Ok () -> 0 | Error code -> code
