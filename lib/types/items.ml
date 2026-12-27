(* The passes over every module's items. The first three read only signatures, so each
   body can use any item: how many arguments each generic type takes, what each type
   declares, and each function's and binding's type. The last checks bodies. A function
   without `->` returns `()` (D0062). *)

open Mori_syntax
module Def = Mori_resolve.Def
open Ast
module P = Mori_resolve.Program

let items (m : P.module_) =
  List.filter_map (function Top_item i -> Some i | Top_stmt _ -> None) m.file.top

let type_def (m : P.module_) (n : name) = Hashtbl.find_opt m.types n.text

let constructor_def (m : P.module_) name =
  List.find_opt
    (fun (d : Def.t) ->
      match d.kind with
      | Constructor _ -> true
      | Module _ | Type _ | Protocol | Actor _ | Type_param | Fn _ | Const | Sigil | Local _ | Field
        ->
          false)
    (P.values_of m.values name)

(** {1 Pass 1: arities} *)

let arities (env : Env.t) (m : P.module_) =
  let set name params =
    Option.iter
      (fun (d : Def.t) -> Hashtbl.replace env.arities d.id (List.length params))
      (type_def m name)
  in
  List.iter
    (fun (i : item) ->
      match i.item with
      | I_type { type_name; type_params; _ } -> set type_name type_params
      | I_protocol { protocol_name; type_params; _ } -> set protocol_name type_params
      | I_fn _ | I_impl _ | I_derive _ | I_extend _ | I_actor _ | I_test _ | I_const _ | I_extern _
      | I_error ->
          ())
    (items m)

(** {1 Pass 2: type declarations} *)

let declare (env : Env.t) (m : P.module_) ~opaque ~(type_name : name) ~type_params ~type_body =
  match type_def m type_name with
  | None -> ()
  | Some d ->
      let params =
        if Captures.carries env.known d then [ Captures.declared env ]
        else Annot.type_params env type_params
      in
      let self = Ty.Con (d, List.map (fun p -> Ty.Param p) params) in
      let constructor name fields =
        let c = constructor_def m name in
        Option.iter
          (fun (c : Def.t) ->
            let body = match fields with [] -> self | _ :: _ -> Ty.Fn (fields, self) in
            Hashtbl.replace env.values c.id { Ty.quantified = params; body })
          c;
        c
      in
      let body : Decl.body =
        match type_body with
        | Variants vs ->
            Variants
              (List.filter_map
                 (fun (v : variant) ->
                   let fields =
                     List.map (fun (f : variant_field) -> Annot.type_expr env f.field_type) v.fields
                   in
                   Option.map (fun c -> (c, fields)) (constructor v.variant_name.text fields))
                 vs)
        | Record fields -> (
            match d.kind with
            | Type { fields = Some defs; _ } when List.length defs = List.length fields ->
                Record
                  (List.map2
                     (fun f (r : record_field) -> (f, Annot.type_expr env r.field_type))
                     defs fields)
            | Type _ | Module _ | Protocol | Actor _ | Type_param | Constructor _ | Fn _ | Const
            | Sigil | Local _ | Field ->
                Other)
        | Alias t when opaque ->
            let inner = Annot.type_expr env t in
            ignore (constructor type_name.text [ inner ]);
            Opaque inner
        | Alias _ -> Other
        | Built_in -> Built_in
      in
      Hashtbl.replace env.decls d.id { def = d; params; body }

let declarations (env : Env.t) (m : P.module_) =
  List.iter
    (fun (i : item) ->
      match i.item with
      | I_type { opaque; type_name; type_params; type_body; derives = _; c_struct = _ } ->
          declare env m ~opaque ~type_name ~type_params ~type_body
      | I_fn _ | I_protocol _ | I_impl _ | I_derive _ | I_extend _ | I_actor _ | I_test _
      | I_const _ | I_extern _ | I_error ->
          ())
    (items m)

(** {1 Pass 3: signatures} *)

let has_self (f : fn_def) =
  List.exists
    (fun (p : param) -> match p.param with Self_param _ -> true | Param _ -> false)
    f.params

(* A method that may change its receiver (D0029). *)
let takes_var_self (f : fn_def) =
  List.exists
    (fun (p : param) -> match p.param with Self_param { var_ } -> var_ | Param _ -> false)
    f.params

