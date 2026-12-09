(* The registry of diagnostic codes. Every code has a page at
   docs/errors/<id>.md, which `mori explain` prints, and at least one cram test
   that shows it; test/unit/codes_test.ml checks both. Codes are never reused or
   renumbered, like decision records. *)

type t = { id : string; title : string }

(* Lexical errors (M2). *)

let unexpected_character = { id = "E0001"; title = "unexpected character" }
let invalid_utf8 = { id = "E0002"; title = "invalid UTF-8" }
let number_suffix = { id = "E0003"; title = "invalid number suffix" }
let missing_hex_digits = { id = "E0004"; title = "hex literal without digits" }
let all = [ unexpected_character; invalid_utf8; number_suffix; missing_hex_digits ]
