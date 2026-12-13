(* Equality and order. Only derives and the built-in types implement `Eq` and `Ord`, and
   both compare structurally, so any two values of one type compare here without a
   dictionary (D0071): constructors by their order in the declaration, then their fields;
   records, tuples and lists field by field. A Float orders by IEEE 754's total order, so
   sorting by one never fails, and equals by IEEE 754's `==`. A map equals another with the
   same entries in any order. *)

module V = Value

let total_float (x : float) (y : float) =
  (* IEEE 754 total order: the bits as a sign-magnitude integer. *)
  let key f =
    let b = Int64.bits_of_float f in
    if Int64.compare b 0L < 0 then Int64.logxor b Int64.max_int else b
  in
  Int64.compare (key x) (key y)

let rec compare (a : V.t) (b : V.t) =
  match (a, b) with
  | Unit, Unit -> 0
  | Bool x, Bool y -> Bool.compare x y
  | Int x, Int y -> Int64.compare x y
  | Sized (U64, x), Sized (_, y) -> Int64.unsigned_compare x y
  | Sized (_, x), Sized (_, y) -> Int64.compare x y
  | Float x, Float y -> total_float x y
  | Str x, Str y | Bytes x, Bytes y -> String.compare x y
  | Decimal x, Decimal y -> Decimal.compare x y
  | Big x, Big y -> Z.compare x y
  | Duration x, Duration y | Instant x, Instant y -> Int64.compare x y
  | Con x, Con y -> if x.tag <> y.tag then Int.compare x.tag y.tag else arrays x.args y.args
  | Record x, Record y -> arrays x.fields y.fields
  | Tuple x, Tuple y | List x, List y -> arrays x y
  | Range x, Range y ->
      let c = Int64.compare x.start y.start in
      if c <> 0 then c else Int64.compare x.stop y.stop
  | Map x, Map y ->
      let c = arrays x.keys y.keys in
      if c <> 0 then c else arrays x.values y.values
  | Handle x, Handle y -> Stdlib.compare x y
  | ( ( Unit | Bool _ | Int _ | Sized _ | Float _ | Decimal _ | Big _ | Str _ | Bytes _ | Duration _
      | Instant _ | Con _ | Record _ | Tuple _ | List _ | Range _ | Map _ | Handle _ | Closure _
      | Native _ | Regex _ | Match _ ),
      _ ) ->
      Mori_diag.Ice.fail "Compare.compare: values of different kinds, or functions"

(* Lexicographic, a shorter prefix first. *)
and arrays x y =
  let n = Array.length x and m = Array.length y in
  let rec go i =
    if i = n || i = m then Int.compare n m
    else
      let c = compare x.(i) y.(i) in
      if c <> 0 then c else go (i + 1)
  in
  go 0

let rec equal (a : V.t) (b : V.t) =
  match (a, b) with
  | Float x, Float y -> x = y
  | Con x, Con y -> x.tag = y.tag && all_equal x.args y.args
  | Record x, Record y -> all_equal x.fields y.fields
  | Tuple x, Tuple y | List x, List y -> all_equal x y
  | Map x, Map y ->
      Array.length x.keys = Array.length y.keys
      && Array.for_all2
           (fun k v -> match find y k with Some w -> equal v w | None -> false)
           x.keys x.values
  | ( ( Unit | Bool _ | Int _ | Sized _ | Float _ | Decimal _ | Big _ | Str _ | Bytes _ | Duration _
      | Instant _ | Con _ | Record _ | Tuple _ | List _ | Range _ | Map _ | Handle _ | Closure _
      | Native _ | Regex _ | Match _ ),
      _ ) ->
      compare a b = 0

and all_equal x y = Array.length x = Array.length y && Array.for_all2 equal x y

(** The value under [key] in [m]. *)
and find (m : V.map) key =
  let n = Array.length m.keys in
  let rec go i =
    if i = n then None else if equal m.keys.(i) key then Some m.values.(i) else go (i + 1)
  in
  go 0
