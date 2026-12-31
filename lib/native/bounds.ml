(* Bounds: the loops whose list reads and writes can share checks (D0097).

   gcc keeps a value that a loop writes and reads back, as levenshtein's `curr[j - 1]`, in a
   register only when nothing between the read and the write can leave the loop, and every
   bounds check can. So an innermost loop that steps a counter `i` from `first` to `last`,
   as Lower makes each `for`, and reads or writes lists at `i + c`, at a place fixed before
   the loop or at a masked index, gets one check as it starts: each such index is inside
   its list, each list the loop writes is unique and holds no block, and each it reads `Int`s
   from holds no block. A list of `Float`s must hold them as doubles (D0126), and one of sized
   integers as their bits (D0131), which are no blocks either. Emit writes such a loop twice: the general copy, as before, and a
   fast copy without those checks, which runs when the precondition holds. In the fast copy,
   a write that would leave its list holding a block, which a plain number never does, finishes the loop in the general copy,
   and strings are compared without a call that gcc must assume writes memory.

   Where a loop both reads and writes Ints at arbitrary indices, keep the
   bounds checks but still check flatness and uniqueness once per loop.

   A list keeps its length through the loop when it is a parameter of the loop, carried
   unchanged or written in place by `xs[i] = x`, or a value from before the loop; and when,
   inside the loop, it is only read, written, measured, or passed out of the loop. A list
   the loop writes never gains another reference inside it either, so it stays unique. *)

open Mori_diag

(** What an index is, besides a constant: the loop's counter, a value fixed before the loop, or
    nothing. *)
type base = Counter | Fixed of Nir.var | Zero

type span = { root : Nir.var; base : base; offset : int64 }
(** Indexes [base + offset] into the list [root] holds as the loop starts, which must all be inside
    it. *)

