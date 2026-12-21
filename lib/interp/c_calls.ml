(* How `mori run` and `mori test` call C (D0122). Before the program starts, [source] writes a
   thunk for each C function it calls, which the `mori` command compiles into a shared
   library and loads with the stub in native/. A thunk takes the arguments as 64-bit slots
   and writes the result to another, so one OCaml signature calls every C function, and the C
   compiler that built the thunk follows the platform's calling convention. This library
   holds no C: a build without the stub, as the playground's will be, has no C_library, and
   the program's C calls are refused (E0113). *)

open Mori_core
module V = Value

(** {1 The thunks} *)

(** The symbol of the thunk of the program's [n]th C function. *)
let thunk n = Printf.sprintf "mori_i%d" n

(* The C value of slot [i], an argument of type [t]. A Float travels as its bits. *)
let argument (t : Ir.c_type) i =
  match t with
  | C_sized _ | C_int64 | C_int | C_uint | C_long | C_ulong | C_size ->
      Printf.sprintf "(%s)in[%d]" (C_abi.c_type t) i
  | C_double -> Printf.sprintf "mori_i_double(in[%d])" i
  | C_float -> Printf.sprintf "(float)mori_i_double(in[%d])" i
  | C_bool -> Printf.sprintf "in[%d] != 0" i
  | C_ptr -> Printf.sprintf "(void *)(intptr_t)in[%d]" i
  | C_void -> Mori_diag.Ice.fail "C_calls.argument: a C function parameter of type void"

(* The statement that makes the call [call], of type [t], and puts its value in the result slot.
   An integer is extended to 64 bits as its type is signed or not, so the slot reads back as the
   number C gave. *)
let result (t : Ir.c_type) call =
  match t with
  | C_sized _ | C_int64 | C_int | C_uint | C_long | C_ulong | C_size ->
      Printf.sprintf "out[0] = (int64_t)%s;" call
  | C_double -> Printf.sprintf "out[0] = mori_i_bits(%s);" call
  | C_float -> Printf.sprintf "out[0] = mori_i_bits((double)%s);" call
  | C_bool -> Printf.sprintf "out[0] = %s ? 1 : 0;" call
  | C_ptr -> Printf.sprintf "out[0] = (int64_t)(intptr_t)%s;" call
  | C_void -> call ^ ";"

let prelude =
  "/* The thunks `mori run` calls C through (D0122), written for one program. */\n\n\
   #include <stdbool.h>\n\
   #include <stddef.h>\n\
   #include <stdint.h>\n\
   #include <string.h>\n\n" ^ C_abi.symbol_macros
  ^ "#define MORI_THUNK __attribute__((visibility(\"default\"))) void\n\n\
     static double mori_i_double(int64_t bits) {\n\
    \  double d;\n\
    \  memcpy(&d, &bits, sizeof d);\n\
    \  return d;\n\
     }\n\
     static int64_t mori_i_bits(double d) {\n\
    \  int64_t bits;\n\
    \  memcpy(&bits, &d, sizeof bits);\n\
    \  return bits;\n\
     }\n"

(** The C of the thunks of [externs], the program's C functions in order. *)
let source (externs : Ir.extern_fn list) =
  let b = Buffer.create 4096 in
  Buffer.add_string b prelude;
  List.iteri
    (fun n (x : Ir.extern_fn) ->
      let symbol = thunk n ^ "_symbol" in
      let call =
        Printf.sprintf "%s(%s)" symbol
          (String.concat ", " (List.mapi (fun i t -> argument t i) x.c_params))
      in
      Printf.bprintf b
        "\n\
         /* `%s` */\n\
         %s\n\
         MORI_THUNK %s(const int64_t *in, int64_t *out) {\n\
        \  (void)in;\n\
        \  (void)out;\n\
        \  %s\n\
         }\n"
        x.c_name
        (C_abi.declaration ~name:symbol x)
        (thunk n) (result x.c_result call))
    externs;
  Buffer.contents b

(** {1 Calls} *)

(* How wide the platform's C type [name] is, as Prims_bytes makes its values. *)
let width name = List.assoc name Prims_bytes.c_integers
let sized (s : Ir.sized option) n = match s with None -> V.int64 n | Some s -> V.Sized (s, n)

(* The slot of [v], an argument of type [t]. *)
let slot (lib : C_library.t) (t : Ir.c_type) (v : V.t) =
  match (t, v) with
  | (C_sized _ | C_int64 | C_int | C_uint | C_long | C_ulong | C_size), Sized (_, n) -> n
  | (C_sized _ | C_int64 | C_int | C_uint | C_long | C_ulong | C_size), (Int _ | Wide _) ->
      V.to_int v
  | (C_double | C_float), Float f -> Int64.bits_of_float f
  | C_bool, Bool b -> if b then 1L else 0L
  | C_ptr, Pointer (Address a) -> a
  | C_ptr, Pointer (Memory m) -> lib.address m
  | ( ( C_sized _ | C_int64 | C_int | C_uint | C_long | C_ulong | C_size | C_double | C_float
      | C_bool | C_ptr | C_void ),
      _ ) ->
      V.wrong "a C value" v

(* The Mori value of the result slot [n], of type [t], as a built program makes it (D0104). *)
let value (t : Ir.c_type) n : V.t =
  match t with
  | C_sized s -> V.Sized (s, n)
  | C_int64 -> V.int64 n
  | C_int -> sized (width "CInt") n
  | C_uint -> sized (width "CUInt") n
  | C_long -> sized (width "CLong") n
  | C_ulong -> sized (width "CULong") n
  | C_size -> sized (width "CSize") n
  | C_double | C_float -> V.Float (Int64.float_of_bits n)
  | C_bool -> V.bool (n <> 0L)
  | C_ptr -> V.Pointer (Address n)
  | C_void -> V.Unit

(** Each of [externs] as a function the program calls, which calls its thunk in [lib]. *)
let functions (lib : C_library.t) (externs : Ir.extern_fn list) =
  List.mapi
    (fun n (x : Ir.extern_fn) ->
      let arity = List.length x.c_params in
      let fn args =
        let input = Bytes.create (8 * arity) in
        List.iteri (fun i t -> Bytes.set_int64_ne input (8 * i) (slot lib t args.(i))) x.c_params;
        let output = Bytes.make 8 '\000' in
        lib.call n input output;
        value x.c_result (Bytes.get_int64_ne output 0)
      in
      (x.ext, V.Native { name = x.c_name; arity; fn }))
    externs
