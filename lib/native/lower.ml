(* Core to Nir. Each Core expression is converted with a continuation saying what to do
   with its value: return it from the function ([Tail]), or build the rest of the code
   around the variable holding it ([K]). An expression with several ways out, such as an
   `if` in the middle of a computation, sends each to a join point that runs the rest
   once, so no code is copied.

   A Core `var` is a new variable at each assignment. Every join point carries the `var`s
   in scope as parameters, so after an `if` or a loop the code reads whichever value the
   path taken left. A closure copies the values it captures when it is made (D0043), and
   is lifted to a top-level function that reads them from the closure. A local recursive
   function is lifted too, with those values as extra parameters, so it can call itself
   directly and no closure refers to itself (design: Memory and runtime).

   Only the definitions the program reaches are lowered, so an unused prelude function
   that needs something the backend lacks does not stop a build. Anything the backend
   cannot compile yet is reported once, as E0108, at its first use.

   An actor (M17) is a global holding its behavior, a tuple the runtime reads: its name,
   whether it takes `down`, and closures that start it and handle each of its messages. Each
   closure's function takes the header's values, and a handler's the message's, packed in a
   tuple, and calls the actor's own code with them. A spawn and a send are primitives
   (rt_proc.c). In a program that spawns actors, every call and loop step counts towards the
   running process's slice, as the interpreter counts them. *)

open Mori_diag
module Ir = Mori_core.Ir
module Ints = Map.Make (Int)

(** {1 Context} *)

type binding =
  | Value of Nir.var
  | Known of { fn : int; extra : Nir.var list }
      (** a lifted local recursive function, called with [extra] before its arguments *)

type cont = Tail | K of (env -> Nir.var -> Nir.body)

and env = {
  bind : binding Ints.t;  (** each Core variable in scope, by id *)
  muts : int list;  (** the Core `var`s in scope, by id, oldest first *)
  loop : loop option;  (** the innermost loop *)
  labels : (int * int list) Ints.t;
      (** each Core join label's Nir label and the `var`s it carries *)
  self : self option;  (** the function this is the body of, which it may call in tail position *)
  where : string option;  (** the source function this is in, for crash sites *)
  via : Span.t option;
      (** where the program's own code first reached the definition being lowered, for reporting
          what the backend lacks inside code the program did not write *)
}

and loop = { break_ : int; next : int; carried : int list }
and self = Self_global of int | Self_local of int

type lifted = { extras : int; arity : int }

(* Where something the backend lacks was first met, and how. *)
type missed = {
  at : Span.t;
  prim : string option;  (** the primitive met there, when what is missing is a family of them *)
  indirect : bool;  (** whether [at] is where the program reached code it did not write *)
}

type ctx = {
  position : Span.t -> string;
  release : bool;  (** a release build, whose `dbg` calls give their values and write nothing *)
  written : Span.t -> bool;  (** whether a span is in the program's own text *)
  mutable next_var : int;
  mutable next_label : int;
  mutable next_fn : int;
  fns : (int, Nir.fn) Hashtbl.t;
  shapes : (int, lifted) Hashtbl.t;  (** each lifted local function's extras and arity *)
  wrappers : (int, int) Hashtbl.t;  (** the closure code made for each lifted local function *)
  fn_of_global : (int, int) Hashtbl.t;  (** a function definition's index, by its global's id *)
  c_functions : (int, Prim_table.entry) Hashtbl.t;
      (** each C function's wrapper, which a call of it calls, by its global's id (D0054) *)
  value_of_global : (int, int) Hashtbl.t;  (** a constant's index, by its global's id *)
  names : (int, string) Hashtbl.t;  (** each Core variable's name, by id *)
  core_statics : (int, Nir.static) Hashtbl.t;  (** what each Core variable's type says, by id *)
  statics : (int, Nir.static) Hashtbl.t;  (** what Core's types say of each Nir variable *)
  mutable globals : Nir.global list;
  missing : (string, missed) Hashtbl.t;  (** what the backend lacks, at its first use *)
  behaviors : (int, int) Hashtbl.t;  (** each actor's behavior's global, by the actor's id *)
  ticks : bool;  (** whether calls and loop steps count, as they do once a program spawns *)
}

let fresh ctx name =
  let id = ctx.next_var in
  ctx.next_var <- id + 1;
  { Nir.id; name }

(* What a Core type says about its values, for Rep and Emit: whether they are integers, `Float`s,
   never blocks, `String`s, lists of one of these, or made of other values. An opaque type's
   value is the one it wraps, and a built-in type's may be a `Float`, as a `CFloat` is. *)
let rec static_of_ty (t : Mori_types.Ty.t) : Nir.static =
  let prelude (d : Mori_resolve.Def.t) name = d.name = name && d.module_path = "std/prelude" in
  let integer (d : Mori_resolve.Def.t) =
    if d.module_path = "std/prelude" then List.assoc_opt d.name (("Int", None) :: Prim_table.widths)
    else None
  in
  match Mori_types.Ty.repr t with
  | Con (d, []) when Option.is_some (integer d) -> (
      match Option.join (integer d) with Some s -> S_sized s | None -> S_int)
  | Con (d, []) when prelude d "Float" -> S_float
  | Con (d, []) when prelude d "Bool" -> S_immediate
  | Con (d, []) when prelude d "String" -> S_string
  | Tuple [] -> S_immediate
  | Con (d, [ e ]) when prelude d "List" -> S_list (static_of_ty e)
  | Con ({ kind = Type { opaque = false; built_in = false; _ }; _ }, _) | Tuple (_ :: _) | Fn _ ->
      S_compound
  | Con _ | Var _ | Param _ | Error -> S_other

(* Notes what [nv] is known to hold. A variable bound to several Core variables keeps the
   most that any says, since all of them name its one value. *)
let note ctx (nv : Nir.var) (s : Nir.static) =
  match (s, Hashtbl.find_opt ctx.statics nv.id) with
  | S_other, _ -> ()
  | ( (S_int | S_sized _ | S_float | S_immediate | S_string | S_list _ | S_compound),
      (None | Some S_other) ) ->
      Hashtbl.replace ctx.statics nv.id s
  | ( (S_int | S_sized _ | S_float | S_immediate | S_string | S_list _ | S_compound),
      Some (S_int | S_sized _ | S_float | S_immediate | S_string | S_list _ | S_compound) ) ->
      ()

(* [copy] holds what [original] does, as a closure's slot holds what it captured. *)
let note_like ctx (copy : Nir.var) (original : Nir.var) =
  Option.iter (note ctx copy) (Hashtbl.find_opt ctx.statics original.id)

let fresh_label ctx =
  let l = ctx.next_label in
  ctx.next_label <- l + 1;
  l

let reserve_fn ctx =
  let i = ctx.next_fn in
  ctx.next_fn <- i + 1;
  i

let define ctx (f : Nir.fn) = Hashtbl.replace ctx.fns f.index f

(* [body], after counting one call or loop step when the program spawns actors. *)
let tick ctx body =
  if ctx.ticks then
    Nir.Let (fresh ctx "tick", Prim { prim = Prim_table.tick; args = []; site = None }, body)
  else body

(* What a primitive the backend lacks belongs to, as a reader would name it, so a program
   that uses a clock hears about time once rather than about each primitive. *)
let family prim =
  let has prefix = String.starts_with ~prefix prim in
  let contains part =
    let n = String.length part in
    let rec at i = i + n <= String.length prim && (String.sub prim i n = part || at (i + 1)) in
    at 0
  in
  if contains "json" then "JSON"
  else if has "~" then "sigils"
  else if has "Map." || has "Map[" then "maps"
  else if has "Decimal" || contains "[Decimal]" then "`Decimal`"
  else if has "BigInt" then "`BigInt`"
  else if has "Duration" || has "Clock" || has "time." || has "Instant" then "time"
  else if has "http." || has "Net." || has "Url" then "the network"
  else if has "fs." || has "Fs." then "files"
  else if has "Task." || has "supervisor." || has "Monitor" || has "Ref." then "actors"
  else if prim = Mori_core.Lexpr.eval_prim then "`Mori.eval`"
  else "`" ^ prim ^ "`"

(* Notes that [what] cannot be compiled, keeping the earliest place it was met, and the
   primitive met there when [what] is a family of them. A place the program did not write,
   such as a derived dictionary or the prelude, is reported where the program reached it. *)
let missing ?prim ctx env what (at : Span.t) =
  let at, indirect =
    match env.via with
    | Some via when not (ctx.written at) -> (via, true)
    | Some _ | None -> (at, false)
  in
  match Hashtbl.find_opt ctx.missing what with
  | Some seen when (seen.at.file, seen.at.start) <= (at.file, at.start) -> ()
  | Some _ | None -> Hashtbl.replace ctx.missing what { at; prim; indirect }

let site ctx env (at : Span.t) =
  let place = ctx.position at in
  match env.where with
  | Some "block" -> place ^ " in a block"
  | Some "forall" -> place ^ " in a forall"
  | Some w -> place ^ " in " ^ w
  | None -> place

let lookup env (v : Ir.var) =
  match Ints.find_opt v.id env.bind with
  | Some b -> b
  | None -> Ice.fail "Lower.lookup: `%s/%d` is not in scope" v.name v.id

let bind ctx env (v : Ir.var) nv =
  Hashtbl.replace ctx.names v.id v.name;
  let s = static_of_ty v.ty in
  Hashtbl.replace ctx.core_statics v.id s;
  note ctx nv s;
  { env with bind = Ints.add v.id (Value nv) env.bind }

let current env ids =
  List.map
    (fun id ->
      match Ints.find_opt id env.bind with
      | Some (Value v) -> v
      | Some (Known _) | None -> Ice.fail "Lower.current: `var` %d has no value" id)
    ids

(* Binds each of [ids] to a fresh variable, for a join point's parameters. *)
let rebind ctx env ids =
  let vars =
    List.map
      (fun id ->
        let v = fresh ctx (Hashtbl.find ctx.names id) in
        Option.iter (note ctx v) (Hashtbl.find_opt ctx.core_statics id);
        v)
      ids
  in
  let env =
    List.fold_left2 (fun e id v -> { e with bind = Ints.add id (Value v) e.bind }) env ids vars
  in
  (env, vars)

let return_to env k v = match k with Tail -> Nir.Return v | K f -> f env v

let let_ ctx env name expr k =
  let v = fresh ctx name in
  Nir.Let (v, expr, return_to env k v)

(* Runs [build] with a continuation it may use on several paths. When the rest is more than
   a return, it becomes a join point taking the value and the `var`s in scope. *)
let with_join ctx env k build =
  match k with
  | Tail -> build env Tail
  | K rest ->
      let label = fresh_label ctx in
      let result = fresh ctx "result" in
      let carried = env.muts in
      let after, params = rebind ctx env carried in
      let handler = rest after result in
      let jump env' v = Nir.Jump { label; args = v :: current env' carried } in
      Nir.Join { label; params = result :: params; handler; body = build env (K jump) }

(** {1 Captured values} *)

(* What a function made inside [env] captures for the free Core variables [frees]: the
   variables to pass, and, given the inner function's own variables for them, the bindings
   its body sees. A lifted local function is captured as its extras. *)
let capture env (frees : Ir.var list) =
  let parts = List.map (fun (v : Ir.var) -> (v, lookup env v)) frees in
  let outer =
    List.concat_map (fun (_, b) -> match b with Value nv -> [ nv ] | Known k -> k.extra) parts
  in
  let inner vars bindings =
    let rec go parts vars bindings =
      match parts with
      | [] -> bindings
      | ((v : Ir.var), Value _) :: rest -> (
          match vars with
          | nv :: vars -> go rest vars (Ints.add v.id (Value nv) bindings)
          | [] -> Ice.fail "Lower.capture: too few captured variables")
      | (v, Known k) :: rest ->
          let n = List.length k.extra in
          let mine = List.filteri (fun i _ -> i < n) vars in
          let others = List.filteri (fun i _ -> i >= n) vars in
          go rest others (Ints.add v.id (Known { k with extra = mine }) bindings)
    in
    go parts vars bindings
  in
  (outer, inner)

let empty_env ~via where =
  { bind = Ints.empty; muts = []; loop = None; labels = Ints.empty; self = None; where; via }

(** {1 Shapes of Core} *)

(* A lambda's parts, when [e] is one. *)
let lambda_parts (e : Ir.expr) =
  match e.e with
  | Lam { params; body; name } -> Some (params, body, name)
  | Lit _ | Var _ | Global _ | App _ | Prim _ | Let _ | Let_rec _ | Let_mut _ | Assign _ | Seq _
  | If _ | Construct _ | Record _ | Tuple _ | Field _ | Update _ | Proj _ | Switch _ | Join _
  | Jump _ | For _ | Break | Continue | Return _ | Panic _ | Spawn _ | Send _ ->
      None

(* What [e] updates, and each change to it in order: the field, whether it holds a double,
   and its new value. The values of `{ ..a, x: v, y: w }` are computed before any change is
   made, so [a] can be changed in place even when [w] reads it. *)
let updates (e : Ir.expr) =
  let rec go changes (e : Ir.expr) =
    match e.e with
    | Update { target; index; value; name = _; float } ->
        go ((index, Nir.holds_double ~float index, value) :: changes) target
    | Lit _ | Var _ | Global _ | Lam _ | App _ | Prim _ | Let _ | Let_rec _ | Let_mut _ | Assign _
    | Seq _ | If _ | Construct _ | Record _ | Tuple _ | Field _ | Proj _ | Switch _ | Join _
    | Jump _ | For _ | Break | Continue | Return _ | Panic _ | Spawn _ | Send _ ->
        (e, changes)
  in
  go [] e

(* Traverse a range, lines or bytes written directly in a for loop
   without building the intermediate collection. *)
let iteration (e : Ir.expr) =
  match e.e with
  | Prim { prim = "Range.exclusive"; args = [ a; b ] } -> `Range (false, a, b)
  | Prim { prim = "Range.inclusive"; args = [ a; b ] } -> `Range (true, a, b)
  | Prim { prim = "String.lines()"; args = [ source ] } -> `Lines source
  | Prim { prim = "Bytes.to_list()"; args = [ source ] } -> `Bytes source
  | Prim _ | Lit _ | Var _ | Global _ | Lam _ | App _ | Let _ | Let_rec _ | Let_mut _ | Assign _
  | Seq _ | If _ | Construct _ | Record _ | Tuple _ | Field _ | Update _ | Proj _ | Switch _
  | Join _ | Jump _ | For _ | Break | Continue | Return _ | Panic _ | Spawn _ | Send _ ->
      `Collection

(** {1 Expressions} *)

let lit ctx env (l : Ir.lit) at : Nir.lit =
  let lacks what =
    missing ctx env what at;
    Nir.Unit
  in
  match l with
  | Int n -> Int n
  | Sized (s, n) -> Sized (s, n)
  | Float f -> Float f
  | Bool b -> Bool b
  | String s -> String s
  | Unit -> Unit
  | Big b -> Big b
  | Decimal d -> Decimal d
  | Duration ns -> Duration ns
  | Type _ -> lacks "`Mori.eval`"

let rec conv ctx env (e : Ir.expr) k : Nir.body =
  match e.e with
  | Lit l -> let_ ctx env "lit" (Lit (lit ctx env l e.span)) k
  | Var v -> (
      match lookup env v with
      | Value nv -> return_to env k nv
      | Known { fn; extra } ->
          let_ ctx env v.name (Closure { fn = wrapper ctx fn; captured = extra }) k)
  | Global g -> (
      match
        (Hashtbl.find_opt ctx.fn_of_global g.gid, Hashtbl.find_opt ctx.value_of_global g.gid)
      with
      | Some fn, _ -> let_ ctx env g.gname (Fn_value fn) k
      | None, Some index -> let_ ctx env g.gname (Global index) k
      | None, None when Hashtbl.mem ctx.c_functions g.gid ->
          Ice.fail "Lower.conv: the C function `%s` used as a value (E0111)" g.gname
      | None, None -> Ice.fail "Lower.conv: global `%s` was never defined" g.gname)
  | Lam { params; body; name } ->
      let outer, inner = capture env (Ir.free_vars e) in
      let index = lambda ctx ~via:env.via ~name ~outer ~inner ~params ~body in
      let_ ctx env "closure" (Closure { fn = index; captured = outer }) k
  | App { fn; args } -> call ctx env e.span fn args k
  | Prim { prim; args } -> primitive ctx env e prim args k
  | Let { var; value; body } ->
      conv ctx env value (K (fun env v -> conv ctx (bind ctx env var v) body k))
  | Let_mut { var; value; body } ->
      conv ctx env value
        (K (fun env v -> conv ctx { (bind ctx env var v) with muts = env.muts @ [ var.id ] } body k))
  | Let_rec { bindings; body } -> let_rec ctx env bindings body k
  | Assign { var; value } ->
      conv ctx env value (K (fun env v -> let_ ctx (bind ctx env var v) "unit" (Lit Unit) k))
  | Seq (a, b) -> conv ctx env a (K (fun env _ -> conv ctx env b k))
  | If { cond; then_; else_ } ->
      conv ctx env cond
        (K
           (fun env c ->
             with_join ctx env k (fun env k ->
                 If { cond = c; then_ = conv ctx env then_ k; else_ = conv ctx env else_ k })))
  | Construct { con; args } -> make ctx env (Nir.Con con.tag) args k
  | Record { fields; type_name = _; floats } ->
      make ctx env (Nir.Record (List.filter (Nir.holds_double ~float:true) floats)) fields k
  | Tuple es ->
      let es =
        match Json_record.layout e.span es with None -> es | Some layout -> es @ [ layout ]
      in
      make ctx env Nir.Tuple es k
  | Field { target; index; ty; name = _; float } ->
      conv ctx env target
        (K
           (fun env t ->
             let v = fresh ctx "field" in
             note ctx v (static_of_ty ty);
             let double = Nir.holds_double ~float index in
             Nir.Let (v, Proj { target = t; index; double; borrow = false }, return_to env k v)))
  | Proj { target; index } ->
      conv ctx env target
        (K
           (fun env t ->
             let_ ctx env "field" (Proj { target = t; index; double = false; borrow = false }) k))
  | Update _ ->
      let base, changes = updates e in
      let rec change env t changes vs =
        match (changes, vs) with
        | (index, double, _) :: changes, value :: vs ->
            let k = if changes = [] then k else K (fun env t -> change env t changes vs) in
            let_ ctx env "updated" (Update { target = t; index; double; value }) k
        | [], _ | _, [] -> Ice.fail "Lower.conv: an update that changes nothing"
      in
      conv ctx env base
        (K
           (fun env t ->
             conv_list ctx env
               (List.map (fun (_, _, v) -> v) changes)
               (fun env vs -> change env t changes vs)))
  | Switch { scrutinee; cases; default } -> switch ctx env scrutinee cases default k
  | Join { label; params; handler; body } -> join ctx env ~label ~params ~handler ~body k
  | Jump { label; args } ->
      conv_list ctx env args (fun env vs ->
          match Ints.find_opt label env.labels with
          | Some (nl, carried) -> Nir.Jump { label = nl; args = vs @ current env carried }
          | None -> Ice.fail "Lower.conv: a jump to label %d outside its join" label)
  | For { var; collection; body } -> loop ctx env ~var ~collection ~body k
  | Break -> leave_loop env (fun l -> l.break_)
  | Continue -> leave_loop env (fun l -> l.next)
  | Return value -> conv ctx env value Tail
  | Panic message ->
      let where = site ctx env e.span in
      conv ctx env message (K (fun _ m -> Panic { message = m; site = where }))
  | Spawn { actor; args } ->
      let behavior =
        match Hashtbl.find_opt ctx.behaviors actor.gid with
        | Some g -> g
        | None -> Ice.fail "Lower.conv: actor `%s` was never defined" actor.gname
      in
      conv_list ctx env args (fun env vs ->
          let_ ctx env "behavior" (Global behavior)
            (K
               (fun env b ->
                 packed ctx env vs (fun env header ->
                     let_ ctx env "spawned"
                       (Prim { prim = Prim_table.spawn; args = [ b; header ]; site = None })
                       k))))
  | Send { target; message; args; limit; reply } ->
      let prim, at =
        match reply with
        | Cast -> (Prim_table.cast, None)
        | Call -> (Prim_table.call, Some (site ctx env e.span))
        | Try -> (Prim_table.try_call, None)
        | Async -> (Prim_table.async, None)
      in
      (* A call takes its limit, or `()` for the usual one. *)
      let limits =
        match (reply, limit) with
        | Cast, _ -> []
        | (Call | Try | Async), Some limit -> [ limit ]
        | (Call | Try | Async), None -> [ { e with e = Lit Unit } ]
      in
      (* The target, then the arguments, then the limit, as the interpreter computes them. *)
      conv ctx env target
        (K
           (fun env t ->
             conv_list ctx env args (fun env vs ->
                 conv_list ctx env limits (fun env limits ->
                     let_ ctx env "message" (Lit (String message))
                       (K
                          (fun env m ->
                            packed ctx env vs (fun env a ->
                                let_ ctx env "sent"
                                  (Prim { prim; args = [ t; m; a ] @ limits; site = at })
                                  k)))))))

and conv_list ctx env es f =
  match es with
  | [] -> f env []
  | e :: rest ->
      conv ctx env e (K (fun env v -> conv_list ctx env rest (fun env vs -> f env (v :: vs))))

and make ctx env shape args k =
  conv_list ctx env args (fun env vs -> let_ ctx env "made" (Make { shape; args = vs }) k)

(* Values a spawn or a send passes, as one tuple, or () when there are none. *)
and packed ctx env vs f =
  let v = fresh ctx "packed" in
  match vs with
  | [] -> Nir.Let (v, Lit Unit, f env v)
  | _ :: _ -> Nir.Let (v, Make { shape = Tuple; args = vs }, f env v)

and leave_loop env label =
  match env.loop with
  | Some l -> Nir.Jump { label = label l; args = current env l.carried }
  | None -> Ice.fail "Lower.conv: `break` or `continue` outside a loop"

(* Expose both results to Forward. Nothing can observe or share the prepared
   map between the ownership check and taking the entry out of it. *)
and map_remove ctx env m key k =
  let updated = fresh ctx "updated" in
  let option = fresh ctx "option" in
  let bind x prim args rest = Nir.Let (x, Prim { prim; args; site = None }, rest) in
  bind updated Prim_table.map_prepare [ m; key ]
  @@ bind option Prim_table.map_take [ updated; key ]
  @@ let_ ctx env "pair" (Make { shape = Tuple; args = [ updated; option ] }) k

and primitive ctx env (e : Ir.expr) prim args k =
  match (prim, args) with
  | "Map.remove(_:)", [ map; key ] ->
      conv ctx env map
        (K (fun env m -> conv ctx env key (K (fun env v -> map_remove ctx env m v k))))
  | "Regex.compile", [ { e = Lit (String pattern); _ }; { e = Lit (String flags); _ } ] ->
      (* A regex literal, compiled now (D0100). *)
      let_ ctx env "regex" (Lit (Regex { pattern; flags })) k
  | "link(_:)", [ target ] ->
      (* A link's crash report says where it was made, without the function it is in. *)
      let place = Ir.mk e.span (Lit (String (ctx.position e.span))) in
      table_primitive ctx env e prim [ target; place ] k
  | "dbg(_:)", [ _show; value; _where ] when ctx.release ->
      (* A release build strips `dbg`, keeping the value it passes on (D0105). *)
      conv ctx env value k
  | "List.append(_:)", [ xs; x ] ->
      (* It gives the new list beside its result, `()`, as every method on a `var` does. Made
         here, that tuple is one Forward and Simplify leave out, so an append in a loop takes no
         memory but the list's. *)
      conv_list ctx env [ xs; x ] (fun env vs ->
          let_ ctx env "appended"
            (Prim { prim = Prim_table.appended; args = vs; site = None })
            (K
               (fun env list ->
                 let_ ctx env "unit" (Lit Unit)
                   (K
                      (fun env unit ->
                        let_ ctx env "made" (Make { shape = Tuple; args = [ list; unit ] }) k)))))
  | _ -> table_primitive ctx env e prim args k

and table_primitive ctx env (e : Ir.expr) prim args k =
  match Prim_table.find prim with
  | Some entry -> (
      let at = if entry.site || entry.callback then Some (site ctx env e.span) else None in
      let invoke env vs = let_ ctx env "p" (Prim { prim = entry; args = vs; site = at }) k in
      (* Lbinary gives both primitives a constant layout. Decode it in Emit, so a loop
         taking a packet apart never parses a segment description. *)
      match (prim, args) with
      | "Bytes.build", { e = Lit (String spec); _ } :: values ->
          let_ ctx env "layout"
            (Lit (Binary { spec; pattern = false }))
            (K
               (fun env layout ->
                 conv_list ctx env values (fun env vs -> invoke env (layout :: vs))))
      | "Bytes.match", [ bytes; { e = Lit (String spec); _ } ] ->
          conv ctx env bytes
            (K
               (fun env v ->
                 let_ ctx env "layout"
                   (Lit (Binary { spec; pattern = true }))
                   (K (fun env layout -> invoke env [ v; layout ]))))
      | ("Bytes.build" | "Bytes.match"), _ -> Ice.fail "Lower.primitive: missing binary layout"
      | _ -> conv_list ctx env args invoke)
  | None ->
      let what = family prim in
      missing ctx env what e.span ?prim:(if what = "`" ^ prim ^ "`" then None else Some prim);
      let_ ctx env "unit" (Lit Unit) k

(* A call: to a top-level function or a lifted local one directly, starting the function
   again when it calls itself in tail position (D0020), or else through a closure. *)
and call ctx env span (fn : Ir.expr) args k =
  let at = site ctx env span in
  let direct index extra self =
    conv_list ctx env args (fun env vs ->
        match (k, env.self) with
        | Tail, Some s when s = self -> Nir.Jump { label = 0; args = extra @ vs }
        | (Tail | K _), (Some _ | None) ->
            let_ ctx env "r" (Call { fn = index; args = extra @ vs; site = Some at }) k)
  in
  match fn.e with
  | Global g when Hashtbl.mem ctx.fn_of_global g.gid ->
      direct (Hashtbl.find ctx.fn_of_global g.gid) [] (Self_global g.gid)
  | Global g when Hashtbl.mem ctx.c_functions g.gid ->
      let entry = Hashtbl.find ctx.c_functions g.gid in
      (* A callback from C is called from the C function's call (D0121). *)
      let at = if entry.callback then Some (site ctx env span) else None in
      conv_list ctx env args (fun env vs ->
          let_ ctx env "c" (Prim { prim = entry; args = vs; site = at }) k)
  | Var v when match lookup env v with Known _ -> true | Value _ -> false -> (
      match lookup env v with
      | Known { fn; extra } -> direct fn extra (Self_local v.id)
      | Value _ -> Ice.fail "Lower.call: `%s` changed what it is bound to" v.name)
  | Lit _ | Var _ | Global _ | Lam _ | App _ | Prim _ | Let _ | Let_rec _ | Let_mut _ | Assign _
  | Seq _ | If _ | Construct _ | Record _ | Tuple _ | Field _ | Update _ | Proj _ | Switch _
  | Join _ | Jump _ | For _ | Break | Continue | Return _ | Panic _ | Spawn _ | Send _ ->
      conv ctx env fn
        (K
           (fun env f ->
             conv_list ctx env args (fun env vs ->
                 let_ ctx env "r" (Apply { closure = f; args = vs; site = at }) k)))

and switch ctx env scrutinee cases default k =
  conv ctx env scrutinee
    (K
       (fun env s ->
         with_join ctx env k (fun env k ->
             let test : Ir.test -> Nir.test = function
               | Tag c -> Tag c.tag
               | Lit l -> Lit (lit ctx env l scrutinee.span)
             in
             Switch
               {
                 scrutinee = s;
                 cases = List.map (fun (t, body) -> (test t, conv ctx env body k)) cases;
                 default = Option.map (fun d -> conv ctx env d k) default;
               })))

(* A Core join point: a match arm that several leaves of its decision tree reach. *)
and join ctx env ~label ~params ~handler ~body k =
  with_join ctx env k (fun env k ->
      let nl = fresh_label ctx in
      let pvars = List.map (fun (v : Ir.var) -> fresh ctx v.name) params in
      let henv = List.fold_left2 (fun e v nv -> bind ctx e v nv) env params pvars in
      let henv, mvars = rebind ctx henv env.muts in
      let benv = { env with labels = Ints.add label (nl, env.muts) env.labels } in
      Join
        {
          label = nl;
          params = pvars @ mvars;
          handler = conv ctx henv handler k;
          body = conv ctx benv body k;
        })

(* `for x in c { body }`: a join point that jumps to itself. A range steps through
   its own numbers, lines step by byte offset, other collections by position. *)
and loop ctx env ~var ~collection ~body k =
  let carried = env.muts in
  let exit_label = fresh_label ctx in
  let after, exit_params = rebind ctx env carried in
  let after_loop = let_ ctx after "unit" (Lit Unit) k in
  (* Only a nonempty exclusive range has a last element. In particular, computing
     [stop - 1] before this branch would overflow when [stop] is Int's minimum. *)
  let unless_empty env empty body =
    Nir.If
      {
        cond = empty;
        then_ = Jump { label = exit_label; args = current env carried };
        else_ = body;
      }
  in
  let prim entry args = Nir.Prim { prim = entry; args; site = None } in
  let named op = Option.get (Prim_table.find op) in
  let run ?lines env ~first ~last ~element =
    let loop_label = fresh_label ctx and next_label = fresh_label ctx in
    let i = fresh ctx "i" in
    (* A loop steps through its collection's positions, which are Ints (Eval.loop). *)
    note ctx i S_int;
    (* For lines the position is the byte offset. Find the newline once, and
       advance from there even on continue. The last line can end at EOF. *)
    let stop, finished, prepare =
      match lines with
      | None -> (i, Prim_table.equal, Fun.id)
      | Some text ->
          let stop = fresh ctx "stop" in
          note ctx stop S_int;
          (stop, named ">=", fun b -> Nir.Let (stop, prim Prim_table.line_stop [ text; i ], b))
    in
    let lenv, loop_params = rebind ctx env carried in
    let nenv, next_params = rebind ctx lenv carried in
    let at_end = fresh ctx "at_end" and succ = fresh ctx "succ" in
    let step =
      Nir.Let
        ( at_end,
          prim finished [ stop; last ],
          If
            {
              cond = at_end;
              then_ = Jump { label = exit_label; args = current nenv carried };
              else_ =
                Let
                  ( succ,
                    prim Prim_table.iter_succ [ stop ],
                    Jump { label = loop_label; args = succ :: current nenv carried } );
            } )
    in
    let benv = { lenv with loop = Some { break_ = exit_label; next = next_label; carried } } in
    let each =
      tick ctx
        (element lenv i stop (fun benv' x ->
             conv ctx
               (bind ctx { benv' with loop = benv.loop } var x)
               body
               (K (fun env _ -> Jump { label = next_label; args = current env carried }))))
    in
    Nir.Join
      {
        label = loop_label;
        params = i :: loop_params;
        handler =
          prepare (Join { label = next_label; params = next_params; handler = step; body = each });
        body = Jump { label = loop_label; args = first :: current env carried };
      }
  in
  let start =
    match iteration collection with
    | `Range (inclusive, a, b) ->
        conv_list ctx env [ a; b ] (fun env ends ->
            match ends with
            | [ a; b ] ->
                let empty = fresh ctx "empty" in
                let with_last f =
                  if inclusive then f b
                  else
                    let one = fresh ctx "one" and last = fresh ctx "last" in
                    Nir.Let (one, Lit (Int 1L), Let (last, prim (named "-") [ b; one ], f last))
                in
                Let
                  ( empty,
                    prim (named (if inclusive then ">" else ">=")) [ a; b ],
                    unless_empty env empty
                      (with_last (fun last ->
                           run env ~first:a ~last ~element:(fun env i _ f -> f env i))) )
            | _ -> Ice.fail "Lower.loop: a range has two ends")
    | (`Lines source | `Bytes source) as traversal ->
        conv ctx env source
          (K
             (fun env text ->
               let first = fresh ctx "first"
               and last = fresh ctx "last"
               and empty = fresh ctx "empty" in
               note ctx last S_int;
               let lines, end_at, read =
                 match traversal with
                 | `Lines _ ->
                     ( Some text,
                       Prim_table.line_last,
                       fun i stop -> prim Prim_table.line_at [ text; i; stop ] )
                 | `Bytes _ ->
                     (None, Prim_table.byte_last, fun i _ -> prim Prim_table.byte_at [ text; i ])
               in
               let element env i stop f =
                 let x = fresh ctx var.name in
                 Nir.Let (x, read i stop, f env x)
               in
               Let
                 ( first,
                   Lit (Int 0L),
                   Let
                     ( last,
                       prim end_at [ text ],
                       Let
                         ( empty,
                           prim (named "<") [ last; first ],
                           unless_empty env empty (run ?lines env ~first ~last ~element) ) ) )))
    | `Collection ->
        conv ctx env collection
          (K
             (fun env c ->
               let empty = fresh ctx "empty"
               and first = fresh ctx "first"
               and last = fresh ctx "last" in
               Let
                 ( empty,
                   prim Prim_table.iter_empty [ c ],
                   unless_empty env empty
                     (Let
                        ( first,
                          prim Prim_table.iter_first [ c ],
                          Let
                            ( last,
                              prim Prim_table.iter_last [ c ],
                              run env ~first ~last ~element:(fun env i _ f ->
                                  let x = fresh ctx var.name in
                                  Let (x, prim Prim_table.iter_at [ c; i ], f env x)) ) )) )))
  in
  Join { label = exit_label; params = exit_params; handler = after_loop; body = start }

(* Local recursive functions, each lifted with the values the group captures as extra
   parameters. *)
and let_rec ctx env bindings body k =
  let ids = List.map (fun ((v : Ir.var), _) -> v.id) bindings in
  let frees =
    List.concat_map (fun (_, value) -> Ir.free_vars value) bindings
    |> List.filter (fun (v : Ir.var) -> not (List.mem v.id ids))
    |> List.sort_uniq (fun (a : Ir.var) (b : Ir.var) -> compare a.id b.id)
  in
  let outer, inner = capture env frees in
  let lambdas =
    List.map
      (fun ((v : Ir.var), value) ->
        match lambda_parts value with
        | Some parts -> (v, parts, reserve_fn ctx)
        | None -> Ice.fail "Lower.let_rec: `%s` is not a function" v.name)
      bindings
  in
  (* Each one's shape is known before any is lowered, since each may use another as a value. *)
  List.iter
    (fun (_, (params, _, _), index) ->
      Hashtbl.replace ctx.shapes index { extras = List.length outer; arity = List.length params })
    lambdas;
  let known extra =
    List.fold_left
      (fun m ((v : Ir.var), _, fn) ->
        Hashtbl.replace ctx.names v.id v.name;
        Ints.add v.id (Known { fn; extra }) m)
      Ints.empty lambdas
  in
  List.iter
    (fun ((v : Ir.var), (params, body, name), index) ->
      let extras =
        List.map
          (fun (x : Nir.var) ->
            let e = fresh ctx x.name in
            note_like ctx e x;
            e)
          outer
      in
      let bindings = Ints.union (fun _ a _ -> Some a) (known extras) (inner extras Ints.empty) in
      let fenv =
        { (empty_env ~via:env.via (Some name)) with bind = bindings; self = Some (Self_local v.id) }
      in
      define ctx (function_ ctx ~index ~name ~self:None ~env:fenv ~leading:extras ~params ~body))
    lambdas;
  let env = { env with bind = Ints.union (fun _ a _ -> Some a) (known outer) env.bind } in
  conv ctx env body k

(* A function: its parameters bound, its body converted to return its value. *)
and function_ ctx ~index ~name ~self ~env ~leading ~params ~body : Nir.fn =
  let pvars = List.map (fun (v : Ir.var) -> fresh ctx v.name) params in
  let env = List.fold_left2 (fun e v nv -> bind ctx e v nv) env params pvars in
  {
    index;
    name;
    self;
    params = leading @ pvars;
    body = tick ctx (conv ctx env body Tail);
    returns = Boxed;
    borrowed = [];
  }

(* A lambda lifted to a function of its closure: its captured values are read from the
   closure first, each borrowed for as long as the call lasts. *)
and lambda ctx ~via ~name ~outer ~inner ~params ~body =
  let index = reserve_fn ctx in
  let self = fresh ctx "self" in
  let slots =
    List.mapi
      (fun i x ->
        let slot = fresh ctx (Printf.sprintf "captured%d" i) in
        note_like ctx slot x;
        slot)
      outer
  in
  let env = { (empty_env ~via (Some name)) with bind = inner slots Ints.empty } in
  let fn = function_ ctx ~index ~name ~self:(Some self) ~env ~leading:[] ~params ~body in
  let rec read i = function
    | [] -> fn.body
    | v :: rest -> Nir.Let (v, Captured i, read (i + 1) rest)
  in
  define ctx { fn with body = read 0 slots };
  index

(* The closure code for a lifted local function used as a value: it passes the values the
   closure captured, then its own arguments. *)
and wrapper ctx fn =
  match Hashtbl.find_opt ctx.wrappers fn with
  | Some w -> w
  | None ->
      let shape = Hashtbl.find ctx.shapes fn in
      let index = reserve_fn ctx in
      Hashtbl.replace ctx.wrappers fn index;
      let self = fresh ctx "self" in
      let slots = List.init shape.extras (fun i -> fresh ctx (Printf.sprintf "captured%d" i)) in
      let params = List.init shape.arity (fun i -> fresh ctx (Printf.sprintf "arg%d" i)) in
      let result = fresh ctx "r" in
      let rec read i = function
        | [] -> Nir.Let (result, Call { fn; args = slots @ params; site = None }, Return result)
        | v :: rest -> Let (v, Captured i, read (i + 1) rest)
      in
      define ctx
        {
          index;
          name = "closure";
          self = Some self;
          params;
          body = read 0 slots;
          returns = Boxed;
          borrowed = [];
        };
      index

(** {1 Programs} *)

(* The globals [e] refers to, by id, each with the span of the reference. *)
let rec globals_in acc (e : Ir.expr) =
  let all = List.fold_left globals_in in
  match e.e with
  | Global g -> (g.gid, e.span) :: acc
  | Spawn { actor; args } -> all ((actor.gid, e.span) :: acc) args
  | Lit _ | Var _ | Break | Continue -> acc
  | Lam { body; _ } -> globals_in acc body
  | App { fn; args } -> all (globals_in acc fn) args
  | Prim { args; _ }
  | Construct { args; _ }
  | Record { fields = args; _ }
  | Tuple args
  | Jump { args; _ } ->
      all acc args
  | Let { value; body; _ } | Let_mut { value; body; _ } -> globals_in (globals_in acc value) body
  | Let_rec { bindings; body } -> globals_in (all acc (List.map snd bindings)) body
  | Assign { value; _ } -> globals_in acc value
  | Seq (a, b) -> globals_in (globals_in acc a) b
  | If { cond; then_; else_ } -> all acc [ cond; then_; else_ ]
  | Field { target; _ } | Proj { target; _ } | Return target | Panic target -> globals_in acc target
  | Update { target; value; _ } -> all acc [ target; value ]
  | Switch { scrutinee; cases; default } ->
      all (globals_in acc scrutinee) (List.map snd cases @ Option.to_list default)
  | Join { handler; body; _ } -> all acc [ handler; body ]
  | For { collection; body; _ } -> all acc [ collection; body ]
  | Send { target; args; limit; _ } -> all acc ((target :: args) @ Option.to_list limit)

(* An actor's code: its initializer, then its handlers. *)
let actor_code (a : Ir.actor) = a.init :: List.map (fun (h : Ir.handler) -> h.code) a.handlers

(* The definitions and actors [main] reaches, in the program's order, each with where the
   program's own code first reached it: the reference itself when the program wrote it, or else
   where the program reached the definition the reference is in. *)
let reachable ~written (p : Ir.program) =
  let code = Hashtbl.create 256 in
  List.iter (fun ((g : Ir.global), e) -> Hashtbl.replace code g.gid [ e ]) p.defs;
  List.iter (fun ((g : Ir.global), a) -> Hashtbl.replace code g.gid (actor_code a)) p.actors;
  let via = Hashtbl.create 256 in
  let rec visit outer (gid, (at : Span.t)) =
    if not (Hashtbl.mem via gid) then begin
      let reached = match outer with Some o when not (written at) -> o | Some _ | None -> at in
      Hashtbl.replace via gid reached;
      Option.iter
        (List.iter (fun e -> List.iter (visit (Some reached)) (List.rev (globals_in [] e))))
        (Hashtbl.find_opt code gid)
    end
  in
  List.iter (visit None) (List.rev (globals_in [] p.main));
  let reached list =
    List.filter_map
      (fun ((g : Ir.global), x) -> Option.map (fun at -> (g, x, at)) (Hashtbl.find_opt via g.gid))
      list
  in
  (reached p.defs, reached p.actors)

(** {1 Actors} *)

(* [from]'s first [n] fields, each a variable of its own, for [k]. *)
let unpack ctx ~from n k =
  let vars = List.init n (fun i -> fresh ctx (Printf.sprintf "field%d" i)) in
  let rec go i = function
    | [] -> k vars
    | v :: rest ->
        Nir.Let
          (v, Proj { target = from; index = i; double = false; borrow = false }, go (i + 1) rest)
  in
  go 0 vars

(* What starts an actor: its header's values, from their tuple, given to its initializer [fn]. *)
let starter ctx ~index ~fn ~header : Nir.fn =
  let h = fresh ctx "header" and state = fresh ctx "state" in
  {
    index;
    name = "start";
    self = None;
    params = [ h ];
    body =
      unpack ctx ~from:h header (fun hs ->
          Let (state, Call { fn; args = hs; site = None }, Return state));
    returns = Boxed;
    borrowed = [];
  }

(* What handles one of an actor's messages: the state, then the header's values and the
   message's, from their tuples, given to the handler's code [fn]. *)
let handler ctx ~index ~fn ~header ~args : Nir.fn =
  let state = fresh ctx "state" and h = fresh ctx "header" and a = fresh ctx "args" in
  let handled = fresh ctx "handled" in
  {
    index;
    name = "handle";
    self = None;
    params = [ state; h; a ];
    body =
      unpack ctx ~from:h header (fun hs ->
          unpack ctx ~from:a args (fun xs ->
              Let (handled, Call { fn; args = (state :: hs) @ xs; site = None }, Return handled)));
    returns = Boxed;
    borrowed = [];
  }

(* An actor's behavior (rt_proc.c): its name, whether it takes `down`, whether it is kept on the
   main thread, what starts it, then each message and what handles it. *)
let behavior ctx ~index (a : Ir.actor) ~starts ~handles : Nir.fn =
  let bind name e k =
    let v = fresh ctx name in
    Nir.Let (v, e, k v)
  in
  let rec fields acc = function
    | [] -> bind "behavior" (Make { shape = Tuple; args = List.rev acc }) (fun b -> Nir.Return b)
    | ((h : Ir.handler), fn) :: rest ->
        bind "message" (Lit (String h.message)) (fun m ->
            bind "handler" (Fn_value fn) (fun f -> fields (f :: m :: acc) rest))
  in
  {
    index;
    name = a.actor_name;
    self = None;
    params = [];
    body =
      bind "name" (Lit (String a.actor_name)) (fun name ->
          bind "takes_down" (Lit (Bool a.takes_down)) (fun down ->
              bind "main_thread" (Lit (Bool a.main_thread)) (fun main ->
                  bind "starts" (Fn_value starts) (fun start ->
                      fields [ start; main; down; name ] (List.combine a.handlers handles)))));
    returns = Boxed;
    borrowed = [];
  }

let diagnostic what { at; prim; indirect } =
  let needs =
    match prim with
    | Some p -> [ Printf.sprintf "this is the first use, which needs the primitive `%s`" p ]
    | None -> []
  in
  let through =
    if indirect then
      [
        "it is used in code that this reaches and the program did not write: the standard library, \
         or a derived method";
      ]
    else []
  in
  Diagnostic.error Codes.not_compiled at
    (Printf.sprintf "`mori build` cannot compile %s yet" what)
    ~label:(if indirect then "reached from here" else "used here")
    ~notes:
      (needs @ through
      @ [
          "`mori run` runs every program; `mori build` compiles more of the language at each \
           milestone of Phase 3 (PLAN.md)";
        ])

(** The program as Nir, or why it cannot be compiled. [position] writes a span as a crash shows it:
    [file.mori:3:5]. *)
let program ?(release = false) ~position ~written (p : Ir.program) =
  let ctx =
    {
      position;
      release;
      written;
      next_var = 0;
      next_label = 1;
      next_fn = 1;
      fns = Hashtbl.create 64;
      shapes = Hashtbl.create 8;
      wrappers = Hashtbl.create 8;
      fn_of_global = Hashtbl.create 64;
      c_functions = Hashtbl.create 8;
      value_of_global = Hashtbl.create 16;
      names = Hashtbl.create 256;
      core_statics = Hashtbl.create 256;
      statics = Hashtbl.create 256;
      globals = [];
      missing = Hashtbl.create 8;
      behaviors = Hashtbl.create 8;
      ticks = p.actors <> [];
    }
  in
  (* A C function borrows its arguments, as a primitive does, and gives a value of its own; it
     owns a `var` Bytes, which C may write in place when nothing else holds it (D0120). One that
     takes functions calls back into Mori, so its call's site stays in a crash's trace (D0121). *)
  List.iter
    (fun (x : Ir.extern_fn) ->
      let owned =
        List.concat
          (List.mapi
             (fun i (p : Ir.c_param) ->
               match p.param_type with
               | C_bytes when p.var -> [ i ]
               | C_bytes | C_sized _ | C_int64 | C_double | C_float | C_bool | C_int | C_uint
               | C_long | C_ulong | C_size | C_ptr | C_void | C_struct _ | C_fn _ ->
                   [])
             x.c_params)
      in
      let callback =
        List.exists
          (fun (p : Ir.c_param) ->
            match p.param_type with
            | C_fn _ -> true
            | C_bytes | C_sized _ | C_int64 | C_double | C_float | C_bool | C_int | C_uint | C_long
            | C_ulong | C_size | C_ptr | C_void | C_struct _ ->
                false)
          x.c_params
      in
      Hashtbl.replace ctx.c_functions x.ext.gid
        (Prim_table.prim ~consumes:(Positions owned) ~callback ("C " ^ x.c_name) (Nir.c_wrapper x)))
    p.externs;
  List.iter
    (fun (f : Ir.pointer_fn) ->
      Hashtbl.replace ctx.c_functions f.pointer_fn.gid
        (Prim_table.prim ("C " ^ f.pointer_fn.gname) (Nir.pointer_fn_name f)))
    p.pointer_fns;
  let defs, actors = reachable ~written p in
  (* Every definition has its index before any is lowered, since any may call any other. *)
  let planned =
    List.map
      (fun ((g : Ir.global), (e : Ir.expr), via) ->
        match lambda_parts e with
        | Some parts ->
            let index = reserve_fn ctx in
            Hashtbl.replace ctx.fn_of_global g.gid index;
            (g, e, Some parts, index, via)
        | None ->
            let init = reserve_fn ctx in
            let gindex = List.length ctx.globals in
            Hashtbl.replace ctx.value_of_global g.gid gindex;
            ctx.globals <- ctx.globals @ [ { Nir.gindex; gname = g.gname; init } ];
            (g, e, None, init, via))
      defs
  in
  (* Each actor's behavior is a global, made the first time something spawns the actor. *)
  let actors =
    List.map
      (fun ((g : Ir.global), (a : Ir.actor), via) ->
        let made = reserve_fn ctx in
        let gindex = List.length ctx.globals in
        Hashtbl.replace ctx.behaviors g.gid gindex;
        ctx.globals <- ctx.globals @ [ { Nir.gindex; gname = a.actor_name; init = made } ];
        (a, via, made))
      actors
  in
  List.iter
    (fun ((g : Ir.global), e, parts, index, via) ->
      let via = Some via in
      match parts with
      | Some (params, body, name) ->
          let env = { (empty_env ~via (Some name)) with self = Some (Self_global g.gid) } in
          define ctx (function_ ctx ~index ~name:g.gname ~self:None ~env ~leading:[] ~params ~body)
      | None ->
          define ctx
            {
              index;
              name = g.gname;
              self = None;
              params = [];
              body = conv ctx (empty_env ~via None) e Tail;
              returns = Boxed;
              borrowed = [];
            })
    planned;
  List.iter
    (fun ((a : Ir.actor), via, made) ->
      (* The actor's own code, as functions, and how many values each takes. *)
      let code (e : Ir.expr) =
        match lambda_parts e with
        | Some (params, body, name) ->
            let index = reserve_fn ctx in
            let env = empty_env ~via:(Some via) (Some name) in
            define ctx (function_ ctx ~index ~name ~self:None ~env ~leading:[] ~params ~body);
            (index, List.length params)
        | None -> Ice.fail "Lower.program: actor `%s`'s code is not a function" a.actor_name
      in
      let init, header = code a.init in
      let starts = reserve_fn ctx in
      define ctx (starter ctx ~index:starts ~fn:init ~header);
      let handles =
        List.map
          (fun (h : Ir.handler) ->
            let fn, arity = code h.code in
            let index = reserve_fn ctx in
            define ctx (handler ctx ~index ~fn ~header ~args:(arity - 1 - header));
            index)
          a.handlers
      in
      define ctx (behavior ctx ~index:made a ~starts ~handles))
    actors;
  define ctx
    {
      index = 0;
      name = "main";
      self = None;
      params = [];
      body = conv ctx (empty_env ~via:None None) p.main Tail;
      returns = Boxed;
      borrowed = [];
    };
  if Hashtbl.length ctx.missing > 0 then
    Error
      (Diagnostic.sort
         (Hashtbl.fold (fun what place acc -> diagnostic what place :: acc) ctx.missing []))
  else
    let fns =
      List.sort
        (fun (a : Nir.fn) b -> compare a.index b.index)
        (List.of_seq (Hashtbl.to_seq_values ctx.fns))
    in
    Ok
      {
        Nir.fns;
        globals = ctx.globals;
        entry = 0;
        runs_main = p.runs_main;
        statics = Hashtbl.fold Nir.Ints.add ctx.statics Nir.Ints.empty;
        reps = Nir.Ints.empty;
        next_var = ctx.next_var;
        externs = p.externs;
        pointer_fns = p.pointer_fns;
      }
