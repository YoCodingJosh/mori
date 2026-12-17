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
   kind of block it is. *)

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

(* Whether some path through [b] builds a block with fields before it leaves [b]'s run. *)
let rec builds (b : Nir.body) =
  match b with
  | Let (_, Make { args = _ :: _; shape = _ }, _) -> true
  | Let (_, _, rest) | Inc (_, rest) | Dec (_, rest) -> builds rest
  | If { then_; else_; cond = _ } -> builds then_ || builds else_
  | Switch { cases; default; scrutinee = _ } ->
      List.exists (fun (_, b) -> builds b) cases || Option.fold ~none:false ~some:builds default
  | Join _ | Jump _ | Return _ | Panic _ -> false

(* [b] with the first block built on each path made in [token]'s memory, and the token freed
   at the start of each path that builds none. *)
let rec place token (b : Nir.body) : Nir.body =
  if not (builds b) then Dec (token, b)
  else
    match b with
    | Let (y, Make { shape; args = _ :: _ as args }, rest) ->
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

let counted ctx (v : Nir.var) =
  match Nir.rep_of ctx.reps v with Boxed -> true | Int | Immediate -> false

(* A body's straight run, one step at a time, before the branch or jump that ends it. *)
type step = Let of Nir.var * Nir.expr | Inc of Nir.var | Dec of Nir.var

let rec run acc (b : Nir.body) =
  match b with
  | Let (x, e, rest) -> run (Let (x, e) :: acc) rest
  | Inc (x, rest) -> run (Inc x :: acc) rest
  | Dec (x, rest) -> run (Dec x :: acc) rest
  | Join _ | Jump _ | If _ | Switch _ | Return _ | Panic _ -> (Array.of_list (List.rev acc), b)

(* Whether [step] uses [v] only by looking at it, as a read from it or a primitive that
   borrows it does. *)
let only_looks ctx (v : Nir.var) (step : step) =
  match step with
  | Let (_, e) ->
      (not (List.exists (fun (u : Nir.var) -> u.id = v.id) (Nir.expr_vars e)))
      || Rc.consumed ~borrows:ctx.borrows e v = 0
  | Inc u | Dec u -> u.id <> v.id

(* For the drop of [x] at [j] in [steps], the counted reads of [x]'s fields earlier in the run
   that can go without their count: each variable is only looked at until the drop, so [x]
   keeps its field alive till then, and [x] is only looked at too. A field past 63 does not fit
   the runtime's mask. *)
let fusable ctx steps (x : Nir.var) j =
  let between i = Array.to_list (Array.sub steps (i + 1) (j - i - 1)) in
  List.concat
    (List.mapi
       (fun i (step : step) ->
         match step with
         | Let (f, Proj { target; index; borrow = false })
           when target.id = x.id && index < 64 && counted ctx f
                && List.for_all (fun s -> only_looks ctx f s && only_looks ctx x s) (between i) ->
             [ (i, (index, f)) ]
         | Let _ | Inc _ | Dec _ -> [])
       (Array.to_list (Array.sub steps 0 j)))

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
  (* Each drop of a taken block, with the reads it takes over. *)
  let resets = Hashtbl.create 4 and uncounted = Hashtbl.create 4 in
  Array.iteri
    (fun j (s : step) ->
      match s with
      | Dec x when Vars.mem x.id taken ->
          let reads = fusable ctx steps x j in
          List.iter (fun (i, _) -> Hashtbl.replace uncounted i ()) reads;
          Hashtbl.replace resets j (x, List.map snd reads)
      | Let _ | Inc _ | Dec _ -> ())
    steps;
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
          let _, read = Hashtbl.find resets i in
          let token = fresh ctx "token" in
          Nir.Let (token, Reset { target = x; read }, place token !rebuilt)
      | Let (f, Proj { target; index; borrow = false }) when Hashtbl.mem uncounted i ->
          Nir.Let (f, Proj { target; index; borrow = true }, !rebuilt)
      | Let (x, e) -> Nir.Let (x, e, !rebuilt)
      | Inc x -> Nir.Inc (x, !rebuilt)
      | Dec x -> Nir.Dec (x, !rebuilt)
  done;
  !rebuilt

let program (p : Nir.program) =
  let ctx = { next = p.next_var; reps = p.reps; borrows = Nir.borrows p } in
  let fns =
    List.map (fun (f : Nir.fn) -> { f with body = body ctx ~taken:Vars.empty f.body }) p.fns
  in
  { p with fns; next_var = ctx.next }
