(* The expression checker. Types flow both ways: [infer] finds an expression's type, and
   [check] pushes an expected one in, so a block learns its parameters' types from the
   function it is passed to (D0026) and an integer literal takes the integer type wanted
   (D0031). Each expression's type is recorded for queries and lowering. What a later step
   of M6 types, such as a message to an actor, is the error type here, which fits anything.
   Statements live in Stmts and calls in Calls; both call back in through [Ctx.walk]. *)

open Mori_diag
open Mori_syntax
module Def = Mori_resolve.Def
open Ast

(* Hole suggestions run after the enclosing block has been checked. *)
let hole (ctx : Ctx.t) (e : expr) t =
  if ctx.depth > 0 then Hashtbl.replace ctx.env.hole_depths (e.span.file, e.id) ctx.depth;
  t

let rec infer (ctx : Ctx.t) (e : expr) : Ty.t =
  let t = infer_kind ctx e in
  Env.record ctx.env e.span e.id t;
  t

and check (ctx : Ctx.t) (e : expr) (expected : Ty.t) : unit =
  let t = check_kind ctx e expected in
  Env.record ctx.env e.span e.id t

(* Infers, then unifies with what was expected. *)
and against ctx e expected =
  let found = infer_kind ctx e in
  Errors.expect ctx e.span ~expected ~found;
  found

and check_kind ctx (e : expr) expected =
  let k = Ctx.known ctx in
  match e.expr with
  | E_paren inner ->
      check ctx inner expected;
      expected
  | E_literal (L_int text) ->
      let t = Lit.integer ctx e.span text in
      Errors.expect ctx e.span ~expected ~found:t;
      t
  | E_block b ->
      let t = block ctx b ~expected:(Some expected) in
      Errors.expect ctx e.span ~expected ~found:t ~notes:(Errors.block_notes b expected);
      t
  | E_if i -> Stmts.if_ ctx e.span i (Ctx.Check expected)
  | E_match { scrutinee; arms } -> Stmts.match_ ctx scrutinee arms (Ctx.Check expected)
  | E_unsafe b -> Stmts.body { ctx with unsafe = true } b (Ctx.Check expected)
  | E_todo -> hole ctx e expected
  | E_call { callee; args; trailing } ->
      let args = Option.value args ~default:[] in
      let t = Calls.call ctx ~expected ~whole:e.span ~piped:None callee args trailing in
      Comptime.call ctx e callee args trailing;
      Errors.expect ctx e.span ~expected ~found:t;
      t
  | E_list es -> (
      match Ty.repr expected with
      | Con (d, [ element ]) when Known.is d k.list ->
          List.iter (fun e -> check ctx e element) es;
          expected
      | Con _ | Tuple _ | Fn _ | Var _ | Param _ | Error -> against ctx e expected)
  | E_tuple es -> (
      match Ty.repr expected with
      | Tuple ts when List.length ts = List.length es ->
          List.iter2 (check ctx) es ts;
          expected
      | Con _ | Tuple _ | Fn _ | Var _ | Param _ | Error -> against ctx e expected)
  | E_record { type_name; base; fields } ->
      let t = Records.literal ctx e ~type_name ~base ~given:fields ~expected:(Some expected) in
      Errors.expect ctx e.span ~expected ~found:t;
      t
  | E_literal _ | E_string _ | E_name _ | E_constructor _ | E_self | E_unit | E_map _
  | E_binary_literal _ | E_spawn _ | E_index _ | E_field _ | E_try _ | E_unary _ | E_message _
  | E_within _ | E_binary _ | E_error ->
      against ctx e expected

