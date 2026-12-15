(* Type checking: every module the resolver loaded, the standard library's included, in
   passes over items (see Items and Protocols), then queries over the types found. *)

open Mori_diag
module Def = Mori_resolve.Def

type result = { env : Env.t; diagnostics : Diagnostic.t list  (** in file order *) }

(** Checks the program [r] resolved. With [returns], it is code that `Mori.eval` checks, whose last
    statement must have the host's type [T], which messages name as module [here] does (D0085). *)
let check ?returns (r : Mori_resolve.Resolver.result) =
  let env = Env.create r.program in
  Option.iter (fun (t, here) -> env.returns <- Some (Plugin_result.translate env ~here t)) returns;
  let modules = List.rev r.program.order in
  List.iter (Items.arities env) modules;
  List.iter (Items.declarations env) modules;
  List.iter (Items.signatures env) modules;
  Protocols.declare_all env modules;
  List.iter (Derives.check env) modules;
  List.iter (Actors.check env) modules;
  List.iter (Items.bodies env) modules;
  List.iter (Holes.report env) modules;
  { env; diagnostics = Diagnostic.sort env.diagnostics }

(** {1 Queries} *)

(** The type of the innermost expression or pattern in [file] whose span holds [offset]. *)
let type_at c ~file ~offset =
  Hashtbl.fold
    (fun (f, _) ((span : Span.t), t) best ->
      if f = file && span.start <= offset && offset < max span.stop (span.start + 1) then
        match best with
        | Some ((b : Span.t), _) when Span.length b <= Span.length span -> best
        | Some _ | None -> Some (span, t)
      else best)
    c.env.nodes None
