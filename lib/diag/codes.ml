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
let unterminated_string = { id = "E0005"; title = "unterminated string" }
let unknown_escape = { id = "E0006"; title = "unknown escape" }
let unicode_escape = { id = "E0007"; title = "invalid Unicode escape" }
let unterminated_interpolation = { id = "E0008"; title = "unterminated interpolation" }
let sigil_interpolation = { id = "E0009"; title = "interpolation in a sigil" }
let single_quote = { id = "E0010"; title = "single-quoted string" }
let unterminated_triple = { id = "E0011"; title = "unterminated triple-quoted string" }
let text_after_triple = { id = "E0012"; title = "text after an opening triple quote" }
let triple_close_line = { id = "E0013"; title = "closing triple quote not on its own line" }
let triple_indent = { id = "E0014"; title = "under-indented line in a triple-quoted string" }
let unterminated_regex = { id = "E0015"; title = "unterminated regex" }
let regex_flag = { id = "E0016"; title = "invalid regex flag" }

let all =
  [
    unexpected_character;
    invalid_utf8;
    number_suffix;
    missing_hex_digits;
    unterminated_string;
    unknown_escape;
    unicode_escape;
    unterminated_interpolation;
    sigil_interpolation;
    single_quote;
    unterminated_triple;
    text_after_triple;
    triple_close_line;
    triple_indent;
    unterminated_regex;
    regex_flag;
  ]
