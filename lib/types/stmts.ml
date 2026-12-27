(* Bodies, statements and the branches of `if` and `match`. A body's value is its last
   expression, unless nothing uses it (D0062); a jump fits any type (D0015). Expressions
   are checked through [Ctx.infer] and [Ctx.check], which the expression checker provides. *)

open Mori_diag
open Mori_syntax
open Ast
open Ctx

let body_note = "a body's value is its last expression"

(** {1 Bodies and statements} *)

(* The expression [s] ends with, which a line that starts with an operator may have been meant to
   continue. *)
let ends_with (s : stmt) =
  match s.stmt with
  | S_let { value; else_ = None; _ }
  | S_var { value; _ }
  | S_assign { value; _ }
  | S_jump { jump = { jump = J_return (Some value) | J_finish (Some value); _ }; guard = None } ->
      Some value
  | S_expr { expr = E_if _ | E_match _; _ } -> None
  | S_expr e -> Some e
  | S_let { else_ = Some _; _ } | S_for _ | S_jump _ | S_assert _ | S_forall _ | S_error -> None

(* Whether evaluating [e] can only give a value: what is at its top does nothing else, though its
   operands may (D0165). *)
let rec only_a_value (e : expr) =
  match e.expr with
  | E_literal _ | E_string _ | E_name _ | E_constructor _ | E_self | E_tuple _ | E_list _ | E_map _
  | E_record _ | E_block _ | E_binary_literal _ | E_index _ | E_field _ | E_unary _ ->
      true
  | E_paren e -> only_a_value e
  | E_binary { op = And | Or | Coalesce; right; _ } -> only_a_value right
  | E_binary { op = Pipe; _ } -> false
  | E_binary
      {
        op =
          ( Add | Sub | Mul | Div | Rem | Pow | Eq | Not_eq | Lt | Le | Gt | Ge | Matches
          | Range_excl | Range_incl );
        _;
      } ->
      true
  | E_unit | E_todo | E_if _ | E_match _ | E_spawn _ | E_unsafe _ | E_call _ | E_try _ | E_message _
  | E_within _ | E_error ->
      false

(* What [e] starts with, when that could have continued the line before: `-`, with where the
   operand after it starts, or an opening `[` or `(`. *)
