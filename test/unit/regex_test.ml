(* The regex parser: the trees it builds, the captures it lists, and a property that it
   never raises and keeps its diagnostics inside the pattern. *)

open Mori_diag
open Mori_syntax

let parse pattern = Regex.parse ~file:0 ~offset:0 pattern

let char code =
  if code >= 0x20 && code < 0x7F then String.make 1 (Char.chr code)
  else Printf.sprintf "U+%04X" code

let escape = function
  | Regex.Digit -> "\\d"
  | Not_digit -> "\\D"
  | Word -> "\\w"
  | Not_word -> "\\W"
  | Space -> "\\s"
  | Not_space -> "\\S"

let item = function
  | Regex.Single c -> char c
  | Range (a, b) -> char a ^ "-" ^ char b
  | Escape_set e -> escape e

let rec show (node : Regex.node) =
  match node with
  | Empty -> "()"
  | Literal c -> "'" ^ char c ^ "'"
  | Any -> "any"
  | Line_start -> "^"
  | Line_end -> "$"
  | Word_boundary -> "\\b"
  | Not_word_boundary -> "\\B"
  | Escape_class e -> escape e
  | Class { negated; items } ->
      "[" ^ (if negated then "^" else "") ^ String.concat " " (List.map item items) ^ "]"
  | Group { capture = Some name; body } -> "(" ^ name ^ ": " ^ show body ^ ")"
  | Group { capture = None; body } -> "(?: " ^ show body ^ ")"
  | Concat nodes -> "(seq " ^ String.concat " " (List.map show nodes) ^ ")"
  | Alternation nodes -> "(or " ^ String.concat " " (List.map show nodes) ^ ")"
  | Repeat { body; min; max; greedy } ->
      Printf.sprintf "(repeat %d %s%s %s)" min
        (match max with Some m -> string_of_int m | None -> "inf")
        (if greedy then "" else " lazy")
        (show body)

let print pattern =
  let r = parse pattern in
  Printf.printf "%s\n  captures: %s\n" (show r.tree) (String.concat ", " (Regex.capture_names r));
  List.iter (fun (d : Diagnostic.t) -> Printf.printf "  %s %s\n" d.code.id d.message) r.diagnostics

let%expect_test "corpus patterns" =
  List.iter print
    [
      {|^(?<key>[a-z_]+)\s*=\s*(?<value>.*)$|};
      {|(?:^|,)(?:"(?<quoted>(?:[^"]|"")*)"|(?<plain>[^,]*))|};
      {|^(?<marks>#{1,6})\s+(?<text>.+)$|};
      {|\[(?<label>[^\]]+)\]\((?<url>[^)\s]+)\)|};
      {|^\/(?<raw>[\w-]{6,10})$|};
      {|a+?b{2,}?\u{1F332}.|};
    ];
  [%expect
    {|
    (seq ^ (key: (repeat 1 inf [a-z _])) (repeat 0 inf \s) '=' (repeat 0 inf \s) (value: (repeat 0 inf any)) $)
      captures: key, value
    (seq (?: (or ^ ',')) (?: (or (seq '"' (quoted: (repeat 0 inf (?: (or [^"] (seq '"' '"'))))) '"') (plain: (repeat 0 inf [^,])))))
      captures: quoted, plain
    (seq ^ (marks: (repeat 1 6 '#')) (repeat 1 inf \s) (text: (repeat 1 inf any)) $)
      captures: marks, text
    (seq '[' (label: (repeat 1 inf [^]])) ']' '(' (url: (repeat 1 inf [^) \s])) ')')
      captures: label, url
    (seq ^ '/' (raw: (repeat 6 10 [\w -])) $)
      captures: raw
    (seq (repeat 1 inf lazy 'a') (repeat 2 inf lazy 'b') 'U+1F332' any)
      captures:
    |}]

let%expect_test "a mistake leaves the rest of the pattern parsed" =
  print {|(x)(?<Name>y)[z-a]+|};
  [%expect
    {|
    (seq (?: 'x') (?: 'y') (repeat 1 inf []))
      captures:
      E0039 a plain group would capture text that no name can reach
      E0040 `Name` is capitalized, but a capture becomes a field, which is lowercase
      E0039 the range `z-a` runs backwards
    |}]

(* Strings built from regex syntax, so most of them reach deep into the parser. *)
let pieces =
  [| "("; ")"; "(?:"; "(?<"; "(?<a>"; ">"; "["; "]"; "^"; "$"; "-"; "*"; "+"; "?"; "{"; "}";
     "{2}"; "{1,3}"; ","; "|"; "\\"; "\\d"; "\\u{"; "\\b"; "a"; "z"; "."; "森"; "\xff" |]
[@@ocamlformat "disable"]

let regexy =
  QCheck.Gen.(
    map (String.concat "")
      (list_size (0 -- 30) (map (fun i -> pieces.(i)) (0 -- (Array.length pieces - 1)))))

let stays_inside pattern =
  let r = Regex.parse ~file:0 ~offset:5 pattern in
  let inside (s : Span.t) = s.start >= 5 && s.stop <= 5 + String.length pattern in
  List.for_all
    (fun (d : Diagnostic.t) ->
      inside d.span
      && List.for_all (fun (l : Diagnostic.label) -> inside l.label_span) d.labels
      && List.for_all
           (fun (f : Diagnostic.fix) ->
             List.for_all (fun (e : Diagnostic.edit) -> inside e.span) f.edits)
           d.fixes)
    r.diagnostics

let%expect_test "the regex parser never raises and its diagnostics stay in the pattern" =
  List.iter QCheck.Test.check_exn
    [
      QCheck.Test.make ~count:5000 ~name:"regex syntax"
        (QCheck.make ~print:(Printf.sprintf "%S") regexy)
        stays_inside;
      QCheck.Test.make ~count:2000 ~name:"random bytes"
        (QCheck.make ~print:(Printf.sprintf "%S") QCheck.Gen.(string_size (0 -- 40)))
        stays_inside;
    ];
  [%expect {| |}]
