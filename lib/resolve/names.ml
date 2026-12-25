(* Looking up the names that need no expression walk: types, constructors, module
   qualifiers and the functions in a type's namespace. Each records the use it finds
   and reports what it cannot find, so callers only decide what to do next. *)

open Mori_diag
open Mori_syntax
module P = Program

let private_def (ctx : Ctx.t) (d : Def.t) (span : Span.t) =
  Ctx.report ctx
    (Diagnostic.error Codes.private_item span
       (Printf.sprintf "`%s` is private to `%s`" (Def.qualified_name d) (Def.module_name d))
       ~notes:[ Printf.sprintf "only `pub` names can be used outside `%s`" (Def.module_name d) ])

(* An opaque type's constructor works only in its own module (D0023). *)
let check_opaque (ctx : Ctx.t) (d : Def.t) (span : Span.t) =
  match d.kind with
  | Constructor { opaque = true; type_name; _ } when d.module_path <> ctx.m.path ->
      Ctx.report ctx
        (Diagnostic.error Codes.opaque_constructor span
           (Printf.sprintf "`%s` is opaque outside `%s`" type_name (Def.module_name d))
           ~notes:
             [
               Printf.sprintf
                 "only `%s` can build or take apart a `%s`; use the functions it provides"
                 (Def.module_name d) type_name;
             ])
  | Constructor _ | Module _ | Type _ | Protocol | Actor _ | Type_param | Fn _ | Const | Sigil
  | Local _ | Field ->
      ()

(** The module that a lowercase qualifier such as [json] names. *)
let module_named (ctx : Ctx.t) (q : Ast.name) =
  match Scope.find_value ctx.scope q.text with
  | Some (_, ({ kind = Module path; _ } as d) :: _) ->
      P.use ctx.prog q.span (One d);
      P.find_module ctx.prog path
  | Some (_, d :: _) ->
      Hints.not_a_module ctx d q.span;
      None
  | Some (_, []) | None ->
      P.unbound ctx.prog q.span Value ctx.scope;
      Hints.unknown_qualifier ctx q.text q.span;
      None

let is_type (d : Def.t) =
  match d.kind with
  | Type _ | Protocol | Actor _ | Type_param -> true
  | Module _ | Constructor _ | Fn _ | Const | Sigil | Local _ | Field -> false

(** The type, protocol, actor or type parameter that [q] names. *)
let type_name (ctx : Ctx.t) (q : Ast.qualified) : Def.t option =
  let found d =
    P.use ctx.prog q.name.span (One d);
    Some d
  in
  match (Hashtbl.find_opt ctx.prog.pinned (q.name.span.file, q.name.span.start), q.qualifier) with
  | Some d, _ -> found d
  | None, None -> (
      match Scope.find_type ctx.scope q.name.text with
      | Some (_, d) -> found d
      | None ->
          P.unbound ctx.prog q.name.span Type ctx.scope;
          Hints.unknown_type ctx q.name.text q.name.span;
          None)
  | None, Some qualifier -> (
      match module_named ctx qualifier with
      | None -> None
      | Some target -> (
          match List.filter is_type (Imports.member ctx.prog ~from:ctx.m target q.name) with
          | d :: _ -> found d
          | [] ->
              P.unbound ctx.prog q.name.span Type ctx.scope;
              None))

(** The constructor that [q] names as a value or pattern. *)
let constructor (ctx : Ctx.t) (q : Ast.qualified) : Def.t option =
  let found (d : Def.t) =
    P.use ctx.prog q.name.span (One d);
    check_opaque ctx d q.name.span;
    Some d
  in
  match q.qualifier with
  | None -> (
      match Scope.find_value ctx.scope q.name.text with
      (* The parser reported this constant's capitalized name, with a fix that renames its uses. *)
      | Some (_, { kind = Const; _ } :: _) -> None
      | Some (_, d :: _) -> found d
      | Some (_, []) | None ->
          P.unbound ctx.prog q.name.span Constructor ctx.scope;
          Hints.unknown_constructor ctx q.name.text q.name.span;
          None)
  | Some qualifier -> (
      match module_named ctx qualifier with
      | None -> None
      | Some target -> (
          let defs = Imports.member ctx.prog ~from:ctx.m target q.name in
          match List.filter (fun d -> not (is_type d)) defs with
          | d :: _ -> found d
          | [] ->
              if defs <> [] then
                Ctx.report ctx
                  (Diagnostic.error Codes.unknown_name q.name.span
                     (Printf.sprintf "`%s` is a type, not a value" q.name.text));
              None))

(* Whether a value of [t] can implement a protocol, so that [t.name] may be a function without
   [self] that the protocol declares (D0153). A type parameter has no other functions. *)
let may_implement (d : Def.t) =
  match d.kind with
  | Type _ | Type_param -> true
  | Protocol | Actor _ | Module _ | Constructor _ | Fn _ | Const | Sigil | Local _ | Field -> false

(** The functions or constant named [field] in type [t]'s namespace that [ctx] may use (D0013,
    D0070). There are none when a protocol declares [field] instead, which is left for types. *)
let static (ctx : Ctx.t) (t : Def.t) (field : Ast.name) =
  let table = P.namespace ctx.prog t in
  match P.values_of table field.text with
  | [] when Hashtbl.mem ctx.prog.derive_targets t.id && field.text = "fields" -> []
  | []
    when Def.is_type_param t
         || (may_implement t && List.mem field.text (P.protocol_functions ctx.prog)) ->
      Hashtbl.replace ctx.prog.on_types (field.span.file, field.span.start) t;
      []
  | [] ->
      let suggestion =
        Suggest.closest field.text (Hashtbl.fold (fun n _ acc -> n :: acc) table [])
      in
      let label, fixes = Hints.did_you_mean field.span suggestion in
      Ctx.report ctx
        (Diagnostic.error Codes.not_in_module field.span
           (Printf.sprintf "`%s` has no function or constant `%s`" t.name field.text)
           ?label ~fixes);
      []
  | defs -> (
      let visible = List.filter (fun (d : Def.t) -> d.pub || d.module_path = ctx.m.path) defs in
      match visible with
      | [] ->
          private_def ctx (List.hd defs) field.span;
          []
      | _ :: _ -> visible)

(** Whether [t]'s own namespace has a function or constant [field] that [ctx] may use. *)
let has_static (ctx : Ctx.t) (t : Def.t) (field : Ast.name) =
  List.exists
    (fun (d : Def.t) -> d.pub || d.module_path = ctx.m.path)
    (P.values_of (P.namespace ctx.prog t) field.text)

(** Whether [t]'s name is also a constructor's, as a newtype's is. *)
let has_constructor (ctx : Ctx.t) (t : Def.t) =
  match Scope.find_value ctx.scope t.name with
  | Some (_, { kind = Constructor _; _ } :: _) -> true
  | Some _ | None -> false

(** The definitions named [name] in [target], for [target.name] in an expression. *)
let in_module (ctx : Ctx.t) (target : P.module_) (name : Ast.name) =
  List.filter (fun d -> not (is_type d)) (Imports.member ctx.prog ~from:ctx.m target name)

(** The sigil [~name], from the module's own or the prelude's. *)
let sigil (ctx : Ctx.t) name (span : Span.t) =
  let prelude =
    match P.find_module ctx.prog "std/prelude" with Some p -> [ p.sigils ] | None -> []
  in
  match List.find_map (fun t -> Hashtbl.find_opt t name) (ctx.m.sigils :: prelude) with
  | Some d -> P.use ctx.prog span (One d)
  | None ->
      let known =
        List.concat_map
          (fun t -> Hashtbl.fold (fun n _ acc -> n :: acc) t [])
          (ctx.m.sigils :: prelude)
      in
      let suggestion = Suggest.closest name known in
      let sigil_span =
        Span.make ~file:span.file ~start:(span.start + 1) ~stop:(span.start + 1 + String.length name)
      in
      let label, fixes = Hints.did_you_mean sigil_span suggestion in
      Ctx.report ctx
        (Diagnostic.error Codes.unknown_name sigil_span
           (Printf.sprintf "unknown sigil `~%s`" name)
           ?label ~fixes
           ~notes:[ "a sigil is a `comptime fn ~name` in this module or the prelude (D0024)" ])

(** Binds a lowercase name in an expression, or reports it. *)
let value_name (ctx : Ctx.t) name (span : Span.t) : P.binding option =
  match Scope.find_value ctx.scope name with
  | Some (_, [ d ]) ->
      P.use ctx.prog span (One d);
      Ctx.use_it ctx d span;
      Some (One d)
  | Some (_, (_ :: _ :: _ as ds)) ->
      P.use ctx.prog span (Overloads ds);
      Some (Overloads ds)
  | Some (_, []) | None ->
      P.unbound ctx.prog span Value ctx.scope;
      Hints.unknown_name ctx name span;
      None
