(* Checking a file's text: names (M5), then types (M6), then the code that runs while
   compiling (M7, D0033). Each stage runs only when the one before found no errors, since a
   name bound to nothing would only make the type errors about it longer. `mori check`,
   `mori run` and `mori test` check files this way, and `Mori.eval` checks its code this way
   too, with what was granted to it and the type it must give (D0085), which is why this
   lives beside the interpreter the comptime phase needs. *)

open Mori_diag
open Mori_resolve
module Checker = Mori_types.Checker

type checked = {
  resolved : Resolver.result;
  typed : Checker.result option;
      (** [None] when resolution found errors, unless the check was [partial] *)
  constants : (Mori_diag.Span.t, Mori_core.Ir.expr) Hashtbl.t;
      (** what the comptime phase computed; empty when an earlier stage found errors *)
  diagnostics : Diagnostic.t list;  (** every stage's, in file order *)
}

let has_errors = List.exists Diagnostic.is_error

(** Checks [text], the file at [path], whose imports [read] reads relative to [root] (D0037), where
    the file is the module [name] of a project with [packages]. Source ids start at [first_file].
    With [examples], its doc examples are tests (D0040). With [plugin], it is code `Mori.eval`
    checks, whose last statement must have the host's type [returns], written as module [here]
    writes it. Its comptime phase runs with [load], in [rt]'s run if given (Comptime). Without
    [comptime], code that runs while compiling does not, and with [comptime_seconds] all of it
    together has so long.

    With [partial], a program whose names do not all resolve is typed too, as far as it can be, for
    an editor to ask about (D0145). The diagnostics are the same, since what the types say of such a
    program may only follow from the names. [partial] is given a bug that stops the typing. *)
let check ~load ?rt ?(comptime = true) ?comptime_seconds ?partial ?(examples = false) ?plugin
    ?returns ?prelude ?name ?packages ~read ~root ~first_file ~path text =
  (* Plugins have their own std/script. A later file in a combined report
     also needs its own range of source ids for every embedded span. *)
  let prelude =
    match (prelude, plugin, first_file) with Some fresh, None, 0 -> Some (fresh ()) | _ -> None
  in
  let resolved =
    Resolver.resolve ~examples ?plugin
      ?prelude:(Option.map (fun (p : Checker.prelude) -> p.checked.prog) prelude)
      ?name ?packages ~read ~root ~first_file ~path text
  in
  let typed =
    let check () = Checker.check ?returns ?prelude resolved in
    match partial with
    | _ when not (has_errors resolved.diagnostics) -> Some (check ())
    | None -> None
    | Some on_bug -> (
        match check () with
        | typed -> Some { typed with diagnostics = [] }
        | exception ((Ice.Ice _ | Invalid_argument _ | Not_found | Failure _ | Stack_overflow) as e)
          ->
            on_bug e;
            None)
  in
  let comptime =
    match typed with
    | Some t when comptime && not (has_errors resolved.diagnostics || has_errors t.diagnostics) ->
        Some (Comptime.run ~load ?rt ?seconds:comptime_seconds t.env resolved.program resolved.main)
    | Some _ | None -> None
  in
  (* A warning in another package is for those who work on it. *)
  let others = Hashtbl.create 8 in
  List.iter
    (fun (m : Mori_resolve.Program.module_) ->
      if m.package <> "" && not m.std then Hashtbl.replace others m.src.id ())
    resolved.program.order;
  (* A diagnostic inside a derive's copy moves to the `derive(P)` that asked (D0034). *)
  let diagnostics =
    Diagnostic.sort
      (List.map
         (Derive_expand.relocate resolved.program)
         (resolved.diagnostics
         @ (match typed with Some t -> t.diagnostics | None -> [])
         @ match comptime with Some c -> c.diagnostics | None -> []))
    |> List.filter (fun d -> Diagnostic.is_error d || not (Hashtbl.mem others d.span.file))
  in
  let constants = match comptime with Some c -> c.constants | None -> Hashtbl.create 1 in
  { resolved; typed; constants; diagnostics }

(** The Core program a check without errors makes: running it, or with [tests] its tests, or with
    [script] its statements, as `Mori.eval` runs them (D0085). [None] when it has errors. *)
let lower ?tests ?script c =
  match c.typed with
  | Some typed when not (has_errors c.diagnostics) ->
      Some
        (Mori_core.Litems.program ?tests ?script ~constants:c.constants typed.env c.resolved.program
           c.resolved.main)
  | Some _ | None -> None
