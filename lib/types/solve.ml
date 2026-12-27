(* Meeting protocol needs. A need, such as `Eq` for the operands of `==` or `Ord` for
   the `T` of `max[T: Ord]`, is met by an impl whose target fits the type, given that the
   impl's own needs are met in turn, or by a type parameter's bound. A need on a type not
   known yet waits until the item is done; the evidence for each need is recorded where
   the code has it, for lowering. *)

open Mori_diag
module Def = Mori_resolve.Def

type outcome =
  | Found of Proto.evidence
  | Missing of Ty.t * Def.t
      (** the type, maybe one inside the type asked about, and the protocol it lacks: a [Map]'s key
          lacks [JsonKey] when the map lacks [Json] *)
  | Unknown  (** the type is not known well enough yet *)

(* Whether two types could unify, without binding anything: a variable fits anything. *)
let rec compatible a b =
  match (Ty.repr a, Ty.repr b) with
  | (Var _ | Error), _ | _, (Var _ | Error) -> true
  | Param p, Param q -> p.pid = q.pid
  | Con (d, xs), Con (e, ys) -> d.id = e.id && all_compatible xs ys
  | Tuple xs, Tuple ys -> all_compatible xs ys
  | Fn (ps, r), Fn (qs, s) -> all_compatible ps qs && compatible r s
  | (Param _ | Con _ | Tuple _ | Fn _), (Param _ | Con _ | Tuple _ | Fn _) -> false

and all_compatible xs ys = List.length xs = List.length ys && List.for_all2 compatible xs ys

let combine outcomes make =
  let missing =
    List.find_map (function Missing (t, p) -> Some (t, p) | Found _ | Unknown -> None) outcomes
  in
  match missing with
  | Some (t, p) -> Missing (t, p)
  | None ->
      if List.exists (function Unknown -> true | Found _ | Missing _ -> false) outcomes then Unknown
      else
        make
          (List.map
             (function
               | Found e -> e
               | Missing _ | Unknown -> Ice.fail "Solve.combine: an outcome was not found")
             outcomes)

(* A tuple implements the protocols that compare, show and encode when its elements do
   (D0064). *)
let tuple_protocol (k : Known.t) (protocol : Def.t) =
  List.exists (fun d -> Known.is d protocol) [ k.eq; k.ord; k.show; k.to_json; k.from_json ]

let tuple_impl (protocol : Def.t) ty : Proto.impl =
  {
    protocol;
    params = [];
    target = ty;
    args = [];
    requires = [];
    source = Built_in;
    package = "std";
  }

