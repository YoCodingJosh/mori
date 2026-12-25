module Ir = Mori_core.Ir

(* A `FromJson` dictionary has one method (Core.Derive.from_json_dict). For a record of
   primitive fields, keep the layout beside it so decode can read straight into the record.
   The function that builds the record has the declared types, even when the dictionary is
   passed through generic code. Each string is the layout tag followed by the quoted JSON
   key. *)
let layout span (methods : Ir.expr list) =
  let tag ~float index ty =
    match Mori_types.Ty.repr ty with
    | Con (d, []) when d.module_path = "std/prelude" -> (
        match d.name with
        | "Int" | "Int64" -> Some "i"
        | "String" -> Some "s"
        | "Bool" -> Some "b"
        | "Float" -> Some (if Nir.holds_double ~float index then "d" else "f")
        | _ -> None)
    | Con _ | Tuple _ | Fn _ | Var _ | Param _ | Error -> None
  in
  (* [specs] is each field's name, whether it is declared `Float`, and its converter. *)
  let rec fields index rev (specs : Ir.expr list) (made : Ir.var list) =
    match (specs, made) with
    | [], [] -> Some (Ir.mk span (Ir.Tuple (List.rev rev)))
    | { e = Lit (String name); _ } :: { e = Lit (Bool float); _ } :: _ :: specs, x :: made
      when not (String.contains name '"' || String.contains name '\\') -> (
        match tag ~float index x.ty with
        | Some tag ->
            let key = Ir.mk span (Ir.Lit (String (tag ^ "\"" ^ name ^ "\""))) in
            fields (index + 1) (key :: rev) specs made
        | None -> None)
    | _ -> None
  in
  let forwards name (method_ : Ir.expr) =
    match method_.e with
    | Lam { params = [ x ]; body = { e = Prim { prim; args = [ { e = Var v; _ } ] }; _ }; _ } ->
        prim = name && x.id = v.id
    | _ -> false
  in
  match methods with
  | [ method_ ] when forwards "String.to_json" method_ || forwards "String.from_json" method_ ->
      (* Unit identifies the built-in string conversion. Its encoder can
         quote the argument directly, even through a generic call. *)
      Some (Ir.mk span (Ir.Lit Unit))
  | [
   {
     e =
       Lam
         {
           body =
             {
               e =
                 Prim
                   {
                     prim = "json.record";
                     args = [ _; { e = Tuple specs; _ }; { e = Lam { params; _ }; _ } ];
                   };
               _;
             };
           _;
         };
     _;
   };
  ] ->
      fields 0 [] specs params
  | _ -> None
