(* Assignment. `a += b` is `a = a + b` (D0045), and the place must be one an assignment
   can change (Place). The expression checker passes in [infer] and [check]. *)

open Mori_syntax
open Ast

let check (ctx : Ctx.t) (place : expr) (op : assign_op) (value : expr)
    ~(infer : Ctx.t -> expr -> Ty.t) ~(check : Ctx.t -> expr -> Ty.t -> unit) =
  let t = infer { ctx with assigning = true } place in
  Place.assignable ctx place;
  let arithmetic (op : binary_op) =
    let right =
      {
        Ops.check = (fun t -> check ctx value t);
        infer = (fun () -> infer ctx value);
        span = value.span;
      }
    in
    let result = Ops.arithmetic ctx op ~span:place.span ~left:t right in
    Errors.expect ctx value.span ~expected:t ~found:result
  in
  match op with
  | Assign -> check ctx value t
  | Add_assign when Joins.joinable ctx t -> Ops.join_onto ctx place ~left:t value
  | Add_assign -> arithmetic Add
  | Sub_assign -> arithmetic Sub
  | Mul_assign -> arithmetic Mul
  | Div_assign -> arithmetic Div
