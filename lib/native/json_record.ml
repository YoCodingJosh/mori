module Ir = Mori_core.Ir

(* A derived Json dictionary has two methods (Core.Derive.json_dict). For a
   record of primitive fields, keep the layout beside them so decode can read
   straight into the record. The encoder's field reads carry the declared type
   and storage, even when the dictionary is passed through generic code.
   Each string is the layout tag followed by the quoted JSON key. *)
let layout span (methods : Ir.expr list) =
  let rec fields position rev (xs : Ir.expr list) =
    match xs with
    | [] -> Some (Ir.mk span (Ir.Tuple (List.rev rev)))
    | { e = Lit (String key); _ }
      :: { e = App { args = [ { e = Field { ty; name; float; index; _ }; _ } ]; _ }; _ }
      :: rest
      when index = position && key = name
           && not (String.contains name '"' || String.contains name '\\') -> (
        let next tag =
          let key = Ir.mk span (Ir.Lit (String (tag ^ "\"" ^ name ^ "\""))) in
          fields (position + 1) (key :: rev) rest
        in
        match Mori_types.Ty.repr ty with
        | Con (d, []) when d.module_path = "std/prelude" -> (
            match d.name with
            | "Int" | "Int64" -> next "i"
            | "String" -> next "s"
            | "Bool" -> next "b"
            | "Float" -> next (if Nir.holds_double ~float index then "d" else "f")
            | _ -> None)
        | Con _ | Tuple _ | Fn _ | Var _ | Param _ | Error -> None)
    | _ -> None
  in
  match methods with
  | [
   { e = Lam { body = { e = Prim { prim = "json.object"; args }; _ }; _ }; _ };
   { e = Lam { body = { e = Prim { prim = "json.record"; _ }; _ }; _ }; _ };
  ] ->
      fields 0 [] args
  | _ -> None

(* A decoded record used only in this function can live in a caller-owned
   buffer, including its strings and Ok wrapper. Follow field reads back to
   the result. Only unboxed values, tag tests and lengths may leave the
   buffer. Even passing a block to a jump could keep it for another iteration.

   Reference counting and Reset are harmless: as for a literal, these blocks
   have count zero and cannot be reused. A fallback produces ordinary owned
   blocks, so Emit must keep the usual counting in both cases. Reserve at most
   one buffer of each kind per function, dedicated to one call site. A line
   used only as input to decode can share the same lifetime. Neither JSON
   reader keeps any reference to its input. *)
let local ~reps body =
  let escapes = Hashtbl.create 16 in
  let keep (v : Nir.var) = if Nir.rep_of reps v = Nir.Boxed then Hashtbl.replace escapes v.id () in
  let chosen = ref None and line = ref None in
  let rec visit (b : Nir.body) =
    match b with
    | Let (x, e, rest) -> (
        visit rest;
        let retained = Hashtbl.mem escapes x.id in
        match e with
        | Proj { target; _ } -> if retained then keep target
        | Reset _ -> ()
        | Prim { prim; _ } when prim.name = "String.length()" -> ()
        | Prim { prim; args = [ dict; _ ]; _ } when prim.name = "json.decode(_:)" ->
            keep dict;
            if not retained then chosen := Some x.id
        | Prim { prim; args; _ } when prim == Prim_table.line_at ->
            List.iter keep args;
            if not retained then line := Some x.id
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
  (!chosen, !line)
