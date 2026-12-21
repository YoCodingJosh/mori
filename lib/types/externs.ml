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

(* Whether [d] is [Ptr.read], which reads C memory as a C function does (D0118). *)
let is_read (env : Env.t) (d : Def.t) = d.id = env.known.ptr_read.id

(** Reports the name at [span] when it is a C function or [Ptr.read], used here as a value rather
    than called. *)
let as_value (ctx : Ctx.t) span =
  match c_function ctx.env span with
  | None -> (
      match Env.def_at ctx.env span with
      | Some d when is_read ctx.env d ->
          Ctx.report ctx
            (Diagnostic.error Codes.extern_value span
               "`Ptr.read` reads C memory, so it can only be called" ~label:"used as a value"
               ~notes:
                 [
                   "a function value could carry it out of `unsafe` and be called anywhere (D0118)";
                 ])
      | Some _ | None -> ())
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

(* The fix that wraps the call at [whole] in an `unsafe` block. *)
let wrap_in_unsafe (whole : Span.t option) =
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

(** Reports a call of the C function at [span] outside `unsafe`. [whole] is the call's span, which
    the fix wraps in an `unsafe` block. *)
let called (ctx : Ctx.t) span ~(whole : Span.t option) =
  match c_function ctx.env span with
  | Some f when not ctx.unsafe ->
      let fixes = wrap_in_unsafe whole in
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

(** Whether [d] is a C struct, a record an extern block declares (D0118). *)
let is_struct (d : Def.t) =
  match d.kind with
  | Type { c_struct; _ } -> c_struct
  | Module _ | Protocol | Actor _ | Type_param | Constructor _ | Fn _ | Const | Sigil | Local _
  | Field ->
      false

(* Whether C can take a value of type [t]: a sized integer, a C integer type, `Float`, `Bool`,
   `CFloat`, a C struct, or a pointer to one of those or to another pointer. An [Error] was
   reported where it was made. *)
let rec c_value (k : Known.t) t =
  match Ty.repr t with
  | Con (d, []) -> List.exists (Known.is d) k.c_scalars || is_struct d
  | Con (d, [ pointee ]) when Known.is d k.ptr -> c_value k pointee
  | Error -> true
  | Con _ | Tuple _ | Fn _ | Var _ | Param _ -> false

let not_c (env : Env.t) (m : P.module_) ?(also = []) span t ~what =
  let k = env.known in
  let instead =
    match Ty.repr t with
    | Con (d, []) when Known.is d k.int ->
        [ "an `Int` becomes a C integer with `CLong.from(n)` or a sibling such as `CUInt.from(n)`" ]
    | Con (d, []) when Known.is d k.bytes ->
        [
          "C reads bytes through a `Ptr[UInt8]`, which `bytes.ptr()` gives, and writes them \
           through a `var` parameter (D0120)";
        ]
    | Con (d, []) when Known.is d k.string ->
        [ "C reads bytes through a `Ptr[UInt8]`, which `bytes.ptr()` gives" ]
    | Con _ | Tuple _ | Fn _ | Var _ | Param _ | Error -> []
  in
  Env.report env
    (Diagnostic.error Codes.c_type span
       (Printf.sprintf "a C function cannot take %s %s" what (Ty_print.quoted ~here:m.path t))
       ~label:"not a C type"
       ~notes:
         ("C takes the sized integers, `Float`, `Bool`, `CInt`, `CUInt`, `CLong`, `CULong`, \
           `CSize`, `CFloat`, `Ptr[T]` and the structs an `extern` block declares (D0054, D0118, \
           D0119)" :: (instead @ also)))

(* Whether [t] is a function C can call back during the call (D0121): one whose parameters
   C can give and whose result it can take, or Unit. *)
let callback (k : Known.t) t =
  match Ty.repr t with
  | Fn (params, result) -> List.for_all (c_value k) params && (Ty.is_unit result || c_value k result)
  | Con _ | Tuple _ | Var _ | Param _ | Error -> false

let is_fn t =
  match Ty.repr t with Fn _ -> true | Con _ | Tuple _ | Var _ | Param _ | Error -> false

