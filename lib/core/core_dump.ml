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
  | Record { type_name; fields } -> tagged "record" (atom type_name :: List.map expr fields)
  | Tuple es -> tagged "tuple" (List.map expr es)
  | Field { target; name; index = _ } -> tagged ("." ^ name) [ expr target ]
  | Update { target; name; value; index = _ } -> tagged ("with." ^ name) [ expr target; expr value ]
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
  | Send { target; message; args; reply } ->
      tagged (reply_tag reply) (expr target :: atom message :: List.map expr args)

and reply_tag = function Cast -> "cast" | Call -> "call" | Try -> "try" | Async -> "async"

(** A program: its definitions, one S-expression each, then what running it does. *)
let rec program ~here (p : program) =
  definitions ~here p.defs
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
