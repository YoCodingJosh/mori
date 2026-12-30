(* Select at most one decode and one text producer per function, each with
   its own buffer for the lifetime of the call. A decoded record includes the
   Ok wrapper and its strings, so follow field reads back to the result.
   Neither JSON reader keeps the input text. Passing a block to a jump could
   keep it for another iteration.

   As for a literal, a local block has count zero and cannot be reused by
   Reset. A fallback produces ordinary owned blocks, so Emit must keep the
   usual counting in both cases. *)
let select ~reps ~const_comparisons body =
  let escapes = Hashtbl.create 16 in
  let keep (v : Nir.var) = if Nir.rep_of reps v = Nir.Boxed then Hashtbl.replace escapes v.id () in
  let json = ref None and text = ref None in
  let rec visit (b : Nir.body) =
    match b with
    | Let (x, e, rest) -> (
        visit rest;
        let retained = Hashtbl.mem escapes x.id in
        match e with
        | Proj { target; _ } -> if retained then keep target
        | Reset _ -> ()
        | Prim { prim; _ } when prim.name = "String.length()" || Prim_table.reads_bytes prim -> ()
        (* The fast loop's const comparison assumes the bytes at a given
           address never change. A frame buffer may be filled again. *)
        | Prim { prim; _ }
          when (prim.name = "==" || prim.name = "!=") && not (Nir.Vars.mem x.id const_comparisons)
          ->
            ()
        | Prim { prim; args = [ dict; _ ]; _ } when prim.name = "json.decode(_:)" ->
            keep dict;
            if not retained then json := Some x.id
        | Prim { prim; args; _ }
          when prim == Prim_table.line_at || prim.name = "Bytes.to_hex()"
               || prim.name = "json.encode(_:)"
               || prim.name = "List[String].join(_:)" ->
            List.iter keep args;
            if not retained then text := Some x.id
        | Lit _ | Make _ | Update _ | Call _ | Apply _ | Closure _ | Fn_value _ | Prim _ | Global _
        | Captured _ | Vacate _ | Reuse _ ->
            List.iter keep (Nir.expr_vars e))
    | Join j ->
        visit j.handler;
        visit j.body
    | Jump j -> List.iter keep j.args
    | If i ->
        visit i.then_;
        visit i.else_
    | Switch s ->
        List.iter (fun (_, b) -> visit b) s.cases;
        Option.iter visit s.default
    | Inc (_, next) | Dec (_, next) -> visit next
    | Return x | Panic { message = x; _ } -> keep x
  in
  visit body;
  (!json, !text)
