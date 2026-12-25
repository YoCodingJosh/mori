(* Assignment. `a += b` is `a = a + b` (D0045), and the place must be one an assignment
   can change (Place). The expression checker passes in [infer] and [check]. *)

open Mori_syntax
open Ast

(* `m[k] = v` can add a key to a map, where changing part of a value, as `m[k].x = v` does, or
   `m[k] += v` only finds one that is there. *)
let rec added_key (ctx : Ctx.t) (place : expr) =
  match place.expr with
  | E_paren place -> added_key ctx place
  | E_index { target; args = [ a ] } -> (
      match Hashtbl.find_opt ctx.env.nodes (target.span.file, target.id) with
      | None -> ()
      | Some (_, t) -> (
          match Ty.repr t with
          | Con (d, [ key; _ ]) when Known.is d (Ctx.known ctx).map ->
              Solve.map_key ctx ~span:a.value.span key
          | Con _ | Tuple _ | Fn _ | Var _ | Param _ | Error -> ()))
  | E_index _ | E_literal _ | E_string _ | E_name _ | E_constructor _ | E_self | E_todo | E_unit
  | E_tuple _ | E_list _ | E_map _ | E_record _ | E_block _ | E_if _ | E_match _
  | E_binary_literal _ | E_spawn _ | E_unsafe _ | E_call _ | E_field _ | E_try _ | E_unary _
  | E_message _ | E_within _ | E_binary _ | E_error ->
      ()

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
  | Assign ->
      added_key ctx place;
      check ctx value t
  | Add_assign when Joins.joinable ctx t -> Ops.join_onto ctx place ~left:t value
  | Add_assign -> arithmetic Add
  | Sub_assign -> arithmetic Sub
  | Mul_assign -> arithmetic Mul
  | Div_assign -> arithmetic Div