let rec solve (env : Env.t) ~level (protocol : Def.t) args ty =
  match Ty.repr ty with
  | Error -> Found Assumed
  | Var _ -> Unknown
  | Param p ->
      let bounds = Option.value (Hashtbl.find_opt env.bounds p.pid) ~default:[] in
      if List.exists (fun (b : Def.t) -> b.id = protocol.id) bounds then Found (By_bound p)
      else Missing (ty, protocol)
  | Tuple ts when args = [] && tuple_protocol env.known protocol ->
      combine
        (List.map (solve env ~level protocol []) ts)
        (fun evs -> Found (By_impl (tuple_impl protocol ty, evs)))
  | Con _ | Tuple _ | Fn _ -> (
      let fits (i : Proto.impl) =
        let pairs = List.map (fun (p : Ty.param) -> (p.pid, Env.fresh env ~level)) i.params in
        let target = Ty.subst pairs i.target and args' = List.map (Ty.subst pairs) i.args in
        if compatible target ty && all_compatible args' args then Some (i, pairs, target, args')
        else None
      in
      match
        List.filter_map fits (Option.value (Hashtbl.find_opt env.impls protocol.id) ~default:[])
      with
      | [] -> Missing (ty, protocol)
      | [ (i, pairs, target, args') ] ->
          (* The one impl that fits decides the rest, as the `Int` in `Multiply[Int]` decides
             the right side of `price * 3`. *)
          ignore (Unify.unify env.known target ty);
          List.iter2 (fun a b -> ignore (Unify.unify env.known a b)) args' args;
          combine
            (List.map
               (fun ((p : Ty.param), (needed : Def.t)) ->
                 solve env ~level needed [] (List.assoc p.pid pairs))
               i.requires)
            (fun evs -> Found (By_impl (i, evs)))
      | _ :: _ :: _ -> Unknown)

(** {1 Reporting} *)

let derivable (k : Known.t) (protocol : Def.t) =
  List.exists (fun d -> Known.is d protocol) [ k.eq; k.ord; k.show; k.to_json; k.from_json; k.json ]

(* The edit that adds `derive(P)` to the declaration of [d], when module [m] declares it as
   a variant or record type: none when it derives [P] already. *)
let derive_edit (m : Mori_resolve.Program.module_) (protocol : Def.t) (d : Def.t) =
  let open Mori_syntax.Ast in
  let declared =
    List.find_map
      (function
        | Top_item
            ({ item = I_type { type_name; derives; type_body = Variants _ | Record _; _ }; _ } as i)
          when Some type_name.span = d.site ->
            Some (i, derives)
        | Top_item _ | Top_stmt _ -> None)
      m.file.top
  in
  match declared with
  | Some (_, derives) when List.exists (fun (n : name) -> n.text = protocol.name) derives -> Some []
  | Some (_, (_ :: _ as derives)) ->
      let last = List.nth derives (List.length derives - 1) in
      let at = Span.make ~file:last.span.file ~start:last.span.stop ~stop:last.span.stop in
      Some [ Diagnostic.replace at (", " ^ protocol.name) ]
  | Some (i, []) ->
      let at = Span.make ~file:i.span.file ~start:i.span.stop ~stop:i.span.stop in
      Some [ Diagnostic.replace at (Printf.sprintf " derive(%s)" protocol.name) ]
  | None -> None

let derive_fix (ctx : Ctx.t) (protocol : Def.t) (d : Def.t) =
  match derive_edit ctx.m protocol d with
  | Some (_ :: _ as edits) -> [ Diagnostic.fix (Printf.sprintf "derive `%s`" protocol.name) edits ]
  | Some [] | None -> []

let is_opaque (ctx : Ctx.t) (d : Def.t) =
  match Hashtbl.find_opt ctx.env.decls d.id with
  | Some { body = Opaque _; _ } -> true
  | Some { body = Variants _ | Record _ | Built_in | Other; _ } | None -> false

let missing (ctx : Ctx.t) (w : Proto.wanted) lacking (protocol : Def.t) =
  let k = Ctx.known ctx in
  let opaque_note =
    match Ty.repr lacking with
    | Con (d, _) when (Known.is protocol k.from_json || Known.is protocol k.json) && is_opaque ctx d
      ->
        [
          Printf.sprintf
            "`%s` is opaque, so its module decodes it with an `impl FromJson for %s` that checks \
             the value (D0153)"
            d.name d.name;
        ]
    | Con _ | Tuple _ | Fn _ | Var _ | Param _ | Error -> []
  in
  let inner =
    if Ty.repr lacking == Ty.repr w.ty then []
    else if protocol.id = w.protocol.id then
      [
        Printf.sprintf "%s implements `%s` only when %s does" (Ctx.quoted ctx w.ty) w.protocol.name
          (Ctx.quoted ctx lacking);
      ]
    else
      [
        Printf.sprintf "%s implements `%s` only when %s implements `%s`" (Ctx.quoted ctx w.ty)
          w.protocol.name (Ctx.quoted ctx lacking) protocol.name;
      ]
  in
  let fixes =
    match Ty.repr lacking with
    | Con (d, _) when derivable k protocol -> derive_fix ctx protocol d
    | Con _ | Tuple _ | Fn _ | Var _ | Param _ | Error -> []
  in
  let param_note =
    match Ty.repr lacking with
    | Param p ->
        [
          Printf.sprintf "a type parameter has only the protocols its bounds name: `[%s: %s]`"
            p.name protocol.name;
        ]
    | Con _ | Tuple _ | Fn _ | Var _ | Error -> []
  in
  let instant_note =
    match Ty.repr lacking with
    | Con (d, []) when Known.is d k.instant && Known.is protocol k.show ->
        [
          "an `Instant` counts from when its clock started, so it means something only beside \
           another: show the `Duration` between them, such as `clock.now() - start` (D0082)";
        ]
    | Con (d, _) when Known.is d k.stream -> [ Errors.stream_note ]
    | Con _ | Tuple _ | Fn _ | Var _ | Param _ | Error -> []
  in
  let key_note =
    if Known.is protocol k.json_key then
      [
        "a JSON object's members are named by strings, so a map's keys must be `String` or an \
         integer type (D0076)";
      ]
    else []
  in
  Ctx.report ctx
    (Diagnostic.error Codes.missing_impl w.span
       (Printf.sprintf "%s does not implement `%s`" (Ctx.quoted ctx lacking) protocol.name)
       ~label:w.because
       ~notes:(inner @ opaque_note @ instant_note @ key_note @ param_note)
       ~fixes)

let unknown (ctx : Ctx.t) (w : Proto.wanted) =
  Ctx.report ctx
    (Diagnostic.error Codes.unknown_impl_type w.span
       (Printf.sprintf "cannot tell which type's `%s` to use here" w.protocol.name)
       ~label:w.because
       ~notes:[ "nothing here fixes the type; give a binding or a parameter its type" ])

let record (env : Env.t) (w : Proto.wanted) ev =
  Hashtbl.add env.evidence (w.span.file, w.span.start) (w.need, w.protocol, ev)

(* A place that asks for both of JSON's directions, of a type with neither: one error, which
   names `Json`, when the first is looked for (D0153). *)
let missing_direction (ctx : Ctx.t) (w : Proto.wanted) lacking (protocol : Def.t) =
  let k = Ctx.known ctx in
  let first = Known.is w.protocol k.to_json in
  match solve ctx.env ~level:w.level (if first then k.from_json else k.to_json) [] w.ty with
  | Missing (t, p) when compatible t lacking ->
      if first then
        missing ctx { w with protocol = k.json } lacking (if p.id = protocol.id then p else k.json)
  | Missing _ | Found _ | Unknown -> missing ctx w lacking protocol

let attempt (ctx : Ctx.t) (w : Proto.wanted) ~final =
  match solve ctx.env ~level:w.level w.protocol w.args w.ty with
  | Found ev -> record ctx.env w ev
  | Missing (t, p) when w.both -> missing_direction ctx w t p
  | Missing (t, p) -> missing ctx w t p
  | Unknown -> if final then unknown ctx w else ctx.env.wanted <- w :: ctx.env.wanted

(** Needs [protocol], with [args], of [ty] for the code at [span]. A need no impl can meet is
    reported now; one on a type not known yet waits for [finish]. *)
let require (ctx : Ctx.t) ?(args = []) ?(need = Proto.Plain) ?(both = false) ~(span : Span.t)
    ~because (protocol : Def.t) ty =
  attempt ctx { protocol; need; args; ty; span; because; both; level = ctx.level } ~final:false

(** Needs [Eq] of [key], the type of the key at [span] that goes into a map (D0154). *)
let map_key (ctx : Ctx.t) ~span key =
  require ctx ~span (Ctx.known ctx).eq key ~because:"a map's key needs `Eq` (D0154)"

(** Settles the needs that waited, once the item is done; one met may fix a type that another waits
    on, so this repeats while it makes progress. *)
let finish (ctx : Ctx.t) =
  let rec settle ws =
    ctx.env.wanted <- [];
    List.iter (fun w -> attempt ctx w ~final:false) ws;
    let left = List.rev ctx.env.wanted in
    if left <> [] && List.length left < List.length ws then settle left else left
  in
  let left = settle (List.rev ctx.env.wanted) in
  ctx.env.wanted <- [];
  List.iter (fun w -> attempt ctx w ~final:true) left

(** The protocol needs of a generic function's type parameters, for a use at [span] that
    instantiated them with [fresh]. *)
let bounds (ctx : Ctx.t) ~(span : Span.t) ~(name : string) fresh =
  let k = Ctx.known ctx in
  let direction d = Known.is d k.to_json || Known.is d k.from_json in
  List.iter
    (fun ((p : Ty.param), t) ->
      let bounds = Option.value (Hashtbl.find_opt ctx.env.bounds p.pid) ~default:[] in
      let json =
        List.exists (Known.is k.to_json) bounds && List.exists (Known.is k.from_json) bounds
      in
      List.iter
        (fun (b : Def.t) ->
          let both = json && direction b in
          require ctx ~span ~need:(Bound p.pid) ~both b t
            ~because:
              (Printf.sprintf "`%s` needs `%s: %s`" name p.name
                 (if both then k.json.name else b.name)))
        bounds)
    fresh
