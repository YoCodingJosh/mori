(* Helpers every part of the parser shares: describing tokens in messages, expecting
   a token, comma-separated lists, and skipping ahead to where parsing can resume. *)

open Mori_diag
module P = Parse_ctx

(** How a message names a token: "`)`", "keyword `let`", "a string". *)
let describe (t : Token.t) =
  let code s = "`" ^ s ^ "`" in
  match t.kind with
  | Lower s | Upper s -> code s
  | Underscore -> code "_"
  | Keyword k -> "keyword " ^ code (Token.keyword_text k)
  | Int s | Float s -> code s
  | Decimal s -> code (s ^ "d")
  | Duration { amount; unit } -> code (amount ^ Token.time_unit_text unit)
  | String _ -> "a string"
  | Raw_string _ -> "a raw string"
  | Sigil { name; _ } -> "a ~" ^ name ^ " sigil"
  | Regex _ -> "a regex"
  | Punct p -> code (Token.punct_text p)
  | Foreign c -> code (String.make 1 c)
  | Eof -> "the end of the file"

(** Describes the current token, or the end of its line when a newline ends what the parser was
    reading. *)
let found p =
  if P.line_ended p && not (P.at_eof p) then "the end of the line" else describe (P.peek p)

let punct_code punct = "`" ^ Token.punct_text punct ^ "`"

(** Reports "expected [what], found ..." at the current token. *)
let expected ?(code = Codes.unexpected_token) ?notes ?fixes p what =
  P.syntax_error p
    (Diagnostic.error code (P.missing_span p) ?notes ?fixes
       (Printf.sprintf "expected %s, found %s" what (found p)))

