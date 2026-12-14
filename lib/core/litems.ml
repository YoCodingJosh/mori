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
      match m.member with M_fn f -> Some f | M_handler _ | M_state _ | M_error -> None)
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
              | I_type _ | I_impl _ | I_derive _ | I_actor _ | I_test _ | I_extern _ | I_error -> ()
              ))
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

(* Whether [f] returns [()]: it has no [->], or [-> ()]. Its body's last value is then
   ignored (D0062). Mori has no type aliases, so no other result is [()]. *)
let returns_unit (f : fn_def) =
  match f.result with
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
  let discard = returns_unit f in
  let code =
    match self with
    | Some (param, true) ->
        let self = L.fresh ctx "self" param.ty in
        L.mutable_ ctx self;
        let ctx = { ctx with self = Some self; var_self = true } in
        let result = L.fresh ctx "result" Ty.Error in
        mk span
          (Ir.Let_mut
             {
               var = self;
               value = L.var span param;
               body =
                 L.let_ span result (Lexpr.body ~discard ctx body)
                   (mk span (Ir.Tuple [ L.var span self; L.var span result ]));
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

let definition (st : L.state) (d : Def.t) =
  match Hashtbl.find_opt st.sources d.id with
  | Some (Fn_src (m, f)) ->
      let ctx = L.context st m in
      let s = Lexpr.scheme ctx d in
      let ctx, dicts = with_dicts ctx (Dicts.bounds ctx s) in
      fn_lambda ctx ~name:(Def.signature d) ~dicts f
  | Some (Const_src (m, Some value)) -> (
      match L.constant st value.span with Some c -> c | None -> Lexpr.expr (L.context st m) value)
  | Some (Const_src (_, None)) ->
      let span = match d.site with Some s -> s | None -> Span.point ~file:0 0 in
      L.prim span (L.prim_key st d) []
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
            (Known.operators st.env.known @ [ st.env.known.show; st.env.known.json ])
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

(** {1 The program} *)

(* Lowers what the entry uses, then what that uses, until nothing is left. *)
let rec drain (st : L.state) =
  match (Queue.take_opt st.pending, st.to_make) with
  | Some d, _ ->
      let g = L.global st d in
      L.define st g (definition st d);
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
      | [] -> ())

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
        | Con _ | Tuple _ | Fn _ | Var _ | Param _ | Error -> Ty.Error)
    | Con _ | Tuple _ | Var _ | Param _ | Error -> Ty.Error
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
  ({ Ir.defs = List.rev st.defs; main = L.unit m.file.span; runs_main = false; tests = [] }, lowered)

(** The program [m] makes: running it, or with [~tests], running its tests instead. [constants]
    holds what the comptime phase computed. *)
let program ?(tests = false) ?constants env (prog : P.t) (m : P.module_) : Ir.program =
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
      | [], [ d ] -> (run_main ctx d, true, [])
      | stmts, _ -> (Lexpr.stmts ctx ~span:m.file.span stmts, false, [])
  in
  drain st;
  { defs = List.rev st.defs; main; runs_main; tests }
