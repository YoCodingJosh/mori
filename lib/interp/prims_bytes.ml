(* Bytes, and the binary literals and patterns that build and take them apart (D0030). A
   spec names each segment's kind, as Lbinary writes it. An integer kind is `u` or `i`, its
   width in bits, and `be` or `le` past 8 bits; `bytes` takes the rest and `bytes(n)` takes
   [n]. *)

open Prim
module V = Value

type int_kind = { signed : bool; bits : int; big_endian : bool }
type kind = Integer of int_kind | Rest | Count of int64 | Count_of of int

let int_kind text =
  let signed = text.[0] = 'i' in
  let digits, endian =
    match String.length text with
    | 2 -> (String.sub text 1 1, "be")
    | n -> (String.sub text 1 (n - 3), String.sub text (n - 2) 2)
  in
  { signed; bits = int_of_string digits; big_endian = endian = "be" }

let kind text =
  match String.index_opt text '(' with
  | None when text = "bytes" -> Rest
  | None -> Integer (int_kind text)
  | Some i -> (
      let inner = String.sub text (i + 1) (String.length text - i - 2) in
      match inner.[0] with
      | '@' -> Count_of (int_of_string (String.sub inner 1 (String.length inner - 1)))
      (* A length larger than any string cannot match. *)
      | _ -> Count (Option.value ~default:(-1L) (Int64.of_string_opt inner)))

(* The value an integer segment reads: its sized type, or an [Int] for 64 signed bits. *)
let sized_value k n : V.t =
  match (k.signed, k.bits) with
  | true, 8 -> Sized (I8, n)
  | true, 16 -> Sized (I16, n)
  | true, 32 -> Sized (I32, n)
  | false, 8 -> Sized (U8, n)
  | false, 16 -> Sized (U16, n)
  | false, 32 -> Sized (U32, n)
  | false, _ -> Sized (U64, n)
  | true, _ -> V.int64 n

