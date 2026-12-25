(* Protocols, impls and derives (design: Protocols and generics). This pass reads each
   protocol's methods, records each type parameter's bounds, and registers every impl:
   those `impl` items write, which it checks against their protocol, and those
   `derive(P)` clauses ask for. An impl belongs to the package of its protocol or its
   type, and a type implements a protocol once for each argument (D0044). *)

open Mori_diag
open Mori_syntax
open Ast
module Def = Mori_resolve.Def
module P = Mori_resolve.Program

let items (m : P.module_) = Items.items m

let fns (members : member list) =
  List.filter_map
    (fun (mem : member) ->
      match mem.member with
      | M_fn f -> Some f
      | M_handler _ | M_state _ | M_type _ | M_error -> None)
    members

let add_impl (env : Env.t) (i : Proto.impl) =
  Hashtbl.replace env.impls i.protocol.id
    (Option.value (Hashtbl.find_opt env.impls i.protocol.id) ~default:[] @ [ i ])

(** {1 Bounds} *)

(* A bound names a protocol: [T: Ord]. *)
let not_protocol (env : Env.t) (d : Def.t) (span : Span.t) ~where =
  Env.report env
    (Diagnostic.error Codes.not_protocol span
       (Printf.sprintf "`%s` is a %s, not a protocol" d.name (Def.describe d))
       ~notes:[ where ])

let bound_note = "a type parameter's bounds name protocols: `[T: Ord]`"

(* Records the protocols each parameter in [params] needs. *)
let bounds (env : Env.t) (params : type_param list) =
  List.iter
    (fun (p : type_param) ->
      match Env.def_at env p.param_name.span with
      | None -> ()
      | Some param ->
          let protocols =
            List.filter_map
              (fun (b : name) ->
                match Env.def_at env b.span with
                | Some ({ kind = Protocol; _ } as d) -> Some (Known.meant env.known d)
                | Some d ->
                    not_protocol env d b.span ~where:bound_note;
                    None
                | None -> None)
              p.bounds
            |> List.concat
          in
          Hashtbl.replace env.bounds param.id protocols)
    params

let fn_bounds env (f : fn_def) = bounds env f.type_params

let item_bounds (env : Env.t) (i : item) =
  match i.item with
  | I_fn f -> fn_bounds env f
  | I_type { type_params; _ } | I_protocol { type_params; _ } -> bounds env type_params
  | I_derive { derived; target; members } ->
      (* Within the derive its type has the protocol, as within a default method (D0044). *)
      (match (Env.def_at env derived.span, Env.def_at env target.span) with
      | Some ({ kind = Protocol; _ } as p), Some t -> Hashtbl.replace env.bounds t.id [ p ]
      | (Some _ | None), (Some _ | None) -> ());
      List.iter (fn_bounds env) (fns members)
  | I_impl { members; _ }
  | I_extend { members; _ }
  | I_actor { members; _ }
  | I_extern { functions = members; _ } ->
      List.iter (fn_bounds env) (fns members)
  | I_test _ | I_const _ | I_error -> ()

(** {1 Protocols} *)

let self_param (env : Env.t) (d : Def.t) =
  Option.map
    (fun (s : Def.t) -> { Ty.pid = s.id; name = s.name })
    (Hashtbl.find_opt env.prog.selves d.id)

let declare_protocol (env : Env.t) (d : Def.t) type_params members =
  match self_param env d with
  | None -> ()
  | Some self ->
      Hashtbl.replace env.bounds self.pid [ d ];
      let params = Annot.type_params env type_params in
      let methods =
        List.map
          (fun (f : fn_def) ->
            {
              Proto.name = (Items.fn_name f).text;
              scheme =
                {
                  quantified = (self :: params) @ Annot.type_params env f.type_params;
                  body = Items.fn_type env ~self:(Param self) f;
                };
              labels = Def.param_labels f.params;
              names =
                List.filter_map
                  (fun (p : param) ->
                    match p.param with Param { name; _ } -> Some name.text | Self_param _ -> None)
                  f.params;
              has_default = Option.is_some f.fn_body;
              has_self = Items.has_self f;
              var_self = Items.takes_var_self f;
            })
          (fns members)
      in
      Hashtbl.replace env.protos d.id { Proto.def = d; self; params; methods }

