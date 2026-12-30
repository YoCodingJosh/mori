(* Forward: a field read out of a record or tuple that the same function just made is the
   value that went into it (D0128). `let (a, b) = (x, y)` then binds `x` and `y`, and the
   tuple goes when nothing else uses it. It must go here, before Rep, which would make a block of
   an `Option` stored in it, as `Map.remove` gives one beside the map (D0135).

   It runs before Rep, so a `Float` that only passed through a tuple stays a double. A
   constructor's fields are left alone: a branch for another constructor reads its own.

   Reading a constant that is only a literal, `const width: Int = 1024`, is that literal, which
   Rep then holds as a plain number and the C compiler folds. Any other constant is computed
   when it is first read, and might crash, so its reads stay as they are. *)

module Ints = Nir.Ints

type known = {
  made : Nir.var list Ints.t;  (** what went into each record or tuple made so far *)
  same : Nir.var Ints.t;  (** each field read, as the variable that it is *)
  utf8 : Nir.var Ints.t;  (** the original string behind a to_utf8 result *)
}

let rename known (v : Nir.var) = Option.value ~default:v (Ints.find_opt v.id known.same)

(* A String already holds its UTF-8 bytes. Only these reads ignore the
   block's kind. Other uses, including passing Bytes to C, keep the copy.
   Forward before Rc so it keeps the original alive through the last read. *)
let byte_reads known (e : Nir.expr) =
  match e with
  | Prim ({ prim; args = b :: rest; _ } as call) when Prim_table.reads_bytes prim -> (
      match Ints.find_opt b.id known.utf8 with
      | Some s -> Nir.Prim { call with args = s :: rest }
      | None -> e)
  | Lit _ | Make _ | Proj _ | Update _ | Call _ | Apply _ | Closure _ | Fn_value _ | Prim _
  | Global _ | Captured _ | Vacate _ | Reset _ | Reuse _ ->
      e

(* The variable that [e] reads out of something in [known]. *)
let field known (e : Nir.expr) =
  match e with
  | Proj { target; index; _ } ->
      Option.map (fun args -> List.nth args index) (Ints.find_opt target.id known.made)
  | Lit _ | Make _ | Update _ | Call _ | Apply _ | Closure _ | Fn_value _ | Prim _ | Global _
  | Captured _ | Vacate _ | Reset _ | Reuse _ ->
      None

(* The literals that constants are, by the constant's index. *)
let literals (p : Nir.program) =
  let fns = Hashtbl.create 64 in
  List.iter (fun (f : Nir.fn) -> Hashtbl.replace fns f.index f) p.fns;
  List.fold_left
    (fun known (g : Nir.global) ->
      match (Hashtbl.find fns g.init : Nir.fn).body with
      | Let (x, (Lit _ as literal), Return y) when x.id = y.id -> Ints.add g.gindex literal known
      | Let _ | Join _ | Jump _ | If _ | Switch _ | Return _ | Panic _ | Inc _ | Dec _ -> known)
    Ints.empty p.globals

(* [e], or the literal that it reads. *)
let constant literals (e : Nir.expr) =
  match e with
  | Global g -> Option.value ~default:e (Ints.find_opt g literals)
  | Lit _ | Make _ | Proj _ | Update _ | Call _ | Apply _ | Closure _ | Fn_value _ | Prim _
  | Captured _ | Vacate _ | Reset _ | Reuse _ ->
      e

let program (p : Nir.program) =
  let literals = literals p in
  let statics = ref p.statics in
  (* What [x]'s type said holds for the variable that stands for it. *)
  let note (x : Nir.var) (y : Nir.var) =
    match Ints.find_opt x.id !statics with
    | Some s when not (Ints.mem y.id !statics) -> statics := Ints.add y.id s !statics
    | Some _ | None -> ()
  in
  (* The variables that the code rewritten so far reads. A variable's reads all come after its let,
     so once the rest is rewritten, one that is not here has none. *)
  let read = Hashtbl.create 256 in
  let reads vs = List.iter (fun (v : Nir.var) -> Hashtbl.replace read v.id ()) vs in
  let rec body known (b : Nir.body) : Nir.body =
    let v old =
      let y = rename known old in
      reads [ y ];
      y
    in
    match b with
    | Let (x, e, rest) -> (
        let e = Nir.rename_expr (rename known) e |> constant literals |> byte_reads known in
        match field known e with
        | Some y ->
            note x y;
            body { known with same = Ints.add x.id y known.same } rest
        | None ->
            let known =
              match e with
              | Make { shape = Record _ | Tuple; args } ->
                  { known with made = Ints.add x.id args known.made }
              | Prim { prim; args = [ s ]; _ } when prim.name = "String.to_utf8()" ->
                  { known with utf8 = Ints.add x.id s known.utf8 }
              | Make { shape = Con _; _ }
              | Lit _ | Proj _ | Update _ | Call _ | Apply _ | Closure _ | Fn_value _ | Prim _
              | Global _ | Captured _ | Vacate _ | Reset _ | Reuse _ ->
                  known
            in
            let rest = body known rest in
            let unread_block =
              match e with
              | Make _ -> not (Hashtbl.mem read x.id)
              | Prim { prim; _ } when prim.name = "String.to_utf8()" -> not (Hashtbl.mem read x.id)
              | Lit _ | Proj _ | Update _ | Call _ | Apply _ | Closure _ | Fn_value _ | Prim _
              | Global _ | Captured _ | Vacate _ | Reset _ | Reuse _ ->
                  false
            in
            if unread_block then rest
            else begin
              reads (Nir.expr_vars e);
              Let (x, e, rest)
            end)
    | Join j -> Join { j with handler = body known j.handler; body = body known j.body }
    | Jump j -> Jump { j with args = List.map v j.args }
    | If i -> If { cond = v i.cond; then_ = body known i.then_; else_ = body known i.else_ }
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
  let empty = { made = Ints.empty; same = Ints.empty; utf8 = Ints.empty } in
  let fns = List.map (fun (f : Nir.fn) -> { f with body = body empty f.body }) p.fns in
  { p with fns; statics = !statics }
