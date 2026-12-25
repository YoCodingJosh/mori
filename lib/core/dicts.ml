(* Protocol dictionaries (design: Protocols and generics). Evidence the checker recorded,
   or that this module finds for a type, becomes the Core expression for a dictionary: a
   global for an impl, applied to the dictionaries the impl requires, or the dictionary
   parameter of a bounded type parameter in scope.

   A dictionary is a tuple of the protocol's methods in declaration order (D0071). Only
   derives and the built-in types implement `Eq` and `Ord`, which declare no methods, and
   both compare structurally, so the runtime compares any two values of one type and their
   dictionaries are empty. `Show`'s holds a hidden `debug` after `show`, the form a value
   takes inside another's: a string's is quoted. `IntoResponse` and `JsonKey` declare no
   methods either, but converting needs the type, so theirs hold the conversions a derive
   or a built-in type writes. *)

open Mori_diag
module Def = Mori_resolve.Def
module Env = Mori_types.Env
module Ty = Mori_types.Ty
module Known = Mori_types.Known
module Proto = Mori_types.Proto
module Solve = Mori_types.Solve
module Unify = Mori_types.Unify

(** {1 Methods} *)

let is_into_response (d : Def.t) = d.name = "IntoResponse" && d.module_path = "std/prelude"

(** The methods [protocol]'s dictionary holds, in order, with how many arguments each takes, the
    receiver included. *)
let methods (ctx : Lctx.t) (protocol : Def.t) =
  let k = Lctx.known ctx in
  if Known.is protocol k.eq || Known.is protocol k.ord then []
  else if Known.is protocol k.show then [ ("show", 1); ("debug", 1) ]
  else if Known.is protocol k.json_key then [ ("to_json_key", 1); ("from_json_key", 1) ]
  else if is_into_response protocol then [ ("into_response", 1) ]
  else
    match Hashtbl.find_opt ctx.st.env.protos protocol.id with
    | None -> Ice.fail "Dicts.methods: `%s` is not a protocol" protocol.name
    | Some p ->
        List.map
          (fun (m : Proto.method_) ->
            match m.scheme.body with
            | Fn (params, _) -> (m.name, List.length params)
            | Con _ | Tuple _ | Var _ | Param _ | Error ->
                Ice.fail "Dicts.methods: `%s.%s` is not a function" protocol.name m.name)
          p.methods

let index (ctx : Lctx.t) (protocol : Def.t) name =
  let rec find i = function
    | [] -> Ice.fail "Dicts.index: `%s` has no method `%s`" protocol.name name
    | (n, _) :: rest -> if n = name then i else find (i + 1) rest
  in
  find 0 (methods ctx protocol)

(** Method [name] of the dictionary [dict], as a function. *)
let method_ (ctx : Lctx.t) span (protocol : Def.t) dict name =
  Lctx.mk span (Ir.Proj { target = dict; index = index ctx protocol name })

(** Calls method [name] of the dictionary [dict] with [args], the receiver first. *)
let call (ctx : Lctx.t) span (protocol : Def.t) dict name args =
  Lctx.app span (method_ ctx span protocol dict name) args

(** {1 Dictionaries for impls} *)

let key_of (i : Proto.impl) : Lctx.impl_key =
  match (Ty.repr i.target, i.source) with
  | Tuple ts, Built_in -> Tuple_impl (i.protocol.id, List.length ts)
  | (Tuple _ | Con _ | Fn _ | Var _ | Param _ | Error), (Written _ | Derived _ | Built_in) -> Impl i

let same_key (a : Lctx.impl_key) (b : Lctx.impl_key) =
  match (a, b) with
  | Impl x, Impl y -> x == y
  | Tuple_impl (p, n), Tuple_impl (q, m) -> p = q && n = m
  | Impl _, Tuple_impl _ | Tuple_impl _, Impl _ -> false

let type_head (t : Ty.t) =
  match Ty.repr t with
  | Con (d, _) -> d.name
  | Tuple ts -> Printf.sprintf "Tuple%d" (List.length ts)
  | Fn _ -> "Fn"
  | Var _ | Param _ | Error -> "_"

(** The global holding the dictionary of the impl [key], asked for to be made if it is new. *)
let impl_global (ctx : Lctx.t) (key : Lctx.impl_key) ~protocol ~target =
  match List.find_opt (fun (k, _) -> same_key k key) ctx.st.impls with
  | Some (_, g) -> g
  | None ->
      let g =
        Lctx.dict_global ctx.st (Printf.sprintf "%s[%s]" protocol.Def.name (type_head target))
      in
      ctx.st.impls <- (key, g) :: ctx.st.impls;
      ctx.st.to_make <- (key, g) :: ctx.st.to_make;
      g

