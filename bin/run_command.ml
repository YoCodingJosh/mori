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

let run ?replay = function
  | [] ->
      prerr_endline "mori run: give the program to run";
      1
  | path :: args -> (
      match checked ~command:"run" path with
      | Error code -> code
      | Ok (program, found) -> (
          match c_library ~command:"run" ~sources:found.sources program with
          | None -> 1
          | Some c -> Running.run ?replay ?c ~path ~args program found))

(** Runs each file's tests, and exits with 1 if any fail or a file has errors. With [replay], each
    `simulate` makes only the run with that seed (D0083). *)
let test ?replay paths =
  if paths = [] then begin
    prerr_endline "mori test: give one or more files";
    1
  end
  else
    let ok path =
      match checked ~tests:true ~command:"test" path with
      | Error _ -> false
      | Ok (program, found) -> (
          match c_library ~command:"test" ~sources:found.sources program with
          | None -> false
          | Some c -> Running.test ?replay ?c ~path program found)
    in
    if List.for_all Fun.id (List.map ok paths) then 0 else 1

let dump_core path =
  match checked ~command:"dump core" path with
  | Error code -> code
  | Ok (program, _) ->
      print_string (Views.core ~path program);
      0
