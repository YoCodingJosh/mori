(* Code that runs while compiling: calls to `comptime` functions from ordinary code
   (D0033), literals of a program's own sigils (D0024), and constants (D0052). The checker
   records each site here; once the program checks, the comptime phase runs them on the
   interpreter, and the program holds their values as data. A call inside a `comptime fn`
   is not a site of its own: it runs as part of the call that runs that function. *)

open Mori_diag
open Mori_syntax
open Ast
module Def = Mori_resolve.Def

let is_comptime_fn (d : Def.t) =
  match d.kind with
  | Fn { comptime; _ } -> comptime
  | Module _ | Type _ | Protocol | Actor _ | Type_param | Constructor _ | Const | Sigil | Local _
  | Field ->
      false

let is_const ctx span =
  match Env.def_at ctx.Ctx.env span with
  | Some { kind = Const; _ } -> true
  | Some
      {
        kind =
          ( Module _ | Type _ | Protocol | Actor _ | Type_param | Constructor _ | Fn _ | Sigil
          | Local _ | Field );
        _;
      }
  | None ->
      false

(* What D0033 lets a `comptime` call take: literals, sigils, named constants, and
   constructors and list, map, tuple and record literals made of constants. A negative
   number is one literal (D0031). *)
let rec constant (ctx : Ctx.t) (e : expr) =
  match e.expr with
  | E_literal _ | E_unit | E_constructor _ -> true
  | E_unary { op = Neg; operand = { expr = E_literal (L_int _ | L_float _ | L_decimal _); _ } } ->
      true
  | E_paren inner -> constant ctx inner
  | E_tuple es | E_list es -> List.for_all (constant ctx) es
  | E_map entries ->
      List.for_all (fun (m : map_entry) -> constant ctx m.key && constant ctx m.value) entries
  | E_record { base = None; fields; _ } ->
      List.for_all
        (fun (f : field_init) ->
          match f.value with Some v -> constant ctx v | None -> is_const ctx f.field.span)
        fields
  | E_call { callee = { expr = E_constructor _; _ }; args = Some args; trailing = None } ->
      List.for_all (fun (a : arg) -> constant ctx a.value) args
  | E_name _ -> is_const ctx e.span
  | E_field { field; optional = false; _ } -> is_const ctx field.span
  | E_record { base = Some _; _ }
  | E_call _ | E_unary _ | E_field _ | E_string _ | E_self | E_todo | E_block _ | E_if _ | E_match _
  | E_binary_literal _ | E_spawn _ | E_unsafe _ | E_index _ | E_try _ | E_message _ | E_within _
  | E_binary _ | E_error ->
      false

let record (ctx : Ctx.t) kind site =
  ctx.env.comptime <- { Env.site; site_module = ctx.m.path; kind } :: ctx.env.comptime

(* The function a call's callee names, if it names one. *)
let rec callee_def (ctx : Ctx.t) (callee : expr) =
  match callee.expr with
  | E_name _ -> Env.def_at ctx.env callee.span
  | E_field { field; _ } -> Env.def_at ctx.env field.span
  | E_index { target; _ } -> callee_def ctx target
  | E_paren inner -> callee_def ctx inner
  | E_literal _ | E_string _ | E_constructor _ | E_self | E_todo | E_unit | E_tuple _ | E_list _
  | E_map _ | E_record _ | E_block _ | E_if _ | E_match _ | E_binary_literal _ | E_spawn _
  | E_unsafe _ | E_call _ | E_try _ | E_unary _ | E_message _ | E_within _ | E_binary _ | E_error ->
      None

(** A call [e]: when it calls a `comptime fn` from ordinary code, its arguments must be constants,
    and it becomes a site. *)
let call (ctx : Ctx.t) (e : expr) callee (args : arg list) trailing =
  match callee_def ctx callee with
  | Some d when is_comptime_fn d && not ctx.comptime ->
      let not_constant span =
        Ctx.report ctx
          (Diagnostic.error Codes.comptime_argument span
             (Printf.sprintf "`%s` runs while compiling, so its arguments must be constants" d.name)
             ~label:"not known until the program runs"
             ~notes:
               [
                 "a `comptime` call takes literals, sigils, named constants, and constructors and \
                  list, map, tuple and record literals made of them (D0033)";
               ])
      in
      let bad = List.filter (fun (a : arg) -> not (constant ctx a.value)) args in
      List.iter (fun (a : arg) -> not_constant a.value.span) bad;
      Option.iter (fun (b : block) -> not_constant b.span) trailing;
      if bad = [] && Option.is_none trailing then record ctx (Comptime_call d) e
  | Some _ | None -> ()

(** A sigil literal [e]: a program's own sigil runs while compiling; the prelude's are checked in
    OCaml (Sigils) and made at run time. *)
let sigil (ctx : Ctx.t) (e : expr) =
  match Env.def_at ctx.env e.span with
  | Some d when d.module_path <> "std/prelude" && not ctx.comptime ->
      record ctx (Comptime_sigil d) e
  | Some _ | None -> ()

(** A plain literal already lowers to the same Core data that evaluating and reifying it would
    produce. This keeps a prelude constant like [pi] from starting the interpreter on every check.
    Plugins still count evaluation against their host's budget. *)
let const (ctx : Ctx.t) (d : Def.t) (value : expr) =
  match value.expr with
  | (E_unit | E_literal (L_float _ | L_bool _ | L_string _ | L_raw_string _ | L_duration _))
    when Option.is_none ctx.env.prog.plugin ->
      ()
  | E_unit | E_literal _ | E_string _ | E_name _ | E_constructor _ | E_self | E_todo | E_paren _
  | E_tuple _ | E_list _ | E_map _ | E_record _ | E_block _ | E_if _ | E_match _
  | E_binary_literal _ | E_spawn _ | E_unsafe _ | E_call _ | E_field _ | E_index _ | E_try _
  | E_unary _ | E_message _ | E_within _ | E_binary _ | E_error ->
      record ctx (Comptime_const d) value
