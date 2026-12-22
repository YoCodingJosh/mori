(* The C that both tiers write for a program's C functions: `mori build`'s wrappers and the
   thunks `mori run` compiles (D0122). The interpreter and the native backend never import
   each other, so what they share lives here, beside the Core that names the C types. *)

(** The C name of the struct [s] declares (D0118). *)
let struct_type (s : Ir.c_struct) = Printf.sprintf "mori_s%d" s.struct_id

(** How C writes [t] (D0054): a function pointer as an abstract declarator, as a prototype's
    parameter is. *)
let rec c_type (t : Ir.c_type) =
  match t with
  | C_struct s -> struct_type s
  | C_bytes -> "unsigned char"
  | C_fn f ->
      Printf.sprintf "%s (*)(%s)" (c_type f.fn_result)
        (match f.fn_params with [] -> "void" | ps -> String.concat ", " (List.map c_type ps))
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

(* How C writes a parameter's type: a [var] one is a pointer to it (D0120). *)

(** C function [x] declared as [name], bound to its symbol by an `asm` label: the program declares
    each under a name of its own, so a declaration that differs from a header's, or a name a header
    uses, does not clash (D0104), and the symbol may differ from its Mori name (D0119). *)
let param_type (p : Ir.c_param) = if p.var then c_type p.param_type ^ " *" else c_type p.param_type

let declaration ~name (x : Ir.extern_fn) =
  let params =
    match x.c_params with [] -> "void" | ps -> String.concat ", " (List.map param_type ps)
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

(** {1 Structs} *)

(** The C types [externs] and [pointer_fns] pass. *)
let types (externs : Ir.extern_fn list) (pointer_fns : Ir.pointer_fn list) =
  List.concat_map
    (fun (x : Ir.extern_fn) ->
      x.c_result :: List.map (fun (p : Ir.c_param) -> p.param_type) x.c_params)
    externs
  @ List.map
      (fun (f : Ir.pointer_fn) -> match f.op with Copy_struct s -> Ir.C_struct s | Read t -> t)
      pointer_fns

(** The structs among [types], and those the structs hold, each once, every struct after those it
    holds, so C declares each before its use. *)
let structs (types : Ir.c_type list) =
  let seen = Hashtbl.create 8 in
  let order = ref [] in
  let rec visit (t : Ir.c_type) =
    match t with
    | C_struct s when not (Hashtbl.mem seen s.struct_id) ->
        Hashtbl.replace seen s.struct_id ();
        List.iter (fun (_, f) -> visit f) s.fields;
        order := s :: !order
    | C_fn f -> List.iter visit (f.fn_result :: f.fn_params)
    | C_struct _ | C_sized _ | C_int64 | C_double | C_float | C_bool | C_int | C_uint | C_long
    | C_ulong | C_size | C_ptr | C_void | C_bytes ->
        ()
  in
  List.iter visit types;
  List.rev !order

(** The C declaration of [s]. Its fields are numbered rather than named, since a Mori field may be
    named as a C keyword is; C lays a struct out by its fields' types and order alone. *)
let struct_declaration (s : Ir.c_struct) =
  Printf.sprintf "/* `%s` (D0118). */\ntypedef struct {\n%s} %s;\n" s.struct_name
    (String.concat ""
       (List.mapi
          (fun i (name, t) -> Printf.sprintf "  %s f%d; /* %s */\n" (c_type t) i name)
          s.fields))
    (struct_type s)

(** The positions of [s]'s fields that are C doubles, which its record declares `Float`: the
    record's [floats]. *)
let float_positions (s : Ir.c_struct) =
  let is_double : Ir.c_type -> bool = function
    | C_double -> true
    | C_sized _ | C_int64 | C_float | C_bool | C_int | C_uint | C_long | C_ulong | C_size | C_ptr
    | C_void | C_struct _ | C_bytes | C_fn _ ->
        false
  in
  List.concat (List.mapi (fun i (_, t) -> if is_double t then [ i ] else []) s.fields)
