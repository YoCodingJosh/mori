(* `mori run FILE ARGS...` checks a program, lowers it to Core and runs it. A program
   with errors does not run; its warnings and holes are shown, and it runs up to the
   first hole it reaches. `mori dump core FILE` prints the Core instead, for golden
   tests. *)

open Mori_diag

(* Exit code when the program crashes, as Rust's panics use. *)
let exit_crash = 101

(* The checked program, or the exit code to stop with, once its diagnostics are shown. *)
let checked ~command path =
  match Check_command.check_one ~first_file:0 path with
  | None -> Error 1
  | Some c -> (
      let sources = c.resolved.sources in
      Report.print Human ~sources c.diagnostics;
      match c.typed with
      | Some typed when not (List.exists Diagnostic.is_error c.diagnostics) ->
          Ok (Mori_core.Litems.program typed.env c.resolved.program c.resolved.main, sources)
      | Some _ | None ->
          ignore command;
          Error 1)

let position (sources : Source.t list) (at : Span.t) =
  match List.find_opt (fun (s : Source.t) -> s.id = at.file) sources with
  | Some src ->
      let p = Source.position src at.start in
      Printf.sprintf "%s:%d:%d" src.path p.line p.column
  | None -> "an unknown place"

let run = function
  | [] ->
      prerr_endline "mori run: give the program to run";
      1
  | path :: args -> (
      match checked ~command:"run" path with
      | Error code -> code
      | Ok (program, sources) -> (
          let rt = Mori_interp.Rt.create ~args in
          match Mori_interp.Eval.run rt program with
          | () ->
              flush stdout;
              0
          | exception Mori_interp.Value.Crash { message; at } ->
              flush stdout;
              Printf.eprintf "crash: %s\n  at %s\n%!" message (position sources at);
              exit_crash))

let dump_core path =
  match checked ~command:"dump core" path with
  | Error code -> code
  | Ok (program, _) ->
      let here = Filename.remove_extension (Filename.basename path) in
      print_string (Mori_core.Core_dump.program ~here program);
      0