(** Consumes [punct], or reports that it is missing. Returns the token's span. *)
let expect p punct =
  if P.at p punct then Some (P.advance p).span
  else begin
    expected p (punct_code punct);
    None
  end

let expect_keyword p kw =
  if P.eat_keyword p kw then true
  else begin
    expected p ("keyword `" ^ Token.keyword_text kw ^ "`");
    false
  end

(** A lowercase name, or a report that one is missing. *)
let lower_name p ~what : Ast.name option =
  match P.kind p with
  | Lower text ->
      let t = P.advance p in
      Some { text; span = t.span }
  | _ ->
      expected p what;
      None

let upper_name p ~what : Ast.name option =
  match P.kind p with
  | Upper text ->
      let t = P.advance p in
      Some { text; span = t.span }
  | _ ->
      expected p what;
      None

(** A capitalized name, maybe qualified by a module: [Get] or [json.Null]. Consumes it if the
    current tokens are one; otherwise consumes nothing. *)
let qualified p : Ast.qualified option =
  let start = P.start_of p in
  match (P.kind p, (P.peek_nth p 1).kind, (P.peek_nth p 2).kind) with
  | Upper text, _, _ ->
      let t = P.advance p in
      Some { qualifier = None; name = { text; span = t.span }; span = t.span }
  | Lower module_name, Punct Dot, Upper text ->
      let m = P.advance p in
      ignore (P.advance p);
      let t = P.advance p in
      Some
        {
          qualifier = Some { text = module_name; span = m.span };
          name = { text; span = t.span };
          span = P.span_from p start;
        }
  | _ -> None

(** The literal a token stands for, if it is one. *)
let literal (k : Token.kind) : Ast.literal option =
  match k with
  | Int s -> Some (L_int s)
  | Float s -> Some (L_float s)
  | Decimal s -> Some (L_decimal s)
  | Duration { amount; unit } -> Some (L_duration { amount; unit })
  | Keyword True -> Some (L_bool true)
  | Keyword False -> Some (L_bool false)
  | String { quote; piece = Whole; text } -> Some (L_string { quote; text })
  | Raw_string text -> Some (L_raw_string text)
  | Sigil { name; text } -> Some (L_sigil { sigil = name; text })
  | Regex { pattern; flags } -> Some (L_regex { pattern; flags })
  | _ -> None

(* Skips the rest of an interpolated string, through its Tail. *)
let skip_interpolated p =
  let rec go () =
    match P.kind p with
    | String { piece = Tail; _ } -> ignore (P.advance p)
    | Eof -> ()
    | _ ->
        ignore (P.advance p);
        go ()
  in
  ignore (P.advance p);
  go ()

(** A double-quoted string without interpolation, such as a test's name. Returns its text and span.
*)
let plain_string p ~what =
  match P.kind p with
  | String { quote = Quoted; piece = Whole; text } -> Some (text, (P.advance p).span)
  | String { piece = Head; _ } ->
      let start = P.start_of p in
      skip_interpolated p;
      P.syntax_error p
        (Diagnostic.error Codes.plain_string (P.span_from p start)
           (Printf.sprintf "%s cannot interpolate" what)
           ~notes:[ "write `\\#{` for a literal `#{`" ]);
      None
  | _ ->
      expected p what;
      None

(** The text of the token [n] ahead if it can be a label: a lowercase name, or any keyword but [let]
    and [var] (D0056). *)
let label_at p n =
  match (P.peek_nth p n).kind with
  | Lower text -> Some text
  | Keyword (Let | Var) -> None
  | Keyword k -> Some (Token.keyword_text k)
  | _ -> None

(** At [label:], consumes both and returns the label. *)
let label_colon p : Ast.name option =
  match (label_at p 0, (P.peek_nth p 1).kind) with
  | Some text, Punct Colon ->
      let t = P.advance p in
      ignore (P.advance p);
      Some { text; span = t.span }
  | _ -> None

(** {1 Skipping} *)

let closes_bracket : Token.kind -> bool = function
  | Punct (Rparen | Rbracket | Rbrace | Binary_close) -> true
  | _ -> false

let opens_bracket : Token.kind -> bool = function
  | Punct (Lparen | Lbracket | Lbrace | Map_open | Binary_open) -> true
  | _ -> false

(** Skips tokens until [stop] holds at the current nesting level, a token closes an enclosing
    bracket, or the file ends. A bracket opened while skipping is skipped whole, so a stop inside it
    does not count. *)
let skip p ~stop =
  let rec go depth =
    let k = P.kind p in
    if P.at_eof p then ()
    else if opens_bracket k then begin
      ignore (P.advance p);
      go (depth + 1)
    end
    else if closes_bracket k then
      begin if depth > 0 then begin
        ignore (P.advance p);
        go (depth - 1)
      end
      end
    else if depth = 0 && stop p then ()
    else begin
      ignore (P.advance p);
      go depth
    end
  in
  go 0

(** Skips to the start of the next line, or to a closing bracket. *)
let skip_line p = skip p ~stop:(fun p -> (P.peek p).newline_before)

(** Keywords that only start a statement or an item, never an expression, so one at the start of a
    line inside an unclosed bracket means the bracket was never closed. *)
let starts_statement_only : Token.kind -> bool = function
  | Keyword
      ( Let | Var | For | Return | Break | Continue | Assert | Forall | Fn | Type | Protocol | Impl
      | Actor | Extend | Test | Const | Extern | Import | Module | Pub | Opaque | Panic ) ->
      true
  | _ -> false

(** {1 Delimited lists} *)

let close_text : Token.punct -> string = function
  | Rparen -> ")"
  | Rbracket -> "]"
  | Rbrace -> "}"
  | Binary_close -> ">>"
  | p -> Token.punct_text p

(** Reports that the bracket at [opener] never closes, with a fix that closes it after the last
    token read. It is reported even right after another error, which it explains rather than echoes.
*)
let unclosed p ~(opener : Span.t) ~close =
  let opener_text = String.sub p.P.src.text opener.start (Span.length opener) in
  let at = Span.point ~file:(P.file p) p.P.last_stop in
  (* A brace closes a body, whose `}` goes on a line of its own. *)
  let insertion = match close with Token.Rbrace -> "\n}" | _ -> close_text close in
  p.P.recovering <- true;
  P.report p
    (Diagnostic.error Codes.unclosed_delimiter opener
       (Printf.sprintf "this `%s` is never closed" opener_text)
       ~labels:[ Diagnostic.label at ("expected `" ^ close_text close ^ "` here") ]
       ~fixes:
         [
           Diagnostic.fix ("insert `" ^ close_text close ^ "`") [ Diagnostic.replace at insertion ];
         ])

(* Whether the list cannot go on: the file ended, a different bracket closes, or a
   line starts with a keyword no list element can start with. *)
let list_stops p ~close =
  let t = P.peek p in
  P.at_eof p
  || (closes_bracket t.kind && not (P.at p close))
  || (t.newline_before && starts_statement_only t.kind)

(** Parses [item]s separated by commas, with an optional trailing comma, up to and including
    [close]. The opening bracket, at [opener], is already consumed. Returns the items and the span
    of [close], if it was found. *)
let delimited p ~(opener : Span.t) ~close item =
  P.nested p (fun () ->
      let finish acc closing = (List.rev acc, closing) in
      let rec loop acc =
        if P.at p close then begin
          P.synced p;
          finish acc (Some (P.advance p).span)
        end
        else if list_stops p ~close then begin
          unclosed p ~opener ~close;
          finish acc None
        end
        else
          let x = item p in
          if P.eat p Comma then begin
            P.synced p;
            loop (x :: acc)
          end
          else if P.at p close || list_stops p ~close then loop (x :: acc)
          else begin
            expected p (Printf.sprintf "`,` or `%s`" (close_text close));
            skip p ~stop:(fun p -> P.at p Comma || list_stops p ~close);
            if P.eat p Comma then P.synced p;
            loop (x :: acc)
          end
      in
      loop [])
