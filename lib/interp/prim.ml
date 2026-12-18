(* A primitive's code, by how many values it takes, so a call with few arguments makes no
   array. Each primitive is made from the run and the span of its call, so the crash it may
   cause points at the source. *)

module V = Value

type impl =
  | A0 of (unit -> V.t)
  | A1 of (V.t -> V.t)
  | A2 of (V.t -> V.t -> V.t)
  | A3 of (V.t -> V.t -> V.t -> V.t)
  | An of (V.t array -> V.t)

type entry = string * (Rt.t -> Mori_diag.Span.t -> impl)

let pure name impl : entry = (name, fun _ _ -> impl)
let with_rt name f : entry = (name, fun rt _ -> f rt)
let at name f : entry = (name, fun _ at -> f at)
let rt_at name f : entry = (name, fun rt at -> f rt at)
let call1 (rt : Rt.t) f x = Rt.call rt f [| x |]
let call2 (rt : Rt.t) f x y = Rt.call rt f [| x; y |]
let str s = V.Str s
let int n = V.Int n
let bool = V.bool

(* Clamp a slice count before narrowing Mori's 64-bit Int to an array or string index. *)
let clamp n (count : int64) =
  if count < 0L then 0 else if count > Int64.of_int n then n else Int64.to_int count

(* Check a requested allocation against the plugin budget and host limits in that
   order. A large positive Int can look negative after conversion to an OCaml int. *)
let allocation_count (rt : Rt.t) at ~limit ~bytes count =
  let n = Int64.max 0L count in
  Rt.reserve rt.st (bytes *. Int64.to_float n);
  if n > Int64.of_int limit then V.crash at "out of memory";
  Int64.to_int n

(* Match the native bound for the precision passed to printf and Decimal.round. *)
let fixed_places rt at ~bytes n =
  allocation_count rt at ~limit:(Int32.to_int Int32.max_int / 2) ~bytes (V.to_int n)
