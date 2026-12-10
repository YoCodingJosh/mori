(* How wide text looks in a terminal, so carets line up under the characters they
   mark. A tab counts as four columns, and East Asian wide characters such as 森 as
   two; everything else counts as one. *)

let tab_width = 4

(* The wide ranges of Unicode's East Asian Width property, coarsely: CJK, Hangul,
   fullwidth forms and the emoji blocks. Close enough for carets. *)
let is_wide code =
  (code >= 0x1100 && code <= 0x115F)
  || (code >= 0x2E80 && code <= 0xA4CF)
  || (code >= 0xAC00 && code <= 0xD7A3)
  || (code >= 0xF900 && code <= 0xFAFF)
  || (code >= 0xFE30 && code <= 0xFE4F)
  || (code >= 0xFF00 && code <= 0xFF60)
  || (code >= 0xFFE0 && code <= 0xFFE6)
  || (code >= 0x1F300 && code <= 0x1F64F)
  || (code >= 0x1F900 && code <= 0x1F9FF)
  || (code >= 0x20000 && code <= 0x3FFFD)

(** The display width of [text] from byte [start] to byte [stop]. *)
let width text ~start ~stop =
  let rec go i acc =
    if i >= stop then acc
    else
      let d = String.get_utf_8_uchar text i in
      let n = Uchar.utf_decode_length d in
      let code = Uchar.to_int (Uchar.utf_decode_uchar d) in
      let w = if code = 0x09 then tab_width else if is_wide code then 2 else 1 in
      go (i + n) (acc + w)
  in
  go start 0

(** [text] as it should print above a caret line: tabs become spaces, and bytes that are not UTF-8
    become U+FFFD, one per bad sequence, so they keep the width that [width] gives them. *)
let printable text =
  let buf = Buffer.create (String.length text) in
  let rec go i =
    if i < String.length text then begin
      let d = String.get_utf_8_uchar text i in
      let n = Uchar.utf_decode_length d in
      if text.[i] = '\t' then Buffer.add_string buf (String.make tab_width ' ')
      else if Uchar.utf_decode_is_valid d then Buffer.add_string buf (String.sub text i n)
      else Buffer.add_utf_8_uchar buf Uchar.rep;
      go (i + n)
    end
  in
  go 0;
  Buffer.contents buf
