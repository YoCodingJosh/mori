(* Calls. The resolver has chosen which function a call means by its labels (D0007), so
   arguments meet parameters in order: the piped value first and a trailing block last
   (D0025). A block argument learns its parameters' types from its parameter (D0026). A
   method call's callee is a field of its receiver, and Methods finds the method. *)

open Mori_diag
open Mori_syntax
open Ast
module Def = Mori_resolve.Def

(** What a call's arguments are, in order: the piped value, the written arguments and a trailing
    block. *)
type supplied = Piped of Ty.t * Span.t | Arg of expr | Trailing of block

(** {1 Calls} *)

(* A call checked against a type learns its result's type before its arguments are
   checked, so `fold(0) { sum, byte -> sum.wrapping_add(byte) }` returning a `UInt8` gives
   `sum` that type (D0031). A mismatch is left for the caller to report. *)
let expect_result (ctx : Ctx.t) ~expected result =
  match expected with
  | Some t when Solve.compatible result t -> ignore (Unify.unify (Ctx.known ctx) result t)
  | Some _ | None -> ()

(* [whole] is the call's own span, which a fix can wrap; a piped call has none, since its piped
   value is outside it. *)
let rec call (ctx : Ctx.t) ?expected ?whole ~piped callee (args : arg list) trailing =
  let supplied =
    (match piped with Some (t, span) -> [ Piped (t, span) ] | None -> [])
    @ List.map (fun (a : arg) -> Arg a.value) args
    @ match trailing with Some b -> [ Trailing b ] | None -> []
  in
  match callee.expr with
  | E_field { target; field; optional } when Option.is_none (Env.def_at ctx.env field.span) -> (
      let labelled =
        Mori_resolve.Labels.supplied ~piped:(Option.is_some piped) args
          ~trailing:(Option.is_some trailing)
      in
      match Methods.owner ctx field with
      | Some t -> call_on_type ctx ?expected ~callee ~target ~field t supplied labelled
      | None -> method_call ctx ?expected ?whole ~callee ~target ~field ~optional supplied labelled)
  | E_literal _ | E_string _ | E_name _ | E_constructor _ | E_self | E_todo | E_unit | E_paren _
  | E_tuple _ | E_list _ | E_map _ | E_record _ | E_block _ | E_if _ | E_match _
  | E_binary_literal _ | E_spawn _ | E_unsafe _ | E_call _ | E_index _ | E_field _ | E_try _
  | E_unary _ | E_message _ | E_within _ | E_binary _ | E_error ->
      let t = apply ctx ?expected ~callee (callee_type ctx ?whole callee) supplied in
      var_arguments ctx callee supplied;
      t

(* A C function's [var] arguments (D0120): each is a place for what C writes, and no two
   overlap. [supplied] is in parameter order. *)
and var_arguments (ctx : Ctx.t) (callee : expr) supplied =
  let site =
    match callee.expr with
    | E_field { field; _ } -> field.span
    | E_literal _ | E_string _ | E_name _ | E_constructor _ | E_self | E_todo | E_unit | E_paren _
    | E_tuple _ | E_list _ | E_map _ | E_record _ | E_block _ | E_if _ | E_match _
    | E_binary_literal _ | E_spawn _ | E_unsafe _ | E_call _ | E_index _ | E_try _ | E_unary _
    | E_message _ | E_within _ | E_binary _ | E_error ->
        callee.span
  in
  match Env.def_at ctx.env site with
  | None -> ()
  | Some (d : Def.t) -> (
      match Hashtbl.find_opt ctx.env.var_params d.id with
      | Some vars when List.length vars = List.length supplied ->
          let places =
            List.concat
              (List.map2
                 (fun var s ->
                   match (var, s) with
                   | false, (Arg _ | Piped _ | Trailing _) | true, Trailing _ -> []
                   | true, Arg e ->
                       Place.written ctx e ~fn:d.name;
                       [ e ]
                   | true, Piped (_, span) ->
                       Ctx.report ctx
                         (Diagnostic.error Codes.not_place span
                            (Printf.sprintf "`%s` writes this argument, which a pipe cannot pass"
                               d.name)
                            ~label:"piped into a `var` parameter"
                            ~notes:
                              [
                                "the argument's place takes what C wrote (D0120); pass the place \
                                 inside the parentheses";
                              ]);
                       [])
                 vars supplied)
          in
          Place.overlapping ctx ~fn:d.name places
      | Some _ | None -> ())

(* The type of what a call calls. An actor's private function may be called, though not
   used as a value, so its name is typed here rather than by [infer] (D0077). *)
and callee_type (ctx : Ctx.t) ?whole (callee : expr) =
  match callee.expr with
  | E_name _ when Actor_fns.is_one ctx callee.span ->
      Actor_fns.called ctx callee.span;
      let t = Ctx.name ctx callee.span in
      Env.record ctx.env callee.span callee.id t;
      t
  | E_name _ when Externs.is_one ctx.env callee.span ->
      Externs.called ctx callee.span ~whole;
      let t = Ctx.name ctx callee.span in
      Env.record ctx.env callee.span callee.id t;
      t
  (* [cmath.abs(n)]: a C function another module's `pub extern` block declares (D0109). *)
  | E_field { field; optional = false; _ } when Externs.is_one ctx.env field.span ->
      Externs.called ctx field.span ~whole;
      let t = Ctx.name ctx field.span in
      Env.record ctx.env callee.span callee.id t;
      t
  | E_literal _ | E_string _ | E_name _ | E_constructor _ | E_self | E_todo | E_unit | E_paren _
  | E_tuple _ | E_list _ | E_map _ | E_record _ | E_block _ | E_if _ | E_match _
  | E_binary_literal _ | E_spawn _ | E_unsafe _ | E_call _ | E_index _ | E_field _ | E_try _
  | E_unary _ | E_message _ | E_within _ | E_binary _ | E_error ->
      Ctx.infer ctx callee

(* [T.name(args)], for a protocol's function without [self] (D0153). *)
and call_on_type (ctx : Ctx.t) ?expected ~callee ~target ~field t supplied labelled =
  match Methods.find_on_type ctx ~target ~field t (Some labelled) with
  | None ->
      List.iter (supply ctx Ty.Error) supplied;
      Ty.Error
  | Some ft ->
      Env.record ctx.env callee.span callee.id ft;
      apply ctx ?expected ~callee ft supplied

(* [x.name(args)] passes [x] as the method's [self]; [x?.name(args)] does when [x] holds a
   value, and gives [None] when it does not. The receiver's type is unified first, so a
   block argument learns its parameters' types from it. *)
and method_call (ctx : Ctx.t) ?expected ?whole ~callee ~target ~field ~optional supplied labelled =
  let t = Ctx.infer ctx target in
  let receiver, wrap = if optional then Options.through ctx target field t else (t, Fun.id) in
  match Messages.referent ctx receiver with
  | Some referent ->
      wrap (message_call ctx ~op:None ~callee ~target ~field referent supplied labelled)
  | None ->
      method_on ctx ?expected ?whole ~callee ~target ~field ~optional ~wrap receiver supplied
        labelled

and method_on (ctx : Ctx.t) ?expected ?whole ~callee ~target ~field ~optional ~wrap receiver
    supplied labelled =
  match Methods.find ctx ~target ~field ~optional receiver labelled with
  | None ->
      List.iter (supply ctx Ty.Error) supplied;
      Ty.Error
  | Some ft -> (
      Env.record ctx.env callee.span callee.id ft;
      match Ty.repr ft with
      | Fn (self :: params, result) when List.length params = List.length supplied ->
          Errors.expect ctx target.span ~expected:self ~found:receiver;
          (match Hashtbl.find_opt ctx.env.methods (field.span.file, field.span.start) with
          | Some (Function d) when Externs.is_read ctx.env d ->
              Externs.read ctx ~field ~whole result
          | Some (Function _ | Protocol_method _) | None -> ());
          if not optional then expect_result ctx ~expected result;
          List.iter2 (supply ctx) params supplied;
          wrap result
      | Fn _ | Con _ | Tuple _ | Var _ | Param _ | Error ->
          Ice.fail "Calls.method_call: a method chosen by its labels takes other arguments")

(* A message to the actor or protocol a `Ref` refers to (D0041); [Error] when the `Ref`'s
   argument is neither. *)
and message_call (ctx : Ctx.t) ?message ~op ~callee ~(target : expr) ~field referent supplied
    labelled =
  match Result.map (fun d -> (d, Messages.find ctx d field labelled)) referent with
  | Ok (_, Some h) when List.length h.params = List.length supplied ->
      Env.record ctx.env callee.span callee.id (Ty.Fn (h.params, h.result));
      Hashtbl.replace ctx.env.sends (field.span.file, field.span.start) h;
      (* The message under `send`, `try` or `async` has the plain send's type. *)
      Option.iter (fun (m : expr) -> Env.record ctx.env m.span m.id h.result) message;
      List.iter2 (supply ctx) h.params supplied;
      Messages.result ctx ~op h
  | Ok (_, Some _) ->
      Ice.fail "Calls.message_call: a handler chosen by its labels takes other arguments"
  | Ok (_, None) ->
      List.iter (supply ctx Ty.Error) supplied;
      Ty.Error
  | Error t ->
      Messages.no_actor ctx ~target:target.span field t;
      List.iter (supply ctx Ty.Error) supplied;
      Ty.Error

(** [send r.m(...)], [try r.m(...)] or [async r.m(...)], written at [span] (D0041). *)
and message (ctx : Ctx.t) ~(op : message_op) ~(span : Span.t) (operand : expr) =
  let call, limit = limited operand in
  let t = sent ctx ~op ~span call in
  Option.iter
    (fun (limit : expr) ->
      Option.iter
        (fun (_, t) -> Env.record ctx.env operand.span operand.id t)
        (Hashtbl.find_opt ctx.env.nodes (call.span.file, call.id));
      match op with
      | Send ->
          Messages.nothing_waits ctx ~call ~limit;
          check_limit ctx limit
      | Try_call | Async -> check_limit ctx limit)
    limit;
  t

(* [call within limit], where [t] is what [call] gives. Only a message to an actor can take too
   long (D0152). *)
and within (ctx : Ctx.t) (call : expr) (limit : expr) t =
  if not (Messages.is_sent ctx call || Known.has_error (Ctx.known ctx) t) then
    Messages.not_limited ctx ~call ~limit;
  check_limit ctx limit;
  t

and check_limit (ctx : Ctx.t) (limit : expr) =
  Ctx.check ctx limit (Known.con (Ctx.known ctx).duration)

and sent (ctx : Ctx.t) ~op ~span (operand : expr) =
  match operand.expr with
  | E_call
      {
        callee = { expr = E_field { target; field; optional = false }; _ } as callee;
        args;
        trailing;
      }
    when Option.is_none (Env.def_at ctx.env field.span) && Option.is_none (Methods.owner ctx field)
    -> (
      let args = Option.value args ~default:[] in
      let supplied =
        List.map (fun (a : arg) -> Arg a.value) args
        @ match trailing with Some b -> [ Trailing b ] | None -> []
      in
      let labelled =
        Mori_resolve.Labels.supplied ~piped:false args ~trailing:(Option.is_some trailing)
      in
      let t = Ctx.infer ctx target in
      match Messages.referent ctx t with
      | Some referent ->
          message_call ctx ~message:operand ~op:(Some op) ~callee ~target ~field referent supplied
            labelled
      | None ->
          Messages.not_a_message ctx ~op ~span ~operand;
          ignore
            (method_on ctx ~callee ~target ~field ~optional:false ~wrap:Fun.id t supplied labelled);
          Ty.Error)
  | E_literal _ | E_string _ | E_name _ | E_constructor _ | E_self | E_todo | E_unit | E_paren _
  | E_tuple _ | E_list _ | E_map _ | E_record _ | E_block _ | E_if _ | E_match _
  | E_binary_literal _ | E_spawn _ | E_unsafe _ | E_call _ | E_index _ | E_field _ | E_try _
  | E_unary _ | E_message _ | E_within _ | E_binary _ | E_error ->
      Messages.not_a_message ctx ~op ~span ~operand;
      ignore (Ctx.infer ctx operand);
      Ty.Error

(* Arguments meet parameters in order: the resolver has matched their labels (D0007). *)
and apply (ctx : Ctx.t) ?expected ~(callee : expr) ft supplied =
  let given = List.length supplied in
  match Ty.repr ft with
  | Fn (params, result) when List.length params = given ->
      expect_result ctx ~expected result;
      List.iter2 (supply ctx) params supplied;
      result
  | Var _ when not (Errors.is_literal ft) -> (
      let params = List.map (fun _ -> Ctx.fresh ctx) supplied and result = Ctx.fresh ctx in
      match Unify.unify (Ctx.known ctx) ft (Ty.Fn (params, result)) with
      | Ok () ->
          List.iter2 (supply ctx) params supplied;
          result
      | Error failure ->
          Errors.mismatch ctx callee.span ~expected:(Ty.Fn (params, result)) ~found:ft failure;
          List.iter (supply ctx Ty.Error) supplied;
          Ty.Error)
  | Error ->
      List.iter (supply ctx Ty.Error) supplied;
      Ty.Error
  | Fn (params, _) ->
      let n = List.length params in
      Ctx.report ctx
        (Diagnostic.error Codes.call_type callee.span
           (Printf.sprintf "this function takes %d argument%s, but %d %s given" n
              (if n = 1 then "" else "s")
              given
              (if given = 1 then "is" else "are"))
           ~label:(Printf.sprintf "its type is %s" (Ctx.quoted ctx ft)));
      (* What the callee's type leaves open stays open no longer, so the mistake is reported
         once. *)
      Unify.poison ft;
      List.iter (supply ctx Ty.Error) supplied;
      Ty.Error
  | Con _ | Tuple _ | Param _ | Var _ ->
      Ctx.report ctx
        (Diagnostic.error Codes.call_type callee.span
           (Printf.sprintf "%s is not a function" (Ctx.quoted ctx ft))
           ~label:"called here");
      List.iter (supply ctx Ty.Error) supplied;
      Ty.Error

and supply ctx param = function
  | Piped (t, span) -> Errors.expect ctx span ~expected:param ~found:t
  | Arg e -> Ctx.check ctx e param
  | Trailing b ->
      let t = Ctx.block ctx b ~expected:(Some param) in
      Errors.expect ctx b.span ~expected:param ~found:t ~notes:(Errors.block_notes b param)

(** {1 Indexes, type arguments and fields} *)

(* [e[...]] applies types to a generic function, or indexes a list or map (D0005). *)
and index (ctx : Ctx.t) (e : expr) target args =
  let k = Ctx.known ctx in
  if Hashtbl.mem ctx.env.prog.type_apps (e.span.file, e.id) then type_apply ctx target args
  else
    let t = Ctx.infer ctx target in
    match (Ty.repr t, args) with
    | Con (d, [ element ]), [ a ] when Known.is d k.list ->
        Ctx.check ctx a.value (Ctx.int ctx);
        element
    | Con (d, [ key; value ]), [ a ] when Known.is d k.map ->
        Ctx.check ctx a.value key;
        value
    | (Con _ | Tuple _ | Fn _ | Var _ | Param _ | Error), _ ->
        List.iter (fun (a : arg) -> ignore (Ctx.infer ctx a.value)) args;
        Indexes.unfit ctx ~target:target.span
          ~brackets:{ e.span with start = target.span.stop }
          t ~given:(List.length args);
        Ty.Error

and type_apply (ctx : Ctx.t) target args =
  let types = List.map (fun (a : arg) -> Annot.of_expr ctx.env a.value) args in
  let def =
    match target.expr with
    | E_name _ -> Env.def_at ctx.env target.span
    | E_field { field; _ } -> Env.def_at ctx.env field.span
    | E_literal _ | E_string _ | E_constructor _ | E_self | E_todo | E_unit | E_paren _ | E_tuple _
    | E_list _ | E_map _ | E_record _ | E_block _ | E_if _ | E_match _ | E_binary_literal _
    | E_spawn _ | E_unsafe _ | E_call _ | E_index _ | E_try _ | E_unary _ | E_message _ | E_within _
    | E_binary _ | E_error ->
        None
  in
  let scheme (d : Def.t) = Option.map (fun s -> (d, s)) (Hashtbl.find_opt ctx.env.values d.id) in
  match Option.bind def scheme with
  | Some (d, s) when List.length s.quantified = List.length types ->
      let given = List.combine s.quantified types in
      Solve.bounds ctx ~span:target.span ~name:d.name given;
      let t = Ty.subst (List.map (fun ((p : Ty.param), t) -> (p.pid, t)) given) s.body in
      Env.record ctx.env target.span target.id t;
      t
  | Some (d, s) ->
      Annot.wrong_arity ctx.env d target.span ~expected:(List.length s.quantified)
        ~given:(List.length types);
      Ty.subst (List.map (fun (p : Ty.param) -> (p.pid, Ty.Error)) s.quantified) s.body
  | None ->
      ignore (Ctx.infer ctx target);
      Ty.Error

(** {1 Pipes} *)

(* [x |> f] is [f(x)], and [x |> f(y)] is [f(x, y)] (D0025). *)
and pipe (ctx : Ctx.t) left right = piped_into ctx (Ctx.infer ctx left) left right

(* [left |> right], where [left] has the type [piped]. *)
and piped_into (ctx : Ctx.t) piped (left : expr) (right : expr) =
  match right.expr with
  | E_call { callee; args; trailing } ->
      let t =
        call ctx ~piped:(Some (piped, left.span)) callee (Option.value args ~default:[]) trailing
      in
      Env.record ctx.env right.span right.id t;
      t
  | E_within { call; limit } ->
      let t = within ctx call limit (piped_into ctx piped left call) in
      Env.record ctx.env right.span right.id t;
      t
  | E_block _ ->
      let result = Ctx.fresh ctx in
      Ctx.check ctx right (Ty.Fn ([ piped ], result));
      result
  | E_literal _ | E_string _ | E_name _ | E_constructor _ | E_self | E_todo | E_unit | E_paren _
  | E_tuple _ | E_list _ | E_map _ | E_record _ | E_if _ | E_match _ | E_binary_literal _
  | E_spawn _ | E_unsafe _ | E_index _ | E_field _ | E_try _ | E_unary _ | E_message _ | E_binary _
  | E_error ->
      apply ctx ~callee:right (callee_type ctx right) [ Piped (piped, left.span) ]
