(* Reference counting made explicit (Perceus; Reinking, Xie, de Moura and Leijen, 2021, as
   Lean's ExplicitRC does it). Every variable holds one reference that its code must give
   up exactly once: by passing it where it is consumed, or by a [Dec] right after its last
   use. A variable used again after being consumed gets an [Inc] first. So a value is
   freed as soon as nothing can use it, and a list whose last use is the update that
   replaces it is updated in place.

   A few variables are borrowed rather than owned: a closure's own value, and the values
   it captured, which its caller keeps alive for the call, a parameter its function only
   reads (Params), and a global's value, which its cell keeps until the program ends. A
   borrowed variable is never decremented, and is incremented wherever it is consumed. A
   call does not consume what it passes to a borrowed parameter.

   A variable that Rep made a plain `Int` or `Float`, or a value that is never a block, is not
   counted at all: Emit makes a Mori value of a plain one afresh wherever one must hold it.

   The pass works bottom-up. Visiting a node gives back the node with its counting and
   the variables live at its start, each of which it owns (or borrows) on entry and
   consumes by its end. Where a path drops variables that the code before it kept live,
   the path starts by decrementing them. A join point's live variables are those its
   handler uses besides its parameters; a jump keeps them alive for it. *)

open Mori_diag
module Vars = Nir.Vars
module Ints = Map.Make (Int)

type ctx = {
  borrowed : (int, unit) Hashtbl.t;  (** variables that are borrowed, by id *)
  borrows : int -> int -> bool;  (** whether a function borrows its parameter at a position *)
  vars : (int, Nir.var) Hashtbl.t;  (** every variable, by id *)
  reps : Nir.rep Nir.Ints.t;  (** from Rep *)
  fn : Nir.fn;  (** the function being counted *)
}

let borrowed ctx (v : Nir.var) = Hashtbl.mem ctx.borrowed v.id

let counted ctx (v : Nir.var) =
  match Nir.rep_of ctx.reps v with Boxed -> true | Int | Float | Immediate -> false

let var ctx id = Hashtbl.find ctx.vars id
let of_list vs = Vars.of_list (List.map (fun (v : Nir.var) -> v.id) vs)

(* How many times [e] consumes each variable it uses. A call consumes the arguments its
   callee owns, as [borrows] says (Params). *)
let consumed ~borrows (e : Nir.expr) =
  let counts = Hashtbl.create 8 in
  let consume (v : Nir.var) =
    Hashtbl.replace counts v.id (1 + Option.value ~default:0 (Hashtbl.find_opt counts v.id))
  in
  (match e with
  | Make { args; _ } -> List.iter consume args
  | Call { fn; args; _ } -> List.iteri (fun i v -> if not (borrows fn i) then consume v) args
  | Update { target; value; _ } -> List.iter consume [ target; value ]
  | Apply { args; _ } -> List.iter consume args
  | Closure { captured; _ } -> List.iter consume captured
  | Prim { prim; args; _ } ->
      List.iteri (fun i v -> if Prim_table.consumed prim i then consume v) args
  | Vacate { container; _ } -> consume container
  | Lit _ | Proj _ | Fn_value _ | Global _ | Captured _ -> ()
  | Reset _ | Reuse _ -> Ice.fail "Rc.consumed: reuse comes after this pass");
  fun (v : Nir.var) -> Option.value ~default:0 (Hashtbl.find_opt counts v.id)

(* [body] after an [Inc] of each of [vs] as many times as [times] says. *)
let incs ctx vs times body =
  List.fold_left
    (fun body id ->
      let v = var ctx id in
      let n = if counted ctx v then times id else 0 in
      List.fold_left (fun b _ -> Nir.Inc (v, b)) body (List.init n Fun.id))
    body (Vars.elements vs)

(* [body] after a [Dec] of each owned variable in [vs]. *)
let decs ctx vs body =
  Vars.fold
    (fun id body ->
      let v = var ctx id in
      if borrowed ctx v || not (counted ctx v) then body else Nir.Dec (v, body))
    vs body

(* How many more references than the one it holds each variable needs, where [uses] says how
   often it is consumed and [keeps] whether it must outlive the consumer: because code after
   it uses the variable, or because the consumer also borrows it. An owned variable's own
   reference covers one consuming use otherwise. *)
let extra ctx uses keeps id =
  let v = var ctx id in
  let n = uses v in
  if borrowed ctx v || keeps id then n else max 0 (n - 1)

(** {1 Liveness} *)

(* The variables live at the start of [b]: those it uses before binding them. A jump uses
   its arguments and whatever its join point's handler keeps live, from [labels]. A
   recursive jump to a join point being defined uses only its arguments, which is the
   least solution. *)
let rec live labels (b : Nir.body) =
  match b with
  | Let (x, e, rest) -> Vars.union (of_list (Nir.expr_vars e)) (Vars.remove x.id (live labels rest))
  | Join { label; params; handler; body } ->
      let own = Vars.diff (live labels handler) (of_list params) in
      live (Ints.add label own labels) body
  | Jump { label; args } ->
      Vars.union (of_list args) (Option.value ~default:Vars.empty (Ints.find_opt label labels))
  | If { cond; then_; else_ } ->
      Vars.add cond.id (Vars.union (live labels then_) (live labels else_))
  | Switch { scrutinee; cases; default } ->
      List.fold_left
        (fun acc b -> Vars.union acc (live labels b))
        (Vars.singleton scrutinee.id)
        (List.map snd cases @ Option.to_list default)
  | Return x -> Vars.singleton x.id
  | Panic { message; _ } -> Vars.singleton message.id
  | Inc (x, rest) | Dec (x, rest) -> Vars.add x.id (live labels rest)

(** {1 Inserting counts} *)

let rec visit ctx labels (b : Nir.body) : Nir.body * Vars.t =
  match b with
  | Let (x, e, rest) ->
      let rest, live_rest = visit ctx labels rest in
      (* A value bound and never used is dropped at once. *)
      let rest =
        if Vars.mem x.id live_rest || borrowed ctx x || not (counted ctx x) then rest
        else Nir.Dec (x, rest)
      in
      let vars = Nir.expr_vars e in
      let used = of_list vars in
      let uses = consumed ~borrows:ctx.borrows e in
      (* Whether [e] borrows the variable, alone or beside consuming it, as [f(f)] borrows the
         closure it also passes. *)
      let borrows id =
        List.length (List.filter (fun (v : Nir.var) -> v.id = id) vars) > uses (var ctx id)
      in
      (* A variable [e] borrows dies after it when nothing later needs it, so it keeps its own
         reference through [e] and gives it up then. *)
      let dying = Vars.filter (fun id -> borrows id && not (Vars.mem id live_rest)) used in
      let body = Nir.Let (x, e, decs ctx dying rest) in
      let keeps id = Vars.mem id live_rest || borrows id in
      (incs ctx used (extra ctx uses keeps) body, Vars.union used (Vars.remove x.id live_rest))
  | Join { label; params; handler; body } ->
      let own = Vars.diff (live labels handler) (of_list params) in
      let labels = Ints.add label own labels in
      let handler, live_handler = visit ctx labels handler in
      (* A parameter the handler never uses is dropped as it starts. *)
      let handler = decs ctx (Vars.diff (of_list params) live_handler) handler in
      let body, live_body = visit ctx labels body in
      (Join { label; params; handler; body }, live_body)
  | Jump { label; args } ->
      let keeps = Option.value ~default:Vars.empty (Ints.find_opt label labels) in
      let counts = Hashtbl.create 4 in
      (* A self tail call passes a borrowed parameter on as it is: it was given to the call,
         which keeps it alive (Params). *)
      List.iteri
        (fun i (v : Nir.var) ->
          if not (label = 0 && Nir.borrows_param ctx.fn i) then
            Hashtbl.replace counts v.id (1 + Option.value ~default:0 (Hashtbl.find_opt counts v.id)))
        args;
      let uses (v : Nir.var) = Option.value ~default:0 (Hashtbl.find_opt counts v.id) in
      let used = of_list args in
      (incs ctx used (extra ctx uses (fun id -> Vars.mem id keeps)) b, Vars.union used keeps)
  | If { cond; then_; else_ } ->
      let then_, live_then = visit ctx labels then_ in
      let else_, live_else = visit ctx labels else_ in
      let here = Vars.add cond.id (Vars.union live_then live_else) in
      let then_ = decs ctx (Vars.diff here live_then) then_ in
      let else_ = decs ctx (Vars.diff here live_else) else_ in
      (If { cond; then_; else_ }, here)
  | Switch { scrutinee; cases; default } ->
      let visited = List.map (fun (t, b) -> (t, visit ctx labels b)) cases in
      let default = Option.map (visit ctx labels) default in
      let here =
        List.fold_left
          (fun acc (_, (_, l)) -> Vars.union acc l)
          (Vars.union (Vars.singleton scrutinee.id)
             (match default with Some (_, l) -> l | None -> Vars.empty))
          visited
      in
      let trim (b, l) = decs ctx (Vars.diff here l) b in
      ( Switch
          {
            scrutinee;
            cases = List.map (fun (t, bl) -> (t, trim bl)) visited;
            default = Option.map trim default;
          },
        here )
  | Return x ->
      ((if borrowed ctx x && counted ctx x then Nir.Inc (x, b) else b), Vars.singleton x.id)
  | Panic { message; _ } -> (b, Vars.singleton message.id)
  | Inc _ | Dec _ -> Ice.fail "Rc.visit: the body already counts references"

let rec collect ctx (b : Nir.body) =
  let note (v : Nir.var) = Hashtbl.replace ctx.vars v.id v in
  match b with
  | Let (x, e, rest) ->
      note x;
      (match e with
      | Captured _ | Global _ -> Hashtbl.replace ctx.borrowed x.id ()
      | Lit _ | Make _ | Proj _ | Update _ | Call _ | Apply _ | Closure _ | Fn_value _ | Prim _ ->
          ()
      | Vacate _ | Reset _ | Reuse _ -> Ice.fail "Rc.collect: reuse comes after this pass");
      List.iter note (Nir.expr_vars e);
      collect ctx rest
  | Join { params; handler; body; label = _ } ->
      List.iter note params;
      collect ctx handler;
      collect ctx body
  | Jump { args; label = _ } -> List.iter note args
  | If { cond; then_; else_ } ->
      note cond;
      collect ctx then_;
      collect ctx else_
  | Switch { scrutinee; cases; default } ->
      note scrutinee;
      List.iter (fun (_, b) -> collect ctx b) cases;
      Option.iter (collect ctx) default
  | Return x | Panic { message = x; _ } | Inc (x, _) | Dec (x, _) -> note x

(** [f] with its reference counting made explicit. *)
let fn ~borrows reps (f : Nir.fn) =
  let ctx = { borrowed = Hashtbl.create 16; vars = Hashtbl.create 64; reps; borrows; fn = f } in
  List.iteri
    (fun i (v : Nir.var) ->
      Hashtbl.replace ctx.vars v.id v;
      if Nir.borrows_param f i then Hashtbl.replace ctx.borrowed v.id ())
    f.params;
  Option.iter
    (fun (s : Nir.var) ->
      Hashtbl.replace ctx.vars s.id s;
      Hashtbl.replace ctx.borrowed s.id ())
    f.self;
  collect ctx f.body;
  let body, live_body = visit ctx Ints.empty f.body in
  (* A parameter the body never uses is dropped as it starts. *)
  { f with body = decs ctx (Vars.diff (of_list f.params) live_body) body }

let program (p : Nir.program) = { p with fns = List.map (fn ~borrows:(Nir.borrows p) p.reps) p.fns }
