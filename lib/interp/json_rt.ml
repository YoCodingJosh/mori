(* std/json at run time (coverage.md, std/json). A document parses into `json.Value`,
   whose constructors are numbered as std/json declares them, and encodes compactly. A
   number without a fraction or exponent is an `Int` when it fits and a `Float` otherwise;
   object keys keep their order. A `json.Error` holds where in the value it went wrong, as
   field names, and what was wrong, and shows as `year: expected an integer, found a
   string`. *)

module V = Value

let null = V.Con { tag = 0; name = "Null"; args = [||] }
let con tag name v = V.Con { tag; name; args = [| v |] }

(* A number with the text it was written as, which a [Float] may not hold: a `Float` whose
   digits come after the nearest [Float]. A program matches and shows the [Float], as
   [json.parse] gives it, and only the conversions read the digits (D0153). *)
let raw_number text =
  V.Con { tag = 3; name = "Float"; args = [| V.Float (float_of_string text); V.Digits text |] }

(* Whether a raw number's text is a whole number, as [-12]. *)
let is_integer_text text =
  let digits =
    if String.starts_with ~prefix:"-" text then String.sub text 1 (String.length text - 1) else text
  in
  digits <> "" && String.for_all (fun c -> c >= '0' && c <= '9') digits

let error ?(path = "") message =
  V.Con { tag = 0; name = "json.Error"; args = [| V.Str path; V.Str message |] }

let error_text = function
  | V.Con { name = "json.Error"; args = [| Str ""; Str message |]; _ } -> message
  | V.Con { name = "json.Error"; args = [| Str path; Str message |]; _ } -> path ^ ": " ^ message
  | v -> V.wrong "a json.Error" v

(* An error from inside field [name], whose path gains the name in front. *)
let within name = function
  | V.Con { name = "json.Error"; args = [| Str path; message |]; _ } ->
      let path = if path = "" then name else name ^ "." ^ path in
      V.Con { tag = 0; name = "json.Error"; args = [| V.Str path; message |] }
  | v -> V.wrong "a json.Error" v

(* An escape can name half of a surrogate pair, which is no character. Yojson reads the second half
   alone as three bytes that are not UTF-8 (D0170). *)
exception Half of string

let whole s =
  if Utf8.valid s then s
  else
    let rec find i =
      let d = String.get_utf_8_uchar s i in
      if Uchar.utf_decode_is_valid d then find (i + Uchar.utf_decode_length d)
      else
        let low i = Char.code s.[i] land 0x3f in
        Printf.sprintf "\\u%04x" (0xd000 lor (low (i + 1) lsl 6) lor low (i + 2))
    in
    raise (Half (find 0))

let half escape = error (escape ^ " is half of a character, without its other half")

(* Insert fields in source order, replacing a repeated key in its original place. *)
let object_of convert fields =
  let add map (k, v) =
    let k = V.Str (whole k) in
    Vmap.set map k (convert v)
  in
  con 6 "Object" (V.Map (List.fold_left add Vmap.empty fields))

let rec of_yojson (j : Yojson.Safe.t) : V.t =
  match j with
  | `Null -> null
  | `Bool b -> con 1 "Bool" (V.Bool b)
  | `Int n -> con 2 "Int" (V.Int n)
  | `Intlit s -> (
      match Int64.of_string_opt s with
      | Some n -> con 2 "Int" (V.int64 n)
      | None -> con 3 "Float" (V.Float (float_of_string s)))
  | `Float f -> con 3 "Float" (V.Float f)
  | `String s -> con 4 "String" (V.Str (whole s))
  | `List items -> con 5 "Array" (V.of_list (List.map of_yojson items))
  | `Assoc fields -> object_of of_yojson fields

(** [text] as a `json.Value`, or the error. A message quotes a fixed number of bytes, which can end
    inside a character, so it is repaired. *)
let parse text =
  match of_yojson (Yojson.Safe.from_string text) with
  | j -> V.ok j
  | exception Half escape -> V.err (half escape)
  | exception Yojson.Json_error message -> V.err (error (Utf8.repaired message))

(* A string literal's text, without its quotes and with its escapes read. *)
let unquote literal =
  if String.contains literal '\\' then
    match Yojson.Safe.from_string literal with
    | `String s -> s
    | _ -> Mori_diag.Ice.fail "Json_rt.unquote: %s is not a string literal" literal
  else String.sub literal 1 (String.length literal - 2)

(* For [json.decode], which knows the type it converts to: a number that an [Int] or a
   [Float] would change is kept as a raw number, so a [Decimal], a [BigInt] or a [UInt64]
   gets every digit it was written with (coverage.md, std/json). *)
let rec of_raw (j : Yojson.Raw.t) : V.t =
  match j with
  | `Null -> null
  | `Bool b -> con 1 "Bool" (V.Bool b)
  | `Intlit s -> (
      match Int64.of_string_opt s with Some n -> con 2 "Int" (V.int64 n) | None -> raw_number s)
  | `Floatlit s -> raw_number s
  | `Stringlit s -> con 4 "String" (V.Str (whole (unquote s)))
  | `List items -> con 5 "Array" (V.of_list (List.map of_raw items))
  | `Assoc fields -> object_of of_raw fields

(** [text] parsed for conversion to a type, keeping each number's digits, or the error. A document
    the raw parser rejects gets the message [parse] gives, which names a bad escape where the raw
    parser names only the string. *)
let parse_exact text =
  match of_raw (Yojson.Raw.from_string text) with
  | v -> V.ok v
  | exception Half escape -> V.err (half escape)
  | exception Yojson.Json_error message -> (
      match parse text with
      | V.Con { tag = 1; _ } as failed -> failed
      | _ -> V.err (error (Utf8.repaired message)))

(** A string as JSON writes it, as UTF-8 with the escapes JSON needs. *)
let quote b s =
  Buffer.add_char b '"';
  let start = ref 0 in
  for i = 0 to String.length s - 1 do
    let c = s.[i] in
    if c = '"' || c = '\\' || Char.code c < 0x20 then begin
      Buffer.add_substring b s !start (i - !start);
      start := i + 1;
      match c with
      | '"' -> Buffer.add_string b "\\\""
      | '\\' -> Buffer.add_string b "\\\\"
      | '\n' -> Buffer.add_string b "\\n"
      | '\t' -> Buffer.add_string b "\\t"
      | '\r' -> Buffer.add_string b "\\r"
      | '\b' -> Buffer.add_string b "\\b"
      | '\012' -> Buffer.add_string b "\\f"
      | c -> Printf.bprintf b "\\u%04x" (Char.code c)
    end
  done;
  Buffer.add_substring b s !start (String.length s - !start);
  Buffer.add_char b '"'

(** Compact JSON for a `json.Value`. A [Decimal] arrives with its digits as written, which only
    conversions keep. *)
let rec encode (b : Buffer.t) (v : V.t) =
  match v with
  | Con { tag = 0; _ } -> Buffer.add_string b "null"
  | Con { tag = 1; args = [| Bool x |]; _ } -> Buffer.add_string b (string_of_bool x)
  | Con { tag = 2; args = [| Int n |]; _ } -> Buffer.add_string b (Int.to_string n)
  | Con { tag = 2; args = [| Wide n |]; _ } -> Buffer.add_string b (Int64.to_string n)
  | Con { tag = 3; args = [| Float f |]; _ } -> Buffer.add_string b (Num.float_text f)
  | Con { tag = 3; args = [| _; Digits raw |]; _ } -> Buffer.add_string b raw
  | Con { tag = 4; args = [| Str s |]; _ } -> quote b s
  | Con { tag = 5; args = [| List items |]; _ } ->
      Buffer.add_char b '[';
      let first = ref true in
      Pvec.iter
        (fun item ->
          if !first then first := false else Buffer.add_char b ',';
          encode b item)
        items;
      Buffer.add_char b ']'
  | Con { tag = 6; args = [| Map m |]; _ } ->
      Buffer.add_char b '{';
      let first = ref true in
      Vmap.iter
        (fun k v ->
          if !first then first := false else Buffer.add_char b ',';
          quote b (V.to_string k);
          Buffer.add_char b ':';
          encode b v)
        m;
      Buffer.add_char b '}'
  | v -> V.wrong "a json.Value" v

let to_text v =
  let b = Buffer.create 64 in
  encode b v;
  Buffer.contents b

(** {1 Conversions of the built-in types} *)

let kind = function
  | V.Con { tag = 0; _ } -> "null"
  | Con { tag = 1; _ } -> "a boolean"
  | Con { tag = 2; _ } -> "an integer"
  | Con { tag = 3; _ } -> "a number"
  | Con { tag = 4; _ } -> "a string"
  | Con { tag = 5; _ } -> "an array"
  | Con { tag = 6; _ } -> "an object"
  | v -> V.wrong "a json.Value" v

let expected what v = V.err (error (Printf.sprintf "expected %s, found %s" what (kind v)))

(** The member name for an integer key, from the key's JSON number: its digits (D0076). *)
let member_of_number = function
  | V.Con { tag = 2; args = [| n |]; _ } -> V.Str (Int64.to_string (V.to_int n))
  | V.Con { tag = 3; args = [| _; Digits raw |]; _ } when is_integer_text raw -> V.Str raw
  | v -> V.wrong "an integer's JSON form" v

(** An integer key from member name [name]: the JSON number its digits are, converted by
    [from_json], which checks the key type's range. *)
let number_of_member from_json name =
  let text = V.to_string name in
  if is_integer_text text then
    from_json
      (match Int64.of_string_opt text with
      | Some n -> con 2 "Int" (V.int64 n)
      | None -> raw_number text)
  else V.err (error "expected an integer as the member's name")

(* An integer too large for the type [name], which an [Int] could not hold either. *)
let outside name = V.err (error (Printf.sprintf "expected %s, found a number outside it" name))

(** An [Int] or an [Int64], called [name] in errors. *)
let int_of name = function
  | V.Con { tag = 2; args = [| n |]; _ } -> V.ok n
  | V.Con { tag = 3; args = [| _; Digits raw |]; _ } when is_integer_text raw -> outside name
  | v -> expected "an integer" v

let float_of = function
  | V.Con { tag = 3; args = [| Float _ as f |] | [| Float _ as f; Digits _ |]; _ } -> V.ok f
  | V.Con { tag = 2; args = [| (Int _ | Wide _) as n |]; _ } ->
      V.ok (V.Float (Int64.to_float (V.to_int n)))
  | v -> expected "a number" v

let bool_of = function
  | V.Con { tag = 1; args = [| b |]; _ } -> V.ok b
  | v -> expected "a boolean" v

let string_of = function
  | V.Con { tag = 4; args = [| s |]; _ } -> V.ok s
  | v -> expected "a string" v
