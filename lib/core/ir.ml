(* Core IR: a small, desugared, backend-neutral language with explicit protocol
   dictionaries and patterns compiled to decision trees. The Phase 3 C backend starts
   here, so nothing in it may assume the interpreter.

   Every binder is a variable with a unique id and its type. Arguments are positional:
   labels are resolved by lowering. A `var` is the only mutable thing: [Let_mut] makes one
   and [Assign] changes it. A lambda captures the values its free variables have when it is
   made, so a block that uses a `var` sees it as it was then (D0043), and no lambda assigns
   a variable it did not bind. Values are immutable, so updating a field or an index makes
   a new value.

   A protocol dictionary is a tuple of the protocol's methods, in declaration order, each a
   function taking the receiver first. An impl with requirements, such as `List[T]: Show`
   given `T: Show`, is a function from the dictionaries it requires to its own.

   An actor (D0041) is its state's initializer and a function per handler, each named by
   its message, such as [set(_:to:)], since a [Ref] to a protocol reaches whichever actor
   it refers to. The state is a record of the actor's fields, [State] (D0053). A handler
   takes the state, then the header's values, then the message's, and gives back the
   state it leaves beside its result, as a [var self] method does (D0029). *)

open Mori_diag
module Ty = Mori_types.Ty

type var = { name : string; id : int; ty : Ty.t }

type global = { gname : string; gid : int }
(** A top-level definition: a function, constant, dictionary or built-in, by a unique id. *)

(** The integer types narrower than [Int], or unsigned; [Int64] is [Int] at run time. *)
type sized = I8 | I16 | I32 | U8 | U16 | U32 | U64

