(* Character classes for the lexer. Mori code outside strings and comments is ASCII
   (grammar §1), so these look at single bytes; UTF-8 only matters inside text. *)

let is_digit c = c >= '0' && c <= '9'
let is_lower c = c >= 'a' && c <= 'z'
let is_upper c = c >= 'A' && c <= 'Z'
let is_letter c = is_lower c || is_upper c
let is_ident_start c = is_letter c || c = '_'
let is_ident_char c = is_letter c || is_digit c || c = '_'
let is_hex c = is_digit c || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F')

(** Spaces, tabs and carriage returns separate tokens; a newline does more. *)
let is_blank c = c = ' ' || c = '\t' || c = '\r'

(** The byte at [i], or ['\000'] past the end, so lookahead needs no bounds checks. A real NUL in
    the source is still caught: the lexer checks the end of the text before trusting this sentinel.
*)
let at text i = if i >= 0 && i < String.length text then String.unsafe_get text i else '\000'

(** The UTF-8 character at [i] and its length in bytes, or [Error n] if the [n] bytes there are not
    valid UTF-8. *)
let utf8_at text i =
  let d = String.get_utf_8_uchar text i in
  if Uchar.utf_decode_is_valid d then Ok (Uchar.utf_decode_uchar d, Uchar.utf_decode_length d)
  else Error (Uchar.utf_decode_length d)

(** How a character appears in a message: itself if printable, or [U+0007]. *)
let describe_uchar u =
  let code = Uchar.to_int u in
  if code < 0x20 || code = 0x7F || (code >= 0x80 && code < 0xA0) then Printf.sprintf "U+%04X" code
  else
    let buf = Buffer.create 4 in
    Buffer.add_utf_8_uchar buf u;
    "`" ^ Buffer.contents buf ^ "`"
