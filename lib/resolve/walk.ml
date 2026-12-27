(* The walk over expressions and statements, binding each name to its
   definition. Scopes follow D0061: each body in braces is a scope, a pattern's names
   enclose the body it guards, and a binding is visible from where it is made to the end
   of its scope. Calls are bound by their labels (D0007), with the pipe's value and a
   trailing block filling the first and last parameters (D0025). What only types can
   decide, such as a method on a value, waits for M6. *)

open Mori_diag
open Mori_syntax
open Ast
module P = Program

(** {1 Expressions} *)

(** What an expression names, when a call can pick among functions by their labels. *)
type callee = Fns of { span : Span.t; defs : Def.t list } | Other

let fns span defs =
  if defs <> [] && List.for_all Def.callable defs then Fns { span; defs } else Other

let binding_of = function [ d ] -> P.One d | ds -> Overloads ds

(* The type a capitalized name means before a `.` or `[`, if it means one. *)
let type_in_scope (ctx : Ctx.t) (q : qualified) =
  match q.qualifier with
  | None -> Option.map snd (Scope.find_type ctx.scope q.name.text)
  | Some _ -> None

let rec expr ctx (e : expr) = value ctx (named ctx e)

(* What [callee] names, used as a value: nothing chooses among several functions then. *)
and value ctx = function
  | Fns { span; defs = _ :: _ :: _ as defs } -> Hints.overloaded_value ctx defs span
  | Fns _ | Other -> ()

(** Resolves [e], returning the functions it names for a call to choose among. *)
and named (ctx : Ctx.t) (e : expr) : callee =
  match e.expr with
  | E_name n -> (
      match Names.value_name ctx n e.span with
      | Some (One d) when Def.is_module d ->
          Hints.module_as_value ctx d e.span;
          Other
      | Some (One d) -> fns e.span [ d ]
      | Some (Overloads ds) -> fns e.span ds
      | None -> Other)
  | E_constructor q -> (
      match Names.constructor ctx q with Some d -> fns q.name.span [ d ] | None -> Other)
  | E_field { target; field; optional } -> field_access ctx target field ~optional
  | E_index { target; args } -> index ctx e target args
  | E_call { callee; args; trailing } ->
      call ctx ~piped:false callee args trailing;
      Other
  | E_binary { op = Pipe; left; right; _ } ->
      expr ctx left;
      pipe ctx right;
      Other
  | E_binary
      {
        op =
          ( Add | Sub | Mul | Div | Rem | Pow | Eq | Not_eq | Lt | Le | Gt | Ge | Matches | And | Or
          | Coalesce | Range_excl | Range_incl );
        left;
        right;
        _;
      } ->
      expr ctx left;
      expr ctx right;
      Other
  | E_literal lit ->
      literal ctx lit e.span;
      Other
  | E_string { parts; _ } ->
      List.iter (function Text _ -> () | Interpolation e -> expr ctx e) parts;
      Other
  | E_self ->
      (match Scope.find_value ctx.scope "self" with
      | Some (_, d :: _) -> P.use ctx.prog e.span (One d)
      | Some (_, []) | None -> Hints.self_outside ctx e.span);
      Other
  | E_todo ->
      (* The type checker reports which of these fit the hole, once it knows their types. *)
      Hashtbl.replace ctx.prog.holes (e.span.file, e.id) (Scope.locals ctx.scope);
      Other
  | E_unit | E_error -> Other
  | E_paren inner | E_try inner | E_unary { operand = inner; _ } | E_message { send = inner; _ } ->
      expr ctx inner;
      Other
  | E_tuple es | E_list es ->
      List.iter (expr ctx) es;
      Other
  | E_map entries ->
      List.iter
        (fun (entry : map_entry) ->
          expr ctx entry.key;
          expr ctx entry.value)
        entries;
      Other
  | E_record { type_name; base; fields } ->
      record ctx type_name base fields;
      Other
  | E_block b ->
      block ctx b;
      Other
  | E_if i ->
      if_ ctx i;
      Other
  | E_match { scrutinee; arms } ->
      expr ctx scrutinee;
      List.iter (arm ctx) arms;
      Other
  | E_binary_literal segments ->
      List.iter (fun (s : segment) -> expr ctx s.segment) segments;
      Other
  | E_spawn { actor; args } ->
      spawn ctx actor args;
      Other
  | E_within { call; limit } ->
      expr ctx call;
      expr ctx limit;
      Other
  | E_unsafe b ->
      body ctx b;
      Other

