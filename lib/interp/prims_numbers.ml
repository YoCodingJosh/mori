(* Decimals (D0072) and BigInts: conversions, their methods, and their JSON forms. A
   `Decimal` is a JSON number with its places as written (coverage.md, std/json), and a
   `BigInt` one with all its digits. Each sized integer is a JSON integer. *)

open Prim
module V = Value

let decimal = function V.Decimal d -> d | v -> V.wrong "a Decimal" v
let raw_number = Json_rt.raw_number

let number_text = function
  | V.Con { tag = 2; args = [| (Int _ | Wide _) as n |]; _ } -> Some (Int64.to_string (V.to_int n))
  | V.Con { tag = 3; args = [| Float f |]; _ } -> Some (Num.float_text f)
  | V.Con { tag = 3; args = [| _; Digits raw |]; _ } -> Some raw
  | _ -> None

(* How far an exponent may move a [Decimal]'s point, so a short text such as [1e999999999]
   cannot ask for a billion digits (D0090). Floats reach about 10^308. *)
let max_shift = 1_000

(* A JSON number's text as a [Decimal], every digit kept. An exponent moves the point, so
   [1.5e2] is [150] and [1e-9] is [0.000000001]. A text that is not a finite number, which a
   [Float] in a `json.Value` can give, is [Error] with what was found; an exponent beyond
   [max_shift] is [Error] saying so. *)
let decimal_of_json text =
  let not_finite () = Error (Printf.sprintf "expected a finite number, found %s" text) in
  let beyond () =
    Error
      (Printf.sprintf "expected a Decimal, found a number whose exponent is outside -%d to %d"
         max_shift max_shift)
  in
  let exponent e =
    let digits = match e.[0] with '-' | '+' -> String.sub e 1 (String.length e - 1) | _ -> e in
    if digits = "" || not (String.for_all (fun c -> c >= '0' && c <= '9') digits) then None
    else
      (* Digits too many for an int are beyond any shift allowed. *)
      Some (Option.value (int_of_string_opt e) ~default:max_int)
  in
  match String.index_from_opt (String.lowercase_ascii text) 0 'e' with
  | None -> ( match Decimal.of_string text with Some d -> Ok d | None -> not_finite ())
  | Some i -> (
      let mantissa = String.sub text 0 i
      and e = String.sub text (i + 1) (String.length text - i - 1) in
      match (Decimal.of_string mantissa, if e = "" then None else exponent e) with
      | Some d, Some n when -max_shift <= n && n <= max_shift -> Ok (Decimal.shift d n)
      | Some _, Some _ -> beyond ()
      | Some _, None | None, (Some _ | None) -> not_finite ())

(* A JSON integer as the sized integer [s], called [name] in errors. The range is checked on
   the number as written: [Num.fits] takes any bit pattern for a [UInt64], whose values
   above [Int]'s range are negative [int64]s, so [-1] must not reach it. A [UInt64] above
   that range arrives as a raw number (Json_rt.of_raw). *)
let sized_of_json name (s : Mori_core.Ir.sized) j =
  let outside () = Json_rt.outside name in
  match (s, j) with
  | U64, V.Con { tag = 2; args = [| (Int _ | Wide _) as n |]; _ } when V.to_int n < 0L -> outside ()
  | _, V.Con { tag = 2; args = [| (Int _ | Wide _) as n |]; _ } when Num.fits s (V.to_int n) ->
      V.ok (V.Sized (s, V.to_int n))
  | _, V.Con { tag = 2; _ } -> outside ()
  | U64, V.Con { tag = 3; args = [| _; Digits raw |]; _ }
    when Json_rt.is_integer_text raw && not (String.starts_with ~prefix:"-" raw) -> (
      (* OCaml reads [0u] digits as an unsigned 64-bit number. *)
      match Int64.of_string_opt ("0u" ^ raw) with
      | Some n -> V.ok (V.Sized (U64, n))
      | None -> outside ())
  | _, V.Con { tag = 3; args = [| _; Digits raw |]; _ } when Json_rt.is_integer_text raw ->
      outside ()
  | _, j -> Json_rt.expected "an integer" j