and infer_kind ctx (e : expr) : Ty.t =
  let k = Ctx.known ctx in
  match e.expr with
  | E_literal (L_int text) -> Lit.integer ctx e.span text
  | E_literal (L_sigil { sigil; text }) ->
      Comptime.sigil ctx e;
      Lit.sigil ctx e.span ~sigil ~text
  | E_literal (L_regex { pattern; _ }) -> Captures.literal ctx e.span pattern
  | E_literal lit -> Lit.simple ctx lit
  | E_string { parts; _ } ->
      List.iter
        (function
          | Text _ -> ()
          | Interpolation e ->
              Solve.require ctx ~span:e.span k.show (infer ctx e)
                ~because:"`#{...}` shows its value with `Show` (D0017)")
        parts;
      Ctx.string ctx
  | E_name _ ->
      Actor_fns.as_value ctx e.span;
      Externs.as_value ctx e.span;
      name ctx e.span
  | E_self -> name ctx e.span
  | E_constructor q -> name ctx q.name.span
  | E_todo -> hole ctx e (Ctx.fresh ctx)
  | E_unit -> Ty.unit
  | E_paren inner -> infer ctx inner
  | E_tuple es -> Ty.Tuple (List.map (infer ctx) es)
  | E_list es ->
      let element = Ctx.fresh ctx in
      List.iter (fun e -> check ctx e element) es;
      Known.list k element
  | E_map entries ->
      let key = Ctx.fresh ctx and value = Ctx.fresh ctx in
      List.iter
        (fun (entry : map_entry) ->
          check ctx entry.key key;
          check ctx entry.value value)
        entries;
      Option.iter
        (fun (first : map_entry) -> Solve.map_key ctx ~span:first.key.span key)
        (List.nth_opt entries 0);
      Known.map k key value
  | E_record { type_name; base; fields } ->
      Records.literal ctx e ~type_name ~base ~given:fields ~expected:None
  | E_block b -> block ctx b ~expected:None
  | E_if i -> Stmts.if_ ctx e.span i Ctx.Infer
  | E_match { scrutinee; arms } -> Stmts.match_ ctx scrutinee arms Ctx.Infer
  | E_binary_literal segments -> Binary.literal ctx ~infer:(infer ctx) ~check:(check ctx) segments
  | E_spawn { actor; args } -> (
      (* The resolver has matched the arguments to the header by label (D0041). *)
      match Env.def_at ctx.env actor.name.span with
      | Some ({ kind = Actor _; _ } as d) ->
          (match Hashtbl.find_opt ctx.env.headers d.id with
          | Some header when List.length header = List.length args ->
              List.iter2 (fun (a : arg) t -> check ctx a.value t) args header
          | Some _ | None -> List.iter (fun (a : arg) -> ignore (infer ctx a.value)) args);
          Ty.Con (k.ref_, [ Known.con d ])
      | Some _ | None ->
          List.iter (fun (a : arg) -> ignore (infer ctx a.value)) args;
          Ty.Error)
  | E_unsafe b -> Stmts.body { ctx with unsafe = true } b Ctx.Infer
  | E_call { callee; args; trailing } ->
      let args = Option.value args ~default:[] in
      let t = Calls.call ctx ~whole:e.span ~piped:None callee args trailing in
      Comptime.call ctx e callee args trailing;
      t
  | E_index { target; args } -> Calls.index ctx e target args
  | E_field { target; field; optional = false } -> field_of ctx target field
  | E_field { target; field; optional = true } -> Options.chain ctx target field
  | E_try inner -> Options.try_ ctx e inner
  | E_unary { op = Neg; operand = { expr = E_literal (L_int text); _ } as literal } ->
      (* `-128` is one literal, so it fits an `Int8` (D0031). *)
      let t = Lit.integer ctx e.span ("-" ^ text) in
      Env.record ctx.env literal.span literal.id t;
      t
  | E_unary { op = Neg; operand } ->
      let t = infer ctx operand in
      (match Ty.repr t with
      | Con (d, []) when Known.is_number k d || Known.is d k.duration -> ()
      | Con _ | Tuple _ | Fn _ | Var _ | Param _ | Error ->
          Solve.require ctx ~span:e.span k.negate t ~because:"`-` negates with `Negate` (D0045)");
      t
  | E_unary { op = Not; operand } ->
      let bool = Known.con k.bool in
      check ctx operand bool;
      bool
  | E_message { send; op } -> Calls.message ctx ~op ~span:e.span send
  | E_within { call; limit } -> Calls.within ctx call limit (Ctx.infer ctx call)
  | E_binary { op; left; right; op_span } -> Ops.binary ctx ~span:op_span op left right
  | E_error -> Ty.Error

