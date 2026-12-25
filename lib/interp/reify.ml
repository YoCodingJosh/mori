(* A value the comptime phase computed, written back as Core that builds it, so the program
   holds it as data (D0033, D0052). Functions, capabilities and the like have no such form:
   a comptime result cannot hold one. *)

module V = Value

exception Not_data of string
(** what the value holds that a program cannot store *)

let rec expr span (v : V.t) : Mori_core.Ir.expr =
  let mk e : Mori_core.Ir.expr = { e; span } in
  let lit l = mk (Lit l) in
  let prim name args = mk (Prim { prim = name; args }) in
  let all vs = List.map (expr span) (Array.to_list vs) in
  match v with
  | Unit -> lit Unit
  | Bool b -> lit (Bool b)
  | Int n -> lit (Int (Int64.of_int n))
  | Wide n -> lit (Int n)
  | Sized (s, n) -> lit (Sized (s, n))
  | Float f -> lit (Float f)
  | Decimal d -> lit (Decimal (Decimal.to_string d))
  | Big n -> lit (Big (Z.to_string n))
  | Str s -> lit (String s)
  | Duration ns -> lit (Duration ns)
  | Bytes s -> prim "Bytes.raw" [ lit (String s) ]
  | Con { args = [| Float _; Digits digits |]; _ } -> prim "json.number" [ lit (String digits) ]
  | Digits _ -> Mori_diag.Ice.fail "Reify.expr: a JSON number's digits outside its `Float`"
  | Con { tag; name; args } ->
      mk (Construct { con = { con_name = name; tag; type_name = "" }; args = all args })
  | Record { type_name; fields; floats } -> mk (Record { type_name; fields = all fields; floats })
  | Tuple vs -> mk (Tuple (all vs))
  | List vs -> prim "List.of" (all (Pvec.to_array vs))
  | Map m ->
      prim "Map.of" (List.concat_map (fun (k, v) -> [ expr span k; expr span v ]) (Vmap.to_list m))
  | Range { start; stop; inclusive } ->
      prim
        (if inclusive then "Range.inclusive" else "Range.exclusive")
        [ lit (Int start); lit (Int stop) ]
  | Regex r ->
      let source = r.Mori_core.Regex_prog.source in
      let slash = String.rindex source '/' in
      let pattern = String.sub source 1 (slash - 1) in
      let flags = String.sub source (slash + 1) (String.length source - slash - 1) in
      prim "Regex.compile" [ lit (String pattern); lit (String flags) ]
  | Instant _ -> raise (Not_data "an Instant")
  | Closure _ | Native _ -> raise (Not_data "a function")
  | Handle _ -> raise (Not_data "a capability")
  | Ref _ -> raise (Not_data "an actor")
  | Task _ -> raise (Not_data "a task")
  | Monitor _ -> raise (Not_data "a monitor")
  | Match _ -> raise (Not_data "a regex match")
  | Pointer _ -> raise (Not_data "a pointer")
