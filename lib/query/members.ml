(* What can follow a value's or a name's dot. *)

open Mori_diag
open Mori_resolve
open Mori_types
module Pipeline = Mori_interp.Pipeline

type member = {
  meaning : Query.meaning;
  labels : Def.label list;  (** a call's, not counting [self] *)
  field_type : Ty.t option;  (** a record field's type, for the record's arguments *)
  from_protocol : bool;
}

(** The type the checker found for the expression that ends at [stop]. *)
let type_ending (c : Pipeline.checked) ~stop =
  let file = c.resolved.main.src.id in
  Option.bind c.typed (fun typed ->
      Hashtbl.fold
        (fun (f, _) ((span : Span.t), t) best ->
          if f <> file || span.stop <> stop then best
          else
            match best with
            | Some ((b : Span.t), _) when Span.length b >= Span.length span -> best
            | Some _ | None -> Some (span, t))
        typed.env.nodes None)
  |> Option.map snd

(** What the name that ends at [stop] means, if it is one of the main file's. *)
let name_ending (c : Pipeline.checked) ~stop =
  let file = c.resolved.main.src.id in
  Hashtbl.fold
    (fun (f, _) ((span : Span.t), binding) best ->
      if f = file && span.stop = stop then Some binding else best)
    c.resolved.program.uses None

let visible (c : Pipeline.checked) (d : Def.t) = d.pub || d.module_path = c.resolved.main.path

let of_def (d : Def.t) =
  {
    meaning = Definition d;
    labels = Option.value (Labels.labels_of d) ~default:[];
    field_type = None;
    from_protocol = false;
  }

let of_candidate (c : Pipeline.checked) (m : Methods.candidate) =
  match m.source with
  | Own d | Extension d -> if visible c d then Some { (of_def d) with labels = m.labels } else None
  | Of_protocol (p, _) ->
      Some
        {
          meaning = Query.Protocol_method (p.def, m.name);
          labels = m.labels;
          field_type = None;
          from_protocol = true;
        }

(** The members of a value of type [t]: a record's fields, and its methods or an actor's messages. A
    [?.] reads those of what the [optional] holds. *)
let of_type (c : Pipeline.checked) ?(optional = false) t =
  match c.typed with
  | None -> []
  | Some { env; _ } -> (
      let main = c.resolved.main in
      let ctx = Infer.context env main in
      let t =
        match Ty.repr t with
        | Con (d, [ inner ]) when optional && Known.is d env.known.option -> Ty.repr inner
        (* A literal's methods are those of `Int`, as Methods.find has it (D0031). *)
        | Var { contents = Unbound { literal = true; _ } } -> Ctx.int ctx
        | (Con _ | Tuple _ | Fn _ | Var _ | Param _ | Error) as t -> t
      in
      match Messages.referent ctx t with
      | Some (Error _) -> []
      | Some (Ok d) ->
          List.map
            (fun (h : Proto.handler) ->
              {
                meaning = Query.Handler h;
                labels = h.labels;
                field_type = None;
                from_protocol = false;
              })
            (Messages.handlers env d)
      | None ->
          let fields =
            match Records.fields_of ctx t with
            | Some (_, fields) ->
                List.map (fun (d, t) -> { (of_def d) with field_type = Some t }) fields
            | None -> []
          in
          let methods =
            match Ty.repr t with
            | Error | Var _ -> []
            | Con _ | Tuple _ | Fn _ | Param _ ->
                let direct, protocol = Methods.available env main t in
                List.filter_map (of_candidate c) (direct @ protocol)
          in
          fields @ methods)

let of_table (c : Pipeline.checked) table =
  Hashtbl.fold (fun _ defs acc -> List.filter (visible c) defs @ acc) table []

(* The functions without [self] that the protocols of the type [d] give it (D0153). *)
let on_type (c : Pipeline.checked) (d : Def.t) =
  match c.typed with
  | None -> []
  | Some { env; _ } ->
      let ctx = Infer.context env c.resolved.main in
      List.filter_map (of_candidate c) (Methods.on_type env (Methods.named_type ctx d))

(** What a module, or a type's name, has; [None] when [d] is a value, whose type says. *)
let of_name (c : Pipeline.checked) (d : Def.t) =
  let prog = c.resolved.program in
  match d.kind with
  | Module path -> (
      match Program.find_module prog path with
      | None -> Some []
      | Some m ->
          let types = Hashtbl.fold (fun _ d acc -> d :: acc) m.types [] in
          Some (List.map of_def (List.filter (visible c) types @ of_table c m.values)))
  | Type _ -> Some (List.map of_def (of_table c (Program.namespace prog d)) @ on_type c d)
  | Type_param -> Some (on_type c d)
  | Protocol | Actor _ -> Some (List.map of_def (of_table c (Program.namespace prog d)))
  | Constructor _ | Fn _ | Const | Sigil | Local _ | Field -> None

let name (m : member) =
  match m.meaning with
  | Definition d -> d.name
  | Protocol_method (_, name) -> name
  | Handler h -> h.name

(** {1 What a call may call} *)

(* Every function of [d]'s name that a call written the same way could choose (D0007). *)
let overloads (c : Pipeline.checked) (d : Def.t) =
  let prog = c.resolved.program in
  match d.kind with
  | Fn { owner; _ } ->
      let same defs = List.exists (fun (o : Def.t) -> o.id = d.id) defs in
      let all =
        match owner with
        | None ->
            Option.fold ~none:[]
              ~some:(fun (m : Program.module_) -> Program.values_of m.values d.name)
              (Program.find_module prog d.module_path)
        | Some _ ->
            Hashtbl.fold
              (fun _ table found ->
                let defs = Program.values_of table d.name in
                if same defs then defs else found)
              prog.namespaces []
      in
      d :: List.filter (fun (o : Def.t) -> o.id <> d.id && visible c o) all
  | Constructor _ | Actor _ -> [ d ]
  | Module _ | Type _ | Protocol | Type_param | Const | Sigil | Local _ | Field -> []

let named (c : Pipeline.checked) (span : Span.t) =
  match Hashtbl.find_opt c.resolved.program.uses (span.file, span.start) with
  | Some (_, One d) -> List.map of_def (overloads c d)
  | Some (_, Overloads ds) -> List.map of_def ds
  | None -> []

(** What [callee] may call, the one its arguments choose first when they choose one. *)
let rec callable c : Surround.callee -> member list = function
  | Spawned actor -> named c actor.name.span
  | Called callee -> (
      match callee.expr with
      | E_name _ -> named c callee.span
      | E_constructor q -> named c q.name.span
      | E_index { target; _ } | E_paren target -> callable c (Surround.Called target)
      | E_field { target; field; optional } -> (
          match named c field.span with
          | _ :: _ as found -> found
          | [] ->
              Option.fold ~none:[] ~some:(of_type c ~optional)
                (type_ending c ~stop:target.span.stop)
              |> List.filter (fun m -> Option.is_none m.field_type && name m = field.text))
      | E_literal _ | E_string _ | E_self | E_todo | E_unit | E_tuple _ | E_list _ | E_map _
      | E_record _ | E_block _ | E_if _ | E_match _ | E_binary_literal _ | E_spawn _ | E_unsafe _
      | E_call _ | E_try _ | E_unary _ | E_message _ | E_within _ | E_binary _ | E_error ->
          [])
