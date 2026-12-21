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

(** How many slots a value of type [t] takes: one for each scalar, a struct's fields' in order
    (D0118), and none for a void result. *)
let rec width (t : Ir.c_type) =
  match t with
  | C_sized _ | C_int64 | C_int | C_uint | C_long | C_ulong | C_size | C_double | C_float | C_bool
  | C_ptr ->
      1
  | C_void -> 0
  | C_struct s -> List.fold_left (fun n (_, f) -> n + width f) 0 s.fields
  (* A [var] parameter's bytes: the address of memory the interpreter made, read back after. *)
  | C_bytes -> 1

(* The C value of [slot], of the scalar type [t]. A Float travels as its bits. *)
let scalar_in (t : Ir.c_type) slot =
  match t with
  | C_sized _ | C_int64 | C_int | C_uint | C_long | C_ulong | C_size ->
      Printf.sprintf "(%s)%s" (C_abi.c_type t) slot
  | C_double -> Printf.sprintf "mori_i_double(%s)" slot
  | C_float -> Printf.sprintf "(float)mori_i_double(%s)" slot
  | C_bool -> Printf.sprintf "%s != 0" slot
  | C_ptr -> Printf.sprintf "(void *)(intptr_t)%s" slot
  | C_void | C_struct _ | C_bytes ->
      Mori_diag.Ice.fail "C_calls.scalar_in: %s is no scalar" (C_abi.c_type t)

(* The slot of [value], of the scalar type [t]. An integer is extended to 64 bits as its type is
   signed or not, so the slot reads back as the number C gave. *)
let scalar_out (t : Ir.c_type) value =
  match t with
  | C_sized _ | C_int64 | C_int | C_uint | C_long | C_ulong | C_size ->
      Printf.sprintf "(int64_t)%s" value
  | C_double -> Printf.sprintf "mori_i_bits(%s)" value
  | C_float -> Printf.sprintf "mori_i_bits((double)%s)" value
  | C_bool -> Printf.sprintf "%s ? 1 : 0" value
  | C_ptr -> Printf.sprintf "(int64_t)(intptr_t)%s" value
  | C_void | C_struct _ | C_bytes ->
      Mori_diag.Ice.fail "C_calls.scalar_out: %s is no scalar" (C_abi.c_type t)

(* The C value of type [t] whose slots start at [slots]. *)
let value_in (t : Ir.c_type) slots =
  match t with
  | C_struct s -> Printf.sprintf "%s_in(%s)" (C_abi.struct_type s) slots
  | C_bytes -> Printf.sprintf "(unsigned char *)(intptr_t)(%s)[0]" slots
  | C_sized _ | C_int64 | C_int | C_uint | C_long | C_ulong | C_size | C_double | C_float | C_bool
  | C_ptr | C_void ->
      scalar_in t (Printf.sprintf "(%s)[0]" slots)

(* The statement that puts [value], of type [t], in the slots at [slots]. *)
let value_out (t : Ir.c_type) value slots =
  match t with
  | C_struct s -> Printf.sprintf "%s_out(%s, %s);" (C_abi.struct_type s) value slots
  | C_void -> value ^ ";"
  | C_sized _ | C_int64 | C_int | C_uint | C_long | C_ulong | C_size | C_double | C_float | C_bool
  | C_ptr ->
      Printf.sprintf "(%s)[0] = %s;" slots (scalar_out t value)
  | C_bytes -> Mori_diag.Ice.fail "C_calls.value_out: C gives no bytes but through memory"

(* What reads struct [s] from slots and writes it to them, field by field. *)
let struct_slots b (s : Ir.c_struct) =
  let name = C_abi.struct_type s in
  let offsets = snd (List.fold_left_map (fun o (_, t) -> (o + width t, o)) 0 s.fields) in
  Printf.bprintf b "static %s %s_in(const int64_t *in) {\n  %s s;\n" name name name;
  List.iteri
    (fun i ((_, t), o) ->
      Printf.bprintf b "  s.f%d = %s;\n" i (value_in t (Printf.sprintf "in + %d" o)))
    (List.combine s.fields offsets);
  Printf.bprintf b "  return s;\n}\n";
  Printf.bprintf b "static void %s_out(%s s, int64_t *out) {\n" name name;
  List.iteri
    (fun i ((_, t), o) ->
      Printf.bprintf b "  %s\n"
        (value_out t (Printf.sprintf "s.f%d" i) (Printf.sprintf "out + %d" o)))
    (List.combine s.fields offsets);
  Printf.bprintf b "}\n"

let prelude =
  "/* The thunks `mori run` calls C through (D0122), written for one program. */\n\n\
   #include <stdbool.h>\n\
   #include <stddef.h>\n\
   #include <stdint.h>\n\
   #include <stdlib.h>\n\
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

(* The thunk of pointer function [f], the [n]th thunk (D0118). A struct's copy is memory the
   thunk allocates, which the interpreter frees once the pointer is gone; its address and size
   come back. A read takes the pointer, never null, and copies the bytes, which may lie
   anywhere. *)
let pointer_thunk b n (f : Ir.pointer_fn) =
  match f.op with
  | Copy_struct s ->
      let t = C_abi.struct_type s in
      Printf.bprintf b
        "\n\
         /* `%s.ptr()` */\n\
         MORI_THUNK %s(const int64_t *in, int64_t *out) {\n\
        \  %s s = %s_in(in);\n\
        \  void *copy = malloc(sizeof s);\n\
        \  if (!copy) abort();\n\
        \  memcpy(copy, &s, sizeof s);\n\
        \  out[0] = (int64_t)(intptr_t)copy;\n\
        \  out[1] = (int64_t)sizeof s;\n\
         }\n"
        s.struct_name (thunk n) t t
  | Read t ->
      Printf.bprintf b
        "\n\
         /* `p.read()` of a `%s` */\n\
         MORI_THUNK %s(const int64_t *in, int64_t *out) {\n\
        \  %s x;\n\
        \  memcpy(&x, (const void *)(intptr_t)in[0], sizeof x);\n\
        \  %s\n\
         }\n"
        (C_abi.c_type t) (thunk n) (C_abi.c_type t) (value_out t "x" "out")

(* What C writes back to the result slots for parameter [p]: a scalar or struct [var] one's
   value, after the result. A [var] Bytes is memory the interpreter reads itself. *)
let written (p : Ir.c_param) =
  match p.param_type with
  | C_bytes -> 0
  | C_sized _ | C_int64 | C_int | C_uint | C_long | C_ulong | C_size | C_double | C_float | C_bool
  | C_ptr | C_void | C_struct _ ->
      if p.var then width p.param_type else 0

(* The thunk of C function [x], the [n]th thunk. A [var] parameter that is not Bytes is a local
   C writes through a pointer, put in the result slots after the result (D0120). *)
let c_thunk b n (x : Ir.extern_fn) =
  let symbol = thunk n ^ "_symbol" in
  let offsets =
    snd (List.fold_left_map (fun o (p : Ir.c_param) -> (o + width p.param_type, o)) 0 x.c_params)
  in
  let locals = List.mapi (fun i p -> (Printf.sprintf "v%d" i, p)) x.c_params in
  let local_var ((_ : string), (p : Ir.c_param)) = p.var && written p > 0 in
  let declare =
    String.concat ""
      (List.map2
         (fun ((v, (p : Ir.c_param)) as l) o ->
           if local_var l then
             Printf.sprintf "  %s %s = %s;\n" (C_abi.c_type p.param_type) v
               (value_in p.param_type (Printf.sprintf "in + %d" o))
           else "")
         locals offsets)
  in
  let call =
    Printf.sprintf "%s(%s)" symbol
      (String.concat ", "
         (List.map2
            (fun ((v, (p : Ir.c_param)) as l) o ->
              if local_var l then "&" ^ v else value_in p.param_type (Printf.sprintf "in + %d" o))
            locals offsets))
  in
  let stores =
    snd
      (List.fold_left_map
         (fun at ((v, (p : Ir.c_param)) as l) ->
           if local_var l then
             ( at + written p,
               Printf.sprintf "  %s\n" (value_out p.param_type v (Printf.sprintf "out + %d" at)) )
           else (at, ""))
         (width x.c_result) locals)
  in
  Printf.bprintf b
    "\n\
     /* `%s` */\n\
     %s\n\
     MORI_THUNK %s(const int64_t *in, int64_t *out) {\n\
    \  (void)in;\n\
    \  (void)out;\n\
     %s  %s\n\
     %s}\n"
    x.c_name
    (C_abi.declaration ~name:symbol x)
    (thunk n) declare (value_out x.c_result call "out") (String.concat "" stores)

(** The C of the thunks of [externs], the program's C functions in order, and then of its
    [pointer_fns]. *)
let source (externs : Ir.extern_fn list) (pointer_fns : Ir.pointer_fn list) =
  let b = Buffer.create 4096 in
  Buffer.add_string b prelude;
  List.iter
    (fun s ->
      Buffer.add_char b '\n';
      Buffer.add_string b (C_abi.struct_declaration s);
      struct_slots b s)
    (C_abi.structs (C_abi.types externs pointer_fns));
  List.iteri (fun n x -> c_thunk b n x) externs;
  List.iteri (fun i f -> pointer_thunk b (List.length externs + i) f) pointer_fns;
  Buffer.contents b

(** {1 Calls} *)

(* How wide the platform's C type [name] is, as Prims_bytes makes its values. *)
let platform name = List.assoc name Prims_bytes.c_integers
let sized (s : Ir.sized option) n = match s with None -> V.int64 n | Some s -> V.Sized (s, n)

(* The slot of [v], an argument of the scalar type [t]. *)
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
      | C_bool | C_ptr | C_void | C_struct _ | C_bytes ),
      _ ) ->
      V.wrong "a C value" v

