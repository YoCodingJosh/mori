(* A source file in memory, and the line table that turns byte offsets into line
   and column. The table is built the first time a position is asked for, because
   most runs never show a diagnostic. *)

type t = { id : int; path : string; text : string; line_starts : int array Lazy.t }

(* Offset 0 starts line 1, and every newline starts the next line. *)
let line_starts_of text =
  let starts = ref [ 0 ] in
  String.iteri (fun i c -> if c = '\n' then starts := (i + 1) :: !starts) text;
  Array.of_list (List.rev !starts)

let make ~id ~path text = { id; path; text; line_starts = lazy (line_starts_of text) }

type position = { line : int; column : int }
(** Both count from 1. A column counts Unicode scalar values, not bytes, so a caret under [森] lines
    up in a terminal that shows it as one character. *)

(* The index of the last line start at or before [offset]. *)
let line_index starts offset =
  let rec search low high =
    if low >= high then low
    else
      let mid = (low + high + 1) / 2 in
      if starts.(mid) <= offset then search mid high else search low (mid - 1)
  in
  search 0 (Array.length starts - 1)

(* UTF-8 continuation bytes look like 0b10xxxxxx; every other byte starts a
   character, so counting the others counts characters, even in invalid text. *)
let count_chars text ~start ~stop =
  let count = ref 0 in
  for i = start to stop - 1 do
    if Char.code text.[i] land 0xC0 <> 0x80 then incr count
  done;
  !count

(** The line and column of [offset]. The end of the file is a valid offset. *)
let position src offset =
  if offset < 0 || offset > String.length src.text then
    Ice.fail "Source.position: offset %d outside %s (%d bytes)" offset src.path
      (String.length src.text);
  let starts = Lazy.force src.line_starts in
  let index = line_index starts offset in
  let column = 1 + count_chars src.text ~start:starts.(index) ~stop:offset in
  { line = index + 1; column }

let line_count src = Array.length (Lazy.force src.line_starts)

(** The text of line [line], without its newline or a carriage return before it. *)
let line_text src line =
  let starts = Lazy.force src.line_starts in
  if line < 1 || line > Array.length starts then
    Ice.fail "Source.line_text: no line %d in %s" line src.path;
  let start = starts.(line - 1) in
  let stop = if line = Array.length starts then String.length src.text else starts.(line) - 1 in
  let stop = if stop > start && src.text.[stop - 1] = '\r' then stop - 1 else stop in
  String.sub src.text start (stop - start)