(* An integer type's `JsonKey`: a member name is its JSON number's digits, read back as
   that number is, so a key out of the type's range fails as a value would (D0076). *)
let integer_key name to_json from_json =
  [
    pure (name ^ ".to_json_key") (A1 (fun n -> Json_rt.member_of_number (to_json n)));
    pure (name ^ ".from_json_key") (A1 (Json_rt.number_of_member from_json));
  ]

let sized_to_json = function
  | V.Sized (U64, n) when n < 0L -> raw_number (Printf.sprintf "%Lu" n)
  | V.Sized (_, n) -> Json_rt.con 2 "Int" (V.int64 n)
  | v -> V.wrong "a sized integer" v

let sized_json (name, (s : Mori_core.Ir.sized)) =
  [
    pure (name ^ ".to_json") (A1 sized_to_json);
    pure (name ^ ".from_json") (A1 (sized_of_json name s));
  ]
  @ integer_key name sized_to_json (sized_of_json name s)

let big_int_to_json (rt : Rt.t) = function
  | V.Big n ->
      Cost.big_text rt.st n;
      raw_number (Z.to_string n)
  | v -> V.wrong "a BigInt" v

let big_int_of_json (rt : Rt.t) j =
  match number_text j with
  | Some text when String.for_all (fun c -> (c >= '0' && c <= '9') || c = '-') text ->
      Cost.read_digits rt.st text;
      V.ok (V.Big (Z.of_string text))
  | Some _ | None -> Json_rt.expected "an integer" j

let float = function V.Float f -> f | v -> V.wrong "a Float" v

(* A tie goes to the even number, as C's `rint` has it: half of a tie is a quarter from the half of
   that one, and three from the other's. *)
let round_even x =
  if Float.abs (x -. Float.trunc x) = 0.5 then 2. *. Float.round (x /. 2.) else Float.round x

(* The functions of one Float (D0169). The runtime calls the same ones of the C library. *)
let on_float =
  List.map
    (fun (name, f) -> pure ("Float." ^ name ^ "()") (A1 (fun x -> V.Float (f (float x)))))
    [
      ("sqrt", Float.sqrt);
      ("floor", Float.floor);
      ("ceil", Float.ceil);
      ("round", round_even);
      ("abs", Float.abs);
      ("sin", Float.sin);
      ("cos", Float.cos);
      ("tan", Float.tan);
      ("exp", Float.exp);
      ("ln", Float.log);
      ("log2", Float.log2);
      ("log10", Float.log10);
    ]

(* The fraction dropped, of a number that fits. *)
let int_of_float at x =
  if x >= -0x1p63 && x < 0x1p63 then Int64.of_float x
  else V.crash at "%s does not fit in an Int" (Num.float_text x)

let entries : entry list =
  on_float
  @ List.concat_map sized_json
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
      pure "Float.atan2(_:)" (A2 (fun y x -> V.Float (Float.atan2 (float y) (float x))));
      at "Float.to_int()" (fun at -> A1 (fun x -> V.int64 (int_of_float at (float x))));
      pure "Int.to_decimal()" (A1 (fun n -> V.Decimal (Decimal.of_int (V.to_int n))));
      pure "Int.to_big_int()" (A1 (fun n -> V.Big (Z.of_int64 (V.to_int n))));
      pure "Int64.to_json" (A1 (fun n -> Json_rt.con 2 "Int" n));
      pure "Int64.from_json" (A1 (Json_rt.int_of "Int64"));
      with_rt "String.to_decimal()" (fun rt ->
          A1
            (fun s ->
              Cost.read_digits rt.st (V.to_string s);
              V.of_option
                (Option.map
                   (fun d -> V.Decimal d)
                   (Decimal.of_string (String.trim (V.to_string s))))));
      pure "Decimal.places()" (A1 (fun d -> int (decimal d).places));
      rt_at "Decimal.to_fixed(_:)" (fun rt at ->
          A2
            (fun d n ->
              (* Its digits, as a number and then as text (D0086). *)
              let places = fixed_places rt at ~bytes:2.0 n in
              Cost.decimal_text rt.st (decimal d) (Int.max places (decimal d).places);
              str (Decimal.to_string (Decimal.round (decimal d) places))));
      with_rt "List[Decimal].sum()" (fun rt ->
          A1
            (fun xs ->
              V.Decimal
                (Pvec.fold_left
                   (fun acc x ->
                     let x = decimal x in
                     Cost.decimal rt.st `Add acc x;
                     Decimal.add acc x)
                   (Decimal.of_int 0L) (V.to_vec xs))));
      with_rt "Decimal.to_json" (fun rt ->
          A1
            (fun d ->
              let d = decimal d in
              Cost.decimal_text rt.st d d.places;
              raw_number (Decimal.to_string d)));
      with_rt "Decimal.from_json" (fun rt ->
          A1
            (fun j ->
              match number_text j with
              | Some text -> (
                  Cost.read_digits rt.st text;
                  match decimal_of_json text with
                  | Ok d -> V.ok (V.Decimal d)
                  | Error message -> V.err (Json_rt.error message))
              | None -> Json_rt.expected "a number" j));
      with_rt "BigInt.to_json" (fun rt -> A1 (big_int_to_json rt));
      with_rt "BigInt.from_json" (fun rt -> A1 (big_int_of_json rt));
    ]
  @ integer_key "Int64" (fun n -> Json_rt.con 2 "Int" n) (Json_rt.int_of "Int64")
  @ [
      with_rt "BigInt.to_json_key" (fun rt ->
          A1 (fun n -> Json_rt.member_of_number (big_int_to_json rt n)));
      with_rt "BigInt.from_json_key" (fun rt -> A1 (Json_rt.number_of_member (big_int_of_json rt)));
    ]
