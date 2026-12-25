(* Operators. Arithmetic is built in for the number types, each with itself only (D0031),
   and for time values, whose operands and results differ in type (D0042). On any other
   type an operator calls a protocol method (D0045); every such method returns `Self`, so
   the result has the left side's type. `==` needs `Eq` and the orderings `Ord`. The
   right side is checked through [check] or [infer], which the caller passes in. *)

open Mori_diag
open Mori_syntax
open Ast

type right = { check : Ty.t -> unit; infer : unit -> Ty.t; span : Span.t }

let is_con (d : Mori_resolve.Def.t) t =
  match Ty.repr t with
  | Con (e, []) -> Known.is e d
  | Con _ | Tuple _ | Fn _ | Var _ | Param _ | Error -> false

let unsupported_time ctx ~span op left (right : right) ~label =
  ignore (right.infer ());
  Ctx.report ctx
    (Diagnostic.error Codes.mismatched_types span
       (Printf.sprintf "%s does not support `%s`" (Ctx.quoted ctx left) (Ast_dump.binary_op op))
       ~label);
  Ty.Error

(* `Instant - Instant` is a `Duration`; `Instant ± Duration` an `Instant` (D0042). *)
let instant (ctx : Ctx.t) ~span (op : Ast.binary_op) (right : right) =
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
      unsupported_time ctx ~span op instant right ~label:"an `Instant` supports `+` and `-` (D0042)"

(* Durations add and subtract, scale by an `Int`, and divide into an `Int` (D0042). *)
let duration (ctx : Ctx.t) ~span (op : Ast.binary_op) (right : right) =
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
      unsupported_time ctx ~span op duration right
        ~label:"a `Duration` supports `+`, `-`, `*` and `/` (D0042)"

(* The protocol an arithmetic operator calls, and whether it takes the right side's type
   as an argument, as `Multiply[By]` does (D0045). *)
let protocol_of (k : Known.t) (op : Ast.binary_op) =
  match op with
  | Add -> Some (k.add, "+", false)
  | Sub -> Some (k.subtract, "-", false)
  | Mul -> Some (k.multiply, "*", true)
  | Div -> Some (k.divide, "/", true)
  | Rem -> Some (k.remainder, "%", true)
  | Pow | Eq | Not_eq | Lt | Le | Gt | Ge | Matches | And | Or | Coalesce | Range_excl | Range_incl
  | Pipe ->
      None

