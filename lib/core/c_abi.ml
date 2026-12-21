(* The C that both tiers write for a program's C functions: `mori build`'s wrappers and the
   thunks `mori run` compiles (D0122). The interpreter and the native backend never import
   each other, so what they share lives here, beside the Core that names the C types. *)

(** How C writes [t] (D0054). *)
let c_type (t : Ir.c_type) =
  match t with
  | C_sized I8 -> "int8_t"
  | C_sized I16 -> "int16_t"
  | C_sized I32 -> "int32_t"
  | C_sized U8 -> "uint8_t"
  | C_sized U16 -> "uint16_t"
  | C_sized U32 -> "uint32_t"
  | C_sized U64 -> "uint64_t"
  | C_int64 -> "int64_t"
  | C_double -> "double"
  | C_float -> "float"
  | C_bool -> "bool"
  | C_int -> "int"
  | C_uint -> "unsigned int"
  | C_long -> "long"
  | C_ulong -> "unsigned long"
  | C_size -> "size_t"
  | C_ptr -> "void *"
  | C_void -> "void"

(** [s] as a C string literal. Everything but printable ASCII is an octal escape, and so is `?`,
    which could start a trigraph. *)
let c_string s =
  let b = Buffer.create (String.length s + 2) in
  Buffer.add_char b '"';
  String.iter
    (fun c ->
      match c with
      | ' ' .. '~' when c <> '"' && c <> '\\' && c <> '?' -> Buffer.add_char b c
      | _ -> Printf.bprintf b "\\%03o" (Char.code c))
    s;
  Buffer.add_char b '"';
  Buffer.contents b

(** The macros [declaration] needs, which `mori.h` defines for a built program. The symbol of a C
    function as the platform's assembler spells it is `_name` on macOS. *)
let symbol_macros =
  "#define MORI_C_QUOTE_(x) #x\n\
   #define MORI_C_QUOTE(x) MORI_C_QUOTE_(x)\n\
   #define MORI_C_SYMBOL(name) MORI_C_QUOTE(__USER_LABEL_PREFIX__) name\n"

(** C function [x] declared as [name], bound to its symbol by an `asm` label: the program declares
    each under a name of its own, so a declaration that differs from a header's, or a name a header
    uses, does not clash (D0104), and the symbol may differ from its Mori name (D0119). *)
let declaration ~name (x : Ir.extern_fn) =
  let params =
    match x.c_params with [] -> "void" | ps -> String.concat ", " (List.map c_type ps)
  in
  Printf.sprintf "%s %s(%s) __asm__(MORI_C_SYMBOL(%s));" (c_type x.c_result) name params
    (c_string x.symbol)

(** The libraries [externs] come from, each once, in the order first used: `from "z"` links `-lz`
    (D0054). C's own library needs no flag. *)
let libraries (externs : Ir.extern_fn list) =
  List.fold_left
    (fun seen (x : Ir.extern_fn) ->
      match x.library with
      | Some l when not (List.mem l seen) -> seen @ [ l ]
      | Some _ | None -> seen)
    [] externs
