(* `mori check`: checks each file (Pipeline) and reports the diagnostics, in the human form
   or with --json as one JSON array. Each file is its own program, whose imports are
   read from its project's `src/`, or its own directory outside a project (D0037, D0147). *)

open Mori_diag
module Pipeline = Mori_interp.Pipeline

let read path =
  try Some (In_channel.with_open_bin path In_channel.input_all) with Sys_error _ -> None

type checked = Pipeline.checked = {
  resolved : Mori_resolve.Resolver.result;
  typed : Mori_types.Checker.result option;
  constants : (Mori_diag.Span.t, Mori_core.Ir.expr) Hashtbl.t;
  diagnostics : Diagnostic.t list;
}

type plugin = {
  grants : string list;  (** the capabilities granted, by their [Grant] constructors' names *)
  returns : (Mori_types.Ty.t * string) option;
      (** the type its last statement must have, and the module whose names write it *)
}
(** Code checked as `Mori.eval` checks it (D0085). *)

let load = Mori_interp.Eval.load

(** Checks the file at [path], or with [plugin] checks it as `Mori.eval` checks code: it imports no
    project module, since a plugin reads no file it was not granted. *)
let check_one ?(examples = false) ?plugin ~first_file path =
  match Report.read ~command:"check" path with
  | None -> None
  | Some text -> (
      match plugin with
      | None ->
          let { Mori_project.Project.root; name } = Mori_project.Project.place path in
          Some
            (Pipeline.check ~prelude:Mori_driver.Checked_prelude.fresh ~load ~examples ?name
               ?packages:(Mori_project.Packages.of_file path)
               ~read ~root ~first_file ~path text)
      | Some p ->
          Some
            (Pipeline.check ~load
               ~plugin:(Mori_resolve.Plugin.make p.grants)
               ?returns:p.returns
               ~read:(fun _ -> None)
               ~root:"." ~first_file ~path text))

(** The type [text] names, as a program that imports every std module reads it, or the first error
    in it. *)
let returns_type text =
  let imports =
    List.filter_map
      (fun (name, _) ->
        if name = "prelude" || name = "script" then None else Some ("import std/" ^ name))
      Mori_resolve.Std_sources.all
  in
  let src = String.concat "\n" (imports @ [ ""; "fn returns(_ value: " ^ text ^ ") {}"; "" ]) in
  let c = Pipeline.check ~load ~read ~root:"." ~first_file:0 ~path:"returns.mori" src in
  match (List.find_opt Diagnostic.is_error c.diagnostics, c.typed) with
  | Some d, _ -> Error d.message
  | None, None -> Error "it does not check"
  | None, Some typed -> (
      let fn = Mori_resolve.Program.values_of c.resolved.main.values "returns" in
      match
        List.filter_map (fun (d : Mori_resolve.Def.t) -> Hashtbl.find_opt typed.env.values d.id) fn
      with
      | [ { body; _ } ] -> (
          match Mori_types.Ty.repr body with
          | Fn ([ t ], _) -> (
              let here = c.resolved.main.path in
              match Mori_types.Eval_call.cannot_give ~here t with
              | Some message -> Error message
              | None -> Ok (t, here))
          | Con _ | Tuple _ | Fn _ | Var _ | Param _ | Error -> Error "it is not a type")
      | _ -> Error "it is not a type")

(* Two programs of a project that import one module both report what is wrong in it. *)
let once ~(sources : Source.t list) diagnostics =
  let seen = Hashtbl.create 16 in
  List.filter
    (fun (d : Diagnostic.t) ->
      let path =
        Option.map
          (fun (s : Source.t) -> s.path)
          (List.find_opt (fun (s : Source.t) -> s.id = d.span.file) sources)
      in
      let key = (path, d.span.start, d.span.stop, d.code.id, d.message) in
      (not (Hashtbl.mem seen key))
      && begin
        Hashtbl.replace seen key ();
        true
      end)
    diagnostics

(* Checks each file as a program of its own; [None] for one that cannot be read. *)
let check_each ?plugin paths =
  (* Source ids run on from one file to the next, so one report can show them all. *)
  let first_file = ref 0 in
  List.map
    (fun path ->
      let c = check_one ?plugin ~first_file:!first_file path in
      Option.iter (fun c -> first_file := !first_file + List.length c.resolved.sources) c;
      c)
    paths

(** The programs at [paths], checked, or the exit code when one cannot be read. *)
let programs paths =
  let results = check_each paths in
  if List.mem None results then Error 1 else Ok (List.filter_map Fun.id results)

let check_files ~json ?plugin ~project paths =
  let results = check_each ?plugin paths in
  let found = List.filter_map Fun.id results in
  let sources = List.concat_map (fun c -> c.resolved.sources) found in
  let diagnostics = List.concat_map (fun c -> c.diagnostics) found in
  let diagnostics = if project then once ~sources diagnostics else diagnostics in
  Report.print (if json then Json else Human) ~sources diagnostics;
  if List.mem None results || List.exists Diagnostic.is_error diagnostics then 1 else 0

(** Checks the files at [paths], or with none the project here: each file that no other imports, and
    so every file. *)
let run ~json ?plugin paths =
  match (paths, plugin) with
  | _ :: _, _ -> check_files ~json ?plugin ~project:false paths
  | [], Some _ ->
      prerr_endline "mori check: give one or more files";
      1
  | [], None -> (
      let ( let* ) = Result.bind in
      match
        let* project = Project_command.here ~command:"check" ~wanted:"give one or more files" in
        Project_command.files ~command:"check" project
      with
      | Error code -> code
      | Ok files -> check_files ~json ~project:true (Mori_query.Workspace.entry_points ~read files))