(* The Mori value of [n], a result slot of the scalar type [t], as a built program makes it
   (D0104). *)
let scalar (t : Ir.c_type) n : V.t =
  match t with
  | C_sized s -> V.Sized (s, n)
  | C_int64 -> V.int64 n
  | C_int -> sized (platform "CInt") n
  | C_uint -> sized (platform "CUInt") n
  | C_long -> sized (platform "CLong") n
  | C_ulong -> sized (platform "CULong") n
  | C_size -> sized (platform "CSize") n
  | C_double | C_float -> V.Float (Int64.float_of_bits n)
  | C_bool -> V.bool (n <> 0L)
  | C_ptr -> V.Pointer (Address n)
  | C_void | C_struct _ | C_bytes ->
      Mori_diag.Ice.fail "C_calls.scalar: %s is no scalar" (C_abi.c_type t)

(* Writes [v], of type [t], to [slots] from slot [at], a struct field by field (D0118), and gives
   the slot after it. *)
let rec write lib (t : Ir.c_type) (v : V.t) slots at =
  match (t, v) with
  | C_struct s, Record { fields; _ } when Array.length fields = List.length s.fields ->
      List.fold_left2 (fun at (_, f) x -> write lib f x slots at) at s.fields (Array.to_list fields)
  | C_struct _, _ -> V.wrong "a C struct" v
  | C_void, _ -> at
  | C_bytes, _ -> Mori_diag.Ice.fail "C_calls.write: a `var` Bytes is memory, not a slot"
  | ( ( C_sized _ | C_int64 | C_int | C_uint | C_long | C_ulong | C_size | C_double | C_float
      | C_bool | C_ptr ),
      _ ) ->
      Bytes.set_int64_ne slots (8 * at) (slot lib t v);
      at + 1

