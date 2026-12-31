(* Walk: a list's or a range's method given a block becomes the loop it stands for (D0132).
   `xs.map { x -> x + 1 }` would call the block once for each element through a closure, which
   takes and gives Mori values. As a loop, the block's body is part of the function around it:
   its numbers stay plain (Rep), what it captured is a variable, and C's compiler sees it all.

   A block goes into the loop when the method's call is its only use, so its code moves and is
   never copied, and the function it was lifted to goes. A function passed by name, as in
   `xs.map(double)`, is called directly instead.

   The program cannot tell. The elements are taken in the same order, each call of the block
   still counts its reduction, and a crash's trace still has the method's call: a block's
   crash names its own place, which it carries, and the loop keeps the method's on the trace
   while it runs, as a call would.

   It runs first, on what Lower made, so every later pass sees only the loop. *)

open Mori_diag
module Ints = Nir.Ints

(** What a method does for each element, and gives in the end. *)
type method_ = Map | Filter | Filter_map | Fold | Count | Find | All | Any | Sorted_by

(* Each method's primitive: how many arguments it has, the last of which is its block, and how many
   the block takes. *)
let methods =
  [
    ("List.map(_:)", (Map, 2, 1));
    ("List.filter(_:)", (Filter, 2, 1));
    ("List.filter_map(_:)", (Filter_map, 2, 1));
    ("List.fold(_:_:)", (Fold, 3, 2));
    ("List.count(_:)", (Count, 2, 1));
    ("List.find(_:)", (Find, 2, 1));
    ("List.all(_:)", (All, 2, 1));
    ("List.any(_:)", (Any, 2, 1));
    ("List.sorted_by(_:)", (Sorted_by, 3, 1));
    ("Range.map(_:)", (Map, 2, 1));
    ("Range.filter(_:)", (Filter, 2, 1));
    ("Range.fold(_:_:)", (Fold, 3, 2));
  ]

let on_range (p : Prim_table.entry) = String.starts_with ~prefix:"Range." p.name

(* The method [e] calls, what it is called on and with, and its block. *)
let call_of (e : Nir.expr) =
  match e with
  | Prim { prim; args; site } -> (
      match List.assoc_opt prim.name methods with
      | Some (m, arity, takes) when List.length args = arity ->
          let block = List.nth args (arity - 1) in
          Some (m, prim, args, block, takes, site)
      | Some _ | None -> None)
  | Lit _ | Make _ | Proj _ | Update _ | Call _ | Apply _ | Closure _ | Fn_value _ | Global _
  | Captured _ | Vacate _ | Reset _ | Reuse _ ->
      None

