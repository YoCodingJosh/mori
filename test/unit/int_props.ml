(* An Int that fits in 63 bits is an OCaml [int] in the interpreter, and one that does not
   an [int64] (Value). Its arithmetic and comparisons must agree with plain 64-bit
   arithmetic, which Num checks, everywhere: so these draw values near 2^62, where the two
   kinds meet, and near 2^63, where an Int overflows, as well as anywhere. *)

open Mori_interp
module V = Value

let at = { Mori_diag.Span.file = -1; start = 0; stop = 0 }
let rt = Rt.create ~args:[] ()
let max63 = Int64.of_int max_int
let min63 = Int64.of_int min_int
let edges = [ 0L; 1L; 0x4000_0000L; max63; min63; Int64.max_int; Int64.min_int ]

let operand =
  QCheck.Gen.(
    oneof_weighted
      [
        ( 3,
          map2
            (fun edge d -> Int64.add edge (Int64.of_int d))
            (oneof_list (edges @ List.map Int64.neg edges))
            (int_range (-3) 3) );
        (1, int64);
        (1, map Int64.of_int (int_range (-1000) 1000));
      ])

let pairs =
  QCheck.make ~print:(fun (a, b) -> Printf.sprintf "%Ld, %Ld" a b) QCheck.Gen.(pair operand operand)

(* An Int is held as an [int] exactly when it fits one. *)
let canonical (v : V.t) =
  match v with
  | Int _ -> true
  | Wide n -> Int64.compare n min63 < 0 || Int64.compare n max63 > 0
  | v -> V.wrong "an Int" v

(* What an operation gives: its value, or [None] when it crashes. *)
let outcome f = match f () with v -> Some v | exception V.Crash _ -> None

let agrees op reference (a, b) =
  match (outcome (fun () -> op (V.int64 a) (V.int64 b)), outcome (fun () -> reference a b)) with
  | Some v, Some n -> canonical v && Int64.equal (V.to_int v) n
  | None, None -> true
  | Some _, None | None, Some _ -> false

let sign n = Int.compare n 0

let compares (a, b) =
  let x = V.int64 a and y = V.int64 b in
  sign (Compare.compare x y) = sign (Int64.compare a b)
  && Compare.equal x y = Int64.equal a b
  && Prims.less rt.st x y = (Int64.compare a b < 0)
  && Prims.less_equal rt.st x y = (Int64.compare a b <= 0)
  && Int64.equal (V.to_int x) a

let%test_unit "Int arithmetic agrees with 64-bit arithmetic at every width" =
  List.iter QCheck.Test.check_exn
    [
      QCheck.Test.make ~count:3000 ~name:"+" pairs (agrees (Prims.add rt at) (Num.add at));
      QCheck.Test.make ~count:3000 ~name:"-" pairs (agrees (Prims.sub rt at) (Num.sub at));
      QCheck.Test.make ~count:3000 ~name:"*" pairs (agrees (Prims.mul rt at) (Num.mul at));
      QCheck.Test.make ~count:3000 ~name:"/" pairs (agrees (Prims.arith rt at `Div) (Num.div at));
      QCheck.Test.make ~count:3000 ~name:"%" pairs (agrees (Prims.arith rt at `Rem) (Num.rem at));
      QCheck.Test.make ~count:3000 ~name:"neg" pairs
        (agrees (fun a _ -> Prims.neg at a) (fun a _ -> Num.neg at a));
      QCheck.Test.make ~count:3000 ~name:"comparisons" pairs compares;
    ]

(** {1 Bits (D0129)}

    What wraps, and the shifts, against whole numbers of any size: a type's value is what the result
    leaves over from two to the power of its width. *)

type kind = Mori_core.Ir.sized option

let kinds : kind list = [ None; Some I8; Some I16; Some I32; Some U8; Some U16; Some U32; Some U64 ]
let width : kind -> int = function None -> 64 | Some s -> Num.width s

let signed : kind -> bool = function
  | None | Some (I8 | I16 | I32) -> true
  | Some (U8 | U16 | U32 | U64) -> false

let wrap (s : kind) n = match s with None -> n | Some s -> Num.wrap s n
let whole s n = if signed s then Z.of_int64 n else Z.of_int64_unsigned n

let left_over s z =
  let all = Z.shift_left Z.one (width s) in
  let low = Z.erem z all in
  if signed s && Z.geq low (Z.shift_right all 1) then Z.sub low all else low

let wraps (a, b) =
  List.for_all
    (fun s ->
      let a = wrap s a and b = wrap s b in
      let same op on_bits =
        Z.equal (whole s (wrap s (on_bits a b))) (left_over s (op (whole s a) (whole s b)))
      in
      same Z.add Int64.add && same Z.sub Int64.sub && same Z.mul Int64.mul)
    kinds

let shifts (a, count) =
  List.for_all
    (fun s ->
      let a = wrap s a in
      let shift op reference =
        match outcome (fun () -> wrap s (op at s a count)) with
        | None -> Int64.compare count 0L < 0 || Int64.compare count (Int64.of_int (width s)) >= 0
        | Some n -> Z.equal (whole s n) (left_over s (reference (whole s a) (Int64.to_int count)))
      in
      shift Num.shl Z.shift_left && shift Num.shr Z.shift_right)
    kinds

let%test_unit "what wraps, and the shifts, agree with whole numbers at every width" =
  let shifted =
    QCheck.make
      ~print:(fun (a, n) -> Printf.sprintf "%Ld by %Ld" a n)
      QCheck.Gen.(pair operand (map Int64.of_int (int_range (-2) 66)))
  in
  List.iter QCheck.Test.check_exn
    [
      QCheck.Test.make ~count:3000 ~name:"wrapping" pairs wraps;
      QCheck.Test.make ~count:3000 ~name:"shifts" shifted shifts;
    ]

(* The checked operators: a result the type holds, or a crash when it holds none. *)
let checks (a, b) =
  List.for_all
    (fun (s : Mori_core.Ir.sized) ->
      let kind = Some s in
      let a = wrap kind a and b = wrap kind b in
      let fits z = Z.equal (left_over kind z) z in
      let same reference op =
        let expected =
          match reference (whole kind a) (whole kind b) with
          | z -> if fits z then Some z else None
          | exception Division_by_zero -> None
        in
        let given =
          match outcome (fun () -> op (V.Sized (s, a)) (V.Sized (s, b))) with
          | Some (V.Sized (_, n)) -> Some (whole kind n)
          | Some v -> V.wrong "a sized integer" v
          | None -> None
        in
        Option.equal Z.equal expected given
      in
      same Z.add (Prims.add rt at)
      && same Z.sub (Prims.sub rt at)
      && same Z.mul (Prims.mul rt at)
      && same Z.div (Prims.arith rt at `Div)
      && same Z.rem (Prims.arith rt at `Rem)
      && same (fun a _ -> Z.neg a) (fun a _ -> Prims.neg at a))
    [ I8; I16; I32; U8; U16; U32; U64 ]

let%test_unit "checked arithmetic agrees with whole numbers at every width" =
  QCheck.Test.check_exn (QCheck.Test.make ~count:3000 ~name:"checked" pairs checks)
