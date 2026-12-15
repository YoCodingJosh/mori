(* Seeded random numbers, for what must repeat from run to run: `forall`'s cases (D0039)
   and a simulated run's scheduling choices (D0048). SplitMix64 is written out, rather than
   taken from OCaml's Random, so the numbers stay the same whatever the OCaml version. *)

type t = { mutable state : int64 }

let make seed = { state = seed }

let next r =
  r.state <- Int64.add r.state 0x9E3779B97F4A7C15L;
  let z = r.state in
  let z = Int64.mul (Int64.logxor z (Int64.shift_right_logical z 30)) 0xBF58476D1CE4E5B9L in
  let z = Int64.mul (Int64.logxor z (Int64.shift_right_logical z 27)) 0x94D049BB133111EBL in
  Int64.logxor z (Int64.shift_right_logical z 31)

(** A number in [0, n). *)
let below r n = if n <= 0 then 0 else Int64.to_int (Int64.unsigned_rem (next r) (Int64.of_int n))

(** A number in [lo, hi]. *)
let between r lo hi = lo + below r (hi - lo + 1)

(** A seed that depends only on [name], by FNV-1a, so a test's numbers depend on nothing else. *)
let seed_of name =
  String.fold_left
    (fun h c -> Int64.mul (Int64.logxor h (Int64.of_int (Char.code c))) 0x100000001b3L)
    0xcbf29ce484222325L name
