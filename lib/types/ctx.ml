(* Where the walk is: the module, the `let` level for generalization, what `return` must
   give back, and whether `break` and `continue` have a loop to leave. Each nested
   position gets a new [t]; only [Env.t] changes in place.

   [walk] holds the expression checker's entry points, so the modules it calls, for
   statements and calls, can call back into it without a cycle between modules. *)

open Mori_syntax
module P = Mori_resolve.Program

(** What a body's or branch's value must be. *)
type expect =
  | Infer
  | Check of Ty.t
  | Discard  (** a statement's value, or the end of a body that returns [()] (D0062) *)

type t = {
  env : Env.t;
  m : P.module_;
  level : int;
  result : Ty.t option;  (** what `return` gives back: the function's or block's result *)
  in_handler : bool;  (** in an actor's handler's own body, and in no block there (D0168) *)
  in_loop : bool;  (** inside a `for` in the same function or block body (D0036) *)
  depth : int;  (** how many blocks enclose this position (D0043) *)
  comptime : bool;
      (** inside a [comptime fn], whose calls run as part of it rather than on their own (D0033) *)
  unsafe : bool;  (** inside an `unsafe` block, where C functions may be called (D0054) *)
  assigning : bool;  (** in the place an assignment changes, rather than a value it reads *)
  walk : walk;
}

and walk = {
  infer : t -> Ast.expr -> Ty.t;
  check : t -> Ast.expr -> Ty.t -> unit;
  block : t -> Ast.block -> expected:Ty.t option -> Ty.t;
  name : t -> Mori_diag.Span.t -> Ty.t;  (** the type of the value the name at a span binds *)
}

let make env m ~walk =
  {
    env;
    m;
    level = 0;
    result = None;
    in_handler = false;
    in_loop = false;
    depth = 0;
    comptime = false;
    unsafe = false;
    assigning = false;
    walk;
  }

let infer ctx e = ctx.walk.infer ctx e
let check ctx e t = ctx.walk.check ctx e t
let block ctx b ~expected = ctx.walk.block ctx b ~expected
let name ctx span = ctx.walk.name ctx span
let expect_for t = if Ty.is_unit t then Discard else Check t
let fresh ctx = Env.fresh ctx.env ~level:ctx.level
let deeper ctx = { ctx with level = ctx.level + 1 }
let instantiate ctx s = Env.instantiate ctx.env ~level:ctx.level s
let known ctx = ctx.env.known
let here ctx = ctx.m.path
let show ctx t = Ty_print.to_string ~here:(here ctx) t
let quoted ctx t = Ty_print.quoted ~here:(here ctx) t
let report ctx d = Env.report ctx.env d

(** The prelude's base types, which syntax and conditions need. *)
let bool ctx = Known.con (known ctx).bool

let int ctx = Known.con (known ctx).int
let string ctx = Known.con (known ctx).string