type raw = Doubles | Sized of Mori_core.Ir.sized  (** sized integers' bits *)

type elements =
  | Values  (** Mori values, none of them a block *)
  | Raw of raw  (** plain numbers in place of values *)

type descent = { list : Nir.var; parent : Nir.var; read : Nir.var }
(** An array-backed binary tree. The loop carries [parent] and reads both children. *)

type plan = {
  label : int;  (** the loop's join point *)
  labels : int list;  (** its own and those of the join points inside it *)
  counter : Nir.var;
  last : Nir.var;  (** the counter's last value, fixed before the loop *)
  written : (Nir.var * elements) list;
      (** lists the loop writes in place: unique as it starts, and holding these *)
  flat : (Nir.var * elements) list;  (** lists it reads numbers from: holding these as it starts *)
  spans : span list;
  direct : Nir.Vars.t;
      (** the reads and writes the fast copy makes without a representation check *)
  checked : Nir.Vars.t;  (** those direct accesses that still need an index check *)
  descent : descent option;
  raw : raw Nir.Ints.t;  (** those of them on a raw list, and what it holds *)
  strings : Nir.Vars.t;
      (** the string comparisons the fast copy makes with no call gcc must assume writes memory *)
}

(* A primitive's name and arguments, the only expressions this pass looks inside. *)
let prim_of (e : Nir.expr) =
  match e with
  | Prim { prim; args; site = _ } -> Some (prim.name, args)
  | Lit _ | Make _ | Proj _ | Update _ | Call _ | Apply _ | Closure _ | Fn_value _ | Global _
  | Captured _ | Vacate _ | Reset _ | Reuse _ ->
      None

let reads = [ "List.index"; "List.index (borrowed)" ]
let is_access name = List.mem name reads || name = "List.set"

(* The join points in [b], with their parameters. *)
let rec joins acc (b : Nir.body) =
  match b with
  | Join { label; params; handler; body } -> joins (joins ((label, params) :: acc) handler) body
  | Let (_, _, rest) | Inc (_, rest) | Dec (_, rest) -> joins acc rest
  | If { then_; else_; cond = _ } -> joins (joins acc then_) else_
  | Switch { cases; default; scrutinee = _ } ->
      List.fold_left joins acc (List.map snd cases @ Option.to_list default)
  | Jump _ | Return _ | Panic _ -> acc

(* Whether [b] jumps to [target]. *)
let rec jumps target (b : Nir.body) =
  match b with
  | Jump { label; args = _ } -> label = target
  | Let (_, _, rest) | Inc (_, rest) | Dec (_, rest) -> jumps target rest
  | Join { handler; body; label = _; params = _ } -> jumps target handler || jumps target body
  | If { then_; else_; cond = _ } -> jumps target then_ || jumps target else_
  | Switch { cases; default; scrutinee = _ } ->
      List.exists (jumps target) (List.map snd cases @ Option.to_list default)
  | Return _ | Panic _ -> false

(* The variables [b] binds, the parameters of its join points included. *)
let rec binds acc (b : Nir.body) =
  match b with
  | Let (x, _, rest) -> binds (Nir.Vars.add x.id acc) rest
  | Join { params; handler; body; label = _ } ->
      binds
        (binds (List.fold_left (fun s (p : Nir.var) -> Nir.Vars.add p.id s) acc params) handler)
        body
  | Inc (_, rest) | Dec (_, rest) -> binds acc rest
  | If { then_; else_; cond = _ } -> binds (binds acc then_) else_
  | Switch { cases; default; scrutinee = _ } ->
      List.fold_left binds acc (List.map snd cases @ Option.to_list default)
  | Jump _ | Return _ | Panic _ -> acc

(* The innermost loops in [b]: join points whose handler jumps back to them and holds no
   other loop. *)
let rec loops acc (b : Nir.body) =
  match b with
  | Join { label; params; handler; body } ->
      let inner = loops [] handler in
      let acc =
        if inner = [] && jumps label handler then (label, params, handler) :: acc else acc
      in
      loops (inner @ acc) body
  | Let (_, _, rest) | Inc (_, rest) | Dec (_, rest) -> loops acc rest
  | If { then_; else_; cond = _ } -> loops (loops acc then_) else_
  | Switch { cases; default; scrutinee = _ } ->
      List.fold_left loops acc (List.map snd cases @ Option.to_list default)
  | Jump _ | Return _ | Panic _ -> acc

(** {1 One loop} *)

type loop = {
  reps : Nir.rep Nir.Ints.t;
  defs : (int, Nir.expr) Hashtbl.t;  (** what each variable bound inside the loop is *)
  inside : Nir.Vars.t;  (** the variables bound inside it, its parameters included *)
  region : (int * Nir.var list) list;  (** its join points, itself first *)
}

let is_int l (v : Nir.var) =
  match Nir.rep_of l.reps v with
  | Int -> true
  | Boxed | Sized _ | Float | Immediate | Fields _ -> false

let outside l (v : Nir.var) = not (Nir.Vars.mem v.id l.inside)
let def l (v : Nir.var) = Hashtbl.find_opt l.defs v.id

(* The counter among the loop's parameters, with its last value: every jump back passes
   `iter.succ i` where `i == last` was just found false, `last` fixed before the loop. Then
   `i` runs from where it starts to `last` and no further, once it starts no later. *)
let counter l label (params : Nir.var list) handler =
  let try_counter k (i : Nir.var) =
    let ends = ref [] and ok = ref true in
    let rec walk guard (b : Nir.body) =
      match b with
      | Let (_, _, rest) | Inc (_, rest) | Dec (_, rest) -> walk guard rest
      | Join { handler; body; label = _; params = _ } ->
          walk None handler;
          walk guard body
      | If { cond; then_; else_ } ->
          let known =
            match Option.bind (def l cond) prim_of with
            | Some ("==", [ a; last ]) when a.id = i.id && outside l last && is_int l last ->
                Some last
            | Some _ | None -> guard
          in
          walk guard then_;
          walk known else_
      | Switch { cases; default; scrutinee = _ } ->
          List.iter (fun (_, b) -> walk guard b) cases;
          Option.iter (walk guard) default
      | Jump { label = target; args } when target = label -> (
          let stepped =
            match Option.bind (List.nth_opt args k) (fun s -> Option.bind (def l s) prim_of) with
            | Some ("iter.succ", [ a ]) -> a.id = i.id
            | Some _ | None -> false
          in
          match guard with
          | Some last when stepped -> ends := last :: !ends
          | Some _ | None -> ok := false)
      | Jump _ | Return _ | Panic _ -> ()
    in
    walk None handler;
    match !ends with
    | last :: rest when !ok && List.for_all (fun (v : Nir.var) -> v.id = last.id) rest ->
        Some (i, last)
    | _ :: _ | [] -> None
  in
  List.find_map Fun.id (List.mapi (fun k i -> if is_int l i then try_counter k i else None) params)

(* [a + b], unless it overflows. *)
let add a b =
  let s = Int64.add a b in
  if a >= 0L = (b >= 0L) && s >= 0L <> (a >= 0L) then None else Some s

let sub a b = if b = Int64.min_int then None else add a (Int64.neg b)

(* [v] as [base + offset], when it is one. An index is an Int, so its arithmetic is exact
   wherever it does not crash. *)
let affine l (counter : Nir.var) term (v : Nir.var) =
  if v.id = counter.id then Some (Counter, 0L)
  else
    match def l v with
    | Some (Lit (Int n)) -> Some (Zero, n)
    | Some e -> (
        match prim_of e with
        | Some ("+", [ a; b ]) when is_int l v -> (
            match (term a, term b) with
            | Some (Zero, n), Some (base, m) | Some (base, m), Some (Zero, n) ->
                Option.map (fun s -> (base, s)) (add m n)
            | Some _, Some _ | None, _ | _, None -> None)
        | Some ("-", [ a; b ]) when is_int l v -> (
            match (term a, term b) with
            | Some (base, m), Some (Zero, n) -> Option.map (fun s -> (base, s)) (sub m n)
            | Some _, Some _ | None, _ | _, None -> None)
        | Some _ | None -> None)
    | None -> if outside l v && is_int l v then Some (Fixed v, 0L) else None

(* Variables that hold one list's versions: a join point's parameter and what jumps pass it,
   and a write's result and the list it wrote. *)
module Union = struct
  let find parent id =
    let rec up id =
      match Hashtbl.find_opt parent id with Some p when p <> id -> up p | Some _ | None -> id
    in
    up id

  let union parent (a : Nir.var) (b : Nir.var) =
    let ra = find parent a.id and rb = find parent b.id in
    if ra <> rb then Hashtbl.replace parent ra rb
end

let link l parent handler =
  let rec walk (b : Nir.body) =
    match b with
    | Let (y, e, rest) ->
        (match prim_of e with
        | Some ("List.set", xs :: _) -> Union.union parent y xs
        | Some _ | None -> ());
        walk rest
    | Inc (_, rest) | Dec (_, rest) -> walk rest
    | Join { handler; body; label = _; params = _ } ->
        walk handler;
        walk body
    | Jump { label; args } -> (
        match List.assoc_opt label l.region with
        | Some ps when List.length ps = List.length args -> List.iter2 (Union.union parent) ps args
        | Some _ -> Ice.fail "Bounds.link: a jump to L%d with the wrong number of arguments" label
        | None -> ())
    | If { then_; else_; cond = _ } ->
        walk then_;
        walk else_
    | Switch { cases; default; scrutinee = _ } ->
        List.iter (fun (_, b) -> walk b) cases;
        Option.iter walk default
    | Return _ | Panic _ -> ()
  in
  walk handler

(* The classes that can gain another list or escape the loop's reads, writes and length
   checks ([escaping]), and those that can gain another reference ([shared]). *)
let misuses parent handler =
  let escaping = Hashtbl.create 16 and shared = Hashtbl.create 16 in
  let mark table (v : Nir.var) = Hashtbl.replace table (Union.find parent v.id) () in
  let rec walk (b : Nir.body) =
    match b with
    | Let (x, e, rest) ->
        (* Only List.set produces another version of the same list. A new list passed
           back to the loop can have a different length or contain blocks. *)
        (match prim_of e with
        | Some (name, _ :: index) when List.mem name reads || name = "List.length()" ->
            mark escaping x;
            List.iter (mark escaping) index
        | Some ("List.set", [ _; index; value ]) ->
            mark escaping index;
            mark escaping value
        | Some _ | None ->
            mark escaping x;
            List.iter (mark escaping) (Nir.expr_vars e));
        walk rest
    | Inc (x, rest) ->
        (* Even a path ending in break or return can share the list before writing it. *)
        mark shared x;
        walk rest
    | Dec (_, rest) -> walk rest
    | Join { handler; body; label = _; params = _ } ->
        walk handler;
        walk body
    | If { cond; then_; else_ } ->
        mark escaping cond;
        walk then_;
        walk else_
    | Switch { scrutinee; cases; default } ->
        mark escaping scrutinee;
        List.iter (fun (_, b) -> walk b) cases;
        Option.iter walk default
    | Panic { message; site = _ } -> mark escaping message
    | Jump _ | Return _ -> ()
  in
  walk handler;
  (escaping, shared)

type access = { x : Nir.var; name : string; list : Nir.var; at : (base * int64) option }

(* The loop's reads and writes. *)
let accesses l counter handler =
  let found = ref [] in
  (* A chain of bindings like [let y = x + x] doubles the work at every step unless
     we remember each variable's result, including a failed proof. *)
  let cache = Hashtbl.create 16 in
  let rec term (v : Nir.var) =
    match Hashtbl.find_opt cache v.id with
    | Some at -> at
    | None ->
        let at = affine l counter term v in
        Hashtbl.add cache v.id at;
        at
  in
  (* [x.bit_and(m)] is between zero and a nonnegative constant [m], so it suffices to
     check that [m] is in the list. Keep this bound out of [term], which needs exact
     values: [x.bit_and(m) - 1] can be negative even when [m - 1] is in bounds. *)
  let bound index =
    match Option.bind (def l index) prim_of with
    | Some ("Int.bit_and(_:)", args) ->
        List.find_map
          (fun v ->
            match term v with
            | Some (Zero, m) when m >= 0L -> Some (Zero, m)
            | Some _ | None -> None)
          args
    | Some _ | None -> term index
  in
  let rec walk (b : Nir.body) =
    match b with
    | Let (x, e, rest) ->
        (match prim_of e with
        | Some (name, list :: index :: _) when is_access name ->
            (* A write at a boxed index can also put a block in an otherwise flat list. *)
            let at = if is_int l index then bound index else None in
            found := { x; name; list; at } :: !found
        | Some _ | None -> ());
        walk rest
    | Inc (_, rest) | Dec (_, rest) -> walk rest
    | Join { handler; body; label = _; params = _ } ->
        walk body;
        walk handler
    | If { then_; else_; cond = _ } ->
        walk then_;
        walk else_
    | Switch { cases; default; scrutinee = _ } ->
        List.iter (fun (_, b) -> walk b) cases;
        Option.iter walk default
    | Jump _ | Return _ | Panic _ -> ()
  in
  walk handler;
  List.rev !found

(* The string comparisons in the loop, which the fast copy makes without a call. *)
let comparisons ~statics l =
  let is_string (v : Nir.var) =
    match Nir.Ints.find_opt v.id statics with
    | Some Nir.S_string -> true
    | Some (S_int | S_sized _ | S_float | S_immediate | S_list _ | S_compound | S_other) | None ->
        false
  in
  let found = ref Nir.Vars.empty in
  Hashtbl.iter
    (fun id e ->
      match prim_of e with
      | Some (("==" | "!="), [ a; b ]) when is_string a && is_string b ->
          found := Nir.Vars.add id !found
      | Some _ | None -> ())
    l.defs;
  !found

(* Array-backed trees read siblings at 2*i+1 and 2*i+2. A hint for
   descendants only needs to be plausible: we still check every index
   before reading it. Avoid hinting on regular, sequential scans. *)
let descent l params counter list accesses =
  let literal v n = match def l v with Some (Lit (Int m)) -> m = n | _ -> false in
  let operand op n v =
    match Option.bind (def l v) prim_of with
    | Some (name, [ a; b ]) when op = name ->
        if literal a n then Some b else if literal b n then Some a else None
    | _ -> None
  in
  let reads =
    List.filter_map
      (fun a ->
        match Option.bind (def l a.x) prim_of with
        | Some ("List.index", [ _; k ]) when a.at = None -> Some (a.x, k)
        | _ -> None)
      accesses
  in
  List.find_map
    (fun (read, left) ->
      match Option.bind (operand "+" 1L left) (operand "*" 2L) with
      | Some parent
        when parent <> counter && List.mem parent params && is_int l parent
             && List.exists (fun (_, k) -> operand "+" 1L k = Some left) reads ->
          Some { list; parent; read }
      | _ -> None)
    reads

let plan ~reps ~statics (label, (params : Nir.var list), handler) =
  let inside =
    List.fold_left
      (fun s (p : Nir.var) -> Nir.Vars.add p.id s)
      (binds Nir.Vars.empty handler) params
  in
  let defs = Hashtbl.create 64 in
  let rec collect (b : Nir.body) =
    match b with
    | Let (x, e, rest) ->
        Hashtbl.replace defs x.id e;
        collect rest
    | Inc (_, rest) | Dec (_, rest) -> collect rest
    | Join { handler; body; label = _; params = _ } ->
        collect handler;
        collect body
    | If { then_; else_; cond = _ } ->
        collect then_;
        collect else_
    | Switch { cases; default; scrutinee = _ } ->
        List.iter (fun (_, b) -> collect b) cases;
        Option.iter collect default
    | Jump _ | Return _ | Panic _ -> ()
  in
  collect handler;
  let l = { reps; defs; inside; region = (label, params) :: joins [] handler } in
  match counter l label params handler with
  | None -> None
  | Some (counter, last) -> (
      let parent = Hashtbl.create 64 in
      link l parent handler;
      let escaping, shared = misuses parent handler in
      let all = accesses l counter handler in
      let class_of (v : Nir.var) = Union.find parent v.id in
      (* The variables of each class of lists accessed, to find what it holds as the loop
         starts. *)
      let members = Hashtbl.create 16 in
      let note (v : Nir.var) =
        let c = class_of v in
        let vs = Option.value ~default:[] (Hashtbl.find_opt members c) in
        if not (List.exists (fun (u : Nir.var) -> u.id = v.id) vs) then
          Hashtbl.replace members c (v :: vs)
      in
      List.iter note params;
      (* Every variable inside the loop, so a class knows each of its members. *)
      let seen = Hashtbl.create 64 in
      let rec gather (b : Nir.body) =
        let see (v : Nir.var) =
          if not (Hashtbl.mem seen v.id) then (
            Hashtbl.replace seen v.id ();
            note v)
        in
        match b with
        | Let (x, e, rest) ->
            see x;
            List.iter see (Nir.expr_vars e);
            gather rest
        | Inc (x, rest) | Dec (x, rest) ->
            see x;
            gather rest
        | Join { handler; body; params; label = _ } ->
            List.iter see params;
            gather handler;
            gather body
        | Jump { args; label = _ } -> List.iter see args
        | If { then_; else_; cond = _ } ->
            gather then_;
            gather else_
        | Switch { cases; default; scrutinee = _ } ->
            List.iter (fun (_, b) -> gather b) cases;
            Option.iter gather default
        | Return _ | Panic _ -> ()
      in
      gather handler;
      (* What a class holds as the loop starts: one parameter of the loop, or one value from
         before it, never both. *)
      let root c =
        let vs = Option.value ~default:[] (Hashtbl.find_opt members c) in
        let ps =
          List.filter
            (fun (v : Nir.var) -> List.exists (fun (p : Nir.var) -> p.id = v.id) params)
            vs
        in
        let outs = List.filter (outside l) vs in
        match (ps, outs) with
        | [ p ], [] -> Some (p, true)
        | [], [ o ] -> Some (o, false)
        | _ -> None
      in
      (* Any member's type tells what the class holds: the lists are versions of one. *)
      let elements c =
        let raw (v : Nir.var) =
          match Nir.element_static statics v with
          | S_float -> Some Doubles
          | S_sized s -> Some (Sized s)
          | S_int | S_immediate | S_string | S_list _ | S_compound | S_other -> None
        in
        match List.find_map raw (Option.value ~default:[] (Hashtbl.find_opt members c)) with
        | Some r -> Raw r
        | None -> Values
      in
      (* A value held as its fields leaves its list holding a block, so the fast copy would end
         at the first such write. *)
      let stores_block a =
        match prim_of (Hashtbl.find defs a.x.id) with
        | Some ("List.set", [ _; _; v ]) -> Nir.held_as_fields reps v
        | Some _ | None -> false
      in
      (* An index chosen by the elements of the list may vary arbitrarily. When
         a loop both reads and writes Ints, hoisting the tests for flatness and
         uniqueness alone can pay for another copy. Check the index at each
         original access, keeping its crash site. *)
      let int_access a =
        match prim_of (Hashtbl.find defs a.x.id) with
        | Some ("List.set", [ _; i; v ]) -> is_int l i && is_int l v
        | Some ("List.index", [ _; i ]) -> is_int l i && is_int l a.x
        | Some _ | None -> false
      in
      let classes = List.sort_uniq compare (List.map (fun a -> class_of a.list) all) in
      let usable =
        List.filter_map
          (fun c ->
            let mine = List.filter (fun a -> class_of a.list = c) all in
            let writes = List.exists (fun a -> a.name = "List.set") mine in
            match root c with
            | Some (r, is_param)
              when (List.for_all (fun a -> Option.is_some a.at && not (stores_block a)) mine
                   || writes
                      && List.exists (fun a -> List.mem a.name reads) mine
                      && List.for_all int_access mine)
                   && (not (Hashtbl.mem escaping c))
                   && ((not writes) || (is_param && not (Hashtbl.mem shared c))) ->
                Some ((r, elements c), writes, mine)
            | Some _ | None -> None)
          classes
      in
      match usable with
      | [] -> None
      | _ :: _ ->
          let spans =
            List.sort_uniq compare
              (List.concat_map
                 (fun ((root, _), _, mine) ->
                   List.filter_map
                     (fun a -> Option.map (fun (base, offset) -> { root; base; offset }) a.at)
                     mine)
                 usable)
          in
          let roots f =
            List.filter_map (fun (r, w, mine) -> if f r w mine then Some r else None) usable
          in
          let written = roots (fun _ w _ -> w) in
          let flat =
            roots (fun (_, elements) w mine ->
                (not w)
                && List.exists
                     (fun a ->
                       List.mem a.name reads
                       && match elements with Raw _ -> true | Values -> is_int l a.x)
                     mine)
          in
          let ids keep =
            List.fold_left
              (fun s (_, _, mine) ->
                List.fold_left (fun s a -> if keep a then Nir.Vars.add a.x.id s else s) s mine)
              Nir.Vars.empty usable
          in
          Some
            {
              label;
              labels = List.map fst l.region;
              counter;
              last;
              written;
              flat;
              spans;
              direct = ids (fun _ -> true);
              checked = ids (fun a -> Option.is_none a.at);
              descent =
                List.find_map
                  (function
                    | (xs, Values), true, mine -> descent l params counter xs mine | _ -> None)
                  usable;
              raw =
                List.fold_left
                  (fun found ((_, elements), _, mine) ->
                    match elements with
                    | Values -> found
                    | Raw r ->
                        List.fold_left (fun found a -> Nir.Ints.add a.x.Nir.id r found) found mine)
                  Nir.Ints.empty usable;
              strings = comparisons ~statics l;
            })

(** The plans for [f]'s innermost loops, by label. *)
let fn ~reps ~statics (f : Nir.fn) = List.filter_map (plan ~reps ~statics) (loops [] f.body)
