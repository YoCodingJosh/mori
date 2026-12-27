(* Running a checked program and its tests, for `mori run`, `mori test` and the playground,
   which print the same. A program writes to standard output and error, and what it ran into
   goes there too. *)

open Mori_diag

(** Exit code when the program crashes, as Rust's panics use. *)
let exit_crash = 101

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

(** The seed [text] writes as a failing simulated run prints it: up to 16 hex digits, maybe after 0x
    (D0083). *)
let seed_of_string text =
  let digits =
    if String.starts_with ~prefix:"0x" text then String.sub text 2 (String.length text - 2)
    else text
  in
  match Int64.of_string_opt ("0x" ^ digits) with
  | Some seed when digits <> "" && String.length digits <= 16 -> Some seed
  | Some _ | None -> None

(* How a failing simulated run says to replay itself: [command] with its seed, then [words],
   after `--` when one of them would otherwise read as an option. *)
let rerun command words seed =
  let options_end = if List.exists (String.starts_with ~prefix:"-") words then [ "--" ] else [] in
  String.concat " "
    ((Printf.sprintf "mori %s --seed %016Lx" command seed :: options_end)
    @ List.map shell_word words)

(** Runs [program], the file at [path], with its arguments, and gives the exit code. [c] is its C
    functions, loaded (D0122); [files] what its `Fs` reaches; [entropy] what `env.random` draws
    from, where that is not the system; [offline] says why it cannot reach the network, where it
    cannot; and [input] is its standard input, which is otherwise read when it asks. With [replay],
    each `simulate` makes only the run with that seed (D0083). *)
let run ?replay ?c ~files ?entropy ?offline ?input ~path ~args (program : Mori_core.Ir.program)
    ({ sources; main; _ } : Mori_resolve.Resolver.result) =
  let position = position sources in
  let rt =
    Mori_interp.Rt.create ~position ?replay
      ~rerun:(rerun "run" (path :: args))
      ?c ~files ?entropy ?offline ?input ~args ()
  in
  let code =
    match Mori_interp.Rt.catching rt (fun () -> Mori_interp.Eval.run rt program) with
    | Ok () ->
        Mori_interp.Output.send rt.st.output;
        Option.iter (say_idle path) (idle main);
        0
    | exception Mori_interp.Value.Ended code -> code
    | Error c ->
        let bottom : Mori_interp.Trace.bottom = if program.runs_main then Main else Script in
        Mori_interp.Output.warn rt.st.output
          (Printf.sprintf "crash: %s\n" (Mori_interp.Trace.report ~position ~bottom c));
        exit_crash
  in
  Mori_interp.Output.finish rt.st.output ~prefix:"error" code

(** [program]'s tests, ready to run as [run] runs a program. *)
let tests ?replay ?c ~files ?entropy ?offline ?input ~path program
    ({ sources; _ } : Mori_resolve.Resolver.result) =
  let position = position sources in
  let rt =
    Mori_interp.Rt.create ~position ?replay ~rerun:(rerun "test" [ path ]) ?c ~files ?entropy
      ?offline ?input ~args:[] ()
  in
  Mori_interp.Test_runner.load rt program ~position

(** [text] as a time to explore for, in nanoseconds: a `Duration` as Mori writes one (D0172). *)
let time_of_string text =
  match Mori_interp.Prims_caps.read_duration ~charge:ignore text with
  | Some time when Int64.compare time 0L > 0 -> Some time
  | Some _ | None -> None