(* A `blocking fn` runs on a pool thread, which has no process to run Mori code on, so it
   takes no function (D0121). *)
let blocking_callback (env : Env.t) (f : fn_def) (annot : type_expr) =
  Option.iter
    (fun keyword ->
      Env.report env
        (Diagnostic.error Codes.blocking_callback annot.span
           "a `blocking fn` cannot take a function" ~label:"a function C would call"
           ~labels:[ Diagnostic.label keyword "it runs on the blocking pool" ]
           ~notes:
             [
               "C calls a function back on the thread the call runs on, and a `blocking fn` runs \
                on a thread of the blocking pool, where no process can run Mori code (D0114, \
                D0121)";
             ]))
    f.blocking

let is_bytes (k : Known.t) t =
  match Ty.repr t with
  | Con (d, []) -> Known.is d k.bytes
  | Con _ | Tuple _ | Fn _ | Var _ | Param _ | Error -> false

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
          | Param { var_ = None; annot; _ } when is_fn t ->
              if not (callback k t) then
                not_c env m annot.span t ~what:"a function of type"
                  ~also:
                    [ "a function C calls back takes C values and gives one, or nothing (D0121)" ]
              else blocking_callback env f annot
          | Param { var_ = None; annot; _ } ->
              if not (c_value k t) then not_c env m annot.span t ~what:"a parameter of type"
          (* C writes a `var` parameter's memory: one C value, or a buffer's bytes (D0120). *)
          | Param { var_ = Some _; annot; _ } ->
              if not (c_value k t || is_bytes k t) then
                not_c env m annot.span t ~what:"a `var` parameter of type"
                  ~also:[ "a `var` parameter may also be `Bytes`, whose bytes C writes (D0120)" ])
        f.params param_types;
      let vars =
        List.map
          (fun (p : param) ->
            match p.param with
            | Param { var_ = Some _; _ } -> true
            | Param { var_ = None; _ } | Self_param _ -> false)
          f.params
      in
      if List.mem true vars then
        Option.iter
          (fun (d : Def.t) -> Hashtbl.replace env.var_params d.id vars)
          (Env.def_at env name.span);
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
                  | M_handler _ | M_state _ | M_type _ | M_error -> ())
                functions
          | I_fn _ | I_type _ | I_impl _ | I_derive _ | I_extend _ | I_protocol _ | I_actor _
          | I_test _ | I_const _ | I_error ->
              ()))
    m.file.top

(** {1 Structs} *)

(* The structs [d]'s fields hold by value, with the span of each field's type. *)
let held (env : Env.t) (d : Def.t) =
  match Hashtbl.find_opt env.decls d.id with
  | Some { body = Record fields; _ } ->
      List.filter_map
        (fun ((f : Def.t), t) ->
          match Ty.repr t with
          | Con (s, []) when is_struct s -> Some (s, f)
          | Con _ | Tuple _ | Fn _ | Var _ | Param _ | Error -> None)
        fields
  | Some { body = Variants _ | Opaque _ | Built_in | Other; _ } | None -> []

(* Whether the struct [start] holds itself by value, through any chain of fields, which C could
   not lay out. *)
let holds_itself env (start : Def.t) =
  let rec visit seen (d : Def.t) =
    List.exists
      (fun ((s : Def.t), _) ->
        s.id = start.id || ((not (List.mem s.id seen)) && visit (s.id :: seen) s))
      (held env d)
  in
  visit [ start.id ] start

let struct_error (env : Env.t) span message ~label ~notes =
  Env.report env (Diagnostic.error Codes.c_type span message ~label ~notes)

(* Checks that the C struct [t], declared at [d], is a record of C values that does not hold
   itself (D0118). *)
