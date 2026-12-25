(* The state of lowering one program to Core, and the context inside one function.

   [state] is shared by the whole program: it hands out fresh ids and collects the
   definitions made, including the protocol dictionaries that evidence asks for. [t] is
   the context of the code being lowered: its module, which Core variable each local
   definition became, which variables are `var`s, which dictionary each bounded type
   parameter has, and the function's `self`. *)

open Mori_diag
open Mori_syntax
module Def = Mori_resolve.Def
module P = Mori_resolve.Program
module Env = Mori_types.Env
module Ty = Mori_types.Ty
module Known = Mori_types.Known
module Proto = Mori_types.Proto

type impl_key =
  | Impl of Proto.impl  (** an impl the checker knows, compared physically *)
  | Tuple_impl of int * int  (** a tuple's built-in impl, by protocol id and arity *)

type con_info = {
  con : Ir.con;
  count : int;  (** how many constructors its type has *)
  opaque : bool;  (** an opaque type's one constructor, which is the value itself (D0023) *)
}

(** Where a definition's code is. *)
type source =
  | Fn_src of P.module_ * Ast.fn_def  (** a function, or a method of an extension *)
  | Const_src of P.module_ * Ast.expr option  (** [None] for a value the runtime provides *)
  | Actor_src of P.module_ * actor_code  (** an actor (D0041) *)
  | Actor_fn_src of P.module_ * Ast.fn_def * actor_code
      (** a function private to an actor, which runs inside it (D0077) *)
  | Extern_src of P.module_ * string option * Ast.fn_def
      (** a C function, with the library its `extern` block names (D0054) *)
  | Struct_ptr_src of P.module_ * Def.t
      (** the [ptr] method of a C struct, the type here, which copies it for C (D0118) *)

and actor_code = { actor_def : Def.t; header : Ast.param list; members : Ast.member list }

type default = {
  in_module : P.module_;
  code : Ast.fn_def;
  protocol : Def.t;
  mutable lowered : Ir.global option;  (** its global, once a dictionary uses it *)
}
(** A protocol's default method, which has no definition of its own. *)

type state = {
  env : Env.t;
  prog : P.t;
  main : string;  (** the path of the module the program runs from *)
  mutable next_id : int;  (** for variables and join points, from 0 so dumps stay stable *)
  mutable next_global : int;
      (** for globals that no definition names, below 0 so no definition's id is one *)
  globals : (int, Ir.global) Hashtbl.t;  (** each definition's global, by the definition's id *)
  mutable defs : (Ir.global * Ir.expr) list;  (** the definitions made, newest first *)
  mutable impls : (impl_key * Ir.global) list;  (** each impl's dictionary *)
  mutable to_make : (impl_key * Ir.global) list;  (** dictionaries asked for and not made yet *)
  named : (string, Ir.global) Hashtbl.t;  (** globals that no definition names, by name *)
  pending : Def.t Queue.t;  (** definitions whose globals are used and not lowered yet *)
  cons : (int, con_info) Hashtbl.t;  (** each constructor, by its definition's id *)
  sources : (int, source) Hashtbl.t;  (** each function's and constant's code, by its id *)
  defaults : (int * string, default) Hashtbl.t;
      (** each protocol's default methods, by the protocol's id and the method's name *)
  mutable extra : (Ir.global * (unit -> Ir.expr)) list;
      (** globals that no definition names, to lower, such as default methods *)
  mutable actors : (Ir.global * Ir.actor) list;  (** the actors made, newest first *)
  mutable externs : Ir.extern_fn list;  (** the C functions used, newest first *)
  mutable pointer_fns : Ir.pointer_fn list;  (** the pointer functions used, newest first *)
  actors_pending : Def.t Queue.t;  (** actors spawned and not lowered yet *)
  actor_globals : (int, Ir.global) Hashtbl.t;  (** each actor's global, by its definition's id *)
  constants : (Mori_diag.Span.t, Ir.expr) Hashtbl.t option;
      (** what each comptime site computed, by its whole span, since [f(4)] and [f(4).g()] start
          together (D0033): [None] while the comptime phase lowers the sites themselves, which then
          run as written *)
}

type actor_scope = {
  fields : (int, int) Hashtbl.t;  (** each field's place in the state, by its definition's id *)
  header : Ir.var list;  (** in the header's order *)
}
(** Inside an actor's handler or private function, whose [self] is the actor's state: each field is
    that record's field, and the header's values are parameters, passed on to each private function
    it calls (D0041). *)

type t = {
  st : state;
  m : P.module_;
  vars : (int, Ir.var) Hashtbl.t;  (** each local definition's variable, by the definition's id *)
  mutables : (int, unit) Hashtbl.t;  (** the variables that are `var`s, by id *)
  dicts : ((int * int) * Ir.expr) list;
      (** the dictionary of each bounded type parameter, by its id and the protocol's *)
  self : Ir.var option;
  var_self : bool;  (** whether the function returns its changed [self] with its result *)
  actor : actor_scope option;
}

let create ?constants env prog ~main =
  {
    constants;
    env;
    prog;
    main;
    next_id = 0;
    next_global = -1;
    globals = Hashtbl.create 512;
    defs = [];
    impls = [];
    to_make = [];
    named = Hashtbl.create 64;
    pending = Queue.create ();
    cons = Hashtbl.create 64;
    sources = Hashtbl.create 512;
    defaults = Hashtbl.create 16;
    extra = [];
    actors = [];
    externs = [];
    pointer_fns = [];
    actors_pending = Queue.create ();
    actor_globals = Hashtbl.create 8;
  }

(** The value the comptime phase computed for the site at [span], when lowering the program that
    holds it. A comptime call inside a [comptime fn] is no site: it runs as part of its caller, and
    lowers as an ordinary call. *)
let constant st (span : Span.t) =
  match st.constants with None -> None | Some table -> Hashtbl.find_opt table span

let context st m =
  {
    st;
    m;
    vars = Hashtbl.create 64;
    mutables = Hashtbl.create 16;
    dicts = [];
    self = None;
    var_self = false;
    actor = None;
  }

let known ctx = ctx.st.env.known

let fresh_id st =
  let id = st.next_id in
  st.next_id <- id + 1;
  id

let fresh ctx name ty : Ir.var = { name; id = fresh_id ctx.st; ty }
let mk = Ir.mk

(** {1 Types} *)

(** The type the checker found for the node [id] at [span]. *)
let type_of ctx (span : Span.t) id =
  match Hashtbl.find_opt ctx.st.env.nodes (span.file, id) with
  | Some (_, t) -> Ty.repr t
  | None -> Ty.Error

let expr_type ctx (e : Ast.expr) = type_of ctx e.span e.id
let pattern_type ctx (p : Ast.pattern) = type_of ctx p.span p.id

(** The definition a name at [span] refers to. *)
let def_at ctx (span : Span.t) = Env.def_at ctx.st.env span

(** {1 Globals} *)

let module_tail path =
  match String.rindex_opt path '/' with
  | Some i -> String.sub path (i + 1) (String.length path - i - 1)
  | None -> path

(* How a definition's global prints: its name as written, with its actor's when it is an
   actor's private function, and with its module's last part when it comes from a module
   other than the program's own and the prelude. *)
let display st (d : Def.t) =
  let name =
    match Hashtbl.find_opt st.env.actor_fns d.id with
    | Some actor -> actor.name ^ "." ^ d.name
    | None -> Def.qualified_name d
  in
  match P.find_module st.prog d.module_path with
  | Some m when d.module_path <> "std/prelude" && (m.std || m.path <> st.main) ->
      module_tail d.module_path ^ "." ^ name
  | Some _ | None -> name

(** The global for definition [d], which is lowered once something uses it. *)
let global st (d : Def.t) =
  match Hashtbl.find_opt st.globals d.id with
  | Some g -> g
  | None ->
      let g : Ir.global = { gname = display st d; gid = d.id } in
      Hashtbl.replace st.globals d.id g;
      Queue.push d st.pending;
      g

(** The global for actor [d], which is lowered once something spawns it. *)
let actor_global st (d : Def.t) =
  match Hashtbl.find_opt st.actor_globals d.id with
  | Some g -> g
  | None ->
      let g : Ir.global = { gname = display st d; gid = d.id } in
      Hashtbl.replace st.actor_globals d.id g;
      Queue.push d st.actors_pending;
      g

(** A global that no definition names, such as a protocol's built-in dictionary, made once. *)
let named_global st name =
  match Hashtbl.find_opt st.named name with
  | Some g -> (g, false)
  | None ->
      let g : Ir.global = { gname = name; gid = st.next_global } in
      st.next_global <- st.next_global - 1;
      Hashtbl.replace st.named name g;
      (g, true)

let define st (g : Ir.global) e = st.defs <- (g, e) :: st.defs

(** {1 Declarations} *)

let decl st (d : Def.t) =
  match Hashtbl.find_opt st.env.decls d.id with
  | Some decl -> decl
  | None -> Ice.fail "Lctx.decl: `%s` has no declaration" d.name

(* Each constructor's tag is its place in its type's declaration. *)
let con_info st (d : Def.t) =
  if Hashtbl.length st.cons = 0 then
    Hashtbl.iter
      (fun _ (decl : Mori_types.Decl.t) ->
        let add count opaque i (c : Def.t) =
          Hashtbl.replace st.cons c.id
            { con = { con_name = c.name; tag = i; type_name = decl.def.name }; count; opaque }
        in
        match decl.body with
        | Variants vs -> List.iteri (fun i (c, _) -> add (List.length vs) false i c) vs
        | Opaque _ -> (
            (* The opaque type's one constructor has the type's name (D0023). *)
            let is_con (c : Def.t) =
              match c.kind with
              | Constructor { opaque = true; _ } -> true
              | Constructor _ | Module _ | Type _ | Protocol | Actor _ | Type_param | Fn _ | Const
              | Sigil | Local _ | Field ->
                  false
            in
            match P.find_module st.prog decl.def.module_path with
            | Some m -> (
                match List.find_opt is_con (P.values_of m.values decl.def.name) with
                | Some c -> add 1 true 0 c
                | None -> ())
            | None -> ())
        | Record _ | Built_in | Other -> ())
      st.env.decls;
  match Hashtbl.find_opt st.cons d.id with
  | Some info -> info
  | None -> Ice.fail "Lctx.con_info: `%s` is not a known constructor" d.name

(** A record type's fields with their types, in declaration order. *)
let record_fields st (d : Def.t) =
  match (decl st d).body with
  | Record fields -> fields
  | Variants _ | Opaque _ | Built_in | Other ->
      Ice.fail "Lctx.record_fields: `%s` is not a record" d.name

(** The positions of [fields] declared `Float`, for [Ir.Record]. *)
let float_positions st (fields : (Def.t * Ty.t) list) =
  let is_float t =
    match Ty.repr t with
    | Con (d, []) -> Mori_types.Known.is d st.env.known.float
    | Con _ | Tuple _ | Fn _ | Var _ | Param _ | Error -> false
  in
  List.concat (List.mapi (fun i (_, t) -> if is_float t then [ i ] else []) fields)

(** Whether [d]'s field at [index] is declared `Float`. *)
let float_field st (d : Def.t) index = List.mem index (float_positions st (record_fields st d))

let field_index st (d : Def.t) name =
  let rec find i = function
    | [] -> Ice.fail "Lctx.field_index: `%s` has no field `%s`" d.name name
    | ((f : Def.t), _) :: rest -> if f.name = name then i else find (i + 1) rest
  in
  find 0 (record_fields st d)

(** {1 Locals} *)

(** The variable for local definition [d], made when its binding is lowered. *)
let bind ctx (d : Def.t) ty =
  let v = fresh ctx d.name ty in
  Hashtbl.replace ctx.vars d.id v;
  v

let local ctx (d : Def.t) =
  match Hashtbl.find_opt ctx.vars d.id with
  | Some v -> v
  | None -> Ice.fail "Lctx.local: `%s` (#%d) is used before its binding was lowered" d.name d.id

let mutable_ ctx (v : Ir.var) = Hashtbl.replace ctx.mutables v.id ()
let is_mutable ctx (v : Ir.var) = Hashtbl.mem ctx.mutables v.id

(** {1 Small builders} *)

let unit span = mk span (Ir.Lit Unit)
let string span s = mk span (Ir.Lit (String s))
let prim span prim args = mk span (Ir.Prim { prim; args })
let app span fn args = mk span (Ir.App { fn; args })
let var span v = mk span (Ir.Var v)
let seq span a b = mk span (Ir.Seq (a, b))
let let_ span var value body = mk span (Ir.Let { var; value; body })

(** Binds [value] to a fresh variable unless it is a constant or an immutable variable already, and
    passes what to use on, so [value] is computed once. *)
let share ctx span name ty (value : Ir.expr) (k : Ir.expr -> Ir.expr) =
  match value.e with
  | Var v when not (is_mutable ctx v) -> k value
  | Lit _ | Global _ -> k value
  | Var _ | Lam _ | App _ | Prim _ | Let _ | Let_rec _ | Let_mut _ | Assign _ | Seq _ | If _
  | Construct _ | Record _ | Tuple _ | Field _ | Update _ | Proj _ | Switch _ | Join _ | Jump _
  | For _ | Break | Continue | Return _ | Panic _ | Spawn _ | Send _ ->
      let v = fresh ctx name ty in
      let_ span v value (k (var span v))

(** [share] for each of [values], in order, so they are computed now and in that order. *)
let share_all ctx span name (values : Ir.expr list) (k : Ir.expr list -> Ir.expr) =
  let rec go done_ = function
    | [] -> k (List.rev done_)
    | value :: rest -> share ctx span name Ty.Error value (fun v -> go (v :: done_) rest)
  in
  go [] values

(** {1 Built-ins} *)

(** The name of the primitive a built-in function or constant is (D0057): its name as written, with
    its type's when an extension adds it and its labels when it is a function, so that overloads
    differ: [String.replace(_:with:)], [List[Int].sum()], [script.print(_:)]. *)
let prim_key st (d : Def.t) =
  let prefix = if d.module_path = "std/prelude" then "" else module_tail d.module_path ^ "." in
  let base =
    match Hashtbl.find_opt st.prog.P.extended d.id with
    | Some written -> written ^ "." ^ d.name
    | None -> Def.qualified_name d
  in
  let labels =
    match d.kind with
    | Fn { labels; _ } ->
        "(" ^ String.concat "" (List.map (function Some l -> l ^ ":" | None -> "_:") labels) ^ ")"
    | Module _ | Type _ | Protocol | Actor _ | Type_param | Constructor _ | Const | Sigil | Local _
    | Field ->
        ""
  in
  prefix ^ base ^ labels

(** Whether [d] is a function the runtime provides, declared without a body (D0057). *)
let built_in st (d : Def.t) =
  match Hashtbl.find_opt st.sources d.id with
  | Some (Fn_src (_, { fn_body = None; _ })) | Some (Const_src (_, None)) -> true
  | Some
      ( Fn_src (_, { fn_body = Some _; _ })
      | Const_src (_, Some _)
      | Actor_src _ | Actor_fn_src _ | Extern_src _ | Struct_ptr_src _ ) ->
      false
  | None -> Hashtbl.mem st.env.primitives d.id

(** Whether [d] is C the program can only call, which a value of it must wrap in a function. *)
let c_only st (d : Def.t) =
  match Hashtbl.find_opt st.sources d.id with
  | Some (Extern_src _ | Struct_ptr_src _) -> true
  | Some (Fn_src _ | Const_src _ | Actor_src _ | Actor_fn_src _) | None -> false

(** The field of the actor's state that local definition [d] is, by its place, inside a handler or
    private function. *)
let actor_field ctx (d : Def.t) =
  match ctx.actor with Some a -> Hashtbl.find_opt a.fields d.id | None -> None

let label st () = fresh_id st

(** A global for a dictionary, which no definition names. *)
let dict_global st gname =
  let g : Ir.global = { gname; gid = st.next_global } in
  st.next_global <- st.next_global - 1;
  g