and literal ctx lit (span : Span.t) =
  match lit with
  | L_string _ -> Hints.string_braces ctx span
  | L_sigil { sigil; _ } -> Names.sigil ctx sigil span
  | L_int _ | L_float _ | L_decimal _ | L_duration _ | L_bool _ | L_raw_string _ | L_regex _ -> ()

(* [target.field]: a module's item, a function in a type's namespace, or a field or method
   of a value, which needs types (M6). *)
and field_access (ctx : Ctx.t) (target : expr) (field : name) ~optional : callee =
  let after what = if optional then Hints.optional_after ctx target.span field what in
  match target.expr with
  | E_name n when names_module ctx n -> (
      match Names.module_named ctx { text = n; span = target.span } with
      | None -> Other
      | Some m -> (
          after "a module";
          match Names.in_module ctx m field with
          | [] -> Other
          | defs ->
              P.use ctx.prog field.span (binding_of defs);
              fns field.span defs))
  | E_constructor q -> (
      match static_owner ctx q with
      | Some t ->
          after ("a " ^ Def.describe t);
          let defs = Names.static ctx t field in
          if defs <> [] then P.use ctx.prog field.span (binding_of defs);
          fns field.span defs
      | None ->
          expr ctx target;
          Other)
  | E_index { target = { expr = E_constructor q; _ }; args }
    when Option.is_some (type_in_scope ctx q) ->
      applied_type ctx target q args ~names:(fun t -> Names.has_static ctx t field);
      Other
  | E_literal _ | E_string _ | E_name _ | E_self | E_todo | E_unit | E_paren _ | E_tuple _
  | E_list _ | E_map _ | E_record _ | E_block _ | E_if _ | E_match _ | E_binary_literal _
  | E_spawn _ | E_unsafe _ | E_call _ | E_index _ | E_field _ | E_try _ | E_unary _ | E_message _
  | E_within _ | E_binary _ | E_error ->
      expr ctx target;
      Other

(* A lowercase name before `.` is a module unless a value of that name is in scope. *)
and names_module (ctx : Ctx.t) n =
  match Scope.find_value ctx.scope n with
  | Some (_, d :: _) -> Def.is_module d
  | Some (_, []) | None -> not (List.mem n [ "it"; "self" ])

(* The type whose namespace [q.name] reaches into, recording the use. A name that is a
   constructor and not a type is a value, whose methods wait for types. *)
