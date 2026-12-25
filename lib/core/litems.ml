(* A checked program lowered to Core: the definitions the program uses, and what running it
   does. Lowering starts from the entry, a script's statements or a module's `main`, and
   lowers each function, constant and dictionary the first time something uses it, so a
   program's Core holds only what it can reach. *)

open Mori_diag
open Mori_syntax
open Ast
module Def = Mori_resolve.Def
module P = Mori_resolve.Program
module Env = Mori_types.Env
module Ty = Mori_types.Ty
module Known = Mori_types.Known
module Proto = Mori_types.Proto
module L = Lctx

let mk = Ir.mk

(** {1 Where the code is} *)

let fn_name (f : fn_def) =
  match f.fn_name with Fn_plain n | Fn_sigil n | Fn_in_type { name = n; _ } -> n

let member_fns (ms : member list) =
  List.filter_map
    (fun (m : member) ->
      match m.member with M_fn f -> Some f | M_handler _ | M_state _ | M_type _ | M_error -> None)
    ms

(* Indexes the code of every function and constant that has a definition. *)
let index (st : L.state) =
  let add span source =
    match Env.def_at st.env span with
    | Some (d : Def.t) -> Hashtbl.replace st.sources d.id source
    | None -> ()
  in
  List.iter
    (fun (m : P.module_) ->
      List.iter
        (function
          | Top_stmt _ -> ()
          | Top_item (i : item) -> (
              match i.item with
              | I_fn f -> add (fn_name f).span (L.Fn_src (m, f))
              | I_extend { members; _ } ->
                  List.iter (fun f -> add (fn_name f).span (L.Fn_src (m, f))) (member_fns members)
              | I_protocol { protocol_name; members; _ } -> (
                  match Env.def_at st.env protocol_name.span with
                  | Some protocol ->
                      List.iter
                        (fun (f : fn_def) ->
                          if Option.is_some f.fn_body then
                            Hashtbl.replace st.defaults (protocol.id, (fn_name f).text)
                              { L.in_module = m; code = f; protocol; lowered = None })
                        (member_fns members)
                  | None -> ())
              | I_const { const_name; value; _ } -> add const_name.span (L.Const_src (m, value))
              | I_actor { actor_name; header; members; protocols = _ } -> (
                  match Env.def_at st.env actor_name.span with
                  | Some actor_def ->
                      let code =
                        { L.actor_def; header = Option.value header ~default:[]; members }
                      in
                      add actor_name.span (L.Actor_src (m, code));
                      List.iter
                        (fun f -> add (fn_name f).span (L.Actor_fn_src (m, f, code)))
                        (member_fns members)
                  | None -> ())
              | I_extern { library; functions; abi = _ } ->
                  List.iter
                    (fun f -> add (fn_name f).span (L.Extern_src (m, library, f)))
                    (member_fns functions)
              | I_type { c_struct = true; type_name; _ } -> (
                  match Hashtbl.find_opt m.types type_name.text with
                  | Some s ->
                      List.iter
                        (fun (p : Def.t) ->
                          if Option.is_none p.site then
                            Hashtbl.replace st.sources p.id (L.Struct_ptr_src (m, s)))
                        (P.values_of (P.namespace st.prog s) "ptr")
                  | None -> ())
              | I_type { c_struct = false; _ } | I_impl _ | I_derive _ | I_test _ | I_error -> ()))
        m.file.top)
    st.prog.order

(** {1 Functions} *)

let value_type (st : L.state) (d : Def.t) =
  match Hashtbl.find_opt st.env.values d.id with Some s -> s.body | None -> Ty.Error

(* A function's parameters: a variable for each, with its definition bound to it, and
   which one is [self] and whether it is [var self] (D0029). *)
let params (ctx : L.t) (ps : param list) =
  List.fold_right
    (fun (p : param) (vars, self) ->
      match p.param with
      | Self_param { var_ } ->
          let ty =
            match L.def_at ctx p.span with Some d -> value_type ctx.st d | None -> Ty.Error
          in
          let v = L.fresh ctx "self" ty in
          (v :: vars, Some (v, var_))
      | Param { name; _ } -> (
          match L.def_at ctx name.span with
          | Some d -> (L.bind ctx d (value_type ctx.st d) :: vars, self)
          | None -> Ice.fail "Litems.params: parameter `%s` has no definition" name.text))
    ps ([], None)

(* Whether a function or handler declared with [result] returns [()]: it has no [->], or
   [-> ()]. Its body's last value is then ignored (D0062). Mori has no type aliases, so no
   other result is [()]. *)
let returns_unit (result : type_expr option) =
  match result with
  | None | Some { ty = T_unit; _ } -> true
  | Some { ty = T_named _ | T_option _ | T_tuple _ | T_function _ | T_error; _ } -> false

(** A function: its dictionaries, then its parameters. A [var self] method's [self] is a variable
    that starts as the parameter, and it returns [self] beside its result (D0029). *)
let fn_lambda (ctx : L.t) ~name ~dicts (f : fn_def) =
  let span = (fn_name f).span in
  let vars, self = params ctx f.params in
  let body =
    match f.fn_body with Some b -> b | None -> Ice.fail "Litems.fn_lambda: `%s` has no body" name
  in
  let discard = returns_unit f.result in
  let code =
    match self with
    | Some (param, true) ->
        let self = L.fresh ctx "self" param.ty in
        L.mutable_ ctx self;
        let ctx = { ctx with self = Some self; var_self = true } in
        mk span
          (Ir.Let_mut
             {
               var = self;
               value = L.var span param;
               body = Lexpr.paired ctx self ~name:"result" (Lexpr.body ~discard ctx body);
             })
    | Some (param, false) -> Lexpr.body ~discard { ctx with self = Some param } body
    | None -> Lexpr.body ~discard ctx body
  in
  mk span (Ir.Lam { params = dicts @ vars; body = code; name })

(* A variable for each dictionary a function's bounds need, and the context that finds
   them. *)
let with_dicts (ctx : L.t) bounds =
  let vars =
    List.map
      (fun ((p : Ty.param), (b : Def.t)) ->
        (p, b, L.fresh ctx (String.lowercase_ascii b.name ^ "_" ^ p.name) Ty.Error))
      bounds
  in
  let dicts =
    List.map
      (fun ((p : Ty.param), (b : Def.t), v) -> ((p.pid, b.id), L.var Span.(point ~file:0 0) v))
      vars
  in
  ({ ctx with dicts }, List.map (fun (_, _, v) -> v) vars)

(** {1 Actors} *)

let state_fields (code : L.actor_code) =
  List.filter_map
    (fun (m : member) ->
      match m.member with
      | M_state { state_name; init; annot = _ } -> Some (state_name, init)
      | M_fn _ | M_handler _ | M_type _ | M_error -> None)
    code.members

let state_type (st : L.state) (code : L.actor_code) =
  match Hashtbl.find_opt st.prog.states code.actor_def.id with
  | Some state -> Ty.Con (state, [])
  | None -> Ty.Error

(* The context a handler or private function runs in: its state is [self], which starts as
   the [state] parameter, and the header's values are parameters after it. *)
let actor_context (st : L.state) m (code : L.actor_code) =
  let ctx = L.context st m in
  let state = L.fresh ctx "state" (state_type st code) in
  let header, _ = params ctx code.header in
  let fields = Hashtbl.create 8 in
  List.iteri
    (fun i ((name : name), _) ->
      match L.def_at ctx name.span with
      | Some d -> Hashtbl.replace fields d.id i
      | None -> Ice.fail "Litems.actor_context: field `%s` has no definition" name.text)
    (state_fields code);
  let self = L.fresh ctx "self" state.ty in
  L.mutable_ ctx self;
  ( { ctx with self = Some self; var_self = true; actor = Some { fields; header } },
    state,
    header,
    self )

(* A handler's or private function's code: a function of the state, the header's values and
   its own parameters, giving its changed state beside its result (D0029). *)
let actor_lambda (st : L.state) m (code : L.actor_code) ~name ~(ps : param list) ~result
    (body : body) =
  let ctx, state, header, self = actor_context st m code in
  let own, _ = params ctx ps in
  let span = body.span in
  let code =
    mk span
      (Ir.Let_mut
         {
           var = self;
           value = L.var span state;
           body =
             Lexpr.paired ctx self ~name:"result"
               (Lexpr.body ~discard:(returns_unit result) ctx body);
         })
  in
  mk span (Ir.Lam { params = (state :: header) @ own; body = code; name })

(* A function private to an actor (D0077). *)
let actor_fn (st : L.state) m (code : L.actor_code) (d : Def.t) (f : fn_def) =
  match f.fn_body with
  | Some body ->
      actor_lambda st m code
        ~name:(code.actor_def.name ^ "." ^ Def.signature d)
        ~ps:f.params ~result:f.result body
  | None -> Ice.fail "Litems.actor_fn: `%s` has no body" d.name

(* The primitive a standard actor's handler is (D0057): [time.ManualClock.now()]. *)
let actor_prim (code : L.actor_code) what =
  let prefix =
    if code.actor_def.module_path = "std/prelude" then ""
    else L.module_tail code.actor_def.module_path ^ "."
  in
  prefix ^ code.actor_def.name ^ "." ^ what

(* A standard actor's handler without a body is a primitive of the state, the header's values
   and its own, which gives its result; the state it keeps is the runtime's. *)
let built_in_handler (st : L.state) m (code : L.actor_code) ~message ~(ps : param list) span =
  let ctx = L.context st m in
  let state = L.fresh ctx "state" (state_type st code) in
  let header, _ = params ctx code.header in
  let own, _ = params ctx ps in
  let args = List.map (L.var span) ((state :: header) @ own) in
  let result = L.prim span (actor_prim code message) args in
  mk span
    (Ir.Lam
       {
         params = (state :: header) @ own;
         body = mk span (Ir.Tuple [ L.var span state; result ]);
         name = code.actor_def.name ^ "." ^ message;
       })

(* The first state: each field's initializer in order, which sees the header and the fields
   before it (D0041). A standard actor whose handlers are primitives makes its state with
   one too. *)
let actor_init (st : L.state) m (code : L.actor_code) ~built_in =
  let ctx = L.context st m in
  let header, _ = params ctx code.header in
  let span = code.actor_def.site |> Option.value ~default:(Span.point ~file:0 0) in
  let body =
    if built_in then L.prim span (actor_prim code "init") (List.map (L.var span) header)
    else
      let fields = state_fields code in
      let rec go = function
        | [] ->
            let values =
              List.map
                (fun ((name : name), _) ->
                  L.var name.span (L.local ctx (Lexpr.def_of ctx name.span)))
                fields
            in
            mk span (Ir.Record { type_name = "State"; fields = values; floats = [] })
        | ((name : name), init) :: rest ->
            let value = Lexpr.expr ctx init in
            let d = Lexpr.def_of ctx name.span in
            let var = L.bind ctx d (value_type st d) in
            L.mutable_ ctx var;
            mk name.span (Ir.Let_mut { var; value; body = go rest })
      in
      go fields
  in
  mk span (Ir.Lam { params = header; body; name = Def.signature code.actor_def })

(* The handlers a [Ref] can send to. Only the runtime sends [upgrade], during hot reload,
   which the interpreter does not do (D0053). *)
let sendable (code : L.actor_code) =
  List.filter_map
    (fun (mem : member) ->
      match mem.member with
      | M_handler h when h.handler_name.text <> "upgrade" -> Some h
      | M_handler _ | M_fn _ | M_state _ | M_type _ | M_error -> None)
    code.members

(* A handler's message: its name and labels, as a send names it: [set(_:to:)]. *)
let message_of (h : handler) =
  h.handler_name.text ^ "("
  ^ String.concat ""
      (List.map (function Some l -> l ^ ":" | None -> "_:") (Def.param_labels h.params))
  ^ ")"

(* A standard actor whose handlers have no bodies, which the runtime provides (D0057). *)
let is_built_in handlers = List.exists (fun (h : handler) -> Option.is_none h.body) handlers

(** The primitives standard actor [d] needs, if its handlers have no bodies (D0057): one for its
    state, and one for each handler. *)
let actor_prims (st : L.state) (d : Def.t) =
  match Hashtbl.find_opt st.sources d.id with
  | Some (Actor_src (_, code)) when is_built_in (sendable code) ->
      actor_prim code "init" :: List.map (fun h -> actor_prim code (message_of h)) (sendable code)
  | Some (Actor_src _ | Fn_src _ | Const_src _ | Actor_fn_src _ | Extern_src _ | Struct_ptr_src _)
  | None ->
      []

(* An actor, lowered when something spawns it: every handler a [Ref] can send to, since a
   [Ref] to a protocol reaches whichever actor it refers to. *)
let actor (st : L.state) (d : Def.t) : Ir.actor =
  match Hashtbl.find_opt st.sources d.id with
  | Some (Actor_src (m, code)) ->
      let handlers = sendable code in
      let built_in = is_built_in handlers in
      let handler (h : handler) : Ir.handler =
        let message = message_of h in
        let code =
          match h.body with
          | Some body ->
              actor_lambda st m code
                ~name:(d.name ^ "." ^ message)
                ~ps:h.params ~result:h.result body
          | None -> built_in_handler st m code ~message ~ps:h.params h.handler_name.span
        in
        { message; code }
      in
      {
        actor_name = d.name;
        init = actor_init st m code ~built_in;
        handlers = List.map handler handlers;
        takes_down = Mori_types.Actors.takes_down st.env d;
        main_thread = Mori_types.Actors.main_thread st.env d;
      }
  | Some (Fn_src _ | Const_src _ | Actor_fn_src _ | Extern_src _ | Struct_ptr_src _) | None ->
      Ice.fail "Litems.actor: `%s` is not an actor" d.name

let definition (st : L.state) (d : Def.t) =
  match Hashtbl.find_opt st.sources d.id with
  | Some (Fn_src (m, f)) ->
      let ctx = L.context st m in
      let s = Lexpr.scheme ctx d in
      let ctx, dicts = with_dicts ctx (Dicts.bounds ctx s) in
      fn_lambda ctx ~name:(Def.signature d) ~dicts f
  | Some (Actor_fn_src (m, f, code)) -> actor_fn st m code d f
  | Some (Const_src (m, Some value)) -> (
      match L.constant st value.span with Some c -> c | None -> Lexpr.expr (L.context st m) value)
  | Some (Const_src (_, None)) ->
      let span = match d.site with Some s -> s | None -> Span.point ~file:0 0 in
      L.prim span (L.prim_key st d) []
  | Some (Actor_src _) -> Ice.fail "Litems.definition: actor `%s` is not a value" d.name
  | Some (Extern_src _ | Struct_ptr_src _) ->
      Ice.fail "Litems.definition: C function `%s` has no Mori code" d.name
  | None -> Ice.fail "Litems.definition: `%s` has no code" d.name

(* A default method takes the dictionary of the type it runs for, which its calls of the
   protocol's other methods use (D0044). *)
let default_method (st : L.state) (dm : L.default) =
  let ctx = L.context st dm.in_module in
  let self = L.fresh ctx "self_dict" Ty.Error in
  let pid =
    match Hashtbl.find_opt st.prog.selves dm.protocol.id with Some s -> s.id | None -> -1
  in
  let ctx = { ctx with dicts = [ ((pid, dm.protocol.id), L.var (fn_name dm.code).span self) ] } in
  fn_lambda ctx ~name:(dm.protocol.name ^ "." ^ (fn_name dm.code).text) ~dicts:[ self ] dm.code

(* The global of a default method, lowered once something uses it. *)
let default_global (st : L.state) (dm : L.default) =
  match dm.lowered with
  | Some g -> g
  | None ->
      let g = L.dict_global st (dm.protocol.name ^ "." ^ (fn_name dm.code).text) in
      dm.lowered <- Some g;
      st.extra <- (g, fun () -> default_method st dm) :: st.extra;
      g

(** {1 Dictionaries} *)

let target_name (t : Ty.t) =
  match Ty.repr t with
  | Con (d, _) ->
      if d.module_path = "std/prelude" then d.name else L.module_tail d.module_path ^ "." ^ d.name
  | Tuple _ -> "Tuple"
  | Fn _ | Var _ | Param _ | Error -> Ice.fail "Litems.target_name: no built-in impl for this type"

(* The primitive a built-in impl's method is: the operators' own, and otherwise the type's
   name with the method's. *)
let built_in_prim (ctx : L.t) (protocol : Def.t) target name =
  let k = L.known ctx in
  if Known.is protocol k.add then "+"
  else if Known.is protocol k.subtract then "-"
  else if Known.is protocol k.negate then "neg"
  else if Known.is protocol k.multiply then "*"
  else if Known.is protocol k.divide then "/"
  else if Known.is protocol k.remainder then "%"
  else target_name target ^ "." ^ name

(* A dictionary whose methods are primitives, each passed the dictionaries the impl
   requires before its own arguments; with requirements, a function of them. *)
let built_in_dict (ctx : L.t) span (protocol : Def.t) target ~requires =
  let needs =
    List.map (fun (b : Def.t) -> L.fresh ctx (String.lowercase_ascii b.name) Ty.Error) requires
  in
  let method_ (name, arity) =
    Lexpr.eta ctx span name
      (List.init arity (fun _ -> Ty.Error))
      (fun args ->
        L.prim span (built_in_prim ctx protocol target name) (List.map (L.var span) needs @ args))
  in
  let dict = mk span (Ir.Tuple (List.map method_ (Dicts.methods ctx protocol))) in
  if needs = [] then dict
  else mk span (Ir.Lam { params = needs; body = dict; name = protocol.name })

(** The primitives the built-in types' impls call (D0064), which the checker's table promises and
    the interpreter must provide. *)
let built_in_impl_prims (st : L.state) =
  let ctx =
    L.context st
      (match P.find_module st.prog st.main with Some m -> m | None -> Ice.fail "no main module")
  in
  Hashtbl.fold
    (fun _ impls keys ->
      List.fold_left
        (fun keys (i : Proto.impl) ->
          match i.source with
          | Built_in ->
              List.map
                (fun (name, _) -> built_in_prim ctx i.protocol i.target name)
                (Dicts.methods ctx i.protocol)
              @ keys
          | Written _ | Derived _ -> keys)
        keys impls)
    st.env.impls []

(* An impl the program wrote: each method its own function, or the protocol's default
   given this dictionary. *)
let written_dict (ctx : L.t) span (g : Ir.global) (protocol : Def.t) (i : Proto.impl) =
  let members =
    List.find_map
      (fun (m : P.module_) ->
        List.find_map
          (function
            | Top_item { item = I_impl { target; members; _ }; _ } when target.span = span ->
                Some (m, member_fns members)
            | Top_item _ | Top_stmt _ -> None)
          m.file.top)
      ctx.st.prog.order
  in
  let m, fns =
    match members with
    | Some found -> found
    | None -> Ice.fail "Litems.written_dict: impl not found"
  in
  let own name = List.find_opt (fun f -> (fn_name f).text = name) fns in
  let method_ (name, arity) =
    (* A written `Show`'s [debug] is its [show]. *)
    let name = if Known.is protocol (L.known ctx).show && name = "debug" then "show" else name in
    match own name with
    | Some f ->
        let label =
          Printf.sprintf "%s.%s (impl %s)" (Dicts.type_head i.target) name protocol.name
        in
        fn_lambda (L.context ctx.st m) ~name:label ~dicts:[] f
    | None -> (
        match Hashtbl.find_opt ctx.st.defaults (protocol.id, name) with
        | Some dm ->
            let default = default_global ctx.st dm in
            Lexpr.eta ctx span name
              (List.init arity (fun _ -> Ty.Error))
              (fun args -> L.app span (mk span (Ir.Global default)) (mk span (Ir.Global g) :: args))
        | None -> Ice.fail "Litems.written_dict: `%s` has no `%s`" protocol.name name)
  in
  mk span (Ir.Tuple (List.map method_ (Dicts.methods ctx protocol)))

let dictionary (st : L.state) (key : L.impl_key) (g : Ir.global) =
  let ctx =
    L.context st
      (match P.find_module st.prog st.main with Some m -> m | None -> Ice.fail "no main module")
  in
  let span = Span.point ~file:0 0 in
  match key with
  | Tuple_impl (pid, arity) ->
      let protocol =
        match
          List.find_opt
            (fun (d : Def.t) -> d.id = pid)
            (Known.operators st.env.known
            @ [ st.env.known.show; st.env.known.to_json; st.env.known.from_json ])
        with
        | Some p -> p
        | None -> Ice.fail "Litems.dictionary: no protocol %d" pid
      in
      built_in_dict ctx span protocol (Ty.Tuple []) ~requires:(List.init arity (fun _ -> protocol))
  | Impl i -> (
      match i.source with
      | Built_in -> built_in_dict ctx span i.protocol i.target ~requires:(List.map snd i.requires)
      | Written span -> written_dict ctx span g i.protocol i
      | Derived span -> Derive.dict ctx span i)

(** {1 C functions} *)

(* The C function [d], declared as [f], which the program calls by [g]. *)
let extern_fn (ctx : L.t) (d : Def.t) g library (f : Ast.fn_def) : Ir.extern_fn =
  let span = match d.site with Some s -> s | None -> Span.point ~file:0 0 in
  match (Lexpr.scheme ctx d).body with
  | Fn (params, result) ->
      {
        ext = g;
        c_name = d.name;
        symbol = (match f.c_symbol with Some (s, _) -> s | None -> d.name);
        library;
        c_params =
          List.map2
            (fun (p : param) t : Ir.c_param ->
              let var =
                match p.param with
                | Param { var_; _ } -> Option.is_some var_
                | Self_param _ -> false
              in
              { param_type = Lc_type.of_type ctx span t; var })
            f.params params;
        c_result = Lc_type.of_type ctx span result;
        blocking = Option.is_some f.blocking;
        ext_span = span;
      }
  | Con _ | Tuple _ | Var _ | Param _ | Error ->
      Ice.fail "Litems.extern_fn: C function `%s` has no function type" d.name

(** {1 The program} *)

(* Lowers what the entry uses, then what that uses, until nothing is left. *)
let rec drain (st : L.state) =
  match (Queue.take_opt st.pending, st.to_make) with
  | Some d, _ ->
      let g = L.global st d in
      (match Hashtbl.find_opt st.sources d.id with
      | Some (Extern_src (m, library, f)) ->
          st.externs <- extern_fn (L.context st m) d g library f :: st.externs
      | Some (Struct_ptr_src (m, s)) -> (
          let span = match s.site with Some s -> s | None -> Span.point ~file:0 0 in
          match Lc_type.of_type (L.context st m) span (Ty.Con (s, [])) with
          | C_struct c ->
              st.pointer_fns <-
                { pointer_fn = g; op = Copy_struct c; op_span = span } :: st.pointer_fns
          | C_sized _ | C_int64 | C_double | C_float | C_bool | C_int | C_uint | C_long | C_ulong
          | C_size | C_ptr | C_void | C_bytes | C_fn _ ->
              Ice.fail "Litems.drain: the C struct `%s` is no struct" s.name)
      | Some (Fn_src _ | Const_src _ | Actor_src _ | Actor_fn_src _) | None ->
          L.define st g (definition st d));
      drain st
  | None, (key, g) :: rest ->
      st.to_make <- rest;
      L.define st g (dictionary st key g);
      drain st
  | None, [] -> (
      match st.extra with
      | (g, make) :: rest ->
          st.extra <- rest;
          L.define st g (make ());
          drain st
      | [] -> (
          match Queue.take_opt st.actors_pending with
          | Some d ->
              st.actors <- (L.actor_global st d, actor st d) :: st.actors;
              drain st
          | None -> ()))

let unstartable (d : Def.t) =
  Ice.fail "Litems.run_main: `main` in `%s` returns no `Result`, which E0121 rules out"
    d.module_path

(* A module program runs `main` with the root capabilities; an error it returns is
   written as `error: ` and its `show`, and the program exits with status 1 (D0027). *)
let run_main (ctx : L.t) (d : Def.t) =
  let span = match d.site with Some s -> s | None -> Span.point ~file:0 0 in
  let result =
    L.app span (mk span (Ir.Global (L.global ctx.st d))) [ L.prim span "script.env" [] ]
  in
  let k = L.known ctx in
  let error_type =
    match Ty.repr (value_type ctx.st d) with
    | Fn (_, r) -> (
        match Ty.repr r with
        | Con (_, [ _; e ]) -> e
        | Con _ | Tuple _ | Fn _ | Var _ | Param _ | Error -> unstartable d)
    | Con _ | Tuple _ | Var _ | Param _ | Error -> unstartable d
  in
  L.share ctx span "outcome" Ty.Error result (fun outcome ->
      mk span
        (Ir.Switch
           {
             scrutinee = outcome;
             cases =
               [
                 (Ir.Tag (Lexpr.constructor_of ctx k.result "Ok"), L.unit span);
                 ( Ir.Tag (Lexpr.constructor_of ctx k.result "Err"),
                   L.prim span "main.failed"
                     [
                       Lexpr.show ctx span error_type
                         (mk span (Ir.Proj { target = outcome; index = 0 }));
                     ] );
               ];
             default = None;
           }))

(* The module's tests and doc examples, in file order (D0039). The examples were added
   after the file's own items, so they are sorted into place. *)

(** The program that running [main] does: a script's statements, or a module's [main]. *)
let tests_of ctx (m : P.module_) =
  List.sort (fun (a : Ir.test_case) b -> Int.compare a.test_span.start b.test_span.start)
  @@ List.filter_map
       (function
         | Top_item { item = I_test { test_name; name_span; test_body; example }; _ } ->
             Some
               {
                 Ir.test_name;
                 example;
                 test_span = name_span;
                 test_body = Lexpr.body ctx test_body;
               }
         | Top_item _ | Top_stmt _ -> None)
       m.file.top

(** The code the comptime phase runs (D0033): each site, lowered where it is written, as it is
    written. A sigil's site gives the sigil's [Result], so the phase can report an [Err] at the
    literal. *)
let comptime env (prog : P.t) (m : P.module_) (sites : Env.comptime_site list) =
  let st = L.create env prog ~main:m.path in
  index st;
  let lowered =
    List.map
      (fun (site : Env.comptime_site) ->
        let in_module =
          match P.find_module prog site.site_module with
          | Some m -> m
          | None -> Ice.fail "Litems.comptime: no module `%s`" site.site_module
        in
        let ctx = L.context st in_module in
        let e = site.site in
        let code =
          match (site.kind, e.expr) with
          | Comptime_sigil d, E_literal (L_sigil { text; _ }) -> Lbasic.sigil_call ctx e.span d text
          | Comptime_sigil _, _ -> Ice.fail "Litems.comptime: a sigil site is not a sigil literal"
          | (Comptime_call _ | Comptime_const _), _ -> Lexpr.expr ctx e
        in
        (site, code))
      sites
  in
  drain st;
  ( {
      Ir.defs = List.rev st.defs;
      actors = List.rev st.actors;
      main = L.unit m.file.span;
      runs_main = false;
      tests = [];
      externs = List.rev st.externs;
      pointer_fns = List.rev st.pointer_fns;
    },
    lowered )

(** The program [m] makes: running it, or with [~tests], running its tests instead. [constants]
    holds what the comptime phase computed. With [~script], it runs [m]'s statements and gives the
    last one's value even when [m] has a `main`, as `Mori.eval` runs its code (D0085). *)
let program ?(tests = false) ?(script = false) ?constants env (prog : P.t) (m : P.module_) :
    Ir.program =
  let st = L.create ?constants env prog ~main:m.path in
  index st;
  let ctx = L.context st m in
  let statements =
    List.filter_map (function Top_stmt s -> Some s | Top_item _ -> None) m.file.top
  in
  let main, runs_main, tests =
    if tests then (L.unit m.file.span, false, tests_of ctx m)
    else
      match (statements, P.values_of m.values "main") with
      | [], [ d ] when not script -> (run_main ctx d, true, [])
      | stmts, _ -> (Lexpr.stmts ctx ~span:m.file.span stmts, false, [])
  in
  drain st;
  {
    defs = List.rev st.defs;
    actors = List.rev st.actors;
    main;
    runs_main;
    tests;
    externs = List.rev st.externs;
    pointer_fns = List.rev st.pointer_fns;
  }
