(* Names, literals and strings. A literal prints as its source text, so `1_000`, `0xCA`
   and the escapes in a string stay as their author wrote them; the tree holds only
   their values. A triple-quoted string moves with the code around it: its lines keep
   their indentation relative to its closing quotes, which line up two columns in from
   the line the string starts on. *)

open Mori_diag
open Mori_syntax
open Ast
open Doc
module Tr = Trivia

let ice fmt = Ice.fail fmt

let qualified (q : qualified) =
  match q.qualifier with Some m -> text (m.text ^ "." ^ q.name.text) | None -> text q.name.text

let name (n : name) = text n.text

(* `- 1` in a pattern is the literal `-1`. *)
let negative_number source =
  if String.length source > 1 && source.[0] = '-' then
    "-" ^ String.trim (String.sub source 1 (String.length source - 1))
  else source

let strip_cr line =
  let n = String.length line in
  if n > 0 && line.[n - 1] = '\r' then String.sub line 0 (n - 1) else line

let is_blank line = String.for_all (fun c -> c = ' ' || c = '\t') line

let starts_with ~prefix s =
  String.length s >= String.length prefix && String.sub s 0 (String.length prefix) = prefix

(* The lines after the opening quotes, each without the closing line's indentation,
   or [None] if one does not start with it. *)
let relative_lines lines =
  match List.rev lines with
  | [] -> None
  | closing :: _ ->
      let indent = String.sub closing 0 (String.length closing - String.length "\"\"\"") in
      let relative line =
        if starts_with ~prefix:indent line then
          Some (String.sub line (String.length indent) (String.length line - String.length indent))
        else if is_blank line then Some ""
        else None
      in
      let rel = List.map relative lines in
      if List.for_all Option.is_some rel then Some (List.map Option.get rel) else None

(** A triple-quoted string spanning [span]. [reindent] is false when an interpolation spans lines,
    since a line that starts inside code has no indentation to keep. *)
let triple ctx (span : Span.t) ~reindent =
  (* Comments inside a multi-line interpolation are part of this text. *)
  Tr.skip_before ctx span.stop;
  match List.map strip_cr (String.split_on_char '\n' (Tr.slice ctx span)) with
  | [] | [ _ ] -> ice "Leaf.triple: a triple-quoted string without a newline"
  | first :: rest -> (
      let opening = "\"\"\"" in
      if not (starts_with ~prefix:opening first) then
        ice "Leaf.triple: a triple-quoted string that does not start with its quotes";
      match if reindent then relative_lines rest else None with
      | Some lines -> text opening ^^ verbatim_lines ~relative:true lines
      | None -> text first ^^ verbatim_lines ~relative:false rest)

let literal ctx (span : Span.t) = function
  | L_string { quote = Triple; _ } -> triple ctx span ~reindent:true
  | L_bool b -> text (string_of_bool b)
  | L_int _ | L_float _ -> text (negative_number (Tr.slice ctx span))
  | L_string { quote = Quoted; _ }
  | L_decimal _ | L_duration _ | L_raw_string _ | L_sigil _ | L_regex _ ->
      text (Tr.slice ctx span)

(** The source text of the token at [offset], with a `-` joined to the number after it. *)
let number_at ctx offset =
  let token = Tr.token_from ctx offset in
  match token.kind with
  | Punct Minus -> "-" ^ Tr.slice ctx (Tr.token_from ctx token.span.stop).span
  | _ -> Tr.slice ctx token.span
