(* What an index can be used on. [xs[i]] and [m[key]] read a list and a map, and nothing else has
   an index; anything else in brackets is reported here, with what to write instead. *)

open Mori_diag

let error (ctx : Ctx.t) span message ?fixes note =
  Ctx.report ctx (Diagnostic.error Codes.bad_index span message ?fixes ~notes:[ note ])

(* Reports [given] values, not one, in the brackets at [brackets] after a list or map of type [t]. *)
let wrong_count (ctx : Ctx.t) ~(brackets : Span.t) t ~given =
  error ctx brackets
    (Printf.sprintf "an index of %s is one value, but %s" (Ctx.quoted ctx t)
       (if given = 0 then "none is given" else Printf.sprintf "%d are given" given))
    "a list takes a position and a map a key; a list inside a list takes an index of its own, as \
     `rows[0][1]`"

(* A string or bytes has a list of its parts, which [parts] gives: reading one of them goes through
   that list, and changing one cannot. *)
let in_parts (ctx : Ctx.t) ~(target : Span.t) t ~parts ~each =
  let message = Printf.sprintf "%s has no index" (Ctx.quoted ctx t) in
  if ctx.assigning then
    error ctx target message
      (Printf.sprintf "%s is never changed in place; make a new one and assign that"
         (Ctx.quoted ctx t))
  else
    error ctx target message
      (Printf.sprintf "`.%s()` gives a list with %s" parts each)
      ~fixes:
        [
          Diagnostic.fix
            (Printf.sprintf "index `.%s()`" parts)
            [
              Diagnostic.replace
                (Span.point ~file:target.file target.stop)
                (Printf.sprintf ".%s()" parts);
            ];
        ]

(* Reports an index on the value at [target], whose type [t] has none. *)
let none (ctx : Ctx.t) ~(target : Span.t) t =
  let k = Ctx.known ctx in
  let plain note = error ctx target (Printf.sprintf "%s has no index" (Ctx.quoted ctx t)) note in
  match Ty.repr t with
  | Error -> ()
  | Var _ when not (Errors.is_literal t) -> Errors.unknown_receiver ctx ~span:target ~what:"`[...]`"
  | Con (d, _) when Known.is d k.string ->
      in_parts ctx ~target t ~parts:"chars" ~each:"one string per character (D0018)"
  | Con (d, _) when Known.is d k.bytes ->
      in_parts ctx ~target t ~parts:"to_list" ~each:"each byte as a `UInt8`"
  | Con (d, _) when Known.is d k.option ->
      plain "it may hold no value; take the value out first, with `if let Some(x) = ...` or `?`"
  | Con (d, _) when Known.is d k.stream ->
      error ctx target
        (Printf.sprintf "%s has no index" (Ctx.quoted ctx t))
        Errors.stream_note
        ~fixes:(Errors.to_list_fix ctx target ~found:t)
  | Tuple _ -> plain "a pattern takes a tuple apart: `let (first, second) = pair`"
  | Fn _ -> plain "parentheses call a function: `f(x)`"
  | Con _ | Var _ | Param _ -> plain "only a list and a map have one: `xs[0]` and `m[key]`"

(** Reports an index of [given] values, in [brackets], that the value at [target] of type [t] does
    not have. *)
let unfit (ctx : Ctx.t) ~target ~brackets t ~given =
  let k = Ctx.known ctx in
  match Ty.repr t with
  | Con (d, _) when Known.is d k.list || Known.is d k.map -> wrong_count ctx ~brackets t ~given
  | Con _ | Tuple _ | Fn _ | Var _ | Param _ | Error -> none ctx ~target t
