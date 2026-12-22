(* Simplify: two small rewrites after Rep, before Rc counts anything.

   `min` and `max` of two Ints or two Floats take no dictionary. `Ord` has no methods, so the ordering is
   the built-in one whatever the dictionary, and Emit writes these two inline.

   A variable nothing uses, bound to an expression without effects, is not bound at all, so
   no value is built only to be dropped, and no dictionary is read that nothing asks. Reading
   a global has no effect when its initializer only builds values, as a protocol dictionary's
   does. A constant's initializer might crash, so a constant is still read where the program
   reads it. A join point's parameter that its handler never reads goes too, with what each
   jump passes it, as the `()` an `if` statement gives does. So does a case for a constructor
   that a value held as its fields never has (Rep), and a join point nothing jumps to. Last,
   the functions and globals the program no longer reaches go, as a dictionary nothing reads
   does. *)

open Mori_diag
module Vars = Nir.Vars

(* The globals whose initializers only build values, by index. A global whose initializer
   reads itself, which would never finish, is not one of them. *)
let builders (p : Nir.program) =
  let fns = Hashtbl.create 64 in
  List.iter (fun (f : Nir.fn) -> Hashtbl.replace fns f.index f) p.fns;
  let memo = Hashtbl.create 16 in
  let rec global visiting g =
    match Hashtbl.find_opt memo g with
    | Some answer -> answer
    | None ->
        let answer =
          (not (List.mem g visiting))
          &&
          match List.find_opt (fun (x : Nir.global) -> x.gindex = g) p.globals with
          | Some x -> builds (g :: visiting) (Hashtbl.find fns x.init).body
          | None -> Ice.fail "Simplify.builders: global g%d is not defined" g
        in
        Hashtbl.replace memo g answer;
        answer
  and builds visiting (b : Nir.body) =
    match b with
    | Let (_, e, rest) -> builder visiting e && builds visiting rest
    | Return _ -> true
    | Join _ | Jump _ | If _ | Switch _ | Panic _ | Inc _ | Dec _ -> false
  and builder visiting (e : Nir.expr) =
    match e with
    | Lit _ | Make _ | Closure _ | Fn_value _ -> true
    | Global g -> global visiting g
    | Proj _ | Update _ | Call _ | Apply _ | Prim _ | Captured _ -> false
    | Vacate _ | Reset _ | Reuse _ -> Ice.fail "Simplify.builders: reuse comes after this pass"
  in
  global []

(* Whether [e] can be left out when nothing uses its value. *)
let without_effect ~builder (e : Nir.expr) =
  match e with
  | Lit _ | Make _ | Proj _ | Update _ | Closure _ | Fn_value _ | Captured _ -> true
  | Global g -> builder g
  | Prim { prim; args = _; site = _ } ->
      List.memq prim Prim_table.[ int_min; int_max; float_min; float_max; sized_min; sized_max ]
  | Call _ | Apply _ -> false
  | Vacate _ | Reset _ | Reuse _ -> Ice.fail "Simplify.without_effect: reuse comes after this pass"

(* [e] with `min` and `max` of plain numbers made dictionary-free. *)
let rewrite reps x (e : Nir.expr) : Nir.expr =
  match (e, Nir.rep_of reps x) with
  | Prim { prim; args = [ _dictionary; a; b ]; site }, Int when prim.name = "min(_:_:)" ->
      Prim { prim = Prim_table.int_min; args = [ a; b ]; site }
  | Prim { prim; args = [ _dictionary; a; b ]; site }, Int when prim.name = "max(_:_:)" ->
      Prim { prim = Prim_table.int_max; args = [ a; b ]; site }
  | Prim { prim; args = [ _dictionary; a; b ]; site }, Float when prim.name = "min(_:_:)" ->
      Prim { prim = Prim_table.float_min; args = [ a; b ]; site }
  | Prim { prim; args = [ _dictionary; a; b ]; site }, Float when prim.name = "max(_:_:)" ->
      Prim { prim = Prim_table.float_max; args = [ a; b ]; site }
  | Prim { prim; args = [ _dictionary; a; b ]; site }, Sized _ when prim.name = "min(_:_:)" ->
      Prim { prim = Prim_table.sized_min; args = [ a; b ]; site }
  | Prim { prim; args = [ _dictionary; a; b ]; site }, Sized _ when prim.name = "max(_:_:)" ->
      Prim { prim = Prim_table.sized_max; args = [ a; b ]; site }
  | ( ( Lit _ | Make _ | Proj _ | Update _ | Call _ | Apply _ | Closure _ | Fn_value _ | Prim _
      | Global _ | Captured _ ),
      (Boxed | Int | Sized _ | Float | Immediate | Fields _) ) ->
      e
  | (Vacate _ | Reset _ | Reuse _), (Boxed | Int | Sized _ | Float | Immediate | Fields _) ->
      Ice.fail "Simplify.rewrite: reuse comes after this pass"

