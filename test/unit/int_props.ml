(* An Int that fits in 63 bits is an OCaml [int] in the interpreter, and one that does not
   an [int64] (Value). Its arithmetic and comparisons must agree with plain 64-bit
   arithmetic, which Num checks, everywhere: so these draw values near 2^62, where the two
   kinds meet, and near 2^63, where an Int overflows, as well as anywhere. *)

open Mori_interp
module V = Value

let at = { Mori_diag.Span.file = -1; start = 0; stop = 0 }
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
  && Prims.less x y = (Int64.compare a b < 0)
  && Prims.less_equal x y = (Int64.compare a b <= 0)
  && Int64.equal (V.to_int x) a

let%test_unit "Int arithmetic agrees with 64-bit arithmetic at every width" =
  List.iter QCheck.Test.check_exn
    [
      QCheck.Test.make ~count:3000 ~name:"+" pairs (agrees (Prims.add at) (Num.add at));
      QCheck.Test.make ~count:3000 ~name:"-" pairs (agrees (Prims.sub at) (Num.sub at));
      QCheck.Test.make ~count:3000 ~name:"*" pairs (agrees (Prims.mul at) (Num.mul at));
      QCheck.Test.make ~count:3000 ~name:"/" pairs (agrees (Prims.arith at `Div) (Num.div at));
      QCheck.Test.make ~count:3000 ~name:"%" pairs (agrees (Prims.arith at `Rem) (Num.rem at));
      QCheck.Test.make ~count:3000 ~name:"neg" pairs
        (agrees (fun a _ -> Prims.neg at a) (fun a _ -> Num.neg at a));
      QCheck.Test.make ~count:3000 ~name:"comparisons" pairs compares;
    ]
