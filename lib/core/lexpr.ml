(* Expressions and statements lowered to Core. The checker has typed every node and chosen
   every method and impl, so lowering reads its tables: a call's arguments are already in
   parameter order (D0007), a method call names its function, and evidence names each
   dictionary. What is sugar in Mori becomes plain Core here: pipes and trailing blocks are
   arguments, `?`, `?.` and `??` are matches on options and results, interpolation shows
   and concatenates, a `var self` method returns its changed receiver beside its result
   (D0029), and assigning to a place rebuilds the values it is inside, after the value
   assigned has been computed (D0075).

   Inside an actor, the state is [self]: a field is the state's field, and a private
   function is a [var self] method of the state, passed the header's values too (D0041).
   A message to a [Ref] is a [Send] named by its handler's name and labels. *)

open Mori_diag
open Mori_syntax
open Ast
module Def = Mori_resolve.Def
module Env = Mori_types.Env
module Ty = Mori_types.Ty
module Known = Mori_types.Known
module Proto = Mori_types.Proto
module Messages = Mori_types.Messages
module L = Lctx

let mk = Ir.mk
let known (ctx : L.t) = L.known ctx
let unsupported = Lbasic.unsupported
let literal = Lbasic.literal
let int_literal = Lbasic.int_literal
let some = Lbasic.some
let none = Lbasic.none
let on_option = Lbasic.on_option
let is_option = Lbasic.is_option
let option_inner = Lbasic.option_inner
let constructor_of = Lbasic.constructor_of

(** {1 Functions} *)

let scheme (ctx : L.t) (d : Def.t) =
  match Hashtbl.find_opt ctx.st.env.values d.id with
  | Some s -> s
  | None -> Ice.fail "Lexpr.scheme: `%s` has no type" d.name

let params_of (t : Ty.t) =
  match Ty.repr t with Fn (ps, _) -> ps | Con _ | Tuple _ | Var _ | Param _ | Error -> []

(* A function that calls [make] with its parameters: a built-in, a constructor or a
   function with dictionaries, used as a value. *)
let eta (ctx : L.t) span name (param_types : Ty.t list) make =
  let params = List.mapi (fun i t -> L.fresh ctx (Printf.sprintf "%s%d" name i) t) param_types in
  mk span (Ir.Lam { params; body = make (List.map (L.var span) params); name })

(** The primitive of `Mori.eval`, which takes the type [T] its code must give first (D0085). *)
let eval_prim = "Mori.eval(_:caps:budget:)"

(* The types a built-in needs at run time, before its values: `Mori.eval[T]`'s [T], read from
   the type of the function where it is used, [Fn (_, Result[T, EvalError])]. *)
let type_args (ctx : L.t) span (d : Def.t) ~(fn_type : Ty.t option) =
  if not (L.built_in ctx.st d && L.prim_key ctx.st d = eval_prim) then []
  else
    let result =
      match Option.map Ty.repr fn_type with
      | Some (Fn (_, r)) -> (
          match Ty.repr r with
          | Con (_, t :: _) -> t
          | Con _ | Tuple _ | Fn _ | Var _ | Param _ | Error ->
              Ice.fail "Lexpr.type_args: `Mori.eval` gives no `Result`")
      | Some (Con _ | Tuple _ | Var _ | Param _ | Error) | None ->
          Ice.fail "Lexpr.type_args: `Mori.eval` at %s has no function type" (Lbasic.span_text span)
    in
    [ mk span (Ir.Lit (Type { ty = result; here = ctx.m.path })) ]

(* The pointer function that reads a value of C type [c], made by the first read of one. *)
let read_fn (ctx : L.t) span (c : Ir.c_type) =
  let g, made = L.named_global ctx.st (Printf.sprintf "Ptr.read[%s]" (C_abi.c_type c)) in
  if made then
    ctx.st.pointer_fns <- { pointer_fn = g; op = Read c; op_span = span } :: ctx.st.pointer_fns;
  g

(* [p.read()] of a value of type [t] (D0118): a null pointer crashes here, and any other is read
   by the pointer function for [t]'s C type, which C writes. *)
let read (ctx : L.t) span t args =
  let pointer =
    match args with
    | [ p ] -> p
    | _ -> Ice.fail "Lexpr.read: `read()` at %s takes one pointer" (Lbasic.span_text span)
  in
  let g = read_fn ctx span (Lc_type.of_type ctx span t) in
  let ptr = Ty.Con ((known ctx).ptr, [ t ]) in
  L.share ctx span "ptr" ptr pointer (fun p ->
      mk span
        (Ir.If
           {
             cond = L.prim span "Ptr.is_null()" [ p ];
             then_ = mk span (Ir.Panic (L.string span "read through a null pointer"));
             else_ = L.app span (mk span (Ir.Global g)) [ p ];
           }))

(** A call of function [d] with [args], passing the dictionaries the evidence at [evidence] names.
    [fn_type] is [d]'s type where it is used, which `Mori.eval` and [Ptr.read] need. *)
let call_fn (ctx : L.t) span ~evidence ?fn_type (d : Def.t) args =
  let dicts = Dicts.for_use ctx evidence (scheme ctx d) in
  if Mori_types.Externs.is_read ctx.st.env d then
    match Option.map Ty.repr fn_type with
    | Some (Fn (_, t)) -> read ctx span t args
    | Some (Con _ | Tuple _ | Var _ | Param _ | Error) | None ->
        Ice.fail "Lexpr.call_fn: `read()` at %s has no function type" (Lbasic.span_text span)
  else if L.built_in ctx.st d then
    L.prim span (L.prim_key ctx.st d) (type_args ctx span d ~fn_type @ dicts @ args)
  else L.app span (mk span (Ir.Global (L.global ctx.st d))) (dicts @ args)

let source_text (ctx : L.t) (span : Span.t) =
  String.sub ctx.m.src.text span.start (Span.length span)

let is_dbg (ctx : L.t) (d : Def.t) = L.built_in ctx.st d && L.prim_key ctx.st d = "dbg(_:)"

(* What [dbg] writes before a value: [[FILE:LINE] EXPR], for the text at [at] (coverage.md). *)
let dbg_place (ctx : L.t) (at : Span.t) =
  let p = Source.position ctx.m.src at.start in
  L.string at
    (Printf.sprintf "[%s:%d] %s" (Filename.basename ctx.m.src.path) p.line (source_text ctx at))

let fn_value (ctx : L.t) span ~evidence ?fn_type (d : Def.t) =
  let s = scheme ctx d in
  let call_fn ctx span ~evidence ?fn_type d args =
    call_fn ctx span ~evidence ?fn_type d
      (if is_dbg ctx d then args @ [ dbg_place ctx span ] else args)
  in
  if L.built_in ctx.st d || L.c_only ctx.st d || Dicts.bounds ctx s <> [] then
    eta ctx span d.name (params_of s.body) (call_fn ctx span ~evidence ?fn_type d)
  else mk span (Ir.Global (L.global ctx.st d))

let construct (ctx : L.t) span (d : Def.t) args =
  let info = L.con_info ctx.st d in
  if info.opaque then
    match args with
    | [ value ] -> value
    | _ -> Ice.fail "Lexpr.construct: opaque `%s` takes one value" d.name
  else mk span (Ir.Construct { con = info.con; args })

(* A constructor used as a value: a function when it takes values. *)
let constructor_value (ctx : L.t) span ty (d : Def.t) =
  match Ty.repr ty with
  | Fn (params, _) -> eta ctx span d.name params (construct ctx span d)
  | Con _ | Tuple _ | Var _ | Param _ | Error -> construct ctx span d []

(** {1 Showing} *)

let is_string (ctx : L.t) t =
  match Ty.repr t with
  | Con (d, []) -> Known.is d (known ctx).string
  | Con _ | Tuple _ | Fn _ | Var _ | Param _ | Error -> false

(* A prelude type with no Mori declaration, whose protocols are all built in (D0064). *)
let built_in_type (ctx : L.t) (d : Def.t) =
  d.module_path = "std/prelude"
  &&
  match Hashtbl.find_opt ctx.st.env.decls d.id with
  | Some { body = Built_in; _ } -> true
  | Some { body = Variants _ | Record _ | Opaque _ | Other; _ } | None -> false

(* [value] as text, for interpolation: a string is itself (D0017), and a built-in type with
   no parameters calls its primitive directly. *)
let show (ctx : L.t) span ty value =
  if is_string ctx ty then value
  else
    match Ty.repr ty with
    | Con (d, []) when built_in_type ctx d -> L.prim span (d.name ^ ".show") [ value ]
    | Con _ | Tuple _ | Fn _ | Var _ | Param _ | Error ->
        let k = known ctx in
        Dicts.call ctx span k.show (Dicts.at ctx span k.show ty) "show" [ value ]

(** {1 Expressions} *)

(* Whether the name at [span] is an actor's private function (D0077). *)
let is_actor_fn (ctx : L.t) span =
  match L.def_at ctx span with Some d -> Hashtbl.mem ctx.st.env.actor_fns d.id | None -> false

let comparison_prim : binary_op -> string option = function
  | Eq -> Some "=="
  | Not_eq -> Some "!="
  | Lt -> Some "<"
  | Le -> Some "<="
  | Gt -> Some ">"
  | Ge -> Some ">="
  | Add | Sub | Mul | Div | Rem | Pow | Matches | And | Or | Coalesce | Range_excl | Range_incl
  | Pipe ->
      None

let def_of (ctx : L.t) span =
  match L.def_at ctx span with
  | Some d -> d
  | None -> Ice.fail "Lexpr.def_of: nothing is bound at %s" (Lbasic.span_text span)

let is_number_type (ctx : L.t) t =
  let k = known ctx in
  match Ty.repr t with
  | Con (d, []) -> Known.is_number k d || Known.is d k.duration || Known.is d k.instant
  | Con _ | Tuple _ | Fn _ | Var _ | Param _ | Error -> false

(* A place whose indexes are computed but which has not been read: the variable it starts
   from, and each field or index on the way in. [a.b[i]] is [a] with the field [b], then the
   index [i]. *)
type path = { root : Ir.var; at : Span.t; steps : step list }

(* One step into a place, from a [holder] of the given type. *)
and step = { span : Span.t; holder : Ty.t; part : part }
and part = At_field of { index : int; name : string } | At_key of Ir.expr

let deeper path step = { path with steps = path.steps @ [ step ] }

(* What a [var self] method gives back when it finishes with [value]: its changed [self]
   beside the value (D0029), built at each place [value] finishes, and only after the value
   is computed, since computing it can change [self] (D0075). One that finishes with a call
   of a [var self] method on [self] gives that call's pair as it is, so a method's call to
   itself as the last thing it does is in tail position (D0020). *)
let rec paired (ctx : L.t) self ~name (value : Ir.expr) : Ir.expr =
  let paired = paired ctx self ~name in
  let k e = { value with e } in
  let same (a : Ir.var) (b : Ir.var) = a.id = b.id in
  match value.e with
  (* [method_call]'s form for [self.m(...)]: the call's pair, whose [self] it stores and
     whose value it gives. *)
  | Let
      {
        var = changed;
        value = { e = App { args = { e = Var receiver; _ } :: _; _ }; _ } as call;
        body =
          {
            e =
              Seq
                ( {
                    e =
                      Assign
                        {
                          var = stored;
                          value = { e = Proj { target = { e = Var first; _ }; index = 0 }; _ };
                        };
                    _;
                  },
                  { e = Proj { target = { e = Var second; _ }; index = 1 }; _ } );
            _;
          };
      }
    when same receiver self && same stored self && same first changed && same second changed ->
      call
  | Let r -> k (Let { r with body = paired r.body })
  | Let_mut r -> k (Let_mut { r with body = paired r.body })
  | Let_rec r -> k (Let_rec { r with body = paired r.body })
  | Seq (a, b) -> k (Seq (a, paired b))
  | If r -> k (If { r with then_ = paired r.then_; else_ = paired r.else_ })
  | Switch r ->
      k
        (Switch
           {
             r with
             cases = List.map (fun (t, body) -> (t, paired body)) r.cases;
             default = Option.map paired r.default;
           })
  | Join r -> k (Join { r with handler = paired r.handler; body = paired r.body })
  (* These leave without finishing here; a [Return] is already paired. *)
  | Return _ | Jump _ | Break | Continue | Panic _ -> value
  | Lit _ | Var _ | Global _ | Lam _ | App _ | Prim _ | Assign _ | Construct _ | Record _ | Tuple _
  | Field _ | Update _ | Proj _ | For _ | Spawn _ | Send _ ->
      let span = value.span in
      L.share ctx span name Ty.Error value (fun value ->
          mk span (Ir.Tuple [ L.var span self; value ]))

(* A [var self] method returns its changed [self] with the value. *)
let return_ (ctx : L.t) span value =
  match ctx.self with
  | Some self when ctx.var_self -> mk span (Ir.Return (paired ctx self ~name:"returned" value))
  | Some _ | None -> mk span (Ir.Return value)

let is_stream (ctx : L.t) t =
  match Ty.repr t with
  | Con (d, _) -> Known.is d (known ctx).stream
  | Tuple _ | Fn _ | Var _ | Param _ | Error -> false

(* A `for` over a stream (D0169), which is the function that gives its next value: calls it each
   time round, until it gives `None`. Core's one loop is over a collection, so this one is over more
   numbers than any program could count, and only a `break` ends it. *)
let for_stream (ctx : L.t) span ~(var : Ir.var) ~stream ~body =
  L.share ctx span "stream" Ty.Error stream (fun stream ->
      let number n = mk span (Ir.Lit (Int n)) in
      (* The largest of OCaml's own ints, which the interpreter counts fastest. *)
      let turns = L.prim span "Range.inclusive" [ number 0L; number 0x3FFF_FFFF_FFFF_FFFFL ] in
      let given = L.fresh ctx "given" Ty.Error in
      let step =
        on_option ctx span (L.var span given)
          ~on_some:(fun value -> L.let_ span var value body)
          ~on_none:(mk span Ir.Break)
      in
      mk span
        (Ir.For
           {
             var = L.fresh ctx "turn" Ty.Error;
             collection = turns;
             body = L.let_ span given (L.app span stream []) step;
           }))

let rec expr (ctx : L.t) (e : expr) : Ir.expr =
  let span = e.span in
  match e.expr with
  | E_literal lit -> literal ctx span (L.expr_type ctx e) lit
  | E_string { parts; _ } -> interpolation ctx span parts
  | E_name _ -> reference ctx span ~evidence:span ~ty:(L.expr_type ctx e) (def_of ctx span)
  | E_self -> (
      match ctx.self with
      | Some v -> L.var span v
      | None -> Ice.fail "Lexpr.expr: `self` outside a method at %s" (Lbasic.span_text span))
  | E_constructor q -> constructor_value ctx span (L.expr_type ctx e) (def_of ctx q.name.span)
  | E_todo -> mk span (Ir.Panic (L.string span "reached a `todo`"))
  | E_unit -> L.unit span
  | E_paren inner -> expr ctx inner
  | E_tuple es -> mk span (Ir.Tuple (List.map (expr ctx) es))
  | E_call _ when Option.is_some (L.constant ctx.st span) -> Option.get (L.constant ctx.st span)
  | E_list es -> L.prim span "List.of" (List.map (expr ctx) es)
  | E_map entries ->
      L.prim span "Map.of"
        (List.concat_map (fun (m : map_entry) -> [ expr ctx m.key; expr ctx m.value ]) entries)
  | E_record { base; fields; type_name = _ } -> record ctx e base fields
  | E_block b -> block ctx b
  | E_if i -> if_ ctx e i
  | E_match { scrutinee; arms } -> match_ ctx e scrutinee arms
  | E_binary_literal segments ->
      (* Each value is lowered in order, before the call that takes them all. *)
      let values = List.map (fun (s : segment) -> (s.segment_kind, expr ctx s.segment)) segments in
      Lbinary.literal span values
  | E_spawn { actor; args } ->
      (* The arguments are in the header's order: the resolver matched their labels (D0041). *)
      let args = List.map (fun (a : arg) -> expr ctx a.value) args in
      mk span (Ir.Spawn { actor = L.actor_global ctx.st (def_of ctx actor.name.span); args })
  | E_unsafe b -> body ctx b
  | E_call { callee; args; trailing } ->
      call ctx e ~piped:None callee (Option.value args ~default:[]) trailing
  | E_index { target; args } -> index ctx e target args
  | E_field { target; field; optional = false } -> (
      match L.def_at ctx field.span with
      | Some d -> reference ctx field.span ~evidence:field.span ~ty:(L.expr_type ctx e) d
      | None -> (
          match on_type ctx span target field with
          | Some fn -> fn
          | None ->
              let value = read_field ctx span (L.expr_type ctx target) (expr ctx target) field in
              optional_capture ctx e value))
  | E_field { target; field; optional = true } ->
      let t = L.expr_type ctx target in
      let inner = option_inner ctx t in
      L.share ctx span "opt" t (expr ctx target) (fun scrutinee ->
          on_option ctx span scrutinee ~on_none:(none ctx span) ~on_some:(fun v ->
              let value = read_field ctx span inner v field in
              if is_option ctx (L.expr_type ctx e) && is_option ctx (field_type ctx inner field)
              then value
              else some ctx span value))
  | E_try inner -> try_ ctx span inner
  | E_unary { op = Neg; operand = { expr = E_literal (L_int text); _ } } ->
      mk span (Ir.Lit (int_literal ctx (L.expr_type ctx e) ("-" ^ text)))
  | E_unary { op = Neg; operand } ->
      let t = L.expr_type ctx operand in
      if is_number_type ctx t then L.prim span "neg" [ expr ctx operand ]
      else
        let k = known ctx in
        Dicts.call ctx span k.negate (Dicts.at ctx span k.negate t) "negated" [ expr ctx operand ]
  | E_unary { op = Not; operand } -> L.prim span "not" [ expr ctx operand ]
  | E_message { op; send = operand } -> message ctx span op operand
  | E_within { call; limit } -> within ctx span ~piped:None call limit
  | E_binary { op; op_span; left; right } -> binary ctx e op op_span left right
  | E_error -> Ice.fail "Lexpr.expr: a parse error reached lowering"

(* A name in value position. *)
and reference (ctx : L.t) span ~evidence ?ty (d : Def.t) =
  match d.kind with
  | Local _ -> (
      match (L.actor_field ctx d, ctx.self) with
      | Some index, Some self ->
          let ty = Option.value ty ~default:Ty.Error in
          mk span (Ir.Field { target = L.var span self; index; name = d.name; ty; float = false })
      | Some _, None -> Ice.fail "Lexpr.reference: an actor's field outside its state"
      | None, _ -> L.var span (L.local ctx d))
  | Fn _ -> fn_value ctx span ~evidence ?fn_type:ty d
  | Const -> mk span (Ir.Global (L.global ctx.st d))
  | Constructor _ -> construct ctx span d []
  | Module _ | Type _ | Protocol | Actor _ | Type_param | Sigil | Field ->
      Ice.fail "Lexpr.reference: %s `%s` is not a value" (Def.describe d) d.name

and interpolation ctx span parts =
  let piece = function
    | Text { text; span } -> L.string span text
    | Interpolation e -> show ctx e.span (L.expr_type ctx e) (expr ctx e)
  in
  let written = function Text { text = ""; _ } -> false | Text _ | Interpolation _ -> true in
  match List.map piece (List.filter written parts) with
  | [] -> L.string span ""
  | [ single ] -> single
  | pieces -> L.prim span "String.concat" pieces

(** {2 Records and fields} *)

and record_def t =
  match Ty.repr t with
  | Con (d, _) -> d
  | Tuple _ | Fn _ | Var _ | Param _ | Error -> Ice.fail "Lexpr.record_def: not a record type"

and field_type (ctx : L.t) t (field : name) =
  match Ty.repr t with
  | Con (d, args) -> (
      match Hashtbl.find_opt ctx.st.env.decls d.id with
      | Some decl -> (
          match Mori_types.Decl.fields decl args with
          | Some fields -> (
              match List.find_opt (fun ((f : Def.t), _) -> f.name = field.text) fields with
              | Some (_, ft) -> ft
              | None -> Ty.Error)
          | None -> Ty.Error)
      | None -> Ty.Error)
  | Tuple _ | Fn _ | Var _ | Param _ | Error -> Ty.Error

(* A regex capture that a match may leave unset reads as a [String?] (D0067). *)
and optional_capture ctx (e : expr) (value : Ir.expr) =
  match value.e with
  | Prim { prim = "Match.capture"; args } when is_option ctx (L.expr_type ctx e) ->
      { value with e = Prim { prim = "Match.optional_capture"; args } }
  | Prim _ | Lit _ | Var _ | Global _ | Lam _ | App _ | Let _ | Let_rec _ | Let_mut _ | Assign _
  | Seq _ | If _ | Construct _ | Record _ | Tuple _ | Field _ | Update _ | Proj _ | Switch _
  | Join _ | Jump _ | For _ | Break | Continue | Return _ | Panic _ | Spawn _ | Send _ ->
      value

and read_field (ctx : L.t) span t target (field : name) =
  let k = known ctx in
  match Ty.repr t with
  | Con (d, _) when Known.is d k.match_ ->
      L.prim span "Match.capture" [ target; L.string span field.text ]
  | Con (d, _) ->
      let index = L.field_index ctx.st d field.text and ty = field_type ctx t field in
      let float = L.float_field ctx.st d index in
      mk span (Ir.Field { target; index; name = field.text; ty; float })
  | Tuple _ | Fn _ | Var _ | Param _ | Error ->
      Ice.fail "Lexpr.read_field: `.%s` on a value that is not a record" field.text

(* A record literal: its fields in declaration order, computed in written order; with a
   base, a copy of the base with the written fields changed. *)
and record ctx (e : expr) base (fields : field_init list) =
  let span = e.span in
  let t = L.expr_type ctx e in
  let d = record_def t in
  let value (f : field_init) =
    match f.value with
    | Some v -> expr ctx v
    | None -> L.var f.span (L.local ctx (def_of ctx f.field.span))
  in
  match base with
  | Some b ->
      List.fold_left
        (fun target (f : field_init) ->
          let index = L.field_index ctx.st d f.field.text in
          let float = L.float_field ctx.st d index in
          mk span (Ir.Update { target; index; name = f.field.text; value = value f; float }))
        (expr ctx b) fields
  | None ->
      let written = List.map (fun (f : field_init) -> (f.field.text, value f)) fields in
      let rec bind_all acc = function
        | [] ->
            let declared = L.record_fields ctx.st d in
            let in_order =
              List.map
                (fun ((f : Def.t), _) ->
                  match List.assoc_opt f.name acc with
                  | Some v -> v
                  | None -> Ice.fail "Lexpr.record: `%s` is missing `%s`" d.name f.name)
                declared
            in
            let floats = L.float_positions ctx.st declared in
            mk span (Ir.Record { type_name = d.name; fields = in_order; floats })
        | (name, v) :: rest ->
            L.share ctx span name Ty.Error v (fun v -> bind_all ((name, v) :: acc) rest)
      in
      bind_all [] written

(** {2 Calls} *)

and supplied ctx ~piped (args : arg list) trailing =
  let piped = Option.to_list piped in
  let written = List.map (fun (a : arg) -> expr ctx a.value) args in
  piped @ written @ match trailing with Some b -> [ block ctx b ] | None -> []

(* A protocol's function without [self], named on a type (D0153): the one in the dictionary of
   the type's impl, or of the type parameter's bound. *)
and on_type ctx span target (field : name) =
  let at = (field.span.file, field.span.start) in
  if not (Hashtbl.mem ctx.st.prog.on_types at) then None
  else
    match Hashtbl.find_opt ctx.st.env.methods at with
    | Some (Protocol_method (p, name)) ->
        let dict = Dicts.at ctx field.span p (L.expr_type ctx target) in
        Some (Dicts.method_ ctx span p dict name)
    | Some (Function _) | None ->
        Ice.fail "Lexpr.on_type: the checker chose no function at %s" (Lbasic.span_text span)

and call ctx (e : expr) ~piped callee args trailing =
  let span = e.span in
  match callee.expr with
  | E_field { target; field; optional } when Option.is_none (L.def_at ctx field.span) -> (
      match on_type ctx span target field with
      | Some fn -> L.app span fn (supplied ctx ~piped args trailing)
      | None -> method_call ctx span ~piped ~callee ~target ~field ~optional args trailing)
  | E_constructor q ->
      construct ctx span (def_of ctx q.name.span) (supplied ctx ~piped args trailing)
  | E_name _ ->
      named_call ctx span ~evidence:callee.span callee (def_of ctx callee.span) ~piped args trailing
  | E_field { field; _ } ->
      named_call ctx span ~evidence:field.span callee (def_of ctx field.span) ~piped args trailing
  | E_index { target; _ } when Hashtbl.mem ctx.st.prog.type_apps (callee.span.file, callee.id) ->
      let d =
        match target.expr with
        | E_field { field; _ } -> def_of ctx field.span
        | E_name _ | E_literal _ | E_string _ | E_constructor _ | E_self | E_todo | E_unit
        | E_paren _ | E_tuple _ | E_list _ | E_map _ | E_record _ | E_block _ | E_if _ | E_match _
        | E_binary_literal _ | E_spawn _ | E_unsafe _ | E_call _ | E_index _ | E_try _ | E_unary _
        | E_message _ | E_within _ | E_binary _ | E_error ->
            def_of ctx target.span
      in
      named_call ctx span ~evidence:target.span callee d ~piped args trailing
  | E_literal _ | E_string _ | E_self | E_todo | E_unit | E_paren _ | E_tuple _ | E_list _ | E_map _
  | E_record _ | E_block _ | E_if _ | E_match _ | E_binary_literal _ | E_spawn _ | E_unsafe _
  | E_call _ | E_index _ | E_try _ | E_unary _ | E_message _ | E_within _ | E_binary _ | E_error ->
      let fn = expr ctx callee in
      L.app span fn (supplied ctx ~piped args trailing)

and named_call ctx span ~evidence callee (d : Def.t) ~piped args trailing =
  match d.kind with
  | Fn _ when is_dbg ctx d ->
      let at =
        match (args, piped) with
        | (a : arg) :: _, _ -> a.value.span
        | [], Some (value : Ir.expr) -> value.span
        | [], None -> span
      in
      call_fn ctx span ~evidence d (supplied ctx ~piped args trailing @ [ dbg_place ctx at ])
  | Fn _ when Hashtbl.mem ctx.st.env.actor_fns d.id ->
      actor_fn_call ctx span d (supplied ctx ~piped args trailing)
  | Fn _ when Hashtbl.mem ctx.st.env.var_params d.id ->
      var_call ctx span ~evidence callee d ~piped args trailing
  | Fn _ ->
      call_fn ctx span ~evidence ~fn_type:(L.expr_type ctx callee) d
        (supplied ctx ~piped args trailing)
  | Constructor _ -> construct ctx span d (supplied ctx ~piped args trailing)
  | Local _ | Const ->
      let fn = reference ctx callee.span ~evidence d in
      L.app span fn (supplied ctx ~piped args trailing)
  | Module _ | Type _ | Protocol | Actor _ | Type_param | Sigil | Field ->
      Ice.fail "Lexpr.named_call: %s `%s` is not callable" (Def.describe d) d.name

(* A call of C function [d], which takes [var] parameters (D0120). The arguments are computed
   left to right, a [var] one by reading its place; C runs; then each place takes what C wrote,
   left to right. Each store reads the place's holders again, so two fields of one record both
   keep what C wrote to them. The call gives a tuple of C's result and what it wrote. A piped
   value or a block is never [var], which the checker made sure of. *)
and var_call ctx span ~evidence callee (d : Def.t) ~piped args trailing =
  let vars = Hashtbl.find ctx.st.env.var_params d.id in
  let given =
    List.map Either.left (Option.to_list piped)
    @ List.map (fun (a : arg) -> Either.right a.value) args
    @ match trailing with Some b -> [ Either.left (block ctx b) ] | None -> []
  in
  if List.length given <> List.length vars then
    Ice.fail "Lexpr.var_call: `%s` at %s takes %d arguments" d.name (Lbasic.span_text span)
      (List.length vars);
  let rec compute values paths = function
    | [] -> finish (List.rev values) (List.rev paths)
    | (Either.Left value, _) :: rest ->
        L.share ctx span "arg" Ty.Error value (fun v -> compute (v :: values) paths rest)
    | (Either.Right (a : expr), false) :: rest ->
        L.share ctx a.span "arg" (L.expr_type ctx a) (expr ctx a) (fun v ->
            compute (v :: values) paths rest)
    | (Either.Right (a : expr), true) :: rest ->
        place ctx a (fun path ->
            access ctx path (fun ~read ~write:_ ->
                L.share ctx a.span "arg" (L.expr_type ctx a) read (fun v ->
                    compute (v :: values) (path :: paths) rest)))
  and finish values paths =
    let wrote = L.fresh ctx "wrote" Ty.Error in
    let part i = mk span (Ir.Proj { target = L.var span wrote; index = i }) in
    let rec store i = function
      | [] -> part 0
      | path :: rest ->
          L.seq span (access ctx path (fun ~read:_ ~write -> write (part i))) (store (i + 1) rest)
    in
    L.let_ span wrote
      (call_fn ctx span ~evidence ~fn_type:(L.expr_type ctx callee) d values)
      (store 1 paths)
  in
  compute [] [] (List.combine given vars)

(* A call of an actor's private function, inside the actor: a [var self] method of the state,
   given the header's values before its own arguments (D0041, D0029). The arguments are
   computed before the state is read, since one can change it (D0075). This is the form
   [paired] knows, so a call to it as the last thing a handler or function does is in tail
   position (D0020). *)
and actor_fn_call ctx span (d : Def.t) args =
  match (ctx.self, ctx.actor) with
  | Some self, Some actor ->
      L.share_all ctx span "arg" args (fun args ->
          let pair = L.fresh ctx "changed" Ty.Error in
          let header = List.map (L.var span) actor.header in
          let call =
            L.app span (mk span (Ir.Global (L.global ctx.st d))) ((L.var span self :: header) @ args)
          in
          L.let_ span pair call
            (L.seq span
               (mk span
                  (Ir.Assign
                     {
                       var = self;
                       value = mk span (Ir.Proj { target = L.var span pair; index = 0 });
                     }))
               (mk span (Ir.Proj { target = L.var span pair; index = 1 }))))
  | Some _, None | None, _ ->
      Ice.fail "Lexpr.actor_fn_call: `%s` is called outside its actor at %s" d.name
        (Lbasic.span_text span)

(* A message to the [Ref] [target], by its handler's name and labels. [?.] sends only when
   there is a [Ref], as it calls a method. *)
and send ctx span ~reply ~limit ~callee ~target ~optional ~piped args trailing (h : Proto.handler) =
  let message = Messages.signature h in
  let make receiver =
    mk span
      (Ir.Send
         {
           target = receiver;
           message;
           args = supplied ctx ~piped args trailing;
           limit = Option.map (expr ctx) limit;
           reply;
         })
  in
  if optional then
    let t = L.expr_type ctx target in
    L.share ctx span "opt" t (expr ctx target) (fun scrutinee ->
        on_option ctx span scrutinee ~on_none:(none ctx span) ~on_some:(fun receiver ->
            let result = make receiver in
            if returns_option ctx callee then result else some ctx span result))
  else make (expr ctx target)

(* [send r.m()], [try r.m()] or [async r.m()] (D0041, D0068). *)
and message ctx span (op : message_op) (operand : expr) =
  let reply : Ir.reply = match op with Send -> Cast | Try_call -> Try | Async -> Async in
  let call, limit = limited operand in
  match call.expr with
  | E_call
      {
        callee = { expr = E_field { target; field; optional = false }; _ } as callee;
        args;
        trailing;
      } -> (
      match Hashtbl.find_opt ctx.st.env.sends (field.span.file, field.span.start) with
      | Some h ->
          send ctx span ~reply ~limit ~callee ~target ~optional:false ~piped:None
            (Option.value args ~default:[]) trailing h
      | None -> Ice.fail "Lexpr.message: the checker chose no handler at %s" (Lbasic.span_text span)
      )
  | E_literal _ | E_string _ | E_name _ | E_constructor _ | E_self | E_todo | E_unit | E_paren _
  | E_tuple _ | E_list _ | E_map _ | E_record _ | E_block _ | E_if _ | E_match _
  | E_binary_literal _ | E_spawn _ | E_unsafe _ | E_call _ | E_index _ | E_field _ | E_try _
  | E_unary _ | E_message _ | E_within _ | E_binary _ | E_error ->
      Ice.fail "Lexpr.message: the checker let `%s` take what is not a message at %s"
        (match op with Send -> "send" | Try_call -> "try" | Async -> "async")
        (Lbasic.span_text span)

(* [r.m() within limit] and [r?.m() within limit], with [piped] first when a value is piped in
   (D0152). *)
and within ctx span ~piped (call : expr) limit =
  let not_sent () =
    Ice.fail "Lexpr.within: the checker let `within` follow what is not a message at %s"
      (Lbasic.span_text span)
  in
  match call.expr with
  | E_call { callee = { expr = E_field { target; field; optional }; _ } as callee; args; trailing }
    -> (
      match Hashtbl.find_opt ctx.st.env.sends (field.span.file, field.span.start) with
      | Some h ->
          send ctx span ~reply:Call ~limit:(Some limit) ~callee ~target ~optional ~piped
            (Option.value args ~default:[]) trailing h
      | None -> not_sent ())
  | E_literal _ | E_string _ | E_name _ | E_constructor _ | E_self | E_todo | E_unit | E_paren _
  | E_tuple _ | E_list _ | E_map _ | E_record _ | E_block _ | E_if _ | E_match _
  | E_binary_literal _ | E_spawn _ | E_unsafe _ | E_call _ | E_index _ | E_field _ | E_try _
  | E_unary _ | E_message _ | E_within _ | E_binary _ | E_error ->
      not_sent ()

(* [x.m(args)]: the method the checker chose, with [x] first. A [var self] method gives back
   the changed receiver, which goes back where [x] came from (D0029). A [Ref]'s [r.m(args)] is
   a message, which waits for its handler (D0148). *)
and method_call ctx span ~piped ~callee ~target ~(field : name) ~optional args trailing =
  match Hashtbl.find_opt ctx.st.env.sends (field.span.file, field.span.start) with
  | Some h -> send ctx span ~reply:Call ~limit:None ~callee ~target ~optional ~piped args trailing h
  | None -> method_on ctx span ~piped ~callee ~target ~field ~optional args trailing

and method_on ctx span ~piped ~callee ~target ~(field : name) ~optional args trailing =
  let env = ctx.st.env in
  let choice =
    match Hashtbl.find_opt env.methods (field.span.file, field.span.start) with
    | Some c -> c
    | None ->
        Ice.fail "Lexpr.method_call: the checker chose no method at %s" (Lbasic.span_text span)
  in
  let receiver_type =
    let t = L.expr_type ctx target in
    if optional then option_inner ctx t else t
  in
  let invoke receiver args =
    match choice with
    | Function d ->
        call_fn ctx span ~evidence:field.span ~fn_type:(L.expr_type ctx callee) d (receiver :: args)
    | Protocol_method (p, name) ->
        Dicts.call ctx span p (Dicts.at ctx field.span p receiver_type) name (receiver :: args)
  in
  let var_self =
    match choice with
    | Function d -> Hashtbl.mem env.var_self d.id
    | Protocol_method (p, name) -> (
        match Hashtbl.find_opt env.protos p.id with
        | Some proto ->
            List.exists (fun (m : Proto.method_) -> m.name = name && m.var_self) proto.methods
        | None -> false)
  in
  if optional && var_self then
    Ice.fail "Lexpr.method_call: the checker let `?.` call a `var self` method at %s"
      (Lbasic.span_text span)
  else if optional then
    let t = L.expr_type ctx target in
    L.share ctx span "opt" t (expr ctx target) (fun scrutinee ->
        on_option ctx span scrutinee ~on_none:(none ctx span) ~on_some:(fun receiver ->
            let result = invoke receiver (supplied ctx ~piped args trailing) in
            if returns_option ctx callee then result else some ctx span result))
  else if var_self && is_place target then
    (* The arguments are computed before the receiver is read, since one can change it:
       [q.done.append(q.pending.remove(at: 0))] (D0075). *)
    place ctx target (fun path ->
        L.share_all ctx span "arg" (supplied ctx ~piped args trailing) (fun args ->
            access ctx path (fun ~read ~write ->
                let pair = L.fresh ctx "changed" Ty.Error in
                L.let_ span pair (invoke read args)
                  (L.seq span
                     (write (mk span (Ir.Proj { target = L.var span pair; index = 0 })))
                     (mk span (Ir.Proj { target = L.var span pair; index = 1 }))))))
  else if var_self then
    let receiver = expr ctx target in
    mk span (Ir.Proj { target = invoke receiver (supplied ctx ~piped args trailing); index = 1 })
  else
    let receiver = expr ctx target in
    invoke receiver (supplied ctx ~piped args trailing)

(* Whether the method returns an option itself, which [?.] does not wrap again. The
   callee's type, recorded at the call, is the method's, with [self] first. *)
and returns_option ctx callee =
  match L.expr_type ctx callee with
  | Fn (_, result) -> is_option ctx result
  | Con _ | Tuple _ | Var _ | Param _ | Error -> false

and index ctx (e : expr) target args =
  let span = e.span in
  if Hashtbl.mem ctx.st.prog.type_apps (span.file, e.id) then
    let d =
      match target.expr with
      | E_field { field; _ } -> def_of ctx field.span
      | E_name _ | E_literal _ | E_string _ | E_constructor _ | E_self | E_todo | E_unit | E_paren _
      | E_tuple _ | E_list _ | E_map _ | E_record _ | E_block _ | E_if _ | E_match _
      | E_binary_literal _ | E_spawn _ | E_unsafe _ | E_call _ | E_index _ | E_try _ | E_unary _
      | E_message _ | E_within _ | E_binary _ | E_error ->
          def_of ctx target.span
    in
    reference ctx span ~evidence:target.span ~ty:(L.expr_type ctx e) d
  else
    match args with
    | [ a ] -> index_read ctx span (L.expr_type ctx target) (expr ctx target) (expr ctx a.value)
    | _ -> Ice.fail "Lexpr.index: an index takes one argument"

and index_read ctx span t target key =
  if is_list ctx t then L.prim span "List.index" [ target; key ]
  else L.prim span "Map.index" [ target; key ]

and index_write ctx span t target key value =
  if is_list ctx t then L.prim span "List.set" [ target; key; value ]
  else L.prim span "Map.set" [ target; key; value ]

and is_list ctx t =
  match Ty.repr t with
  | Con (d, _) -> Known.is d (known ctx).list
  | Tuple _ | Fn _ | Var _ | Param _ | Error -> false

(** {2 Operators} *)

and try_ ctx span inner =
  let k = known ctx in
  let t = L.expr_type ctx inner in
  L.share ctx span "tried" t (expr ctx inner) (fun scrutinee ->
      let inside = mk span (Ir.Proj { target = scrutinee; index = 0 }) in
      match Ty.repr t with
      | Con (d, _) when Known.is d k.result ->
          mk span
            (Ir.Switch
               {
                 scrutinee;
                 cases =
                   [
                     (Ir.Tag (constructor_of ctx k.result "Ok"), inside);
                     (Ir.Tag (constructor_of ctx k.result "Err"), return_ ctx span scrutinee);
                   ];
                 default = None;
               })
      | Con _ | Tuple _ | Fn _ | Var _ | Param _ | Error ->
          on_option ctx span scrutinee ~on_some:Fun.id ~on_none:(return_ ctx span scrutinee))

and binary ctx (e : expr) op op_span left right =
  let span = e.span in
  let k = known ctx in
  let both prim =
    let l = expr ctx left in
    L.prim span prim [ l; expr ctx right ]
  in
  let arithmetic prim protocol name =
    let lt = L.expr_type ctx left in
    if is_number_type ctx lt then both prim
    else
      let args =
        if Known.is protocol k.add || Known.is protocol k.subtract then []
        else [ L.expr_type ctx right ]
      in
      let dict = Dicts.at ctx op_span ~args protocol lt in
      let l = expr ctx left in
      let r = expr ctx right in
      Dicts.call ctx span protocol dict name [ l; r ]
  in
  match op with
  | Add -> arithmetic "+" k.add "plus"
  | Sub -> arithmetic "-" k.subtract "minus"
  | Mul -> arithmetic "*" k.multiply "times"
  | Div -> arithmetic "/" k.divide "divided"
  | Rem -> arithmetic "%" k.remainder "remainder"
  | Pow -> both "**"
  | Eq -> both "=="
  | Not_eq -> both "!="
  | Lt -> both "<"
  | Le -> both "<="
  | Gt -> both ">"
  | Ge -> both ">="
  | Matches -> both "=~"
  | And ->
      let l = expr ctx left in
      mk span (Ir.If { cond = l; then_ = expr ctx right; else_ = mk span (Ir.Lit (Bool false)) })
  | Or ->
      let l = expr ctx left in
      mk span (Ir.If { cond = l; then_ = mk span (Ir.Lit (Bool true)); else_ = expr ctx right })
  | Coalesce ->
      let lt = L.expr_type ctx left in
      L.share ctx span "maybe" lt (expr ctx left) (fun scrutinee ->
          on_option ctx span scrutinee ~on_some:Fun.id ~on_none:(expr ctx right))
  | Range_excl -> both "Range.exclusive"
  | Range_incl -> both "Range.inclusive"
  | Pipe -> pipe ctx e left right

(* [x |> f(args)] passes [x] first; [x |> f] and [x |> { ... }] call with [x] alone. *)
and pipe ctx (e : expr) left right =
  let piped = expr ctx left in
  match right.expr with
  | E_call { callee; args; trailing } ->
      call ctx { right with span = e.span } ~piped:(Some piped) callee
        (Option.value args ~default:[]) trailing
  | E_within { call; limit } -> within ctx e.span ~piped:(Some piped) call limit
  | E_name _ when is_actor_fn ctx right.span ->
      (* [x |> f] calls an actor's private function, which is never a value (D0077). *)
      actor_fn_call ctx e.span (def_of ctx right.span) [ piped ]
  | E_name _ when Option.fold ~none:false ~some:(is_dbg ctx) (L.def_at ctx right.span) ->
      named_call ctx e.span ~evidence:right.span right (def_of ctx right.span) ~piped:(Some piped)
        [] None
  | E_literal _ | E_string _ | E_name _ | E_constructor _ | E_self | E_todo | E_unit | E_paren _
  | E_tuple _ | E_list _ | E_map _ | E_record _ | E_block _ | E_if _ | E_match _
  | E_binary_literal _ | E_spawn _ | E_unsafe _ | E_index _ | E_field _ | E_try _ | E_unary _
  | E_message _ | E_binary _ | E_error ->
      L.app e.span (expr ctx right) [ piped ]

(** {2 Blocks, conditionals and matches} *)

(* A block is a function. One without parameters takes [it] when a function of one
   parameter is expected (D0026). It captures the values of the variables it uses
   (D0043), and its [return] leaves the block (D0036). *)
and block ctx (b : block) =
  let inner = { ctx with var_self = false } in
  let discard =
    match Hashtbl.find_opt ctx.st.env.block_results (b.span.file, b.span.start) with
    | Some result -> Ty.is_unit result
    | None -> false
  in
  let params, prelude =
    match b.params with
    | [] -> (
        match Hashtbl.find_opt ctx.st.env.its (b.span.file, b.span.start) with
        | Some { it_type = Some t; _ } -> (
            match Hashtbl.find_opt ctx.st.prog.block_its (b.span.file, b.span.start) with
            | Some d -> ([ L.bind inner d t ], [])
            | None -> Ice.fail "Lexpr.block: a block's `it` was not recorded")
        | Some { it_type = None; _ } | None -> ([], []))
    | ps ->
        let each (p : pattern) =
          match p.pat with
          | P_bind _ -> (L.bind inner (def_of ctx p.span) (L.pattern_type ctx p), None)
          | P_wildcard | P_literal _ | P_constructor _ | P_tuple _ | P_binary _ | P_error ->
              let v = L.fresh ctx "arg" (L.pattern_type ctx p) in
              (v, Some (v, Lpat.pattern inner ~var:false p))
        in
        let pairs = List.map each ps in
        (List.map fst pairs, List.filter_map snd pairs)
  in
  (* The parameters' patterns bind their names before the body is lowered. *)
  let body = stmts ~discard inner ~span:b.span b.body in
  let body =
    List.fold_right
      (fun ((v : Ir.var), pat) body -> irrefutable inner b.span (L.var b.span v) pat body)
      prelude body
  in
  mk b.span (Ir.Lam { params; body; name = "block" })

(* [discard] says the body's value is ignored (D0062), so its last expression is computed
   for what it does and the body gives [()]. *)
and body ?discard ctx (b : body) = stmts ?discard ctx ~span:b.span b.stmts

(* [e] when nothing uses its value: what it does, then [()]. An expression whose type is [()]
   already gives [()], so it is left as it is. *)
and unit_of ctx (e : expr) =
  if Ty.is_unit (L.expr_type ctx e) then expr ctx e
  else L.seq e.span (expr ctx e) (L.unit (Span.point ~file:e.span.file e.span.stop))

(* An [if] whose type is [()], as one without [else] or one whose value nothing uses, gives
   [()] from every branch, even one that ends in a value (D0062). *)
and if_ ctx (e : expr) (i : if_expr) =
  let span = e.span in
  let discard = Ty.is_unit (L.expr_type ctx e) in
  let otherwise () =
    match i.else_ with
    | None -> L.unit span
    | Some (Else b) -> body ~discard ctx b
    | Some (Else_if e) -> if discard then unit_of ctx e else expr ctx e
  in
  match i.condition with
  | Cond c ->
      let cond = expr ctx c in
      let then_ = body ~discard ctx i.then_ in
      mk span (Ir.If { cond; then_; else_ = otherwise () })
  | Cond_let { pattern; value } ->
      let scrutinee = expr ctx value in
      let p = Lpat.pattern ctx ~var:false pattern in
      let then_ = body ~discard ctx i.then_ in
      decide ctx span scrutinee [ (p, then_) ] ~fail:(otherwise ())

(* A [match] whose type is [()] gives [()] from every arm, as an [if] does. *)
and match_ ctx (e : expr) scrutinee arms =
  let span = e.span in
  let discard = Ty.is_unit (L.expr_type ctx e) in
  let s = expr ctx scrutinee in
  let lowered =
    List.map
      (fun (a : arm) ->
        let p = Lpat.pattern ctx ~var:false a.pattern in
        let action =
          match a.result with
          | Arm_body b -> body ~discard ctx b
          | Arm_jump j -> jump ctx j
          | Arm_expr e -> if discard then unit_of ctx e else expr ctx e
        in
        (p, action))
      arms
  in
  decide ctx span s lowered ~fail:(mk span (Ir.Panic (L.string span "no arm matched")))

and decide ctx span scrutinee arms ~fail =
  let t = Ty.Error in
  L.share ctx span "scrutinee" t scrutinee (fun s ->
      Decision.compile (decision_ctx ctx span) s arms ~fail)

and decision_ctx ctx span : Decision.ctx =
  {
    fresh = (fun name -> L.fresh ctx name Ty.Error);
    label = L.label ctx.st;
    span;
    mutables = L.is_mutable ctx;
  }

(* Binds pattern [p] to [value] around [rest ()], which is lowered once the pattern's names
   are bound; the checker has made sure it cannot fail. *)
and destructure ctx span value (p : pattern) rest =
  let pat = Lpat.pattern ctx ~var:false p in
  irrefutable ctx span value pat (rest ())

and irrefutable ctx span value pat rest =
  decide ctx span value
    [ (pat, rest) ]
    ~fail:(mk span (Ir.Panic (L.string span "a pattern did not match")))

and jump ctx (j : jump) =
  let span = j.span in
  match j.jump with
  | J_return None -> return_ ctx span (L.unit span)
  | J_return (Some e) -> return_ ctx span (expr ctx e)
  | J_finish value ->
      (* The value first, since computing it may crash. Then the runtime is told, and the handler
         returns: its reply is given once its life has ended (D0168). *)
      let value = match value with Some e -> expr ctx e | None -> L.unit span in
      L.share ctx span "reply" Ty.Error value (fun value ->
          L.seq span (L.prim span "finish" []) (return_ ctx span value))
  | J_break -> mk span Ir.Break
  | J_continue -> mk span Ir.Continue
  | J_panic e -> mk span (Ir.Panic (expr ctx e))

(** {2 Statements} *)

(* A statement list is one expression: each statement wraps the ones after it, and the
   last expression statement is the value, unless [discard] says the value is ignored. *)
and stmts ?(discard = false) ctx ~(span : Span.t) (ss : stmt list) : Ir.expr =
  match ss with
  | [] -> L.unit (Span.point ~file:span.file span.stop)
  | [ { stmt = S_expr e; _ } ] -> if discard then unit_of ctx e else expr ctx e
  | s :: rest -> stmt ~discard ctx s rest

and stmt ~discard ctx (s : stmt) rest =
  let span = s.span in
  let continue_ () = stmts ~discard ctx ~span rest in
  match s.stmt with
  | S_expr e ->
      let first = expr ctx e in
      L.seq span first (continue_ ())
  | S_let { pattern = { pat = P_bind _; _ } as p; value; else_ = None; annot = _ } ->
      let v = expr ctx value in
      let var = L.bind ctx (def_of ctx p.span) (L.pattern_type ctx p) in
      L.let_ span var v (continue_ ())
  | S_let { pattern; value; else_ = None; annot = _ } ->
      let v = expr ctx value in
      let pat = Lpat.pattern ctx ~var:false pattern in
      decide ctx span v
        [ (pat, continue_ ()) ]
        ~fail:(mk span (Ir.Panic (L.string span "a pattern did not match")))
  | S_let { pattern; value; else_ = Some otherwise; annot = _ } ->
      let v = expr ctx value in
      let pat = Lpat.pattern ctx ~var:false pattern in
      let fail = body ctx otherwise in
      decide ctx span v [ (pat, continue_ ()) ] ~fail
  | S_var { pattern = { pat = P_bind _; _ } as p; value; annot = _ } ->
      let v = expr ctx value in
      let var = L.bind ctx (def_of ctx p.span) (L.pattern_type ctx p) in
      L.mutable_ ctx var;
      mk span (Ir.Let_mut { var; value = v; body = continue_ () })
  | S_var { pattern; value; annot = _ } ->
      let v = expr ctx value in
      let pat = Lpat.pattern ctx ~var:true pattern in
      decide ctx span v
        [ (pat, continue_ ()) ]
        ~fail:(mk span (Ir.Panic (L.string span "a pattern did not match")))
  | S_assign { place = p; op; value } ->
      (* The value is computed before the place is read, since computing it can change the
         place: [q.done = [q.pending.remove(at: 0)]] (D0075). *)
      let assignment =
        place ctx p (fun path ->
            L.share ctx span "value" (L.expr_type ctx value) (expr ctx value) (fun operand ->
                access ctx path (fun ~read ~write ->
                    write
                      (match op with
                      | Assign -> operand
                      | Add_assign -> compound ctx span p read value operand Add
                      | Sub_assign -> compound ctx span p read value operand Sub
                      | Mul_assign -> compound ctx span p read value operand Mul
                      | Div_assign -> compound ctx span p read value operand Div))))
      in
      L.seq span assignment (continue_ ())
  | S_for { comptime = true; _ } -> unsupported span "`comptime for`"
  | S_for { pattern; iterable; body = b; comptime = false } ->
      let collection = expr ctx iterable in
      let var, inner =
        match pattern.pat with
        | P_bind _ ->
            let var = L.bind ctx (def_of ctx pattern.span) (L.pattern_type ctx pattern) in
            (var, body ctx b)
        | P_wildcard | P_literal _ | P_constructor _ | P_tuple _ | P_binary _ | P_error ->
            let var = L.fresh ctx "element" (L.pattern_type ctx pattern) in
            (var, destructure ctx span (L.var span var) pattern (fun () -> body ctx b))
      in
      let loop =
        if is_stream ctx (L.expr_type ctx iterable) then
          for_stream ctx iterable.span ~var ~stream:collection ~body:inner
        else mk span (Ir.For { var; collection; body = inner })
      in
      L.seq span loop (continue_ ())
  | S_jump { jump = j; guard = None } ->
      let first = jump ctx j in
      L.seq span first (continue_ ())
  | S_jump { jump = j; guard = Some cond } ->
      let c = expr ctx cond in
      mk span (Ir.If { cond = c; then_ = jump ctx j; else_ = continue_ () })
  | S_assert ({ expr = E_binary { op; op_span; left; right }; _ } as e)
    when Option.is_some (comparison_prim op) ->
      (* A failed comparison shows both sides (D0039). A doc example's comparison is
         written as its prompt, `>`, and its failure says what it expected (D0040). *)
      let prim = Option.get (comparison_prim op) in
      let style = if source_text ctx op_span = ">" then "example" else "comparison" in
      let header = L.string span (source_text ctx e.span) in
      let check =
        L.share ctx span "left" (L.expr_type ctx left) (expr ctx left) (fun l ->
            L.share ctx span "right" (L.expr_type ctx right) (expr ctx right) (fun r ->
                let failed = L.prim e.span "assert.failed" [ header; l; r; L.string span style ] in
                mk span
                  (Ir.If
                     { cond = L.prim op_span prim [ l; r ]; then_ = L.unit span; else_ = failed })))
      in
      L.seq span check (continue_ ())
  | S_assert e ->
      let c = expr ctx e in
      let message = L.string span ("assertion failed: " ^ source_text ctx e.span) in
      L.seq span
        (mk span (Ir.If { cond = c; then_ = L.unit span; else_ = mk e.span (Ir.Panic message) }))
        (continue_ ())
  | S_forall { bindings; body = b } ->
      (* Each binding draws from a type or from a list or range (D0039), and the body is a
         function of the drawn values, which the runtime calls once per case. *)
      let drawn =
        List.map
          (function
            | Forall_type { name; annot = _ } ->
                let d = def_of ctx name.span in
                let ty = (scheme ctx d).body in
                ( name.text,
                  d,
                  ty,
                  mk span
                    (Ir.Tuple
                       [
                         L.string span "type";
                         L.string span (Mori_types.Ty_print.to_string ~here:ctx.m.path ty);
                       ]) )
            | Forall_in { name; values } ->
                let d = def_of ctx name.span in
                let source = expr ctx values in
                ( name.text,
                  d,
                  (scheme ctx d).body,
                  mk span (Ir.Tuple [ L.string span "in"; source ]) ))
          bindings
      in
      let params = List.map (fun (_, d, ty, _) -> L.bind ctx d ty) drawn in
      let fn = mk span (Ir.Lam { params; body = body ctx b; name = "forall" }) in
      let names = mk span (Ir.Tuple (List.map (fun (n, _, _, _) -> L.string span n) drawn)) in
      let sources = mk span (Ir.Tuple (List.map (fun (_, _, _, s) -> s) drawn)) in
      L.seq span (L.prim span "forall" [ names; sources; fn ]) (continue_ ())
  | S_error -> Ice.fail "Lexpr.stmt: a parse error reached lowering"

(* [place op= value]: the operator applied to what the place holds, [read], and to [r], the
   value already computed. *)
and compound ctx span (p : expr) read value r op =
  let t = L.expr_type ctx p in
  let k = known ctx in
  let prim, protocol, name =
    match op with
    | Add -> ("+", k.add, "plus")
    | Sub -> ("-", k.subtract, "minus")
    | Mul -> ("*", k.multiply, "times")
    | Div -> ("/", k.divide, "divided")
    | Rem | Pow | Eq | Not_eq | Lt | Le | Gt | Ge | Matches | And | Or | Coalesce | Range_excl
    | Range_incl | Pipe ->
        Ice.fail "Lexpr.compound: not an assignment operator"
  in
  if is_number_type ctx t then L.prim span prim [ read; r ]
  else
    let args =
      if Known.is protocol k.add || Known.is protocol k.subtract then []
      else [ L.expr_type ctx value ]
    in
    Dicts.call ctx span protocol (Dicts.at ctx span ~args protocol t) name [ read; r ]

(** {2 Places} *)

and is_place (e : expr) =
  match e.expr with
  | E_name _ | E_self -> true
  | E_field { target; optional = false; _ } -> is_place target
  | E_index { target; _ } -> is_place target
  | E_paren inner -> is_place inner
  | E_literal _ | E_string _ | E_constructor _ | E_todo | E_unit | E_tuple _ | E_list _ | E_map _
  | E_record _ | E_block _ | E_if _ | E_match _ | E_binary_literal _ | E_spawn _ | E_unsafe _
  | E_call _ | E_field _ | E_try _ | E_unary _ | E_message _ | E_within _ | E_binary _ | E_error ->
      false

(* The place [p] with its indexes computed, in order, passed to [k]. Nothing is read from
   it yet: [access] does that, after the caller has computed whatever else the statement
   needs (D0075). *)
and place ctx (p : expr) (k : path -> Ir.expr) : Ir.expr =
  let span = p.span in
  match p.expr with
  | E_name _ -> (
      let d = def_of ctx span in
      match d.kind with
      | Local _ -> (
          match (L.actor_field ctx d, ctx.self) with
          | Some index, Some self ->
              let field = { span; holder = Ty.Error; part = At_field { index; name = d.name } } in
              k { root = self; at = span; steps = [ field ] }
          | Some _, None -> Ice.fail "Lexpr.place: an actor's field outside its state"
          | None, _ -> k { root = L.local ctx d; at = span; steps = [] })
      | Module _ | Type _ | Protocol | Actor _ | Type_param | Constructor _ | Fn _ | Const | Sigil
      | Field ->
          Ice.fail "Lexpr.place: `%s` is not a variable" d.name)
  | E_self -> (
      match ctx.self with
      | Some v -> k { root = v; at = span; steps = [] }
      | None -> Ice.fail "Lexpr.place: `self` outside a method")
  | E_paren inner -> place ctx inner k
  | E_field { target; field; optional = false } ->
      let t = L.expr_type ctx target in
      let index = L.field_index ctx.st (record_def t) field.text in
      place ctx target (fun path ->
          k (deeper path { span; holder = t; part = At_field { index; name = field.text } }))
  | E_index { target; args = [ a ] } ->
      let t = L.expr_type ctx target in
      place ctx target (fun path ->
          L.share ctx span "key" (L.expr_type ctx a.value) (expr ctx a.value) (fun key ->
              k (deeper path { span; holder = t; part = At_key key })))
  | E_index _ | E_literal _ | E_string _ | E_constructor _ | E_todo | E_unit | E_tuple _ | E_list _
  | E_map _ | E_record _ | E_block _ | E_if _ | E_match _ | E_binary_literal _ | E_spawn _
  | E_unsafe _ | E_call _ | E_field _ | E_try _ | E_unary _ | E_message _ | E_within _ | E_binary _
  | E_error ->
      Ice.fail "Lexpr.place: the checker let a non-place be assigned at %s" (Lbasic.span_text span)

(* What [path] holds now and how to store a new value there, passed to [k]. A field or an
   index is stored by storing a changed copy of what holds it, so [a.b[i] = v] sets [a] to a
   copy with [b] changed at [i]. The variable is read here, so the copy is of what it holds
   now. *)
and access ctx (path : path) (k : read:Ir.expr -> write:(Ir.expr -> Ir.expr) -> Ir.expr) =
  let rec go read write = function
    | [] -> k ~read ~write
    | { span; holder = t; part } :: rest ->
        L.share ctx span "holder" t read (fun holder ->
            match part with
            | At_field { index; name } ->
                let ty = field_type ctx t { text = name; span } in
                (* An actor's state has no declared type, and holds its Floats as values. *)
                let float =
                  match Ty.repr t with
                  | Con (d, _) -> L.float_field ctx.st d index
                  | Tuple _ | Fn _ | Var _ | Param _ | Error -> false
                in
                go
                  (mk span (Ir.Field { target = holder; index; name; ty; float }))
                  (fun value ->
                    write (mk span (Ir.Update { target = holder; index; name; value; float })))
                  rest
            | At_key key ->
                go
                  (index_read ctx span t holder key)
                  (fun value -> write (index_write ctx span t holder key value))
                  rest)
  in
  go (L.var path.at path.root)
    (fun value -> mk path.at (Ir.Assign { var = path.root; value }))
    path.steps
