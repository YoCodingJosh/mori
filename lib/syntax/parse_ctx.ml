(* The parser's context: a cursor over tokens that the lexer produces on demand, the
   diagnostics found so far, the next node id, and the two flags that change how
   expressions end. Every parsing function takes it as [p].

   Tokens are lexed lazily into a buffer and lexed again when the parser wants the
   other reading of a `/` (D0002). Saving and restoring the cursor lets the parser
   try a reading, such as a block's parameters, and back out of it. *)

open Mori_diag

type lexed = {
  token : Token.t;
  before : Lexer.state;  (** the state it was lexed from, to lex it again *)
  after : Lexer.state;
  regex : bool;  (** whether it was lexed where an operand may start *)
  lex_diagnostics : Diagnostic.t list;
}

type t = {
  src : Source.t;
  mutable buffer : lexed array;
  mutable filled : int;  (** how many entries of [buffer] are valid *)
  mutable pos : int;  (** the index of the current token *)
  mutable last_stop : int;  (** where the last consumed token ended *)
  mutable diagnostics : Diagnostic.t list;  (** newest first *)
  mutable next_id : int;
  mutable newlines : bool;
      (** whether a newline ends the expression being parsed: true in a body or block, false inside
          parentheses, brackets and literal braces (D0001) *)
  mutable head : bool;
      (** in the head of an [if], [for] or [match], where a brace opens the body rather than a
          trailing block or record literal (D0003) *)
  mutable recovering : bool;
      (** a syntax error was reported and the parser has not yet reached a point where it is back in
          step, so further syntax errors would only be echoes *)
  mutable angle_edits : Diagnostic.edit list option;
      (** while parsing [<...>] type arguments, the edits that turn them into [[...]] *)
  mutable pending_gt : int;  (** a [>>] closed this many [<] lists besides its own *)
  mutable keyword_names : string list;
      (** the keywords already reported as names, which later uses take as the names they were meant
          to be *)
  mutable capitalized : Ast.name list;
      (** the constants with capitalized names, reported once every use of them is known *)
  mutable looks : int;  (** tokens looked at since the cursor last moved *)
  mutable statement_pos : int;
      (** where the current statement, arm or member began, so that a newline before its first token
          is not mistaken for one that cuts it short *)
}

let make src =
  {
    src;
    buffer = [||];
    filled = 0;
    pos = 0;
    last_stop = 0;
    diagnostics = [];
    next_id = 0;
    newlines = true;
    head = false;
    recovering = false;
    angle_edits = None;
    pending_gt = 0;
    keyword_names = [];
    capitalized = [];
    looks = 0;
    statement_pos = 0;
  }

(** {1 Tokens} *)

let lex p before ~regex =
  let step = Lexer.next p.src before ~regex in
  { token = step.token; before; after = step.state; regex; lex_diagnostics = step.diagnostics }

let push p entry =
  if p.filled = Array.length p.buffer then begin
    let bigger = Array.make (max 64 (2 * p.filled)) entry in
    Array.blit p.buffer 0 bigger 0 p.filled;
    p.buffer <- bigger
  end;
  p.buffer.(p.filled) <- entry;
  p.filled <- p.filled + 1

let is_eof (l : lexed) = match l.token.kind with Eof -> true | _ -> false

(* Lexes until index [i] is filled. Past the end the buffer repeats the Eof token. *)
let rec fill p i =
  if i >= p.filled then begin
    (if p.filled = 0 then push p (lex p Lexer.start ~regex:false)
     else
       let last = p.buffer.(p.filled - 1) in
       push p (if is_eof last then last else lex p last.after ~regex:false));
    fill p i
  end

(* Every loop in the parser consumes a token or ends, so it looks at a token only a
   handful of times before moving on. A parser that looks this often without moving
   is stuck, which is a bug in the parser rather than in the input. *)
let stuck_after = 10_000

let entry_at p i =
  p.looks <- p.looks + 1;
  if p.looks > stuck_after then
    Ice.fail "Parse_ctx: the parser stopped making progress at offset %d" p.last_stop;
  fill p i;
  p.buffer.(i)

let peek p = (entry_at p p.pos).token
let peek_nth p n = (entry_at p (p.pos + n)).token
let kind p = (peek p).kind

(** Consumes the current token and returns it. The cursor never moves past Eof. *)
let advance p =
  let entry = entry_at p p.pos in
  if not (is_eof entry) then begin
    p.looks <- 0;
    p.pos <- p.pos + 1;
    p.last_stop <- entry.token.span.stop
  end;
  entry.token

(** The last consumed token, if any. *)
let previous p = if p.pos = 0 then None else Some p.buffer.(p.pos - 1).token

(* Lexes the current token again with the other reading of `/`, dropping the tokens
   after it, which were lexed from the old reading. *)
let relex p ~regex =
  let entry = entry_at p p.pos in
  if entry.regex <> regex then begin
    p.buffer.(p.pos) <- lex p entry.before ~regex;
    p.filled <- p.pos + 1
  end

(** Readies the current token for a position where an operand may start, so that `/` begins a regex.
*)
let operand_position p =
  match kind p with Punct (Slash | Slash_assign) -> relex p ~regex:true | _ -> ()

(** Readies the current token for a position where an operator may come, so that `/` divides. *)
let operator_position p = match kind p with Regex _ -> relex p ~regex:false | _ -> ()

let at p punct = match kind p with Punct q -> q = punct | _ -> false
let at_keyword p kw = match kind p with Keyword k -> k = kw | _ -> false
let at_eof p = match kind p with Eof -> true | _ -> false

(** Whether the current token continues the expression being parsed, rather than starting a new
    statement on a new line. *)
let continues p = not ((peek p).newline_before && p.newlines)

let eat p punct =
  if at p punct then begin
    ignore (advance p);
    true
  end
  else false

let eat_keyword p kw =
  if at_keyword p kw then begin
    ignore (advance p);
    true
  end
  else false

(** Every token lexed, in order, ending with Eof, and the lexer's diagnostics. Call it after
    parsing, when the buffer holds the readings the parser chose. *)
let tokens p =
  fill p p.pos;
  (* Lookahead past the end repeats the Eof entry; keep the first. *)
  let rec upto_eof i acc =
    let entry = p.buffer.(i) in
    if is_eof entry || i + 1 >= p.filled then List.rev (entry :: acc)
    else upto_eof (i + 1) (entry :: acc)
  in
  let entries = upto_eof 0 [] in
  (List.map (fun e -> e.token) entries, List.concat_map (fun e -> e.lex_diagnostics) entries)

(** {1 Spans and ids} *)

let fresh_id p =
  let id = p.next_id in
  p.next_id <- id + 1;
  id

let file p = p.src.id
let span p start stop = Span.make ~file:(file p) ~start ~stop

(** The span from offset [start] to the end of the last consumed token. *)
let span_from p start = span p start (max start p.last_stop)

let start_of p = (peek p).span.start

(** Where a missing token belongs: at the current token if it is on the same line, and otherwise
    just after the last consumed token. *)
let missing_span p =
  let t = peek p in
  if (t.newline_before && p.pos <> p.statement_pos) || at_eof p then
    Span.point ~file:(file p) p.last_stop
  else t.span

(** Whether a newline before the current token cuts short what the parser is reading: true unless
    the token is the first of its statement or arm. *)
let line_ended p = (peek p).newline_before && p.newlines && p.pos <> p.statement_pos

(** Marks the cursor as the start of a statement, arm or member. *)
let begin_statement p = p.statement_pos <- p.pos

(** {1 Context flags} *)

let with_flags p ~newlines ~head f =
  let saved_newlines = p.newlines and saved_head = p.head in
  p.newlines <- newlines;
  p.head <- head;
  let result = f () in
  p.newlines <- saved_newlines;
  p.head <- saved_head;
  result

(** Inside parentheses, brackets and literal braces: newlines do not end anything, and braces are
    ordinary again. *)
let nested p f = with_flags p ~newlines:false ~head:false f

(** Inside a body or block, where statements end at newlines. *)
let in_body p f = with_flags p ~newlines:true ~head:false f

(** In the head of an [if], [for] or [match] (D0003). *)
let in_head p f = with_flags p ~newlines:p.newlines ~head:true f

(** Whether the [{] at the cursor closes on its own line, and another [{] follows on that line: in a
    head, where the first [{] should open the body, a block that was meant for the head (D0003). It
    looks no further than the line, so it costs no more than the line does, and it leaves the cursor
    where it was. *)
let block_then_brace p =
  let saved_looks = p.looks in
  (* Each step looks further along the line, however long, so the parser is not stuck. *)
  let entry_at p i =
    p.looks <- saved_looks;
    entry_at p i
  in
  let brace i punct = match (entry_at p i).token.kind with Punct q -> q = punct | _ -> false in
  let rec scan i depth =
    let t = (entry_at p i).token in
    if i > p.pos && t.newline_before then false
    else if is_eof (entry_at p i) then false
    else if brace i Lbrace then scan (i + 1) (depth + 1)
    else if brace i Rbrace then
      if depth = 1 then
        let next = (entry_at p (i + 1)).token in
        (not next.newline_before) && brace (i + 1) Lbrace
      else scan (i + 1) (depth - 1)
    else scan (i + 1) depth
  in
  let found = at p Lbrace && scan p.pos 0 in
  p.looks <- saved_looks;
  found

(** Whether what follows on this line reads as a match arm: a few tokens and then a [->], outside
    brackets. It looks no further than any pattern goes, so a long line costs no more. *)
let arm_on_line p =
  let furthest = p.pos + 40 in
  let rec scan i depth =
    let entry = entry_at p i in
    if i > furthest || is_eof entry || (i > p.pos && entry.token.newline_before) then false
    else
      match entry.token.kind with
      | Punct (Lparen | Lbracket | Lbrace | Map_open | Binary_open) -> scan (i + 1) (depth + 1)
      | Punct (Rparen | Rbracket | Rbrace | Binary_close) -> depth > 0 && scan (i + 1) (depth - 1)
      | Punct Arrow when depth = 0 -> i > p.pos
      | _ -> scan (i + 1) depth
  in
  scan p.pos 0

(** {1 Speculation} *)

type mark = {
  mark_pos : int;
  mark_stop : int;
  mark_diagnostics : Diagnostic.t list;
  mark_id : int;
  mark_recovering : bool;
}

let save p =
  {
    mark_pos = p.pos;
    mark_stop = p.last_stop;
    mark_diagnostics = p.diagnostics;
    mark_id = p.next_id;
    mark_recovering = p.recovering;
  }

let restore p m =
  p.pos <- m.mark_pos;
  p.last_stop <- m.mark_stop;
  p.diagnostics <- m.mark_diagnostics;
  p.next_id <- m.mark_id;
  p.recovering <- m.mark_recovering

(** {1 Diagnostics} *)

(** Reports a problem that leaves the parser in step, such as a chained comparison. *)
let report p (d : Diagnostic.t) = p.diagnostics <- d :: p.diagnostics

(** Reports a syntax error, unless one was just reported and the parser has not yet found its
    footing, in which case this one is most likely an echo of it. *)
let syntax_error p (d : Diagnostic.t) =
  if not p.recovering then begin
    report p d;
    p.recovering <- true
  end

(** Marks a point where the parser is back in step: the end of a statement, or a separator or
    closing bracket of a list. *)
let synced p = p.recovering <- false

let diagnostics p = List.rev p.diagnostics
