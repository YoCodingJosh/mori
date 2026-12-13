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
let int n = V.Int (Int64.of_int n)
let bool b = V.Bool b