(* The value of type [t] in [slots] from slot [at], and the slot after it. *)
let rec read (t : Ir.c_type) slots at =
  match t with
  | C_struct s ->
      let at, fields =
        List.fold_left_map
          (fun at (_, f) ->
            let v, next = read f slots at in
            (next, v))
          at s.fields
      in
      (V.Record { type_name = s.struct_name; fields = Array.of_list fields }, at)
  | C_void -> (V.Unit, at)
  | C_bytes -> Mori_diag.Ice.fail "C_calls.read: a `var` Bytes is memory, not a slot"
  | C_sized _ | C_int64 | C_int | C_uint | C_long | C_ulong | C_size | C_double | C_float | C_bool
  | C_ptr ->
      (scalar t (Bytes.get_int64_ne slots (8 * at)), at + 1)

(* The function that calls thunk [n] with arguments for [params], giving a value of type
   [result], or with [var] parameters, a tuple of it and what C wrote to each (D0120). A [var]
   Bytes is copied into memory C writes, which becomes the new value, as long as the old. *)
let caller (lib : C_library.t) n (params : Ir.c_param list) result args =
  let input =
    Bytes.create (8 * List.fold_left (fun w (p : Ir.c_param) -> w + width p.param_type) 0 params)
  in
  let buffers =
    snd
      (List.fold_left_map
         (fun at (i, (p : Ir.c_param)) ->
           match p.param_type with
           | C_bytes ->
               let s = Prims_bytes.bytes args.(i) in
               let memory = Prims_bytes.c_memory s in
               Bytes.set_int64_ne input (8 * at) (lib.address memory);
               (at + 1, Some (memory, String.length s))
           | C_sized _ | C_int64 | C_int | C_uint | C_long | C_ulong | C_size | C_double | C_float
           | C_bool | C_ptr | C_void | C_struct _ ->
               (write lib p.param_type args.(i) input at, None))
         0
         (List.mapi (fun i p -> (i, p)) params))
  in
  let outputs = width result + List.fold_left (fun w p -> w + written p) 0 params in
  let output = Bytes.make (8 * Int.max 1 outputs) '\000' in
  lib.call n input output;
  let value, after = read result output 0 in
  if not (List.exists (fun (p : Ir.c_param) -> p.var) params) then value
  else
    let wrote =
      snd
        (List.fold_left_map
           (fun at ((p : Ir.c_param), buffer) ->
             match (p.var, buffer) with
             | true, Some (memory, length) ->
                 (at, Some (V.Bytes (String.init length (Bigarray.Array1.get memory))))
             | true, None ->
                 let v, next = read p.param_type output at in
                 (next, Some v)
             | false, (Some _ | None) -> (at, None))
           after (List.combine params buffers))
    in
    V.Tuple (Array.of_list (value :: List.filter_map Fun.id wrote))

