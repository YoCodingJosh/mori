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
  let forwards name (method_ : Ir.expr) =
    match method_.e with
    | Lam { params = [ x ]; body = { e = Prim { prim; args = [ { e = Var v; _ } ] }; _ }; _ } ->
        prim = name && x.id = v.id
    | _ -> false
  in
  match methods with
  | [ encode; decode ] when forwards "String.to_json" encode && forwards "String.from_json" decode
    ->
      (* Unit identifies the built-in string conversion. Its encoder can
         quote the argument directly, even through a generic call. *)
      Some (Ir.mk span (Ir.Lit Unit))
  | [
   { e = Lam { body = { e = Prim { prim = "json.object"; args }; _ }; _ }; _ };
   { e = Lam { body = { e = Prim { prim = "json.record"; _ }; _ }; _ }; _ };
  ] ->
      fields 0 [] args
  | _ -> None