(** The type of [left op right] for [+], [-], [*], [/] and [%]; [span] is the operator's. *)
let arithmetic (ctx : Ctx.t) (op : Ast.binary_op) ~(span : Span.t) ~left (right : right) =
  let k = Ctx.known ctx in
  let through_protocol ~same =
    match protocol_of k op with
    | None -> Mori_diag.Ice.fail "Ops.arithmetic: %s has no protocol" (Ast_dump.binary_op op)
    | Some (protocol, symbol, takes_arg) ->
        let because = Printf.sprintf "`%s` calls `%s` (D0045)" symbol protocol.name in
        if takes_arg && not same then begin
          let by = Ctx.fresh ctx in
          Solve.require ctx ~span ~args:[ by ] ~because protocol left;
          right.check by
        end
        else begin
          right.check left;
          Solve.require ctx ~span ~args:(if takes_arg then [ left ] else []) ~because protocol left
        end;
        left
  in
  match Ty.repr left with
  | Con (d, []) when Known.is_number k d ->
      right.check left;
      left
  | Con (d, []) when Known.is d k.instant -> instant ctx ~span op right
  | Con (d, []) when Known.is d k.duration -> duration ctx ~span op right
  | Var _ ->
      (* Nothing says which type the right side is, and numbers take themselves, so the
         right side gets the left side's type. *)
      through_protocol ~same:true
  | Error ->
      ignore (right.infer ());
      left
  | Con _ | Tuple _ | Fn _ | Param _ -> through_protocol ~same:false

(** [x ** n]: a number to an `Int` power. The context may still choose the base's type, as in
    [let n: UInt8 = 2 ** 3]. *)
let power (ctx : Ctx.t) (left : expr) (right : right) =
  let base = Ctx.infer ctx left in
  right.check (Ctx.int ctx);
  let check () =
    match Ty.repr base with
    | Con (d, []) when Known.is_number (Ctx.known ctx) d -> base
    | Error -> Ty.Error
    | Var _ ->
        Ctx.report ctx
          (Diagnostic.error Codes.mismatched_types left.span
             "cannot tell which number type to use for `**`" ~label:"give the base a numeric type");
        Ty.Error
    | Con _ | Tuple _ | Fn _ | Param _ ->
        Ctx.report ctx
          (Diagnostic.error Codes.mismatched_types left.span
             (Printf.sprintf "expected a number, found %s" (Ctx.quoted ctx base))
             ~label:"the base of `**` must be a number (D0045)");
        Ty.Error
  in
  match Ty.repr base with
  | Var { contents = Unbound { literal = true; _ } } -> base
  | Var ({ contents = Unbound u } as cell) ->
      (* Keep a block like [{ x -> x ** 2 }] monomorphic until a use fixes [x],
         just as a pending protocol need would (Env.generalize). *)
      if u.level > 0 then cell := Unbound { u with level = 0 };
      Env.later ctx.env (fun () -> ignore (check ()));
      base
  | Con _ | Tuple _ | Fn _ | Var _ | Param _ | Error -> check ()

(** {1 Every binary operator} *)

let right_of ctx (e : expr) =
  { check = (fun t -> Ctx.check ctx e t); infer = (fun () -> Ctx.infer ctx e); span = e.span }

let is_number ctx t =
  match Ty.repr t with
  | Con (d, []) -> Known.is_number (Ctx.known ctx) d
  | Con _ | Tuple _ | Fn _ | Var _ | Param _ | Error -> false

(* `a == b` needs `Eq` of their type, and `a < b` needs `Ord`. *)
let compare ctx ~span op left right =
  let k = Ctx.known ctx in
  let t = Ctx.infer ctx left in
  Ctx.check ctx right t;
  let protocol, symbol =
    match (op : Ast.binary_op) with
    | Eq -> (k.eq, "==")
    | Not_eq -> (k.eq, "!=")
    | Lt -> (k.ord, "<")
    | Le -> (k.ord, "<=")
    | Gt -> (k.ord, ">")
    | Ge -> (k.ord, ">=")
    | Add | Sub | Mul | Div | Rem | Pow | Matches | And | Or | Coalesce | Range_excl | Range_incl
    | Pipe ->
        Mori_diag.Ice.fail "Ops.compare: %s is not a comparison" (Ast_dump.binary_op op)
  in
  Solve.require ctx ~span protocol t
    ~because:(Printf.sprintf "`%s` compares with `%s` (D0045)" symbol protocol.name);
  Ctx.bool ctx

(* What a sum is: of a type, or strings or lists put together. That is an error, reported once
   its operands are all known (Joins), however many `+`s join them. *)
type sum = Of of Ty.t | Joined of { left : Ty.t; operands : expr list }

(* The operands of [e], when it is a sum, in parentheses or not. *)
let rec addends (e : expr) =
  match e.expr with
  | E_binary { op = Add; op_span; left; right } -> Some (op_span, left, right)
  | E_paren inner -> addends inner
  | E_literal _ | E_string _ | E_name _ | E_constructor _ | E_self | E_todo | E_unit | E_tuple _
  | E_list _ | E_map _ | E_record _ | E_block _ | E_if _ | E_match _ | E_binary_literal _
  | E_spawn _ | E_unsafe _ | E_call _ | E_index _ | E_field _ | E_try _ | E_unary _ | E_message _
  | E_within _ | E_binary _ | E_error ->
      None

let rec sum (ctx : Ctx.t) ~span (left : expr) (right : expr) =
  match side ctx left with
  | Joined j -> Joined { j with operands = j.operands @ operands ctx right }
  | Of t when Joins.joinable ctx t || (Joins.is_text right && is_number ctx t) ->
      Joined { left = t; operands = left :: operands ctx right }
  | Of t -> Of (arithmetic ctx Add ~span ~left:t (right_of ctx right))

(* The left side of a `+`, which may be a sum too. *)
and side (ctx : Ctx.t) (e : expr) =
  match addends e with
  | None -> Of (Ctx.infer ctx e)
  | Some (span, left, right) ->
      let s = sum ctx ~span left right in
      Env.record ctx.env e.span e.id (match s with Of t -> t | Joined _ -> Error);
      s

(* What [e] adds to strings or lists that are joined: each of its operands, if it joins some. *)
and operands ctx (e : expr) = match side ctx e with Joined j -> j.operands | Of _ -> [ e ]

(* `a + b`, and every sum that is a side of it. *)
let add ctx ~span (left : expr) (right : expr) =
  match sum ctx ~span left right with
  | Of t -> t
  | Joined { left = t; operands } ->
      let whole = { left.span with stop = right.span.stop } in
      Joins.report ctx ~span ~whole ~left:t operands;
      if List.exists Joins.is_text operands then Ctx.string ctx else t

(** `place += value`, whose place is a string or a list, of type [left]. *)
let join_onto ctx (place : expr) ~left (value : expr) =
  let whole = { place.span with stop = value.span.stop } in
  Joins.report ctx ~span:place.span ~whole ~left ~into:place.span (place :: operands ctx value)

let binary ctx ~span op left right =
  let k = Ctx.known ctx in
  match op with
  | Add -> add ctx ~span left right
  | Sub | Mul | Div | Rem -> arithmetic ctx op ~span ~left:(Ctx.infer ctx left) (right_of ctx right)
  | Pow -> power ctx left (right_of ctx right)
  | Eq | Not_eq | Lt | Le | Gt | Ge -> compare ctx ~span op left right
  | Matches ->
      Ctx.check ctx left (Ctx.string ctx);
      Ctx.check ctx right (Ty.Con (k.regex, [ Ctx.fresh ctx ]));
      Ctx.bool ctx
  | And | Or ->
      Ctx.check ctx left (Ctx.bool ctx);
      Ctx.check ctx right (Ctx.bool ctx);
      Ctx.bool ctx
  | Coalesce -> Options.coalesce ctx left right
  | Range_excl | Range_incl ->
      Ctx.check ctx left (Ctx.int ctx);
      Ctx.check ctx right (Ctx.int ctx);
      Known.con k.range
  | Pipe -> Calls.pipe ctx left right
