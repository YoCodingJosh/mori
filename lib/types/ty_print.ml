(* Types as messages write them, in Mori's own syntax: `List[String]`, `Int?`,
   `(Int, String)`, `(Int) -> Bool`. A type from another module than the one the message
   is about is qualified as code there would write it (`json.Error`), except the
   prelude's. A variable that nothing has fixed prints as `_`. *)

module Def = Mori_resolve.Def

let name ~here (d : Def.t) =
  if d.module_path = here || d.module_path = "std/prelude" then d.name
  else Mori_resolve.Program.qualifier_of d.module_path ^ "." ^ d.name

let is_option (d : Def.t) = d.name = "Option" && d.module_path = "std/prelude"

(* A `Regex` or `Match` carries its regex's captures, which messages leave out (D0067). *)
let carries_captures (d : Def.t) =
  (d.name = "Regex" || d.name = "Match") && d.module_path = "std/prelude"

let rec to_string ~here t =
  let go = to_string ~here in
  let list ts = String.concat ", " (List.map go ts) in
  match Ty.repr t with
  | Con (d, [ inner ]) when is_option d -> (
      (* A function type needs parentheses before `?`, as the grammar reads `T?`. *)
      match Ty.repr inner with
      | Fn _ -> "(" ^ go inner ^ ")?"
      | Con _ | Tuple _ | Var _ | Param _ | Error -> go inner ^ "?")
  | Con (d, []) -> name ~here d
  | Con (d, [ _ ]) when carries_captures d -> name ~here d
  | Con (d, args) -> name ~here d ^ "[" ^ list args ^ "]"
  | Tuple ts -> "(" ^ list ts ^ ")"
  | Fn (params, result) -> "(" ^ list params ^ ") -> " ^ go result
  | Var _ | Error -> "_"
  | Param p -> p.name

(** The type as a message quotes it: in backticks, or "an integer" for a literal whose type nothing
    has fixed (D0031). *)
let quoted ~here t =
  match Ty.repr t with
  | Var { contents = Unbound { literal = true; _ } } -> "an integer"
  | Con _ | Tuple _ | Fn _ | Var _ | Param _ | Error -> "`" ^ to_string ~here t ^ "`"

(** A scheme with its parameters first, as a generic function declares them: [[A] (A) -> A]. *)
let scheme ~here (s : Ty.scheme) =
  match List.filter (fun p -> not (Ty.is_captures p)) s.quantified with
  | [] -> to_string ~here s.body
  | ps ->
      "["
      ^ String.concat ", " (List.map (fun (p : Ty.param) -> p.name) ps)
      ^ "] " ^ to_string ~here s.body
