(* Whether a program makes the compiler or the interpreter raise. It is checked, lowered, compiled
   to C, and run with its tests: with files in memory, no network and no C functions, so whatever a
   changed program does stays inside this process, and for a moment only. *)

open Mori_diag
open Mori_driver
module Pipeline = Mori_interp.Pipeline
module Rt = Mori_interp.Rt

type outcome =
  | Rejected  (** it has errors, as it should *)
  | Passed  (** it ran, or crashed or was stopped, as a program may *)
  | Raised of string  (** where, and what was raised *)

let has text part =
  let n = String.length part in
  let rec at i = i + n <= String.length text && (String.sub text i n = part || at (i + 1)) in
  at 0

exception Stopped
exception Too_big

let max_words = 128 * 1024 * 1024

(* Runs [f] for up to [seconds] and a gigabyte. Gives [None] if it was out of time; a program that
   needs more memory is left alone. *)
let briefly ~seconds f =
  let stop _ = raise Stopped in
  let before = Sys.signal Sys.sigalrm (Signal_handle stop) in
  let too_big () = if (Gc.quick_stat ()).heap_words > max_words then raise Too_big in
  let alarm = Gc.create_alarm too_big in
  let timer every = ignore (Unix.setitimer ITIMER_REAL { it_interval = every; it_value = every }) in
  Fun.protect
    ~finally:(fun () ->
      timer 0.;
      Gc.delete_alarm alarm;
      Sys.set_signal Sys.sigalrm before)
    (fun () ->
      timer seconds;
      match f () with
      | v -> Some v
      (* The second when time ran out while the program was cleaning up. *)
      | exception (Stopped | Fun.Finally_raised Stopped) -> None)

let sandboxed go =
  let rt =
    Rt.create ~call_timeout:0.05 ~files:(Mori_interp.Files.in_memory ()) ~offline:"no network"
      ~input:"one\n2\n" ~args:[] ()
  in
  (* A changed range can ask for a huge list in a single allocation, before the
     GC alarm can run. Apply the same limit to primitives' advance reservations. *)
  rt.st.allowance <-
    Some
      {
        from = Span.point ~file:0 0;
        left = max_int;
        until = infinity;
        bytes = max_words * (Sys.word_size / 8);
        samples = 0;
        ran_out = None;
      };
  match Rt.catching rt (fun () -> go rt) with
  | Ok _ | Error _ -> ()
  | exception Mori_interp.Value.Ended _ -> ()

let run (c : Pipeline.checked) =
  Option.iter
    (fun program ->
      if Mori_interp.No_c.calls ~who:"the fuzzer" program = [] then begin
        sandboxed (fun rt -> Mori_interp.Eval.run rt program)
      end)
    (Pipeline.lower c);
  Option.iter
    (fun program ->
      if Mori_interp.No_c.calls ~who:"the fuzzer" program = [] then
        let position = Running.position c.resolved.sources in
        sandboxed (fun rt -> ignore Mori_interp.Test_runner.(run (load rt program ~position))))
    (Pipeline.lower ~tests:true c)

let compile (c : Pipeline.checked) =
  Option.iter
    (fun program -> ignore (Views.c ~release:true ~path:"main.mori" program c.resolved))
    (Pipeline.lower c)

(** What happens to the program [text], given up to [seconds] for each stage. [also] looks for more
    that is wrong with one that ran. *)
let outcome ?(seconds = 0.25) ?(also = fun _ _ -> None) text =
  let stage = ref "check" in
  let go () =
    match
      briefly ~seconds:(4. *. seconds) (fun () ->
          Pipeline.check ~prelude:Checked_prelude.fresh ~load:Mori_interp.Eval.load ~examples:true
            ~read:(fun _ -> None)
            ~root:"." ~first_file:0 ~path:"main.mori" text)
    with
    (* A constant that never finishes is the program's doing. *)
    | None -> Rejected
    | Some c when Pipeline.has_errors c.diagnostics ->
        let render (d : Diagnostic.t) =
          let source id = List.find (fun (s : Source.t) -> s.id = id) c.resolved.sources in
          ignore (Render.text ~color:false ~source d)
        in
        stage := "report";
        List.iter render c.diagnostics;
        Rejected
    | Some c ->
        stage := "compile";
        let compiled = briefly ~seconds:(20. *. seconds) (fun () -> compile c) in
        stage := "run";
        ignore (briefly ~seconds (fun () -> run c));
        if compiled = None then Raised "compile: took too long"
        else begin
          stage := "build";
          match Option.bind (Pipeline.lower c) (also c) with
          | Some wrong -> Raised wrong
          | None -> Passed
        end
  in
  match go () with
  | outcome -> outcome
  | exception (Too_big | Out_of_memory) ->
      Gc.compact ();
      Passed
  | exception e -> Raised (!stage ^ ": " ^ Printexc.to_string e)

(** A name for what [raised] says that two programs with the same bug should share: without its
    numbers, names and types. *)
let kind raised =
  let b = Buffer.create 80 in
  let quoted = ref false in
  String.iter
    (fun c ->
      if c = '`' then begin
        quoted := not !quoted;
        if !quoted then Buffer.add_string b "`_`"
      end
      else if not !quoted then
        match c with
        | '0' .. '9' ->
            if Buffer.length b = 0 || Buffer.nth b (Buffer.length b - 1) <> '#' then
              Buffer.add_char b '#'
        | c -> Buffer.add_char b c)
    raised;
  Buffer.contents b
