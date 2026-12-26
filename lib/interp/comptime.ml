(* The comptime phase (D0033, D0024, D0052). Once a program checks, the sites the checker
   recorded run here, on the interpreter: calls to `comptime` functions, a program's own
   sigils, and constants. Each value becomes Core data that the program holds; a panic is
   a build error at the site, and a sigil's `Err` is one at its literal. *)

open Mori_diag
module V = Value
module Env = Mori_types.Env
module P = Mori_resolve.Program

type result = {
  diagnostics : Diagnostic.t list;
  constants : (Mori_diag.Span.t, Mori_core.Ir.expr) Hashtbl.t;  (** by the site's span *)
}

let position (prog : P.t) (at : Span.t) =
  match List.find_opt (fun (m : P.module_) -> m.src.id = at.file) prog.order with
  | Some m ->
      let p = Source.position m.src at.start in
      Printf.sprintf "%s:%d:%d" m.src.path p.line p.column
  | None -> "an unknown place"

(* The checker may visit a site twice; it runs once. Sites run in the order written. *)
let distinct sites =
  let seen = Hashtbl.create 16 in
  List.filter
    (fun (s : Env.comptime_site) ->
      let key = s.site.span in
      if Hashtbl.mem seen key then false
      else begin
        Hashtbl.add seen key ();
        true
      end)
    (List.rev sites)

let what (kind : Env.comptime_kind) =
  match kind with
  | Comptime_call d -> Printf.sprintf "`%s`" d.name
  | Comptime_sigil d -> Printf.sprintf "`~%s`" d.name
  | Comptime_const d -> Printf.sprintf "constant `%s`" d.name

let why (kind : Env.comptime_kind) =
  match kind with
  | Comptime_call _ ->
      "a `comptime` call runs in the compiler, so its failure fails the build (D0033)"
  | Comptime_sigil _ -> "a sigil runs in the compiler, so its failure fails the build (D0024)"
  | Comptime_const _ ->
      "a constant is computed while compiling, so its failure fails the build (D0052)"

(* The crash's trace, as notes, when it failed inside a function the site calls rather
   than in the site itself. *)
let failed prog (site : Env.comptime_site) message ~(crashed : Rt.crashed option) =
  let span = site.site.span in
  let where =
    match crashed with
    | Some c -> (
        match Trace.lines ~position:(position prog) ~bottom:Main c with
        | first :: rest -> ("it failed " ^ first) :: List.map (fun l -> "called " ^ l) rest
        | [] -> [])
    | None -> []
  in
  Diagnostic.error Codes.comptime_failed span
    (Printf.sprintf "%s failed while compiling: %s" (what site.kind) message)
    ~label:"this runs while compiling" ~notes:(why site.kind :: where)

(** How many steps, its calls, loop steps and what built-ins do (D0167), the code of one site may
    make, a second or two's worth, and how many seconds of processor time, for code whose steps are
    slow, and how much memory (D0155). *)
let most_steps = 50_000_000

let most_seconds = 10.
let most_bytes = 1_000_000_000
let ran_out (rt : Rt.t) = Option.bind rt.st.allowance (fun (a : Rt.allowance) -> a.ran_out)

(* What code was doing when it was stopped, from the innermost of [calls]. *)
let doing prog (calls : V.call list) =
  match List.filter (fun (c : V.call) -> not c.native) calls with
  | ({ site = Some at; _ } as c) :: calls ->
      Printf.sprintf "it was still in %s" (Trace.callee_text c.callee)
      :: List.map
           (fun line -> "called " ^ line)
           (Trace.lines ~position:(position prog) ~bottom:Main { message = ""; at; calls })
  | { site = None; _ } :: _ | [] -> []

(* The error for code that used up what it may. *)
let unfinished prog (site : Env.comptime_site) (ran_out : Rt.ran_out) (calls : V.call list) =
  let limit =
    match ran_out with
    | Steps -> "had not finished after 50 million steps"
    | Seconds -> Printf.sprintf "had not finished after %g seconds" most_seconds
    | Bytes -> "used more than 1 GB of memory"
  in
  Diagnostic.error Codes.comptime_failed site.site.span
    (Printf.sprintf "%s %s" (what site.kind) limit)
    ~label:"this runs while compiling"
    ~notes:
      ("code that runs while compiling has a limit, so that code that never ends cannot hang the \
        compiler (D0155)" :: doing prog calls)

(* The warning for code that an editor could not wait for. *)
let interrupted prog (site : Env.comptime_site) seconds calls =
  Diagnostic.warning Codes.comptime_interrupted site.site.span
    (Printf.sprintf "%s takes too long to run in an editor" (what site.kind))
    ~label:(Printf.sprintf "stopped after %g seconds" seconds)
    ~notes:
      ("`mori check` gives it longer, and says if it never finishes (D0155)" :: doing prog calls)

let rejected (site : Env.comptime_site) (d : Mori_resolve.Def.t) message =
  Diagnostic.error Codes.sigil_rejected site.site.span message
    ~label:(Printf.sprintf "`~%s` rejects this text" d.name)
    ~notes:[ "a sigil checks its literal while compiling, so a bad one fails the build (D0024)" ]

type load = Rt.t -> Mori_core.Ir.program -> Mori_core.Ir.expr -> V.t
(** What runs a Core program's code: [load rt program] compiles [program] in [rt] and gives what
    runs an expression among its globals (Eval.load, which is passed in so the interpreter can check
    the code `Mori.eval` runs). *)

(** Runs every site of the checked program whose main module is [m], with [load]. They run in a new
    run of their own, where each has a limit, or in [rt]'s, as a plugin's do, so its budget bounds
    them (D0085). Those after one that ran out do not run: more of them may read its value, and each
    would take as long.

    With [seconds], an editor waits: all of them together have so long, and the one running then
    gets a warning (D0156). *)
let run ~(load : load) ?rt ?seconds (env : Env.t) (prog : P.t) (m : P.module_) =
  let constants = Hashtbl.create 16 in
  match distinct env.comptime with
  | [] -> { diagnostics = []; constants }
  | sites -> (
      let program, lowered = Mori_core.Litems.comptime env prog m sites in
      match No_c.calls ~who:"comptime code" program with
      | _ :: _ as errors -> { diagnostics = errors; constants }
      | [] ->
          let limited = Option.is_none rt in
          let rt =
            match rt with
            | Some rt -> rt
            | None ->
                let rt = Rt.create ~position:(position prog) ~args:[] () in
                (* Nothing at compile time holds a capability; a script's `stdin` reads nothing. *)
                rt.st.input <- Some "";
                rt
          in
          let eval = load rt program in
          let keep (site : Env.comptime_site) v =
            let span = site.site.span in
            match Reify.expr span v with
            | e ->
                Hashtbl.replace constants span e;
                None
            | exception Reify.Not_data held ->
                Some
                  (failed prog site
                     (Printf.sprintf "its value holds %s, which a program cannot store" held)
                     ~crashed:None)
          in
          let allow (site : Env.comptime_site) =
            if limited then begin
              rt.st.allowance <-
                Some
                  {
                    from = site.site.span;
                    left = most_steps;
                    until = Sys.time () +. most_seconds;
                    bytes = most_bytes;
                    samples = 0;
                    ran_out = None;
                  };
              Rt.start_slice rt.st Proc.slice
            end
          in
          (* The steps a primitive charges for bound its time (D0167), and the clock is looked at
             between them. A timer stops one that charged too little, or [None]. An editor has a
             timer of its own, which rings sooner. *)
          let bounded f =
            if limited && Option.is_none seconds && Interrupt.has_timers then begin
              let ended = Interrupt.within ~clock:Processor most_seconds f in
              if Option.is_none ended then
                Option.iter (fun (a : Rt.allowance) -> a.ran_out <- Some Seconds) rt.st.allowance;
              ended
            end
            else Some (f ())
          in
          let settle ((site : Env.comptime_site), code) =
            allow site;
            let depth = rt.st.depth in
            let ended = bounded (fun () -> Rt.catching rt (fun () -> eval code)) in
            match (ended, ran_out rt) with
            | None, _ ->
                let calls = Rt.calls_above rt.st (Int.min depth rt.st.depth) in
                rt.st.depth <- depth;
                Some (unfinished prog site Seconds calls)
            | Some ended, out -> (
                match (ended, out) with
                | Error c, Some out -> Some (unfinished prog site out c.calls)
                | Ok _, Some out -> Some (unfinished prog site out [])
                | Error c, None -> Some (failed prog site c.message ~crashed:(Some c))
                | Ok v, None -> (
                    match (site.kind, v) with
                    | Comptime_sigil _, Con { tag = 0; args = [| value |]; _ } -> keep site value
                    | Comptime_sigil d, Con { tag = 1; args = [| Str message |]; _ } ->
                        Some (rejected site d message)
                    | Comptime_sigil _, v -> V.wrong "a sigil's Result" v
                    | (Comptime_call _ | Comptime_const _), v -> keep site v))
          in
          let stopped = ref false in
          let settle =
            match seconds with
            | None -> settle
            | Some seconds -> (
                let until = Unix.gettimeofday () +. seconds in
                fun (site, code) ->
                  let depth = rt.st.depth in
                  let left = until -. Unix.gettimeofday () in
                  match Interrupt.within left (fun () -> settle (site, code)) with
                  | Some diagnostic -> diagnostic
                  | None ->
                      let calls = Rt.calls_above rt.st (Int.min depth rt.st.depth) in
                      stopped := true;
                      Some (interrupted prog site seconds calls))
          in
          let run_sites () =
            List.filter_map
              (fun site -> if !stopped || Option.is_some (ran_out rt) then None else settle site)
              lowered
          in
          let diagnostics =
            if limited then begin
              Sampling.start rt.st;
              Fun.protect ~finally:(fun () -> Sampling.stop rt.st) run_sites
            end
            else run_sites ()
          in
          { diagnostics; constants })
