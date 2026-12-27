(* What primitives cost, for code that has a budget (D0167). A call or a loop step is one step,
   however much the primitives inside it do, so each primitive charges for its own work as well
   (Rt.work), in units of about a byte read: 64 units are a step.

   A primitive pays for the size of what it is given and what it makes unless [rule] says
   otherwise, so a new one pays without anyone remembering to add it. One whose work grows faster
   than that, or that goes deep into a value, charges the rest where it does the work, with the
   functions here. Every charge comes from sizes, never from a clock, so code runs out at the same
   place on every machine. *)

module V = Value

(** {1 Sizes} *)

(* A list's element or a map's entry, which is a few words to copy. *)
let per_element = 16

(* 64 bits of a [BigInt]. *)
let limbs n = 1 + (Z.numbits n / 64)

(** What reading all of [v] costs, without what its elements or fields hold. It takes no time to
    know. *)
let extent (v : V.t) =
  match v with
  | Str s | Bytes s -> String.length s
  | List xs -> per_element * Pvec.length xs
  | Map m -> per_element * Pvec.length m.entries
  | Big n -> 8 * limbs n
  | Decimal d -> 8 * limbs d.units
  | Unit | Bool _ | Int _ | Wide _ | Sized _ | Float _ | Duration _ | Instant _ | Con _ | Record _
  | Tuple _ | Range _ | Handle _ | Ref _ | Task _ | Monitor _ | Closure _ | Native _ | Regex _
  | Match _ | Pointer _ | Digits _ ->
      0

(** {1 What each primitive pays} *)

type rule =
  | Whole  (** for all it is given and all it makes *)
  | Made  (** for what it makes: it looks at no more of what it is given *)
  | Inside
      (** nothing here: its work does not grow, or is all calls of a function, which are steps, or
          it charges for it itself *)

let rule = function
  (* These do not grow, or hand back or keep what they are given. *)
  | "String.show" | "String.to_json" | "String.to_json_key" | "String.from_json_key"
  | "String.to_utf8()" | "Bytes.raw" | "Bytes.length()" | "List.of" | "List.length()"
  | "List.get(_:)" | "List.last()" | "List.index" | "List.set" | "List.append(_:)"
  | "List.appended(_:)" | "Map.length()" | "BigInt.debug" | "BigInt.show" | "Decimal.show"
  | "Decimal.debug" ->
      Inside
  (* These call a function for each element, or as many as they need. *)
  | "List.map(_:)" | "List.filter(_:)" | "List.filter_map(_:)" | "List.find(_:)" | "List.count(_:)"
  | "List.all(_:)" | "List.any(_:)" | "List.fold(_:_:)" | "dbg(_:)" ->
      Inside
  (* These charge for their own work, which may stop early or go deep. *)
  | "+" | "-" | "*" | "/" | "%" | "**" | "==" | "!=" | "<" | "<=" | ">" | ">=" | "min(_:_:)"
  | "max(_:_:)" | "String.starts_with(_:)" | "String.ends_with(_:)" | "String.repeat(_:)"
  | "Bytes.zeroed(_:)" | "Range.map(_:)" | "Range.to_list()" | "List.contains(_:)"
  | "List.index_of(_:)" | "Map.of" | "Map.index" | "Map.get(_:)" | "Map.set" | "Map.remove(_:)"
  | "=~" | "Regex.find(_:)" | "Regex.find_all(_:)" | "Regex.match_pattern" | "String.scan(_:)"
  | "String.replace(matches:with:)" | "assert.failed" ->
      Inside
  | "String.take(_:)" | "String.drop(_:)" | "String.drop_last(_:)" | "List.take(_:)"
  | "List.drop(_:)" | "List.drop_last(_:)" | "Bytes.take(_:)" | "String.concat" ->
      Made
  | _ -> Whole

