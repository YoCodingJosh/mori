(* Reuse: Perceus's reuse and drop specialization (D0096), after counting and borrowing.

   A match takes a value apart by reading its fields, and Rc drops the value after the last
   read. When nothing else holds it, its memory can hold the next block the branch builds, so
   a function such as `map` builds its result in the cells of its argument. That drop becomes
   a reset, which keeps the memory as a token when the value is the program's alone, and the
   first block built on each path after it takes the token. A path that builds none frees the
   token where it starts.

   When the fields are read right before the drop, they are read without a count: a value
   nothing else holds hands its fields over, and only a shared one counts them. Taking apart
   a list that nothing shares then costs no counting, and freeing a cell does not ask what
   kind of block it is.

   A value held as its fields (D0135) has no block to keep: the drop only hands the fields
   over, and making one takes no memory.

   A block built to be stored over a list's element, as in `items[i] = Item { ... }`, takes the
   memory of the element it replaces, which the store would drop (D0134). *)

module Vars = Nir.Vars

type ctx = {
  mutable next : int;  (** the next variable's id *)
  reps : Nir.rep Nir.Ints.t;
  borrows : int -> int -> bool;  (** whether a function borrows its parameter at a position *)
}

let fresh ctx name =
  let id = ctx.next in
  ctx.next <- id + 1;
  { Nir.id; name }

let as_fields reps v =
  match Nir.rep_of reps v with
  | Fields _ -> true
  | Boxed | Int | Sized _ | Float | Immediate -> false

(* Whether some path through [b] builds a block with fields before it leaves [b]'s run. *)
let rec builds reps (b : Nir.body) =
  match b with
  | Let (x, Make { args = _ :: _; shape = _ }, _) when not (as_fields reps x) -> true
  | Let (_, _, rest) | Inc (_, rest) | Dec (_, rest) -> builds reps rest
  | If { then_; else_; cond = _ } -> builds reps then_ || builds reps else_
  | Switch { cases; default; scrutinee = _ } ->
      List.exists (fun (_, b) -> builds reps b) cases
      || Option.fold ~none:false ~some:(builds reps) default
  | Join _ | Jump _ | Return _ | Panic _ -> false

(* [b] with the first block built on each path made in [token]'s memory, and the token freed
   at the start of each path that builds none. *)
let rec place reps token (b : Nir.body) : Nir.body =
  let place = place reps in
  if not (builds reps b) then Dec (token, b)
  else
    match b with
    | Let (y, Make { shape; args = _ :: _ as args }, rest) when not (as_fields reps y) ->
        Let (y, Reuse { token; shape; args }, rest)
    | Let (y, e, rest) -> Let (y, e, place token rest)
    | Inc (v, rest) -> Inc (v, place token rest)
    | Dec (v, rest) -> Dec (v, place token rest)
    | If { cond; then_; else_ } -> If { cond; then_ = place token then_; else_ = place token else_ }
    | Switch { scrutinee; cases; default } ->
        Switch
          {
            scrutinee;
            cases = List.map (fun (t, b) -> (t, place token b)) cases;
            default = Option.map (place token) default;
          }
    | Join _ | Jump _ | Return _ | Panic _ -> Dec (token, b)

let counted ctx v = Nir.counted (Nir.rep_of ctx.reps v)

(* A body's straight run, one step at a time, before the branch or jump that ends it. *)
type step = Let of Nir.var * Nir.expr | Inc of Nir.var | Dec of Nir.var

let rec run acc (b : Nir.body) =
  match b with
  | Let (x, e, rest) -> run (Let (x, e) :: acc) rest
  | Inc (x, rest) -> run (Inc x :: acc) rest
  | Dec (x, rest) -> run (Dec x :: acc) rest
  | Join _ | Jump _ | If _ | Switch _ | Return _ | Panic _ -> (Array.of_list (List.rev acc), b)

(* Walk backwards once, remembering the next step that counts or consumes each variable.
   A field can borrow until the target's reset if both are only looked at until then.
   Each slot of a unique block hands over just one reference, so earlier reads of that
   slot keep their own counts. Only the first 64 slots fit the runtime's mask. *)
let fuse ctx taken (steps : step array) =
  let resets = Hashtbl.create 4 and next = Hashtbl.create 8 in
  let next_use (v : Nir.var) = Option.value ~default:max_int (Hashtbl.find_opt next v.id) in
  for i = Array.length steps - 1 downto 0 do
    let count (v : Nir.var) = Hashtbl.replace next v.id i in
    match steps.(i) with
    | Dec x ->
        if Vars.mem x.id taken then Hashtbl.add resets i [];
        count x
    | Inc x -> count x
    | Let (f, Proj ({ target; index; borrow = false; _ } as p)) when index < 64 && counted ctx f
      -> (
        let j = next_use target in
        match Hashtbl.find_opt resets j with
        | Some reads when next_use f > j && not (List.mem_assoc index reads) ->
            steps.(i) <- Let (f, Proj { p with borrow = true });
            Hashtbl.replace resets j ((index, f) :: reads)
        | Some _ | None -> ())
    | Let (_, e) ->
        if Hashtbl.length resets > 0 then begin
          let uses = Rc.consumed ~borrows:ctx.borrows e in
          List.iter (fun v -> if uses v > 0 then count v) (Nir.expr_vars e)
        end
  done;
  resets

(* [b] with each drop of a block taken apart on its path made a reset, whose token the next
   block built takes. [taken] holds the blocks a field has been read from. *)
let rec body ctx ~taken (b : Nir.body) : Nir.body =
  let steps, ending = run [] b in
  let taken =
    Array.fold_left
      (fun taken (s : step) ->
        match s with
        | Let (_, Proj { target; _ }) -> Vars.add target.id taken
        | Let _ | Inc _ | Dec _ -> taken)
      taken steps
  in
  let resets = fuse ctx taken steps in
  let ending : Nir.body =
    match ending with
    | Join { label; params; handler; body = first } ->
        Join { label; params; handler = body ctx ~taken handler; body = body ctx ~taken first }
    | If { cond; then_; else_ } ->
        If { cond; then_ = body ctx ~taken then_; else_ = body ctx ~taken else_ }
    | Switch { scrutinee; cases; default } ->
        Switch
          {
            scrutinee;
            cases = List.map (fun (t, b) -> (t, body ctx ~taken b)) cases;
            default = Option.map (body ctx ~taken) default;
          }
    | Let _ | Inc _ | Dec _ | Jump _ | Return _ | Panic _ -> ending
  in
  (* Rebuilt from the end, so each reset's token is placed in what follows it. *)
  let rebuilt = ref ending in
  for i = Array.length steps - 1 downto 0 do
    rebuilt :=
      match steps.(i) with
      | Dec x when Hashtbl.mem resets i ->
          let read = Hashtbl.find resets i in
          let token = fresh ctx "token" in
          let after =
            if as_fields ctx.reps x then Nir.Dec (token, !rebuilt)
            else place ctx.reps token !rebuilt
          in
          Nir.Let (token, Reset { target = x; read }, after)
      | Let (x, e) -> Nir.Let (x, e, !rebuilt)
      | Inc x -> Nir.Inc (x, !rebuilt)
      | Dec x -> Nir.Dec (x, !rebuilt)
  done;
  !rebuilt

(* [b] with each block built right before it is stored in a list made in the memory of the
   element there. By then everything the new block needs from the old one has been read out. *)
let rec over_element ctx (b : Nir.body) : Nir.body =
  let recur = over_element ctx in
  match b with
  | Let
      ( x,
        Make { shape; args = _ :: _ as args },
        (Let (_, Prim { prim = { name = "List.set"; _ }; args = [ xs; i; stored ]; _ }, _) as rest)
      )
    when stored.id = x.id && not (as_fields ctx.reps x) ->
      let token = fresh ctx "room" in
      let room = Nir.Prim { prim = Prim_table.take_room; args = [ xs; i ]; site = None } in
      Let (token, room, Let (x, Reuse { token; shape; args }, recur rest))
  | Let (x, e, rest) -> Let (x, e, recur rest)
  | Inc (x, rest) -> Inc (x, recur rest)
  | Dec (x, rest) -> Dec (x, recur rest)
  | Join j -> Join { j with handler = recur j.handler; body = recur j.body }
  | If i -> If { i with then_ = recur i.then_; else_ = recur i.else_ }
  | Switch s ->
      Switch
        {
          s with
          cases = List.map (fun (t, b) -> (t, recur b)) s.cases;
          default = Option.map recur s.default;
        }
  | Jump _ | Return _ | Panic _ -> b

let program (p : Nir.program) =
  let ctx = { next = p.next_var; reps = p.reps; borrows = Nir.borrows p } in
  let fns =
    List.map
      (fun (f : Nir.fn) -> { f with body = over_element ctx (body ctx ~taken:Vars.empty f.body) })
      p.fns
  in
  { p with fns; next_var = ctx.next }
