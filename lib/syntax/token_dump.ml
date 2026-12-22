(* The text `mori parse --tokens` prints: one line per token or comment, with its
   span as line:column, and `nl` where a newline came before it. Cram tests pin this
   format, so the lexer's output can be reviewed as text. *)

open Mori_diag

let position src offset =
  let { Source.line; column } = Source.position src offset in
  Printf.sprintf "%d:%d" line column

let span_text src (span : Span.t) = position src span.start ^ "-" ^ position src span.stop

(* Quotes text so that every character shows: escapes for quotes, backslashes and
   control characters, and UTF-8 as itself. *)
let quoted s =
  let buf = Buffer.create (String.length s + 2) in
  Buffer.add_char buf '"';
  String.iter
    (function
      | '"' -> Buffer.add_string buf "\\\""
      | '\\' -> Buffer.add_string buf "\\\\"
      | '\n' -> Buffer.add_string buf "\\n"
      | '\t' -> Buffer.add_string buf "\\t"
      | '\r' -> Buffer.add_string buf "\\r"
      | c when Char.code c < 0x20 || c = '\x7f' ->
          Buffer.add_string buf (Printf.sprintf "\\u{%x}" (Char.code c))
      | c -> Buffer.add_char buf c)
    s;
  Buffer.add_char buf '"';
  Buffer.contents buf

let piece_suffix : Token.piece -> string = function
  | Whole -> ""
  | Head -> "-head"
  | Middle -> "-middle"
  | Tail -> "-tail"

let kind_text : Token.kind -> string = function
  | Lower name -> "lower " ^ name
  | Upper name -> "upper " ^ name
  | Underscore -> "_"
  | Keyword k -> "keyword " ^ Token.keyword_text k
  | Int digits -> "int " ^ digits
  | Float digits -> "float " ^ digits
  | Decimal digits -> "decimal " ^ digits
  | Duration { amount; unit } -> "duration " ^ amount ^ " " ^ Token.time_unit_text unit
  | String { quote = Quoted; piece; text } -> "string" ^ piece_suffix piece ^ " " ^ quoted text
  | String { quote = Triple; piece; text } -> "triple" ^ piece_suffix piece ^ " " ^ quoted text
  | Raw_string text -> "raw " ^ quoted text
  | Sigil { name; text } -> "sigil ~" ^ name ^ " " ^ quoted text
  | Regex { pattern; flags } -> "regex /" ^ pattern ^ "/" ^ flags
  | Punct p -> Token.punct_text p
  | Foreign c -> Printf.sprintf "foreign %c" c
  | Eof -> "eof"

let comment_label : Token.comment_kind -> string = function
  | Line -> "comment"
  | Doc -> "doc"
  | Shebang -> "shebang"

let line ~newline span what =
  Printf.sprintf "%-2s %-15s %s" (if newline then "nl" else "") span what

(** The dump of [tokens], one line each, with comments on lines of their own. *)
let lines src (tokens : Token.t list) =
  List.concat_map
    (fun (token : Token.t) ->
      let comment (c : Token.comment) =
        line ~newline:c.comment_newline_before (span_text src c.comment_span)
          (comment_label c.comment_kind ^ " " ^ quoted c.text)
      in
      List.map comment token.comments
      @ [ line ~newline:token.newline_before (span_text src token.span) (kind_text token.kind) ])
    tokens