(** {1 Numbers}

    Sizes are floats here, since a product of two can pass a browser's [int]. *)

let charge st units = if st.Rt.metered then Rt.work st (Rt.units units)

(* GMP multiplies short numbers digit by digit, and long ones in ways that take about as long for
   each limb as multiplying it by 256 others. Dividing costs about the same. *)
let product a b = Float.max a b *. Float.min (Float.min a b) 256.

(* Reading or writing decimal digits, which splits a number again and again. *)
let digits_of a = 4. *. product a a
let size n = Float.of_int (limbs n)

(* The limbs of 10 to the power [n]. *)
let power_of_ten n = 1. +. (Float.of_int n *. 0.0520)

let big st op x y =
  let a = size x and b = size y in
  charge st
    (match op with
    | `Add | `Sub -> 8. *. Float.max a b
    | `Mul -> product a b
    | `Div | `Rem -> if a < b then 8. else (8. *. a) +. product b (a -. b +. 1.))

(** Raising a number of [bits] bits to the power [n]: its last product costs the most. *)
let power st ~bits n =
  let made = 1. +. (bits *. Float.of_int n /. 64.) in
  charge st (2. *. product made made)

(* A decimal's digits once it is given [places] places, in limbs. *)
let widened (d : Decimal.t) places =
  if places <= d.places then size d.units else size d.units +. power_of_ten (places - d.places)

(** Decimal arithmetic. Giving two numbers the same places can take far more digits than either
    holds, so those are charged as memory too, before they are made. *)
let decimal st op (x : Decimal.t) (y : Decimal.t) =
  if st.Rt.metered then (
    let n = Int.max x.places y.places in
    let same = Float.max (widened x n) (widened y n) in
    let made, units =
      match op with
      | `Add | `Sub -> (same, 2. *. product same same)
      | `Rem -> (same, 3. *. product same same)
      | `Mul -> (0., product (size x.units) (size y.units))
      | `Div ->
          (* It tries each count of places up to the most, starting over each time (Decimal.div). *)
          let most = Int.max n Decimal.max_places in
          let tries = Float.of_int (most - n + 2) in
          let a = size x.units +. power_of_ten most +. power_of_ten y.places in
          let b = size y.units +. power_of_ten x.places in
          let one = Float.max a b in
          (one, tries *. 4. *. product one one)
    in
    if made > 64. then Rt.reserve st (8. *. made);
    charge st units)

(** Writing [d] with [places] places. *)
let decimal_text st (d : Decimal.t) places =
  if st.Rt.metered then begin
    if places > 64 then Rt.reserve st (Float.of_int places);
    charge st (digits_of (widened d places))
  end

(** Comparing decimals, which gives them the same places only when they are about as large
    (Decimal.compare). So the digits made are no more than one of them holds. *)
let alike (x : Decimal.t) (y : Decimal.t) =
  let n = Float.max (size x.units) (size y.units) in
  2. *. product n n

let big_text st n = charge st (digits_of (size n))

(** Reading a number from [text]. *)
let read_digits st text = charge st (digits_of (power_of_ten (String.length text)))

(** {1 Whole values} *)

(** Charges for going through all of [v], as comparing it or writing it does, and gives what that
    came to. It charges as it goes: a value that holds one list many times can take far longer to go
    through than to make. *)
let rec weigh st (v : V.t) =
  let each xs = Array.fold_left (fun n x -> n +. weigh st x) 0. xs in
  let own =
    8.
    +. match v with List _ | Map _ -> 0. | Decimal d -> alike d d | v -> Float.of_int (extent v)
  in
  charge st own;
  match v with
  | List xs -> Pvec.fold_left (fun n x -> n +. weigh st x) own xs
  | Map m ->
      let n = ref own in
      Vmap.iter (fun k v -> n := !n +. weigh_key st ~size:m.size k +. weigh st v) m;
      !n
  | Con { args; _ } -> own +. each args
  | Record { fields; _ } -> own +. each fields
  | Tuple xs -> own +. each xs
  | Unit | Bool _ | Int _ | Wide _ | Sized _ | Float _ | Decimal _ | Big _ | Str _ | Bytes _
  | Duration _ | Instant _ | Range _ | Handle _ | Ref _ | Task _ | Monitor _ | Closure _ | Native _
  | Regex _ | Match _ | Pointer _ | Digits _ ->
      own

(* Finding [k]'s place in a map of [size] entries compares it with one key at each level. *)
and weigh_key st ~size k =
  let rec levels n = if n = 0 then 1 else 1 + levels (n / 2) in
  let once = weigh st k in
  let rest = once *. Float.of_int (levels size) in
  charge st rest;
  once +. rest

let go_through st v = if st.Rt.metered then ignore (weigh st v)

(** Finding, adding or removing [k] in [m]. *)
let key st (m : V.map) k = if st.Rt.metered then ignore (weigh_key st ~size:m.size k)

(** Comparing [a] with [b], only for whether they are the same with [equal]. *)
let compared st ~equal (a : V.t) (b : V.t) =
  if st.Rt.metered then
    match (a, b) with
    | (Str x | Bytes x), (Str y | Bytes y) ->
        let n = String.length x and m = String.length y in
        if not (equal && n <> m) then Rt.work st (Int.min n m)
    | List x, List y when equal && Pvec.length x <> Pvec.length y -> ()
    | Map x, Map y when equal && x.size <> y.size -> ()
    | Decimal x, Decimal y -> charge st (alike x y)
    | a, b ->
        go_through st a;
        go_through st b

(** [Compare.equal] and [Compare.compare], charged. *)
let equal st (a : V.t) (b : V.t) =
  match (a, b) with
  | Int x, Int y -> Int.equal x y
  | a, b ->
      compared st ~equal:true a b;
      Compare.equal a b

let compare st (a : V.t) (b : V.t) =
  match (a, b) with
  | Int x, Int y -> Int.compare x y
  | a, b ->
      compared st ~equal:false a b;
      Compare.compare a b
