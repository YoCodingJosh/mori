(* Vacate: an element changed and put back where it was is changed in place (D0128).

   `xs[i] = { ..xs[i], n: 1 }` reads an element, makes a changed copy of it and stores the
   copy over it. The list still holds the element as it is changed, so it is never the
   program's alone, and the change copies it: a whole row, for `grid[r][c] = v`. Yet the
   list is about to lose it. So this pass has the list give its slot up right before the
   change: a [Vacate], which checks at run time that nothing else holds the list, that the
   slot still holds that element, and that only the slot and the variable hold the element.
   Then the slot is left empty and the change is made in place. A record's field is the same.

   Between the vacating and the store, nothing may look at the container. That is so when
   both come in one straight run of code, the container is bound before the first, and
   nothing between them mentions it: what the store consumes nothing else holds, or the
   check fails. A crash between them ends the process that holds the container.

   A record held as its fields (D0135) is one variable's alone, so it always gives its field up.

   It runs after Rc, whose counts say when the element is changed for the last time, and
   before Borrow, which must not lend an element out of a list that gives it up. *)

(* Where the element [e] reads was, if it reads one. *)
let place (e : Nir.expr) : Nir.place option =
  match e with
  | Prim { prim; args = [ _; i ]; site = _ } when prim.name = "List.index" -> Some (Element i)
  | Proj { index; double = false; borrow = false; target = _ } -> Some (Field index)
  | Proj _ | Prim _ | Lit _ | Make _ | Update _ | Call _ | Apply _ | Closure _ | Fn_value _
  | Global _ | Captured _ | Vacate _ | Reset _ | Reuse _ ->
      None

let same_place (a : Nir.place) (b : Nir.place) =
  match (a, b) with
  | Element i, Element j -> i.id = j.id
  | Field i, Field j -> i = j
  | Element _, Field _ | Field _, Element _ -> false

(* Whether [e] takes [x] over to change it: in place, when nothing else holds it. *)
let changes (x : Nir.var) (e : Nir.expr) =
  match e with
  | Update { target; _ } -> target.id = x.id
  | Vacate { container; _ } -> container.id = x.id
  | Prim { prim; args = first :: _; site = _ } -> first.id = x.id && Prim_table.consumed prim 0
  | Prim _ | Lit _ | Make _ | Proj _ | Call _ | Apply _ | Closure _ | Fn_value _ | Global _
  | Captured _ | Reset _ | Reuse _ ->
      false

(* The container [e] stores into at [at], and the store into another one. *)
let store at (e : Nir.expr) : (Nir.var * (Nir.var -> Nir.expr)) option =
  match e with
  | Prim ({ prim; args = xs :: i :: rest; site = _ } as p)
    when prim.name = "List.set" && same_place at (Element i) ->
      Some (xs, fun xs -> Prim { p with args = xs :: i :: rest })
  | Update ({ target; index; double = false; value = _ } as u) when same_place at (Field index) ->
      Some (target, fun target -> Update { u with target })
  | Prim _ | Update _ | Lit _ | Make _ | Proj _ | Call _ | Apply _ | Closure _ | Fn_value _
  | Global _ | Captured _ | Vacate _ | Reset _ | Reuse _ ->
      None

(* The first store at [at] in [b]'s straight run into a container that was bound before [b]
   and that nothing before the store mentions: the container, and [b] storing into another.
   [met] holds the variables bound or mentioned so far. *)
let rec stored at met (b : Nir.body) : (Nir.var * (Nir.var -> Nir.body)) option =
  let past (vs : Nir.var list) =
    List.fold_left (fun s (v : Nir.var) -> Nir.Vars.add v.id s) met vs
  in
  let continue vs node rest =
    Option.map (fun (c, build) -> (c, fun c' -> node (build c'))) (stored at (past vs) rest)
  in
  match b with
  | Let (y, e, rest) -> (
      let once (c : Nir.var) =
        (not (Nir.Vars.mem c.id met))
        && List.length (List.filter (fun (v : Nir.var) -> v.id = c.id) (Nir.expr_vars e)) = 1
      in
      match store at e with
      | Some (c, build) when once c -> Some (c, fun c' -> Nir.Let (y, build c', rest))
      | Some _ | None -> continue (y :: Nir.expr_vars e) (fun r -> Nir.Let (y, e, r)) rest)
  | Inc (v, rest) -> continue [ v ] (fun r -> Nir.Inc (v, r)) rest
  | Dec (v, rest) -> continue [ v ] (fun r -> Nir.Dec (v, r)) rest
  | Join _ | Jump _ | If _ | Switch _ | Return _ | Panic _ -> None

(* [b], in which [x] holds the element read from [at], with its container giving it up before
   [x] is changed. *)
let rec vacated ~fresh at (x : Nir.var) (b : Nir.body) : Nir.body option =
  let continue node rest = Option.map node (vacated ~fresh at x rest) in
  match b with
  | Let (_, e, _) when changes x e ->
      Option.map
        (fun ((container : Nir.var), build) ->
          let emptied = fresh container in
          Nir.Let (emptied, Vacate { container; at; held = x }, build emptied))
        (stored at Nir.Vars.empty b)
  | Let (y, e, rest) -> continue (fun r -> Nir.Let (y, e, r)) rest
  | Inc (v, rest) -> continue (fun r -> Nir.Inc (v, r)) rest
  | Dec (v, _) when v.id = x.id -> None
  | Dec (v, rest) -> continue (fun r -> Nir.Dec (v, r)) rest
  | Join _ | Jump _ | If _ | Switch _ | Return _ | Panic _ -> None

let program (p : Nir.program) =
  let next = ref p.next_var and reps = ref p.reps in
  (* A variable for [container] once it has given its element up, held as it is. *)
  let fresh (container : Nir.var) =
    let id = !next in
    next := id + 1;
    Option.iter (fun r -> reps := Nir.Ints.add id r !reps) (Nir.Ints.find_opt container.id p.reps);
    { container with id }
  in
  let counted v = Nir.counted (Nir.rep_of p.reps v) in
  (* What follows a read is done first, so changing an element's own element makes the outer
     one vacated in turn: a [Vacate] changes its container. *)
  let rec body (b : Nir.body) : Nir.body =
    match b with
    | Let (x, e, rest) -> (
        let rest = body rest in
        match place e with
        | Some at when counted x -> Let (x, e, Option.value ~default:rest (vacated ~fresh at x rest))
        | Some _ | None -> Let (x, e, rest))
    | Inc (v, rest) -> Inc (v, body rest)
    | Dec (v, rest) -> Dec (v, body rest)
    | Join j -> Join { j with handler = body j.handler; body = body j.body }
    | If i -> If { i with then_ = body i.then_; else_ = body i.else_ }
    | Switch s ->
        Switch
          {
            s with
            cases = List.map (fun (t, b) -> (t, body b)) s.cases;
            default = Option.map body s.default;
          }
    | Jump _ | Return _ | Panic _ -> b
  in
  let fns = List.map (fun (f : Nir.fn) -> { f with body = body f.body }) p.fns in
  { p with fns; next_var = !next; reps = !reps }
