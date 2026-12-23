(* The protocol's positions: a line and a character in it, both from 0. A character counts
   UTF-16 units unless the editor agreed on bytes. Mori counts bytes from the file's start. *)

open Mori_diag

type encoding = Utf8 | Utf16

let name = function Utf8 -> "utf-8" | Utf16 -> "utf-16"

(* How many units the character at [offset] takes, and how many bytes. *)
let step encoding text offset =
  let c = String.get_utf_8_uchar text offset in
  let bytes = Uchar.utf_decode_length c in
  match encoding with
  | Utf8 -> (bytes, bytes)
  | Utf16 -> (Uchar.utf_16_byte_length (Uchar.utf_decode_uchar c) / 2, bytes)

(** How many units the first [bytes] of [text] take. *)
let units encoding text bytes =
  let rec count total at =
    if at >= bytes then total
    else
      let wide, step_ = step encoding text at in
      count (total + wide) (at + step_)
  in
  count 0 0

let line_start (src : Source.t) line = (Lazy.force src.line_starts).(line)

let of_offset encoding (src : Source.t) offset =
  let line = (Source.position src offset).line - 1 in
  let start = line_start src line in
  (line, units encoding (String.sub src.text start (offset - start)) (offset - start))

(** The offset of a position. One past the end of a line or of the file means its end, as the
    protocol asks. *)
let to_offset encoding (src : Source.t) (line, character) =
  if line >= Source.line_count src then String.length src.text
  else
    let start = line_start src line in
    let stop = start + String.length (Source.line_text src (line + 1)) in
    let rec walk units at =
      if units <= 0 || at >= stop then min at stop
      else
        let wide, bytes = step encoding src.text at in
        walk (units - wide) (at + bytes)
    in
    walk character start

(** {1 JSON} *)

let to_json encoding src offset : Yojson.Safe.t =
  let line, character = of_offset encoding src offset in
  `Assoc [ ("line", `Int line); ("character", `Int character) ]

let range encoding src (span : Span.t) : Yojson.Safe.t =
  `Assoc [ ("start", to_json encoding src span.start); ("end", to_json encoding src span.stop) ]
