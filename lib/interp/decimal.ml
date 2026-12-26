(* Decimals (D0072): an exact number, [units / 10^places], where [places] counts the digits
   after the point as written or as arithmetic gives them. *)

type t = { units : Z.t; places : int }

let ten = Z.of_int 10
let scale n = Z.pow ten n

(* [d] with [n >= d.places] places, the same value. *)
let widen d n = if n = d.places then d.units else Z.mul d.units (scale (n - d.places))

(* The powers of 10 that [d]'s size is between, from its count of bits; [d] is not zero. *)
let magnitude d =
  let bits = Float.of_int (Z.numbits d.units) and places = Float.of_int d.places in
  (((bits -. 1.) *. 0.30102) -. places, (bits *. 0.30104) -. places)

(* Numbers of different sizes compare by size alone: [1] and [1e-1000000000] would need a billion
   digits to have the same places. The margin covers the rounding in [magnitude]. *)
let compare a b =
  let exact () =
    let n = max a.places b.places in
    Z.compare (widen a n) (widen b n)
  in
  let sign = Z.sign a.units in
  if sign <> Z.sign b.units then Int.compare sign (Z.sign b.units)
  else if sign = 0 then 0
  else if a.places = b.places then Z.compare a.units b.units
  else
    let low_a, high_a = magnitude a and low_b, high_b = magnitude b in
    if low_a > high_b +. 1. then sign else if low_b > high_a +. 1. then -sign else exact ()

let add a b =
  let n = max a.places b.places in
  { units = Z.add (widen a n) (widen b n); places = n }

let sub a b =
  let n = max a.places b.places in
  { units = Z.sub (widen a n) (widen b n); places = n }

let mul a b = { units = Z.mul a.units b.units; places = a.places + b.places }
let neg a = { a with units = Z.neg a.units }
let of_int n = { units = Z.of_int64 n; places = 0 }

(* [n / d] rounded to an integer, half to even. *)
let round_div n d =
  let q, r = Z.div_rem n d in
  let twice = Z.mul (Z.abs r) (Z.of_int 2) in
  let c = Z.compare twice (Z.abs d) in
  if c < 0 || (c = 0 && Z.is_even q) then q
  else if Z.sign n * Z.sign d < 0 then Z.pred q
  else Z.succ q

(** [d] with exactly [n] places, rounded half to even. *)
let round d n =
  if n >= d.places then { units = widen d n; places = n }
  else { units = round_div d.units (scale (d.places - n)); places = n }

let max_places = 20

(** [d] times [10^n], every digit kept: the point moves [n] places right, or left when [n] is
    negative, and a whole number keeps no places. *)
let shift d n =
  if n <= d.places then { d with places = d.places - n }
  else { units = Z.mul d.units (scale (n - d.places)); places = 0 }

(** [a / b]: the larger count of places, or more if the exact quotient needs them, up to
    [max_places]; [None] when [b] is zero. *)
let div a b =
  if Z.equal b.units Z.zero then None
  else
    let least = max a.places b.places in
    let limit = max least max_places in
    (* units / 10^p = (a.units / 10^a.places) / (b.units / 10^b.places) *)
    let exact p =
      let n = Z.mul a.units (scale (p + b.places)) and d = Z.mul b.units (scale a.places) in
      let q, r = Z.div_rem n d in
      if Z.equal r Z.zero then Some { units = q; places = p } else None
    in
    let rec find p =
      if p > limit then None else match exact p with Some q -> Some q | None -> find (p + 1)
    in
    match find least with
    | Some q -> Some q
    | None ->
        let n = Z.mul a.units (scale (limit + b.places)) and d = Z.mul b.units (scale a.places) in
        Some { units = round_div n d; places = limit }

(** [a % b], as [a - b * q] with [q] truncated toward zero; [None] when [b] is zero. *)
let rem a b =
  if Z.equal b.units Z.zero then None
  else
    let n = max a.places b.places in
    Some { units = Z.rem (widen a n) (widen b n); places = n }

(** The text with its places: [12.50], [-0.5], [2]. *)
let to_string d =
  let digits = Z.to_string (Z.abs d.units) in
  let sign = if Z.sign d.units < 0 then "-" else "" in
  if d.places = 0 then sign ^ digits
  else
    let digits = String.make (max 0 (d.places + 1 - String.length digits)) '0' ^ digits in
    let cut = String.length digits - d.places in
    sign ^ String.sub digits 0 cut ^ "." ^ String.sub digits cut d.places

(** Reads [-12.50] or [7], keeping the places written; [None] for anything else. A literal's text
    may hold underscores between digits. *)
let of_string text =
  let text = String.concat "" (String.split_on_char '_' text) in
  let body, negative =
    if String.length text > 0 && (text.[0] = '-' || text.[0] = '+') then
      (String.sub text 1 (String.length text - 1), text.[0] = '-')
    else (text, false)
  in
  let digits s = s <> "" && String.for_all (fun c -> c >= '0' && c <= '9') s in
  let whole, frac =
    match String.index_opt body '.' with
    | Some i -> (String.sub body 0 i, Some (String.sub body (i + 1) (String.length body - i - 1)))
    | None -> (body, None)
  in
  match frac with
  | None when digits whole ->
      let u = Z.of_string whole in
      Some { units = (if negative then Z.neg u else u); places = 0 }
  | Some f when digits whole && digits f ->
      let u = Z.of_string (whole ^ f) in
      Some { units = (if negative then Z.neg u else u); places = String.length f }
  | Some _ | None -> None
