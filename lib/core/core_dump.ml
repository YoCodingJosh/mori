(* Core as S-expressions, for `mori dump core` and golden tests. A variable prints as its
   name and id, so shadowed names stay apart; a binder also shows its type. Spans are left
   out, as in `mori parse`. *)

open Ir
module S = Mori_syntax.Sexp
module Ty_print = Mori_types.Ty_print

let atom s = S.Atom s
let tagged tag items = S.List (S.Atom tag :: items)
let var v = atom (Printf.sprintf "%s/%d" v.name v.id)
let binder ~here v = S.List [ var v; atom (Ty_print.to_string ~here v.ty) ]

let sized = function
  | I8 -> "i8"
  | I16 -> "i16"
  | I32 -> "i32"
  | U8 -> "u8"
  | U16 -> "u16"
  | U32 -> "u32"
  | U64 -> "u64"

let lit = function
  | Int n -> atom (Int64.to_string n)
  | Sized (s, n) -> atom (Int64.to_string n ^ sized s)
  | Big s -> atom (s ^ "n")
  | Float f -> atom (Printf.sprintf "%h" f)
  | Decimal s -> atom (s ^ "d")
  | Bool b -> atom (string_of_bool b)
  | String s -> atom (S.quote s)
  | Duration ns -> atom (Int64.to_string ns ^ "ns")
  | Unit -> atom "()"
  | Type { ty; here } -> tagged "type" [ atom (Mori_types.Ty_print.to_string ~here ty) ]

let test = function Tag c -> atom (Printf.sprintf "%s#%d" c.con_name c.tag) | Lit l -> lit l

let rec expr ~here (e : expr) =
  let expr = expr ~here and binder = binder ~here in
  match e.e with
  | Lit l -> lit l
  | Var v -> var v
  | Global g -> atom ("@" ^ g.gname)
  | Lam { params; body; name = _ } -> tagged "fn" [ S.List (List.map binder params); expr body ]
  | App { fn; args } -> S.List (expr fn :: List.map expr args)
  | Prim { prim; args } -> tagged ("%" ^ prim) (List.map expr args)
  | Let { var; value; body } -> tagged "let" [ binder var; expr value; expr body ]
  | Let_rec { bindings; body } ->
      tagged "letrec"
        [
          S.List (List.map (fun (v, value) -> S.List [ binder v; expr value ]) bindings); expr body;
        ]
  | Let_mut { var; value; body } -> tagged "var" [ binder var; expr value; expr body ]
  | Assign { var = v; value } -> tagged "set" [ var v; expr value ]
  | Seq (a, b) -> tagged "seq" [ expr a; expr b ]
  | If { cond; then_; else_ } -> tagged "if" [ expr cond; expr then_; expr else_ ]
  | Construct { con; args } -> S.List (atom con.con_name :: List.map expr args)
  | Record { type_name; fields; floats = _ } ->
      tagged "record" (atom type_name :: List.map expr fields)
  | Tuple es -> tagged "tuple" (List.map expr es)
  | Field { target; name; index = _; ty = _; float = _ } -> tagged ("." ^ name) [ expr target ]
  | Update { target; name; value; index = _; float = _ } ->
      tagged ("with." ^ name) [ expr target; expr value ]
  | Proj { target; index } -> tagged (Printf.sprintf ".%d" index) [ expr target ]
  | Switch { scrutinee; cases; default } ->
      tagged "switch"
        ((expr scrutinee :: List.map (fun (t, body) -> S.List [ test t; expr body ]) cases)
        @ match default with Some d -> [ tagged "else" [ expr d ] ] | None -> [])
  | For { var; collection; body } -> tagged "for" [ binder var; expr collection; expr body ]
  | Join { label; params; handler; body } ->
      tagged "join"
        [
          atom (Printf.sprintf "k%d" label);
          S.List (List.map binder params);
          expr handler;
          expr body;
        ]
  | Jump { label; args } -> tagged "jump" (atom (Printf.sprintf "k%d" label) :: List.map expr args)
  | Break -> atom "break"
  | Continue -> atom "continue"
  | Return e -> tagged "return" [ expr e ]
  | Panic e -> tagged "panic" [ expr e ]
  | Spawn { actor; args } -> tagged "spawn" (atom ("@" ^ actor.gname) :: List.map expr args)
  | Send { target; message; args; limit; reply } ->
      let limit = Option.to_list (Option.map (fun l -> tagged "within" [ expr l ]) limit) in
      tagged (reply_tag reply) ((expr target :: atom message :: List.map expr args) @ limit)

and reply_tag = function Cast -> "cast" | Call -> "call" | Try -> "try" | Async -> "async"

let rec c_type (t : Ir.c_type) =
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
  | C_uint -> "unsigned"
  | C_long -> "long"
  | C_ulong -> "unsigned-long"
  | C_size -> "size_t"
  | C_ptr -> "ptr"
  | C_void -> "void"
  | C_struct s -> "struct-" ^ s.struct_name
  | C_bytes -> "bytes"
  | C_fn f ->
      Printf.sprintf "(fn (%s) %s)"
        (String.concat " " (List.map c_type f.fn_params))
        (c_type f.fn_result)

(* A C function: its global, its library, whether it blocks, and its C signature. *)
let extern (x : Ir.extern_fn) =
  S.to_string
    (tagged "extern"
       ([
          atom ("@" ^ x.ext.gname);
          atom (match x.library with Some l -> Printf.sprintf "%S" l | None -> "libc");
        ]
       @ (if x.blocking then [ atom "blocking" ] else [])
       @ [
           tagged "fn"
             (List.map
                (fun (p : c_param) ->
                  if p.var then tagged "var" [ atom (c_type p.param_type) ]
                  else atom (c_type p.param_type))
                x.c_params
             @ [ atom (c_type x.c_result) ]);
         ]))
  ^ "\n"

let pointer_fn (f : pointer_fn) =
  S.to_string
    (tagged "pointer"
       [
         atom ("@" ^ f.pointer_fn.gname);
         (match f.op with
         | Copy_struct s -> tagged "copy" [ atom (c_type (C_struct s)) ]
         | Read t -> tagged "read" [ atom (c_type t) ]);
       ])
  ^ "\n"

(** A program: its C functions, pointer functions and definitions, one S-expression each, then what
    running it does. *)
let rec program ~here (p : program) =
  String.concat "" (List.map extern p.externs)
  ^ String.concat "" (List.map pointer_fn p.pointer_fns)
  ^ definitions ~here p.defs
  ^ String.concat "" (List.map (actor ~here) p.actors)
  ^ S.to_string (tagged "main" [ expr ~here p.main ])
  ^ "\n"
  ^ String.concat ""
      (List.map
         (fun (t : test_case) ->
           S.to_string
             (tagged "test" [ S.Atom (Printf.sprintf "%S" t.test_name); expr ~here t.test_body ])
           ^ "\n")
         p.tests)

(* An actor: its initializer, then each handler by its message. *)
and actor ~here ((g : global), (a : Ir.actor)) =
  S.to_string
    (tagged "actor"
       (atom ("@" ^ g.gname)
       :: tagged "init" [ expr ~here a.init ]
       :: List.map
            (fun (h : Ir.handler) -> tagged "on" [ atom h.message; expr ~here h.code ])
            a.handlers))
  ^ "\n"

(** Definitions, one S-expression each. *)
and definitions ~here (defs : (global * expr) list) =
  String.concat ""
    (List.map
       (fun ((g : global), e) ->
         S.to_string (tagged "def" [ atom ("@" ^ g.gname); expr ~here e ]) ^ "\n")
       defs)