(** The dictionary that [ev] says meets a need of [protocol]. *)
let rec of_evidence (ctx : Lctx.t) span (protocol : Def.t) (ev : Proto.evidence) : Ir.expr =
  match ev with
  | By_impl (i, subs) -> (
      let g = Lctx.mk span (Ir.Global (impl_global ctx (key_of i) ~protocol ~target:i.target)) in
      match (key_of i, subs) with
      | (Tuple_impl _ | Impl _), [] -> g
      | Tuple_impl _, subs -> Lctx.app span g (List.map (of_evidence ctx span protocol) subs)
      | Impl _, subs ->
          Lctx.app span g
            (List.map2
               (fun ((_ : Ty.param), (needed : Def.t)) sub -> of_evidence ctx span needed sub)
               i.requires subs))
  | By_bound p -> bound ctx p protocol
  | Assumed -> Ice.fail "Dicts.of_evidence: a program with type errors reached lowering"

and bound (ctx : Lctx.t) (p : Ty.param) (protocol : Def.t) =
  match List.assoc_opt (p.pid, protocol.id) ctx.dicts with
  | Some d -> d
  | None -> Ice.fail "Dicts.bound: no `%s` dictionary for `%s` in scope" protocol.name p.name

(** {1 Finding dictionaries for types} *)

(* A type nothing fixed, such as an empty list's elements, is never looked at, so any
   dictionary does; an integer literal's is `Int` (D0031). *)
let settle (ctx : Lctx.t) t =
  match Ty.repr t with
  | Var _ -> Known.con (Lctx.known ctx).int
  | Con _ | Tuple _ | Fn _ | Param _ | Error -> Ty.repr t

(** The dictionary of [protocol], with [args], for [ty], found as the checker finds evidence but
    with the dictionaries in scope for type parameters. *)
let rec for_type (ctx : Lctx.t) span (protocol : Def.t) ?(args = []) ty : Ir.expr =
  let env = ctx.st.env in
  match settle ctx ty with
  | Param p -> bound ctx p protocol
  | Tuple ts when Solve.tuple_protocol env.known protocol ->
      let g =
        impl_global ctx (Tuple_impl (protocol.id, List.length ts)) ~protocol ~target:(Ty.Tuple ts)
      in
      let g = Lctx.mk span (Ir.Global g) in
      (* [()]'s takes no elements' dictionaries, so it is one already rather than a function. *)
      if ts = [] then g else Lctx.app span g (List.map (for_type ctx span protocol) ts)
  | (Con _ | Tuple _ | Fn _ | Var _ | Error) as t -> (
      let fits (i : Proto.impl) =
        let pairs = List.map (fun (p : Ty.param) -> (p.pid, Env.fresh env ~level:1)) i.params in
        let target = Ty.subst pairs i.target and i_args = List.map (Ty.subst pairs) i.args in
        if Solve.compatible target t && Solve.all_compatible i_args (List.map (settle ctx) args)
        then begin
          ignore (Unify.unify env.known target t);
          Some (i, pairs)
        end
        else None
      in
      match
        List.filter_map fits (Option.value (Hashtbl.find_opt env.impls protocol.id) ~default:[])
      with
      | (i, pairs) :: _ ->
          let g =
            Lctx.mk span (Ir.Global (impl_global ctx (key_of i) ~protocol ~target:i.target))
          in
          if i.requires = [] then g
          else
            Lctx.app span g
              (List.map
                 (fun ((p : Ty.param), (needed : Def.t)) ->
                   for_type ctx span needed (List.assoc p.pid pairs))
                 i.requires)
      | [] ->
          Ice.fail "Dicts.for_type: no `%s` impl for `%s`" protocol.name
            (Mori_types.Ty_print.to_string ~here:ctx.m.path t))

(** The dictionary for the need of [protocol] that the checker recorded at [span], or else the one
    found for [ty]. [need] tells apart the bounds of one generic call. *)
let at (ctx : Lctx.t) (span : Span.t) ?(need = Proto.Plain) ?args (protocol : Def.t) ty =
  match
    List.find_opt
      (fun (n, (p : Def.t), _) -> n = need && p.id = protocol.id)
      (Hashtbl.find_all ctx.st.env.evidence (span.file, span.start))
  with
  | Some (_, _, ev) -> of_evidence ctx span protocol ev
  | None -> for_type ctx span protocol ?args ty

(** {1 Bounds} *)

(** The bounded parameters of [scheme], in order: one dictionary for each parameter and bound. *)
let bounds (ctx : Lctx.t) (scheme : Ty.scheme) =
  List.concat_map
    (fun (p : Ty.param) ->
      List.map
        (fun (b : Def.t) -> (p, b))
        (Option.value (Hashtbl.find_opt ctx.st.env.bounds p.pid) ~default:[]))
    scheme.quantified

(** The dictionaries a use of a generic function at [span] passes, from the evidence there. *)
let for_use (ctx : Lctx.t) span (scheme : Ty.scheme) =
  List.map
    (fun ((p : Ty.param), (b : Def.t)) ->
      match
        List.find_opt
          (fun (n, (q : Def.t), _) -> n = Proto.Bound p.pid && q.id = b.id)
          (Hashtbl.find_all ctx.st.env.evidence (span.Span.file, span.start))
      with
      | Some (_, _, ev) -> of_evidence ctx span b ev
      | None -> Ice.fail "Dicts.for_use: no evidence for `%s: %s`" p.name b.name)
    (bounds ctx scheme)
