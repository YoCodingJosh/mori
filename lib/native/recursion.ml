(* A small pure recursion on an Int can run without maintaining a crash trace
   for inputs where no call can fail. Keep the checked body for every other
   input. In particular the fast copy must never skip a scheduler tick.

   Bound the return value for inputs 0 through n by induction. Each call
   must have an argument in [0,n), so the previous bound covers its result
   and at most n more frames are needed. We never need the answers to the
   recursive calls. Check every intermediate, including unused results. *)

type expr = Literal of int64 | Binary of string * Nir.var * Nir.var | Self of Nir.var

type body =
  | Let of Nir.var * expr * body
  | If_equal of Nir.var * int64 * body * body
  | Return of Nir.var

type plan = { param : Nir.var; body : body; limit : int }

exception Unsupported

(* Limit code growth, including after inlining one level of self calls. *)
let candidate ~reps (f : Nir.fn) =
  let nodes = ref 0 and calls = ref 0 in
  let int v = Nir.rep_of reps v = Nir.Int in
  let expr x (e : Nir.expr) =
    match e with
    | Lit (Int n) when int x -> Literal n
    | Call { fn; args = [ arg ]; site = Some _ } when fn = f.index && int arg && int x ->
        incr calls;
        Self arg
    | Prim { prim; args = [ a; b ]; _ } when int a && int b -> (
        match prim.name with
        | ("+" | "-" | "*") as op when int x -> Binary (op, a, b)
        | op when List.mem op Rep.orderings && Nir.rep_of reps x = Nir.Immediate -> Binary (op, a, b)
        | _ -> raise Unsupported)
    | Lit _ | Call _ | Prim _ | Make _ | Proj _ | Update _ | Apply _ | Closure _ | Fn_value _
    | Global _ | Captured _ | Vacate _ | Reset _ | Reuse _ ->
        raise Unsupported
  in
  let rec lower (b : Nir.body) =
    incr nodes;
    if !nodes > 32 then raise Unsupported;
    match b with
    | Let (x, e, rest) -> Let (x, expr x e, lower rest)
    | If { cond; then_; else_ } when Nir.rep_of reps cond = Nir.Immediate ->
        (* Comparisons in this copy produce C's zero or one. *)
        If_equal (cond, 1L, lower then_, lower else_)
    | Switch { scrutinee; cases; default = Some default } when int scrutinee ->
        let rec arms = function
          | [] -> lower default
          | (Nir.Lit (Int n), arm) :: rest ->
              let yes = lower arm in
              If_equal (scrutinee, n, yes, arms rest)
          | _ -> raise Unsupported
        in
        arms cases
    | Return v when int v -> Return v
    | Return _ | If _ | Switch _ | Join _ | Jump _ | Panic _ | Inc _ | Dec _ -> raise Unsupported
  in
  match f.params with
  | [ param ] when f.self = None && int param && f.returns = Nir.Int ->
      let body = lower f.body in
      if !calls = 0 || !calls > 3 then raise Unsupported;
      (param, body)
  | _ -> raise Unsupported

(* Magnitude m stands for any Int from -m to m. Only branch on an exact
   value. A wider interval or an unknown branch ends the safe prefix. *)
type value = Exact of Z.t | Magnitude of Z.t

let magnitude = function Exact x -> Z.abs x | Magnitude m -> m
let exact = function Exact x -> x | Magnitude _ -> raise Unsupported

let binary op a b =
  let compare test = Exact (if test (exact a) (exact b) then Z.one else Z.zero) in
  match (op, a, b) with
  | "+", Exact x, Exact y -> Exact (Z.add x y)
  | "-", Exact x, Exact y -> Exact (Z.sub x y)
  | "*", Exact x, Exact y -> Exact (Z.mul x y)
  | ("+" | "-"), _, _ -> Magnitude (Z.add (magnitude a) (magnitude b))
  | "*", _, _ -> Magnitude (Z.mul (magnitude a) (magnitude b))
  | "==", _, _ -> compare Z.equal
  | "!=", _, _ -> compare (fun x y -> not (Z.equal x y))
  | "<", _, _ -> compare Z.lt
  | "<=", _, _ -> compare Z.leq
  | ">", _, _ -> compare Z.gt
  | ">=", _, _ -> compare Z.geq
  | _ -> raise Unsupported

let plan ~reps f =
  try
    let param, body = candidate ~reps f in
    let rec check n bound env b =
      let get (v : Nir.var) = Nir.Ints.find v.id env in
      match b with
      | Let (x, e, rest) ->
          let value =
            match e with
            | Literal i -> Exact (Z.of_int64 i)
            | Binary (op, a, b) -> binary op (get a) (get b)
            | Self v ->
                let arg = exact (get v) in
                if Z.sign arg < 0 || Z.geq arg n then raise Unsupported;
                Magnitude bound
          in
          let (Exact z | Magnitude z) = value in
          if not (Z.fits_int64 z) then raise Unsupported;
          check n bound (Nir.Ints.add x.id value env) rest
      | If_equal (cond, value, yes, no) ->
          check n bound env (if Z.equal (exact (get cond)) (Z.of_int64 value) then yes else no)
      | Return v -> magnitude (get v)
    in
    (* A fixed budget bounds compilation time even for nonterminating code. *)
    let rec prefix i bound =
      if i = 64 then i - 1
      else
        let n = Z.of_int i in
        match check n bound (Nir.Ints.singleton param.id (Exact n)) body with
        | result -> prefix (i + 1) (Z.max bound result)
        | exception Unsupported -> i - 1
    in
    let limit = prefix 0 Z.zero in
    if limit < 2 then None else Some { param; body; limit }
  with Unsupported -> None
