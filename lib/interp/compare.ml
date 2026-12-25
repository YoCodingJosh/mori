(* Equality and order. Only derives and the built-in types implement `Eq` and `Ord`, and
   both compare structurally, so any two values of one type compare here without a
   dictionary (D0071): constructors by their order in the declaration, then their fields;
   records, tuples and lists field by field. A Float orders by IEEE 754's total order, so
   sorting by one never fails, and equals by IEEE 754's `==`. A map equals another with the
   same entries in any order, and orders by its entries in key order. *)

module V = Value

let total_float (x : float) (y : float) =
  (* IEEE 754 total order: the bits as a sign-magnitude integer. *)
  let key f =
    let b = Int64.bits_of_float f in
    if Int64.compare b 0L < 0 then Int64.logxor b Int64.max_int else b
  in
  Int64.compare (key x) (key y)

(* A constructor's fields as a program sees them: a JSON number's digits are not among them, so
   `1.50` equals `1.5` (Json_rt.raw_number). *)
let seen : V.t array -> V.t array = function [| f; Digits _ |] -> [| f |] | args -> args

(* [compare], except that with [keys] two floats equal by `==` are the same, so a map's
   index agrees with equality on `0.0` and `-0.0`. *)
let rec order ~keys (a : V.t) (b : V.t) =
  match (a, b) with
  | Unit, Unit -> 0
  | Bool x, Bool y -> Bool.compare x y
  | Int x, Int y -> Int.compare x y
  | (Int _ | Wide _), (Int _ | Wide _) -> Int64.compare (V.to_int a) (V.to_int b)
  | Sized (U64, x), Sized (_, y) -> Int64.unsigned_compare x y
  | Sized (_, x), Sized (_, y) -> Int64.compare x y
  | Float x, Float y -> if keys && x = y then 0 else total_float x y
  | Str x, Str y | Bytes x, Bytes y -> String.compare x y
  | Decimal x, Decimal y -> Decimal.compare x y
  | Big x, Big y -> Z.compare x y
  | Duration x, Duration y | Instant x, Instant y -> Int64.compare x y
  | Con x, Con y ->
      if x.tag <> y.tag then Int.compare x.tag y.tag else arrays ~keys (seen x.args) (seen y.args)
  | Record x, Record y -> arrays ~keys x.fields y.fields
  | Tuple x, Tuple y -> arrays ~keys x y
  | List x, List y -> arrays ~keys (Pvec.to_array x) (Pvec.to_array y)
  | (Range _ as x), (Range _ as y) -> (
      (* By the numbers they hold, so [1..=3] equals [1..<4] and every empty range is equal. *)
      match (V.range_ends x, V.range_ends y) with
      | None, None -> 0
      | None, Some _ -> -1
      | Some _, None -> 1
      | Some (a, b), Some (c, d) ->
          let first = Int64.compare a c in
          if first <> 0 then first else Int64.compare b d)
  | Map x, Map y ->
      (* By entries in key order, so two maps with the same entries order as equal. *)
      let sorted (m : V.map) =
        Array.of_list
          (List.map
             (fun (k, pos) ->
               match Pvec.get m.entries pos with
               | Some (_, v) -> V.Tuple [| k; v |]
               | None -> Mori_diag.Ice.fail "Compare.order: a map's index names a removed entry")
             (Ptree.to_list m.index))
      in
      arrays ~keys (sorted x) (sorted y)
  | Handle (Server x), Handle (Server y) -> (
      match Int.compare x.serving.run y.serving.run with
      | 0 -> Int.compare x.serving.pid y.serving.pid
      | order -> order)
  | Handle x, Handle y -> Stdlib.compare x y
  | Ref x, Ref y -> (
      match Int.compare x.run y.run with 0 -> Int.compare x.pid y.pid | order -> order)
  | Task x, Task y -> if x == y then 0 else Stdlib.compare x.deadline y.deadline
  | Monitor x, Monitor y -> (
      match Int.compare x.made_in y.made_in with
      | 0 -> Int.compare x.number y.number
      | order -> order)
  | ( ( Unit | Bool _ | Int _ | Wide _ | Sized _ | Float _ | Decimal _ | Big _ | Str _ | Bytes _
      | Duration _ | Instant _ | Con _ | Record _ | Tuple _ | List _ | Range _ | Map _ | Handle _
      | Ref _ | Task _ | Monitor _ | Closure _ | Native _ | Regex _ | Match _ | Pointer _ | Digits _
        ),
      _ ) ->
      Mori_diag.Ice.fail "Compare.compare: values of different kinds, or functions"

(* Lexicographic, a shorter prefix first. *)
and arrays ~keys x y =
  let n = Array.length x and m = Array.length y in
  let rec go i =
    if i = n || i = m then Int.compare n m
    else
      let c = order ~keys x.(i) y.(i) in
      if c <> 0 then c else go (i + 1)
  in
  go 0

let compare (a : V.t) (b : V.t) =
  match (a, b) with Int x, Int y -> Int.compare x y | a, b -> order ~keys:false a b

(** The order of a map's keys. *)
let key = order ~keys:true

let rec equal (a : V.t) (b : V.t) =
  match (a, b) with
  | Int x, Int y -> Int.equal x y
  | Bool x, Bool y -> Bool.equal x y
  | Str x, Str y -> String.equal x y
  | Float x, Float y -> x = y
  | Con x, Con y -> x.tag = y.tag && all_equal (seen x.args) (seen y.args)
  | Record x, Record y -> all_equal x.fields y.fields
  | Tuple x, Tuple y -> all_equal x y
  | List x, List y -> Pvec.length x = Pvec.length y && all_equal (Pvec.to_array x) (Pvec.to_array y)
  | Map x, Map y ->
      x.size = y.size
      && Pvec.fold_left
           (fun same entry ->
             same
             &&
             match entry with
             | Some (k, v) -> ( match find y k with Some w -> equal v w | None -> false)
             | None -> true)
           true x.entries
  | ( ( Unit | Bool _ | Int _ | Wide _ | Sized _ | Float _ | Decimal _ | Big _ | Str _ | Bytes _
      | Duration _ | Instant _ | Con _ | Record _ | Tuple _ | List _ | Range _ | Map _ | Handle _
      | Ref _ | Task _ | Monitor _ | Closure _ | Native _ | Regex _ | Match _ | Pointer _ | Digits _
        ),
      _ ) ->
      compare a b = 0

and all_equal x y = Array.length x = Array.length y && Array.for_all2 equal x y

(** The value under [key] in [m]. *)
and find (m : V.map) k =
  match Ptree.find key k m.index with
  | Some pos -> ( match Pvec.get m.entries pos with Some (_, v) -> Some v | None -> None)
  | None -> None
