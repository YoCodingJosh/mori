(* QCheck properties for the M2 gate: the lexer never raises, always ends with Eof,
   and its tokens and comments march forward through the text without overlapping.
   Random bytes test robustness; text drawn from Mori's own punctuation reaches the
   string, interpolation and regex states that random bytes rarely do. *)

open Mori_diag
open Mori_syntax

(* Lexes all of [text]: as the parser asks for tokens, or asking for a regex at every
   token when [~regex] is set. *)
let lex_all ~regex text =
  let src = Source.make ~id:0 ~path:"prop.mori" text in
  if regex then
    let rec go state acc steps =
      if steps > (4 * String.length text) + 16 then failwith "the lexer stopped making progress"
      else
        let step = Lexer.next src state ~regex:true in
        let acc = step.token :: acc in
        match step.token.kind with Eof -> List.rev acc | _ -> go step.state acc (steps + 1)
    in
    go Lexer.start [] 0
  else (Parser.parse src).tokens

(* The spans of tokens and their comments, in order, never go backwards or overlap,
   and all lie inside the text. *)
let well_formed text (tokens : Token.t list) =
  let spans =
    List.concat_map
      (fun (t : Token.t) ->
        List.map (fun (c : Token.comment) -> c.comment_span) t.comments @ [ t.span ])
      tokens
  in
  let rec ordered last = function
    | [] -> true
    | (s : Span.t) :: rest -> s.start >= last && s.stop <= String.length text && ordered s.stop rest
  in
  let ends_with_eof =
    match List.rev tokens with { Token.kind = Eof; _ } :: _ -> true | _ -> false
  in
  ordered 0 spans && ends_with_eof

let mori_alphabet =
  [|
    " ";
    "\n";
    "\t";
    "\r";
    "\"";
    "\"\"\"";
    "#{";
    "}";
    "{";
    "%{";
    "/";
    "//";
    "///";
    "\\";
    "r\"";
    "~d\"";
    "'";
    "a";
    "Z";
    "_";
    "0";
    "9";
    "0x";
    ".";
    "..";
    "e";
    "d";
    "ms";
    "-";
    "+";
    "*";
    "<<";
    ">>";
    "=";
    "!";
    "?";
    "|";
    "&";
    "(";
    ")";
    "[";
    "]";
    ",";
    ":";
    ";";
    "\\u{";
    "é";
    "森";
    "\xff";
    "#!";
  |]

let mori_text =
  QCheck.Gen.(
    map (String.concat "")
      (list_size (0 -- 60)
         (map (fun i -> mori_alphabet.(i)) (0 -- (Array.length mori_alphabet - 1)))))

let property name gen ~regex =
  QCheck.Test.make ~count:2000 ~name
    (QCheck.make ~print:(Printf.sprintf "%S") gen)
    (fun text -> well_formed text (lex_all ~regex text))

let%expect_test "the lexer never raises and its spans stay in order" =
  List.iter QCheck.Test.check_exn
    [
      property "random bytes" QCheck.Gen.(string_size (0 -- 200)) ~regex:false;
      property "random bytes, regex everywhere" QCheck.Gen.(string_size (0 -- 200)) ~regex:true;
      property "Mori punctuation" mori_text ~regex:false;
      property "Mori punctuation, regex everywhere" mori_text ~regex:true;
    ];
  [%expect {| |}]
