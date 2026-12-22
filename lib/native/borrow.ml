(* Borrowed reads, after Rc. Rc gives a value read out of a list or a block,
   `let y = xs[i]` or `let y = x.0`, a reference of its own, and drops it after its last
   use. When that drop comes later in the same straight run of code, and nothing in between
   consumes [y] or gives up the container, the container keeps [y] alive for as long as it
   is used, so the read need not count it, and the drop goes. Comparing two elements of a
   list, or adding one to a number, then costs no counting at all.

   When the container's own last use comes first, its drop moves down to where [y]'s was,
   unless something in between could update a list or a block in place, which a container
   held longer would make copy.

   A list that may hold plain numbers in place of values (D0126, D0131) has no value to lend, so
   a read of one is left as it is.

   A container may itself be a borrowed read, as `grid[r]` is in `grid[r][c]`. Then what it
   was read from must outlive [y] too, so the run must not give up any container on the
   way out. *)

open Mori_diag
module Ints = Map.Make (Int)

(* Whether [e] takes over a reference to [v]. *)
let consumes ~borrows (e : Nir.expr) (v : Nir.var) = Rc.consumed ~borrows e v > 0

(* Whether [e] can update a list or a block in place, which it may do only to one that nothing
   else holds. Joining strings grows its first piece in place (D0124), which at worst copies a
   string a container still holds. *)
let updates (e : Nir.expr) =
  match e with
  | Update _ | Vacate _ -> true
  | Prim { prim; _ } when prim.name = "String.concat" -> false
  | Prim { prim; args; _ } ->
      List.exists Fun.id (List.mapi (fun i _ -> Prim_table.consumed prim i) args)
  | Lit _ | Make _ | Proj _ | Call _ | Apply _ | Closure _ | Fn_value _ | Global _ | Captured _ ->
      false
  | Reset _ | Reuse _ -> Ice.fail "Borrow.updates: reuse comes after this pass"

(* [b] without the drop of [y] that ends its use, if that drop comes in [b]'s straight run
   and the run lets [y] borrow from [xs], whose own containers, if it was a borrowed read,
   are [outer]. Once [xs]'s own drop has been passed over, [moved] is set, and [xs] is
   dropped where [y] was. *)
let rec release ~borrows ~(y : Nir.var) ~(xs : Nir.var) ~outer ~moved (b : Nir.body) :
    Nir.body option =
  let continue node rest = Option.map node (release ~borrows ~y ~xs ~outer ~moved rest) in
  let held (v : Nir.var) = v.id = y.id || v.id = xs.id || List.mem v.id outer in
  match b with
  | Dec (v, rest) when v.id = y.id -> Some (if moved then Nir.Dec (xs, rest) else rest)
  | Dec (v, rest) when v.id = xs.id ->
      if moved then None else release ~borrows ~y ~xs ~outer ~moved:true rest
  | Dec (v, rest) -> if held v then None else continue (fun r -> Nir.Dec (v, r)) rest
  | Inc (v, rest) -> if held v then None else continue (fun r -> Nir.Inc (v, r)) rest
  | Let (z, e, rest) ->
      if
        List.exists (fun (v : Nir.var) -> held v && consumes ~borrows e v) (Nir.expr_vars e)
        || (moved && updates e)
      then None
      else continue (fun r -> Nir.Let (z, e, r)) rest
  | Join _ | Jump _ | If _ | Switch _ | Return _ | Panic _ -> None

(* The container [e] reads from, and the read without its count, if [e] is a read. *)
let read ~statics (e : Nir.expr) : (Nir.var * Nir.expr) option =
  match e with
  | Proj ({ target; borrow = false; _ } as p) -> Some (target, Proj { p with borrow = true })
  | Prim { prim; args = [ xs; i ]; site }
    when prim.name = "List.index" && not (Nir.maybe_raw (Nir.element_static statics xs)) ->
      Some (xs, Prim { prim = Prim_table.index_borrowed; args = [ xs; i ]; site })
  | Proj { borrow = true; _ }
  | Prim _ | Lit _ | Make _ | Update _ | Call _ | Apply _ | Closure _ | Fn_value _ | Global _
  | Captured _ | Vacate _ ->
      None
  | Reset _ | Reuse _ -> Ice.fail "Borrow.read: reuse comes after this pass"

(* [from] maps each variable this pass made a borrowed read to its container. *)
let rec body ~borrows ~statics from (b : Nir.body) : Nir.body =
  let body = body ~borrows ~statics in
  match b with
  | Let (y, e, rest) -> (
      match read ~statics e with
      | Some (xs, borrowed) -> (
          let rec containers id =
            match Ints.find_opt id from with
            | Some (c : Nir.var) -> c.id :: containers c.id
            | None -> []
          in
          match release ~borrows ~y ~xs ~outer:(containers xs.id) ~moved:false rest with
          | Some rest -> Let (y, borrowed, body (Ints.add y.id xs from) rest)
          | None -> Let (y, e, body from rest))
      | None -> Let (y, e, body from rest))
  | Join j -> Join { j with handler = body from j.handler; body = body from j.body }
  | If i -> If { i with then_ = body from i.then_; else_ = body from i.else_ }
  | Switch s ->
      Switch
        {
          s with
          cases = List.map (fun (t, b) -> (t, body from b)) s.cases;
          default = Option.map (body from) s.default;
        }
  | Inc (v, rest) -> Inc (v, body from rest)
  | Dec (v, rest) -> Dec (v, body from rest)
  | Jump _ | Return _ | Panic _ -> b

let program (p : Nir.program) =
  let borrows = Nir.borrows p in
  {
    p with
    fns =
      List.map
        (fun (f : Nir.fn) -> { f with body = body ~borrows ~statics:p.statics Ints.empty f.body })
        p.fns;
  }
