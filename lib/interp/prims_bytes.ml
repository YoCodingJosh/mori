(* Bytes, and the binary literals and patterns that build and take them apart (D0030). A
   spec names each segment's kind, as Lbinary writes it. An integer kind is `u` or `i`, its
   width in bits, and `be` or `le` past 8 bits; `bytes` takes the rest and `bytes(n)` takes
   [n]. *)

open Prim
module V = Value
open Mori_core.Binary_spec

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
          | `Equal text -> if integer text = raw v then go (i + 1) (pos + width) bound else None
          | `Bind -> go (i + 1) (pos + width) (v :: bound)
          | `Skip -> go (i + 1) (pos + width) bound)
  in
  go 0 0 []

(** {1 Methods} *)

let bytes = function V.Bytes s -> s | v -> V.wrong "Bytes" v

(* Eight clear high bits mean eight ASCII bytes, in either byte order. Check the last
   eight first, overlapping the previous word when needed, so there is no scalar tail.
   Leave all other inputs to the standard UTF-8 validator. *)
let valid_utf8 s =
  let last = String.length s - 8 in
  let ascii i = Int64.logand (String.get_int64_ne s i) 0x8080_8080_8080_8080L = 0L in
  let rec loop i = i >= last || (ascii i && loop (i + 8)) in
  (last >= 0 && ascii last && loop 0) || String.is_valid_utf_8 s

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
  let digits = "0123456789abcdef" in
  let out = Bytes.create (2 * String.length s) in
  String.iteri
    (fun i c ->
      let byte = Char.code c in
      Bytes.set out (2 * i) digits.[byte lsr 4];
      Bytes.set out ((2 * i) + 1) digits.[byte land 15])
    s;
  Bytes.unsafe_to_string out

(* The sized integer types. An [Int64] is an [Int] at run time. *)
let sized_types : (string * Mori_core.Ir.sized option) list =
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

(* The type [name]'s conversions from and to an [Int]. Making one crashes when the number does
   not fit, and so does converting back a [UInt64] past [Int.max], as overflow does. *)
let conversions (name, (s : Mori_core.Ir.sized option)) =
  [
    at (name ^ ".from(_:)") (fun at ->
        A1
          (fun v ->
            let n = raw v in
            match s with
            | None -> V.int64 n
            | Some U64 -> if n < 0L then Num.overflow at else V.Sized (U64, n)
            | Some s -> V.Sized (s, Num.check at s n)));
    at (name ^ ".to_int()") (fun at ->
        A1
          (fun v ->
            match (s, raw v) with Some U64, n when n < 0L -> Num.overflow at | _, n -> V.int64 n));
  ]

let to_float (name, (s : Mori_core.Ir.sized option)) =
  let unsigned n =
    if n >= 0L then Int64.to_float n else Int64.to_float (Int64.shift_right_logical n 1) *. 2.0
  in
  pure (name ^ ".to_float()")
    (A1 (fun v -> V.Float (if s = Some U64 then unsigned (raw v) else Int64.to_float (raw v))))

(* Arithmetic that wraps, and an integer's bits (D0129). *)
let bits (name, (s : Mori_core.Ir.sized option)) =
  let value n : V.t = match s with Some s -> Sized (s, Num.wrap s n) | None -> V.int64 n in
  let binary method_ op =
    pure (name ^ "." ^ method_ ^ "(_:)") (A2 (fun a b -> value (op (raw a) (raw b))))
  in
  let shift method_ op =
    at
      (name ^ "." ^ method_ ^ "(_:)")
      (fun at -> A2 (fun a count -> value (op at s (raw a) (V.to_int count))))
  in
  [
    binary "wrapping_add" Int64.add;
    binary "wrapping_sub" Int64.sub;
    binary "wrapping_mul" Int64.mul;
    binary "bit_and" Int64.logand;
    binary "bit_or" Int64.logor;
    binary "bit_xor" Int64.logxor;
    pure (name ^ ".bit_not()") (A1 (fun a -> value (Int64.lognot (raw a))));
    shift "shl" Num.shl;
    shift "shr" Num.shr;
  ]

let integers =
  List.concat_map (fun t -> to_float t :: conversions t) sized_types
  @ List.concat_map bits (("Int", None) :: sized_types)

(* The C integer types (D0054) are sized integers as wide as this platform's C types: an
   [int] is 32 bits, a [long] 32 bits on Windows and 64 elsewhere, and a [size_t] as wide as
   a pointer. [None] is 64 signed bits, which an [Int] holds, as an [Int64]'s do. *)
let c_integers : (string * Mori_core.Ir.sized option) list =
  let long, ulong =
    if Sys.win32 then (Some Mori_core.Ir.I32, Some Mori_core.Ir.U32)
    else (None, Some Mori_core.Ir.U64)
  in
  [
    ("CInt", Some I32);
    ("CUInt", Some U32);
    ("CLong", long);
    ("CULong", ulong);
    ("CSize", if Sys.word_size = 64 then Some U64 else Some U32);
  ]

(* [s] in memory C can read, followed by a zero byte. *)
let c_memory s : V.memory =
  let n = String.length s in
  let m = Bigarray.Array1.create Bigarray.char Bigarray.c_layout (n + 1) in
  String.iteri (fun i c -> Bigarray.Array1.unsafe_set m i c) s;
  Bigarray.Array1.unsafe_set m n '\000';
  m

let c_methods =
  List.concat_map conversions c_integers
  @ [
      (* A CFloat is a Float that a C `float` holds exactly (D0119). OCaml's conversion to single
         precision rounds to nearest, and past the range gives an infinity, as C's does. *)
      pure "CFloat.from(_:)"
        (A1
           (function
           | V.Float f -> V.Float (Int32.float_of_bits (Int32.bits_of_float f))
           | v -> V.wrong "a Float" v));
      pure "CFloat.to_float()" (A1 (fun v -> v));
    ]

let entries : entry list =
  integers @ c_methods
  @ [
      (* A pointer for C holds a copy of the bytes, which lives as long as the pointer, as a built
         program's does (D0104). It is outside OCaml's heap, so the collector never moves what C
         reads (D0122), and a zero byte follows, so a String's bytes are a C string (D0119). *)
      pure "Bytes.ptr()" (A1 (fun b -> V.Pointer (Memory (c_memory (bytes b)))));
      pure "Ptr.is_null()"
        (A1
           (function
           | V.Pointer (Address a) -> V.bool (a = 0L)
           | V.Pointer (Memory _) -> V.bool false
           | v -> V.wrong "a Ptr" v));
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
      rt_at "Bytes.zeroed(_:)" (fun rt at ->
          A1
            (fun n ->
              let n = allocation_count rt at ~limit:Sys.max_string_length ~bytes:1.0 (V.to_int n) in
              V.Bytes (String.make n '\000')));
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
             if valid_utf8 s then V.some (V.Str s) else V.none));
    ]
