(* Whitespace and comments between tokens. A newline is not a token, so skipping
   trivia also notes whether one went by (D0001). *)

type t = { pos : int; newline : bool; comments : Token.comment list (* newest first *) }

let line_end text i =
  match String.index_from_opt text i '\n' with Some j -> j | None -> String.length text

(* A comment's text stops before a carriage return that ends its line. *)
let comment_text text ~start ~stop =
  let stop = if stop > start && text.[stop - 1] = '\r' then stop - 1 else stop in
  String.sub text start (stop - start)

let comment (ctx : Lex_ctx.t) kind ~start ~marker ~newline =
  let stop = line_end ctx.text start in
  let c =
    {
      Token.comment_kind = kind;
      text = comment_text ctx.text ~start:(start + marker) ~stop;
      comment_span = Lex_ctx.span ctx ~start ~stop;
      comment_newline_before = newline;
    }
  in
  (c, stop)

(** Skips from [t.pos] to the next token, or to the end of the text. With [~stop_at_newline], it
    also stops at a newline without passing it, for the lexer to deal with. *)
let rec skip (ctx : Lex_ctx.t) ~stop_at_newline t =
  let text = ctx.text in
  let pos = t.pos in
  if pos >= String.length text then t
  else
    match text.[pos] with
    | '\n' when stop_at_newline -> t
    | '\n' -> skip ctx ~stop_at_newline { t with pos = pos + 1; newline = true }
    | c when Chars.is_blank c -> skip ctx ~stop_at_newline { t with pos = pos + 1 }
    | '/' when Chars.at text (pos + 1) = '/' ->
        let doc = Chars.at text (pos + 2) = '/' in
        let kind = if doc then Token.Doc else Token.Line in
        let c, stop =
          comment ctx kind ~start:pos ~marker:(if doc then 3 else 2) ~newline:t.newline
        in
        skip ctx ~stop_at_newline { t with pos = stop; comments = c :: t.comments }
    | _ -> t

(** A first line starting with `#!` is skipped (D0012) but kept as trivia, so the formatter can
    write it back. *)
let shebang (ctx : Lex_ctx.t) =
  if String.starts_with ~prefix:"#!" ctx.text then
    let c, stop = comment ctx Token.Shebang ~start:0 ~marker:2 ~newline:false in
    { pos = stop; newline = false; comments = [ c ] }
  else { pos = 0; newline = false; comments = [] }