(** {1 Names} *)

(** The type of the value the name at [span] binds to, fresh for this use. *)
and name ctx (span : Span.t) =
  match Env.def_at ctx.env span with Some d -> value_of ctx d ~span | None -> Ty.Error

and value_of ctx (d : Def.t) ~span =
  match Hashtbl.find_opt ctx.env.values d.id with
  | Some s ->
      let t, fresh = Env.instantiate_with ctx.env ~level:ctx.level s in
      Solve.bounds ctx ~span ~name:d.name fresh;
      if Eval_call.is_eval d then Eval_call.check ctx ~span t;
      t
  | None -> (
      match d.kind with
      | Const -> const ctx.env d ~span |> Ctx.instantiate ctx
      | Local _ when d.name = "it" -> it_type ctx d
      | Local _ | Module _ | Type _ | Protocol | Actor _ | Type_param | Constructor _ | Fn _ | Sigil
      | Field ->
          Ty.Error)

(* A block's [it] is fixed by the type the block is expected to have, or else by its first
   use (D0026). *)
and it_type ctx (d : Def.t) =
  match d.site with
  | None -> Ty.Error
  | Some site -> (
      match Hashtbl.find_opt ctx.env.its (site.file, site.start) with
      | None -> Ty.Error
      | Some ({ it_type = Some t; _ } : Env.it_slot) -> t
      | Some slot ->
          let t = Env.fresh ctx.env ~level:slot.it_level in
          slot.it_type <- Some t;
          t)

(** {1 Constants (D0052)} *)

(** The type of constant [d], checking its value first if nothing has yet. *)
and const (env : Env.t) (d : Def.t) ~(span : Span.t) : Ty.scheme =
  match Hashtbl.find_opt env.consts d.id with
  | Some Checking ->
      Env.report env
        (Diagnostic.error Codes.const_cycle span
           (Printf.sprintf "`%s` needs its own value to find its type" d.name)
           ~notes:
             [
               "constants that refer to each other in a cycle have no value (D0052); give one of \
                them a type, or break the cycle";
             ]);
      Ty.mono Ty.Error
  | Some (Unchecked item) ->
      const_item env d item;
      Option.value (Hashtbl.find_opt env.values d.id) ~default:(Ty.mono Ty.Error)
  | None -> Option.value (Hashtbl.find_opt env.values d.id) ~default:(Ty.mono Ty.Error)

(** Checks a constant's value against its type, or infers the type from the value. A [pub const]
    gives its type (D0052); the fix writes the type found. *)
and const_item (env : Env.t) (d : Def.t) (item : Env.const_item) =
  Hashtbl.replace env.consts d.id Checking;
  let ctx = Ctx.make env item.const_module ~walk:{ Ctx.infer; check; block; name } in
  let t =
    within_item ctx (fun () ->
        (* A written type was read in pass 3, so its errors are reported once. *)
        match (Hashtbl.find_opt env.values d.id, item.value) with
        | Some s, value ->
            Option.iter (fun v -> check ctx v s.body) value;
            s.body
        | None, Some v -> infer ctx v
        | None, None -> Ty.Error)
  in
  Option.iter (Comptime.const ctx d) item.value;
  let t = t in
  Hashtbl.remove env.consts d.id;
  if not (Hashtbl.mem env.values d.id) then Hashtbl.replace env.values d.id (Ty.mono t);
  if item.pub && Option.is_none item.annot then
    let fixes =
      if Known.has_error env.known t then []
      else
        [
          Diagnostic.fix
            (Printf.sprintf "write its type, `%s`" (Ctx.show ctx t))
            [
              Diagnostic.replace
                (Span.point ~file:item.const_name.span.file item.const_name.span.stop)
                (": " ^ Ctx.show ctx t);
            ];
        ]
    in
    Ctx.report ctx
      (Diagnostic.error Codes.pub_const_type item.const_name.span
         (Printf.sprintf "public constant `%s` has no type" item.const_name.text)
         ~notes:[ "a `pub const` gives its type, as a public function does (D0052)" ]
         ~fixes)