(* Pointer function [f] as a function the program calls, which calls thunk [n] (D0118). *)
let pointer (lib : C_library.t) n (f : Ir.pointer_fn) =
  let fn =
    match f.op with
    | Copy_struct s ->
        fun args ->
          let input = Bytes.create (8 * width (C_struct s)) in
          ignore (write lib (C_struct s) args.(0) input 0);
          let output = Bytes.create 16 in
          lib.call n input output;
          let size = Int64.to_int (Bytes.get_int64_ne output 8) in
          V.Pointer (Memory (lib.adopt (Bytes.get_int64_ne output 0) size))
    | Read t -> caller lib n [ { param_type = C_ptr; var = false } ] t
  in
  (f.pointer_fn, V.Native { name = f.pointer_fn.gname; arity = 1; fn })

(** Each of [externs] and [pointer_fns] as a function the program calls, which calls its thunk in
    [lib]. *)
let functions (lib : C_library.t) (externs : Ir.extern_fn list) (pointer_fns : Ir.pointer_fn list) =
  List.mapi
    (fun n (x : Ir.extern_fn) ->
      ( x.ext,
        V.Native
          {
            name = x.c_name;
            arity = List.length x.c_params;
            fn = caller lib n x.c_params x.c_result;
          } ))
    externs
  @ List.mapi (fun i f -> pointer lib (List.length externs + i) f) pointer_fns
