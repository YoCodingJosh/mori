(* The text inside string literals: escapes, where an interpolation starts, and where
   the text stops (grammar §1, Strings). The lexer calls this at the start of a
   string and again after each interpolation's closing brace. *)

open Mori_diag

(** How a stretch of text ended. Each case carries the offset where lexing resumes. *)
type ending =
  | Closed of int  (** at the closing quote; the offset is just past it *)
  | Interpolated of int  (** at [#{]; the offset is just past it *)
  | Unclosed of int  (** at the end of the line or file, before any closing quote *)

(** Plain strings interpolate; a sigil's string does not (grammar §1). *)
type mode = Interpolating | Sigil

let replacement_char = Uchar.of_int 0xFFFD

(* Copies the UTF-8 character at [pos] into [buf], or reports invalid bytes and
   copies U+FFFD instead. Returns the offset after it. *)
let copy_char (ctx : Lex_ctx.t) buf pos =
  match Chars.utf8_at ctx.text pos with
  | Ok (u, n) ->
      Buffer.add_utf_8_uchar buf u;
      pos + n
  | Error n ->
      Lex_ctx.error ctx Codes.invalid_utf8 ~start:pos ~stop:(pos + n)
        "this byte is not valid UTF-8, which Mori source must be";
      Buffer.add_utf_8_uchar buf replacement_char;
      pos + n

(* \u{hex+}: [pos] is at the backslash. *)
let unicode_escape (ctx : Lex_ctx.t) buf pos =
  let text = ctx.text in
  let rec digits i value =
    if Chars.is_hex (Chars.at text i) then
      let digit = int_of_string ("0x" ^ String.make 1 text.[i]) in
      digits (i + 1) (min 0x110000 ((value * 16) + digit))
    else (i, value)
  in
  let bad stop message =
    Lex_ctx.error ctx Codes.unicode_escape ~start:pos ~stop
      ~notes:[ "a Unicode escape is hex digits in braces, such as `\\u{e9}` for é" ]
      message;
    Buffer.add_utf_8_uchar buf replacement_char;
    stop
  in
  if Chars.at text (pos + 2) <> '{' then
    bad (pos + 2) "`\\u` must be followed by hex digits in braces"
  else
    let stop, value = digits (pos + 3) 0 in
    if stop = pos + 3 then bad stop "`\\u{` must be followed by hex digits"
    else if Chars.at text stop <> '}' then bad stop "this Unicode escape has no closing `}`"
    else if Uchar.is_valid value then begin
      Buffer.add_utf_8_uchar buf (Uchar.of_int value);
      stop + 1
    end
    else
      bad (stop + 1)
        (Printf.sprintf "`%s` is not a Unicode scalar value" (String.sub text pos (stop + 1 - pos)))

(* An escape: [pos] is at the backslash. Returns the offset after it. *)
let escape (ctx : Lex_ctx.t) buf pos =
  let simple c =
    Buffer.add_char buf c;
    pos + 2
  in
  if pos + 1 >= Lex_ctx.length ctx then begin
    Lex_ctx.error ctx Codes.unknown_escape ~start:pos ~stop:(pos + 1)
      "a `\\` at the end of the file starts no escape";
    pos + 1
  end
  else
    match ctx.text.[pos + 1] with
    | '"' -> simple '"'
    | '\\' -> simple '\\'
    | 'n' -> simple '\n'
    | 't' -> simple '\t'
    | 'r' -> simple '\r'
    | '0' -> simple '\000'
    | '#' -> simple '#'
    | 'u' -> unicode_escape ctx buf pos
    | '\n' ->
        Lex_ctx.error ctx Codes.unknown_escape ~start:pos ~stop:(pos + 1)
          "a `\\` at the end of a line starts no escape";
        pos + 1
    | _ ->
        let stop =
          match Chars.utf8_at ctx.text (pos + 1) with Ok (_, n) | Error n -> pos + 1 + n
        in
        let backslash = Lex_ctx.span ctx ~start:pos ~stop:(pos + 1) in
        Lex_ctx.error ctx Codes.unknown_escape ~start:pos ~stop
          ~notes:
            [ "the escapes are `\\\"`, `\\\\`, `\\n`, `\\t`, `\\r`, `\\0`, `\\#` and `\\u{...}`" ]
          ~fixes:
            [
              Diagnostic.fix "write `\\\\` for a backslash" [ Diagnostic.replace backslash "\\\\" ];
            ]
          (Printf.sprintf "`%s` is not an escape" (String.sub ctx.text pos (stop - pos)));
        Buffer.add_char buf '\\';
        copy_char ctx buf (pos + 1)

(* A literal `#{` in a sigil, which cannot interpolate. *)
let sigil_interpolation (ctx : Lex_ctx.t) pos =
  Lex_ctx.error ctx Codes.sigil_interpolation ~start:pos ~stop:(pos + 2)
    ~notes:[ "a sigil is checked while compiling, so its text must be fixed" ]
    ~fixes:
      [
        Diagnostic.fix "write `\\#{` for a literal `#{`"
          [ Diagnostic.replace (Lex_ctx.span ctx ~start:pos ~stop:pos) "\\" ];
      ]
    "a sigil's string cannot interpolate"

(** The text of a double-quoted string from [pos] up to its closing quote, an interpolation or the
    end of the line, with escapes applied. *)
let quoted (ctx : Lex_ctx.t) mode pos =
  let text = ctx.text in
  let buf = Buffer.create 16 in
  let rec go pos =
    if pos >= Lex_ctx.length ctx then Unclosed pos
    else
      match text.[pos] with
      | '"' -> Closed (pos + 1)
      | '\n' -> Unclosed pos
      | '\\' -> go (escape ctx buf pos)
      | '#' when Chars.at text (pos + 1) = '{' -> (
          match mode with
          | Interpolating -> Interpolated (pos + 2)
          | Sigil ->
              sigil_interpolation ctx pos;
              Buffer.add_string buf "#{";
              go (pos + 2))
      | c when Char.code c < 0x80 ->
          Buffer.add_char buf c;
          go (pos + 1)
      | _ -> go (copy_char ctx buf pos)
  in
  let ending = go pos in
  (Buffer.contents buf, ending)

(** The text of a raw string from [pos]: no escapes and no interpolation. *)
let raw (ctx : Lex_ctx.t) pos =
  let buf = Buffer.create 16 in
  let rec go pos =
    if pos >= Lex_ctx.length ctx then Unclosed pos
    else
      match ctx.text.[pos] with
      | '"' -> Closed (pos + 1)
      | '\n' -> Unclosed pos
      | c when Char.code c < 0x80 ->
          Buffer.add_char buf c;
          go (pos + 1)
      | _ -> go (copy_char ctx buf pos)
  in
  let ending = go pos in
  (Buffer.contents buf, ending)

(** Reports a string that reaches [stop], the end of its line or file, without a closing quote.
    [start] is where the string or its last piece began. *)
let unclosed (ctx : Lex_ctx.t) ~start ~stop =
  let at_line_end = if stop > start && ctx.text.[stop - 1] = '\r' then stop - 1 else stop in
  Lex_ctx.error ctx Codes.unterminated_string ~start ~stop
    ~fixes:
      [
        Diagnostic.fix "close the string"
          [ Diagnostic.replace (Lex_ctx.span ctx ~start:at_line_end ~stop:at_line_end) "\"" ];
      ]
    "this string has no closing quote"

type triple = {
  indent : string;  (** removed from the start of every line *)
  body_end : int;  (** the text stops here: at the newline before the closing line *)
  resume : int;  (** just past the closing triple quote *)
}
(** Where a triple-quoted string's text lies, found before its text is lexed because the closing
    line decides the indentation to remove (grammar §1). *)

let is_space c = c = ' ' || c = '\t'
let rec skip_spaces text i = if is_space (Chars.at text i) then skip_spaces text (i + 1) else i

let find_close text from =
  let rec go i =
    match String.index_from_opt text i '"' with
    | Some j when Chars.at text (j + 1) = '"' && Chars.at text (j + 2) = '"' -> Some j
    | Some j -> go (j + 1)
    | None -> None
  in
  if from >= String.length text then None else go from

let line_start_before text i =
  match String.rindex_from_opt text (i - 1) '\n' with Some j -> j + 1 | None -> 0

(** Opens the triple-quoted string at [start], the first of its three quotes. Returns its layout and
    the offset where its text starts. *)
let open_triple (ctx : Lex_ctx.t) start =
  let text = ctx.text in
  let len = Lex_ctx.length ctx in
  let after = start + 3 in
  let opener_end = skip_spaces text after in
  let opener_end = if Chars.at text opener_end = '\r' then opener_end + 1 else opener_end in
  let text_after_opener = opener_end < len && text.[opener_end] <> '\n' in
  let opener_line_end = Option.value (String.index_from_opt text after '\n') ~default:len in
  match find_close text after with
  | None ->
      Lex_ctx.error ctx Codes.unterminated_triple ~start ~stop:after
        "this triple-quoted string has no closing `\"\"\"`";
      ({ indent = ""; body_end = len; resume = len }, min len (opener_line_end + 1))
  | Some close when close < opener_line_end ->
      Lex_ctx.error ctx Codes.text_after_triple ~start ~stop:(close + 3)
        ~notes:[ "for text on one line, use an ordinary string: \"...\"" ]
        "a triple-quoted string starts on the line after its opening `\"\"\"`";
      ({ indent = ""; body_end = close; resume = close + 3 }, after)
  | Some close ->
      if text_after_opener then
        Lex_ctx.error ctx Codes.text_after_triple ~start:opener_end ~stop:opener_line_end
          "a triple-quoted string starts on the line after its opening `\"\"\"`";
      let line_start = line_start_before text close in
      let indent_end = skip_spaces text line_start in
      let indent = String.sub text line_start (indent_end - line_start) in
      let layout =
        if indent_end = close then
          let body_end = line_start - 1 in
          let body_end = if Chars.at text (body_end - 1) = '\r' then body_end - 1 else body_end in
          { indent; body_end; resume = close + 3 }
        else begin
          Lex_ctx.error ctx Codes.triple_close_line ~start:close ~stop:(close + 3)
            ~notes:[ "the whitespace before the closing `\"\"\"` is removed from every line" ]
            "the closing `\"\"\"` must start its own line";
          { indent; body_end = close; resume = close + 3 }
        end
      in
      (layout, opener_line_end + 1)

(* At the start of a line of text: removes the indentation, or reports a line that
   has less of it than the closing line. A blank line may be shorter. *)
let dedent (ctx : Lex_ctx.t) (t : triple) pos =
  let text = ctx.text in
  let n = String.length t.indent in
  if pos + n <= t.body_end && String.sub text pos n = t.indent then pos + n
  else
    let content = skip_spaces text pos in
    let blank = content >= t.body_end || text.[content] = '\n' || text.[content] = '\r' in
    if not blank then
      Lex_ctx.error ctx Codes.triple_indent ~start:pos
        ~stop:(max content (pos + 1))
        ~notes:[ "every line must start with the whitespace before the closing `\"\"\"`" ]
        "this line is indented less than the closing `\"\"\"`";
    content

(** The text of a triple-quoted string from [pos] up to its closing line or an interpolation, with
    indentation removed and escapes applied. [~line_start] says whether [pos] begins a line, which
    is false after an interpolation. *)
let triple (ctx : Lex_ctx.t) (t : triple) ~line_start pos =
  let text = ctx.text in
  let buf = Buffer.create 64 in
  let rec go ~line_start pos =
    let pos = if line_start && pos < t.body_end then dedent ctx t pos else pos in
    if pos >= t.body_end then Closed t.resume
    else
      match text.[pos] with
      | '\n' ->
          Buffer.add_char buf '\n';
          go ~line_start:true (pos + 1)
      | '\r' when Chars.at text (pos + 1) = '\n' -> go ~line_start:false (pos + 1)
      | '\\' -> go ~line_start:false (escape ctx buf pos)
      | '#' when Chars.at text (pos + 1) = '{' -> Interpolated (pos + 2)
      | c when Char.code c < 0x80 ->
          Buffer.add_char buf c;
          go ~line_start:false (pos + 1)
      | _ -> go ~line_start:false (copy_char ctx buf pos)
  in
  let ending = go ~line_start pos in
  (Buffer.contents buf, ending)