and static_owner (ctx : Ctx.t) (q : qualified) =
  match (Hashtbl.find_opt ctx.prog.pinned (q.name.span.file, q.name.span.start), q.qualifier) with
  (* In a derive's copy, the type that asked for it (D0034). *)
  | Some t, _ ->
      P.use ctx.prog q.name.span (One t);
      Some t
  | None, None -> (
      match Scope.find_type ctx.scope q.name.text with
      | Some (_, t) ->
          P.use ctx.prog q.name.span (One t);
          Some t
      | None -> None)
  | None, Some qualifier -> (
      match Names.module_named ctx qualifier with
      | None -> None
      | Some m -> (
          match List.filter Names.is_type (P.defined_in m q.name.text) with
          | _ :: _ -> Names.type_name ctx q
          | [] -> None))

(* [e], which is [q[args]] for a type [q], where a value goes. [names] says whether [q] alone would
   name something there. *)
and applied_type (ctx : Ctx.t) (e : expr) (q : qualified) (args : arg list) ~names =
  Hashtbl.replace ctx.prog.type_apps (e.span.file, e.id) ();
  let t = Names.type_name ctx q in
  List.iter (fun (a : arg) -> Annot.of_expr ctx a.value) args;
  Option.iter (fun t -> Hints.applied_type ctx t ~name:q.name.span ~whole:e.span ~bare:(names t)) t

(* [target[args]] applies types when [target] is a type or a generic function, and indexes
   otherwise (D0005). *)
and index (ctx : Ctx.t) (e : expr) (target : expr) (args : arg list) : callee =
  let apply () =
    Hashtbl.replace ctx.prog.type_apps (e.span.file, e.id) ();
    List.iter (fun (a : arg) -> Annot.of_expr ctx a.value) args
  in
  match target.expr with
  | E_constructor q when Option.is_some (type_in_scope ctx q) ->
      applied_type ctx e q args ~names:(fun t -> Names.has_constructor ctx t);
      Other
  | E_literal _ | E_string _ | E_name _ | E_constructor _ | E_self | E_todo | E_unit | E_paren _
  | E_tuple _ | E_list _ | E_map _ | E_record _ | E_block _ | E_if _ | E_match _
  | E_binary_literal _ | E_spawn _ | E_unsafe _ | E_call _ | E_index _ | E_field _ | E_try _
  | E_unary _ | E_message _ | E_within _ | E_binary _ | E_error -> (
      let applied = Hashtbl.mem ctx.prog.type_apps in
      match named ctx target with
      | Fns { defs; _ } as c
        when List.exists Def.generic defs && not (applied (target.span.file, target.id)) ->
          apply ();
          c
      | (Fns _ | Other) as c ->
          value ctx c;
          List.iter (fun (a : arg) -> expr ctx a.value) args;
          Other)

and call ctx ~piped callee args trailing =
  let c = named ctx callee in
  let given = Option.value args ~default:[] in
  List.iter (fun (a : arg) -> expr ctx a.value) given;
  Option.iter (block ctx) trailing;
  match c with
  | Fns { span; defs } ->
      Calls.choose ctx ~span defs (Labels.supplied ~piped given ~trailing:(Option.is_some trailing))
  | Other -> ()

(* [x |> f(y)] is [f(x, y)], and [x |> f] is [f(x)] (D0025). *)
and pipe ctx (right : expr) =
  match right.expr with
  | E_call { callee; args; trailing } -> call ctx ~piped:true callee args trailing
  | E_within { call; limit } ->
      pipe ctx call;
      expr ctx limit
  | E_literal _ | E_string _ | E_name _ | E_constructor _ | E_self | E_todo | E_unit | E_paren _
  | E_tuple _ | E_list _ | E_map _ | E_record _ | E_block _ | E_if _ | E_match _
  | E_binary_literal _ | E_spawn _ | E_unsafe _ | E_index _ | E_field _ | E_try _ | E_unary _
  | E_message _ | E_binary _ | E_error -> (
      match named ctx right with
      | Fns { span; defs } -> Calls.choose ctx ~span defs [ Labels.Piped ]
      | Other -> ())

and spawn (ctx : Ctx.t) (actor : qualified) (args : arg list) =
  List.iter (fun (a : arg) -> expr ctx a.value) args;
  match Names.type_name ctx actor with
  | Some ({ kind = Actor _; _ } as d) ->
      Calls.choose ctx ~span:actor.name.span [ d ]
        (Labels.supplied ~piped:false args ~trailing:false)
  | Some d ->
      Ctx.report ctx
        (Diagnostic.error Codes.unknown_type actor.name.span
           (Printf.sprintf "`%s` is a %s, not an actor" d.name (Def.describe d))
           ~notes:[ "`spawn` starts an actor (D0041)" ])
  | None -> ()

(* A record literal's fields are checked against its type when the literal names it. *)
and record (ctx : Ctx.t) type_name base fields =
  Option.iter (expr ctx) base;
  let known =
    match type_name with
    | Some q ->
        Option.bind (Names.type_name ctx q) (fun t ->
            Option.map (fun fs -> (t, fs)) (Def.record_fields t))
    | None -> None
  in
  List.iter
    (fun (f : field_init) ->
      Option.iter (fun (t, fs) -> field_name ctx t fs f.field) known;
      match f.value with
      | Some v -> expr ctx v
      | None -> ignore (Names.value_name ctx f.field.text f.field.span))
    fields

and field_name (ctx : Ctx.t) (t : Def.t) (fields : Def.t list) (field : name) =
  match List.find_opt (fun (d : Def.t) -> d.name = field.text) fields with
  | Some d -> P.use ctx.prog field.span (One d)
  | None ->
      let suggestion = Suggest.closest field.text (List.map (fun (d : Def.t) -> d.name) fields) in
      let label, fixes = Hints.did_you_mean field.span suggestion in
      Ctx.report ctx
        (Diagnostic.error Codes.unknown_field field.span
           (Printf.sprintf "`%s` has no field `%s`" t.name field.text)
           ?label ~fixes
           ~notes:
             [
               Printf.sprintf "its fields are %s"
                 (String.concat ", " (List.map (fun (d : Def.t) -> "`" ^ d.name ^ "`") fields));
             ])

and if_ ctx (i : if_expr) =
  (match i.condition with
  | Cond c ->
      expr ctx c;
      body ctx i.then_
  | Cond_let { pattern = p; value } ->
      expr ctx value;
      let frame, inner = Ctx.push ctx in
      Patterns.pattern inner frame ~var:false p;
      body inner i.then_);
  match i.else_ with Some (Else b) -> body ctx b | Some (Else_if e) -> expr ctx e | None -> ()

and arm ctx (a : arm) =
  let frame, inner = Ctx.push ctx in
  Patterns.pattern inner frame ~var:false a.pattern;
  match a.result with
  | Arm_body b -> body inner b
  | Arm_jump j -> jump inner j
  | Arm_expr e -> expr inner e

and jump ctx (j : jump) =
  match j.jump with
  | J_return e | J_finish e -> Option.iter (expr ctx) e
  | J_break | J_continue -> ()
  | J_panic e -> expr ctx e

(* A block binds [it] when it declares no parameters (D0009); [Hints.finish_it] then checks
   the blocks nested in it. *)
and block (ctx : Ctx.t) (b : block) =
  let frame, inner = Ctx.push ctx in
  match b.params with
  | [] ->
      let it =
        Ctx.def ctx ~site:(Span.point ~file:b.span.file b.span.start) "it" (Local { var = false })
      in
      Hashtbl.replace frame.values "it" [ it ];
      Hashtbl.replace ctx.prog.block_its (b.span.file, b.span.start) it;
      let it_block = { Ctx.it; block = b; uses = []; nested = []; parent = ctx.it_block } in
      stmts { inner with it_block = Some it_block } b.body;
      Hints.finish_it ctx it_block
  | params ->
      List.iter (Patterns.pattern inner frame ~var:false) params;
      stmts inner b.body

and body ctx (b : body) = stmts ctx b.stmts

(** Statements in a new scope inside [ctx]. *)
and stmts ctx ss =
  let frame, inner = Ctx.push ctx in
  List.iter (stmt inner frame) ss

and stmt ctx frame (s : stmt) =
  match s.stmt with
  | S_let { pattern = p; annot; value; else_ } ->
      Option.iter (Annot.type_expr ctx) annot;
      expr ctx value;
      Option.iter (body ctx) else_;
      Patterns.pattern ctx frame ~var:false p
  | S_var { pattern = p; annot; value } ->
      Option.iter (Annot.type_expr ctx) annot;
      expr ctx value;
      Patterns.pattern ctx frame ~var:true p
  | S_assign { place; value; _ } ->
      expr ctx place;
      expr ctx value
  | S_for { pattern = p; iterable; body = b; _ } ->
      expr ctx iterable;
      let frame, inner = Ctx.push ctx in
      Patterns.pattern inner frame ~var:false p;
      body inner b
  | S_jump { jump = j; guard } ->
      Option.iter (expr ctx) guard;
      jump ctx j
  | S_assert e | S_expr e -> expr ctx e
  | S_forall { bindings; body = b } ->
      let frame, inner = Ctx.push ctx in
      List.iter (forall_binding inner frame) bindings;
      body inner b
  | S_error -> ()

and forall_binding ctx frame = function
  | Forall_type { name; annot } ->
      Annot.type_expr ctx annot;
      ignore (Ctx.bind_value ctx frame ~span:name.span name.text (Local { var = false }))
  | Forall_in { name; values } ->
      expr ctx values;
      ignore (Ctx.bind_value ctx frame ~span:name.span name.text (Local { var = false }))
