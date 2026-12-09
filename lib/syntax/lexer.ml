(* The lexer. It works on demand, one token per call, because whether `/` starts a
   regex depends on what the parser expects there (D0002). Its state is an immutable
   value, so the parser can keep an old state and lex again from it. *)

open Mori_diag

type state = { pos : int }

let start = { pos = 0 }

type step = { token : Token.t; state : state; diagnostics : Diagnostic.t list }

let punct_at text pos =
  List.find_opt
    (fun p ->
      let s = Token.punct_text p in
      pos + String.length s <= String.length text && String.sub text pos (String.length s) = s)
    Token.puncts_longest_first

let identifier text start =
  let rec stop i = if Chars.is_ident_char (Chars.at text i) then stop (i + 1) else i in
  let stop = stop start in
  let word = String.sub text start (stop - start) in
  let kind =
    if word = "_" then Token.Underscore
    else if Chars.is_upper word.[0] then Token.Upper word
    else
      match Token.keyword_of_string word with Some k -> Token.Keyword k | None -> Token.Lower word
  in
  (kind, stop)

(* Reports the character at [pos], which no token can start, and returns where the
   next one may begin. *)
let unexpected (ctx : Lex_ctx.t) pos =
  match Chars.utf8_at ctx.text pos with
  | Error n ->
      Lex_ctx.error ctx Codes.invalid_utf8 ~start:pos ~stop:(pos + n)
        "this byte is not valid UTF-8, which Mori source must be";
      pos + n
  | Ok (u, n) ->
      let what = Chars.describe_uchar u in
      let notes, fixes =
        match Uchar.to_int u with
        | 0x3B ->
            ( [ "a newline ends a statement in Mori, so no `;` is needed" ],
              [
                Diagnostic.fix "remove the `;`"
                  [ Diagnostic.replace (Lex_ctx.span ctx ~start:pos ~stop:(pos + n)) "" ];
              ] )
        | code when code >= 0x80 -> ([ "identifiers and operators are ASCII" ], [])
        | _ -> ([], [])
      in
      Lex_ctx.error ctx Codes.unexpected_character ~start:pos ~stop:(pos + n) ~notes ~fixes
        (Printf.sprintf "unexpected character %s" what);
      pos + n

(* Skips trivia and lexes one token. Characters that start no token are reported
   and skipped, keeping the trivia and newline seen before them. *)
let rec scan (ctx : Lex_ctx.t) (trivia : Lex_trivia.t) =
  let trivia = Lex_trivia.skip ctx ~stop_at_newline:false trivia in
  let text = ctx.text in
  let pos = trivia.pos in
  let finish kind stop =
    let token =
      {
        Token.kind;
        span = Lex_ctx.span ctx ~start:pos ~stop;
        newline_before = trivia.newline;
        comments = List.rev trivia.comments;
      }
    in
    (token, { pos = stop })
  in
  if pos >= Lex_ctx.length ctx then finish Token.Eof pos
  else
    let c = text.[pos] in
    if Chars.is_ident_start c then
      let kind, stop = identifier text pos in
      finish kind stop
    else if Chars.is_digit c then
      let kind, stop = Lex_number.lex ctx pos in
      finish kind stop
    else
      match punct_at text pos with
      | Some p -> finish (Token.Punct p) (pos + String.length (Token.punct_text p))
      | None -> scan ctx { trivia with pos = unexpected ctx pos }

(** Lexes the token at [state]. [~regex] says whether the parser expects an operand there, so that
    `/` starts a regex rather than dividing. *)
let next (src : Source.t) state ~regex:(_ : bool) =
  let ctx = Lex_ctx.make src in
  let trivia =
    if state.pos = 0 then Lex_trivia.shebang ctx
    else { Lex_trivia.pos = state.pos; newline = false; comments = [] }
  in
  let token, state = scan ctx trivia in
  { token; state; diagnostics = Lex_ctx.diagnostics ctx }
