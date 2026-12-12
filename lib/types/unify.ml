(* Unification. Binding a variable lowers the levels of the variables in its new type to
   its own, so generalization never quantifies a variable that an outer `let` can still
   see. A variable made by an integer literal binds only to an integer type (D0031). The
   error type unifies with anything, so one mistake is reported once. *)

type failure =
  | Mismatch
  | Occurs  (** the variable appears in the type it would stand for *)
  | Not_integer  (** an integer literal where the type is not an integer type *)

let ( let* ) = Result.bind

(* Checks that [cell] does not occur in [t], lowering the levels of [t]'s variables to
   [level]. *)
let rec occurs cell level t =
  match Ty.repr t with
  | Ty.Var other when other == cell -> Error Occurs
  | Var ({ contents = Unbound u } as other) ->
      if u.level > level then other := Unbound { u with level };
      Ok ()
  | Var { contents = Link _ } -> Ok ()
  | Con (_, args) | Tuple args -> all_occur cell level args
  | Fn (params, result) ->
      let* () = all_occur cell level params in
      occurs cell level result
  | Param _ | Error -> Ok ()

and all_occur cell level = function
  | [] -> Ok ()
  | t :: rest ->
      let* () = occurs cell level t in
      all_occur cell level rest

(** The error type spreads into the variables of what it meets, so `Err(e)` matched against a value
    in error gives `e` the error type too, rather than a type nothing fixes. *)
let rec poison t =
  match Ty.repr t with
  | Ty.Var ({ contents = Unbound { literal = false; _ } } as cell) -> cell := Link Error
  (* An integer literal's type is still an integer, which D0031 settles later. *)
  | Var { contents = Unbound { literal = true; _ } } -> ()
  | Var { contents = Link _ } | Param _ | Error -> ()
  | Con (_, ts) | Tuple ts -> List.iter poison ts
  | Fn (ps, r) ->
      List.iter poison ps;
      poison r

let rec unify (k : Known.t) a b =
  match (Ty.repr a, Ty.repr b) with
  | Ty.Var x, Ty.Var y when x == y -> Ok ()
  | Var ({ contents = Unbound u } as cell), t | t, Var ({ contents = Unbound u } as cell) ->
      bind k cell u t
  | Var { contents = Link _ }, _ | _, Var { contents = Link _ } ->
      Mori_diag.Ice.fail "a linked variable survived repr"
  | Error, t | t, Error ->
      poison t;
      Ok ()
  | Con (d, args), Con (e, args') when d.id = e.id && List.length args = List.length args' ->
      unify_all k args args'
  | Tuple ts, Tuple ts' when List.length ts = List.length ts' -> unify_all k ts ts'
  | Fn (ps, r), Fn (ps', r') when List.length ps = List.length ps' ->
      let* () = unify_all k ps ps' in
      unify k r r'
  | Param p, Param q when p.pid = q.pid -> Ok ()
  | (Con _ | Tuple _ | Fn _ | Param _), (Con _ | Tuple _ | Fn _ | Param _) -> Error Mismatch

and unify_all k ts ts' =
  match (ts, ts') with
  | t :: rest, t' :: rest' ->
      let* () = unify k t t' in
      unify_all k rest rest'
  | [], [] -> Ok ()
  | _ :: _, [] | [], _ :: _ -> Error Mismatch

and bind k cell (u : Ty.unbound) t =
  match t with
  | Ty.Var ({ contents = Unbound v } as other) ->
      (* Two variables become one, which keeps the lower level and the literal mark. *)
      other := Unbound { v with level = min u.level v.level; literal = u.literal || v.literal };
      cell := Link t;
      Ok ()
  | Error ->
      cell := Link Error;
      Ok ()
  | Con _ | Tuple _ | Fn _ | Param _ | Var { contents = Link _ } ->
      let* () = occurs cell u.level t in
      let* () =
        if not u.literal then Ok ()
        else
          match t with
          | Con (d, []) when Known.is_integer k d -> Ok ()
          | Con _ | Tuple _ | Fn _ | Param _ | Var _ | Error -> Error Not_integer
      in
      cell := Link t;
      Ok ()
