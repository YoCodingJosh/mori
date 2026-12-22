(* Typed holes (design.md "Holes", D0069). `todo` fills any place a value goes, so a program
   runs while incomplete, and reaching one crashes. Once every body is checked, each hole
   reports the type it needs, the values in scope that fit, and expressions one step away
   that fill it: a method on a value in scope whose arguments are other values in scope, a
   constant in the type's namespace or a function there that takes nothing, or a
   constructor that takes nothing.

   Candidates are tried on fresh copies of each signature against types with no unknowns
   left, so trying one binds only its own fresh variables and changes no type the program
   has. *)

open Mori_diag
module Def = Mori_resolve.Def
module P = Mori_resolve.Program

(** At most this many candidates are listed, nearest values first. *)
let max_candidates = 5

type local = { def : Def.t; ty : Ty.t }

(* A parameter that generalizing a `let` made, which a negative id marks; it stands for an
   unknown type rather than one the program declares. *)
let generalized (p : Ty.param) = p.pid < 0

(* Whether [t] has no unknown parts left, so comparing it binds nothing of the program's. *)
let rec settled t =
  match Ty.repr t with
  | Var _ | Error -> false
  | Param p -> not (generalized p)
  | Con (_, ts) | Tuple ts -> List.for_all settled ts
  | Fn (ps, r) -> List.for_all settled ps && settled r

(* [t] with its generalized parameters as unknowns, which print as `_`. *)
let rec loosen t =
  match Ty.repr t with
  | Param p when generalized p -> Ty.Error
  | Param _ | Var _ | Error -> t
  | Con (d, ts) -> Con (d, List.map loosen ts)
  | Tuple ts -> Tuple (List.map loosen ts)
  | Fn (ps, r) -> Fn (List.map loosen ps, loosen r)

let locals (env : Env.t) defs =
  List.filter_map
    (fun (d : Def.t) ->
      match Hashtbl.find_opt env.values d.id with
      | Some { quantified = []; body } when settled body -> Some { def = d; ty = body }
      | Some _ | None -> None)
    defs

let unifies (env : Env.t) a b = Solve.compatible a b && Result.is_ok (Unify.unify env.known a b)

(* Whether the fresh variables a candidate's signature was given meet their bounds, and the
   protocol the method comes from has an impl for them. *)
let needs_met (env : Env.t) fresh ~receiver (source : Methods.source) =
  let met (protocol : Def.t) args t =
    match Solve.solve env ~level:1 protocol args t with
    | Found _ -> true
    | Missing _ | Unknown -> false
  in
  List.for_all
    (fun ((p : Ty.param), v) ->
      List.for_all
        (fun b -> met b [] v)
        (Option.value (Hashtbl.find_opt env.bounds p.pid) ~default:[]))
    fresh
  &&
  match source with
  | Own _ | Extension _ -> true
  | Of_protocol (proto, _) ->
      let arg (p : Ty.param) =
        List.find_map (fun ((q : Ty.param), v) -> if q.pid = p.pid then Some v else None) fresh
      in
      let args = List.filter_map arg proto.params in
      List.length args = List.length proto.params && met proto.def args receiver.ty

(* `receiver.name(label: value, ...)`, if the method gives [expected] and other values in
   scope fill each of its parameters. *)
let method_call (env : Env.t) ~expected all (receiver : local) (c : Methods.candidate) =
  let body, fresh = Env.instantiate_with env ~level:1 c.scheme in
  match Ty.repr body with
  | Fn (self :: params, result)
    when unifies env self receiver.ty && unifies env result expected
         && List.length params = List.length c.labels ->
      let fill param =
        List.find_opt (fun (l : local) -> l.def.id <> receiver.def.id && unifies env param l.ty) all
      in
      (* Filling binds the signature's fresh variables, so its needs are checked after. *)
      let args = List.filter_map fill params in
      if List.length args <> List.length params || not (needs_met env fresh ~receiver c.source) then
        None
      else
        let arg label (l : local) =
          match label with Some label -> label ^ ": " ^ l.def.name | None -> l.def.name
        in
        Some
          (Printf.sprintf "%s.%s(%s)" receiver.def.name c.name
             (String.concat ", " (List.map2 arg c.labels args)))
  | Fn _ | Con _ | Tuple _ | Var _ | Param _ | Error -> None

(* Whether [c] is one of an integer's bit operations or a `wrapping_add` (D0129): the methods that
   give an integer back as its own type. They stand for operators, which are no candidates either,
   and would otherwise be offered for every `Int`. *)
let on_bits (env : Env.t) (receiver : local) (c : Methods.candidate) =
  match (c.source, Ty.repr receiver.ty, Ty.repr c.scheme.body) with
  | Own _, Con (d, []), Fn (_, result) ->
      Known.is_integer env.known d && Protocols.same_type result receiver.ty
  | (Own _ | Extension _ | Of_protocol _), (Con _ | Tuple _ | Fn _ | Var _ | Param _ | Error), _ ->
      false

let method_calls (env : Env.t) (m : P.module_) ~depth ~expected all =
  List.concat_map
    (fun (receiver : local) ->
      let direct, protocol = Methods.available env m receiver.ty in
      let direct = List.filter (fun c -> not (on_bits env receiver c)) direct in
      (* A block captures even a `var` by value (D0043), so only a `var` bound at
         the hole's own depth can receive a `var self` call (D0029). *)
      let writable =
        match receiver.def.kind with
        | Local { var = true } ->
            Option.value (Hashtbl.find_opt env.depths receiver.def.id) ~default:0 = depth
        | Local { var = false }
        | Module _ | Type _ | Protocol | Actor _ | Type_param | Constructor _ | Fn _ | Const | Sigil
        | Field ->
            false
      in
      (* An operator's method is written as the operator, so it is no candidate. *)
      let protocol =
        List.filter
          (fun (c : Methods.candidate) ->
            match c.source with
            | Of_protocol (p, _) -> not (List.exists (Known.is p.def) (Known.operators env.known))
            | Own _ | Extension _ -> true)
          protocol
      in
      let by_name (a : Methods.candidate) (b : Methods.candidate) = compare a.name b.name in
      List.filter_map
        (fun c ->
          if writable || not (Methods.takes_var_self env c) then
            method_call env ~expected all receiver c
          else None)
        (List.sort by_name direct @ List.sort by_name protocol))
    all

(* Whether code in [m] may name [d], which another module defines. *)
let reachable (m : P.module_) (d : Def.t) =
  d.module_path = m.path || d.module_path = "std/prelude" || d.pub

(* `Money.zero` and `Money.empty()`: constants in the namespace of [expected]'s type, and
   functions there that take nothing, that give it (D0070). *)
let namespace_calls (env : Env.t) (m : P.module_) ~expected =
  match Ty.repr expected with
  | Con (t, _) when reachable m t -> (
      match Hashtbl.find_opt env.prog.namespaces t.id with
      | None -> []
      | Some table ->
          let gives scheme = Env.instantiate env ~level:1 scheme in
          Hashtbl.fold (fun _ defs acc -> defs @ acc) table []
          |> List.filter (fun (d : Def.t) -> d.module_path = m.path || d.pub)
          |> List.filter_map (fun (d : Def.t) ->
              match (d.kind, Hashtbl.find_opt env.values d.id) with
              | Const, Some scheme when unifies env (gives scheme) expected ->
                  Some (Printf.sprintf "%s.%s" t.name d.name)
              | Fn { method_ = false; labels = []; _ }, Some scheme -> (
                  match Ty.repr (gives scheme) with
                  | Fn ([], result) when unifies env result expected ->
                      Some (Printf.sprintf "%s.%s()" t.name d.name)
                  | Fn _ | Con _ | Tuple _ | Var _ | Param _ | Error -> None)
              | ( ( Const | Fn _ | Module _ | Type _ | Protocol | Actor _ | Type_param
                  | Constructor _ | Sigil | Local _ | Field ),
                  (Some _ | None) ) ->
                  None)
          |> List.sort compare)
  | Con _ | Tuple _ | Fn _ | Var _ | Param _ | Error -> []

(* Constructors of [expected]'s type that take nothing, such as `None` or `Red`. *)
let constructors (env : Env.t) (m : P.module_) ~expected =
  match Ty.repr expected with
  | Con (t, _) when reachable m t -> (
      match Hashtbl.find_opt env.decls t.id with
      | Some { body = Variants cs; _ } ->
          List.filter_map
            (fun ((c : Def.t), fields) -> if fields = [] then Some c.name else None)
            cs
      | Some { body = Record _ | Opaque _ | Built_in | Other; _ } | None -> [])
  | Con _ | Tuple _ | Fn _ | Var _ | Param _ | Error -> []

let rec take n = function x :: rest when n > 0 -> x :: take (n - 1) rest | _ :: _ | [] -> []

(** The report for the hole at [span], whose type is [t], with the locals [defs] in scope. *)
let report_one (env : Env.t) (m : P.module_) ~(span : Span.t) ~depth t defs =
  let here = m.path in
  let print t = Ty_print.to_string ~here t in
  let needs t = Printf.sprintf "`todo` needs a value of type `%s`" (print t) in
  let unfixed =
    ("`todo` stands for a value whose type nothing here fixes yet", "any type fits here so far", [])
  in
  let message, label, details =
    match Ty.repr t with
    | Var _ -> unfixed
    | Param p when generalized p -> unfixed
    | (Error | Param _ | Con _ | Tuple _ | Fn _) when not (settled t) ->
        (* Only partly known: say what is known, and offer nothing that might not fit. *)
        (needs (loosen t), "expected " ^ print (loosen t), [])
    | Error | Param _ | Con _ | Tuple _ | Fn _ ->
        let all = locals env defs in
        let calls = method_calls env m ~depth ~expected:t all in
        let candidates =
          take max_candidates
            (calls @ namespace_calls env m ~expected:t @ constructors env m ~expected:t)
        in
        (* A value is listed when it fits the hole itself or a candidate calls a method on it. *)
        let receives (l : local) =
          List.exists (fun c -> String.starts_with ~prefix:(l.def.name ^ ".") c) candidates
        in
        let shown = List.filter (fun (l : local) -> Protocols.same_type l.ty t || receives l) all in
        let line heading = function [] -> [] | items -> [ (heading, String.concat ", " items) ] in
        ( needs t,
          "expected " ^ print t,
          line "in scope"
            (List.map (fun (l : local) -> Printf.sprintf "%s: %s" l.def.name (print l.ty)) shown)
          @ line "candidates" candidates )
  in
  Env.report env (Diagnostic.hole Codes.hole span message ~label ~details)

(** Reports every hole in [m]. *)
let report (env : Env.t) (m : P.module_) =
  Hashtbl.iter
    (fun (file, id) defs ->
      if file = m.src.id then
        match Hashtbl.find_opt env.nodes (file, id) with
        | Some (_, t) when Ty.is_error t -> (* an error here is reported already *) ()
        | Some (span, t) ->
            let depth = Option.value (Hashtbl.find_opt env.hole_depths (file, id)) ~default:0 in
            report_one env m ~span ~depth t defs
        | None -> ())
    env.prog.holes
