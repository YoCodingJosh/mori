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
  constants : (int * int, Mori_core.Ir.expr) Hashtbl.t;  (** by the site's file and start *)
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
      let key = (s.site.span.file, s.site.span.start) in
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

let rejected (site : Env.comptime_site) (d : Mori_resolve.Def.t) message =
  Diagnostic.error Codes.sigil_rejected site.site.span message
    ~label:(Printf.sprintf "`~%s` rejects this text" d.name)
    ~notes:[ "a sigil checks its literal while compiling, so a bad one fails the build (D0024)" ]

type load = Rt.t -> Mori_core.Ir.program -> Mori_core.Ir.expr -> V.t
(** What runs a Core program's code: [load rt program] compiles [program] in [rt] and gives what
    runs an expression among its globals (Eval.load, which is passed in so the interpreter can check
    the code `Mori.eval` runs). *)

(** Runs every site of the checked program whose main module is [m], with [load]. They run in a new
    run of their own, or in [rt]'s, as a plugin's do, so its budget bounds them (D0085). *)
let run ~(load : load) ?rt (env : Env.t) (prog : P.t) (m : P.module_) =
  let constants = Hashtbl.create 16 in
  match distinct env.comptime with
  | [] -> { diagnostics = []; constants }
  | sites -> (
      let program, lowered = Mori_core.Litems.comptime env prog m sites in
      match No_c.calls ~who:"comptime code" program with
      | _ :: _ as errors -> { diagnostics = errors; constants }
      | [] ->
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
                Hashtbl.replace constants (span.file, span.start) e;
                None
            | exception Reify.Not_data held ->
                Some
                  (failed prog site
                     (Printf.sprintf "its value holds %s, which a program cannot store" held)
                     ~crashed:None)
          in
          let diagnostics =
            List.filter_map
              (fun ((site : Env.comptime_site), code) ->
                match Rt.catching rt (fun () -> eval code) with
                | Error c -> Some (failed prog site c.message ~crashed:(Some c))
                | Ok v -> (
                    match (site.kind, v) with
                    | Comptime_sigil _, Con { tag = 0; args = [| value |]; _ } -> keep site value
                    | Comptime_sigil d, Con { tag = 1; args = [| Str message |]; _ } ->
                        Some (rejected site d message)
                    | Comptime_sigil _, v -> V.wrong "a sigil's Result" v
                    | (Comptime_call _ | Comptime_const _), v -> keep site v))
              lowered
          in
          { diagnostics; constants })
