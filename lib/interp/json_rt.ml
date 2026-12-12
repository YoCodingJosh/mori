(* std/json at run time (coverage.md, std/json). A document parses into `json.Value`,
   whose constructors are numbered as std/json declares them, and encodes compactly. A
   number without a fraction or exponent is an `Int` when it fits and a `Float` otherwise;
   object keys keep their order. A `json.Error` holds where in the value it went wrong, as
   field names, and what was wrong, and shows as `year: expected an integer, found a
   string`. *)

module V = Value

let null = V.Con { tag = 0; name = "Null"; args = [||] }
let con tag name v = V.Con { tag; name; args = [| v |] }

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

let rec of_yojson (j : Yojson.Safe.t) : V.t =
  match j with
  | `Null -> null
  | `Bool b -> con 1 "Bool" (V.Bool b)
  | `Int n -> con 2 "Int" (V.Int (Int64.of_int n))
  | `Intlit s -> (
      match Int64.of_string_opt s with
      | Some n -> con 2 "Int" (V.Int n)
      | None -> con 3 "Float" (V.Float (float_of_string s)))
  | `Float f -> con 3 "Float" (V.Float f)
  | `String s -> con 4 "String" (V.Str s)
  | `List items -> con 5 "Array" (V.List (Array.of_list (List.map of_yojson items)))
  | `Assoc fields ->
      con 6 "Object"
        (V.Map
           {
             keys = Array.of_list (List.map (fun (k, _) -> V.Str k) fields);
             values = Array.of_list (List.map (fun (_, v) -> of_yojson v) fields);
           })

(** [text] as a `json.Value`, or the error. *)
let parse text =
  match Yojson.Safe.from_string text with
  | j -> V.ok (of_yojson j)
  | exception Yojson.Json_error message -> V.err (error message)

(** A string as JSON writes it, as UTF-8 with the escapes JSON needs. *)
let quote s =
  let b = Buffer.create (String.length s + 2) in
  Buffer.add_char b '"';
  String.iter
    (fun c ->
      match c with
      | '"' -> Buffer.add_string b "\\\""
      | '\\' -> Buffer.add_string b "\\\\"
      | '\n' -> Buffer.add_string b "\\n"
      | '\t' -> Buffer.add_string b "\\t"
      | '\r' -> Buffer.add_string b "\\r"
      | '\b' -> Buffer.add_string b "\\b"
      | '\012' -> Buffer.add_string b "\\f"
      | c when Char.code c < 0x20 -> Printf.bprintf b "\\u%04x" (Char.code c)
      | c -> Buffer.add_char b c)
    s;
  Buffer.add_char b '"';
  Buffer.contents b

(** Compact JSON for a `json.Value`. A [Decimal] arrives as a [Raw] number with its places as
    written, which only conversions make. *)
let rec encode (b : Buffer.t) (v : V.t) =
  match v with
  | Con { tag = 0; _ } -> Buffer.add_string b "null"
  | Con { tag = 1; args = [| Bool x |]; _ } -> Buffer.add_string b (string_of_bool x)
  | Con { tag = 2; args = [| Int n |]; _ } -> Buffer.add_string b (Int64.to_string n)
  | Con { tag = 3; args = [| Float f |]; _ } -> Buffer.add_string b (Num.float_text f)
  | Con { tag = 3; args = [| Str raw |]; _ } -> Buffer.add_string b raw
  | Con { tag = 4; args = [| Str s |]; _ } -> Buffer.add_string b (quote s)
  | Con { tag = 5; args = [| List items |]; _ } ->
      Buffer.add_char b '[';
      Array.iteri
        (fun i item ->
          if i > 0 then Buffer.add_char b ',';
          encode b item)
        items;
      Buffer.add_char b ']'
  | Con { tag = 6; args = [| Map m |]; _ } ->
      Buffer.add_char b '{';
      Array.iteri
        (fun i k ->
          if i > 0 then Buffer.add_char b ',';
          Buffer.add_string b (quote (V.to_string k));
          Buffer.add_char b ':';
          encode b m.values.(i))
        m.keys;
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

let int_of = function
  | V.Con { tag = 2; args = [| n |]; _ } -> V.ok n
  | v -> expected "an integer" v

let float_of = function
  | V.Con { tag = 3; args = [| Float _ as f |]; _ } -> V.ok f
  | V.Con { tag = 2; args = [| Int n |]; _ } -> V.ok (V.Float (Int64.to_float n))
  | v -> expected "a number" v

let bool_of = function
  | V.Con { tag = 1; args = [| b |]; _ } -> V.ok b
  | v -> expected "a boolean" v

let string_of = function
  | V.Con { tag = 4; args = [| s |]; _ } -> V.ok s
  | v -> expected "a string" v
