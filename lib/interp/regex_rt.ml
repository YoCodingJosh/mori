(* Regex matching: Mori's regex tree (lib/syntax/regex.ml), turned into the `re` library's
   combinators. `re` matches bytes, so a scalar value is its UTF-8 bytes, `.` and a negated
   class take one whole scalar value, and `\d \w \s` are ASCII. Matching is leftmost-first,
   as in Perl (grammar §1): alternatives are tried left to right and repetitions greedily,
   which is `re`'s default. The flags are `i` for any case, `m` for `^` and `$` at every
   line, and `s` for `.` matching a newline (D0055). *)

open Mori_syntax

let utf8 u =
  let b = Buffer.create 4 in
  Buffer.add_utf_8_uchar b (Uchar.of_int u);
  Buffer.contents b

let continuation = Re.rg '\x80' '\xbf'

(* One scalar value of two or more bytes. *)
let multibyte =
  Re.alt
    [
      Re.seq [ Re.rg '\xc0' '\xdf'; continuation ];
      Re.seq [ Re.rg '\xe0' '\xef'; continuation; continuation ];
      Re.seq [ Re.rg '\xf0' '\xf7'; continuation; continuation; continuation ];
    ]

let ascii = Re.rg '\x00' '\x7f'

let escape : Regex.escape -> Re.t = function
  | Digit -> Re.digit
  | Not_digit -> Re.alt [ Re.diff ascii Re.digit; multibyte ]
  | Word -> Re.alt [ Re.alnum; Re.char '_' ]
  | Not_word -> Re.alt [ Re.diff ascii (Re.alt [ Re.alnum; Re.char '_' ]); multibyte ]
  | Space -> Re.set " \t\n\r\x0b\x0c"
  | Not_space -> Re.alt [ Re.diff ascii (Re.set " \t\n\r\x0b\x0c"); multibyte ]

let ascii_escape : Regex.escape -> Re.t = function
  | Digit -> Re.digit
  | Word -> Re.alt [ Re.alnum; Re.char '_' ]
  | Space -> Re.set " \t\n\r\x0b\x0c"
  | Not_digit -> Re.diff ascii Re.digit
  | Not_word -> Re.diff ascii (Re.alt [ Re.alnum; Re.char '_' ])
  | Not_space -> Re.diff ascii (Re.set " \t\n\r\x0b\x0c")

let class_item : Regex.class_item -> Re.t = function
  | Single u when u < 0x80 -> Re.char (Char.chr u)
  | Single u -> Re.str (utf8 u)
  | Range (lo, hi) when hi < 0x80 -> Re.rg (Char.chr lo) (Char.chr hi)
  | Range (lo, hi) -> Re.alt (List.init (hi - lo + 1) (fun i -> Re.str (utf8 (lo + i))))
  | Escape_set e -> escape e

let is_ascii : Regex.class_item -> bool = function
  | Single u -> u < 0x80
  | Range (_, hi) -> hi < 0x80
  | Escape_set (Digit | Word | Space) -> true
  | Escape_set (Not_digit | Not_word | Not_space) -> false

(* A negated class takes one scalar value outside it. *)
let negated_class items =
  if List.for_all is_ascii items then
    let inside = Re.alt (List.map class_item items) in
    Re.alt [ Re.diff ascii inside; multibyte ]
  else
    let ascii_items =
      List.map
        (function
          | Regex.Escape_set e -> ascii_escape e | (Single _ | Range _) as item -> class_item item)
        (List.filter
           (function
             | Regex.Escape_set _ -> true | Single u -> u < 0x80 | Range (_, hi) -> hi < 0x80)
           items)
    in
    Re.alt [ Re.diff ascii (Re.alt ascii_items); multibyte ]

let rec node ~multiline ~dotall (n : Regex.node) : Re.t =
  let node = node ~multiline ~dotall in
  match n with
  | Empty -> Re.epsilon
  | Literal u -> Re.str (utf8 u)
  | Any ->
      if dotall then Re.alt [ ascii; multibyte ]
      else Re.alt [ Re.diff ascii (Re.char '\n'); multibyte ]
  | Line_start -> if multiline then Re.bol else Re.bos
  | Line_end -> if multiline then Re.eol else Re.leol
  | Word_boundary -> Re.alt [ Re.bow; Re.eow ]
  | Not_word_boundary -> Re.not_boundary
  | Escape_class e -> escape e
  | Class { negated = false; items } -> Re.alt (List.map class_item items)
  | Class { negated = true; items } -> negated_class items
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
  let tree = (Regex.parse ~file:0 ~offset:0 pattern).tree in
  let has c = String.contains flags c in
  let re = node ~multiline:(has 'm') ~dotall:(has 's') tree in
  let re = Re.compile (if has 'i' then Re.no_case re else re) in
  { re; source = "/" ^ pattern ^ "/" ^ flags; names = Re.group_names re }

let group_number (r : Value.regex) name =
  match List.assoc_opt name r.names with
  | Some n -> n
  | None -> Mori_diag.Ice.fail "Regex_rt.group_number: `%s` has no capture `%s`" r.source name

(** The text capture [name] took in a match, if it took any. *)
let capture (r : Value.regex) groups name = Re.Group.get_opt groups (group_number r name)
