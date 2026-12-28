(* QCheck properties for the formatter, over corpus files changed at random:

   - after edits that still parse, formatting keeps the syntax tree and every comment,
     in order, and formatting the result changes nothing. The parentheses it adds around a call
     with a limit, before a `+` or `-`, are left out of the comparison;
   - spaces and newlines added between tokens, where they keep the tree, change nothing
     in the output, because the layout comes from the tree alone;
   - comments added at the ends and starts of lines, or between any two tokens, each come out
     once, in order.

   Every comment is checked by its text, and every tree by its dump, which leaves out
   spans. *)

open Mori_diag
open Mori_syntax

let parse text = Parser.parse (Source.make ~id:0 ~path:"prop.mori" text)
let clean (r : Parser.result) = not (List.exists Diagnostic.is_error (Parser.diagnostics r))

(* Whether the tree [t] ends in the limit of a call, where the formatter adds parentheses. *)
let rec ends_in_limit : Sexp.t -> bool = function
  | List (Atom "within" :: _) -> true
  | List [ Atom ("neg" | "!" | "send" | "try" | "async"); last ]
  | List [ Atom ("*" | "/" | "%" | "**"); _; last ] ->
      ends_in_limit last
  | List _ | Atom _ -> false

(* The tree without such parentheses around what `+` or `-` takes, and without the spaces around a doc
   comment's text. Parentheses elsewhere count. *)
let rec comparable : Sexp.t -> Sexp.t = function
  | List [ Atom (("+" | "-") as op); left; right ] ->
      let operand : Sexp.t -> Sexp.t = function
        | List [ Atom "paren"; inner ] when ends_in_limit inner -> comparable inner
        | (List _ | Atom _) as t -> comparable t
      in
      List [ Atom op; operand left; operand right ]
  (* The formatter drops the spaces that end a comment. *)
  | List (Atom "doc" :: lines) ->
      let trimmed : Sexp.t -> Sexp.t = function
        | Atom quoted -> Atom (String.trim (String.sub quoted 1 (String.length quoted - 2)))
        | List _ as t -> t
      in
      List (Atom "doc" :: List.map trimmed lines)
  | List ts -> List (List.map comparable ts)
  | Atom _ as t -> t

let tree (r : Parser.result) =
  String.concat "\n" (List.map (fun t -> Sexp.to_string (comparable t)) (Ast_dump.file r.file))

let comments (r : Parser.result) =
  List.concat_map
    (fun (t : Token.t) -> List.map (fun (c : Token.comment) -> String.trim c.text) t.comments)
    r.tokens

let format text =
  match Mori_fmt.Formatter.format (Source.make ~id:0 ~path:"prop.mori" text) with
  | Ok out -> out
  | Error _ -> QCheck.Test.fail_report "the formatter refused a file that parses cleanly"

(* All the comments' text run together, without slashes and spaces. Two comments inside one line of
   code both move to its end, where the first takes in the second. *)
let comment_text r =
  String.concat "" (comments r)
  |> String.to_seq
  |> Seq.filter (fun c -> c <> '/' && c <> ' ')
  |> String.of_seq

(* The output parses to the same tree, keeps every comment in order, and is a fixed point. *)
let round_trips ?(may_join = false) text =
  let before = parse text in
  let out = format text in
  let after = parse out in
  if not (clean after) then QCheck.Test.fail_reportf "the output does not parse:\n%s" out;
  if tree before <> tree after then QCheck.Test.fail_reportf "the tree changed:\n%s" out;
  let kept =
    if may_join then comment_text before = comment_text after else comments before = comments after
  in
  if not kept then QCheck.Test.fail_reportf "a comment changed:\n%s" out;
  if format out <> out then QCheck.Test.fail_reportf "formatting twice changes it:\n%s" out;
  true

(* No example adds to the result of a call with a limit. *)
let limits =
  {|let a = w.estimate() within 1s + 500ms - try w.estimate() within 2 * 1s - 3
let b = 2 * w.count(of: 1) within 1s + -w.count() within (1s + limit) * 2 + 1
let c = [async w.estimate() within 1s + 500ms, w.count() within 1s ** 2 == 3]
|}

let corpus = Array.append Parser_props.corpus [| limits |]

(* A corpus file and a change to it that parses cleanly to the same tree, or the file
   itself if eight tries find none. *)
let variant ~edit =
  QCheck.Gen.(
    let* file = 0 -- (Array.length corpus - 1) in
    let original = corpus.(file) in
    let expected = tree (parse original) in
    let rec attempt k =
      if k = 0 then return (original, original)
      else
        let* text = edit original in
        let r = parse text in
        if clean r && tree r = expected then return (original, text) else attempt (k - 1)
    in
    attempt 8)

(* An edit anywhere in a corpus file, kept only if the file still parses cleanly. *)
let edited =
  QCheck.Gen.(
    let* file = 0 -- (Array.length corpus - 1) in
    let original = corpus.(file) in
    let rec attempt k =
      if k = 0 then return (original, original)
      else
        let* text = Parser_props.edit original >>= Parser_props.edit in
        if clean (parse text) then return (original, text) else attempt (k - 1)
    in
    attempt 8)

(* The gaps between tokens on one line, outside any interpolation: offsets where a
   space or newline may go without touching a token, a comment or a string's text. *)
let gaps text =
  let tokens = Array.of_list (parse text).tokens in
  let rec go i depth acc =
    if i + 1 >= Array.length tokens then List.rev acc
    else
      let t = tokens.(i) and next = tokens.(i + 1) in
      let depth =
        match t.kind with
        | String { piece = Head; _ } -> depth + 1
        | String { piece = Tail; _ } -> depth - 1
        | _ -> depth
      in
      let between = String.sub text t.span.stop (next.span.start - t.span.stop) in
      let acc =
        if depth = 0 && (not (String.contains between '\n')) && next.comments = [] then
          t.span.stop :: acc
        else acc
      in
      go (i + 1) depth acc
  in
  Array.of_list (go 0 0 [])

let insert text at s = String.sub text 0 at ^ s ^ String.sub text at (String.length text - at)

(* Up to eight spaces or newlines, each put into a gap. Inserting from the end keeps
   the earlier offsets valid. *)
let relayout text =
  QCheck.Gen.(
    let offsets = gaps text in
    if Array.length offsets = 0 then return text
    else
      let* picks = list_size (1 -- 8) (0 -- (Array.length offsets - 1)) in
      let* fills =
        list_size (return (List.length picks)) (oneof_list [ " "; "  "; "\n"; "\n  " ])
      in
      let edits = List.combine (List.map (fun i -> offsets.(i)) picks) fills in
      let edits = List.sort_uniq (fun (a, _) (b, _) -> compare b a) edits in
      return (List.fold_left (fun t (at, s) -> insert t at s) text edits))

(* Up to six comments, each at the end of a line or on a new line of its own. *)
let comment text =
  QCheck.Gen.(
    let ends =
      Array.of_list
        (List.filter_map
           (fun i -> if text.[i] = '\n' then Some i else None)
           (List.init (String.length text) Fun.id))
    in
    if Array.length ends = 0 then return text
    else
      let* picks = list_size (1 -- 6) (0 -- (Array.length ends - 1)) in
      let* own = list_size (return (List.length picks)) bool in
      let edits =
        List.mapi
          (fun n (i, own) ->
            let at = ends.(i) in
            if own then (at + 1, Printf.sprintf "// own %d\n" n)
            else (at, Printf.sprintf " // end %d" n))
          (List.combine picks own)
      in
      let edits = List.sort_uniq (fun (a, _) (b, _) -> compare b a) edits in
      return (List.fold_left (fun t (at, s) -> insert t at s) text edits))

(* Up to three comments, each in a gap between tokens, so that the line ends there. *)
let comment_inside text =
  QCheck.Gen.(
    let offsets = gaps text in
    if Array.length offsets = 0 then return text
    else
      let* picks = list_size (1 -- 3) (0 -- (Array.length offsets - 1)) in
      let* forms =
        list_size
          (return (List.length picks))
          (oneof_list [ " // %"; "\n// %"; " /// %"; "\n/// %" ])
      in
      let form n f = String.concat (string_of_int n) (String.split_on_char '%' f) ^ "\n" in
      let edits = List.mapi (fun n (i, f) -> (offsets.(i), form n f)) (List.combine picks forms) in
      let edits = List.sort_uniq (fun (a, _) (b, _) -> compare b a) edits in
      return (List.fold_left (fun t (at, s) -> insert t at s) text edits))

let property ~count name gen check =
  QCheck.Test.make ~count ~name
    (QCheck.make ~print:(fun (_, text) -> Printf.sprintf "%S" text) gen)
    (fun (original, text) -> check ~original text)

let%expect_test "formatting keeps the tree and the comments, and changes nothing twice" =
  let check ~original:_ text = round_trips text in
  List.iter QCheck.Test.check_exn
    [
      property ~count:200 "corpus files with edits that still parse" edited check;
      property ~count:200 "corpus files with comments added" (variant ~edit:comment) check;
      property ~count:400 "corpus files with comments between any tokens"
        (variant ~edit:comment_inside) (fun ~original:_ text -> round_trips ~may_join:true text);
    ];
  [%expect {| |}]

let%expect_test "the layout comes from the tree alone" =
  let canonical ~original text =
    if format text <> format original then
      QCheck.Test.fail_reportf "a new layout:\n%s" (format text);
    true
  in
  QCheck.Test.check_exn
    (property ~count:200 "corpus files with spaces and newlines added" (variant ~edit:relayout)
       canonical);
  [%expect {| |}]
