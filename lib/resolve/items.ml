(* The walk over items: each one's signature and body in a scope of its own, under the
   module's items and the prelude. Methods see `self`; protocols, impls and derives see
   `Self` (D0044); an actor's handlers see its header, its fields and `State` (D0041,
   D0053). The rules that depend on where an item is also live here: built-ins only in
   the standard library (D0057), `fn T.name` only for the module's own types and
   `extend` only for another's (D0013). *)

open Mori_diag
open Mori_syntax
open Ast
module P = Program

let has_self (f : fn_def) =
  List.exists
    (fun (p : param) -> match p.param with Self_param _ -> true | Param _ -> false)
    f.params

(* Where `self` would go in a function that could be a method and is not one. *)
let self_fix (ctx : Ctx.t) (f : fn_def) (name : name) =
  if has_self f then None
  else
    match f.params with
    | p :: _ -> Some (Diagnostic.replace (Span.point ~file:p.span.file p.span.start) "self, ")
    | [] -> (
        match String.index_from_opt ctx.m.src.text name.span.stop '(' with
        | Some i -> Some (Diagnostic.replace (Span.point ~file:name.span.file (i + 1)) "self")
        | None -> None)

let fn_name_span (f : fn_def) =
  match f.fn_name with Fn_plain n | Fn_sigil n | Fn_in_type { name = n; _ } -> n

