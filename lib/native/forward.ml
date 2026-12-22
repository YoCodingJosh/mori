(* Forward: a field read out of a record or tuple that the same function just made is the
   value that went into it (D0128). `let (a, b) = (x, y)` then binds `x` and `y`, and
   Simplify leaves out the tuple when nothing else uses it.

   It runs before Rep, so a `Float` that only passed through a tuple stays a double. A
   constructor's fields are left alone: a branch for another constructor reads its own.
   Map.remove is special: its Option wraps a value with a reserved immediate for None.
   Test that value directly and take the payload only in the Some arm. Simplify drops
   the wrapper if the program never needs the Option itself. *)

module Ints = Nir.Ints

type known = {
  made : Nir.var list Ints.t;  (** what went into each record or tuple made so far *)
  same : Nir.var Ints.t;  (** each field read, as the variable that it is *)
  removed : Nir.var Ints.t;  (** each Map.option, as its unwrapped result *)
}

let rename known (v : Nir.var) = Option.value ~default:v (Ints.find_opt v.id known.same)

(* [e] with its variables renamed. *)
let expr known (e : Nir.expr) : Nir.expr =
  let v = rename known in
  let vs = List.map v in
  match e with
  | Lit _ | Fn_value _ | Global _ | Captured _ -> e
  | Make m -> Make { m with args = vs m.args }
  | Proj p -> (
      let target = v p.target in
      match Ints.find_opt target.id known.removed with
      | Some raw ->
          (* Keep raw boxed even when Rep unboxes this payload. *)
          Prim { prim = Prim_table.map_payload; args = [ raw ]; site = None }
      | None -> Proj { p with target })
  | Update u -> Update { u with target = v u.target; value = v u.value }
  | Call c -> Call { c with args = vs c.args }
  | Apply a -> Apply { a with closure = v a.closure; args = vs a.args }
  | Closure c -> Closure { c with captured = vs c.captured }
  | Prim p -> Prim { p with args = vs p.args }
  | Vacate _ | Reset _ | Reuse _ -> Mori_diag.Ice.fail "Forward.expr: reuse comes after this pass"

(* The variable that [e] reads out of something in [known]. *)
let field known (e : Nir.expr) =
  match e with
  | Proj { target; index; _ } ->
      Option.map (fun args -> List.nth args index) (Ints.find_opt target.id known.made)
  | Lit _ | Make _ | Update _ | Call _ | Apply _ | Closure _ | Fn_value _ | Prim _ | Global _
  | Captured _ | Vacate _ | Reset _ | Reuse _ ->
      None

let program (p : Nir.program) =
  let statics = ref p.statics in
  let next_var = ref p.next_var in
  (* What [x]'s type said holds for the variable that stands for it. *)
  let note (x : Nir.var) (y : Nir.var) =
    match Ints.find_opt x.id !statics with
    | Some s when not (Ints.mem y.id !statics) -> statics := Ints.add y.id s !statics
    | Some _ | None -> ()
  in
  let rec body known (b : Nir.body) : Nir.body =
    let v = rename known in
    match b with
    | Let (x, e, rest) -> (
        let e = expr known e in
        match field known e with
        | Some y ->
            note x y;
            body { known with same = Ints.add x.id y known.same } rest
        | None ->
            let known =
              match e with
              | Make { shape = Record _ | Tuple; args } ->
                  { known with made = Ints.add x.id args known.made }
              | Prim { prim; args = [ raw ]; _ } when prim == Prim_table.map_option ->
                  { known with removed = Ints.add x.id raw known.removed }
              | Make { shape = Con _; _ }
              | Lit _ | Proj _ | Update _ | Call _ | Apply _ | Closure _ | Fn_value _ | Prim _
              | Global _ | Captured _ | Vacate _ | Reset _ | Reuse _ ->
                  known
            in
            Let (x, e, body known rest))
    | Join j -> Join { j with handler = body known j.handler; body = body known j.body }
    | Jump j -> Jump { j with args = List.map v j.args }
    | If i -> If { cond = v i.cond; then_ = body known i.then_; else_ = body known i.else_ }
    | Switch { scrutinee; cases = [ (Tag 0, some); (Tag 1, none) ]; default = None }
      when Ints.mem (v scrutinee).id known.removed ->
        let raw = Ints.find (v scrutinee).id known.removed in
        let cond = Nir.{ id = !next_var; name = "present" } in
        incr next_var;
        statics := Ints.add cond.id Nir.S_immediate !statics;
        Let
          ( cond,
            Prim { prim = Prim_table.map_present; args = [ raw ]; site = None },
            If { cond; then_ = body known some; else_ = body known none } )
    | Switch s ->
        Switch
          {
            scrutinee = v s.scrutinee;
            cases = List.map (fun (t, b) -> (t, body known b)) s.cases;
            default = Option.map (body known) s.default;
          }
    | Return x -> Return (v x)
    | Panic p -> Panic { p with message = v p.message }
    | Inc _ | Dec _ -> Mori_diag.Ice.fail "Forward.body: the body already counts references"
  in
  let fns =
    List.map
      (fun (f : Nir.fn) ->
        { f with body = body { made = Ints.empty; same = Ints.empty; removed = Ints.empty } f.body })
      p.fns
  in
  { p with fns; statics = !statics; next_var = !next_var }
