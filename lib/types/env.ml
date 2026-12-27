(* The state of one type check, threaded through every pass as the resolver threads its
   Program: the type of each definition, each type declaration, the type found for each
   expression and pattern, and the diagnostics. It also hands out fresh variables, so no
   counter lives outside it (CLAUDE.md). *)

open Mori_diag
open Mori_syntax
module Def = Mori_resolve.Def
module P = Mori_resolve.Program

type const_item = {
  const_module : P.module_;
  const_name : Ast.name;
  pub : bool;
  annot : Ast.type_expr option;
  value : Ast.expr option;  (** [None] for a built-in (D0057) *)
}

type const_state = Unchecked of const_item | Checking  (** a use while its value is checked *)

type it_slot = { mutable it_type : Ty.t option; it_level : int }
(** The parameter of a block that declares none (D0026): its type, once the expected type or a use
    of [it] fixes it, and the block's level, where a variable for it belongs. *)

(** The method a call chose, for lowering. *)
type method_choice =
  | Function of Def.t  (** a [fn T.name(self, ...)] or an extension's method *)
  | Protocol_method of Def.t * string
      (** a protocol's method, by the protocol and the method's name; the evidence recorded at the
          call says which impl gives it *)

(** Code that runs while compiling (D0033, D0024, D0052). *)
type comptime_kind =
  | Comptime_call of Def.t  (** a call to a [comptime fn] from ordinary code *)
  | Comptime_sigil of Def.t  (** a literal of a program's own sigil *)
  | Comptime_const of Def.t  (** a constant's value *)

type comptime_site = { site : Ast.expr; site_module : string; kind : comptime_kind }

type t = {
  prog : P.t;
  known : Known.t;
  mutable next_var : int;
  mutable next_param : int;
  values : (int, Ty.scheme) Hashtbl.t;  (** each value definition's type, by its id *)
  primitives : (int, unit) Hashtbl.t;  (** built-ins whose syntax the checked prelude omits *)
  decls : (int, Decl.t) Hashtbl.t;  (** each type declaration, by the type's id *)
  arities : (int, int) Hashtbl.t;  (** how many arguments each generic type takes *)
  protocols : (int, Def.t list) Hashtbl.t;  (** the protocols each actor declares (D0041) *)
  consts : (int, const_state) Hashtbl.t;  (** constants not yet checked (D0052) *)
  its : (int * int, it_slot) Hashtbl.t;  (** each block's [it], by the block's file and start *)
  block_results : (int * int, Ty.t) Hashtbl.t;
      (** each block's result type, by its file and start; one that returns [()] ignores its last
          value (D0062) *)
  depths : (int, int) Hashtbl.t;
      (** how many blocks enclose each local binding, so an assignment can tell a captured one
          (D0043) *)
  hole_depths : (int * int, int) Hashtbl.t;
      (** block depth of holes inside closures, by file and node id (D0043) *)
  actor_fns : (int, Def.t) Hashtbl.t;
      (** each actor's private functions, by id, with their actor: only called, outside any block
          (D0077) *)
  actor_fn_keywords : (int * string, Span.t) Hashtbl.t;
      (** the `fn` that starts each of those, by the actor and the function's name *)
  nodes : (int * int, Span.t * Ty.t) Hashtbl.t;
      (** each expression's and pattern's type, by file and node id *)
  mutable literals : (Span.t * string * Ty.t) list;
      (** integer literals, checked against their type once the item is done (D0031) *)
  streams : (int, Span.t) Hashtbl.t;
      (** the value of each `let` that names a stream, by the name's id, for the fix that makes it a
          list (D0169) *)
  var_self : (int, unit) Hashtbl.t;  (** the methods that take [var self] (D0029), by id *)
  var_params : (int, bool list) Hashtbl.t;
      (** the C functions that take [var] parameters, by id, with which of their parameters are
          (D0120) *)
  methods : (int * int, method_choice) Hashtbl.t;
      (** the method each call chose, by the file and offset of the method's name *)
  fields : (int * int, Def.t) Hashtbl.t;
      (** the record's field each read, literal or update names, by the file and offset of its name
      *)
  sends : (int * int, Proto.handler) Hashtbl.t;
      (** the handler each message to a [Ref] chose, by the file and offset of its name (D0041) *)
  protos : (int, Proto.protocol) Hashtbl.t;  (** each protocol, by its id *)
  handlers : (int, Proto.handler list) Hashtbl.t;
      (** each actor's handlers and each protocol's messages, by the actor's or protocol's id *)
  headers : (int, Ty.t list) Hashtbl.t;  (** each actor's header parameters' types, by its id *)
  main_thread : (int, unit) Hashtbl.t;
      (** the actors that declare `MainThread`, by id, which a built program keeps on the main
          thread (D0115) *)
  impls : (int, Proto.impl list) Hashtbl.t;  (** each protocol's implementations, by its id *)
  bounds : (int, Def.t list) Hashtbl.t;  (** the protocols each type parameter needs, by pid *)
  mutable restated : (int * Ty.param) list;
      (** in a method of an `extend` block, the parameters of the extended type that the method
          restates with bounds, by pid, each with its own that stands for it (D0066) *)
  mutable wanted : Proto.wanted list;
      (** protocol needs on types not known yet, settled when the item is done *)
  evidence : (int * int, Proto.need * Def.t * Proto.evidence) Hashtbl.t;
      (** how each protocol need was met, by the file and offset of the code that has it; a call to
          a function with several bounds has several, told apart by [need] *)
  mutable later : (unit -> unit) list;
      (** checks that wait until the item is done, newest first, such as a [match]'s coverage *)
  mutable comptime : comptime_site list;
      (** what the comptime phase runs once the program checks, newest first *)
  mutable returns : Ty.t option;
      (** for code that `Mori.eval` checks, the type its last statement must have, as the code's own
          type (D0085) *)
  mutable diagnostics : Diagnostic.t list;
}

(* Start near the size of the implicit modules. Empty buckets also cost
   space and time when restoring the CLI's copy of the prelude. *)
let create prog =
  {
    prog;
    known = Known.make prog;
    next_var = 0;
    next_param = -1;
    values = Hashtbl.create 256;
    primitives = Hashtbl.create 16;
    decls = Hashtbl.create 64;
    arities = Hashtbl.create 64;
    protocols = Hashtbl.create 16;
    consts = Hashtbl.create 8;
    its = Hashtbl.create 64;
    block_results = Hashtbl.create 64;
    depths = Hashtbl.create 64;
    hole_depths = Hashtbl.create 8;
    actor_fns = Hashtbl.create 16;
    actor_fn_keywords = Hashtbl.create 16;
    nodes = Hashtbl.create 256;
    literals = [];
    streams = Hashtbl.create 4;
    var_self = Hashtbl.create 64;
    var_params = Hashtbl.create 8;
    methods = Hashtbl.create 32;
    fields = Hashtbl.create 32;
    sends = Hashtbl.create 32;
    protos = Hashtbl.create 32;
    handlers = Hashtbl.create 16;
    headers = Hashtbl.create 16;
    main_thread = Hashtbl.create 4;
    impls = Hashtbl.create 32;
    bounds = Hashtbl.create 32;
    restated = [];
    wanted = [];
    evidence = Hashtbl.create 64;
    later = [];
    comptime = [];
    returns = None;
    diagnostics = [];
  }

let report env d = env.diagnostics <- d :: env.diagnostics

(** Runs [check] when the current item is done, once its types are settled. *)
let later env check = env.later <- check :: env.later

let fresh env ~level =
  let id = env.next_var in
  env.next_var <- id + 1;
  Ty.Var (ref (Ty.Unbound { id; level; literal = false }))

let fresh_literal env ~level =
  let id = env.next_var in
  env.next_var <- id + 1;
  Ty.Var (ref (Ty.Unbound { id; level; literal = true }))

(** Runs [f] in a method that restates the parameters [restated]. *)
let restating env restated f =
  let before = env.restated in
  env.restated <- restated;
  Fun.protect ~finally:(fun () -> env.restated <- before) f

(** The definition the resolver bound the name at [span] to, if it bound one. *)
let def_at env (span : Span.t) =
  match Hashtbl.find_opt env.prog.uses (span.file, span.start) with
  | Some (_, One d) -> Some d
  | Some (_, Overloads _) | None -> None

(** Records the type found for a node, for queries and for lowering. *)
let record env (span : Span.t) id t = Hashtbl.replace env.nodes (span.file, id) (span, t)

(** {1 Schemes} *)

(** [s]'s body with a fresh variable for each quantified parameter, and those variables. *)
let instantiate_with env ~level (s : Ty.scheme) =
  match s.quantified with
  | [] -> (s.body, [])
  | qs ->
      let fresh = List.map (fun (p : Ty.param) -> (p, fresh env ~level)) qs in
      (Ty.subst (List.map (fun ((p : Ty.param), v) -> (p.pid, v)) fresh) s.body, fresh)

let instantiate env ~level s = fst (instantiate_with env ~level s)

(* Names for generalized variables, which messages rarely show: A, B, ... *)
let param_name i = if i < 26 then String.make 1 (Char.chr (65 + i)) else Printf.sprintf "T%d" i

(* The variables that a protocol need waits on. They stay one type, as Haskell's
   monomorphism restriction keeps them, so the need is met once, by the type a later use
   gives them. *)
let wanted_vars env =
  let ids = Hashtbl.create 8 in
  let rec go t =
    match Ty.repr t with
    | Ty.Var { contents = Unbound u } -> Hashtbl.replace ids u.id ()
    | Var _ | Param _ | Error -> ()
    | Con (_, args) | Tuple args -> List.iter go args
    | Fn (params, result) ->
        List.iter go params;
        go result
  in
  List.iter
    (fun (w : Proto.wanted) ->
      go w.ty;
      List.iter go w.args)
    env.wanted;
  ids

(** Quantifies the variables in [t] that were made deeper than [level], so each use of the binding
    gets its own. A literal's variable stays, so later uses can still fix its integer type (D0031).
*)
let generalize env ~level t =
  let found = ref [] in
  let waiting = wanted_vars env in
  let rec go t =
    match Ty.repr t with
    | Ty.Var ({ contents = Unbound u } as cell)
      when u.level > level && (not u.literal) && not (Hashtbl.mem waiting u.id) ->
        let p = { Ty.pid = env.next_param; name = param_name (List.length !found) } in
        env.next_param <- env.next_param - 1;
        found := p :: !found;
        cell := Link (Param p)
    | Var _ | Param _ | Error -> ()
    | Con (_, args) | Tuple args -> List.iter go args
    | Fn (params, result) ->
        List.iter go params;
        go result
  in
  go t;
  { Ty.quantified = List.rev !found; body = t }