type lit =
  | Int of int64  (** an [Int] or an [Int64] *)
  | Sized of sized * int64  (** a [UInt64] above [Int64]'s range wraps to a negative number *)
  | Big of string  (** a [BigInt], as decimal digits *)
  | Float of float
  | Decimal of string  (** as written, so its places are kept: ["59.00"] *)
  | Bool of bool
  | String of string
  | Duration of int64  (** nanoseconds *)
  | Unit
  | Type of { ty : Ty.t; here : string }
      (** a type, only as the first argument of `Mori.eval`'s primitive, which checks its code's
          result against it at run time (D0085); [here] is the module whose names write it *)

type con = { con_name : string; tag : int; type_name : string }
(** A constructor: its tag is its position in the type's declaration. *)

(** What one branch of a [Switch] tests the scrutinee against. *)
type test = Tag of con | Lit of lit

type expr = { e : expr_kind; span : Span.t }

and expr_kind =
  | Lit of lit
  | Var of var
  | Global of global
  | Lam of { params : var list; body : expr; name : string }
      (** [name] says where the function came from, for crash traces *)
  | App of { fn : expr; args : expr list }
  | Prim of { prim : string; args : expr list }  (** an operation the backend provides *)
  | Let of { var : var; value : expr; body : expr }
  | Let_rec of { bindings : (var * expr) list; body : expr }  (** each value is a [Lam] *)
  | Let_mut of { var : var; value : expr; body : expr }
  | Assign of { var : var; value : expr }  (** gives [()] *)
  | Seq of expr * expr
  | If of { cond : expr; then_ : expr; else_ : expr }
  | Construct of { con : con; args : expr list }
  | Record of { type_name : string; fields : expr list; floats : int list }
      (** [fields] in declaration order. [floats] are the positions of those declared `Float`, which
          a backend may lay out apart (D0127): a field declared with a type parameter is not one,
          whatever the parameter stands for. *)
  | Tuple of expr list
  | Field of { target : expr; index : int; name : string; ty : Ty.t; float : bool }
      (** a record's field; [ty] is its type, or [Error] where lowering does not know it, and
          [float] whether its position is in the record's [floats] *)
  | Update of { target : expr; index : int; name : string; value : expr; float : bool }
      (** a copy of a record with one field changed *)
  | Proj of { target : expr; index : int }  (** a tuple's element or a constructor's argument *)
  | Switch of { scrutinee : expr; cases : (test * expr) list; default : expr option }
      (** a decision tree's node: the first case whose test holds, else [default] *)
  | Join of { label : int; params : var list; handler : expr; body : expr }
      (** runs [body]; a [Jump] to [label] inside it, outside any nested [Lam], leaves it and runs
          [handler] with [params] bound to the jump's arguments. A match arm that several leaves of
          its decision tree reach is one, so its code is not copied. *)
  | Jump of { label : int; args : expr list }
  | For of { var : var; collection : expr; body : expr }
      (** each element of a list, range, map or string in turn; gives [()] *)
  | Break
  | Continue
  | Return of expr  (** leaves the innermost [Lam] *)
  | Panic of expr  (** crashes with the message, a [String] *)
  | Spawn of { actor : global; args : expr list }
      (** starts the actor with its header's values, in order, and gives its [Ref] *)
  | Send of {
      target : expr;
      message : string;
      args : expr list;
      limit : expr option;
      reply : reply;
    }
      (** a message to the [Ref] [target], by its handler's name and labels: [get(_:)]. [limit] is
          the [Duration] a call waits at most, if it says (D0152) *)

(** What a send waits for (D0041, D0148). *)
and reply =
  | Cast  (** nothing: it gives [()] at once *)
  | Call  (** the handler's result, crashing the sender if the call fails *)
  | Try  (** the result as [Ok], or why the call failed as [Err] *)
  | Async  (** a [Task] that gives the result later *)

let mk span e = { e; span }

type handler = { message : string; code : expr }
(** A handler: the message it answers and a function of the state, the header's values and the
    message's, giving the new state and the result as a pair. *)

type actor = {
  actor_name : string;
  init : expr;  (** a function of the header's values that gives the first state *)
  handlers : handler list;  (** in declaration order *)
  takes_down : bool;
      (** whether it handles `down` as the runtime sends it, so it can monitor (D0047). A helper
          function can call `monitor` for it, where the checker cannot tell, so the runtime asks *)
  main_thread : bool;
      (** whether it conforms to `MainThread`, so a built program keeps it on the main thread
          (D0115) *)
}

type test_case = { test_name : string; example : bool; test_span : Span.t; test_body : expr }
(** A test or doc example (D0039, D0040), which `mori test` runs. *)

(** How a C function takes or gives a value (D0054). The C integer types are as wide as the
    platform's, which each backend knows: [C_long] is 64 bits on Linux and macOS and 32 on Windows.
*)
type c_type =
  | C_sized of sized  (** an [Int8] to a [UInt64], as C's [int8_t] to [uint64_t] *)
  | C_int64  (** an [Int64], which is an [Int] at run time *)
  | C_double  (** a [Float] *)
  | C_float  (** a [CFloat], C's [float] (D0119) *)
  | C_bool
  | C_int
  | C_uint
  | C_long
  | C_ulong
  | C_size
  | C_ptr  (** any [Ptr[T]] *)
  | C_void  (** a result of [()] *)
  | C_struct of c_struct  (** a record an extern block declares, passed by value (D0118) *)
  | C_bytes  (** a [var] parameter's [Bytes], whose bytes C writes (D0120) *)
  | C_fn of c_fn
      (** a parameter's Mori function, which C calls back through a pointer during the call (D0121)
      *)

and c_fn = { fn_params : c_type list; fn_result : c_type }

and c_struct = {
  struct_id : int;  (** its type's definition, which names its C declaration *)
  struct_name : string;  (** its Mori name, for comments *)
  fields : (string * c_type) list;  (** in C's order, which is the record's *)
}

type c_param = { param_type : c_type; var : bool }
(** A C function's parameter. C takes a [var] one as a pointer to memory holding the argument, which
    it may write, and the argument's place takes what it wrote (D0120). *)

type extern_fn = {
  ext : global;  (** what the program's calls name it by *)
  c_name : string;  (** its Mori name, which names its wrapper and its errors *)
  symbol : string;  (** the C symbol it binds: its Mori name unless [= "..."] gives one (D0119) *)
  library : string option;  (** the library `from` names, or [None] for C's own *)
  c_params : c_param list;
  c_result : c_type;
      (** the call gives this, or with [var] parameters, a tuple of it and then what C wrote to
          each, in order (D0120) *)
  blocking : bool;
      (** declared [blocking fn]: a built program runs it on the blocking pool (D0114) *)
  ext_span : Span.t;  (** its name in its `extern` block *)
}
(** A C function an `extern` block declares, which the program calls. *)

(** What a pointer function does (D0118). Only C knows how a value lies in memory, so each is C, as
    a C function is. *)
type pointer_op =
  | Copy_struct of c_struct  (** [s.ptr()]: a pointer to a C copy of the struct, which it holds *)
  | Read of c_type  (** [p.read()] at one type: the value a pointer, never null, points to *)

type pointer_fn = {
  pointer_fn : global;  (** what the program's calls name it by *)
  op : pointer_op;
  op_span : Span.t;  (** the struct it copies, or the first read at its type *)
}

type program = {
  defs : (global * expr) list;  (** in the order they were made; any may refer to any other *)
  actors : (global * actor) list;  (** the actors the program spawns, in the order first spawned *)
  main : expr;  (** what running the program does *)
  runs_main : bool;
      (** whether [main] calls a module's `main`, rather than running a script's statements, so a
          crash trace leaves out the runtime's own call *)
  tests : test_case list;  (** in file order; empty unless lowered for `mori test` *)
  externs : extern_fn list;
      (** the C functions the program calls, which no definition holds, in the order first used *)
  pointer_fns : pointer_fn list;  (** likewise, the pointer functions it calls (D0118) *)
}

(** {1 Free variables} *)

module Ids = Set.Make (Int)

(** The variables [e] uses that it does not bind, each once, in the order first used. *)
let free_vars (e : expr) =
  let seen = Hashtbl.create 16 in
  let found = ref [] in
  let rec go bound (e : expr) =
    match e.e with
    | Var v ->
        if (not (Ids.mem v.id bound)) && not (Hashtbl.mem seen v.id) then begin
          Hashtbl.replace seen v.id ();
          found := v :: !found
        end
    | Lit _ | Global _ | Break | Continue -> ()
    | Lam { params; body; _ } -> go (List.fold_left (fun b v -> Ids.add v.id b) bound params) body
    | App { fn; args } ->
        go bound fn;
        List.iter (go bound) args
    | Prim { args; _ } | Construct { args; _ } | Record { fields = args; _ } | Tuple args ->
        List.iter (go bound) args
    | Let { var; value; body } | Let_mut { var; value; body } ->
        go bound value;
        go (Ids.add var.id bound) body
    | Let_rec { bindings; body } ->
        let bound = List.fold_left (fun b (v, _) -> Ids.add v.id b) bound bindings in
        List.iter (fun (_, value) -> go bound value) bindings;
        go bound body
    | Assign { var; value } ->
        go bound { e with e = Var var };
        go bound value
    | Seq (a, b) ->
        go bound a;
        go bound b
    | If { cond; then_; else_ } ->
        go bound cond;
        go bound then_;
        go bound else_
    | Field { target; _ } | Proj { target; _ } | Return target | Panic target -> go bound target
    | Update { target; value; _ } ->
        go bound target;
        go bound value
    | Switch { scrutinee; cases; default } ->
        go bound scrutinee;
        List.iter (fun (_, body) -> go bound body) cases;
        Option.iter (go bound) default
    | Join { params; handler; body; label = _ } ->
        go (List.fold_left (fun b v -> Ids.add v.id b) bound params) handler;
        go bound body
    | Jump { args; label = _ } -> List.iter (go bound) args
    | For { var; collection; body } ->
        go bound collection;
        go (Ids.add var.id bound) body
    | Spawn { args; actor = _ } -> List.iter (go bound) args
    | Send { target; args; limit; message = _; reply = _ } ->
        go bound target;
        List.iter (go bound) args;
        Option.iter (go bound) limit
  in
  go Ids.empty e;
  List.rev !found