let ids vs = Vars.of_list (List.map (fun (v : Nir.var) -> v.id) vs)

(* What a switch on [scrutinee] can reach: only one branch, or one of several. A value held as its
   fields has one of the forms Rep found for it. *)
type reached = Only of Nir.body | Among of (Nir.test * Nir.body) list * Nir.body option

let reached reps scrutinee cases default =
  match Nir.rep_of reps scrutinee with
  | Boxed | Int | Sized _ | Float | Immediate -> Among (cases, default)
  | Fields forms -> (
      let shapes = List.map (fun (f : Nir.form) -> f.shape) forms in
      match (Nir.reachable ~shapes cases default, forms) with
      | ([ (_, b) ], None), [ _ ] | ([], Some b), _ -> Only b
      | (cases, default), _ -> Among (cases, default))

(* What [body] gathers: which parameters of each join point its handler reads, for the join points
   with one it does not, and the labels jumped to. *)
type found = { unread : (int, bool list) Hashtbl.t; jumped : (int, unit) Hashtbl.t }

(* [b] simplified, and the variables it uses that it does not bind. *)
let rec body ~reps ~builder ~found (b : Nir.body) : Nir.body * Vars.t =
  let recur = body ~reps ~builder ~found in
  match b with
  | Let (x, e, rest) ->
      let rest, used = recur rest in
      let e = rewrite reps x e in
      if (not (Vars.mem x.id used)) && without_effect ~builder e then (rest, used)
      else (Let (x, e, rest), Vars.union (Vars.remove x.id used) (ids (Nir.expr_vars e)))
  | Join { label; params; handler; body = first } ->
      let first, in_first = recur first in
      if not (Hashtbl.mem found.jumped label) then (first, in_first)
      else begin
        let handler, in_handler = recur handler in
        let reads = List.map (fun (p : Nir.var) -> Vars.mem p.id in_handler) params in
        if List.mem false reads then Hashtbl.replace found.unread label reads;
        ( Join { label; params; handler; body = first },
          Vars.union (Vars.diff in_handler (ids params)) in_first )
      end
  | Jump { label; args } ->
      Hashtbl.replace found.jumped label ();
      (b, ids args)
  | If { cond; then_; else_ } ->
      let then_, in_then = recur then_ in
      let else_, in_else = recur else_ in
      (If { cond; then_; else_ }, Vars.add cond.id (Vars.union in_then in_else))
  | Switch { scrutinee; cases; default } -> (
      match reached reps scrutinee cases default with
      | Only b -> recur b
      | Among (cases, default) ->
          let cases = List.map (fun (t, b) -> (t, recur b)) cases in
          let default = Option.map recur default in
          let used =
            List.fold_left
              (fun acc (_, (_, u)) -> Vars.union acc u)
              (match default with Some (_, u) -> u | None -> Vars.empty)
              cases
          in
          ( Switch
              {
                scrutinee;
                cases = List.map (fun (t, (b, _)) -> (t, b)) cases;
                default = Option.map fst default;
              },
            Vars.add scrutinee.id used ))
  | Return x -> (b, Vars.singleton x.id)
  | Panic { message; site = _ } -> (b, Vars.singleton message.id)
  | Inc _ | Dec _ -> Ice.fail "Simplify.body: the body already counts references"

