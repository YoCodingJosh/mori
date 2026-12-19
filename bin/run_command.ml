(* `mori run FILE ARGS...` checks a program, lowers it to Core and runs it. A program
   with errors does not run; its warnings and holes are shown, and it runs up to the
   first hole it reaches. `mori test FILE...` runs files' tests and doc examples instead
   (D0039), and `mori dump core FILE` prints the Core, for golden tests. *)

open Mori_diag

(* Exit code when the program crashes, as Rust's panics use. *)
let exit_crash = 101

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

(* [word] as one word of a shell command: as it is when the shell reads it so, else quoted. *)
let shell_word word =
  let plain = function
    | 'a' .. 'z'
    | 'A' .. 'Z'
    | '0' .. '9'
    | '.' | '/' | '_' | '-' | '+' | ':' | '@' | '%' | ',' | '=' ->
        true
    | _ -> false
  in
  if word <> "" && String.for_all plain word then word else Filename.quote word

(* Whether [program] runs in the interpreter, which cannot call C. When it calls a C function, says
   so, and that `mori build` makes a binary that can (D0054). *)
let interpretable ~command ~sources ~path (program : Mori_core.Ir.program) =
  let instead =
    Printf.sprintf "build it with `mori build %s`, then run the binary" (shell_word path)
  in
  match Mori_interp.No_c.calls ~who:(Printf.sprintf "`mori %s`" command) ~instead program with
  | [] -> true
  | errors ->
      Report.print Human ~sources errors;
      false

(* How many tests [m] has, when running it does nothing: it has no statements and no `main`. *)
let idle (m : Mori_resolve.Program.module_) =
  let count (statements, tests) = function
    | Mori_syntax.Ast.Top_stmt _ -> (statements + 1, tests)
    | Top_item { item; _ } -> (
        match item with
        | I_test _ -> (statements, tests + 1)
        | I_fn _ | I_type _ | I_protocol _ | I_impl _ | I_derive _ | I_extend _ | I_actor _
        | I_const _ | I_extern _ | I_error ->
            (statements, tests))
  in
  match List.fold_left count (0, 0) m.file.top with
  | 0, tests when Mori_resolve.Program.values_of m.values "main" = [] -> Some tests
  | _ -> None

(* Says on standard error that [path] has nothing to run, and how to run its tests if it has
   any, since a silent exit leaves a reader guessing. *)
let say_idle path tests =
  let file = Filename.basename path in
  let how =
    match tests with
    | 0 -> ""
    | 1 -> Printf.sprintf "; its test runs with `mori test %s`" (shell_word path)
    | n -> Printf.sprintf "; its %d tests run with `mori test %s`" n (shell_word path)
  in
  Printf.eprintf "mori run: %s has no `main` and no statements, so nothing ran%s\n%!" file how

let position (sources : Source.t list) (at : Span.t) =
  match List.find_opt (fun (s : Source.t) -> s.id = at.file) sources with
  | Some src ->
      let p = Source.position src at.start in
      Printf.sprintf "%s:%d:%d" src.path p.line p.column
  | None -> "an unknown place"

(* How a failing simulated run says to replay itself: [command] with its seed, then [words],
   after `--` when one of them would otherwise read as an option. *)
let rerun command words seed =
  let options_end = if List.exists (String.starts_with ~prefix:"-") words then [ "--" ] else [] in
  String.concat " "
    ((Printf.sprintf "mori %s --seed %016Lx" command seed :: options_end)
    @ List.map shell_word words)

let run ?replay = function
  | [] ->
      prerr_endline "mori run: give the program to run";
      1
  | path :: args -> (
      match checked ~command:"run" path with
      | Error code -> code
      | Ok (program, { sources; _ }) when not (interpretable ~command:"run" ~sources ~path program)
        ->
          1
      | Ok (program, { sources; main = m; _ }) -> (
          let rt =
            Mori_interp.Rt.create ~position:(position sources) ?replay
              ~rerun:(rerun "run" (path :: args))
              ~args ()
          in
          match Mori_interp.Rt.catching rt (fun () -> Mori_interp.Eval.run rt program) with
          | Ok () ->
              flush stdout;
              Option.iter (say_idle path) (idle m);
              0
          | Error c ->
              flush stdout;
              let bottom : Mori_interp.Trace.bottom = if program.runs_main then Main else Script in
              Printf.eprintf "crash: %s\n%!"
                (Mori_interp.Trace.report ~position:(position sources) ~bottom c);
              exit_crash))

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
      | Ok (program, { sources; _ }) when not (interpretable ~command:"test" ~sources ~path program)
        ->
          false
      | Ok (program, { sources; _ }) ->
          let rt =
            Mori_interp.Rt.create ~position:(position sources) ?replay
              ~rerun:(rerun "test" [ path ]) ~args:[] ()
          in
          Mori_interp.Test_runner.run rt program ~position:(position sources)
    in
    if List.for_all Fun.id (List.map ok paths) then 0 else 1

let dump_core path =
  match checked ~command:"dump core" path with
  | Error code -> code
  | Ok (program, _) ->
      let here = Filename.remove_extension (Filename.basename path) in
      print_string (Mori_core.Core_dump.program ~here program);
      0