(** What a method calls for each element. *)
type code =
  | Moved of { fn : Nir.fn; captured : Nir.var list }  (** a block's code, which goes in the loop *)
  | Named of int  (** a function *)

(* Only a bare return can skip the loop. In an actor program Lower puts a tick before
   that return, so each call of the block still counts towards the process's slice. *)
let identity = function
  | Moved { fn = { params = [ x ]; body = Return y; _ }; captured = [] } -> x.id = y.id
  | Moved _ | Named _ -> false

type ctx = {
  fns : (int, Nir.fn) Hashtbl.t;
  codes : (int, code) Hashtbl.t;  (** by the variable that holds the block or function *)
  mutable statics : Nir.static Ints.t;
  mutable next_var : int;
  mutable next_label : int;
}

let fresh ctx name =
  let id = ctx.next_var in
  ctx.next_var <- id + 1;
  { Nir.id; name }

let fresh_label ctx =
  let l = ctx.next_label in
  ctx.next_label <- l + 1;
  l

let static ctx (v : Nir.var) = Option.value ~default:Nir.S_other (Ints.find_opt v.id ctx.statics)

(* Notes what [v] holds, unless Core's types said. *)
let note ctx (v : Nir.var) (s : Nir.static) =
  if static ctx v = S_other && s <> S_other then ctx.statics <- Ints.add v.id s ctx.statics

(** {1 Which blocks move} *)

(* Calls [expr] on each expression of [b] with the variable it is bound to, [used] on each variable
   it uses, and [jump] on each label it jumps to. *)
let rec visit ~expr ~used ~jump (b : Nir.body) =
  let recur = visit ~expr ~used ~jump in
  match b with
  | Let (x, e, rest) ->
      expr x e;
      List.iter used (Nir.expr_vars e);
      recur rest
  | Join { handler; body; label = _; params = _ } ->
      recur handler;
      recur body
  | Jump { label; args } ->
      jump label;
      List.iter used args
  | If { cond; then_; else_ } ->
      used cond;
      recur then_;
      recur else_
  | Switch { scrutinee; cases; default } ->
      used scrutinee;
      List.iter (fun (_, b) -> recur b) cases;
      Option.iter recur default
  | Return x | Panic { message = x; site = _ } -> used x
  | Inc _ | Dec _ -> Ice.fail "Walk.visit: the body already counts references"

(* Whether [f]'s code can stand in a loop: it takes [takes] arguments, never starts itself again,
   and never uses the closure it is the code of. *)
let movable (f : Nir.fn) ~takes =
  let can = ref (List.length f.params = takes) in
  let self (v : Nir.var) =
    match f.self with Some s when s.id = v.id -> can := false | Some _ | None -> ()
  in
  visit f.body ~expr:(fun _ _ -> ()) ~used:self ~jump:(fun l -> if l = 0 then can := false);
  !can

(* What each method's block is, by its variable, where the method can become a loop. *)
let find_codes (p : Nir.program) fns =
  let made = Hashtbl.create 64 (* each closure, by its variable *)
  and closures = Hashtbl.create 64 (* how many expressions make a closure of each function *)
  and uses = Hashtbl.create 256
  and walks = ref [] in
  let count table key =
    Hashtbl.replace table key (1 + Option.value ~default:0 (Hashtbl.find_opt table key))
  in
  let expr (x : Nir.var) (e : Nir.expr) =
    (match e with
    | Closure { fn; captured = _ } ->
        count closures fn;
        Hashtbl.replace made x.id e
    | Fn_value _ -> Hashtbl.replace made x.id e
    | Lit _ | Make _ | Proj _ | Update _ | Call _ | Apply _ | Prim _ | Global _ | Captured _
    | Vacate _ | Reset _ | Reuse _ ->
        ());
    match call_of e with
    | Some (_, _, _, block, takes, _) -> walks := (block, takes) :: !walks
    | None -> ()
  in
  List.iter
    (fun (f : Nir.fn) -> visit f.body ~expr ~used:(fun v -> count uses v.id) ~jump:(fun _ -> ()))
    p.fns;
  let codes = Hashtbl.create 16 in
  List.iter
    (fun ((block : Nir.var), takes) ->
      match Hashtbl.find_opt made block.id with
      | Some (Closure { fn; captured })
        when Hashtbl.find uses block.id = 1
             && Hashtbl.find closures fn = 1
             && movable (Hashtbl.find fns fn) ~takes ->
          Hashtbl.replace codes block.id (Moved { fn = Hashtbl.find fns fn; captured })
      | Some (Fn_value fn) when List.length (Hashtbl.find fns fn : Nir.fn).params = takes ->
          Hashtbl.replace codes block.id (Named fn)
      | Some _ | None -> ())
    !walks;
  codes

(** {1 The loop} *)

let prim ?site entry args = Nir.Prim { prim = entry; args; site }

(* Gives [f] the value of [e] in a variable. *)
let bind ctx name e f =
  let x = fresh ctx name in
  Nir.Let (x, e, f x)

let some = Nir.Con 0
let none = Nir.Con 1

(* What a loop keeps from one element to the next: at most one value, a list so far, a count or
   what a fold has. *)
type kept = Nir.var option

(* The loop that [x], given the method's result, stands for. [each kept element ~next] is the
   code for one element, which goes on with [next kept] or leaves with a jump to [exit];
   [finish kept] is the result once there are no more. *)
let loop ctx ~over ~range ~(first : kept) ~each ~finish ~exit =
  let loop_label = fresh_label ctx and next_label = fresh_label ctx in
  let again name =
    Option.map (fun (v : Nir.var) ->
        let w = fresh ctx name in
        note ctx w (static ctx v);
        w)
  in
  let finished kept = finish kept (fun r -> Nir.Jump { label = exit; args = [ r ] }) in
  let i = fresh ctx "i" in
  (* The positions of a collection are Ints, as Lower.loop has them. *)
  note ctx i S_int;
  let name = match first with Some v -> v.name | None -> "" in
  let kept = again name first in
  let after = again name first in
  let step last =
    bind ctx "at_end"
      (prim Prim_table.equal [ i; last ])
      (fun at_end ->
        If
          {
            cond = at_end;
            then_ = finished after;
            else_ =
              bind ctx "succ" (prim Prim_table.iter_succ [ i ]) (fun succ ->
                  Jump { label = loop_label; args = succ :: Option.to_list after });
          })
  in
  let next kept = Nir.Jump { label = next_label; args = Option.to_list kept } in
  let element f = if range then f i else bind ctx "x" (prim Prim_table.iter_at [ over; i ]) f in
  bind ctx "empty" (prim Prim_table.iter_empty [ over ]) (fun empty ->
      If
        {
          cond = empty;
          then_ = finished first;
          else_ =
            bind ctx "first" (prim Prim_table.iter_first [ over ]) (fun start ->
                bind ctx "last" (prim Prim_table.iter_last [ over ]) (fun last ->
                    Join
                      {
                        label = loop_label;
                        params = i :: Option.to_list kept;
                        handler =
                          Join
                            {
                              label = next_label;
                              params = Option.to_list after;
                              handler = step last;
                              body = element (fun x -> each kept x ~next);
                            };
                        body = Jump { label = loop_label; args = start :: Option.to_list first };
                      }));
        })

(* The block's code run on [args], and [k] given what it gives. [k]'s code is a few steps, so
   it stands wherever the block returns. What it gives comes with the constructor it was just
   made with, if it was, so that `Some(x)` need not be built to be looked into. *)
let rec run ctx code args ~site k =
  match code with
  | Named fn -> bind ctx "r" (Nir.Call { fn; args; site }) (k ~made:None)
  | Moved { fn; captured } ->
      let same =
        List.fold_left2
          (fun same (p : Nir.var) (a : Nir.var) ->
            note ctx a (static ctx p);
            Ints.add p.id a same)
          Ints.empty fn.params args
      in
      moved ctx ~captured ~k same Ints.empty fn.body

(* A block's body in the function around it: [same] is what stands for its parameters and what it
   captured, and [made] the constructors it made so far. *)
and moved ctx ~captured ~k same made (b : Nir.body) : Nir.body =
  let recur = moved ctx ~captured ~k same made in
  let v (x : Nir.var) = Option.value ~default:x (Ints.find_opt x.id same) in
  match b with
  | Let (x, Captured i, rest) ->
      moved ctx ~captured ~k (Ints.add x.id (List.nth captured i) same) made rest
  | Let (x, e, rest) ->
      let e = Nir.rename_expr v e in
      let made =
        match e with
        | Make { shape = Con tag; args } -> Ints.add x.id (tag, args) made
        | Make { shape = Record _ | Tuple; args = _ }
        | Lit _ | Proj _ | Update _ | Call _ | Apply _ | Closure _ | Fn_value _ | Prim _ | Global _
        | Captured _ | Vacate _ | Reset _ | Reuse _ ->
            made
      in
      let_ ctx x e (fun () -> moved ctx ~captured ~k same made rest)
  | Join j -> Join { j with handler = recur j.handler; body = recur j.body }
  | Jump j -> Jump { j with args = List.map v j.args }
  | If i -> If { cond = v i.cond; then_ = recur i.then_; else_ = recur i.else_ }
  | Switch s ->
      Switch
        {
          scrutinee = v s.scrutinee;
          cases = List.map (fun (t, b) -> (t, recur b)) s.cases;
          default = Option.map recur s.default;
        }
  | Return x -> k ~made:(Ints.find_opt x.id made) (v x)
  | Panic p -> Panic { p with message = v p.message }
  | Inc _ | Dec _ -> Ice.fail "Walk.moved: the body already counts references"

(* [let x = e in rest ()], where [e] may be a method's call that becomes a loop. *)
and let_ ctx (x : Nir.var) (e : Nir.expr) rest : Nir.body =
  match (e, Hashtbl.find_opt ctx.codes x.id) with
  | Closure { captured; fn = _ }, Some (Moved m) ->
      (* What it captured has its new names, if it is itself in a block that moved. *)
      Hashtbl.replace ctx.codes x.id (Moved { m with captured });
      rest ()
  | Fn_value _, Some (Named _) -> rest ()
  | ( ( Lit _ | Make _ | Proj _ | Update _ | Call _ | Apply _ | Closure _ | Fn_value _ | Prim _
      | Global _ | Captured _ | Vacate _ | Reset _ | Reuse _ ),
      (Some _ | None) ) -> (
      match call_of e with
      | Some (m, p, args, block, _, site) when Hashtbl.mem ctx.codes block.id ->
          walk ctx m ~range:(on_range p) ~args ~code:(Hashtbl.find ctx.codes block.id) ~site x rest
      | Some _ | None -> Let (x, e, rest ()))

and walk ctx m ~range ~args ~code ~site x rest =
  let over =
    match m with
    | Sorted_by -> List.nth args 1 (* after how its keys order *)
    | Map | Filter | Filter_map | Fold | Count | Find | All | Any -> List.hd args
  in
  let exit = fresh_label ctx in
  (* What the loop gives, and what is left to do with it. *)
  let result, rest =
    match m with
    | Sorted_by ->
        let keys = fresh ctx "keys" in
        (keys, fun () -> Nir.Let (x, prim Prim_table.sorted_by_keys [ over; keys ], rest ()))
    | Map | Filter | Filter_map | Fold | Count | Find | All | Any -> (x, rest)
  in
  (* The block's last parameter has the element's type, which says what the list holds. *)
  let params =
    match code with Moved { fn; _ } -> fn.params | Named fn -> (Hashtbl.find ctx.fns fn).params
  in
  if not range then note ctx over (S_list (static ctx (List.hd (List.rev params))));
  let raw_list =
    match Nir.element_static ctx.statics over with
    | S_float | S_sized _ -> true
    | S_int | S_string | S_list _ | S_compound | S_immediate | S_other -> false
  in
  let leave r = Nir.Jump { label = exit; args = [ r ] } in
  let element f = run ctx code f ~site in
  let bool b f = bind ctx "lit" (Nir.Lit (Bool b)) f in
  let kept_list = function Some out -> out | None -> Ice.fail "Walk.walk: no list so far" in
  let append ?(op = Prim_table.appended) kept item ~next =
    bind ctx "out"
      (prim op [ kept_list kept; item ])
      (fun out ->
        note ctx out (static ctx (kept_list kept));
        next (Some out))
  in
  let value kept k = k (kept_list kept) in
  (* A crash in a block that moved has only the block's place, so the loop keeps the call's on
     the trace. A function called by name takes it as any call does. *)
  let traced, site_of_room, body =
    match code with
    | Moved _ -> (true, None, fun f -> bind ctx "depth" (prim ?site Prim_table.trace_enter []) f)
    | Named _ -> (false, site, fun f -> f over)
  in
  body (fun depth ->
      let loop = loop ctx ~over ~range ~exit in
      let into_list ~room each =
        let empty =
          if room then prim ?site:site_of_room Prim_table.room_for [ over ]
          else prim (Option.get (Prim_table.find "List.of")) []
        in
        bind ctx "out" empty (fun out ->
            note ctx out (static ctx result);
            loop ~first:(Some out) ~finish:value ~each)
      in
      let start =
        match m with
        | Sorted_by when identity code ->
            (* Borrow the list itself as its keys, inside the usual trace entry and exit. *)
            leave over
        | Map | Sorted_by ->
            into_list ~room:true (fun out x ~next ->
                element [ x ] (fun ~made:_ y -> append ~op:Prim_table.fill out y ~next))
        | Filter when (not range) && raw_list ->
            (* A raw number owns no reference. A rejected one can stay in the
               first unused slot until the next iteration overwrites it. *)
            bind ctx "out" (prim ?site:site_of_room Prim_table.room_for [ over ]) (fun out ->
                note ctx out (static ctx over);
                bind ctx "count" (Nir.Lit (Int 0L)) (fun zero ->
                    note ctx zero S_int;
                    let finish count k =
                      bind ctx "filtered" (prim Prim_table.filter_end [ out; kept_list count ]) k
                    in
                    loop ~first:(Some zero) ~finish ~each:(fun count x ~next ->
                        element [ x ] (fun ~made:_ keep ->
                            bind ctx "count"
                              (prim Prim_table.filter_put [ out; kept_list count; x; keep ])
                              (fun n -> next (Some n))))))
        | Filter ->
            into_list ~room:false (fun out x ~next ->
                element [ x ] (fun ~made:_ keep ->
                    If { cond = keep; then_ = append out x ~next; else_ = next out }))
        | Filter_map ->
            into_list ~room:false (fun out x ~next ->
                element [ x ] (fun ~made y ->
                    match made with
                    | Some (0, [ item ]) -> append out item ~next
                    | Some _ -> next out
                    | None ->
                        Switch
                          {
                            scrutinee = y;
                            cases =
                              [
                                ( Tag 0,
                                  bind ctx "item"
                                    (Proj { target = y; index = 0; double = false; borrow = false })
                                    (fun item -> append out item ~next) );
                              ];
                            default = Some (next out);
                          }))
        | Fold ->
            loop
              ~first:(Some (List.nth args 1))
              ~finish:value
              ~each:(fun acc x ~next ->
                element [ kept_list acc; x ] (fun ~made:_ acc -> next (Some acc)))
        | Count ->
            bind ctx "count" (Nir.Lit (Int 0L)) (fun zero ->
                note ctx zero S_int;
                loop ~first:(Some zero) ~finish:value ~each:(fun count x ~next ->
                    element [ x ] (fun ~made:_ yes ->
                        If
                          {
                            cond = yes;
                            then_ =
                              bind ctx "count"
                                (prim Prim_table.iter_succ [ kept_list count ])
                                (fun n -> next (Some n));
                            else_ = next count;
                          })))
        | Find ->
            loop ~first:None
              ~finish:(fun _ k -> bind ctx "none" (Make { shape = none; args = [] }) k)
              ~each:(fun _ x ~next ->
                element [ x ] (fun ~made:_ yes ->
                    If
                      {
                        cond = yes;
                        then_ = bind ctx "some" (Make { shape = some; args = [ x ] }) leave;
                        else_ = next None;
                      }))
        | All ->
            loop ~first:None
              ~finish:(fun _ k -> bool true k)
              ~each:(fun _ x ~next ->
                element [ x ] (fun ~made:_ yes ->
                    If { cond = yes; then_ = next None; else_ = bool false leave }))
        | Any ->
            loop ~first:None
              ~finish:(fun _ k -> bool false k)
              ~each:(fun _ x ~next ->
                element [ x ] (fun ~made:_ yes ->
                    If { cond = yes; then_ = bool true leave; else_ = next None }))
      in
      let after =
        if traced then bind ctx "left" (prim Prim_table.trace_leave [ depth ]) (fun _ -> rest ())
        else rest ()
      in
      Join { label = exit; params = [ result ]; handler = after; body = start })

(* [b], a function's body, with its methods' calls made loops. *)
let rec body ctx (b : Nir.body) : Nir.body =
  let recur = body ctx in
  match b with
  | Let (x, e, rest) -> let_ ctx x e (fun () -> recur rest)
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
  | Inc _ | Dec _ -> Ice.fail "Walk.body: the body already counts references"

let program (p : Nir.program) =
  let fns = Hashtbl.create 64 in
  List.iter (fun (f : Nir.fn) -> Hashtbl.replace fns f.index f) p.fns;
  let last_label = ref 0 in
  let label l = last_label := max l !last_label in
  let rec labels (b : Nir.body) =
    match b with
    | Join { label = l; handler; body; params = _ } ->
        label l;
        labels handler;
        labels body
    | Let (_, _, rest) | Inc (_, rest) | Dec (_, rest) -> labels rest
    | If { then_; else_; cond = _ } ->
        labels then_;
        labels else_
    | Switch { cases; default; scrutinee = _ } ->
        List.iter (fun (_, b) -> labels b) cases;
        Option.iter labels default
    | Jump _ | Return _ | Panic _ -> ()
  in
  List.iter (fun (f : Nir.fn) -> labels f.body) p.fns;
  let codes = find_codes p fns in
  let ctx =
    { fns; codes; statics = p.statics; next_var = p.next_var; next_label = !last_label + 1 }
  in
  let gone = Hashtbl.create 16 in
  Hashtbl.iter
    (fun _ code ->
      match code with
      | Moved { fn; captured = _ } -> Hashtbl.replace gone fn.index ()
      | Named _ -> ())
    codes;
  let kept =
    List.filter_map
      (fun (f : Nir.fn) ->
        if Hashtbl.mem gone f.index then None else Some { f with body = body ctx f.body })
      p.fns
  in
  { p with fns = kept; statics = ctx.statics; next_var = ctx.next_var }
