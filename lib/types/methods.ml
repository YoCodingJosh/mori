(* Method calls. `x.name(args)` calls a function whose first parameter is `self` (D0013):
   one in the namespace of x's type, one that a visible extension adds (D0038), or one of a
   protocol that x's type implements or that a type parameter's bound names. The type's own
   methods and extensions come before a protocol's, as Rust's inherent methods come before
   its traits' (D0066). Labels choose among methods of one name (D0007), and a `var self`
   method needs a place to change (D0029). *)

open Mori_diag
open Mori_syntax
module Def = Mori_resolve.Def
module P = Mori_resolve.Program
module Labels = Mori_resolve.Labels

type source =
  | Own of Def.t  (** [fn T.name(self, ...)] *)
  | Extension of Def.t  (** a method an [extend] block adds *)
  | Of_protocol of Proto.protocol * Proto.method_

type candidate = { name : string; labels : Def.label list; scheme : Ty.scheme; source : source }

(** {1 Candidates} *)

let is_method (d : Def.t) =
  match d.kind with
  | Fn { method_; _ } -> method_
  | Module _ | Type _ | Protocol | Actor _ | Type_param | Constructor _ | Const | Sigil | Local _
  | Field ->
      false

let fn_labels (d : Def.t) =
  match d.kind with
  | Fn { labels; _ } -> labels
  | Module _ | Type _ | Protocol | Actor _ | Type_param | Constructor _ | Const | Sigil | Local _
  | Field ->
      []

let of_def (env : Env.t) make (d : Def.t) =
  Option.map
    (fun scheme -> { name = d.name; labels = fn_labels d; scheme; source = make d })
    (Hashtbl.find_opt env.values d.id)

let self_of (s : Ty.scheme) =
  match s.body with
  | Fn (self :: _, _) -> Some self
  | Fn ([], _) | Con _ | Tuple _ | Var _ | Param _ | Error -> None

(* Whether a method whose [self] is [s]'s could take [receiver]. A parameter of the method
   fits anything; an integer literal fits only an integer type (D0031). *)
let takes (env : Env.t) (s : Ty.scheme) receiver =
  let rec fits a b =
    match (Ty.repr a, Ty.repr b) with
    | Param p, _ when List.exists (fun (q : Ty.param) -> q.pid = p.pid) s.quantified -> true
    | _, (Var { contents = Unbound { literal = true; _ } } as v) -> (
        match Ty.repr a with
        | Con (d, []) -> Known.is_integer env.known d
        | Con _ | Tuple _ | Fn _ | Var _ | Param _ | Error -> Solve.compatible a v)
    | Con (d, xs), Con (e, ys) ->
        d.id = e.id && List.length xs = List.length ys && List.for_all2 fits xs ys
    | Tuple xs, Tuple ys -> List.length xs = List.length ys && List.for_all2 fits xs ys
    | (Con _ | Tuple _ | Fn _ | Var _ | Param _ | Error), _ -> Solve.compatible a b
  in
  match self_of s with Some self -> fits self receiver | None -> false

let own_methods (env : Env.t) (d : Def.t) =
  match Hashtbl.find_opt env.prog.namespaces d.id with
  | None -> []
  | Some table ->
      Hashtbl.fold
        (fun _ defs acc ->
          List.filter_map
            (fun d -> if is_method d then of_def env (fun d -> Own d) d else None)
            defs
          @ acc)
        table []

