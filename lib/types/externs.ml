(* C functions (D0054). A function an `extern` block declares runs C code, which can break
   any rule Mori keeps, so only code inside `unsafe` may call it. It may only be called, as
   an actor's private function may (D0077): a function value could carry it out of the
   `unsafe` block and be called anywhere. Its parameters and result must be types C has,
   since the C backend passes them as C values. *)

open Mori_diag
open Mori_syntax
open Ast
module Def = Mori_resolve.Def
module P = Mori_resolve.Program

let extern_fn (d : Def.t) =
  match d.kind with
  | Fn { extern; _ } -> extern
  | Module _ | Type _ | Protocol | Actor _ | Type_param | Constructor _ | Const | Sigil | Local _
  | Field ->
      false

(* The C function the name at [span] means, if it means one. *)
let c_function (env : Env.t) span =
  Option.bind (Env.def_at env span) (fun d -> if extern_fn d then Some d else None)

(** Whether the name at [span] is a C function. *)
let is_one env span = Option.is_some (c_function env span)

(** Reports the name at [span] when it is a C function, used here as a value rather than called. *)
let as_value (ctx : Ctx.t) span =
  match c_function ctx.env span with
  | None -> ()
  | Some f ->
      Ctx.report ctx
        (Diagnostic.error Codes.extern_value span
           (Printf.sprintf "`%s` is a C function, so it can only be called" f.name)
           ~label:"used as a value"
           ~notes:
             [
               "a function value could carry it out of `unsafe` and be called anywhere (D0054)";
               Printf.sprintf "pass a Mori function that calls `%s` instead" f.name;
             ])

(** Reports a call of the C function at [span] outside `unsafe`. [whole] is the call's span, which
    the fix wraps in an `unsafe` block. *)
let called (ctx : Ctx.t) span ~(whole : Span.t option) =
  match c_function ctx.env span with
  | Some f when not ctx.unsafe ->
      let fixes =
        match whole with
        | Some w ->
            [
              Diagnostic.fix "call it inside `unsafe`"
                [
                  Diagnostic.replace { w with stop = w.start } "unsafe { ";
                  Diagnostic.replace { w with start = w.stop } " }";
                ];
            ]
        | None -> []
      in
      Ctx.report ctx
        (Diagnostic.error Codes.extern_outside_unsafe span
           (Printf.sprintf "calling the C function `%s` needs `unsafe`" f.name)
           ~label:"called outside `unsafe`"
           ~notes:
             [
               "C code can break any rule Mori keeps, so each call of it is marked (D0054)";
               "the usual shape is a small safe function around the `unsafe` block, which keeps \
                the C function's rules so its callers need not";
             ]
           ~fixes)
  | Some _ | None -> ()

(** {1 Signatures} *)

(* Whether C can take a value of type [t]: a sized integer, a C integer type, `Float`, `Bool`, or a
   pointer to one of those or to another pointer. An [Error] was reported where it was made. *)
let rec c_value (k : Known.t) t =
  match Ty.repr t with
  | Con (d, []) -> List.exists (Known.is d) k.c_scalars
  | Con (d, [ pointee ]) when Known.is d k.ptr -> c_value k pointee
  | Error -> true
  | Con _ | Tuple _ | Fn _ | Var _ | Param _ -> false

let not_c (env : Env.t) (m : P.module_) span t ~what =
  let k = env.known in
  let instead =
    match Ty.repr t with
    | Con (d, []) when Known.is d k.int ->
        [ "an `Int` becomes a C integer with `CLong.from(n)` or a sibling such as `CUInt.from(n)`" ]
    | Con (d, []) when Known.is d k.bytes || Known.is d k.string ->
        [ "C reads bytes through a `Ptr[UInt8]`, which `bytes.ptr()` gives" ]
    | Con _ | Tuple _ | Fn _ | Var _ | Param _ | Error -> []
  in
  Env.report env
    (Diagnostic.error Codes.c_type span
       (Printf.sprintf "a C function cannot take %s %s" what (Ty_print.quoted ~here:m.path t))
       ~label:"not a C type"
       ~notes:
         ("C takes the sized integers, `Float`, `Bool`, `CInt`, `CUInt`, `CLong`, `CULong`, \
           `CSize`, `CFloat` and `Ptr[T]` (D0054, D0119)" :: instead))

(* Checks one C function's parameters and result against its type, once Items has signed it.
   The type lists `self`'s too, as an [Error] Items gave it, so each parameter has one. *)
let signature (env : Env.t) (m : P.module_) (f : fn_def) =
  let name = match f.fn_name with Fn_plain n | Fn_sigil n | Fn_in_type { name = n; _ } -> n in
  let scheme =
    Option.bind (Env.def_at env name.span) (fun (d : Def.t) -> Hashtbl.find_opt env.values d.id)
  in
  match scheme with
  | Some { body = Fn (param_types, result_type); _ }
    when List.length param_types = List.length f.params ->
      let k = env.known in
      List.iter2
        (fun (p : param) t ->
          match p.param with
          | Self_param _ ->
              Env.report env
                (Diagnostic.error Codes.c_type p.span "a C function takes no `self`"
                   ~label:"not a C value"
                   ~notes:[ "an `extern` block declares plain functions (D0054)" ])
          | Param { annot; _ } ->
              if not (c_value k t) then not_c env m annot.span t ~what:"a parameter of type")
        f.params param_types;
      Option.iter
        (fun (annot : type_expr) ->
          if not (Ty.is_unit result_type || c_value k result_type) then
            not_c env m annot.span result_type ~what:"a result of type")
        f.result
  | Some { body = Fn _ | Con _ | Tuple _ | Var _ | Param _ | Error; _ } | None -> ()

(** Checks the C functions [m]'s `extern` blocks declare. *)
let signatures (env : Env.t) (m : P.module_) =
  List.iter
    (function
      | Top_stmt _ -> ()
      | Top_item (i : item) -> (
          match i.item with
          | I_extern { functions; _ } ->
              List.iter
                (fun (member : member) ->
                  match member.member with
                  | M_fn f -> signature env m f
                  | M_handler _ | M_state _ | M_error -> ())
                functions
          | I_fn _ | I_type _ | I_impl _ | I_derive _ | I_extend _ | I_protocol _ | I_actor _
          | I_test _ | I_const _ | I_error ->
              ()))
    m.file.top