(** {1 Impls} *)

let package_of (env : Env.t) (d : Def.t) =
  match P.find_module env.prog d.module_path with Some m -> Some m.package | None -> None

let head t =
  match Ty.repr t with Con (d, _) -> Some d | Tuple _ | Fn _ | Var _ | Param _ | Error -> None

(* An impl belongs to the package of its protocol or of its type (design: Protocols and
   generics). *)
let orphan (env : Env.t) (m : P.module_) (protocol : Def.t) target (span : Span.t) =
  let mine d = package_of env d = Some m.package in
  let owns_type = match head target with Some d -> mine d | None -> true in
  let orphan = not (mine protocol || owns_type) in
  if orphan then
    Env.report env
      (Diagnostic.error Codes.orphan_impl span
         (Printf.sprintf "this package owns neither `%s` nor %s" protocol.name
            (Ty_print.quoted ~here:m.path target))
         ~notes:
           [
             "an `impl` belongs to the package that defines its protocol or its type, so two \
              packages cannot both implement one protocol for one type";
           ]);
  orphan

let duplicate (env : Env.t) (m : P.module_) (i : Proto.impl) (span : Span.t) =
  let same (other : Proto.impl) =
    Solve.compatible other.target i.target && Solve.all_compatible other.args i.args
  in
  match
    List.find_opt same (Option.value (Hashtbl.find_opt env.impls i.protocol.id) ~default:[])
  with
  | None -> false
  | Some first ->
      let labels, notes =
        match first.source with
        | Written s | Derived s -> ([ Diagnostic.label s "first implemented here" ], [])
        | Built_in -> ([], [ "the built-in types' protocols are listed in D0064" ])
      in
      Env.report env
        (Diagnostic.error Codes.duplicate_impl span
           (Printf.sprintf "%s already implements `%s`"
              (Ty_print.quoted ~here:m.path i.target)
              i.protocol.name)
           ~labels
           ~notes:("a type implements a protocol once for each argument (D0044)" :: notes));
      true