(* An integer's 64 bits, whatever its type. *)
let raw (v : V.t) =
  match v with
  | Int _ | Wide _ -> V.to_int v
  | Sized (_, n) -> n
  | Big n -> if Z.sign n < 0 then Z.to_int64 n else Z.to_int64_unsigned n
  | v -> V.wrong "an integer" v

(** {1 Building} *)

(* Whether integer value [v] fits in [k]. A [UInt64] past [Int.max] fits only `u64`. *)
let fits k (v : V.t) =
  match v with
  | Sized (U64, n) when n < 0L -> (not k.signed) && k.bits = 64
  | Big n ->
      if k.signed then Z.numbits (if Z.sign n < 0 then Z.lognot n else n) < k.bits
      else Z.sign n >= 0 && Z.numbits n <= k.bits
  | Int _ | Wide _ | Sized _ ->
      let n = raw v in
      if k.bits = 64 then k.signed || n >= 0L
      else if k.signed then
        let half = Int64.shift_left 1L (k.bits - 1) in
        n >= Int64.neg half && n < half
      else n >= 0L && n < Int64.shift_left 1L k.bits
  | v -> V.wrong "an integer" v

let int_text (v : V.t) =
  match v with
  | Int n -> Int.to_string n
  | Wide n -> Int64.to_string n
  | Sized (s, n) -> Num.sized_text s n
  | Big n -> Z.to_string n
  | v -> V.wrong "an integer" v

let add_int b k n =
  let count = k.bits / 8 in
  for i = 0 to count - 1 do
    let shift = 8 * if k.big_endian then count - 1 - i else i in
    Buffer.add_char b
      (Char.unsafe_chr (Int64.to_int (Int64.logand (Int64.shift_right_logical n shift) 0xffL)))
  done

(* A spec's segment kinds, which Core writes joined by commas: none for [<<>>]. *)
let segments spec = if spec = "" then [] else String.split_on_char ',' spec

let build at spec values =
  let b = Buffer.create 16 in
  List.iteri
    (fun i text ->
      let v = values.(i) in
      match kind text with
      | Integer k ->
          if not (fits k v) then
            V.crash at "%s does not fit in %s %s segment" (int_text v)
              (if k.signed then "an" else "a")
              text;
          add_int b k (raw v)
      | Rest | Count _ | Count_of _ -> (
          match v with V.Bytes s -> Buffer.add_string b s | v -> V.wrong "Bytes" v))
    (segments spec);
  V.Bytes (Buffer.contents b)

(** {1 Matching} *)

let read_int s pos k =
  let count = k.bits / 8 in
  let n = ref 0L in
  for i = 0 to count - 1 do
    let byte = Int64.of_int (Char.code s.[pos + if k.big_endian then i else count - 1 - i]) in
    n := Int64.logor (Int64.shift_left !n 8) byte
  done;
  if k.signed && k.bits < 64 then
    let sign = Int64.shift_left 1L (k.bits - 1) in
    if Int64.logand !n sign <> 0L then Int64.sub !n (Int64.shift_left 1L k.bits) else !n
  else !n

(* [Some] of what the segments bind, if [s] holds exactly what [spec] lays out. *)
let match_ s spec =
  let segments = Array.of_list (segments spec) in
  let read = Array.make (Array.length segments) V.Unit in
  let len = String.length s in
  let split text =
    match String.index_from_opt text 1 '=' with
    | Some i -> (String.sub text 0 i, `Equal (String.sub text (i + 1) (String.length text - i - 1)))
    | None -> (
        let n = String.length text in
        let k = String.sub text 0 (n - 1) in
        match text.[n - 1] with '?' -> (k, `Bind) | _ -> (k, `Skip))
  in
  let rec go i pos bound =
    if i = Array.length segments then if pos = len then Some (List.rev bound) else None
    else
      let k, action = split segments.(i) in
      (* A UInt64 size above Int64.max_int has its sign bit set. Neither that nor
         a negative signed length can fit the remaining input. *)
      let take n =
        if n < 0L || n > Int64.of_int (len - pos) then None
        else
          let width = Int64.to_int n in
          Some (V.Bytes (String.sub s pos width), width)
      in
      let taken =
        match kind k with
        | Integer k ->
            let width = k.bits / 8 in
            if pos + width > len then None else Some (sized_value k (read_int s pos k), width)
        | Rest -> Some (V.Bytes (String.sub s pos (len - pos)), len - pos)
        | Count n -> take n
        | Count_of j -> take (raw read.(j))
      in
      match taken with
      | None -> None
      | Some (v, width) -> (
          read.(i) <- v;
          match action with
          | `Equal text ->
              (* The checker also permits decimal UInt64 patterns beyond Int64.max_int. *)
              let want =
                match Int64.of_string_opt text with
                | Some n -> n
                | None -> Int64.of_string ("0u" ^ text)
              in
              let got = raw v in
              if want = got then go (i + 1) (pos + width) bound else None
          | `Bind -> go (i + 1) (pos + width) (v :: bound)
          | `Skip -> go (i + 1) (pos + width) bound)
  in
  go 0 0 []

(** {1 Methods} *)

let bytes = function V.Bytes s -> s | v -> V.wrong "Bytes" v

let hex_digit c =
  match c with
  | '0' .. '9' -> Some (Char.code c - 48)
  | 'a' .. 'f' -> Some (Char.code c - 87)
  | 'A' .. 'F' -> Some (Char.code c - 55)
  | _ -> None

(* Two hex digits per byte, in either case, with optional whitespace between bytes. *)
let from_hex text =
  let b = Buffer.create (String.length text / 2) in
  let n = String.length text in
  let rec go i =
    if i = n then Some (Buffer.contents b)
    else
      match text.[i] with
      | ' ' | '\t' | '\n' | '\r' -> go (i + 1)
      | c -> (
          if i + 1 = n then None
          else
            match (hex_digit c, hex_digit text.[i + 1]) with
            | Some hi, Some lo ->
                Buffer.add_char b (Char.chr ((hi * 16) + lo));
                go (i + 2)
            | _ -> None)
  in
  go 0

let to_hex s =
  let b = Buffer.create (2 * String.length s) in
  String.iter (fun c -> Printf.bprintf b "%02x" (Char.code c)) s;
  Buffer.contents b

(* Each sized integer type's conversions. An [Int64] is an [Int] at run time; a [UInt64]
   past [Int.max] cannot become an [Int], and converting one crashes, as overflow does. *)
let sized_methods =
  let unsigned_float n =
    if n >= 0L then Int64.to_float n else Int64.to_float (Int64.shift_right_logical n 1) *. 2.0
  in
  List.concat_map
    (fun (name, (s : Mori_core.Ir.sized option)) ->
      [
        at (name ^ ".to_int()") (fun at ->
            A1
              (fun v ->
                match (s, raw v) with
                | Some U64, n when n < 0L -> Num.overflow at
                | _, n -> V.int64 n));
        pure (name ^ ".to_float()")
          (A1
             (fun v ->
               V.Float (if s = Some U64 then unsigned_float (raw v) else Int64.to_float (raw v))));
        pure (name ^ ".wrapping_add(_:)")
          (A2
             (fun a b ->
               let n = Int64.add (raw a) (raw b) in
               match s with Some s -> V.Sized (s, Num.wrap s n) | None -> V.int64 n));
      ])
    [
      ("Int8", Some I8);
      ("Int16", Some I16);
      ("Int32", Some I32);
      ("Int64", None);
      ("UInt8", Some U8);
      ("UInt16", Some U16);
      ("UInt32", Some U32);
      ("UInt64", Some U64);
    ]

let entries : entry list =
  sized_methods
  @ [
      at "Bytes.build" (fun at ->
          An
            (fun args -> build at (V.to_string args.(0)) (Array.sub args 1 (Array.length args - 1))));
      pure "Bytes.match"
        (A2
           (fun v spec ->
             match match_ (bytes v) (V.to_string spec) with
             | Some bound -> V.some (V.Tuple (Array.of_list bound))
             | None -> V.none));
      pure "Bytes.from_hex(_:)"
        (A1 (fun t -> V.of_option (Option.map (fun s -> V.Bytes s) (from_hex (V.to_string t)))));
      pure "Bytes.to_hex()" (A1 (fun b -> str (to_hex (bytes b))));
      (* Bytes show as the literal that builds them, as a derived `Show` writes a value (D0082). *)
      pure "Bytes.show" (A1 (fun b -> str (Debug_text.bytes_literal (bytes b))));
      pure "Bytes.debug" (A1 (fun b -> str (Debug_text.bytes_literal (bytes b))));
      pure "Bytes.length()" (A1 (fun b -> int (String.length (bytes b))));
      pure "Bytes.take(_:)"
        (A2
           (fun b n ->
             let s = bytes b in
             let n = clamp (String.length s) (V.to_int n) in
             if n = String.length s then b else V.Bytes (String.sub s 0 n)));
      pure "Bytes.to_list()"
        (A1
           (fun b ->
             V.list
               (Array.init
                  (String.length (bytes b))
                  (fun i -> V.Sized (U8, Int64.of_int (Char.code (bytes b).[i]))))));
      pure "String.to_utf8()" (A1 (fun s -> V.Bytes (V.to_string s)));
      pure "String.from_utf8(_:)"
        (A1
           (fun b ->
             let s = bytes b in
             if String.is_valid_utf_8 s then V.some (V.Str s) else V.none));
    ]