(* The extensions visible in [m] (D0038), and those that the receiver's own module adds to
   one instantiation of its type, which are the type's own wherever it is (D0066). *)
let extensions (env : Env.t) (m : P.module_) receiver =
  let home =
    match Ty.repr receiver with
    | Con (d, _) -> (
        match P.find_module env.prog d.module_path with
        | Some home when home.path <> m.path ->
            List.filter (fun (e : Def.t) -> e.pub) home.extensions
        | Some _ | None -> [])
    | Tuple _ | Fn _ | Var _ | Param _ | Error -> []
  in
  let visible = P.visible_extensions m in
  List.filter_map
    (fun d -> if is_method d then of_def env (fun d -> Extension d) d else None)
    (visible @ List.filter (fun d -> not (List.memq d visible)) home)

(* A protocol's methods, or with [self] false its functions without one, which no value has
   (D0153). *)
let protocol_methods ?(self = true) (p : Proto.protocol) =
  List.filter (fun (m : Proto.method_) -> m.has_self = self) p.methods
  |> List.map (fun (m : Proto.method_) ->
      { name = m.name; labels = m.labels; scheme = m.scheme; source = Of_protocol (p, m) })

(* The protocols whose methods [receiver] has: a type parameter's bounds, or those with an
   impl that fits. They are in the order they are declared, as notes list them. *)
let protocols (env : Env.t) receiver =
  let all = Hashtbl.fold (fun _ p acc -> p :: acc) env.protos [] in
  let having =
    match Ty.repr receiver with
    | Param p ->
        let bounds = Option.value (Hashtbl.find_opt env.bounds p.pid) ~default:[] in
        List.filter
          (fun (q : Proto.protocol) -> List.exists (fun (b : Def.t) -> b.id = q.def.id) bounds)
          all
    | Con _ ->
        List.filter
          (fun (q : Proto.protocol) ->
            List.exists
              (fun (i : Proto.impl) ->
                let s = { Ty.quantified = i.params; body = Ty.Fn ([ i.target ], Ty.unit) } in
                takes env s receiver)
              (Option.value (Hashtbl.find_opt env.impls q.def.id) ~default:[]))
          all
    | Tuple _ | Fn _ | Var _ | Error -> []
  in
  List.sort (fun (p : Proto.protocol) (q : Proto.protocol) -> compare p.def.id q.def.id) having

(** Every method [receiver] has, in the module [m]: its own and extensions first, then its
    protocols'. *)
let available (env : Env.t) (m : P.module_) receiver =
  let direct =
    (match Ty.repr receiver with
      | Con (d, _) -> own_methods env d
      | Tuple _ | Fn _ | Var _ | Param _ | Error -> [])
    @ extensions env m receiver
  in
  ( List.filter (fun c -> takes env c.scheme receiver) direct,
    List.concat_map (fun p -> protocol_methods p) (protocols env receiver) )

(** The functions without [self] that [receiver]'s protocols give it, called as [T.name] (D0153). *)
let on_type (env : Env.t) receiver =
  List.concat_map (protocol_methods ~self:false) (protocols env receiver)

(** {1 Choosing by labels} *)

let fits (c : candidate) supplied =
  List.length c.labels = List.length supplied && List.for_all2 Labels.fits c.labels supplied

(** How a method's identity reads, as D0007 writes it: [replace(matches:with:)]. *)
let signature (c : candidate) =
  let label = function Some l -> l ^ ":" | None -> "_:" in
  c.name ^ "(" ^ String.concat "" (List.map label c.labels) ^ ")"

let module_of (c : candidate) =
  match c.source with
  | Own d | Extension d -> d.module_path
  | Of_protocol (p, _) -> p.def.module_path

type choice =
  | Chosen of candidate
  | No_method
  | No_labels of candidate list
  | Ambiguous of candidate list

let choose ~name (direct, protocol) supplied =
  let named = List.filter (fun c -> c.name = name) in
  let direct = named direct and protocol = named protocol in
  let tier cs = List.filter (fun c -> fits c supplied) cs in
  match (tier direct, tier protocol) with
  | [ c ], _ | [], [ c ] -> Chosen c
  | (_ :: _ :: _ as cs), _ | [], (_ :: _ :: _ as cs) -> Ambiguous cs
  | [], [] -> if direct = [] && protocol = [] then No_method else No_labels (direct @ protocol)

(** {1 Reports} *)

let type_name (ctx : Ctx.t) receiver = Ctx.quoted ctx receiver

(* The modules that add [name] to the receiver's type but are not imported here. *)
let unimported (ctx : Ctx.t) receiver name =
  let visible = P.visible_extensions ctx.m in
  Hashtbl.fold
    (fun _ (m : P.module_) acc ->
      if
        List.exists
          (fun (d : Def.t) ->
            d.name = name && d.pub && is_method d
            && (not (List.memq d visible))
            &&
            match Hashtbl.find_opt ctx.env.values d.id with
            | Some s -> takes ctx.env s receiver
            | None -> false)
          m.extensions
      then m.path :: acc
      else acc)
    ctx.env.prog.modules []
  |> List.sort_uniq compare

(* The types that [name] is a method of when the receiver's type has other arguments, as
   [create] is [Dir[ReadWrite]]'s and not [Dir[Read]]'s (D0063, D0066). *)
let other_instantiations (ctx : Ctx.t) receiver name =
  match Ty.repr receiver with
  | Con (d, _ :: _) ->
      own_methods ctx.env d @ extensions ctx.env ctx.m receiver
      |> List.filter_map (fun c ->
          match self_of c.scheme with
          | Some (Con (e, _) as self) when c.name = name && e.id = d.id -> Some (type_name ctx self)
          | Some _ | None -> None)
      |> List.sort_uniq compare
  | Con (_, []) | Tuple _ | Fn _ | Var _ | Param _ | Error -> []

(* Whether [name] is a method of a list, which a stream's values make (D0169). *)
let of_list (ctx : Ctx.t) receiver name =
  Errors.is_stream ctx receiver
  && List.exists (fun c -> c.name = name) (own_methods ctx.env (Ctx.known ctx).list)

(* What to do instead when the method [field] names is a field: read it, or put parentheses around it
   to call the function it holds. With `?.` the function may be missing, so nothing calls it. *)
let field_instead ctx ~(target : Ast.expr) ~optional receiver (field : Ast.name) =
  let named ((d : Def.t), _) = d.name = field.text in
  let found =
    Option.bind (Records.fields_of ctx receiver) (fun (_, fields) -> List.find_opt named fields)
  in
  match Option.map (fun (_, t) -> Ty.repr t) found with
  | None -> ([], [])
  | Some (Fn _) when not optional ->
      let parentheses =
        [
          Diagnostic.replace (Span.point ~file:target.span.file target.span.start) "(";
          Diagnostic.replace (Span.point ~file:field.span.file field.span.stop) ")";
        ]
      in
      ( [ Printf.sprintf "`%s` is a field that holds a function, not a method" field.text ],
        [ Diagnostic.fix "call it with parentheses around the field" parentheses ] )
  | Some (Fn _) ->
      ( [
          Printf.sprintf
            "`%s` is a field that holds a function, not a method; match on the value to call it"
            field.text;
        ],
        [] )
  | Some (Con _ | Tuple _ | Var _ | Param _ | Error) ->
      ( [ Printf.sprintf "`%s` is a field, not a method; read it without parentheses" field.text ],
        [] )

let unknown (ctx : Ctx.t) ~(target : Ast.expr) ~optional receiver (field : Ast.name)
    (direct, protocol) =
  let names = List.sort_uniq compare (List.map (fun c -> c.name) (direct @ protocol)) in
  let suggestion = Mori_resolve.Suggest.closest field.text names in
  let on_list = of_list ctx receiver field.text in
  let label, fixes =
    if on_list then (None, Errors.to_list_fix ctx target.span ~found:receiver)
    else Mori_resolve.Hints.did_you_mean field.span suggestion
  in
  let list_note = if on_list then [ Errors.stream_note ] else [] in
  let field_note, field_fixes = field_instead ctx ~target ~optional receiver field in
  let type_notes =
    if List.exists (fun c -> c.name = field.text) (on_type ctx.env receiver) then
      let on =
        match Ty.repr receiver with
        | Con (d, _) -> d.name
        | Param p -> p.name
        | Tuple _ | Fn _ | Var _ | Error -> "T"
      in
      [
        Printf.sprintf "`%s` takes no `self`, so it is called on the type: `%s.%s(...)`" field.text
          on field.text;
      ]
    else []
  in
  let import_notes =
    List.map
      (fun path ->
        Printf.sprintf "`%s` adds `%s` in an `extend` block; import it to use it (D0038)" path
          field.text)
      (unimported ctx receiver field.text)
  in
  let instantiation_notes =
    match other_instantiations ctx receiver field.text with
    | [] -> []
    | types -> [ Printf.sprintf "`%s` is a method of %s only" field.text (Coverage.listed types) ]
  in
  Ctx.report ctx
    (Diagnostic.error Codes.unknown_method field.span
       (Printf.sprintf "%s has no method `%s`" (type_name ctx receiver) field.text)
       ?label ~fixes:(field_fixes @ fixes)
       ~notes:(list_note @ field_note @ type_notes @ import_notes @ instantiation_notes))

let no_labels (ctx : Ctx.t) ?(what = "method") ~(span : Span.t) receiver (cs : candidate list)
    supplied =
  let quoted = List.map (fun c -> "`" ^ signature c ^ "`") cs in
  let notes =
    match quoted with
    | [ one ] -> [ "it is declared as " ^ one ]
    | _ :: _ :: _ when List.length quoted <= 4 ->
        [ "the candidates are " ^ String.concat ", " quoted ]
    | [] | _ :: _ :: _ -> []
  in
  let nearest =
    List.filter_map
      (fun c ->
        if List.length c.labels = List.length supplied then
          Some (List.length (Labels.edits_for c.labels supplied), c)
        else None)
      cs
    |> List.sort (fun (a, _) (b, _) -> compare a b)
  in
  let fixes =
    match nearest with
    | (n, c) :: _ when n > 0 ->
        [
          Diagnostic.fix
            (Printf.sprintf "call `%s`" (signature c))
            (Labels.edits_for c.labels supplied);
        ]
    | _ :: _ | [] -> []
  in
  Ctx.report ctx
    (Diagnostic.error Codes.call_labels span
       (Printf.sprintf "no %s `%s` of %s takes the labels `%s`" what (List.hd cs).name
          (type_name ctx receiver) (Labels.shape supplied))
       ~notes ~fixes)

let ambiguous (ctx : Ctx.t) ?(what = "methods") ~(span : Span.t) receiver (cs : candidate list) =
  let modules = List.sort_uniq compare (List.map module_of cs) in
  let notes =
    if List.length modules > 1 then
      [
        Printf.sprintf "%s each add it, and this module sees them all (D0038)"
          (String.concat " and " (List.map (fun m -> "`" ^ m ^ "`") modules));
      ]
    else [ "nothing here tells them apart; give the receiver a more specific type" ]
  in
  Ctx.report ctx
    (Diagnostic.error Codes.ambiguous_call span
       (Printf.sprintf "%s has %d %s that fit `%s`" (type_name ctx receiver) (List.length cs) what
          (signature (List.hd cs)))
       ~notes)

(** {1 Calls} *)

let takes_var_self (env : Env.t) (c : candidate) =
  match c.source with
  | Own d | Extension d -> Hashtbl.mem env.var_self d.id
  | Of_protocol (_, m) -> m.var_self

let record (env : Env.t) (field : Ast.name) (c : candidate) =
  let choice : Env.method_choice =
    match c.source with
    | Own d | Extension d -> Function d
    | Of_protocol (p, m) -> Protocol_method (p.def, m.name)
  in
  Hashtbl.replace env.methods (field.span.file, field.span.start) choice

(* The method's type for this call, with its own bounds and, for a protocol's method, the
   receiver's impl required. *)
let instantiate (ctx : Ctx.t) (field : Ast.name) receiver (c : candidate) =
  let t, fresh = Env.instantiate_with ctx.env ~level:ctx.level c.scheme in
  (match c.source with
  | Own d | Extension d -> Solve.bounds ctx ~span:field.span ~name:d.name fresh
  | Of_protocol (p, _) ->
      let of_proto (q : Ty.param) =
        q.pid = p.self.pid || List.exists (fun (r : Ty.param) -> r.pid = q.pid) p.params
      in
      Solve.bounds ctx ~span:field.span ~name:c.name
        (List.filter (fun (q, _) -> not (of_proto q)) fresh);
      let args =
        List.map
          (fun (q : Ty.param) -> Option.value (List.assq_opt q fresh) ~default:Ty.Error)
          p.params
      in
      (* Without [self] among its parameters, nothing else says whose function it is. *)
      Option.iter
        (fun self -> ignore (Unify.unify (Ctx.known ctx) self receiver))
        (List.assq_opt p.self fresh);
      Solve.require ctx ~span:field.span ~args p.def receiver
        ~because:(Printf.sprintf "`.%s()` is a method of `%s`" c.name p.def.name));
  t

(** The type of the method [field] names for [receiver], as a function whose first parameter is
    [self], or [None] once the reason is reported. [target] is the receiver's expression, which a
    [var self] method changes, and [optional] says whether the call is [target?.field(...)]. *)
let find (ctx : Ctx.t) ~(target : Ast.expr) ~(field : Ast.name) ~optional receiver supplied =
  let receiver =
    match Ty.repr receiver with
    | Var { contents = Unbound { literal = true; _ } } ->
        (* An integer literal's methods are `Int`'s, as an unconstrained literal is an `Int`
           (D0031). *)
        ignore (Unify.unify (Ctx.known ctx) receiver (Ctx.int ctx));
        receiver
    | Var _ | Con _ | Tuple _ | Fn _ | Param _ | Error -> receiver
  in
  match Ty.repr receiver with
  | Error -> None
  | Var _ ->
      Errors.unknown_receiver ctx ~span:target.span ~what:(Printf.sprintf "`.%s()`" field.text);
      None
  | Con _ | Tuple _ | Fn _ | Param _ -> (
      let found = available ctx.env ctx.m receiver in
      match choose ~name:field.text found supplied with
      | Chosen c ->
          record ctx.env field c;
          let direct, protocol = found in
          let others =
            List.filter_map
              (fun o -> if o == c || o.name <> c.name then None else Some (o, o.labels))
              (direct @ protocol)
          in
          List.iter (Ctx.report ctx)
            (Labels.deciding_puns ~chosen:c.labels ~others ~signature supplied);
          if takes_var_self ctx.env c then
            Place.changeable ctx target ~by:c.name ~at:field.span ~optional;
          Some (instantiate ctx field receiver c)
      | No_method ->
          unknown ctx ~target ~optional receiver field found;
          None
      | No_labels cs ->
          no_labels ctx ~span:field.span receiver cs supplied;
          None
      | Ambiguous cs ->
          ambiguous ctx ~span:field.span receiver cs;
          None)

(** {1 Functions on a type} *)

(* No protocol gives [t] a function [field] names. *)
let not_on_type (ctx : Ctx.t) (t : Def.t) receiver (field : Ast.name) candidates =
  let declaring =
    Hashtbl.fold
      (fun _ (p : Proto.protocol) names ->
        if List.exists (fun c -> c.name = field.text) (protocol_methods ~self:false p) then
          p.def.name :: names
        else names)
      ctx.env.protos []
    |> List.sort_uniq compare
  in
  let quoted = List.map (fun p -> "`" ^ p ^ "`") declaring in
  let notes =
    match (declaring, Ty.repr receiver) with
    | [], _ -> []
    | first :: _, Param _ when t.name <> "Self" ->
        [
          Printf.sprintf
            "`%s` is a function of %s; a type parameter has it with the bound `[%s: %s]`" field.text
            (Coverage.listed quoted) t.name first;
        ]
    | _ :: _, (Param _ | Con _ | Tuple _ | Fn _ | Var _ | Error) ->
        [
          Printf.sprintf "`%s` is a function of %s, which `%s` does not implement" field.text
            (Coverage.listed quoted) t.name;
        ]
  in
  let suggestion =
    Mori_resolve.Suggest.closest field.text (List.map (fun c -> c.name) candidates)
  in
  let label, fixes = Mori_resolve.Hints.did_you_mean field.span suggestion in
  Ctx.report ctx
    (Diagnostic.error Codes.not_in_module field.span
       (Printf.sprintf "`%s` has no function or constant `%s`" t.name field.text)
       ?label ~fixes ~notes)

(** The type in [T.name], when a protocol's function without [self] is what [field] names (D0153).
*)
let owner (ctx : Ctx.t) (field : Ast.name) =
  Hashtbl.find_opt ctx.env.prog.on_types (field.span.file, field.span.start)

(* The type that the name [t] is before a dot, with any arguments. *)
let named_type (ctx : Ctx.t) (t : Def.t) : Ty.t =
  match (Hashtbl.find_opt ctx.env.prog.self_aliases t.id, Hashtbl.find_opt ctx.env.decls t.id) with
  | Some extended, _ -> Annot.type_expr ctx.env extended
  | None, Some decl -> Con (t, List.map (fun _ -> Ctx.fresh ctx) decl.params)
  | None, None when Def.is_type_param t -> Param { pid = t.id; name = t.name }
  | None, None -> Con (t, [])

(** The type of the function without [self] that [field] names on the type [t], or [None] once the
    reason is reported. [supplied] is the call's arguments, or [None] when it is not called. *)
let find_on_type (ctx : Ctx.t) ~(target : Ast.expr) ~(field : Ast.name) (t : Def.t) supplied =
  let receiver = named_type ctx t in
  (* Lowering finds the dictionary for a type's name as it does for a receiver. *)
  Env.record ctx.env target.span target.id receiver;
  let all = on_type ctx.env receiver in
  let choice =
    match (supplied, List.filter (fun c -> c.name = field.text) all) with
    | Some supplied, _ -> choose ~name:field.text ([], all) supplied
    | None, [] -> No_method
    | None, [ c ] -> Chosen c
    | None, (_ :: _ :: _ as cs) -> Ambiguous cs
  in
  match choice with
  | Chosen c ->
      record ctx.env field c;
      Some (instantiate ctx field receiver c)
  | No_method ->
      not_on_type ctx t receiver field all;
      None
  | No_labels cs ->
      no_labels ctx ~what:"function" ~span:field.span receiver cs
        (Option.value supplied ~default:[]);
      None
  | Ambiguous cs ->
      ambiguous ctx ~what:"functions" ~span:field.span receiver cs;
      None
