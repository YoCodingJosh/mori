(* Regex literals, which the lexer reads only when the parser expects an operand
   (D0002). The pattern stays as written, escapes included; lib/syntax/regex.ml
   checks its syntax, and the flags are checked here. *)

open Mori_diag

let valid_flags = "ims"

(* Checks each flag letter, reporting unknown and repeated ones. *)
let check_flags (ctx : Lex_ctx.t) ~start ~stop =
  let seen = Buffer.create 3 in
  for i = start to stop - 1 do
    let flag = ctx.text.[i] in
    let span = Lex_ctx.span ctx ~start:i ~stop:(i + 1) in
    let fixes = [ Diagnostic.fix "remove the flag" [ Diagnostic.replace span "" ] ] in
    if not (String.contains valid_flags flag) then
      Lex_ctx.error ctx Codes.regex_flag ~start:i ~stop:(i + 1) ~fixes
        ~notes:[ "the flags are `i` (ignore case), `m` (multiline) and `s` (dot matches newline)" ]
        (Printf.sprintf "`%c` is not a regex flag" flag)
    else if String.contains (Buffer.contents seen) flag then
      Lex_ctx.error ctx Codes.regex_flag ~start:i ~stop:(i + 1) ~fixes
        (Printf.sprintf "the flag `%c` appears twice" flag)
    else Buffer.add_char seen flag
  done

(** Lexes the regex whose opening `/` is at [start]. *)
let lex (ctx : Lex_ctx.t) start =
  let text = ctx.text in
  let len = Lex_ctx.length ctx in
  let rec body pos =
    if pos >= len || text.[pos] = '\n' then `Unclosed pos
    else
      match text.[pos] with
      | '/' -> `Closed pos
      | '\\' when pos + 1 < len && text.[pos + 1] <> '\n' -> (
          match Chars.utf8_at text (pos + 1) with Ok (_, n) | Error n -> body (pos + 1 + n))
      | c when Char.code c < 0x80 -> body (pos + 1)
      | _ -> (
          match Chars.utf8_at text pos with
          | Ok (_, n) -> body (pos + n)
          | Error n ->
              Lex_ctx.error ctx Codes.invalid_utf8 ~start:pos ~stop:(pos + n)
                "this byte is not valid UTF-8, which Mori source must be";
              body (pos + n))
  in
  match body (start + 1) with
  | `Unclosed stop ->
      let stop = if stop > start && text.[stop - 1] = '\r' then stop - 1 else stop in
      Lex_ctx.error ctx Codes.unterminated_regex ~start ~stop
        ~notes:[ "a `/` inside a regex is written `\\/`" ]
        "this regex has no closing `/`";
      (Token.Regex { pattern = String.sub text (start + 1) (stop - start - 1); flags = "" }, stop)
  | `Closed close ->
      let rec flags_end i = if Chars.is_lower (Chars.at text i) then flags_end (i + 1) else i in
      let stop = flags_end (close + 1) in
      check_flags ctx ~start:(close + 1) ~stop;
      let pattern = String.sub text (start + 1) (close - start - 1) in
      let parsed = Regex.parse ~file:ctx.src.id ~offset:(start + 1) pattern in
      List.iter (fun d -> ctx.diagnostics <- d :: ctx.diagnostics) parsed.diagnostics;
      (Token.Regex { pattern; flags = String.sub text (close + 1) (stop - close - 1) }, stop)
