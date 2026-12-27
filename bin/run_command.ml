(* `mori run FILE ARGS...` checks a program, lowers it to Core and runs it. A program
   with errors does not run; its warnings and holes are shown, and it runs up to the
   first hole it reaches. `mori test FILE...` runs files' tests and doc examples instead
   (D0039), and `mori dump core FILE` prints the Core, for golden tests. *)

open Mori_driver

(* The checked program as Core, with what resolving it found, or the exit code to stop
   with, once its diagnostics are shown. *)
let checked ?(tests = false) ~command path =
  match Check_command.check_one ~examples:tests ~first_file:0 path with
  | None -> Error 1
  | Some c -> (
      let sources = c.resolved.sources in
      Report.print Human ~sources c.diagnostics;
      match Mori_interp.Pipeline.lower ~tests c with
      | Some program -> Ok (program, c.resolved)
      | None ->
          ignore command;
          Error 1)

(* The C functions [program] calls, compiled and loaded (D0122), or [None] after saying why they
   could not be. *)
let c_library ~command ~sources (program : Mori_core.Ir.program) =
  match Run_c.load ~command program with
  | Ok c -> Some c
  | Error errors ->
      Report.print Human ~sources errors;
      None

(* What a program's `Fs` reaches: the system's files, opened by the stub in native/ (D0164). *)
let files =
  let open_beneath dir name : Mori_interp.Files.mode -> _ = function
    | Read -> Mori_files.open_beneath dir name Read
    | Write -> Mori_files.open_beneath dir name Write
    | Append -> Mori_files.open_beneath dir name Append
  and list_beneath dir name =
    Array.to_list (Mori_files.list_beneath dir name)
    |> List.map (fun (entry, (kind : Mori_files.kind)) : (string * Mori_interp.Files.kind) ->
        ( entry,
          match kind with
          | File -> File
          | Directory -> Directory
          | Symlink -> Symlink
          | Other -> Other ))
  in
  Mori_interp.Files.system ~open_beneath ~list_beneath

let run_file ?replay path args =
  match checked ~command:"run" path with
  | Error code -> code
  | Ok (program, found) -> (
      match c_library ~command:"run" ~sources:found.sources program with
      | None -> 1
      | Some c -> Running.run ?replay ?c ~files ~path ~args program found)

(** Runs each file's tests, and exits with 1 if any fail or a file has errors. With [replay], each
    `simulate` makes only the run with that seed (D0083). In a [project], each file's path comes
    before its tests, and a file without any is only checked. With [explore], tests that all pass
    are then run with new seeds for that many nanoseconds (D0172). *)
let test_files ?replay ?explore ?(project = false) paths =
  (* The file's tests once they have passed, or [None] if anything failed. *)
  let passing path =
    match checked ~tests:true ~command:"test" path with
    | Error _ -> None
    | Ok ({ tests = []; _ }, _) when project -> Some []
    | Ok (program, found) -> (
        if project then Printf.printf "%s\n%!" path;
        match c_library ~command:"test" ~sources:found.sources program with
        | None -> None
        | Some c ->
            let loaded = Running.tests ?replay ?c ~files ~path program found in
            if Mori_interp.Test_runner.run loaded then Some [ loaded ] else None)
  in
  let results = List.map passing paths in
  let passed = List.for_all Option.is_some results in
  let explored =
    match explore with
    | Some time when passed -> Exploring.run ~time (List.concat (List.filter_map Fun.id results))
    | Some _ | None -> true
  in
  if passed && explored then 0 else 1

let ( let* ) = Result.bind

(** Runs the program that [words] start with, with the rest as its arguments. In a project, words
    that do not start with a `.mori` file are all arguments for its own program. *)
let run ?replay words =
  let project = Option.is_some (Mori_project.Project.around ".") in
  match words with
  | path :: args when Filename.check_suffix path ".mori" || not project ->
      run_file ?replay path args
  | args -> (
      match
        let* project = Project_command.here ~command:"run" ~wanted:"give the program to run" in
        Project_command.main ~command:"run" project
      with
      | Error code -> code
      | Ok path -> run_file ?replay path args)

(** [test_files], or with no files the tests of each in the project here. *)
let test ?replay ?explore = function
  | _ :: _ as paths -> test_files ?replay ?explore paths
  | [] -> (
      match
        let* project = Project_command.here ~command:"test" ~wanted:"give one or more files" in
        Project_command.files ~command:"test" project
      with
      | Error code -> code
      | Ok files -> test_files ?replay ?explore ~project:true files)

let dump_core path =
  match checked ~command:"dump core" path with
  | Error code -> code
  | Ok (program, r) ->
      print_string (Views.core program r);
      0
