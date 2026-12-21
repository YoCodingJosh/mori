(* The C form of a Mori type that C takes: a C function's parameters and result, a C struct's
   fields, what a pointer reads and the functions C calls back (D0054, D0118, D0121). The checker has made sure the type has one. *)

open Mori_diag
module Def = Mori_resolve.Def
module Ty = Mori_types.Ty
module L = Lctx

(* How a C function takes or gives a value of type [t], which the checker found C has
   (Externs). The C types are the prelude's, so their names say which they are. *)
let rec of_type (ctx : L.t) span t : Ir.c_type =
  let k = ctx.st.env.known in
  match Ty.repr t with
  | Tuple [] -> C_void
  | Con (d, []) when Mori_types.Externs.is_struct d -> (
      match Hashtbl.find_opt ctx.st.env.decls d.id with
      | Some { body = Record fields; _ } ->
          C_struct
            {
              struct_id = d.id;
              struct_name = d.name;
              fields = List.map (fun ((f : Def.t), t) -> (f.name, of_type ctx span t)) fields;
            }
      | Some { body = Variants _ | Opaque _ | Built_in | Other; _ } | None ->
          Ice.fail "Lc_type.of_type: the C struct `%s` is not a record" d.name)
  | Con (d, [ _ ]) when Mori_types.Known.is d k.ptr -> C_ptr
  | Fn (params, result) ->
      C_fn { fn_params = List.map (of_type ctx span) params; fn_result = of_type ctx span result }
  | Con (d, []) when Mori_types.Known.is d k.bytes -> C_bytes
  | Con (d, []) when List.exists (Mori_types.Known.is d) k.c_scalars -> (
      match d.name with
      | "Int8" -> C_sized I8
      | "Int16" -> C_sized I16
      | "Int32" -> C_sized I32
      | "Int64" -> C_int64
      | "UInt8" -> C_sized U8
      | "UInt16" -> C_sized U16
      | "UInt32" -> C_sized U32
      | "UInt64" -> C_sized U64
      | "Float" -> C_double
      | "Bool" -> C_bool
      | "CInt" -> C_int
      | "CUInt" -> C_uint
      | "CLong" -> C_long
      | "CULong" -> C_ulong
      | "CSize" -> C_size
      | "CFloat" -> C_float
      | name -> Ice.fail "Lc_type.of_type: the C type `%s` has no C form" name)
  | Con _ | Tuple _ | Var _ | Param _ | Error ->
      Ice.fail "Lc_type.of_type: a C function's type at %d is not a C type" span.Span.start
