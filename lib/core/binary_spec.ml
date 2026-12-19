(* Reading the segment descriptions Lbinary writes (D0030). The interpreter reads a
   spec when it builds or matches bytes. The native backend reads it once, when writing
   out the static layout. *)

type int_kind = { signed : bool; bits : int; big_endian : bool }
type kind = Integer of int_kind | Rest | Count of int64 | Count_of of int

let int_kind text =
  let signed = text.[0] = 'i' in
  let digits, endian =
    match String.length text with
    | 2 -> (String.sub text 1 1, "be")
    | n -> (String.sub text 1 (n - 3), String.sub text (n - 2) 2)
  in
  { signed; bits = int_of_string digits; big_endian = endian = "be" }

let kind text =
  match String.index_opt text '(' with
  | None when text = "bytes" -> Rest
  | None -> Integer (int_kind text)
  | Some i -> (
      let inner = String.sub text (i + 1) (String.length text - i - 2) in
      match inner.[0] with
      | '@' -> Count_of (int_of_string (String.sub inner 1 (String.length inner - 1)))
      (* A length larger than any string cannot match. *)
      | _ -> Count (Option.value ~default:(-1L) (Int64.of_string_opt inner)))

(* A spec's segment kinds, which Core writes joined by commas: none for [<<>>]. *)
let segments spec = if spec = "" then [] else String.split_on_char ',' spec

let split text =
  match String.index_from_opt text 1 '=' with
  | Some i -> (String.sub text 0 i, `Equal (String.sub text (i + 1) (String.length text - i - 1)))
  | None -> (
      let n = String.length text in
      let k = String.sub text 0 (n - 1) in
      match text.[n - 1] with '?' -> (k, `Bind) | _ -> (k, `Skip))

(* The checker also permits decimal UInt64 patterns beyond Int64.max_int. *)
let integer text =
  match Int64.of_string_opt text with Some n -> n | None -> Int64.of_string ("0u" ^ text)
