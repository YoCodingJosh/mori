(* What lowering expressions and patterns shares: literals, and building and matching
   options. *)

open Mori_diag
open Mori_syntax
open Ast
module Def = Mori_resolve.Def
module Ty = Mori_types.Ty
module Known = Mori_types.Known
module L = Lctx

let mk = Ir.mk
let known (ctx : L.t) = L.known ctx
let span_text (span : Span.t) = Printf.sprintf "file %d, offset %d" span.file span.start

(** A construct a later step of M7 lowers. *)
let unsupported span what = Ice.fail "%s at %s is not lowered yet" what (span_text span)

(** {1 Literals} *)

let sized (k : Known.t) (d : Def.t) : Ir.sized option =
  if not (Known.is_integer k d) then None
  else
    match d.name with
    | "Int8" -> Some I8
    | "Int16" -> Some I16
    | "Int32" -> Some I32
    | "UInt8" -> Some U8
    | "UInt16" -> Some U16
    | "UInt32" -> Some U32
    | "UInt64" -> Some U64
    | _ -> None

(* An integer literal takes the integer type its context gives it (D0031); one that nothing
   fixed is an [Int]. *)
let int_literal (ctx : L.t) ty text : Ir.lit =
  let k = known ctx in
  let parse s =
    match Int64.of_string_opt s with
    | Some n -> n
    | None -> (
        (* A [UInt64] above [Int64]'s range, which the checker allowed (D0031). *)
        match Int64.of_string_opt ("0u" ^ s) with
        | Some n -> n
        | None -> Ice.fail "Lexpr.int_literal: `%s` does not fit 64 bits" s)
  in
  match ty with
  | Ty.Con (d, []) when d.name = "BigInt" && Known.is_integer k d -> Big text
  | Ty.Con (d, []) when Known.is d k.float -> Float (float_of_string text)
  | Ty.Con (d, []) -> (
      match sized k d with Some s -> Sized (s, parse text) | None -> Int (parse text))
  | Con _ | Tuple _ | Fn _ | Var _ | Param _ | Error -> Int (parse text)

let nanoseconds amount (unit : Token.time_unit) =
  let scale =
    match unit with Ns -> 1. | Us -> 1e3 | Ms -> 1e6 | S -> 1e9 | M -> 60e9 | H -> 3600e9
  in
  match Int64.of_string_opt amount with
  | Some n when unit = Ns -> n
  | Some _ | None -> Int64.of_float (Float.round (float_of_string amount *. scale))

(* A regex literal is compiled once, as a global (design: Text, regex and binaries). *)
let regex (ctx : L.t) span pattern flags =
  let g, fresh = L.named_global ctx.st ("/" ^ pattern ^ "/" ^ flags) in
  if fresh then
    L.define ctx.st g (L.prim span "Regex.compile" [ L.string span pattern; L.string span flags ]);
  mk span (Ir.Global g)

(* A call of a program's own sigil, which gives a [Result] (D0024). *)
let sigil_call (ctx : L.t) span (d : Def.t) text =
  mk span (Ir.App { fn = mk span (Ir.Global (L.global ctx.st d)); args = [ L.string span text ] })

(* A sigil literal. The prelude's sigils make their values at run time, from text the
   checker has already accepted. A program's own sigil ran in the comptime phase, and its
   literal is the value it made; while that phase lowers the code it runs, the literal
   calls the sigil and takes the value out of its [Ok]. *)
let sigil_literal (ctx : L.t) span ~sigil ~text =
  match L.def_at ctx span with
  | Some d when d.module_path = "std/prelude" -> L.prim span ("~" ^ sigil) [ L.string span text ]
  | Some d -> (
      match (L.constant ctx.st span, ctx.st.constants) with
      | Some c, _ -> c
      | None, None -> L.prim span "comptime.unwrap" [ sigil_call ctx span d text ]
      | None, Some _ ->
          Mori_diag.Ice.fail "Lbasic.sigil_literal: `~%s` has no value from the comptime phase"
            sigil)
  | None -> Mori_diag.Ice.fail "Lbasic.sigil_literal: `~%s` names no sigil" sigil

let literal (ctx : L.t) span ty (lit : literal) : Ir.expr =
  let plain (l : Ir.lit) = mk span (Ir.Lit l) in
  match lit with
  | L_int text -> plain (int_literal ctx ty text)
  | L_float text -> plain (Float (float_of_string text))
  | L_decimal text -> plain (Decimal text)
  | L_duration { amount; unit } -> plain (Duration (nanoseconds amount unit))
  | L_bool b -> plain (Bool b)
  | L_string { text; _ } | L_raw_string text -> plain (String text)
  | L_sigil { sigil; text } -> sigil_literal ctx span ~sigil ~text
  | L_regex { pattern; flags } -> regex ctx span pattern flags

(** {1 Options and results} *)

let constructor_of (ctx : L.t) (type_def : Def.t) name =
  match (L.decl ctx.st type_def).body with
  | Variants vs -> (
      match List.find_opt (fun ((c : Def.t), _) -> c.name = name) vs with
      | Some (c, _) -> (L.con_info ctx.st c).con
      | None -> Ice.fail "Lexpr.constructor_of: `%s` has no `%s`" type_def.name name)
  | Record _ | Opaque _ | Built_in | Other ->
      Ice.fail "Lexpr.constructor_of: `%s` has no constructors" type_def.name

let some ctx span v =
  mk span (Ir.Construct { con = constructor_of ctx (known ctx).option "Some"; args = [ v ] })

let none ctx span =
  mk span (Ir.Construct { con = constructor_of ctx (known ctx).option "None"; args = [] })

(* A match on an option: [on_some] gets the value inside. *)
let on_option ctx span (scrutinee : Ir.expr) ~on_some ~on_none =
  let inside = mk span (Ir.Proj { target = scrutinee; index = 0 }) in
  mk span
    (Ir.Switch
       {
         scrutinee;
         cases =
           [
             (Ir.Tag (constructor_of ctx (known ctx).option "Some"), on_some inside);
             (Ir.Tag (constructor_of ctx (known ctx).option "None"), on_none);
           ];
         default = None;
       })

let is_option (ctx : L.t) t =
  match Ty.repr t with
  | Con (d, [ _ ]) -> Known.is d (known ctx).option
  | Con _ | Tuple _ | Fn _ | Var _ | Param _ | Error -> false

let option_inner (ctx : L.t) t =
  match Ty.repr t with
  | Con (d, [ inner ]) when Known.is d (known ctx).option -> inner
  | Con _ | Tuple _ | Fn _ | Var _ | Param _ | Error -> t