(** A function's parameter and result types; [self] is the type of its [self]. *)
let fn_type (env : Env.t) ~self (f : fn_def) =
  let params =
    List.map
      (fun (p : param) ->
        match p.param with Self_param _ -> self | Param { annot; _ } -> Annot.type_expr env annot)
      f.params
  in
  let result = match f.result with Some t -> Annot.type_expr env t | None -> Ty.unit in
  Ty.Fn (params, result)

let fn_name (f : fn_def) =
  match f.fn_name with Fn_plain n | Fn_sigil n | Fn_in_type { name = n; _ } -> n

(** Records the type of the function the resolver defined at [f]'s name. A method also takes the
    parameters of its owner's type, which its [self] mentions. *)
let sign (env : Env.t) ?(owner : Decl.t option) ~self (f : fn_def) =
  match Env.def_at env (fn_name f).span with
  | None -> ()
  | Some d ->
      if takes_var_self f then Hashtbl.replace env.var_self d.id ();
      let own = Annot.type_params env f.type_params in
      let quantified, self =
        match owner with
        | Some o when has_self f ->
            (* A method's own `[T: Eq]` restates its type's `T` with a bound (D0066). *)
            let restated (p : Ty.param) =
              List.find_opt (fun (q : Ty.param) -> q.name = p.name) own
            in
            let args =
              List.map
                (fun p -> match restated p with Some q -> Ty.Param q | None -> Ty.Param p)
                o.params
            in
            (own @ List.filter (fun p -> Option.is_none (restated p)) o.params, Ty.Con (o.def, args))
        | Some _ | None ->
            (* An extension's [self] may mention its type's parameters (D0066). *)
            let free =
              List.filter
                (fun (p : Ty.param) -> not (List.exists (fun (q : Ty.param) -> q.pid = p.pid) own))
                (Ty.params self)
            in
            (own @ free, self)
      in
      let body, captures = Captures.in_signature env (fn_type env ~self f) in
      Hashtbl.replace env.values d.id { Ty.quantified = quantified @ Option.to_list captures; body }

let member_fns (ms : member list) =
  List.filter_map
    (fun (m : member) ->
      match m.member with M_fn f -> Some f | M_handler _ | M_state _ | M_type _ | M_error -> None)
    ms

(* Runs [go] on each function of an `extend` block. One whose own `[K: Eq]` has the name of a
   parameter of the extended type restates it, as a method in the type's module does (D0066). *)
let each_extension (env : Env.t) ~extended members go =
  let params = Ty.params (Annot.type_expr env extended) in
  List.iter
    (fun (f : fn_def) ->
      let own = Annot.type_params env f.type_params in
      let restated =
        List.filter_map
          (fun (p : Ty.param) ->
            List.find_opt (fun (q : Ty.param) -> q.name = p.name) own
            |> Option.map (fun q -> (p.pid, q)))
          params
      in
      Env.restating env restated (fun () -> go f))
    (member_fns members)

let owner_decl (env : Env.t) (m : P.module_) (owner : name) =
  Option.bind (type_def m owner) (fun (d : Def.t) -> Hashtbl.find_opt env.decls d.id)

let self_of (owner : Decl.t option) =
  match owner with Some d -> Decl.self_type d | None -> Ty.Error

let mono_at (env : Env.t) (span : Mori_diag.Span.t) t =
  Option.iter (fun (d : Def.t) -> Hashtbl.replace env.values d.id (Ty.mono t)) (Env.def_at env span)

(** A handler's parameters and result, as a [Ref] sends to it; no [->] returns [()] (D0062). *)
let handler_of (env : Env.t) ~owner (h : handler) : Proto.handler =
  {
    owner = Some owner;
    name = h.handler_name.text;
    labels = Def.param_labels h.params;
    names =
      List.filter_map
        (fun (p : param) ->
          match p.param with Param { name; _ } -> Some name.text | Self_param _ -> None)
        h.params;
    params =
      List.filter_map
        (fun (p : param) ->
          match p.param with
          | Param { annot; _ } -> Some (Annot.type_expr env annot)
          | Self_param _ -> None)
        h.params;
    result = (match h.result with Some t -> Annot.type_expr env t | None -> Ty.unit);
    site = h.handler_name.span;
    result_site = Option.map (fun (t : type_expr) -> t.span) h.result;
  }

let member_handlers (ms : member list) =
  List.filter_map
    (fun (m : member) ->
      match m.member with M_handler h -> Some h | M_fn _ | M_state _ | M_type _ | M_error -> None)
    ms

(* An actor's header, handlers and [State], the record of its fields (D0041, D0053). *)
let actor_signature (env : Env.t) (a : Def.t) ~header (members : member list) =
  let header_types =
    List.filter_map
      (fun (p : param) ->
        match p.param with
        | Param { name; annot; _ } ->
            let t = Annot.type_expr env annot in
            mono_at env name.span t;
            Some t
        | Self_param _ -> None)
      (Option.value header ~default:[])
  in
  Hashtbl.replace env.headers a.id header_types;
  let fields =
    List.filter_map
      (fun (mem : member) ->
        match mem.member with
        | M_state { state_name; annot; _ } ->
            let t = Annot.type_expr env annot in
            mono_at env state_name.span t;
            Option.map (fun d -> (d, t)) (Env.def_at env state_name.span)
        | M_fn f ->
            sign env ~self:Ty.Error f;
            Option.iter
              (fun (d : Def.t) ->
                Hashtbl.replace env.actor_fns d.id a;
                let keyword = { mem.span with stop = mem.span.start + String.length "fn" } in
                Hashtbl.replace env.actor_fn_keywords (a.id, d.name) keyword)
              (Env.def_at env (fn_name f).span);
            None
        | M_handler _ | M_type _ | M_error -> None)
      members
  in
  Option.iter
    (fun (state : Def.t) ->
      Hashtbl.replace env.decls state.id { def = state; params = []; body = Record fields })
    (Hashtbl.find_opt env.prog.states a.id);
  Hashtbl.replace env.handlers a.id (List.map (handler_of env ~owner:a) (member_handlers members))

let signatures (env : Env.t) (m : P.module_) =
  List.iter
    (fun (i : item) ->
      match i.item with
      | I_fn ({ fn_name = Fn_in_type { type_name; _ }; _ } as f) ->
          let owner = owner_decl env m type_name in
          sign env ?owner ~self:(self_of owner) f
      | I_fn f -> sign env ~self:Ty.Error f
      | I_extern { functions; _ } -> List.iter (sign env ~self:Ty.Error) (member_fns functions)
      | I_extend { extended; members } ->
          each_extension env ~extended members (fun f ->
              sign env ~self:(Annot.type_expr env extended) f)
      | I_actor { header; members; protocols; actor_name } ->
          Option.iter
            (fun (a : Def.t) ->
              Hashtbl.replace env.protocols a.id
                (List.filter_map (fun (q : qualified) -> Env.def_at env q.name.span) protocols);
              actor_signature env a ~header members)
            (type_def m actor_name)
      | I_protocol { protocol_name; members; _ } ->
          (* A protocol's `on` members are messages that its actors handle (D0041). *)
          Option.iter
            (fun (d : Def.t) ->
              Hashtbl.replace env.handlers d.id
                (List.map (handler_of env ~owner:d) (member_handlers members)))
            (type_def m protocol_name)
      | I_const { const_name; annot; value; const_owner = _ } -> (
          match Env.def_at env const_name.span with
          | None -> ()
          | Some d ->
              Option.iter
                (fun a -> Hashtbl.replace env.values d.id (Ty.mono (Annot.type_expr env a)))
                annot;
              Hashtbl.replace env.consts d.id
                (Unchecked
                   { const_module = m; const_name; pub = Option.is_some i.pub; annot; value }))
      | I_type _ | I_impl _ | I_derive _ | I_test _ | I_error -> ())
    (items m)

(** {1 Pass 4: bodies} *)

let bind_params (ctx : Ctx.t) (params : param list) (types : Ty.t list) =
  if List.length params = List.length types then
    List.iter2
      (fun (p : param) t ->
        let span = match p.param with Self_param _ -> p.span | Param { name; _ } -> name.span in
        Pat.bind_name ctx ~bind:(Pat.mono ctx) span t)
      params types

let check_body ?(returns = true) (ctx : Ctx.t) (b : body) ~result =
  let ctx = { ctx with result = (if returns then Some result else None) } in
  Infer.within_item ctx (fun () -> ignore (Stmts.body ctx b (Ctx.expect_for result)))

(** Checks a function's body against the type its signature gave it. *)
let fn_body (ctx : Ctx.t) (f : fn_def) (fn_type : Ty.t) =
  let ctx = { ctx with comptime = f.comptime } in
  match (f.fn_body, Ty.repr fn_type) with
  | Some b, Fn (params, result) ->
      bind_params ctx f.params params;
      check_body ctx b ~result
  | Some b, (Con _ | Tuple _ | Var _ | Param _ | Error) -> check_body ctx b ~result:Ty.Error
  | None, _ -> ()

(* A function with a definition has its type from pass 3; a member that the resolver gave
   no definition, such as an `impl`'s, has its type made here. *)
let defined_fn (ctx : Ctx.t) (f : fn_def) =
  match Env.def_at ctx.env (fn_name f).span with
  | Some d -> (
      match Hashtbl.find_opt ctx.env.values d.id with
      | Some s -> fn_body ctx f s.body
      | None -> fn_body ctx f Ty.Error)
  | None -> fn_body ctx f Ty.Error

let member_bodies (ctx : Ctx.t) ~self (ms : member list) =
  List.iter
    (fun (mem : member) ->
      match mem.member with
      | M_fn f -> fn_body ctx f (fn_type ctx.env ~self f)
      | M_handler _ | M_state _ | M_type _ | M_error -> ())
    ms

let actor_bodies (ctx : Ctx.t) (ms : member list) =
  List.iter
    (fun (mem : member) ->
      match mem.member with
      | M_state { init; state_name; annot = _ } -> (
          match
            Option.bind (Env.def_at ctx.env state_name.span) (fun (d : Def.t) ->
                Hashtbl.find_opt ctx.env.values d.id)
          with
          | Some s -> Infer.within_item ctx (fun () -> Infer.check ctx init s.body)
          | None -> Infer.within_item ctx (fun () -> ignore (Infer.infer ctx init)))
      | M_fn f -> defined_fn ctx f
      | M_handler h -> (
          let params =
            List.map
              (fun (p : param) ->
                match p.param with
                | Self_param _ -> Ty.Error
                | Param { annot; _ } -> Annot.type_expr ctx.env annot)
              h.params
          in
          let result =
            match h.result with Some t -> Annot.type_expr ctx.env t | None -> Ty.unit
          in
          match h.body with
          | Some b ->
              bind_params ctx h.params params;
              check_body { ctx with in_handler = true } b ~result
          | None -> ())
      | M_type _ | M_error -> ())
    ms

let bodies (env : Env.t) (m : P.module_) =
  let ctx = Infer.context env m in
  List.iter
    (fun (i : item) ->
      match i.item with
      | I_fn f -> defined_fn ctx f
      | I_extend { extended; members } -> each_extension env ~extended members (defined_fn ctx)
      | I_impl { target; members; protocol = _ } ->
          member_bodies ctx ~self:(Annot.type_expr env target) members
      | I_protocol { members; protocol_name; _ } ->
          (* A default method's [self] is any type that implements the protocol (D0044). *)
          let self =
            match
              Option.bind (type_def m protocol_name) (fun (d : Def.t) ->
                  Hashtbl.find_opt env.prog.selves d.id)
            with
            | Some s -> Ty.Param { pid = s.id; name = s.name }
            | None -> Ty.Error
          in
          member_bodies ctx ~self members
      | I_derive { target; members; derived = _ } ->
          let self =
            match Env.def_at env target.span with
            | Some d -> Ty.Param { pid = d.id; name = d.name }
            | None -> Ty.Error
          in
          member_bodies ctx ~self members
      | I_actor { members; _ } -> actor_bodies ctx members
      | I_test { test_body; _ } ->
          (* A test is no function, so nothing in it returns but its blocks (D0088). *)
          check_body ctx test_body ~returns:false ~result:Ty.unit
      | I_const { const_name; _ } -> (
          match Env.def_at env const_name.span with
          | Some d -> (
              match Hashtbl.find_opt env.consts d.id with
              | Some (Unchecked item) -> Infer.const_item env d item
              | Some Checking | None -> ())
          | None -> ())
      | I_type _ | I_extern _ | I_error -> ())
    (items m);
  (* A script's statements run in order, as one body (D0012). Code that `Mori.eval` checks
     must end with the type it asks for (D0085). *)
  let statements =
    List.filter_map (function Top_stmt s -> Some s | Top_item _ -> None) m.file.top
  in
  match env.returns with
  | Some expected when not m.std ->
      Infer.within_item ctx (fun () ->
          Plugin_result.statements ctx statements ~span:m.file.span expected)
  | Some _ | None ->
      (* A plugin's last statement is its value, though nothing says here what type the host asks
         for. *)
      let expect : Ctx.expect = if Option.is_some env.prog.plugin then Infer else Discard in
      let rec go ?before = function
        | [] -> ()
        | [ last ] -> ignore (Stmts.last_stmt ?before ctx last expect ~ends_script:true)
        | s :: rest ->
            Stmts.stmt ?before ctx s;
            go ~before:s rest
      in
      if statements <> [] then Infer.within_item ctx (fun () -> go statements)
