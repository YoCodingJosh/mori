(* Params: which parameters each function only borrows (D0096), before Rc.

   A function owns its parameters (D0094): each argument gives it a reference, which it
   drops after its last use. When a function only looks at a parameter, as a recursion that
   passes a list down and reads it does, both counts are wasted, and the caller can keep its
   reference through the call instead. Such a parameter is borrowed.

   A parameter is borrowed when its function never consumes it: never builds it into a
   value, returns it, passes it to a join point or to a parameter that is owned, or gives it
   to a closure or a primitive that consumes it. A self tail call may pass it on in the place
   of a borrowed parameter, as its caller still keeps it alive, and what a self tail call
   passes in a borrowed parameter's place must be such a parameter. A parameter that its
   function takes apart and then builds a block after stays owned too, so that Reuse can
   build in its memory, as Lean's borrow inference keeps a reset's variable owned. Every
   parameter starts borrowed, and those that break this become owned until none does.

   A function called through a closure owns its parameters, as `apply` passes them. A
   parameter Rep made plain, or a value never a block, is not counted, so it stays owned,
   which costs nothing. *)

open Mori_diag

(* For each function, by index, whether each parameter is still thought borrowed. *)
let start (p : Nir.program) =
  let modes = Hashtbl.create 64 in
  List.iter
    (fun (f : Nir.fn) ->
      let counted (v : Nir.var) =
        match Nir.rep_of p.reps v with Boxed -> true | Int | Float | Immediate -> false
      in
      Hashtbl.replace modes f.index
        (Array.of_list (List.map (fun v -> Option.is_none f.self && counted v) f.params)))
    p.fns;
  modes

(* Makes owned each parameter of [f] that [f] consumes, under the current [modes]; says
   whether any changed. *)
let check modes (f : Nir.fn) =
  let mine = Hashtbl.find modes f.index in
  let borrows fn i =
    match Hashtbl.find_opt modes fn with Some a -> i < Array.length a && a.(i) | None -> false
  in
  let changed = ref false in
  let own i =
    if mine.(i) then begin
      mine.(i) <- false;
      changed := true
    end
  in
  let position = Hashtbl.create 8 in
  List.iteri (fun i (v : Nir.var) -> Hashtbl.replace position v.id i) f.params;
  let consumed (v : Nir.var) = Option.iter own (Hashtbl.find_opt position v.id) in
  let borrowed_param (v : Nir.var) =
    match Hashtbl.find_opt position v.id with Some i -> mine.(i) | None -> false
  in
  let rec walk (b : Nir.body) =
    match b with
    | Let (_, e, rest) ->
        List.iter (fun v -> if Rc.consumed ~borrows e v > 0 then consumed v) (Nir.expr_vars e);
        (match e with
        | Proj { target; index = _; double = _; borrow = _ } ->
            if Reuse.builds rest then consumed target
        | Lit _ | Make _ | Update _ | Call _ | Apply _ | Closure _ | Fn_value _ | Prim _ | Global _
        | Captured _ | Vacate _ | Reset _ | Reuse _ ->
            ());
        walk rest
    | Join { handler; body; label = _; params = _ } ->
        walk handler;
        walk body
    | Jump { label = 0; args } ->
        List.iteri
          (fun i v -> if mine.(i) then (if not (borrowed_param v) then own i) else consumed v)
          args
    | Jump { args; label = _ } -> List.iter consumed args
    | If { then_; else_; cond = _ } ->
        walk then_;
        walk else_
    | Switch { cases; default; scrutinee = _ } ->
        List.iter (fun (_, b) -> walk b) cases;
        Option.iter walk default
    | Return x -> consumed x
    | Panic _ -> ()
    | Inc _ | Dec _ -> Ice.fail "Params.check: the body already counts references"
  in
  walk f.body;
  !changed

let program (p : Nir.program) =
  let modes = start p in
  let rec settle () =
    let changed = List.fold_left (fun changed f -> check modes f || changed) false p.fns in
    if changed then settle ()
  in
  settle ();
  {
    p with
    fns =
      List.map
        (fun (f : Nir.fn) -> { f with borrowed = Array.to_list (Hashtbl.find modes f.index) })
        p.fns;
  }
