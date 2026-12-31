(* A counted loop repeatedly visiting the same prefix of a list of Int
   records. The only access in a visit is to borrow xs[i] and replace it
   with a record computed from its fields and plain numbers. Keep the
   records as structs for those passes. The order of operations, including
   overflow checks, is unchanged. The ordinary setter writes them back,
   so aliases of either the list or an element keep their original values. *)

open Nir

type op =
  | Read of var * int
  | Compute of var * expr
  | Branch of var * op list * op list
  | Bind of (var * var) list
  | Store of var

type plan = {
  counter : var;
  last : var;
  xs : var;
  length : var;
  prepare : (var * expr) option;
  index : var;
  form : form;
  update : op list;
  site : string option;
  exit : body;
}

let ( let* ) = Option.bind
let same reps xs ys = List.map (rep_of reps) xs = List.map (rep_of reps) ys

(* The carried values leave in the same order, with no conversions. *)
let counted reps label i state = function
  | Join { params; handler = Let (_, _, If { then_ = Jump { args; _ }; _ }); _ } as loop
    when args = params && same reps params state ->
      Counted_loop.find label i loop
  | _ -> None

(* Only pure operations over plain scalars, including checked arithmetic. *)
let simple reps item x (e : expr) =
  let int x = rep_of reps x = Int in
  let compute = Some (Compute (x, e)) in
  match e with
  | Lit (Int _) when int x -> compute
  | Prim { prim; args; _ }
    when List.mem prim.name [ "+"; "-"; "*"; "/"; "%"; "neg"; "<"; ">"; "<="; ">="; "=="; "!=" ]
         && List.for_all int args
         && (int x || rep_of reps x = Immediate) ->
      compute
  | Proj { target; index; double = false; _ } when target = item && int x -> Some (Read (x, index))
  | _ -> None

let update reps index next state item xs body =
  let* position = List.find_index (( = ) xs) state in
  let count = List.length state in
  let scalar x = rep_of reps x = Int || rep_of reps x = Immediate in
  (* Each branch forwards every carried value unchanged, followed only by
     fresh scalar locals. Its targets are fresh parameters, so these
     assignments cannot overwrite another argument to the same jump. *)
  let rec branch state label params = function
    | Let (x, e, rest) ->
        let* op = simple reps item x e in
        let* tail = branch state label params rest in
        Some (op :: tail)
    | Jump j
      when j.label = label
           && List.take count j.args = state
           && same reps j.args params
           && List.for_all scalar (List.drop count j.args) ->
        Some [ Bind (List.combine params j.args) ]
    | _ -> None
  in
  let rec scan state acc = function
    | Join { body = If { cond; then_; else_ }; label; params; handler }
      when rep_of reps cond = Immediate ->
        let* yes = branch state label params then_ in
        let* no = branch state label params else_ in
        scan (List.take count params) (Branch (cond, yes, no) :: acc) handler
    | Let
        ( made,
          (Make { shape = Record []; args } as make),
          Let (out, Prim { prim; args = [ list; k; value ]; site }, Jump j) )
      when prim.name = "List.set"
           && List.nth_opt state position = Some list
           && k = index && value = made && j.label = next
           && j.args = List.map (fun p -> if p = list then out else p) state
           && List.for_all (fun v -> rep_of reps v = Int) args -> (
        match rep_of reps made with
        | Fields [ ({ shape = Record []; held } as form) ]
          when held <> [] && List.for_all (( = ) Int) held ->
            Some (form, site, List.rev_append acc [ Compute (made, make); Store made ])
        | _ -> None)
    | Let (x, e, rest) ->
        let* op = simple reps item x e in
        scan state (op :: acc) rest
    | _ -> None
  in
  scan state [] body

(* Lower's 0..<n test, with the same n on every pass. A literal or the
   list's own length can also be computed just before that test. *)
let range reps params outer next = function
  | Join { label; params = passed; handler = Jump done_jump; body = Let (zero, Lit (Int 0L), rest) }
    when done_jump.label = next && done_jump.args = passed && same reps outer passed -> (
      let prepare, rest =
        match rest with
        | Let (n, (Lit (Int _) as e), rest)
        | Let (n, (Prim { prim = { name = "List.length()"; _ }; args = [ _ ]; _ } as e), rest) ->
            (Some (n, e), rest)
        | _ -> (None, rest)
      in
      match rest with
      | Let (empty, Prim { prim; args = [ z; n ]; _ }, If { cond; then_ = Jump skip; else_ = body })
        when prim.name = ">=" && z = zero && cond = empty && skip.label = label && skip.args = outer
             && rep_of reps n = Int
             && n <> zero
             && (not (List.mem n params))
             && Option.fold ~none:true ~some:(fun (x, _) -> x = n) prepare ->
          Some (n, prepare, label, zero, empty, body)
      | _ -> None)
  | _ -> None

let find ~mentions reps label params handler =
  let int x = rep_of reps x = Int in
  let* counter, outer = match params with i :: vs when int i -> Some (i, vs) | _ -> None in
  let* next, _, last, exit, body = counted reps label counter outer handler in
  let* length, prepare, done_, zero, empty, body = range reps params outer next body in
  let* finish, index, state, loop =
    match body with
    | Let
        ( one,
          Lit (Int 1L),
          Let
            ( limit,
              Prim { prim; args = [ m; u ]; _ },
              Join { label = inner; params = index :: state; body = Jump start; handler = loop } )
        )
      when prim.name = "-" && m = length && u = one && start.label = inner
           && start.args = zero :: outer
           && int index && int last
           && (not (List.mem last params))
           && same reps state outer -> (
        match counted reps inner index state loop with
        | Some (finish, _, stop, back, code)
          when back = done_ && stop = limit
               && not (List.exists (fun v -> mentions v code) [ one; limit; zero; empty ]) ->
            Some (finish, index, state, code)
        | _ -> None)
    | _ -> None
  in
  let* item, list, code =
    match loop with
    | Let (item, Prim { prim; args = [ xs; i ]; _ }, code)
      when prim == Prim_table.index_borrowed && i = index
           && rep_of reps xs = Boxed
           && rep_of reps item = Boxed ->
        Some (item, xs, code)
    | _ -> None
  in
  let* form, site, ops = update reps index finish state item list code in
  let carried = List.combine state outer in
  let* xs = List.assoc_opt list carried in
  Some
    {
      counter;
      last;
      xs;
      length;
      prepare;
      index;
      form;
      update = Bind carried :: ops;
      site;
      exit = Jump { label = exit; args = outer };
    }
