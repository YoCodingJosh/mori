(* Decimals (D0072) and BigInts: conversions, their methods, and their JSON forms. A
   `Decimal` is a JSON number with its places as written (coverage.md, std/json), and a
   `BigInt` one with all its digits. Each sized integer is a JSON integer. *)

open Prim
module V = Value

let decimal = function V.Decimal d -> d | v -> V.wrong "a Decimal" v

(* A JSON number written out as the text it holds. *)
let raw_number text = Json_rt.con 3 "Float" (V.Str text)

let number_text = function
  | V.Con { tag = 2; args = [| (Int _ | Wide _) as n |]; _ } -> Some (Int64.to_string (V.to_int n))
  | V.Con { tag = 3; args = [| Float f |]; _ } -> Some (Num.float_text f)
  | V.Con { tag = 3; args = [| Str raw |]; _ } -> Some raw
  | _ -> None

let sized_json (name, (s : Mori_core.Ir.sized)) =
  [
    pure (name ^ ".to_json")
      (A1
         (function
         | V.Sized (U64, n) when n < 0L -> raw_number (Printf.sprintf "%Lu" n)
         | V.Sized (_, n) -> Json_rt.con 2 "Int" (V.int64 n)
         | v -> V.wrong "a sized integer" v));
    pure (name ^ ".from_json")
      (A1
         (fun j ->
           match j with
           | V.Con { tag = 2; args = [| (Int _ | Wide _) as n |]; _ } when Num.fits s (V.to_int n)
             ->
               V.ok (V.Sized (s, V.to_int n))
           | V.Con { tag = 2; _ } ->
               V.err (Json_rt.error (Printf.sprintf "expected %s, found a number outside it" name))
           | j -> Json_rt.expected "an integer" j));
  ]

let entries : entry list =
  List.concat_map sized_json
    [
      ("Int8", I8);
      ("Int16", I16);
      ("Int32", I32);
      ("UInt8", U8);
      ("UInt16", U16);
      ("UInt32", U32);
      ("UInt64", U64);
    ]
  @ [
      pure "Int.to_decimal()" (A1 (fun n -> V.Decimal (Decimal.of_int (V.to_int n))));
      pure "Int.to_big_int()" (A1 (fun n -> V.Big (Z.of_int64 (V.to_int n))));
      pure "Int64.to_json" (A1 (fun n -> Json_rt.con 2 "Int" n));
      pure "Int64.from_json" (A1 Json_rt.int_of);
      pure "String.to_decimal()"
        (A1
           (fun s ->
             V.of_option
               (Option.map (fun d -> V.Decimal d) (Decimal.of_string (String.trim (V.to_string s))))));
      pure "Decimal.places()" (A1 (fun d -> int (decimal d).places));
      pure "Decimal.to_fixed(_:)"
        (A2
           (fun d n ->
             str (Decimal.to_string (Decimal.round (decimal d) (max 0 (Int64.to_int (V.to_int n)))))));
      pure "List[Decimal].sum()"
        (A1
           (fun xs ->
             V.Decimal
               (Array.fold_left
                  (fun acc x -> Decimal.add acc (decimal x))
                  (Decimal.of_int 0L) (V.to_list xs))));
      pure "Decimal.to_json" (A1 (fun d -> raw_number (Decimal.to_string (decimal d))));
      pure "Decimal.from_json"
        (A1
           (fun j ->
             match Option.bind (number_text j) Decimal.of_string with
             | Some d -> V.ok (V.Decimal d)
             | None -> Json_rt.expected "a number" j));
      pure "BigInt.to_json"
        (A1 (function V.Big n -> raw_number (Z.to_string n) | v -> V.wrong "a BigInt" v));
      pure "BigInt.from_json"
        (A1
           (fun j ->
             match number_text j with
             | Some text when String.for_all (fun c -> (c >= '0' && c <= '9') || c = '-') text ->
                 V.ok (V.Big (Z.of_string text))
             | Some _ | None -> Json_rt.expected "an integer" j));
    ]
