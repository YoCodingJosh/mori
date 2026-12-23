(* Type checking: every module the resolver loaded, the standard library's included, in
   passes over items (see Items and Protocols), then queries over the types found. *)

open Mori_diag
module Def = Mori_resolve.Def

type result = { env : Env.t; diagnostics : Diagnostic.t list  (** in file order *) }

let check_modules ~builtins env modules =
  List.iter (Items.arities env) modules;
  List.iter (Items.declarations env) modules;
  List.iter (Items.signatures env) modules;
  List.iter (Externs.signatures env) modules;
  List.iter (Externs.structs env) modules;
  Protocols.declare_all ~builtins env modules;
  List.iter (Derives.check env) modules;
  List.iter (Actors.check env) modules;
  List.iter (Items.bodies env) modules

let prelude () =
  let env = Env.create (Mori_resolve.Resolver.prelude ()) in
  let modules = List.rev env.prog.order in
  check_modules ~builtins:true env modules;
  List.iter (Holes.report env) modules;
  env

(* A full recheck needs the syntax of built-in functions as well as their types.
   Each [None] leaves a declaration in place. Keep any impls appended by derives. *)
type signatures = {
  declarations : Mori_syntax.Ast.top option list list;
  uses : (Span.t * Mori_resolve.Program.binding) list;
}

type prelude = { checked : Env.t; signatures : signatures Lazy.t }

let restore { checked; signatures } =
  let { declarations; uses } = Lazy.force signatures in
  let rec insert slots kept =
    match (slots, kept) with
    | [], _ -> kept
    | Some item :: rest, _ -> item :: insert rest kept
    | None :: rest, item :: tail -> item :: insert rest tail
    | None :: _, [] -> Ice.fail "Checker.restore: missing prelude declaration"
  in
  List.iter2
    (fun (m : Mori_resolve.Program.module_) slots ->
      m.file <- { m.file with top = insert slots m.file.top })
    checked.prog.order declarations;
  List.iter (fun (span, binding) -> Mori_resolve.Program.use checked.prog span binding) uses

(** Checks the program [r] resolved. With [returns], it is code that `Mori.eval` checks, whose last
    statement must have the host's type [T], which messages name as module [here] does (D0085). *)
let check ?returns ?prelude (r : Mori_resolve.Resolver.result) =
  let modules = List.rev r.program.order in
  let env, pending, builtins =
    match prelude with
    | Some ({ checked = env; _ } as snapshot) ->
        let pending = List.drop (List.length env.prog.order) modules in
        (* Additional std modules can add built-in impls (e.g. json.Error).
           User derives can change how a prelude type derives a protocol. *)
        if
          List.exists (fun (m : Mori_resolve.Program.module_) -> m.std) pending
          || Hashtbl.length r.program.user_derives <> 0
        then (
          restore snapshot;
          (Env.create r.program, modules, true))
        else ({ env with prog = r.program }, pending, false)
    | None -> (Env.create r.program, modules, true)
  in
  Option.iter (fun (t, here) -> env.returns <- Some (Plugin_result.translate env ~here t)) returns;
  check_modules ~builtins env pending;
  if Option.is_none returns then Entry.check env r.main;
  List.iter (Holes.report env) pending;
  { env; diagnostics = Diagnostic.sort env.diagnostics }

(** {1 Queries} *)

(** What a method call, a message or a field's name chose, which the resolver cannot know without
    types. *)
type chosen =
  | Method of Def.t  (** a [fn T.name(self, ...)] or an extension's method *)
  | Protocol_method of Def.t * string  (** a protocol's method, by the protocol and its name *)
  | Handler of Proto.handler  (** an actor's handler or a protocol's message *)
  | Field of Def.t  (** a record's field *)

(** What the method, message or field whose name starts at [start] in [file] chose, if one did. *)
let chosen_at c ~file ~start =
  match Hashtbl.find_opt c.env.sends (file, start) with
  | Some h -> Some (Handler h)
  | None -> (
      match Hashtbl.find_opt c.env.methods (file, start) with
      | Some (Env.Function d) -> Some (Method d)
      | Some (Env.Protocol_method (p, name)) -> Some (Protocol_method (p, name))
      | None -> Option.map (fun d -> Field d) (Hashtbl.find_opt c.env.fields (file, start)))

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
