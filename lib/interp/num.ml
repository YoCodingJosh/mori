(* Integer arithmetic, checked. An `Int` is 64 bits (design: Numbers and collections) and
   OCaml's own `int` has 63, so integers are [Int64]s, and every operation checks that its
   result fits its type: overflow crashes, as does dividing by zero. Division truncates
   toward zero. *)

module V = Value

(* The most digits or elements a value may count: C's largest [int], as in a built program, or
   OCaml's where that is smaller, as in the playground's WebAssembly. *)
let max_count = if Sys.int_size > 32 then Int32.to_int Int32.max_int else Int.max_int
let overflow at = V.crash at "integer overflow"

let add at a b =
  let r = Int64.add a b in
  (* Overflow when both operands have one sign and the result the other. *)
  if Int64.logand (Int64.logxor a r) (Int64.logxor b r) < 0L then overflow at else r

let sub at a b =
  let r = Int64.sub a b in
  if Int64.logand (Int64.logxor a b) (Int64.logxor a r) < 0L then overflow at else r

let mul at a b =
  if a = 0L || b = 0L then 0L
  else
    let r = Int64.mul a b in
    if (a = -1L && b = Int64.min_int) || (b = -1L && a = Int64.min_int) || Int64.div r b <> a then
      overflow at
    else r

let div at a b =
  if b = 0L then V.crash at "division by zero"
  else if a = Int64.min_int && b = -1L then overflow at
  else Int64.div a b

let rem at a b =
  if b = 0L then V.crash at "division by zero" else if b = -1L then 0L else Int64.rem a b

let neg at a = if a = Int64.min_int then overflow at else Int64.neg a

(* [a ** n], by squaring; a negative exponent crashes. *)
let pow at ~multiply a n =
  if n < 0L then V.crash at "negative exponent %Ld" n
  else
    let rec go acc base n =
      if n = 0L then acc
      else
        let acc = if Int64.logand n 1L = 1L then multiply acc base else acc in
        let n = Int64.shift_right_logical n 1 in
        if n = 0L then acc else go acc (multiply base base) n
    in
    go 1L a n

(** {1 Sized integers} *)

let range : Mori_core.Ir.sized -> int64 * int64 = function
  | I8 -> (-128L, 127L)
  | I16 -> (-32768L, 32767L)
  | I32 -> (-2147483648L, 2147483647L)
  | U8 -> (0L, 255L)
  | U16 -> (0L, 65535L)
  | U32 -> (0L, 4294967295L)
  | U64 -> (0L, -1L)

let fits (s : Mori_core.Ir.sized) n =
  match s with
  | U64 -> true
  | I8 | I16 | I32 | U8 | U16 | U32 ->
      let lo, hi = range s in
      n >= lo && n <= hi

let check at s n = if fits s n then n else overflow at

(* A [UInt64] is unsigned, so its overflow checks compare without sign. *)
let sized at (s : Mori_core.Ir.sized) op a b =
  match (s, op) with
  | U64, `Add ->
      let r = Int64.add a b in
      if Int64.unsigned_compare r a < 0 then overflow at else r
  | U64, `Sub -> if Int64.unsigned_compare a b < 0 then overflow at else Int64.sub a b
  | U64, `Mul ->
      if a = 0L || b = 0L then 0L
      else
        let r = Int64.mul a b in
        if Int64.unsigned_div r b <> a then overflow at else r
  | U64, `Div -> if b = 0L then V.crash at "division by zero" else Int64.unsigned_div a b
  | U64, `Rem -> if b = 0L then V.crash at "division by zero" else Int64.unsigned_rem a b
  | (I8 | I16 | I32 | U8 | U16 | U32), `Add -> check at s (Int64.add a b)
  | (I8 | I16 | I32 | U8 | U16 | U32), `Sub -> check at s (Int64.sub a b)
  | (I8 | I16 | I32 | U8 | U16 | U32), `Mul -> check at s (Int64.mul a b)
  | (I8 | I16 | I32 | U8 | U16 | U32), `Div -> check at s (div at a b)
  | (I8 | I16 | I32 | U8 | U16 | U32), `Rem -> rem at a b

let width : Mori_core.Ir.sized -> int = function
  | I8 | U8 -> 8
  | I16 | U16 -> 16
  | I32 | U32 -> 32
  | U64 -> 64

(** The low bits of [n] that [s] holds, read with its sign. *)
let wrap (s : Mori_core.Ir.sized) n =
  let above = 64 - width s in
  let high = Int64.shift_left n above in
  match s with
  | I8 | I16 | I32 -> Int64.shift_right high above
  | U8 | U16 | U32 | U64 -> Int64.shift_right_logical high above

(** {1 Bits}

    An `Int` or `Int64` is [None] here: 64 bits with a sign (D0129). *)

(* A shift's count. C leaves one outside the type's width undefined, so it crashes in both
   tiers. *)
let count at s n =
  let bits = Option.fold ~none:64 ~some:width s in
  if n < 0L || n >= Int64.of_int bits then
    V.crash at "a shift by %Ld is out of bounds for an integer of %d bits" n bits
  else Int64.to_int n

(* The caller wraps what this gives. *)
let shl at s a n = Int64.shift_left a (count at s n)

let shr at s a n =
  let n = count at s n in
  match s with
  | None | Some Mori_core.Ir.(I8 | I16 | I32) -> Int64.shift_right a n
  | Some (U8 | U16 | U32 | U64) -> Int64.shift_right_logical a n

(** The decimal text of a sized integer. *)
let sized_text (s : Mori_core.Ir.sized) n =
  match s with
  | U64 -> Printf.sprintf "%Lu" n
  | I8 | I16 | I32 | U8 | U16 | U32 -> Int64.to_string n

(** {1 Floats} *)

(** The shortest text that reads back as the same Float, with a point (D0017). *)
let float_text f =
  if Float.is_nan f then "NaN"
  else if Float.is_integer f && Float.abs f < 1e16 then Printf.sprintf "%.1f" f
  else if f = Float.infinity then "Infinity"
  else if f = Float.neg_infinity then "-Infinity"
  else
    let rec shortest p =
      let s = Printf.sprintf "%.*g" p f in
      if p >= 17 || float_of_string s = f then s else shortest (p + 1)
    in
    shortest 1
