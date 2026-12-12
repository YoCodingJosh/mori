(* Arithmetic operators. They are built in for the number types, each with itself only
   (D0031), and for time values, whose operands and results differ in type (D0042). On
   any other type an operator calls a protocol method (D0045), which step 4 checks; every
   such method returns `Self`, so the result has the left side's type. The right side is
   checked through [check] or [infer], which the expression checker passes in. *)

open Mori_diag
open Mori_syntax
open Ast

type right = { check : Ty.t -> unit; infer : unit -> Ty.t; span : Span.t }

let is_con (d : Mori_resolve.Def.t) t =
  match Ty.repr t with
  | Con (e, []) -> Known.is e d
  | Con _ | Tuple _ | Fn _ | Var _ | Param _ | Error -> false

(* `Instant - Instant` is a `Duration`; `Instant ± Duration` an `Instant` (D0042). *)
let instant (ctx : Ctx.t) (op : Ast.binary_op) (right : right) =
  let k = Ctx.known ctx in
  let instant = Known.con k.instant and duration = Known.con k.duration in
  match op with
  | Sub ->
      let r = right.infer () in
      if is_con k.instant r then duration
      else begin
        Errors.expect ctx right.span ~expected:duration ~found:r;
        instant
      end
  | Add ->
      right.check duration;
      instant
  | Mul | Div | Rem | Pow | Eq | Not_eq | Lt | Le | Gt | Ge | Matches | And | Or | Coalesce
  | Range_excl | Range_incl | Pipe ->
      ignore (right.infer ());
      Ty.Error

(* Durations add and subtract, scale by an `Int`, and divide into an `Int` (D0042). *)
let duration (ctx : Ctx.t) (op : Ast.binary_op) (right : right) =
  let k = Ctx.known ctx in
  let duration = Known.con k.duration and int = Known.con k.int in
  match op with
  | Add | Sub ->
      right.check duration;
      duration
  | Mul ->
      right.check int;
      duration
  | Div ->
      let r = right.infer () in
      if is_con k.duration r then int
      else begin
        Errors.expect ctx right.span ~expected:int ~found:r;
        duration
      end
  | Rem | Pow | Eq | Not_eq | Lt | Le | Gt | Ge | Matches | And | Or | Coalesce | Range_excl
  | Range_incl | Pipe ->
      ignore (right.infer ());
      Ty.Error

(** The type of [left op right] for [+], [-], [*], [/] and [%]. *)
let arithmetic (ctx : Ctx.t) (op : Ast.binary_op) ~left (right : right) =
  let k = Ctx.known ctx in
  match Ty.repr left with
  | Con (d, []) when Known.is_number k d ->
      right.check left;
      left
  | Con (d, []) when Known.is d k.instant -> instant ctx op right
  | Con (d, []) when Known.is d k.duration -> duration ctx op right
  | Var _ ->
      (* Nothing says which protocol's argument the right side is, and numbers take
         themselves, so the right side gets the left side's type. *)
      right.check left;
      left
  | Con _ | Tuple _ | Fn _ | Param _ | Error ->
      ignore (right.infer ());
      left

(** [x ** n]: a number to an `Int` power. *)
let power (ctx : Ctx.t) ~left (right : right) =
  right.check (Known.con (Ctx.known ctx).int);
  left

(** {1 Every binary operator} *)

let right_of ctx (e : expr) =
  { check = (fun t -> Ctx.check ctx e t); infer = (fun () -> Ctx.infer ctx e); span = e.span }

let rec binary ctx op left right =
  let k = Ctx.known ctx in
  match op with
  | Add | Sub | Mul | Div | Rem -> arithmetic ctx op ~left:(Ctx.infer ctx left) (right_of ctx right)
  | Pow -> power ctx ~left:(Ctx.infer ctx left) (right_of ctx right)
  | Eq | Not_eq | Lt | Le | Gt | Ge ->
      Ctx.check ctx right (Ctx.infer ctx left);
      Ctx.bool ctx
  | Matches ->
      Ctx.check ctx left (Ctx.string ctx);
      Ctx.check ctx right (Known.con k.regex);
      Ctx.bool ctx
  | And | Or ->
      Ctx.check ctx left (Ctx.bool ctx);
      Ctx.check ctx right (Ctx.bool ctx);
      Ctx.bool ctx
  | Coalesce -> coalesce ctx left right
  | Range_excl | Range_incl ->
      Ctx.check ctx left (Ctx.int ctx);
      Ctx.check ctx right (Ctx.int ctx);
      Known.con k.range
  | Pipe -> Calls.pipe ctx left right

(* `a ?? b` is the value inside `a`, or `b` when `a` is `None`. *)
and coalesce ctx left right =
  let k = Ctx.known ctx in
  let l = Ctx.infer ctx left in
  match Ty.repr l with
  | Con (d, [ inner ]) when Known.is d k.option ->
      Ctx.check ctx right inner;
      inner
  | Error ->
      ignore (Ctx.infer ctx right);
      Ty.Error
  | Con _ | Tuple _ | Fn _ | Var _ | Param _ ->
      let inner = Ctx.fresh ctx in
      Errors.expect ctx left.span ~expected:(Known.option k inner) ~found:l
        ~notes:[ "`??` takes an option on its left (design: No null, no exceptions)" ];
      Ctx.check ctx right inner;
      inner

(* [x |> f] is [f(x)], and [x |> f(y)] is [f(x, y)] (D0025). *)
