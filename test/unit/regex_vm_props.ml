(* The regex program against the `re` library, which the interpreter matched with until
   D0102. On ASCII text, ASCII `\w`, `\b` and case folding agree with `re`'s Latin-1 ones,
   so every match and capture Regex_vm finds must be the one `re` finds. This keeps an
   independent matcher checking the program's leftmost-first rules; the cram tests check
   that rt_regex.c finds what Regex_vm finds. *)

open Mori_syntax
module Regex_vm = Mori_interp.Regex_vm

(* The `re` combinators for a pattern, built as the interpreter built them before D0102. *)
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

(* A match as the offsets of the whole match and of each named capture, in order. *)
type found = (int * int) option list

let by_vm pattern flags text : found list =
  let program = Mori_core.Regex_prog.compile pattern flags in
  List.map
    (fun slots ->
      List.init (program.Mori_core.Regex_prog.groups + 1) (fun g ->
          if slots.(2 * g) < 0 then None else Some (slots.(2 * g), slots.((2 * g) + 1))))
    (Regex_vm.all program text)

(* `re` drops a group inside [{0}], which never takes text. *)
let by_re (parsed : Regex.t) flags text : found list =
  let has c = String.contains flags c in
  let re = node ~multiline:(has 'm') ~dotall:(has 's') parsed.tree in
  let re = Re.compile (if has 'i' then Re.no_case re else re) in
  let numbers = Re.group_names re in
  List.map
    (fun groups ->
      let offsets n = if Re.Group.test groups n then Some (Re.Group.offset groups n) else None in
      offsets 0
      :: List.map
           (fun name -> Option.bind (List.assoc_opt name numbers) offsets)
           (Regex.capture_names parsed))
    (Re.all re text)

(** {1 Random patterns and texts} *)

let pick xs = QCheck.Gen.oneof_list xs

(* Classes and escapes with non-ASCII items too: they match no ASCII text, but they reach
   the complements and the UTF-8 ranges. *)
let atoms =
  [ "a"; "b"; "c"; "A"; "é"; " "; "_"; "1"; "\\n"; "\\."; "-"; "."; "[ab]"; "[^a]"; "[a-c]";
    "[^ \\n]"; "[é1]"; "[^é]"; "[\\w-]"; "[^\\d]"; "[A-Za-z]"; "[^aé]"; "[^\\wé ]";
    "[\\u{80}-\\u{10ffff}]"; "\\d"; "\\w"; "\\s"; "\\W"; "\\S"; "\\D" ]
[@@ocamlformat "disable"]

let anchors = [ "^"; "$"; "\\b"; "\\B" ]

let quantifier =
  QCheck.Gen.(
    let* q =
      oneof_weighted
        [
          (53, return "");
          (15, return "*");
          (10, return "+");
          (8, return "?");
          (5, map (Printf.sprintf "{%d}") (0 -- 3));
          (4, map (Printf.sprintf "{%d,}") (0 -- 2));
          (5, map2 (fun m k -> Printf.sprintf "{%d,%d}" m (m + k)) (0 -- 2) (0 -- 2));
        ]
    in
    let* lazy_ = oneof_weighted [ (7, return ""); (3, return "?") ] in
    return (if q = "" then "" else q ^ lazy_))

(* A pattern whose named groups are numbered from [!next]. *)
let rec alternation next depth =
  QCheck.Gen.(
    let* n = oneof_weighted [ (7, return 1); (3, 2 -- 3) ] in
    map (String.concat "|") (list_size (return n) (concat next depth)))

and concat next depth =
  QCheck.Gen.(
    let* n = 1 -- 4 in
    map (String.concat "") (list_size (return n) (piece next depth)))

and piece next depth =
  QCheck.Gen.(
    let group =
      let* body = alternation next (depth + 1) in
      let* named = bool in
      let* q = quantifier in
      if named then begin
        let name = Printf.sprintf "g%d" !next in
        incr next;
        return (Printf.sprintf "(?<%s>%s)%s" name body q)
      end
      else return (Printf.sprintf "(?:%s)%s" body q)
    in
    oneof_weighted
      ([ (70, map2 ( ^ ) (pick atoms) quantifier); (8, pick anchors) ]
      @ if depth > 2 then [] else [ (22, group) ]))

let pattern = QCheck.Gen.(delay (fun () -> alternation (ref 0) 0))

let flags =
  QCheck.Gen.(
    map3
      (fun i m s -> String.concat "" (List.filter_map Fun.id [ i; m; s ]))
      (option (return "i"))
      (option (return "m"))
      (option (return "s")))

let text =
  QCheck.Gen.(
    string_size ~gen:(oneof_list [ 'a'; 'b'; 'c'; 'A'; ' '; '_'; '1'; '\n'; '-'; '.' ]) (0 -- 12))

let case =
  QCheck.make
    ~print:(fun (p, f, t) -> Printf.sprintf "/%s/%s on %S" p f t)
    QCheck.Gen.(triple pattern flags text)

let agrees (pattern, flags, text) =
  let parsed = Regex.parse ~file:0 ~offset:0 pattern in
  QCheck.assume (parsed.diagnostics = []);
  by_vm pattern flags text = by_re parsed flags text

let%expect_test "the regex program finds what `re` finds on ASCII text" =
  QCheck.Test.check_exn (QCheck.Test.make ~count:3000 ~name:"regex program" case agrees);
  [%expect {| |}]
