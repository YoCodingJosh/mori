(* Any value as code would write it, without a `Show` dictionary: what a failed assertion
   or property test prints (D0039). A record shows its fields positionally, because its
   value does not hold their names. *)

module V = Value

(** A string as Mori code writes it, quoted with escapes. *)
let quoted s =
  let b = Buffer.create (String.length s + 2) in
  Buffer.add_char b '"';
  String.iteri
    (fun i c ->
      match c with
      | '"' -> Buffer.add_string b "\\\""
      | '\\' -> Buffer.add_string b "\\\\"
      | '\n' -> Buffer.add_string b "\\n"
      | '\t' -> Buffer.add_string b "\\t"
      | '\r' -> Buffer.add_string b "\\r"
      | '#' when i + 1 < String.length s && s.[i + 1] = '{' -> Buffer.add_string b "\\#"
      | c when Char.code c < 0x20 || Char.code c = 0x7F -> Printf.bprintf b "\\u{%x}" (Char.code c)
      | c -> Buffer.add_char b c)
    s;
  Buffer.add_char b '"';
  Buffer.contents b

(** Bytes as a binary literal writes them: [<<1, 2>>], each byte a number (D0030). *)
let bytes_literal s =
  "<<"
  ^ String.concat ", " (List.init (String.length s) (fun i -> string_of_int (Char.code s.[i])))
  ^ ">>"

let rec value (v : V.t) =
  let list vs = String.concat ", " (List.map value vs) in
  match v with
  | Unit -> "()"
  | Bool b -> string_of_bool b
  | Int n -> Int.to_string n
  | Wide n -> Int64.to_string n
  | Sized (s, n) -> Num.sized_text s n
  | Float f -> Num.float_text f
  | Decimal d -> Decimal.to_string d ^ "d"
  | Big n -> Z.to_string n
  | Str s -> quoted s
  | Bytes s -> bytes_literal s
  | Duration ns -> Int64.to_string ns ^ "ns"
  | Instant ns -> Printf.sprintf "Instant(%Ld)" ns
  | Con { name; args = [||]; _ } -> name
  | Con { name; args; _ } -> name ^ "(" ^ list (Array.to_list (Compare.seen args)) ^ ")"
  | Digits text -> text
  | Record { type_name; fields; floats = _ } -> type_name ^ "(" ^ list (Array.to_list fields) ^ ")"
  | Tuple vs -> "(" ^ list (Array.to_list vs) ^ ")"
  | List vs -> "[" ^ list (Pvec.to_list vs) ^ "]"
  | Map m ->
      "%{"
      ^ String.concat ", " (List.map (fun (k, v) -> value k ^ ": " ^ value v) (Vmap.to_list m))
      ^ "}"
  | Range { start; stop; inclusive } ->
      Printf.sprintf "%Ld%s%Ld" start (if inclusive then "..=" else "..<") stop
  | Closure { name; _ } | Native { name; _ } -> "<fn " ^ name ^ ">"
  | Handle _ -> "<capability>"
  | Ref r -> V.ref_text r
  | Task _ -> "<task>"
  | Monitor m -> V.monitor_text m
  | Regex r -> r.Mori_core.Regex_prog.source
  | Match _ -> "<match>"
  | Pointer _ -> "<pointer>"
