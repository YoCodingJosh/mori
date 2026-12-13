(* The interpreter. Core is compiled once to OCaml closures, each taking the frame of the
   function it runs in, then run; this is faster than walking the tree with an environment
   map, because every variable is resolved to a slot before the program starts.

   A function's frame holds its parameters and the variables its body binds, each in its
   own slot, and the values it captured, which were copied when the function value was
   made (D0043). A global is computed the first time it is read. Leaving early is an OCaml
   exception: [return] to the innermost function, [break] and [continue] to the innermost
   loop, and a jump to its join point. Actor operations arrive with the scheduler in M8. *)

open Mori_core
module V = Value

type slot = Local of int | Free of int

type scope = {
  slots : (int, slot) Hashtbl.t;  (** each variable's slot, by its id *)
  mutable size : int;  (** how many locals the frame needs so far *)
}

type t = {
  rt : Rt.t;
  index : (int, int) Hashtbl.t;  (** each global's place in [globals], by its id *)
  mutable globals : V.t Lazy.t array;
}

let new_scope () = { slots = Hashtbl.create 16; size = 0 }

let local sc (v : Ir.var) =
  let i = sc.size in
  sc.size <- i + 1;
  Hashtbl.replace sc.slots v.id (Local i);
  i

let slot sc (v : Ir.var) =
  match Hashtbl.find_opt sc.slots v.id with
  | Some s -> s
  | None -> Mori_diag.Ice.fail "Eval.slot: `%s/%d` is not in scope" v.name v.id

let read sc v : V.frame -> V.t =
  match slot sc v with Local i -> fun f -> f.locals.(i) | Free j -> fun f -> f.free.(j)

let literal : Ir.lit -> V.t = function
  | Int n -> Int n
  | Sized (s, n) -> Sized (s, n)
  | Float f -> Float f
  | Bool b -> Bool b
  | String s -> Str s
  | Duration n -> Duration n
  | Unit -> Unit
  | Big digits -> Big (Z.of_string digits)
  | Decimal text -> (
      match Decimal.of_string text with
      | Some d -> Decimal d
      | None -> Mori_diag.Ice.fail "Eval.literal: `%s` is not a decimal" text)

(* Whether [e] returns from its own function: a [Return] outside any nested lambda. *)
let rec returns (e : Ir.expr) =
  match e.e with
  | Return _ -> true
  | Lam _ | Lit _ | Var _ | Global _ | Break | Continue -> false
  | App { fn; args } -> returns fn || List.exists returns args
  | Prim { args; _ } | Construct { args; _ } | Record { fields = args; _ } | Tuple args ->
      List.exists returns args
  | Let { value; body; _ } | Let_mut { value; body; _ } -> returns value || returns body
  | Let_rec { bindings; body } -> List.exists (fun (_, v) -> returns v) bindings || returns body
  | Assign { value; _ } -> returns value
  | Seq (a, b) -> returns a || returns b
  | If { cond; then_; else_ } -> returns cond || returns then_ || returns else_
  | Field { target; _ } | Proj { target; _ } | Panic target -> returns target
  | Update { target; value; _ } -> returns target || returns value
  | Switch { scrutinee; cases; default } ->
      returns scrutinee
      || List.exists (fun (_, b) -> returns b) cases
      || Option.fold ~none:false ~some:returns default
  | Join { handler; body; _ } -> returns handler || returns body
  | Jump { args; _ } -> List.exists returns args
  | For { collection; body; _ } -> returns collection || returns body

(** Calls a function value from [site], for a primitive or the runtime. Each call is noted in the
    run's state while it runs, so a crash can say what it was inside (Rt). *)
let apply (st : Rt.state) site (callee : V.t) (args : V.t array) =
  match callee with
  | Closure c ->
      let locals = Array.make (max c.frame_size 1) V.Unit in
      Array.blit args 0 locals 0 (Array.length args);
      Rt.enter st site c.name false;
      let v = c.code.run { locals; free = c.captured } in
      Rt.leave st;
      v
  | Native n ->
      Rt.enter st site n.name true;
      let v = n.fn args in
      Rt.leave st;
      v
  | v -> V.wrong "a function" v

let rec compile (ev : t) (sc : scope) (e : Ir.expr) : V.frame -> V.t =
  let compile = compile ev sc in
  match e.e with
  | Lit l ->
      let v = literal l in
      fun _ -> v
  | Var v -> read sc v
  | Global g -> (
      match Hashtbl.find_opt ev.index g.gid with
      | Some i -> fun _ -> Lazy.force ev.globals.(i)
      | None -> Mori_diag.Ice.fail "Eval.compile: global `%s` was never defined" g.gname)
  | Lam { params; body; name } -> lambda ev sc e ~params ~body ~name
  | App { fn; args } -> call ev sc e.span fn args
  | Prim { prim; args } -> Prims.compile ev.rt prim e.span (List.map compile args)
  | Let { var; value; body } | Let_mut { var; value; body } ->
      let value = compile value in
      let i = local sc var in
      let body = compile body in
      fun f ->
        f.locals.(i) <- value f;
        body f
  | Let_rec { bindings; body } -> let_rec ev sc bindings body
  | Assign { var; value } -> (
      let value = compile value in
      match slot sc var with
      | Local i ->
          fun f ->
            f.locals.(i) <- value f;
            V.Unit
      | Free _ ->
          Mori_diag.Ice.fail "Eval.compile: a function assigns `%s`, which it captured" var.name)
  | Seq (a, b) ->
      let a = compile a and b = compile b in
      fun f ->
        ignore (a f);
        b f
  | If { cond; then_; else_ } ->
      let cond = compile cond and then_ = compile then_ and else_ = compile else_ in
      fun f -> if V.to_bool (cond f) then then_ f else else_ f
  | Construct { con; args } ->
      let args = Array.of_list (List.map compile args) in
      let tag = con.tag and name = con.con_name in
      if args = [||] then
        let v = V.Con { tag; name; args = [||] } in
        fun _ -> v
      else fun f -> V.Con { tag; name; args = Array.map (fun a -> a f) args }
  | Record { type_name; fields } ->
      let fields = Array.of_list (List.map compile fields) in
      fun f -> V.Record { type_name; fields = Array.map (fun a -> a f) fields }
  | Tuple es ->
      let es = Array.of_list (List.map compile es) in
      fun f -> V.Tuple (Array.map (fun a -> a f) es)
  | Field { target; index; name = _ } -> (
      let target = compile target in
      fun f -> match target f with Record r -> r.fields.(index) | v -> V.wrong "a record" v)
  | Update { target; index; value; name = _ } -> (
      let target = compile target and value = compile value in
      fun f ->
        match target f with
        | Record r ->
            let fields = Array.copy r.fields in
            fields.(index) <- value f;
            Record { r with fields }
        | v -> V.wrong "a record" v)
  | Proj { target; index } -> (
      let target = compile target in
      fun f ->
        match target f with
        | Tuple a -> a.(index)
        | Con c -> c.args.(index)
        | v -> V.wrong "a tuple or a constructor" v)
  | Switch { scrutinee; cases; default } -> switch ev sc scrutinee cases default
  | Join { label; params; handler; body } -> (
      let body = compile body in
      let slots = Array.of_list (List.map (local sc) params) in
      let handler = compile handler in
      fun f ->
        try body f
        with V.Jump (l, args) when l = label ->
          Array.iteri (fun k i -> f.locals.(i) <- args.(k)) slots;
          handler f)
  | Jump { label; args } ->
      let args = Array.of_list (List.map compile args) in
      fun f -> raise (V.Jump (label, Array.map (fun a -> a f) args))
  | For { var; collection; body } -> loop ev sc var collection body
  | Break -> fun _ -> raise V.Break
  | Continue -> fun _ -> raise V.Continue
  | Return value ->
      let value = compile value in
      fun f -> raise (V.Return (value f))
  | Panic message ->
      let message = compile message in
      let at = e.span in
      fun f -> V.crash at "%s" (V.to_string (message f))

(* A function value: its captured variables are copied from the frame it is made in. One
   that captures nothing is made once. *)
and lambda ev sc lam ~params ~body ~name =
  let free = Ir.free_vars lam in
  let inner = new_scope () in
  List.iter (fun v -> ignore (local inner v)) params;
  List.iteri (fun j (v : Ir.var) -> Hashtbl.replace inner.slots v.id (Free j)) free;
  let code = compile ev inner body in
  let run = if returns body then fun f -> try code f with V.Return v -> v else code in
  let arity = List.length params and frame_size = inner.size in
  let code = { V.run } in
  match free with
  | [] ->
      let v = V.Closure { arity; frame_size; captured = [||]; code; name } in
      fun _ -> v
  | _ ->
      let captures = Array.of_list (List.map (read sc) free) in
      fun f ->
        V.Closure { arity; frame_size; captured = Array.map (fun c -> c f) captures; code; name }

(* A call fills the callee's new frame with the arguments directly, and is noted while it
   runs, after its arguments are evaluated, since they belong to the caller. *)
and call ev sc site fn args =
  let fn = compile ev sc fn in
  let args = Array.of_list (List.map (compile ev sc) args) in
  let n = Array.length args in
  let st = ev.rt.st in
  fun f ->
    match fn f with
    | Closure c ->
        let locals = Array.make (max c.frame_size 1) V.Unit in
        for i = 0 to n - 1 do
          locals.(i) <- args.(i) f
        done;
        Rt.enter st site c.name false;
        let v = c.code.run { locals; free = c.captured } in
        Rt.leave st;
        v
    | Native nat ->
        let args = Array.map (fun a -> a f) args in
        Rt.enter st site nat.name true;
        let v = nat.fn args in
        Rt.leave st;
        v
    | v -> V.wrong "a function" v

(* Recursive functions: each is made, then each one's captured copy of the others is set,
   since none existed when it was made. *)
and let_rec ev sc bindings body =
  let slots = List.map (fun (v, _) -> local sc v) bindings in
  let makers = List.map (fun (_, value) -> compile ev sc value) bindings in
  let rec_ids = List.map (fun ((v : Ir.var), _) -> v.id) bindings in
  let frees = List.map (fun (_, value) -> Ir.free_vars value) bindings in
  let body = compile ev sc body in
  fun f ->
    let made =
      List.map2
        (fun i make ->
          let v = make f in
          f.locals.(i) <- v;
          v)
        slots makers
    in
    List.iter2
      (fun v free ->
        match v with
        | V.Closure c ->
            List.iteri
              (fun j (w : Ir.var) ->
                match List.find_index (( = ) w.id) rec_ids with
                | Some k -> c.captured.(j) <- List.nth made k
                | None -> ())
              free
        | v -> V.wrong "a function" v)
      made frees;
    body f

and switch ev sc scrutinee cases default =
  let scrutinee = compile ev sc scrutinee in
  let compiled = List.map (fun (t, body) -> (t, compile ev sc body)) cases in
  let default = Option.map (compile ev sc) default in
  let otherwise f =
    match default with Some d -> d f | None -> Mori_diag.Ice.fail "Eval.switch: no case matched"
  in
  let tags =
    List.filter_map
      (fun ((t : Ir.test), body) -> match t with Tag c -> Some (c.tag, body) | Lit _ -> None)
      compiled
  in
  if List.length tags = List.length compiled then begin
    (* Constructors dispatch on their tag through a table. *)
    let size = List.fold_left (fun m (t, _) -> max m (t + 1)) 0 tags in
    let table = Array.make size otherwise in
    List.iter (fun (t, body) -> table.(t) <- body) tags;
    fun f ->
      match scrutinee f with
      | Con c -> if c.tag < size then table.(c.tag) f else otherwise f
      | v -> V.wrong "a constructor" v
  end
  else
    let lits =
      List.map
        (fun ((t : Ir.test), body) ->
          match t with
          | Lit l -> (literal l, body)
          | Tag _ -> Mori_diag.Ice.fail "Eval.switch: a switch mixes tags and literals")
        compiled
    in
    fun f ->
      let v = scrutinee f in
      match List.find_opt (fun (l, _) -> Compare.equal l v) lits with
      | Some (_, body) -> body f
      | None -> otherwise f

(* A `for` loop over a list, a range or a map's entries. *)
and loop ev sc var collection body =
  let collection = compile ev sc collection in
  let i = local sc var in
  let body = compile ev sc body in
  let step f v =
    f.V.locals.(i) <- v;
    try ignore (body f) with V.Continue -> ()
  in
  fun f ->
    (try
       match collection f with
       | List xs -> Array.iter (step f) xs
       | Range { start; stop } ->
           let n = ref start in
           while !n < stop do
             step f (V.Int !n);
             n := Int64.succ !n
           done
       | Map m -> Array.iteri (fun k key -> step f (V.Tuple [| key; m.values.(k) |])) m.keys
       | v -> V.wrong "a list, a range or a map" v
     with V.Break -> ());
    V.Unit

(** {1 Running} *)

(* Makes the program's globals ready, each computed the first time it is read, and gives
   back a function that runs an expression among them. *)

(** Compiles [program] and runs it. *)
let load (rt : Rt.t) (program : Ir.program) =
  let ev = { rt; index = Hashtbl.create 256; globals = [||] } in
  rt.st.apply <- apply rt.st;
  List.iteri (fun i ((g : Ir.global), _) -> Hashtbl.replace ev.index g.gid i) program.defs;
  let codes =
    List.map
      (fun (_, e) ->
        let sc = new_scope () in
        let code = compile ev sc e in
        (code, sc.size))
      program.defs
  in
  ev.globals <-
    Array.of_list
      (List.map
         (fun (code, size) ->
           lazy (code { V.locals = Array.make (max size 1) V.Unit; free = [||] }))
         codes);
  fun e ->
    let sc = new_scope () in
    let code = compile ev sc e in
    code { V.locals = Array.make (max sc.size 1) V.Unit; free = [||] }

(** Runs the program's [main]. *)
let run rt (program : Ir.program) = ignore (load rt program program.main)