let c_struct (env : Env.t) (m : P.module_) (t : type_def) (d : Def.t) =
  let k = env.known in
  match (t.type_params, t.type_body, Hashtbl.find_opt env.decls d.id) with
  | first :: _, Record _, _ ->
      struct_error env first.span "a C struct takes no type parameters" ~label:"a type parameter"
        ~notes:[ "C lays a struct out once, so its fields' types are fixed (D0118)" ]
  | [], Record fields, Some { body = Record typed; _ } when List.length fields = List.length typed
    ->
      List.iter2
        (fun (f : record_field) (_, ty) ->
          if not (c_value k ty) then
            Env.report env
              (Diagnostic.error Codes.c_type f.field_type.span
                 (Printf.sprintf "a C struct cannot hold a field of type %s"
                    (Ty_print.quoted ~here:m.path ty))
                 ~label:"not a C type"
                 ~notes:
                   [
                     "a field takes what a C function does: the sized integers, `Float`, `Bool`, \
                      the C integer types, `CFloat`, `Ptr[T]` and other C structs (D0118)";
                   ]))
        fields typed;
      if holds_itself env d then
        struct_error env t.type_name.span
          (Printf.sprintf "the C struct `%s` holds itself" t.type_name.text)
          ~label:"held by value through its fields"
          ~notes:[ "C cannot lay out a struct that holds itself; hold a `Ptr` to it instead" ]
  | [], Record _, (Some _ | None) -> ()
  | _, (Variants _ | Alias _ | Built_in), _ ->
      struct_error env t.type_name.span "a C struct is a record of C fields" ~label:"not a record"
        ~notes:
          [
            "an `extern` block declares a struct as `type Color = { r: UInt8, g: UInt8, b: UInt8, \
             a: UInt8 }` (D0118)";
          ]

(** Gives the C struct [d]'s [ptr] method, which the resolver made, its type: [(S) -> Ptr[S]]. *)
let ptr_method (env : Env.t) (d : Def.t) =
  let made (p : Def.t) = Option.is_none p.site in
  match List.find_opt made (P.values_of (P.namespace env.prog d) "ptr") with
  | Some p ->
      let s = Ty.Con (d, []) in
      Hashtbl.replace env.values p.id
        { Ty.quantified = []; body = Fn ([ s ], Con (env.known.ptr, [ s ])) }
  | None -> Ice.fail "Externs.ptr_method: the C struct `%s` has no `ptr`" d.name

(** Checks the C structs [m]'s `extern` blocks declare, which the loader made items (D0118). *)
let structs (env : Env.t) (m : P.module_) =
  List.iter
    (function
      | Top_stmt _ -> ()
      | Top_item (i : item) -> (
          match i.item with
          | I_type ({ c_struct = true; _ } as t) ->
              (* By name: an opaque type's constructor shares its name's span. *)
              Option.iter
                (fun d ->
                  ptr_method env d;
                  c_struct env m t d)
                (Hashtbl.find_opt m.types t.type_name.text)
          | I_type { c_struct = false; _ }
          | I_fn _ | I_extern _ | I_impl _ | I_derive _ | I_extend _ | I_protocol _ | I_actor _
          | I_test _ | I_const _ | I_error ->
              ()))
    m.file.top

(** {1 Pointers} *)

(** [p.read()], whose method's name is [field] and whose result is [t] (D0118). C may have freed
    what [p] points to, so the read needs `unsafe`; and only C knows how a value lies in memory, so
    [t] must be a C value, which is known once the item is done. *)
let read (ctx : Ctx.t) ~(field : Ast.name) ~whole t =
  if not ctx.unsafe then
    Ctx.report ctx
      (Diagnostic.error Codes.read_outside_unsafe field.span
         "reading through a pointer needs `unsafe`" ~label:"read outside `unsafe`"
         ~notes:
           [
             "C may have freed what a pointer points to, or put something else there, so each read \
              is marked (D0118)";
           ]
         ~fixes:(wrap_in_unsafe whole));
  Env.later ctx.env (fun () ->
      if not (c_value ctx.env.known t) then
        Ctx.report ctx
          (Diagnostic.error Codes.c_type field.span
             (Printf.sprintf "C cannot read a value of type %s" (Ctx.quoted ctx t))
             ~label:"what the pointer points to"
             ~notes:
               [
                 "C lays out the types a C function takes and the structs an `extern` block \
                  declares, so `read()` reads only those (D0118)";
               ]))