(** Runs [check] on one item's code, then settles the integer literals it made (D0031) and the
    protocol needs that waited for types, and runs the checks that wait for settled types, such as a
    [match]'s coverage. A constant checked inside another item keeps its own. *)
and within_item : 'a. Ctx.t -> (unit -> 'a) -> 'a =
 fun ctx check ->
  let env = ctx.env in
  let literals, wanted, later = (env.literals, env.wanted, env.later) in
  env.literals <- [];
  env.wanted <- [];
  env.later <- [];
  let result = check () in
  Lit.finish ctx env.literals;
  Solve.finish ctx;
  List.iter (fun check -> check ()) (List.rev env.later);
  env.literals <- literals;
  env.wanted <- wanted;
  env.later <- later;
  result

(** {1 Blocks (D0011, D0026)} *)

and block ctx (b : block) ~expected : Ty.t =
  let expected_fn =
    match Option.map Ty.repr expected with
    | Some (Fn (params, result)) -> Some (params, result)
    (* A block passed where nothing is known, as to a call already in error or a message
       step 7 has yet to type, has parameters of the error type too, so nothing it does is
       reported twice. *)
    | Some Error ->
        Some
          ( (match b.params with [] -> [ Ty.Error ] | ps -> List.map (fun _ -> Ty.Error) ps),
            Ty.Error )
    | Some (Con _ | Tuple _ | Var _ | Param _) | None -> None
  in
  let result = match expected_fn with Some (_, r) -> r | None -> Ctx.fresh ctx in
  let inner =
    { ctx with result = Some result; in_handler = false; in_loop = false; depth = ctx.depth + 1 }
  in
  let params =
    match b.params with
    | _ :: _ ->
        let ts =
          match expected_fn with
          | Some (ps, _) when List.length ps = List.length b.params -> ps
          | Some _ | None -> List.map (fun _ -> Ctx.fresh ctx) b.params
        in
        List.iter2
          (fun p t ->
            Pat.pattern inner p t;
            Env.later ctx.env (fun () -> Coverage.refutable ctx Param_site p t))
          b.params ts;
        fun () -> ts
    | [] ->
        let it_type = match expected_fn with Some ([ p ], _) -> Some p | Some _ | None -> None in
        let slot = { Env.it_type; it_level = ctx.level } in
        Hashtbl.replace ctx.env.its (b.span.file, b.span.start) slot;
        fun () -> Option.to_list slot.it_type
  in
  ignore (Stmts.stmts inner b.body ~span:b.span (Ctx.expect_for result));
  Hashtbl.replace ctx.env.block_results (b.span.file, b.span.start) result;
  Ty.Fn (params (), result)

(* [target.field]: a module's item or a function in a type's namespace, which the resolver
   bound, or else a record's field. *)
and field_of ctx target (field : name) =
  match Env.def_at ctx.env field.span with
  | Some d ->
      Externs.as_value ctx field.span;
      value_of ctx d ~span:field.span
  | None -> (
      match Methods.owner ctx field with
      | Some t -> Option.value (Methods.find_on_type ctx ~target ~field t None) ~default:Ty.Error
      | None -> Records.read ctx (infer ctx target) field)

let walk = { Ctx.infer; check; block; name }

(** A context for checking code in module [m]. *)
let context env m = Ctx.make env m ~walk
