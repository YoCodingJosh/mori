(* Where the walk is: the module, the scope, the innermost block that binds `it`, and
   what an error there may suggest. Each nested scope gets a new [t]; the frames inside
   are the only parts that change in place, as names are bound in order. *)

open Mori_diag
open Mori_syntax
module P = Program

type it_block = {
  it : Def.t;
  block : Ast.block;
  mutable uses : Span.t list;  (** its own uses of [it], newest first *)
  mutable nested : it_block list;  (** blocks inside it that use their own [it], not yet reported *)
  parent : it_block option;
}
(** A block that declares no parameters, so it binds [it] (D0009). *)

type self_site = { fix : Diagnostic.edit option; mutable reported : bool }
(** Where a function could take [self], if it could, and whether its body has used [self] already:
    the error comes once per function, so its fix is applied once. *)

type t = {
  prog : P.t;
  m : P.module_;
  scope : Scope.t;
  it_block : it_block option;
  in_function : bool;  (** inside an item, which never sees a script's statements (D0012) *)
  script_frame : Scope.frame option;  (** a script's top-level bindings, for D0012's note *)
  self_site : self_site option;  (** the function around, for [self] used outside a method *)
}

let report ctx d = P.report ctx.prog d
let def ctx ?site ?pub name kind = P.def ctx.prog ctx.m ?site ?pub name kind

(** A new local frame inside [ctx]'s scope, and the context that sees it. *)
let push ctx =
  let frame = Scope.frame Local in
  (frame, { ctx with scope = frame :: ctx.scope })

let rebound ctx (first : Def.t) (span : Span.t) name =
  report ctx
    (Diagnostic.error Codes.duplicate_definition span
       (Printf.sprintf "`%s` is already bound in this scope" name)
       ~labels:
         (Option.to_list (Option.map (fun s -> Diagnostic.label s "first bound here") first.site))
       ~notes:[ "a nested block may reuse a name, but one scope binds it once (D0061)" ])

(** Binds a local name in [frame], reporting a second binding in the same scope (D0061). *)
let bind_value ctx (frame : Scope.frame) ~(span : Span.t) name kind =
  let d = def ctx ~site:span name kind in
  P.defined ctx.prog d;
  (match Scope.bind_value frame d with Ok () -> () | Error first -> rebound ctx first span name);
  d

let bind_type ctx (frame : Scope.frame) ~(span : Span.t) name kind =
  let d = def ctx ~site:span name kind in
  P.defined ctx.prog d;
  (match Scope.bind_type frame d with Ok () -> () | Error first -> rebound ctx first span name);
  d

(** Records a use of [it] with the block that binds it. *)
let use_it ctx (d : Def.t) (span : Span.t) =
  let rec find = function
    | Some b when b.it.id = d.id -> b.uses <- span :: b.uses
    | Some b -> find b.parent
    | None -> ()
  in
  find ctx.it_block
