(* The rule that a `String` always holds UTF-8 (D0170). Text that comes from outside is checked as it
   comes in, so nothing after that needs to. *)

(* Eight clear high bits mean eight ASCII bytes, in either byte order. Check the last
   eight first, overlapping the previous word when needed, so there is no scalar tail.
   Leave all other inputs to the standard UTF-8 validator. *)
let valid s =
  let last = String.length s - 8 in
  let ascii i = Int64.logand (String.get_int64_ne s i) 0x8080_8080_8080_8080L = 0L in
  let rec loop i = i >= last || (ascii i && loop (i + 8)) in
  (last >= 0 && ascii last && loop 0) || String.is_valid_utf_8 s

(** [s] with U+FFFD for each part that is not UTF-8: for each start of a character that breaks off,
    and for each byte that starts none, as browsers do. *)
let repaired s =
  if valid s then s
  else
    let b = Buffer.create (String.length s + 16) in
    let rec go i =
      if i < String.length s then begin
        let d = String.get_utf_8_uchar s i in
        Buffer.add_utf_8_uchar b (Uchar.utf_decode_uchar d);
        go (i + Uchar.utf_decode_length d)
      end
    in
    go 0;
    Buffer.contents b
