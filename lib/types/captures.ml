(* Typed regex captures (design: Text, regex and binaries; D0067). Each regex literal has a
   type of its own for its named captures, which a `Regex` and the `Match` values it finds
   carry as a hidden argument: messages write them as `Regex` and `Match`. A capture is a
   `String` when every match sets it, and a `String?` when its group is optional, repeats
   from zero or sits in one branch of an alternation. *)

open Mori_diag
open Mori_syntax
module Def = Mori_resolve.Def
module P = Mori_resolve.Program

(** Whether [d] is [Regex] or [Match], which carry a regex's captures. *)
let carries (k : Known.t) (d : Def.t) = Known.is d k.regex || Known.is d k.match_

(** Each named capture with whether a match may leave it unset, in the order the groups open. *)
let optional (tree : Regex.node) =
  let rec go ~opt acc (n : Regex.node) =
    match n with
    | Group { capture = Some name; body } -> go ~opt ((name, opt) :: acc) body
    | Group { capture = None; body } -> go ~opt acc body
    | Concat ns -> List.fold_left (go ~opt) acc ns
    | Alternation ns -> List.fold_left (go ~opt:(opt || List.length ns > 1)) acc ns
    | Repeat { body; min; _ } -> go ~opt:(opt || min = 0) acc body
    | Empty | Literal _ | Any | Line_start | Line_end | Word_boundary | Not_word_boundary
    | Escape_class _ | Class _ ->
        acc
  in
  List.rev (go ~opt:false [] tree)

(** Each capture of the regex [text], written at [span], with its type. *)
let of_literal (k : Known.t) (span : Span.t) text =
  let regex = Regex.parse ~file:span.file ~offset:(span.start + 1) text in
  let optional = optional regex.tree in
  List.map
    (fun (c : Regex.capture) ->
      let string = Known.con k.string in
      let t =
        if Option.value (List.assoc_opt c.name optional) ~default:false then Known.option k string
        else string
      in
      (c, t))
    regex.captures

(** The type of a regex literal: a [Regex] whose captures are a record of their own, with one field
    per capture. *)
let literal (ctx : Ctx.t) (span : Span.t) text =
  let k = Ctx.known ctx in
  let fields =
    List.map
      (fun ((c : Regex.capture), t) -> (P.def ctx.env.prog ctx.m ~site:c.span c.name Field, t))
      (of_literal k span text)
  in
  let def =
    P.def ctx.env.prog ctx.m "Match"
      (Type
         { fields = Some (List.map fst fields); opaque = false; built_in = false; c_struct = false })
  in
  Hashtbl.replace ctx.env.decls def.id { def; params = []; body = Record fields };
  Ty.Con (k.regex, [ Known.con def ])

(** Gives a function's signature one hidden parameter for the captures of every [Regex] and [Match]
    it mentions, so a function that takes a regex returns matches with that regex's captures. The
    parameter is [None] when the signature mentions neither, or when it is its receiver's. *)
let in_signature (env : Env.t) t =
  let k = env.known in
  (* A method of `Regex` or `Match` has its receiver's parameter already. *)
  let rec existing t =
    match Ty.repr t with
    | Con (d, [ arg ]) when carries k d -> (
        match Ty.repr arg with Param p -> Some p | Con _ | Tuple _ | Fn _ | Var _ | Error -> None)
    | Con (_, ts) | Tuple ts -> List.find_map existing ts
    | Fn (ps, r) -> List.find_map existing (r :: ps)
    | Var _ | Param _ | Error -> None
  in
  let hidden = ref (existing t) in
  let given = Option.is_some !hidden in
  let param () =
    match !hidden with
    | Some p -> p
    | None ->
        let p = { Ty.pid = env.next_param; name = Ty.captures_name } in
        env.next_param <- env.next_param - 1;
        hidden := Some p;
        p
  in
  let rec go t =
    match Ty.repr t with
    | Con (d, ([] | [ Error ])) when carries k d -> Ty.Con (d, [ Param (param ()) ])
    | Con (d, args) -> Ty.Con (d, List.map go args)
    | Tuple ts -> Ty.Tuple (List.map go ts)
    | Fn (ps, r) -> Ty.Fn (List.map go ps, go r)
    | (Var _ | Param _ | Error) as t -> t
  in
  let t = go t in
  (t, if given then None else !hidden)

(** The parameter a [Regex] or [Match] declaration has for its captures. *)
let declared (env : Env.t) =
  let p = { Ty.pid = env.next_param; name = Ty.captures_name } in
  env.next_param <- env.next_param - 1;
  p
