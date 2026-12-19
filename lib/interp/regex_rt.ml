(* Regex matching: Mori's regex tree (lib/syntax/regex.ml), turned into the `re` library's
   combinators. `re` matches bytes, so a scalar value is its UTF-8 bytes, `.` and a negated
   class take one whole scalar value, and `\d \w \s` use byte sets. Matching is leftmost-first,
   as in Perl (grammar §1): alternatives are tried left to right and repetitions greedily,
   which is `re`'s default. The flags are `i` for any case, `m` for `^` and `$` at every
   line, and `s` for `.` matching a newline (D0055). *)

open Mori_syntax

module Atom = Mori_core.Regex_bytes.Make (struct
  type t = Re.t

  let range lo hi = Re.rg (Char.chr lo) (Char.chr hi)
  let seq = Re.seq
  let alt = Re.alt
  let diff = Re.diff
  let word = Re.alt [ Re.alnum; Re.char '_' ]
end)

let rec node ~multiline ~dotall (n : Regex.node) : Re.t =
  let node = node ~multiline ~dotall in
  match n with
  | Empty -> Re.epsilon
  | Literal u -> Atom.literal u
  | Any -> Atom.any ~dotall
  | Line_start -> if multiline then Re.bol else Re.bos
  | Line_end -> if multiline then Re.eol else Re.leol
  | Word_boundary -> Re.alt [ Re.bow; Re.eow ]
  | Not_word_boundary -> Re.not_boundary
  | Escape_class e -> Atom.escape e
  | Class { negated = false; items } -> Re.alt (List.map Atom.class_item items)
  | Class { negated = true; items } -> Atom.negated_class items
  | Group { capture = Some name; body } -> Re.group ~name (node body)
  | Group { capture = None; body } -> node body
  | Concat ns -> Re.seq (List.map node ns)
  | Alternation ns -> Re.alt (List.map node ns)
  | Repeat { body; min; max; greedy } ->
      let r = Re.repn (node body) min max in
      if greedy then Re.greedy r else Re.non_greedy r

(** The regex the literal [/pattern/flags] writes. The checker has parsed it already, so it is
    valid. *)
let compile pattern flags : Value.regex =
  let parsed = Regex.parse ~file:0 ~offset:0 pattern in
  let has c = String.contains flags c in
  let re = node ~multiline:(has 'm') ~dotall:(has 's') parsed.tree in
  let re = Re.compile (if has 'i' then Re.no_case re else re) in
  let numbers = Re.group_names re in
  let names = List.map (fun n -> (n, List.assoc_opt n numbers)) (Regex.capture_names parsed) in
  { re; source = "/" ^ pattern ^ "/" ^ flags; names }

let group_number (r : Value.regex) name =
  match List.assoc_opt name r.names with
  | Some n -> n
  | None -> Mori_diag.Ice.fail "Regex_rt.group_number: `%s` has no capture `%s`" r.source name

(** The text group [n] took in a match, if it took any. *)
let group_text groups = function Some n -> Re.Group.get_opt groups n | None -> None

(** The text capture [name] took in a match, if it took any. *)
let capture (r : Value.regex) groups name = group_text groups (group_number r name)
