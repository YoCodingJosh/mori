(* The interpreter. Core is compiled once to OCaml closures, each taking the frame of the
   function it runs in, then run; this is faster than walking the tree with an environment
   map, because every variable is resolved to a slot before the program starts.

   A function's frame holds its parameters and the variables its body binds, each in its
   own slot, and the values it captured, which were copied when the function value was
   made (D0043). A global is computed the first time it is read. Leaving early is an OCaml
   exception: [return] to the innermost function, [break] and [continue] to the innermost
   loop, and a jump to its join point. A [return] in tail position is only its value, and
   a function or loop with nothing to catch sets up no handler. A global function's call
   to itself in tail position starts its body again in the same frame, so recursion, the
   language's loop of unknown length, runs in constant stack (D0020).

   Every call and loop step counts towards the running process's slice, so a busy actor
   lets the others run (Rt.tick). A spawn, a send and a wait for a reply go to the
   scheduler (Sched), and a program runs as its main process. *)

open Mori_core
module V = Value

type slot = Local of int | Free of int

type scope = {
  slots : (int, slot) Hashtbl.t;  (** each variable's slot, by its id *)
  itself : itself option;  (** the global function this is the body of, if any *)
  mutable size : int;  (** how many locals the frame needs so far *)
  mutable returns : bool;  (** whether the code so far returns other than in tail position *)
  mutable breaks : bool;  (** whether the innermost loop's body so far has a [break] *)
  mutable continues : bool;  (** ... or a [continue] *)
  mutable restarts : bool;  (** whether the code so far calls [itself] in tail position *)
}

(* A global function, which its own body may call in tail position. Its parameters are its
   frame's first [arity] slots. *)
and itself = { gid : int; arity : int }

(* A global's value, computed the first time it is read. A [Lazy.t] would do, but forcing
   one is a C call, and a global is read at every call of a top-level function. *)
type cell = { mutable state : state }
and state = Ready of V.t | Waiting of (unit -> V.t) | Computing

type t = {
  rt : Rt.t;
  index : (int, int) Hashtbl.t;  (** each global's place in [cells], by its id *)
  mutable cells : cell array;
  behaviors : (int, Proc.behavior) Hashtbl.t;  (** each actor's code, by its global's id *)
}

let new_scope ?itself () =
  {
    slots = Hashtbl.create 16;
    itself;
    size = 0;
    returns = false;
    breaks = false;
    continues = false;
    restarts = false;
  }

(* Whether [g] is the function whose body [sc] is. *)
let calls_itself sc (g : Ir.global) = match sc.itself with Some f -> f.gid = g.gid | None -> false

(* A constant whose value reads itself, through a function it calls, has none; the design
   computes constants while compiling, where this will be an error. *)
let force (cell : cell) ~name ~at =
  match cell.state with
  | Ready v -> v
  | Computing -> V.crash at "`%s` is read while its value is being computed" name
  | Waiting init -> (
      cell.state <- Computing;
      match init () with
      | v ->
          cell.state <- Ready v;
          v
      | exception e ->
          cell.state <- Waiting init;
          raise e)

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
  | Int n -> V.int64 n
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
  | Type _ -> Mori_diag.Ice.fail "Eval.literal: a type outside `Mori.eval`'s call"

(* [e], with each [Return] in tail position replaced by the value it returns: leaving
   from there is the same as finishing, so it needs no exception. A call to the function
   itself there becomes a [Return] instead, which [compile] turns into starting the body
   again, as it does for one anywhere else. *)
let rec untail sc (e : Ir.expr) : Ir.expr =
  let untail = untail sc in
  let k e' = { e with e = e' } in
  match e.e with
  | Return value -> untail value
  | App { fn = { e = Global g; _ }; _ } when calls_itself sc g -> k (Return e)
  | If r -> k (If { r with then_ = untail r.then_; else_ = untail r.else_ })
  | Let r -> k (Let { r with body = untail r.body })
  | Let_mut r -> k (Let_mut { r with body = untail r.body })
  | Let_rec r -> k (Let_rec { r with body = untail r.body })
  | Seq (a, b) -> k (Seq (a, untail b))
  | Switch r ->
      k
        (Switch
           {
             r with
             cases = List.map (fun (t, body) -> (t, untail body)) r.cases;
             default = Option.map untail r.default;
           })
  | Join r -> k (Join { r with handler = untail r.handler; body = untail r.body })
  | Lit _ | Var _ | Global _ | Lam _ | App _ | Prim _ | Assign _ | Construct _ | Record _ | Tuple _
  | Field _ | Update _ | Proj _ | Jump _ | For _ | Break | Continue | Panic _ | Spawn _ | Send _ ->
      e

(* Runs closure [c] on a frame holding [locals], noting the call while it runs (Rt). *)
let run_closure st site (c : V.closure) locals =
  Rt.enter st site c.callee;
  Rt.tick st;
  let v = c.code.run { locals; free = c.captured } in
  Rt.leave st;
  v

let run_native st site name fn args =
  Rt.enter st site (Rt.native st name);
  Rt.work st Rt.units_per_step;
  let v = fn args in
  Rt.leave st;
  v

(** Calls a function value from [site], for a primitive or the runtime. Each call is noted in the
    run's state while it runs, so a crash can say what it was inside (Rt). *)
let apply (st : Rt.state) site (callee : V.t) (args : V.t array) =
  match callee with
  | Closure c -> run_closure st site c (Locals.with_args c.frame_size args)
  | Native n -> run_native st site n.name n.fn args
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
      | Some i -> (
          let cell = ev.cells.(i) and name = g.gname and at = e.span in
          fun _ ->
            match cell.state with Ready v -> v | Waiting _ | Computing -> force cell ~name ~at)
      | None -> Mori_diag.Ice.fail "Eval.compile: global `%s` was never defined" g.gname)
  | Lam { params; body; name } -> lambda ev sc e ~params ~body ~name
  | App { fn; args } -> call ev sc e.span fn args
  | Prim { prim; args = { e = Lit (Type { ty; here }); _ } :: args } when prim = Lexpr.eval_prim ->
      let interp =
        { Sandbox.load; prepare = (fun rt program -> prepare rt program program.main) }
      in
      Sandbox.compile ev.rt e.span ~interp ~returns:ty ~here (List.map compile args)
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
      let cond = test ev sc cond and then_ = compile then_ and else_ = compile else_ in
      fun f -> if cond f then then_ f else else_ f
  | Construct { con; args } ->
      let args = Array.of_list (List.map compile args) in
      let tag = con.tag and name = con.con_name in
      if args = [||] then
        let v = V.Con { tag; name; args = [||] } in
        fun _ -> v
      else fun f -> V.Con { tag; name; args = Array.map (fun a -> a f) args }
  | Record { type_name; fields; floats } ->
      let fields = Array.of_list (List.map compile fields) in
      fun f -> V.Record { type_name; fields = Array.map (fun a -> a f) fields; floats }
  | Tuple es ->
      let es = Array.of_list (List.map compile es) in
      fun f -> V.Tuple (Array.map (fun a -> a f) es)
  | Field { target; index; name = _; ty = _; float = _ } -> (
      let target = compile target in
      fun f -> match target f with Record r -> r.fields.(index) | v -> V.wrong "a record" v)
  | Update { target; index; value; name = _; float = _ } -> (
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
  | Break ->
      sc.breaks <- true;
      fun _ -> raise V.Break
  | Continue ->
      sc.continues <- true;
      fun _ -> raise V.Continue
  | Return value -> return_ ev sc value
  | Panic message ->
      let message = compile message in
      let at = e.span in
      fun f -> V.crash at "%s" (V.to_string (message f))
  | Spawn { actor; args } -> (
      let args = Array.of_list (List.map compile args) in
      match Hashtbl.find_opt ev.behaviors actor.gid with
      | Some b -> fun f -> Life.spawn ev.rt b (Array.map (fun a -> a f) args)
      | None -> Mori_diag.Ice.fail "Eval.compile: actor `%s` was never defined" actor.gname)
  | Send { target; message; args; limit; reply } ->
      send ev sc e.span ~target ~message ~args ~limit reply

(* A message to an actor: the target, then the arguments, are computed first. A call waits for
   its reply, and a failed one crashes the sender with the actor, message and reason. *)
and send ev sc at ~target ~message ~args ~limit reply =
  let target = compile ev sc target in
  let args = Array.of_list (List.map (compile ev sc) args) in
  let limit = Option.map (compile ev sc) limit in
  let rt = ev.rt in
  let values f =
    let t = target f in
    (t, Array.map (fun a -> a f) args)
  in
  let call f =
    let t, args = values f in
    let limit =
      Option.map
        (fun limit -> match limit f with V.Duration ns -> ns | v -> V.wrong "a Duration" v)
        limit
    in
    (match reply with Call | Try -> Sched.no_wait rt ~at | Cast | Async -> ());
    Sched.call rt ~at ?limit t message args
  in
  match reply with
  | Cast ->
      fun f ->
        let t, args = values f in
        Sched.cast rt ~at t message args;
        V.Unit
  | Call -> (
      fun f ->
        let reply = call f in
        match Sched.await rt ~at reply with
        | Ok v -> v
        | Error e -> V.crash at "%s" (Sched.failure reply e))
  | Try -> (
      fun f ->
        match Sched.await rt ~at (call f) with
        | Ok v -> V.ok v
        | Error e -> V.err (V.call_error_value e))
  | Async -> fun f -> V.Task (call f)

(* [return value] where it is not the body's last step. A value computed in steps returns
   from each place it finishes, so one that finishes with a call to the function itself
   starts it again, as [return f(let x = ...; g(x))] does in [f]; any other value leaves
   by exception. *)
and return_ ev sc (value : Ir.expr) =
  let k e = compile ev sc { value with e } in
  let ret (e : Ir.expr) = { e with e = Ir.Return e } in
  match value.e with
  | App { fn = { e = Global g; _ }; args } when calls_itself sc g -> restart ev sc args
  | Let r -> k (Let { r with body = ret r.body })
  | Let_mut r -> k (Let_mut { r with body = ret r.body })
  | Let_rec r -> k (Let_rec { r with body = ret r.body })
  | Seq (a, b) -> k (Seq (a, ret b))
  | If r -> k (If { r with then_ = ret r.then_; else_ = ret r.else_ })
  | Switch r ->
      k
        (Switch
           {
             r with
             cases = List.map (fun (t, body) -> (t, ret body)) r.cases;
             default = Option.map ret r.default;
           })
  | Join r -> k (Join { r with handler = ret r.handler; body = ret r.body })
  | Lit _ | Var _ | Global _ | Lam _ | App _ | Prim _ | Assign _ | Construct _ | Record _ | Tuple _
  | Field _ | Update _ | Proj _ | Jump _ | For _ | Break | Continue | Return _ | Panic _ | Spawn _
  | Send _ ->
      sc.returns <- true;
      let value = compile ev sc value in
      fun f -> raise (V.Return (value f))

(* [return f(...)] inside [f], wherever it is: every argument is computed first, since
   each may read the parameters, then they become the parameters, and the body starts
   again. Nothing after the call is waiting for its value, so its frame is not needed. *)
and restart ev sc args =
  let arity =
    match sc.itself with
    | Some f when f.arity = List.length args -> f.arity
    | Some _ | None -> Mori_diag.Ice.fail "Eval.restart: a call to itself with another arity"
  in
  sc.restarts <- true;
  let args = Array.of_list (List.map (compile ev sc) args) in
  fun f ->
    let values = Array.map (fun a -> a f) args in
    Array.blit values 0 f.locals 0 arity;
    raise_notrace V.Restart

(* A function value: its captured variables are copied from the frame it is made in. One
   that captures nothing is made once. [itself] names the global it is the value of. *)
and lambda ?itself ev sc lam ~params ~body ~name =
  let free = Ir.free_vars lam in
  let inner =
    new_scope ?itself:(Option.map (fun gid -> { gid; arity = List.length params }) itself) ()
  in
  List.iter (fun v -> ignore (local inner v)) params;
  List.iteri (fun j (v : Ir.var) -> Hashtbl.replace inner.slots v.id (Free j)) free;
  let code = compile ev inner (untail inner body) in
  (* A handler only for what the body raises: OCaml's handler calls [again] in tail
     position, so a restart grows no stack. *)
  let run =
    match (inner.returns, inner.restarts) with
    | false, false -> code
    | true, false -> ( fun f -> try code f with V.Return v -> v)
    | false, true ->
        let st = ev.rt.st in
        let rec again f =
          match code f with
          | v -> v
          | exception V.Restart ->
              Rt.tick st;
              again f
        in
        again
    | true, true ->
        let st = ev.rt.st in
        let rec again f =
          match code f with
          | v -> v
          | exception V.Return v -> v
          | exception V.Restart ->
              Rt.tick st;
              again f
        in
        again
  in
  let arity = List.length params and frame_size = Int.max inner.size 1 in
  let callee = Rt.callee ev.rt.st name in
  let code = { V.run } in
  match free with
  | [] ->
      let v = V.Closure { arity; frame_size; captured = [||]; code; name; callee } in
      fun _ -> v
  | _ ->
      let captures = Array.of_list (List.map (read sc) free) in
      fun f ->
        V.Closure
          { arity; frame_size; captured = Array.map (fun c -> c f) captures; code; name; callee }

(* A call makes the callee's frame with the arguments already in it (Locals), and is noted
   while it runs, after its arguments are evaluated, since they belong to the caller. *)
and call ev sc site fn args =
  let fn = compile ev sc fn in
  let args = Array.of_list (List.map (compile ev sc) args) in
  let st = ev.rt.st in
  let site = Rt.site st site in
  let other f callee =
    match callee with
    | V.Native nat -> run_native st site nat.name nat.fn (Array.map (fun a -> a f) args)
    | v -> V.wrong "a function" v
  in
  match args with
  | [| a |] -> (
      fun f ->
        match fn f with
        | Closure c ->
            let x = a f in
            run_closure st site c (Locals.with1 c.frame_size x)
        | callee -> other f callee)
  | [| a; b |] -> (
      fun f ->
        match fn f with
        | Closure c ->
            let x = a f in
            let y = b f in
            run_closure st site c (Locals.with2 c.frame_size x y)
        | callee -> other f callee)
  | [| a; b; d |] -> (
      fun f ->
        match fn f with
        | Closure c ->
            let x = a f in
            let y = b f in
            let z = d f in
            run_closure st site c (Locals.with3 c.frame_size x y z)
        | callee -> other f callee)
  | args -> (
      fun f ->
        match fn f with
        | Closure c ->
            let locals = Locals.make c.frame_size in
            Array.iteri (fun i a -> locals.(i) <- a f) args;
            run_closure st site c locals
        | callee -> other f callee)

(* A condition, as an OCaml [bool]: `&&` and `||` are [If]s, and a comparison tests its
   operands directly, so no [Bool] is made on the way. *)
and test ev sc (e : Ir.expr) : V.frame -> bool =
  let any () =
    let code = compile ev sc e in
    fun f -> match code f with V.Bool b -> b | v -> V.wrong "a Bool" v
  in
  match e.e with
  | Lit (Bool b) -> fun _ -> b
  | If { cond; then_; else_ } ->
      let cond = test ev sc cond and then_ = test ev sc then_ and else_ = test ev sc else_ in
      fun f -> if cond f then then_ f else else_ f
  | Prim { prim; args } -> (
      match Prims.test ev.rt.st ~value:(compile ev sc) ~test:(test ev sc) prim args with
      | Some code -> code
      | None -> any ())
  | Lit _ | Var _ | Global _ | Lam _ | App _ | Let _ | Let_rec _ | Let_mut _ | Assign _ | Seq _
  | Construct _ | Record _ | Tuple _ | Field _ | Update _ | Proj _ | Switch _ | Join _ | Jump _
  | For _ | Break | Continue | Return _ | Panic _ | Spawn _ | Send _ ->
      any ()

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
  (* A [break] or [continue] in the body is this loop's; the enclosing loop's flags wait. *)
  let breaks = sc.breaks and continues = sc.continues in
  sc.breaks <- false;
  sc.continues <- false;
  let body = compile ev sc body in
  let body_breaks = sc.breaks and body_continues = sc.continues in
  sc.breaks <- breaks;
  sc.continues <- continues;
  let st = ev.rt.st in
  let step =
    if body_continues then (fun f v ->
      f.V.locals.(i) <- v;
      Rt.tick st;
      try ignore (body f) with V.Continue -> ())
    else fun f v ->
      f.V.locals.(i) <- v;
      Rt.tick st;
      ignore (body f)
  in
  let run f =
    match collection f with
    | V.List xs -> Pvec.iter (step f) xs
    | Range _ as r -> (
        (* Through the last element, never past it, which may be [Int]'s largest. In OCaml's
           ints when both ends fit them, as nearly every range's do; OCaml's [for] stops at its
           end without stepping past it. *)
        match V.range_ends r with
        | None -> ()
        | Some (first, last) -> (
            match (V.int64 first, V.int64 last) with
            | Int first, Int last ->
                for n = first to last do
                  step f (V.Int n)
                done
            | _ ->
                let rec from n =
                  step f (V.int64 n);
                  if n <> last then from (Int64.succ n)
                in
                from first))
    | Map m -> Vmap.iter (fun key value -> step f (V.Tuple [| key; value |])) m
    | v -> V.wrong "a list, a range or a map" v
  in
  if body_breaks then (fun f ->
    (try run f with V.Break -> ());
    V.Unit)
  else fun f ->
    run f;
    V.Unit

(** {1 Running} *)

(* [program]'s C functions, which call the library the `mori` command loaded (D0122). Code that
   cannot call C, as comptime code cannot, has its calls refused before it runs (No_c). *)
and c_functions (rt : Rt.t) (program : Ir.program) =
  match (program.externs, program.pointer_fns, rt.st.c) with
  | [], [], _ -> []
  | externs, pointer_fns, Some lib -> C_calls.functions rt.st lib externs pointer_fns
  | _ :: _, _, None | [], _ :: _, None ->
      Mori_diag.Ice.fail "Eval.c_functions: C reached a run that loaded none, which No_c refuses"

(** Compiles [program] in [rt], making its globals ready, each computed the first time it is read,
    and gives back what compiles an expression among them, giving what runs it. `Mori.eval` runs a
    plugin's code with it in a process of the plugin's own (Sandbox). *)
and prepare (rt : Rt.t) (program : Ir.program) : Ir.expr -> unit -> V.t =
  let ev = { rt; index = Hashtbl.create 256; cells = [||]; behaviors = Hashtbl.create 8 } in
  (* Each actor's record exists before any code is compiled, so a spawn holds it. *)
  List.iter
    (fun ((g : Ir.global), (a : Ir.actor)) ->
      Hashtbl.replace ev.behaviors g.gid
        {
          Proc.name = a.actor_name;
          init = V.Unit;
          at_once = None;
          handlers = Hashtbl.create 8;
          takes_down = a.takes_down;
        })
    program.actors;
  rt.st.apply <- apply rt.st;
  List.iteri (fun i ((g : Ir.global), _) -> Hashtbl.replace ev.index g.gid i) program.defs;
  (* The C functions follow the definitions, ready at once (D0122). *)
  let c = c_functions rt program in
  let defined = List.length program.defs in
  List.iteri (fun i ((g : Ir.global), _) -> Hashtbl.replace ev.index g.gid (defined + i)) c;
  (* The cells exist before any code is compiled, so a read holds its global's cell. *)
  ev.cells <-
    Array.of_list
      (List.map (fun _ -> { state = Computing }) program.defs
      @ List.map (fun (_, f) -> { state = Ready f }) c);
  let top ?(defines : Ir.global option) (e : Ir.expr) =
    let sc = new_scope () in
    let code =
      match (e.e, defines) with
      (* Only a function that is the global's value: its body's call to the global is a
         call to itself. *)
      | Lam { params; body; name }, Some g -> lambda ~itself:g.gid ev sc e ~params ~body ~name
      | ( ( Lit _ | Var _ | Global _ | Lam _ | App _ | Prim _ | Let _ | Let_rec _ | Let_mut _
          | Assign _ | Seq _ | If _ | Construct _ | Record _ | Tuple _ | Field _ | Update _ | Proj _
          | Switch _ | Join _ | Jump _ | For _ | Break | Continue | Return _ | Panic _ | Spawn _
          | Send _ ),
          _ ) ->
          compile ev sc e
    in
    fun () ->
      try code { V.locals = Locals.make (Int.max sc.size 1); free = [||] }
      with V.Return _ ->
        Mori_diag.Ice.fail
          "Eval.prepare: a `return` left a top-level expression, which E0106 rules out"
  in
  List.iteri (fun i (g, e) -> ev.cells.(i).state <- Waiting (top ~defines:g e)) program.defs;
  List.iter
    (fun ((g : Ir.global), (a : Ir.actor)) ->
      let b = Hashtbl.find ev.behaviors g.gid in
      b.init <- top a.init ();
      List.iter
        (fun (h : Ir.handler) -> Hashtbl.replace b.handlers h.message (top h.code ()))
        a.handlers)
    program.actors;
  fun e -> top e

(** Compiles [program], and gives back a function that runs an expression among its globals as a
    program's main process, with the actors it spawns (Sched). *)
and load (rt : Rt.t) (program : Ir.program) =
  let top = prepare rt program in
  fun e -> Sched.main rt (top e)

(** Runs the program's [main]. *)
let run rt (program : Ir.program) = ignore (load rt program program.main)
