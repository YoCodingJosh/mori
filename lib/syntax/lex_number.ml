(* Number literals: integers, hex integers, floats, decimals and durations
   (grammar §1, Numbers). A literal keeps its digits as text; inference decides its
   type later (D0031), and a later stage checks that it fits. *)

open Mori_diag

let strip_underscores s = String.concat "" (String.split_on_char '_' s)

(* digits = digit { digit | "_" }, starting at a digit; returns where they end. *)
let rec digits_end text i =
  let c = Chars.at text i in
  if Chars.is_digit c || c = '_' then digits_end text (i + 1) else i

let rec ident_end text i =
  if Chars.is_ident_char (Chars.at text i) then ident_end text (i + 1) else i

let suffix_notes =
  [
    "a number may end in `d`, for a Decimal, or in a duration unit: `ns`, `us`, `ms`, `s`, `m` or \
     `h`";
  ]

let hex (ctx : Lex_ctx.t) start =
  let text = ctx.text in
  let first = start + 2 in
  if Chars.is_hex (Chars.at text first) then begin
    let rec go i =
      if Chars.is_hex (Chars.at text i) || Chars.at text i = '_' then go (i + 1) else i
    in
    let stop = go first in
    let kind = Token.Int ("0x" ^ strip_underscores (String.sub text first (stop - first))) in
    let suffix_stop = ident_end text stop in
    if suffix_stop > stop then
      Lex_ctx.error ctx Codes.number_suffix ~start:stop ~stop:suffix_stop ~notes:suffix_notes
        (Printf.sprintf "`%s` is not a suffix a hex number can take"
           (String.sub text stop (suffix_stop - stop)));
    (kind, suffix_stop)
  end
  else begin
    let stop = ident_end text first in
    Lex_ctx.error ctx Codes.missing_hex_digits ~start ~stop
      (Printf.sprintf "`%s` has no hex digits after `0x`" (String.sub text start (stop - start)));
    (Token.Int "0x0", stop)
  end

(* The end of an exponent starting at [i], or [i] if there is none there. *)
let exponent_end text i =
  match Chars.at text i with
  | 'e' | 'E' ->
      let j = if Chars.at text (i + 1) = '+' || Chars.at text (i + 1) = '-' then i + 2 else i + 1 in
      if Chars.is_digit (Chars.at text j) then digits_end text j else i
  | _ -> i

let decimal (ctx : Lex_ctx.t) start =
  let text = ctx.text in
  let int_stop = digits_end text start in
  (* A float needs a digit after its dot, so `1..<10` and `3.abs()` keep the dot. *)
  let frac_stop =
    if Chars.at text int_stop = '.' && Chars.is_digit (Chars.at text (int_stop + 1)) then
      digits_end text (int_stop + 1)
    else int_stop
  in
  let stop = exponent_end text frac_stop in
  let whole = frac_stop = int_stop && stop = frac_stop in
  let literal = strip_underscores (String.sub text start (stop - start)) in
  let plain = if whole then Token.Int literal else Token.Float literal in
  let suffix_stop = ident_end text stop in
  let suffix = String.sub text stop (suffix_stop - stop) in
  let kind =
    if suffix = "" then plain
    else if suffix = "d" && stop = frac_stop then Token.Decimal literal
    else
      match Token.time_unit_of_string suffix with
      | Some unit when whole -> Token.Duration { amount = literal; unit }
      | Some _ ->
          Lex_ctx.error ctx Codes.number_suffix ~start ~stop:suffix_stop
            ~notes:[ "use a smaller unit: `2500ms` rather than `2.5s`" ]
            (Printf.sprintf "a duration needs a whole number, but `%s` has a fraction or exponent"
               (String.sub text start (suffix_stop - start)));
          plain
      | None ->
          Lex_ctx.error ctx Codes.number_suffix ~start:stop ~stop:suffix_stop ~notes:suffix_notes
            (Printf.sprintf "`%s` is not a number suffix" suffix);
          plain
  in
  (kind, suffix_stop)

(** Lexes the number starting at [start], which is a digit, and returns its kind and where it ends.
    Letters glued to a number are a bad suffix, not a new token. *)
let lex ctx start =
  if ctx.Lex_ctx.text.[start] = '0' && Chars.at ctx.text (start + 1) = 'x' then hex ctx start
  else decimal ctx start