(* A Mori function takes `var self` and no other `var` parameter (D0029); C writes a C
   function's (D0120). The fix deletes the keyword, up to the name or label after it. *)
let var_param (ctx : Ctx.t) (keyword : Span.t) ~(next : Span.t) =
  Ctx.report ctx
    (Diagnostic.error Codes.var_param keyword "only a C function takes a `var` parameter"
       ~label:"a `var` parameter"
       ~notes:
         [
           "a Mori function changes only `self`, as a `var self` method (D0029); C writes a `var` \
            parameter of a function an `extern` block declares (D0120)";
           "return the new value instead, and let the caller store it";
         ]
       ~fixes:
         [
           Diagnostic.fix "remove `var`"
             [ Diagnostic.replace { keyword with stop = next.start } "" ];
         ])

let params (ctx : Ctx.t) ?(c = false) frame (ps : param list) =
  List.iter
    (fun (p : param) ->
      match p.param with
      | Self_param { var_ } ->
          ignore (Ctx.bind_value ctx frame ~span:p.span "self" (Local { var = var_ }))
      | Param { var_; label; name; annot } ->
          (match var_ with
          | Some keyword when not c ->
              let next =
                match label with
                | Some (Label l) -> l.span
                | Some (No_label s) -> s
                | None -> name.span
              in
              var_param ctx keyword ~next
          | Some _ | None -> ());
          Annot.type_expr ctx annot;
          ignore (Ctx.bind_value ctx frame ~span:name.span name.text (Local { var = false })))
    ps

(** A function's type parameters and parameters enclose its body (D0061). [method_like] says whether
    it could take [self], for the fix when its body uses [self] without it. *)
let fn_def (ctx : Ctx.t) ?c ~method_like (f : fn_def) =
  let frame, inner = Ctx.push ctx in
  Annot.type_params inner frame f.type_params;
  params inner ?c frame f.params;
  Option.iter (Annot.type_expr inner) f.result;
  let fix = if method_like then self_fix ctx f (fn_name_span f) else None in
  Option.iter (Walk.body { inner with self_site = Some { fix; reported = false } }) f.fn_body

let handler (ctx : Ctx.t) (h : handler) =
  let frame, inner = Ctx.push ctx in
  params inner frame h.params;
  Option.iter (Annot.type_expr inner) h.result;
  Option.iter (Walk.body inner) h.body

(** {1 Built-ins (D0057)} *)

(* [message] says what is missing; [fix] is the offset and text of a hole that fills it. *)
let built_in (ctx : Ctx.t) (span : Span.t) message ~fix =
  if not ctx.m.std then
    Ctx.report ctx
      (Diagnostic.error Codes.built_in_outside_std span message
         ~notes:
           [ "only the standard library declares built-ins, which the runtime provides (D0057)" ]
         ~fixes:
           (Option.to_list
              (Option.map
                 (fun (at, text) ->
                   Diagnostic.fix "fill it in with a hole"
                     [ Diagnostic.replace (Span.point ~file:span.file at) text ])
                 fix)))

let body_hole = " { todo }"

(** {1 Owners of functions} *)

(* `fn T.name` goes on a type of this module (D0013). *)
let point (span : Span.t) offset text = Diagnostic.replace (Span.point ~file:span.file offset) text

(* A method moves into an extension of the type: `extend T {` before the item, `}` after it,
   and `T.` out of its name. The formatter indents the result. A function without `self`
   cannot move, since an extension adds methods only (D0038). *)
let into_extension (i : item) (f : fn_def) ~(owner : name) ~(name : name) =
  if has_self f then
    [
      Diagnostic.fix
        (Printf.sprintf "move it into `extend %s`" owner.text)
        [
          point i.span i.span.start (Printf.sprintf "extend %s {\n" owner.text);
          Diagnostic.replace
            (Span.make ~file:owner.span.file ~start:owner.span.start ~stop:name.span.start)
            "";
          point i.span i.span.stop "\n}";
        ];
    ]
  else []

let fn_in_type (ctx : Ctx.t) (i : item) (f : fn_def) ~(owner : name) ~(name : name) =
  match Hashtbl.find_opt ctx.m.types owner.text with
  | Some d -> P.use ctx.prog owner.span (One d)
  | None -> (
      match Scope.find_type ctx.scope owner.text with
      | Some (_, d) ->
          P.use ctx.prog owner.span (One d);
          Ctx.report ctx
            (Diagnostic.error Codes.foreign_type owner.span
               (Printf.sprintf "`%s` is defined in `%s`, not this module" owner.text
                  (Def.module_name d))
               ~notes:
                 [
                   Printf.sprintf
                     "`fn %s.name` is only for the module's own types; add methods to another \
                      module's type with `extend %s { ... }` (D0013)"
                     owner.text owner.text;
                 ]
               ~fixes:(into_extension i f ~owner ~name))
      | None -> Hints.unknown_type ctx owner.text owner.span)

(* `const T.name` is for the module's own types, as `fn T.name` is; an extension holds only
   methods, so another module's type cannot take one (D0070). *)
let const_owner_check (ctx : Ctx.t) (owner : name) =
  match Hashtbl.find_opt ctx.m.types owner.text with
  | Some d -> P.use ctx.prog owner.span (One d)
  | None -> (
      match Scope.find_type ctx.scope owner.text with
      | Some (_, d) ->
          P.use ctx.prog owner.span (One d);
          Ctx.report ctx
            (Diagnostic.error Codes.foreign_type owner.span
               (Printf.sprintf "`%s` is defined in `%s`, not this module" owner.text
                  (Def.module_name d))
               ~notes:
                 [
                   Printf.sprintf
                     "`const %s.name` is only for the module's own types; another module's \
                      constant goes in a plain `const` (D0070)"
                     owner.text;
                 ])
      | None -> Hints.unknown_type ctx owner.text owner.span)

(* An extension of the module's own type becomes `fn T.name` items: the `extend T {` line
   and its `}` go, and each function's name gains `T.`. *)
let out_of_extension (ctx : Ctx.t) (i : item) (t : Def.t) (members : member list) =
  match String.index_from_opt ctx.m.src.text i.span.start '{' with
  | None -> []
  | Some brace ->
      let names =
        List.filter_map
          (fun (m : member) ->
            match m.member with
            | M_fn { fn_name = Fn_plain n; _ } -> Some (point n.span n.span.start (t.name ^ "."))
            | M_fn { fn_name = Fn_in_type _ | Fn_sigil _; _ }
            | M_handler _ | M_state _ | M_type _ | M_error ->
                None)
          members
      in
      [
        Diagnostic.fix
          (Printf.sprintf "write them as `fn %s.name`" t.name)
          (Diagnostic.replace (Span.make ~file:i.span.file ~start:i.span.start ~stop:(brace + 1)) ""
           :: names
          @ [
              Diagnostic.replace
                (Span.make ~file:i.span.file ~start:(i.span.stop - 1) ~stop:i.span.stop)
                "";
            ]);
      ]

(* `extend T` is for another module's type (D0013), and cannot add what [T] already has
   (D0038). *)
(* A method of a generic type sees the type's parameters by their declared names, as the
   `T` of `fn List.first(self) -> T?` (D0066). *)
let with_owner (ctx : Ctx.t) (owner : Def.t) =
  match Hashtbl.find_opt ctx.prog.type_params owner.id with
  | None | Some [] -> ctx
  | Some params ->
      let frame, inner = Ctx.push ctx in
      List.iter (fun (p : Def.t) -> Hashtbl.replace frame.types p.name p) params;
      inner

let takes_self (f : fn_def) =
  List.exists
    (fun (p : param) -> match p.param with Self_param _ -> true | Param _ -> false)
    f.params

(* The type an `extend` names, resolved with that type's parameters in scope so the
   arguments may use them, as `extend List[List[T]]` does (D0066). Returns the scope its
   methods see. *)
let extended_type (ctx : Ctx.t) (extended : type_expr) =
  match extended.ty with
  | T_named { name; args } -> (
      match Names.type_name ctx name with
      | Some t ->
          let inner = with_owner ctx t in
          List.iter (Annot.type_expr inner) args;
          (Some t, args <> [], inner)
      | None ->
          List.iter (Annot.type_expr ctx) args;
          (None, false, ctx))
  | T_option _ | T_unit | T_error | T_tuple _ | T_function _ ->
      Annot.type_expr ctx extended;
      (None, false, ctx)

let extension (ctx : Ctx.t) (i : item) (extended : type_expr) (members : member list) =
  let t, instantiated, inner = extended_type ctx extended in
  (match t with
  | None -> ()
  (* An instantiation of this module's own generic type, as `extend List[String]`, has
     methods only that instantiation has, which `fn T.name` cannot say (D0066). *)
  | Some t when t.module_path = ctx.m.path && instantiated -> ()
  | Some t when t.module_path = ctx.m.path ->
      Ctx.report ctx
        (Diagnostic.error Codes.foreign_type extended.span
           (Printf.sprintf "`%s` is defined in this module" t.name)
           ~notes:
             [
               Printf.sprintf
                 "`extend` is for another module's type; write this module's methods as `fn \
                  %s.name(self, ...)` (D0013)"
                 t.name;
             ]
           ~fixes:(out_of_extension ctx i t members))
  | Some t ->
      let own = P.namespace ctx.prog t in
      List.iter
        (fun (d : Def.t) ->
          match d.kind with
          | Fn { owner = Some owner; labels; _ } when owner = t.name -> (
              let same (e : Def.t) =
                match e.kind with
                | Fn f -> f.labels = labels
                | Module _ | Type _ | Protocol | Actor _ | Type_param | Constructor _ | Const
                | Sigil | Local _ | Field ->
                    false
              in
              match (List.find_opt same (P.values_of own d.name), d.site) with
              | Some first, Some span ->
                  Ctx.report ctx
                    (Diagnostic.error Codes.duplicate_definition span
                       (Printf.sprintf "`%s` already has `%s`" t.name (Def.signature first))
                       ~notes:[ "an extension adds methods a type does not have (D0038)" ])
              | Some _, None | None, (Some _ | None) -> ())
          | Fn _ | Module _ | Type _ | Protocol | Actor _ | Type_param | Constructor _ | Const
          | Sigil | Local _ | Field ->
              ())
        ctx.m.extensions);
  inner

(** {1 Items} *)

let members (ctx : Ctx.t) ?c ~method_like (ms : member list) =
  List.iter
    (fun (m : member) ->
      match m.member with
      | M_fn f -> fn_def ctx ?c ~method_like f
      | M_handler h -> handler ctx h
      | M_state { annot; init; _ } ->
          Annot.type_expr ctx annot;
          Walk.expr ctx init
      (* The loader hoisted each C struct to a type of its own (Load). *)
      | M_type _ | M_error -> ())
    ms

(* Inside a protocol, impl or derive, `Self` is the implementing type, and inside an extend
   block the extended one (D0044). *)
let with_self (ctx : Ctx.t) (self : Def.t) =
  let frame, inner = Ctx.push ctx in
  Hashtbl.replace frame.types "Self" self;
  (frame, inner)

let record_fields (ctx : Ctx.t) (fields : record_field list) =
  let frame = Scope.frame Local in
  List.iter
    (fun (f : record_field) ->
      Annot.type_expr ctx f.field_type;
      let d = Ctx.def ctx ~site:f.field_name.span f.field_name.text Field in
      match Scope.bind_value frame d with
      | Ok () -> ()
      | Error first -> Ctx.rebound ctx first f.field_name.span f.field_name.text)
    fields

let type_item (ctx : Ctx.t) ~opaque ~(type_name : name) ~type_params ~type_body ~derives =
  let frame, inner = Ctx.push ctx in
  Annot.type_params inner frame type_params;
  Option.iter
    (fun (t : Def.t) ->
      Hashtbl.replace ctx.prog.type_params t.id
        (List.filter_map
           (fun (p : type_param) -> Hashtbl.find_opt frame.types p.param_name.text)
           type_params))
    (Hashtbl.find_opt ctx.m.types type_name.text);
  (match type_body with
  | Variants vs ->
      List.iter
        (fun (v : variant) ->
          List.iter (fun (f : variant_field) -> Annot.type_expr inner f.field_type) v.fields)
        vs
  | Record fields -> record_fields inner fields
  | Alias t ->
      (* The parser has reported an alias that is not opaque (E0032); its target would only
         add errors about the same text. *)
      if opaque then Annot.type_expr inner t
  | Built_in ->
      built_in ctx type_name.span
        (Printf.sprintf "type `%s` has no definition" type_name.text)
        ~fix:None);
  List.iter (Annot.bound ctx) derives

(** An actor's header and fields are in scope by name in its handlers and functions, with [State]
    for the record of its fields (D0041, D0053). Its handlers are messages, reached through a [Ref],
    so they bind no names here. *)
let actor (ctx : Ctx.t) ~(name : name) ~header ~protocols (ms : member list) =
  List.iter (fun q -> ignore (Names.type_name ctx q)) protocols;
  let frame, inner = Ctx.push ctx in
  Option.iter (params inner frame) header;
  let fields =
    List.filter_map
      (fun (m : member) ->
        match m.member with
        | M_state { state_name; annot; init } ->
            Annot.type_expr inner annot;
            Walk.expr inner init;
            Some
              (Ctx.bind_value inner frame ~span:state_name.span state_name.text
                 (Local { var = true }))
        | M_fn _ | M_handler _ | M_type _ | M_error -> None)
      ms
  in
  let state =
    Ctx.def inner "State"
      (Type { fields = Some fields; opaque = false; built_in = false; c_struct = false })
  in
  Hashtbl.replace frame.types "State" state;
  Option.iter
    (fun (a : Def.t) -> Hashtbl.replace ctx.prog.states a.id state)
    (Hashtbl.find_opt ctx.m.types name.text);
  List.iter
    (fun (m : member) ->
      match m.member with
      | M_fn ({ fn_name = Fn_plain n; _ } as f) ->
          Collect.add_to ctx.prog frame.values
            (Ctx.def inner ~site:n.span n.text (Collect.fn_kind f ~owner:None))
      | M_fn { fn_name = Fn_in_type _ | Fn_sigil _; _ }
      | M_handler _ | M_state _ | M_type _ | M_error ->
          ())
    ms;
  List.iter
    (fun (m : member) ->
      match m.member with
      | M_fn f -> fn_def inner ~method_like:false f
      | M_handler h ->
          if Option.is_none h.body then
            built_in inner h.handler_name.span
              (Printf.sprintf "handler `%s` has no body" h.handler_name.text)
              ~fix:(Some (m.span.stop, body_hole));
          handler inner h
      | M_state _ | M_type _ | M_error -> ())
    ms

let item (ctx : Ctx.t) (i : item) =
  match i.item with
  | I_fn f ->
      (match f.fn_name with
      | Fn_in_type { type_name; name } -> fn_in_type ctx i f ~owner:type_name ~name
      | Fn_plain _ | Fn_sigil _ -> ());
      if Option.is_none f.fn_body then
        built_in ctx (fn_name_span f).span
          (Printf.sprintf "function `%s` has no body" (fn_name_span f).text)
          ~fix:(Some (i.span.stop, body_hole));
      let method_like =
        match f.fn_name with Fn_in_type _ -> true | Fn_plain _ | Fn_sigil _ -> false
      in
      let ctx =
        match f.fn_name with
        | Fn_in_type { type_name; _ } when takes_self f -> (
            match Hashtbl.find_opt ctx.m.types type_name.text with
            | Some owner -> with_owner ctx owner
            | None -> ctx)
        | Fn_in_type _ | Fn_plain _ | Fn_sigil _ -> ctx
      in
      fn_def ctx ~method_like f
  | I_type { type_name; type_params; type_body; derives; opaque; c_struct = _ } ->
      type_item ctx ~opaque ~type_name ~type_params ~type_body ~derives
  | I_protocol { type_params; members = ms; protocol_name } ->
      let self = Ctx.def ctx "Self" Type_param in
      Option.iter
        (fun (d : Def.t) -> Hashtbl.replace ctx.prog.selves d.id self)
        (Hashtbl.find_opt ctx.m.types protocol_name.text);
      let frame, inner = with_self ctx self in
      Annot.type_params inner frame type_params;
      members inner ~method_like:true ms
  | I_impl { protocol; target; members = ms } ->
      Annot.type_expr ctx protocol;
      let self =
        Option.value (Annot.named_type ctx target) ~default:(Ctx.def ctx "Self" Type_param)
      in
      let _, inner = with_self ctx self in
      members inner ~method_like:true ms
  | I_derive { derived; target; members = ms } ->
      Annot.bound ctx derived;
      let frame, inner = Ctx.push ctx in
      let t = Ctx.bind_type inner frame ~span:target.span target.text Type_param in
      Hashtbl.replace ctx.prog.derive_targets t.id ();
      Hashtbl.replace frame.types "Self" t;
      members inner ~method_like:true ms
  | I_extend { extended; members = ms } ->
      let inner = extension ctx i extended ms in
      let self = Ctx.def inner "Self" Type_param in
      Hashtbl.replace ctx.prog.self_aliases self.id extended;
      let _, inner = with_self inner self in
      List.iter
        (fun (m : member) ->
          match m.member with
          | M_fn ({ fn_body = None; _ } as f) ->
              built_in ctx (fn_name_span f).span
                (Printf.sprintf "function `%s` has no body" (fn_name_span f).text)
                ~fix:(Some (m.span.stop, body_hole))
          | M_fn { fn_body = Some _; _ } | M_handler _ | M_state _ | M_type _ | M_error -> ())
        ms;
      members inner ~method_like:true ms
  | I_actor { header; protocols; members = ms; actor_name } ->
      actor ctx ~name:actor_name ~header ~protocols ms
  | I_test { test_body; _ } -> Walk.body ctx test_body
  | I_const { const_owner; const_name; annot; value } ->
      Option.iter (const_owner_check ctx) const_owner;
      Option.iter (Annot.type_expr ctx) annot;
      (match value with
      | Some v -> Walk.expr ctx v
      | None ->
          built_in ctx const_name.span
            (Printf.sprintf "constant `%s` has no value" const_name.text)
            ~fix:(Some (i.span.stop, " = todo")));
      ()
  | I_extern { functions; _ } -> members ctx ~c:true ~method_like:false functions
  | I_error -> ()