let rec opening (e : expr) =
  match e.expr with
  | E_unary { op = Neg; operand } -> Some (`Minus operand.span.start)
  | E_list _ -> Some (`Other "[")
  | E_paren _ | E_tuple _ -> Some (`Other "(")
  | E_binary { left; _ } -> opening left
  | E_index { target; _ } | E_field { target; _ } -> opening target
  | E_literal _ | E_string _ | E_name _ | E_constructor _ | E_self | E_todo | E_unit | E_map _
  | E_record _ | E_block _ | E_if _ | E_match _ | E_binary_literal _ | E_spawn _ | E_unsafe _
  | E_call _ | E_try _ | E_message _ | E_within _ | E_error
  | E_unary { op = Not; _ } ->
      None

(* A newline ends a statement, whatever the next line starts with (D0001). When [next] starts with
   something that could have continued [line], what that is, and for `-` the fix that joins them, which calls [line] what [named] says. *)
let continued ~(line : expr) ~named (next : expr) =
  match opening next with
  | None -> None
  | Some (`Other first) -> Some (first, [])
  | Some (`Minus operand) ->
      let edits =
        [
          Diagnostic.replace (Span.point ~file:line.span.file line.span.stop) " -";
          Diagnostic.replace
            (Span.make ~file:next.span.file ~start:next.span.start ~stop:operand)
            "";
        ]
      in
      Some
        ("-", [ Diagnostic.fix (Printf.sprintf "continue %s, with the `-` at its end" named) edits ])

(* [continued] for the end of the statement [before]. *)
let continued_from before next =
  Option.bind (ends_with before) (fun line -> continued ~line ~named:"the line before" next)

let starts_anew first where =
  Printf.sprintf "a newline ends a statement, so `%s` starts a new one %s" first where

(* The keyword of the jump that [before] always makes, unless the jump is an error where it is. *)
let always_jumps ctx (before : stmt) =
  match before.stmt with
  | S_jump { jump = j; guard = None } -> (
      match j.jump with
      | J_return _ -> if Option.is_some ctx.result then Some "return" else None
      | J_finish _ -> if Option.is_some ctx.result && ctx.in_handler then Some "finish" else None
      | J_break -> if ctx.in_loop then Some "break" else None
      | J_continue -> if ctx.in_loop then Some "continue" else None
      | J_panic _ -> Some "panic")
  | S_jump { guard = Some _; _ }
  | S_let _ | S_var _ | S_assign _ | S_for _ | S_assert _ | S_forall _ | S_expr _ | S_error ->
      None

(* Warns about [s] when the statement [before] it always leaves (D0171). Only the first statement
   after a jump is reported, since the same mistake explains the rest. *)
let never_runs ?before ctx (s : stmt) =
  match Option.bind before (fun b -> Option.map (fun jump -> (b, jump)) (always_jumps ctx b)) with
  | None -> ()
  | Some ((before : stmt), keyword) ->
      let notes, fixes =
        match s.stmt with
        | S_expr e -> (
            match continued_from before e with
            | Some (first, fixes) -> ([ starts_anew first "here" ], fixes)
            | None -> ([], []))
        | S_let _ | S_var _ | S_assign _ | S_for _ | S_jump _ | S_assert _ | S_forall _ | S_error ->
            ([], [])
      in
      Ctx.report ctx
        (Diagnostic.warning Codes.never_runs s.span
           (Printf.sprintf "this never runs, since `%s` comes before it" keyword)
           ~label:"never reached" ~notes ~fixes)

let rec body ctx (b : body) expect = stmts ctx b.stmts ~span:b.span expect

(* [before] is the statement before these. *)
and stmts ?before ctx (ss : stmt list) ~span expect =
  match ss with
  | [] -> no_value ctx span expect
  | [ last ] -> last_stmt ?before ctx last expect
  | [ s; ({ stmt = S_expr value; _ } as last) ]
    when match expect with Check _ | Infer -> true | Discard -> false ->
      stmt ?before ~value ctx s;
      last_stmt ~before:s ctx last expect
  | s :: rest ->
      stmt ?before ctx s;
      stmts ~before:s ctx rest ~span expect

(* A body that ends without a value has the value [()]. *)
and no_value ctx span expect =
  match expect with
  | Check t ->
      Errors.expect ctx span ~expected:t ~found:Ty.unit ~notes:[ body_note ];
      t
  | Infer | Discard -> Ty.unit

(* [ends_script] says that [s] is a script's last statement, after which the script ends
   anyway, so a `return` there can simply go. *)
and last_stmt ?before ?(ends_script = false) ctx (s : stmt) expect =
  never_runs ?before ctx s;
  match (s.stmt, expect) with
  | S_expr e, Discard ->
      discard ?before ctx e ~statement:true;
      Ty.unit
  | S_expr e, Check t ->
      Ctx.check ctx e t;
      t
  | S_expr e, Infer -> Ctx.infer ctx e
  | S_jump { jump = j; guard = None }, _ -> (
      (* A body that ends in a jump never ends normally, so it fits any type (D0015). *)
      jump ctx j ~ends_script;
      match expect with Check t -> t | Infer -> Ctx.fresh ctx | Discard -> Ty.unit)
  | (S_let _ | S_var _ | S_assign _ | S_for _ | S_jump _ | S_assert _ | S_forall _ | S_error), _ ->
      stmt ctx s;
      no_value ctx s.span expect

(* An expression whose value nothing uses. An `if` or `match` here may have branches of
   different types, each of whose values goes unused in turn. [statement] says whether [e]
   is a statement of its own, rather than a `match` arm's expression, [before] is the one before it,
   and [value] is the next, when that is the body's value. *)
and discard ?before ?value ?(statement = false) ctx (e : expr) =
  match e.expr with
  | E_if i -> Env.record ctx.env e.span e.id (if_ ctx e.span i Discard)
  | E_match { scrutinee; arms } ->
      Env.record ctx.env e.span e.id (match_ ctx scrutinee arms Discard)
  | E_literal _ | E_string _ | E_name _ | E_constructor _ | E_self | E_todo | E_unit | E_paren _
  | E_tuple _ | E_list _ | E_map _ | E_record _ | E_block _ | E_binary_literal _ | E_spawn _
  | E_unsafe _ | E_call _ | E_index _ | E_field _ | E_try _ | E_unary _ | E_message _ | E_within _
  | E_binary _ | E_error ->
      let t = Ctx.infer ctx e in
      let result = ctx.result in
      Env.later ctx.env (fun () -> unused ?before ?value ctx e t ~result ~statement)

(* A [Result] that nothing uses hides its [Err] (D0078). The fixes propagate the error with
   `?` when the function returns the same kind of error, and drop it on purpose with
   `let _ =`, which only a statement can take. *)
and unused ?before ?value ctx (e : expr) t ~result ~statement =
  let k = Ctx.known ctx in
  let error_of t =
    match Ty.repr t with
    | Con (d, [ _; error ]) when Known.is d k.result -> Some error
    | Con _ | Tuple _ | Fn _ | Var _ | Param _ | Error -> None
  in
  match error_of t with
  | None -> if only_a_value e then does_nothing ?before ?value ctx e t
  | Some error ->
      let at offset = Span.make ~file:e.span.file ~start:offset ~stop:offset in
      let propagate =
        match Option.bind result error_of with
        | Some outer when Solve.compatible outer error ->
            [
              Diagnostic.fix "propagate the error with `?`"
                (* `?` binds tighter than `try` and `within`, so those need parentheses. *)
                (if Mori_syntax.Parse_expr.binds_loosely e then
                   [
                     Diagnostic.replace (at e.span.start) "(";
                     Diagnostic.replace (at e.span.stop) ")?";
                   ]
                 else [ Diagnostic.replace (at e.span.stop) "?" ]);
            ]
        | Some _ | None -> []
      in
      let drop =
        if statement then
          [
            Diagnostic.fix "drop it on purpose" [ Diagnostic.replace (at e.span.start) "let _ = " ];
          ]
        else []
      in
      Ctx.report ctx
        (Diagnostic.warning Codes.unused_result e.span
           (Printf.sprintf "this %s is never used, so an `Err` would go unnoticed"
              (Ctx.quoted ctx t))
           ~label:"its value is dropped"
           ~notes:
             [ "handle it with `?`, `match` or `if let`, or drop it with `let _ = ...` (D0078)" ]
           ~fixes:(propagate @ drop))

(* [e], which can only give a value, is a statement (D0165). It may have been meant to continue the
   line before, or to be continued by the next, whose value the body gives (D0171). *)
and does_nothing ?before ?value ctx (e : expr) t =
  let after = Option.bind value (continued ~line:e ~named:"this line") in
  let notes, fixes =
    match (Option.bind before (fun before -> continued_from before e), after) with
    | Some (first, fixes), _ -> ([ starts_anew first "here" ], fixes)
    | None, Some (first, fixes) -> ([ starts_anew first "after this" ], fixes)
    | None, None -> ([ "use the value or remove it, or drop it on purpose with `let _ = ...`" ], [])
  in
  match Ty.repr t with
  | Error -> ()
  | t when Ty.is_unit t -> ()
  (* One that is never reached already has a warning. *)
  | _ when Option.is_some (Option.bind before (always_jumps ctx)) -> ()
  | Con _ | Tuple _ | Fn _ | Var _ | Param _ ->
      Ctx.report ctx
        (Diagnostic.warning Codes.unused_value e.span
           "this does nothing, since its value is never used" ~label:"only gives a value" ~notes
           ~fixes)

and stmt ?before ?value ctx (s : stmt) =
  never_runs ?before ctx s;
  match s.stmt with
  | S_let { pattern; annot; value; else_ } -> let_ ctx pattern annot value else_
  | S_var { pattern; annot; value } ->
      let t = annotated ctx annot value in
      Pat.pattern ctx pattern t;
      Env.later ctx.env (fun () -> Coverage.refutable ctx Var_site pattern t)
  | S_assign { place; op; value } ->
      Assign.check ctx place op value ~infer:Ctx.infer ~check:Ctx.check
  | S_for { pattern; iterable; body = b; comptime = _ } ->
      let element = element ctx iterable.span (Ctx.infer ctx iterable) in
      Pat.pattern ctx pattern element;
      Env.later ctx.env (fun () -> Coverage.refutable ctx For_site pattern element);
      ignore (body { ctx with in_loop = true } b Discard)
  | S_jump { jump = j; guard } ->
      Option.iter (fun g -> Ctx.check ctx g (bool ctx)) guard;
      jump ctx j
  | S_assert e -> Ctx.check ctx e (bool ctx)
  | S_forall { bindings; body = b } ->
      List.iter (forall_binding ctx) bindings;
      ignore (body ctx b Discard)
  | S_expr e -> discard ?before ?value ctx e ~statement:true
  | S_error -> ()

and annotated ctx annot value =
  match annot with
  | Some a ->
      let t = Annot.type_expr ctx.env a in
      Ctx.check ctx value t;
      t
  | None -> Ctx.infer ctx value

(* A `let` of one name is generalized, so a block bound to a name can be used at several
   types. *)
and let_ ctx pattern annot value else_ =
  match (pattern.pat, else_) with
  | P_bind _, None ->
      let t = annotated (Ctx.deeper ctx) annot value in
      let scheme = Env.generalize ctx.env ~level:ctx.level t in
      Pat.pattern ctx pattern t ~bind:(fun d _ ->
          Hashtbl.replace ctx.env.values d.id scheme;
          if Errors.is_stream ctx t then Hashtbl.replace ctx.env.streams d.id value.span)
  | (P_bind _ | P_wildcard | P_literal _ | P_constructor _ | P_tuple _ | P_binary _ | P_error), _
    -> (
      let t = annotated ctx annot value in
      Pat.pattern ctx pattern t;
      match else_ with
      | Some b -> else_body ctx b
      | None -> Env.later ctx.env (fun () -> Coverage.refutable ctx (Let_site { value }) pattern t))

(* The `else` of `let ... else` must leave the block it is in (grammar §5). *)
and else_body ctx (b : body) =
  ignore (body ctx b Discard);
  let leaves =
    match List.rev b.stmts with
    | { stmt = S_jump { guard = None; _ }; _ } :: _ -> true
    | _ :: _ | [] -> false
  in
  if not leaves then
    let closing = Span.make ~file:b.span.file ~start:(b.span.stop - 1) ~stop:b.span.stop in
    Ctx.report ctx
      (Diagnostic.error Codes.else_falls_through closing
         "the `else` of `let ... else` must leave the block"
         ~label:"the `else` can reach its end here"
         ~notes:
           [
             "end it with `return`, `finish`, `break`, `continue` or `panic`, since the pattern's \
              names would be unbound after it";
           ])

(* What a `for` binds each time round: a list's elements, a stream's values (D0169), or a range's
   `Int`s (D0032). [`forall x in xs`] draws from a list or a range, but not from a stream, which
   gives each value once. *)
and element ctx ?(drawn = false) span t =
  let k = Ctx.known ctx in
  match Ty.repr t with
  | Con (d, [ element ]) when Known.is d k.stream && not drawn -> element
  | Con (d, [ element ]) when Known.is d k.list -> element
  | Con (d, []) when Known.is d k.range -> int ctx
  | Var _ when not (Errors.is_literal t) ->
      let element = Ctx.fresh ctx in
      Errors.expect ctx span ~expected:(Known.list k element) ~found:t;
      element
  | Error -> Ty.Error
  | Con _ | Tuple _ | Fn _ | Param _ | Var _ ->
      let message, label, note =
        if drawn then
          ( Printf.sprintf "`forall` cannot draw from %s" (Ctx.quoted ctx t),
            "expected a `List` or a `Range`",
            "`forall x in xs` draws a list's elements or a range's integers (D0039)" )
        else
          ( Printf.sprintf "`for` cannot iterate %s" (Ctx.quoted ctx t),
            "expected a `List`, a `Range` or a `Stream`",
            "`for` iterates a list's elements, a range's integers or a stream's values (D0020, \
             D0032, D0169)" )
      in
      let fixes = Errors.to_list_fix ctx span ~found:t in
      Ctx.report ctx
        (Diagnostic.error Codes.mismatched_types span message ~label ~notes:[ note ] ~fixes);
      Ty.Error

and forall_binding ctx = function
  | Forall_type { name; annot } ->
      let t = Annot.type_expr ctx.env annot in
      if not (drawable ctx t) then
        Ctx.report ctx
          (Diagnostic.error Codes.forall_type annot.span
             (Printf.sprintf "`forall` cannot draw values of `%s`" (Ctx.show ctx t))
             ~label:"no generator for this type"
             ~notes:
               [
                 "`forall` draws `Int`, `Float`, `String` and `Bool`, and lists, options and \
                  tuples of them (D0039)";
                 "to test other values, draw from a list of them: `x in [a, b, c]`";
               ]);
      Pat.bind_name ctx ~bind:(Pat.mono ctx) name.span t
  | Forall_in { name; values } ->
      let t = element ctx ~drawn:true values.span (Ctx.infer ctx values) in
      Pat.bind_name ctx ~bind:(Pat.mono ctx) name.span t

(* Whether `forall` can generate values of [t] (D0039). *)
and drawable ctx t =
  let k = Ctx.known ctx in
  match Ty.repr t with
  | Con (d, []) -> List.exists (Known.is d) [ k.int; k.float; k.string; k.bool ]
  | Con (d, [ inner ]) -> (Known.is d k.list || Known.is d k.option) && drawable ctx inner
  | Con (_, _) -> false
  | Tuple ts -> ts <> [] && List.for_all (drawable ctx) ts
  | Error -> true
  | Fn _ | Var _ | Param _ -> false

and jump ?(ends_script = false) ctx (j : jump) =
  let gives r = function
    | Some e -> Ctx.check ctx e r
    | None -> Errors.expect ctx j.span ~expected:r ~found:Ty.unit
  and value_alone = Option.iter (fun e -> ignore (Ctx.infer ctx e)) in
  match j.jump with
  | J_return value -> (
      match ctx.result with
      | Some r -> gives r value
      | None ->
          value_alone value;
          return_outside ctx j value ~ends_script)
  | J_finish value -> (
      match ctx.result with
      | Some r when ctx.in_handler -> gives r value
      | Some _ | None ->
          value_alone value;
          Ctx.report ctx
            (Diagnostic.error Codes.finish_outside j.span "`finish` is not in a handler's own body"
               ~notes:
                 [
                   "`finish` replies to the message being handled and ends the actor, so only the \
                    handler can do it, and not a block or a private function (D0168)";
                 ]))
  | J_break | J_continue ->
      if not ctx.in_loop then
        let keyword =
          match j.jump with
          | J_break -> "break"
          | J_continue -> "continue"
          | J_return _ | J_finish _ | J_panic _ -> Ice.fail "only break and continue need a loop"
        in
        Ctx.report ctx
          (Diagnostic.error Codes.jump_outside_loop j.span
             (Printf.sprintf "`%s` is not inside a `for`" keyword)
             ~notes:
               [
                 "`break` and `continue` belong to the nearest `for` in the same function or \
                  block, and cannot leave a block (D0036)";
               ])
  | J_panic e -> Ctx.check ctx e (string ctx)

(* A `return` in a script's or a test's statements, or in a constant's value, which no function or block
   encloses, so it has nothing to return from (D0088). *)
and return_outside ctx (j : jump) value ~ends_script =
  let plugin = Option.is_some ctx.env.returns in
  let fixes =
    match (ends_script, value) with
    | false, _ -> []
    | true, Some (e : expr) ->
        [
          Diagnostic.fix "remove `return`, so the value ends the script"
            [
              Diagnostic.replace
                (Span.make ~file:j.span.file ~start:j.span.start ~stop:e.span.start)
                "";
            ];
        ]
    | true, None ->
        [
          Diagnostic.fix "remove `return`, since the script ends here"
            [ Diagnostic.replace j.span "" ];
        ]
  in
  Ctx.report ctx
    (Diagnostic.error Codes.return_outside j.span "`return` is not inside a function or block"
       ~notes:
         [
           "`return` leaves the nearest function or block, and a script's statements and a test's \
            are in neither (D0088)";
           (if plugin then "a plugin's value is its last expression"
            else "a script and a test each end after their last statement");
         ]
       ~fixes)

(** {1 Branches} *)

and if_ ctx span (i : if_expr) expect =
  (match i.condition with
  | Cond c -> Ctx.check ctx c (bool ctx)
  | Cond_let { pattern; value } -> Pat.pattern ctx pattern (Ctx.infer ctx value));
  match (i.else_, expect) with
  | None, _ ->
      ignore (body ctx i.then_ Discard);
      (match expect with
      | Check t ->
          Errors.expect ctx span ~expected:t ~found:Ty.unit
            ~notes:[ "an `if` without `else` has no value" ]
      | Infer | Discard -> ());
      Ty.unit
  | Some else_, Discard ->
      ignore (body ctx i.then_ Discard);
      else_branch ctx else_ Discard;
      Ty.unit
  | Some else_, Check t ->
      ignore (body ctx i.then_ (Ctx.Check t));
      else_branch ctx else_ (Ctx.Check t);
      t
  | Some else_, Infer ->
      let t = body ctx i.then_ Infer in
      else_branch ctx else_ (Ctx.Check t);
      t

and else_branch ctx else_ expect =
  match (else_, expect) with
  | Else b, _ -> ignore (body ctx b expect)
  | Else_if e, Discard -> discard ctx e
  | Else_if e, Check t -> Ctx.check ctx e t
  | Else_if e, Infer -> ignore (Ctx.infer ctx e)

and match_ ctx scrutinee arms expect =
  let s = Ctx.infer ctx scrutinee in
  let result = match expect with Check t -> t | Infer -> Ctx.fresh ctx | Discard -> Ty.unit in
  let arm_expect = match expect with Discard -> Discard | Check _ | Infer -> Check result in
  List.iter
    (fun (a : arm) ->
      Pat.pattern ctx a.pattern s;
      match (a.result, arm_expect) with
      | Arm_body b, _ -> ignore (body ctx b arm_expect)
      | Arm_jump j, _ -> jump ctx j
      | Arm_expr e, Discard -> discard ctx e
      | Arm_expr e, Check t -> Ctx.check ctx e t
      | Arm_expr e, Infer -> Ctx.check ctx e result)
    arms;
  Env.later ctx.env (fun () -> Coverage.match_ ctx ~span:scrutinee.span s arms);
  result