(* [b] without the join point parameters [unread] says are not read, nor the arguments jumps
   pass them. *)
let rec prune unread (b : Nir.body) : Nir.body =
  let recur = prune unread in
  let read label xs =
    match Hashtbl.find_opt unread label with
    | Some reads ->
        List.filter_map (fun (r, x) -> if r then Some x else None) (List.combine reads xs)
    | None -> xs
  in
  match b with
  | Let (x, e, rest) -> Let (x, e, recur rest)
  | Join { label; params; handler; body = first } ->
      Join { label; params = read label params; handler = recur handler; body = recur first }
  | Jump { label; args } -> Jump { label; args = read label args }
  | If { cond; then_; else_ } -> If { cond; then_ = recur then_; else_ = recur else_ }
  | Switch { scrutinee; cases; default } ->
      Switch
        {
          scrutinee;
          cases = List.map (fun (t, b) -> (t, recur b)) cases;
          default = Option.map recur default;
        }
  | Return _ | Panic _ -> b
  | Inc _ | Dec _ -> Ice.fail "Simplify.prune: the body already counts references"

(* Simplifies [b] until no parameter is left unread: dropping one can leave the value a jump
   passed it unused. Each round drops a parameter, so this ends. *)
let rec settle ~reps ~builder b =
  let found = { unread = Hashtbl.create 8; jumped = Hashtbl.create 8 } in
  let b, _ = body ~reps ~builder ~found b in
  if Hashtbl.length found.unread = 0 then b else settle ~reps ~builder (prune found.unread b)

(* The functions and globals [p] uses from its entry on, by index. *)
let used (p : Nir.program) =
  let fns = Hashtbl.create 64 in
  List.iter (fun (f : Nir.fn) -> Hashtbl.replace fns f.index f) p.fns;
  let inits = Hashtbl.create 16 in
  List.iter (fun (g : Nir.global) -> Hashtbl.replace inits g.gindex g.init) p.globals;
  let seen_fns = Hashtbl.create 64 and seen_globals = Hashtbl.create 16 in
  let rec fn index =
    if not (Hashtbl.mem seen_fns index) then begin
      Hashtbl.replace seen_fns index ();
      body (Hashtbl.find fns index).Nir.body
    end
  and expr (e : Nir.expr) =
    match e with
    | Call { fn = f; _ } | Closure { fn = f; captured = _ } | Fn_value f -> fn f
    | Global g ->
        Hashtbl.replace seen_globals g ();
        fn (Hashtbl.find inits g)
    | Lit _ | Make _ | Proj _ | Update _ | Apply _ | Prim _ | Captured _ -> ()
    | Vacate _ | Reset _ | Reuse _ -> Ice.fail "Simplify.used: reuse comes after this pass"
  and body (b : Nir.body) =
    match b with
    | Let (_, e, rest) ->
        expr e;
        body rest
    | Join { handler; body = first; label = _; params = _ } ->
        body handler;
        body first
    | If { then_; else_; cond = _ } ->
        body then_;
        body else_
    | Switch { cases; default; scrutinee = _ } ->
        List.iter (fun (_, b) -> body b) cases;
        Option.iter body default
    | Inc (_, rest) | Dec (_, rest) -> body rest
    | Jump _ | Return _ | Panic _ -> ()
  in
  fn p.entry;
  (Hashtbl.mem seen_fns, Hashtbl.mem seen_globals)

let program (p : Nir.program) =
  let builder = builders p in
  let fn (f : Nir.fn) = { f with body = settle ~reps:p.reps ~builder f.body } in
  let p = { p with fns = List.map fn p.fns } in
  let fn_used, global_used = used p in
  {
    p with
    fns = List.filter (fun (f : Nir.fn) -> fn_used f.index) p.fns;
    globals = List.filter (fun (g : Nir.global) -> global_used g.gindex) p.globals;
  }
