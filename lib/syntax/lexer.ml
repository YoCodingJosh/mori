(* The lexer. It works on demand, one token per call, because whether `/` starts a
   regex depends on what the parser expects there (D0002). Its state is an immutable
   value, so the parser can keep an old state and lex again from it.

   Inside `#{ }` the lexer reads ordinary tokens and counts braces; the brace that
   closes the interpolation resumes the string's text instead of becoming a token.
   The state keeps one frame per interpolation that is still open. *)

open Mori_diag

(** The string an interpolation belongs to, whose text resumes after it. *)
type string_kind = In_quoted | In_triple of Lex_text.triple

type interpolation = {
  inside : string_kind;
  depth : int;  (** braces opened inside it and not yet closed *)
  opened : int;  (** offset of its [#{], for the error if it never closes *)
}

type state = { pos : int; interpolations : interpolation list (* innermost first *) }

let start = { pos = 0; interpolations = [] }

type step = { token : Token.t; state : state; diagnostics : Diagnostic.t list }

let punct_at text pos =
  List.find_opt
    (fun p ->
      let s = Token.punct_text p in
      pos + String.length s <= String.length text && String.sub text pos (String.length s) = s)
    Token.puncts_longest_first

let ident_end text start =
  let rec go i = if Chars.is_ident_char (Chars.at text i) then go (i + 1) else i in
  go start

let identifier text start =
  let stop = ident_end text start in
  let word = String.sub text start (stop - start) in
  let kind =
    if word = "_" then Token.Underscore
    else if Chars.is_upper word.[0] then Token.Upper word
    else
      match Token.keyword_of_string word with Some k -> Token.Keyword k | None -> Token.Lower word
  in
  (kind, stop)

(* What to write for the `;` at [pos]: nothing where its line or block ends, and otherwise the
   newline that ends a statement, which starts the next one as far in as this line. With
   [one_line], inside a double-quoted string's `#{...}`, a newline would end the string. *)
let semicolon_fixes (ctx : Lex_ctx.t) ~one_line pos =
  let text = ctx.text in
  let length = String.length text in
  let rec past_blanks i =
    if i < length && Chars.is_blank text.[i] then past_blanks (i + 1) else i
  in
  let next = past_blanks (pos + 1) in
  let ends =
    next >= length
    || List.mem text.[next] [ '\n'; '}'; ';' ]
    || (text.[next] = '/' && Chars.at text (next + 1) = '/')
  in
  if ends then
    [
      Diagnostic.fix "remove the `;`"
        [ Diagnostic.replace (Lex_ctx.span ctx ~start:pos ~stop:(pos + 1)) "" ];
    ]
  else if one_line then []
  else
    let line =
      match String.rindex_from_opt text pos '\n' with Some newline -> newline + 1 | None -> 0
    in
    let indent = String.sub text line (past_blanks line - line) in
    [
      Diagnostic.fix "put the next statement on its own line"
        [ Diagnostic.replace (Lex_ctx.span ctx ~start:pos ~stop:next) ("\n" ^ indent) ];
    ]

(* Reports the character at [pos], which no token can start, and returns where the
   next one may begin. *)
let unexpected (ctx : Lex_ctx.t) ~one_line pos =
  match Chars.utf8_at ctx.text pos with
  | Error n ->
      Lex_ctx.error ctx Codes.invalid_utf8 ~start:pos ~stop:(pos + n)
        "this byte is not valid UTF-8, which Mori source must be";
      pos + n
  | Ok (u, n) ->
      let notes, fixes =
        match Uchar.to_int u with
        | 0x3B ->
            ( [ "a newline ends a statement in Mori, so no `;` is needed" ],
              semicolon_fixes ctx ~one_line pos )
        | code when code >= 0x80 -> ([ "identifiers and operators are ASCII" ], [])
        | _ -> ([], [])
      in
      Lex_ctx.error ctx Codes.unexpected_character ~start:pos ~stop:(pos + n) ~notes ~fixes
        (Printf.sprintf "unexpected character %s" (Chars.describe_uchar u));
      pos + n

(* A `'`. Mori has no character literals (D0018), so 'x' is most likely a string in
   another language's quotes. It becomes a string token so parsing can go on. *)
let single_quote (ctx : Lex_ctx.t) pos =
  let text = ctx.text in
  let line_end = Option.value (String.index_from_opt text pos '\n') ~default:(String.length text) in
  match String.index_from_opt text (pos + 1) '\'' with
  | Some close when close < line_end ->
      let inner = String.sub text (pos + 1) (close - pos - 1) in
      let fixes =
        if String.contains inner '"' || String.contains inner '\\' || String.contains inner '#' then
          []
        else
          [
            Diagnostic.fix "use double quotes"
              [
                Diagnostic.replace
                  (Lex_ctx.span ctx ~start:pos ~stop:(close + 1))
                  ("\"" ^ inner ^ "\"");
              ];
          ]
      in
      Lex_ctx.error ctx Codes.single_quote ~start:pos ~stop:(close + 1) ~fixes
        ~notes:[ "there is no character type; a one-character string stands for a character" ]
        "Mori strings use double quotes";
      Some (Token.String { quote = Quoted; piece = Whole; text = inner }, close + 1)
  | Some _ | None ->
      Lex_ctx.error ctx Codes.single_quote ~start:pos ~stop:(pos + 1)
        "unexpected `'`; Mori strings use double quotes";
      None

(* A piece of a string: from its opening quote ([~first]) or from an interpolation's
   closing brace, up to its end or its next interpolation. Returns the token kind,
   where it ends, and the interpolation it opens, if any. *)
let string_piece (ctx : Lex_ctx.t) inside ~start ~first ~text_start =
  let text, ending, quote =
    match inside with
    | In_quoted ->
        let text, ending = Lex_text.quoted ctx Interpolating text_start in
        (text, ending, Token.Quoted)
    | In_triple layout ->
        let text, ending = Lex_text.triple ctx layout ~line_start:first text_start in
        (text, ending, Token.Triple)
  in
  let piece ~closed =
    if first then if closed then Token.Whole else Head else if closed then Tail else Middle
  in
  let kind closed = Token.String { quote; piece = piece ~closed; text } in
  match ending with
  | Closed stop -> (kind true, stop, None)
  | Interpolated stop -> (kind false, stop, Some { inside; depth = 0; opened = stop - 2 })
  | Unclosed stop ->
      (match inside with
      | In_quoted -> Lex_text.unclosed ctx ~start ~stop
      | In_triple _ -> Ice.fail "Lexer.string_piece: triple-quoted text ran past its closing line");
      (kind true, stop, None)

(* Whether the interpolation [frame] can no longer close at [pos]: a double-quoted
   string's ends with its line, and a triple-quoted string's at its closing line. *)
let past_end (ctx : Lex_ctx.t) frame pos =
  match frame.inside with
  | In_quoted -> pos >= Lex_ctx.length ctx || ctx.text.[pos] = '\n'
  | In_triple layout -> pos >= layout.body_end

let rec scan (ctx : Lex_ctx.t) ~regex (trivia : Lex_trivia.t) interpolations =
  (* A double-quoted string sits on one line, its interpolations included. *)
  let stop_at_newline =
    match interpolations with { inside = In_quoted; _ } :: _ -> true | _ -> false
  in
  let trivia = Lex_trivia.skip ctx ~stop_at_newline trivia in
  let text = ctx.text in
  let pos = trivia.pos in
  let token kind stop =
    {
      Token.kind;
      span = Lex_ctx.span ctx ~start:pos ~stop;
      newline_before = trivia.newline;
      comments = List.rev trivia.comments;
    }
  in
  let finish ?(interpolations = interpolations) kind stop =
    (token kind stop, { pos = stop; interpolations })
  in
  let rescan stop = scan ctx ~regex { trivia with pos = stop } interpolations in
  match interpolations with
  | open_one :: outer when past_end ctx open_one pos ->
      Lex_ctx.error ctx Codes.unterminated_interpolation ~start:open_one.opened
        ~stop:(open_one.opened + 2) "this interpolation has no closing `}`";
      (* The string's remaining text is lost, and lexing goes on after the string. *)
      let quote, stop =
        match open_one.inside with
        | In_quoted -> (Token.Quoted, pos)
        | In_triple layout -> (Token.Triple, max pos layout.resume)
      in
      finish ~interpolations:outer (Token.String { quote; piece = Tail; text = "" }) stop
  | ({ depth = 0; _ } as frame) :: outer when text.[pos] = '}' -> (
      let kind, stop, opened =
        string_piece ctx frame.inside ~start:pos ~first:false ~text_start:(pos + 1)
      in
      match opened with
      | Some next -> finish ~interpolations:(next :: outer) kind stop
      | None -> finish ~interpolations:outer kind stop)
  | _ when pos >= Lex_ctx.length ctx -> finish Token.Eof pos
  | _ -> (
      let c = text.[pos] in
      if c = 'r' && Chars.at text (pos + 1) = '"' then begin
        let raw, ending = Lex_text.raw ctx (pos + 2) in
        match ending with
        | Closed stop | Interpolated stop -> finish (Token.Raw_string raw) stop
        | Unclosed stop ->
            Lex_text.unclosed ctx ~start:pos ~stop;
            finish (Token.Raw_string raw) stop
      end
      else if Chars.is_ident_start c then
        let kind, stop = identifier text pos in
        finish kind stop
      else if Chars.is_digit c then
        let kind, stop = Lex_number.lex ctx pos in
        finish kind stop
      else
        match c with
        | '"' -> (
            let inside, text_start =
              if Chars.at text (pos + 1) = '"' && Chars.at text (pos + 2) = '"' then
                let layout, text_start = Lex_text.open_triple ctx pos in
                (In_triple layout, text_start)
              else (In_quoted, pos + 1)
            in
            let kind, stop, opened = string_piece ctx inside ~start:pos ~first:true ~text_start in
            match opened with
            | Some frame -> finish ~interpolations:(frame :: interpolations) kind stop
            | None -> finish kind stop)
        | '~'
          when Chars.is_lower (Chars.at text (pos + 1))
               && Chars.at text (ident_end text (pos + 1)) = '"' ->
            let name_end = ident_end text (pos + 1) in
            let name = String.sub text (pos + 1) (name_end - pos - 1) in
            let sigil_text, ending = Lex_text.quoted ctx Sigil (name_end + 1) in
            let stop =
              match ending with
              | Closed stop | Interpolated stop -> stop
              | Unclosed stop ->
                  Lex_text.unclosed ctx ~start:pos ~stop;
                  stop
            in
            finish (Token.Sigil { name; text = sigil_text }) stop
        | '/' when regex ->
            let kind, stop = Lex_regex.lex ctx pos in
            finish kind stop
        | '\'' -> (
            match single_quote ctx pos with
            | Some (kind, stop) -> finish kind stop
            | None -> rescan (pos + 1))
        | _ -> (
            match punct_at text pos with
            | Some p ->
                let stop = pos + String.length (Token.punct_text p) in
                let interpolations =
                  match (p, interpolations) with
                  | (Lbrace | Map_open), frame :: outer ->
                      { frame with depth = frame.depth + 1 } :: outer
                  | Rbrace, frame :: outer -> { frame with depth = frame.depth - 1 } :: outer
                  | _ -> interpolations
                in
                finish ~interpolations (Token.Punct p) stop
            | None when c = '&' || c = '^' -> finish (Token.Foreign c) (pos + 1)
            | None ->
                (* A `;` ends a statement as the newline that belongs there does, so what follows
                   it is no error of its own. *)
                let newline = trivia.newline || (c = ';' && not stop_at_newline) in
                let stop = unexpected ctx ~one_line:stop_at_newline pos in
                scan ctx ~regex { trivia with pos = stop; newline } interpolations))

(** Lexes the token at [state]. [~regex] says whether the parser expects an operand there, so that
    `/` starts a regex rather than dividing. *)
let next (src : Source.t) state ~regex =
  let ctx = Lex_ctx.make src in
  let trivia =
    if state.pos = 0 then Lex_trivia.shebang ctx
    else { Lex_trivia.pos = state.pos; newline = false; comments = [] }
  in
  let token, state = scan ctx ~regex trivia state.interpolations in
  { token; state; diagnostics = Lex_ctx.diagnostics ctx }