(* The protocol a method signature promises, for this impl: [Self] is the target and the
   protocol's parameters are the impl's arguments. The method's own parameters become the
   impl method's, in order. *)
let promised (proto : Proto.protocol) (m : Proto.method_) ~target ~args ~own =
  let own_params = List.filteri (fun i _ -> i > List.length proto.params) m.scheme.quantified in
  let pairs =
    ((proto.self.pid, target) :: List.map2 (fun (p : Ty.param) a -> (p.pid, a)) proto.params args)
    @
    if List.length own_params = List.length own then
      List.map2 (fun (p : Ty.param) (q : Ty.param) -> (p.pid, Ty.Param q)) own_params own
    else []
  in
  Ty.subst pairs m.scheme.body

let rec same_type a b =
  match (Ty.repr a, Ty.repr b) with
  | Error, _ | _, Error -> true
  | Param p, Param q -> p.pid = q.pid
  | Con (d, xs), Con (e, ys) -> d.id = e.id && same_types xs ys
  | Tuple xs, Tuple ys -> same_types xs ys
  | Fn (ps, r), Fn (qs, s) -> same_types ps qs && same_type r s
  | Var x, Var y -> x == y
  | (Param _ | Con _ | Tuple _ | Fn _ | Var _), (Param _ | Con _ | Tuple _ | Fn _ | Var _) -> false

and same_types xs ys = List.length xs = List.length ys && List.for_all2 same_type xs ys

(* How a method is declared, for messages and fixes: [fn show(self) -> String]. *)
let written ~here (m : Proto.method_) ty =
  let self = if not m.has_self then [] else if m.var_self then [ "var self" ] else [ "self" ] in
  match Ty.repr ty with
  | Fn (all, result) ->
      let params = if m.has_self then List.drop 1 all else all in
      (* D0007: the first parameter is unlabeled unless it says otherwise, and a later one
         takes its name as its label unless it says otherwise. *)
      let param i t =
        let name = Option.value (List.nth_opt m.names i) ~default:"x" in
        let label =
          match (i, List.nth_opt m.labels i) with
          | 0, (Some None | None) -> ""
          | _, Some (Some l) when i > 0 && l = name -> ""
          | _, Some (Some l) -> l ^ " "
          | _, (Some None | None) -> "_ "
        in
        Printf.sprintf "%s%s: %s" label name (Ty_print.to_string ~here t)
      in
      let params = List.mapi param params in
      Printf.sprintf "fn %s(%s)%s" m.name
        (String.concat ", " (self @ params))
        (if Ty.is_unit result then "" else " -> " ^ Ty_print.to_string ~here result)
  | Con _ | Tuple _ | Var _ | Param _ | Error -> "fn " ^ m.name

(* An impl's method that takes [var self] where its protocol declares [self], or the other
   way. A call through the protocol stores the receiver the method gives back exactly when
   the protocol declares [var self] (D0029), so the two must agree. [declared] is the note
   that gives the protocol's declaration. *)
let receiver_mismatch (env : Env.t) (proto : Proto.protocol) (pm : Proto.method_) (f : fn_def)
    ~declared =
  let name = Items.fn_name f in
  let self =
    List.find_map
      (fun (p : param) -> match p.param with Self_param _ -> Some p.span | Param _ -> None)
      f.params
  in
  let label, explanation, fix =
    if pm.var_self then
      ( "`self` cannot change the receiver",
        Printf.sprintf
          "a call through `%s` stores the receiver `%s` gives back (D0029), so it takes `var self` \
           even if it leaves the receiver unchanged"
          proto.def.name name.text,
        Option.map
          (fun (at : Span.t) ->
            Diagnostic.fix "take `var self`"
              [ Diagnostic.replace (Span.point ~file:at.file at.start) "var " ])
          self )
    else
      ( "`var self` changes the receiver",
        Printf.sprintf
          "a call through `%s` does not store a changed receiver back (D0029), so `%s` cannot \
           change it"
          proto.def.name name.text,
        (* [var self]'s span ends with [self]: the fix removes what comes before it. *)
        Option.map
          (fun (at : Span.t) ->
            Diagnostic.fix "take `self`"
              [
                Diagnostic.replace
                  (Span.make ~file:at.file ~start:at.start ~stop:(at.stop - String.length "self"))
                  "";
              ])
          self )
  in
  Env.report env
    (Diagnostic.error Codes.impl_signature
       (Option.value self ~default:name.span)
       (Printf.sprintf "`%s` does not match its declaration in `%s`" name.text proto.def.name)
       ~label ~notes:[ declared; explanation ] ~fixes:(Option.to_list fix))

let check_members (env : Env.t) (m : P.module_) (proto : Proto.protocol) ~target ~args
    ~(span : Span.t) ~(close : int) (members : member list) =
  let here = m.path in
  let given = fns members in
  List.iter
    (fun (f : fn_def) ->
      let name = Items.fn_name f in
      match List.find_opt (fun (pm : Proto.method_) -> pm.name = name.text) proto.methods with
      | None ->
          let suggestion =
            Mori_resolve.Suggest.closest name.text
              (List.map (fun (pm : Proto.method_) -> pm.name) proto.methods)
          in
          let label, fixes = Mori_resolve.Hints.did_you_mean name.span suggestion in
          Env.report env
            (Diagnostic.error Codes.impl_extra name.span
               (Printf.sprintf "`%s` is not a method of `%s`" name.text proto.def.name)
               ?label ~fixes
               ~notes:
                 [
                   "an `impl` holds its protocol's methods; put other methods in an `extend` block \
                    (D0038)";
                 ])
      | Some pm ->
          let own = Annot.type_params env f.type_params in
          let expected = promised proto pm ~target ~args ~own in
          let found = Items.fn_type env ~self:target f in
          let labels = Def.param_labels f.params in
          let declared =
            Printf.sprintf "`%s` declares `%s`" proto.def.name (written ~here pm expected)
          in
          if not (same_type expected found && labels = pm.labels) then
            Env.report env
              (Diagnostic.error Codes.impl_signature name.span
                 (Printf.sprintf "`%s` does not match its declaration in `%s`" name.text
                    proto.def.name)
                 ~notes:[ declared ])
          else if Items.takes_var_self f <> pm.var_self then
            receiver_mismatch env proto pm f ~declared)
    given;
  let missing =
    List.filter
      (fun (pm : Proto.method_) ->
        (not pm.has_default)
        && not (List.exists (fun (f : fn_def) -> (Items.fn_name f).text = pm.name) given))
      proto.methods
  in
  match missing with
  | [] -> ()
  | _ :: _ ->
      let stubs =
        List.map
          (fun (pm : Proto.method_) ->
            let own = List.filteri (fun i _ -> i > List.length proto.params) pm.scheme.quantified in
            written ~here pm (promised proto pm ~target ~args ~own) ^ " {\n    todo\n  }")
          missing
      in
      let at = Span.make ~file:span.file ~start:close ~stop:close in
      Env.report env
        (Diagnostic.error Codes.impl_missing span
           (Printf.sprintf "this `impl` of `%s` is missing %s" proto.def.name
              (String.concat ", "
                 (List.map (fun (pm : Proto.method_) -> "`" ^ pm.name ^ "`") missing)))
           ~notes:[ "an `impl` writes each method its protocol declares without a body" ]
           ~fixes:
             [
               Diagnostic.fix "add the missing methods"
                 [ Diagnostic.replace at ("  " ^ String.concat "\n\n  " stubs ^ "\n") ];
             ])

(* The offset of an impl's closing brace, where missing methods go: the start of its last
   line. *)
let closing_line (text : string) (span : Span.t) =
  match String.rindex_from_opt text (span.stop - 1) '\n' with
  | Some i when i >= span.start -> i + 1
  | Some _ | None -> span.stop - 1

(* A protocol whose methods have no Mori declaration, since the compiler writes them for
   each type: a type gets one by `derive`, never by an `impl`, and [JsonKey] only by being
   built in. [Json] has none of its own: it names two protocols that do (D0153). *)
let compiler_written (env : Env.t) (p : Def.t) =
  Known.is p env.known.json || Known.is p env.known.json_key
  || (p.name = "IntoResponse" && p.module_path = "std/prelude")

let written_builtin (env : Env.t) (m : P.module_) (i : item) (p : Def.t) target ~at =
  let key = Known.is p env.known.json_key and both = Known.is p env.known.json in
  let fixes =
    match head target with
    | Some _ when key -> []
    | Some d -> (
        match Solve.derive_edit m p d with
        | Some edits ->
            let impl = Diagnostic.replace (Coverage.lines_of m.src.text i.span) "" in
            [ Diagnostic.fix (Printf.sprintf "derive `%s` instead" p.name) (edits @ [ impl ]) ]
        | None -> [])
    | None -> []
  in
  Env.report env
    (Diagnostic.error Codes.written_builtin at
       (Printf.sprintf "`%s` is not implemented by hand" p.name)
       ~label:
         (if both then "a name for `ToJson` and `FromJson`"
          else Printf.sprintf "the compiler writes `%s`'s methods" p.name)
       ~notes:
         [
           (if key then "only `String` and the integer types implement `JsonKey` (D0076)"
            else if both then
              "write an `impl` of each: `to_json` in `ToJson`'s and `from_json` in `FromJson`'s \
               (D0153)"
            else
              Printf.sprintf
                "`derive(%s)` on a type's declaration writes them from its fields or cases (D0057)"
                p.name);
         ]
       ~fixes)

let impl_item (env : Env.t) (m : P.module_) (i : item) ~protocol ~target ~members =
  let protocol_def, args, protocol_span =
    match protocol with
    | { ty = T_named { name; args }; span; _ } -> (Env.def_at env name.name.span, args, span)
    | { ty = T_option _ | T_unit | T_tuple _ | T_function _ | T_error; span; _ } -> (None, [], span)
  in
  match protocol_def with
  | None -> ()
  | Some ({ kind = Protocol; _ } as p) when compiler_written env p ->
      let target_ty = Annot.type_expr env target in
      written_builtin env m i p target_ty ~at:protocol_span;
      (* As the derive it should be, so uses of the protocol report nothing more. *)
      let impl protocol : Proto.impl =
        {
          protocol;
          params = [];
          target = target_ty;
          args = [];
          requires = [];
          source = Derived protocol_span;
          package = m.package;
        }
      in
      List.iter
        (fun p ->
          let impl = impl p in
          if not (duplicate env m impl target.span) then add_impl env impl)
        (Known.meant env.known p)
  | Some ({ kind = Protocol; _ } as p) -> (
      let args = List.map (Annot.type_expr env) args in
      let target_ty = Annot.type_expr env target in
      let orphan = orphan env m p target_ty target.span in
      let impl : Proto.impl =
        {
          protocol = p;
          params = [];
          target = target_ty;
          args;
          requires = [];
          source = Written target.span;
          package = m.package;
        }
      in
      if not (orphan || duplicate env m impl target.span) then add_impl env impl;
      match Hashtbl.find_opt env.protos p.id with
      | Some proto when List.length proto.params = List.length args ->
          check_members env m proto ~target:target_ty ~args ~span:protocol_span
            ~close:(closing_line m.src.text i.span) members
      | Some _ | None -> ())
  | Some d -> not_protocol env d protocol_span ~where:"`impl P for T` implements a protocol `P`"

(* `derive(P)` on a type: the type implements [P] when its parameters do (D0034), except that
   `derive(IntoResponse)` needs only what it shows its fields with, `Show` (D0050). Step 6
   checks the fields. *)
let derives (env : Env.t) (m : P.module_) (type_name : name) (derived : name list) =
  match Hashtbl.find_opt m.types type_name.text with
  | None -> ()
  | Some d -> (
      match Hashtbl.find_opt env.decls d.id with
      | None -> ()
      | Some decl ->
          List.iter
            (fun (n : name) ->
              match Env.def_at env n.span with
              | Some { kind = Protocol; id; _ } when Hashtbl.mem env.prog.user_derives id ->
                  (* The impl the derive expanded into registers itself (D0034). *)
                  ()
              | Some ({ kind = Protocol; _ } as p) ->
                  let needed =
                    if p.name = "IntoResponse" && p.module_path = "std/prelude" then env.known.show
                    else p
                  in
                  let impl protocol needed : Proto.impl =
                    {
                      protocol;
                      params = decl.params;
                      target = Decl.self_type decl;
                      args = [];
                      requires = List.map (fun q -> (q, needed)) decl.params;
                      source = Derived n.span;
                      package = m.package;
                    }
                  in
                  List.iter2
                    (fun p needed ->
                      let impl = impl p needed in
                      if not (duplicate env m impl n.span) then add_impl env impl)
                    (Known.meant env.known p) (Known.meant env.known needed)
              | Some other -> not_protocol env other n.span ~where:"`derive(...)` names protocols"
              | None -> ())
            derived)

(** {1 The pass} *)

(* Protocols first, over every module, since an impl in one module may implement a
   protocol of another. *)
let declare_all ~builtins (env : Env.t) (modules : P.module_ list) =
  List.iter
    (fun (m : P.module_) ->
      List.iter
        (fun (i : item) ->
          item_bounds env i;
          match i.item with
          | I_protocol { protocol_name; type_params; members } -> (
              match Hashtbl.find_opt m.types protocol_name.text with
              | Some d -> declare_protocol env d type_params members
              | None -> ())
          | I_fn _ | I_type _ | I_impl _ | I_derive _ | I_extend _ | I_actor _ | I_test _
          | I_const _ | I_extern _ | I_error ->
              ())
        (items m))
    modules;
  if builtins then Builtins.register env;
  List.iter
    (fun (m : P.module_) ->
      List.iter
        (fun (i : item) ->
          match i.item with
          | I_impl { protocol; target; members } -> impl_item env m i ~protocol ~target ~members
          | I_type { type_name; derives = ds; _ } -> derives env m type_name ds
          | I_fn _ | I_protocol _ | I_derive _ | I_extend _ | I_actor _ | I_test _ | I_const _
          | I_extern _ | I_error ->
              ())
        (items m))
    modules
