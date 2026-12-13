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

(* Where it failed is worth a note only when that is outside the site itself, such as
   inside the function it calls. *)
let failed prog (site : Env.comptime_site) message ~at =
  let span = site.site.span in
  let where =
    match at with
    | Some (at : Span.t)
      when not (at.file = span.file && at.start >= span.start && at.stop <= span.stop) ->
        [ "it failed at " ^ position prog at ]
    | Some _ | None -> []
  in
  Diagnostic.error Codes.comptime_failed span
    (Printf.sprintf "%s failed while compiling: %s" (what site.kind) message)
    ~label:"this runs while compiling" ~notes:(why site.kind :: where)

let rejected (site : Env.comptime_site) (d : Mori_resolve.Def.t) message =
  Diagnostic.error Codes.sigil_rejected site.site.span message
    ~label:(Printf.sprintf "`~%s` rejects this text" d.name)
    ~notes:[ "a sigil checks its literal while compiling, so a bad one fails the build (D0024)" ]

(** Runs every site of the checked program whose main module is [m]. *)
let run (env : Env.t) (prog : P.t) (m : P.module_) =
  let constants = Hashtbl.create 16 in
  match distinct env.comptime with
  | [] -> { diagnostics = []; constants }
  | sites ->
      let program, lowered = Mori_core.Litems.comptime env prog m sites in
      let rt = Rt.create ~args:[] in
      (* Nothing at compile time holds a capability; a script's `stdin` reads nothing. *)
      rt.input <- Some "";
      let eval = Eval.load rt program in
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
                 ~at:None)
      in
      let diagnostics =
        List.filter_map
          (fun ((site : Env.comptime_site), code) ->
            match eval code with
            | exception V.Crash { message; at } -> Some (failed prog site message ~at:(Some at))
            | v -> (
                match (site.kind, v) with
                | Comptime_sigil _, Con { tag = 0; args = [| value |]; _ } -> keep site value
                | Comptime_sigil d, Con { tag = 1; args = [| Str message |]; _ } ->
                    Some (rejected site d message)
                | Comptime_sigil _, v -> V.wrong "a sigil's Result" v
                | (Comptime_call _ | Comptime_const _), v -> keep site v))
          lowered
      in
      { diagnostics; constants }
