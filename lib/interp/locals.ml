(* A call's new frame of locals, its arguments first. Array.make is a C call and storing
   into an existing array goes through the write barrier, while an array literal is
   allocated inline and filled as it is made; so frames up to eight slots, which are most,
   are literals. *)

module V = Value

let u = V.Unit

let make n : V.t array =
  match n with
  | 1 -> [| u |]
  | 2 -> [| u; u |]
  | 3 -> [| u; u; u |]
  | 4 -> [| u; u; u; u |]
  | 5 -> [| u; u; u; u; u |]
  | 6 -> [| u; u; u; u; u; u |]
  | 7 -> [| u; u; u; u; u; u; u |]
  | 8 -> [| u; u; u; u; u; u; u; u |]
  | n -> Array.make n u

(* [n] is at least the number of arguments, since the parameters have the first slots. *)

let with1 n a : V.t array =
  match n with
  | 1 -> [| a |]
  | 2 -> [| a; u |]
  | 3 -> [| a; u; u |]
  | 4 -> [| a; u; u; u |]
  | 5 -> [| a; u; u; u; u |]
  | 6 -> [| a; u; u; u; u; u |]
  | 7 -> [| a; u; u; u; u; u; u |]
  | 8 -> [| a; u; u; u; u; u; u; u |]
  | n ->
      let l = Array.make n u in
      l.(0) <- a;
      l

let with2 n a b : V.t array =
  match n with
  | 2 -> [| a; b |]
  | 3 -> [| a; b; u |]
  | 4 -> [| a; b; u; u |]
  | 5 -> [| a; b; u; u; u |]
  | 6 -> [| a; b; u; u; u; u |]
  | 7 -> [| a; b; u; u; u; u; u |]
  | 8 -> [| a; b; u; u; u; u; u; u |]
  | n ->
      let l = Array.make n u in
      l.(0) <- a;
      l.(1) <- b;
      l

let with3 n a b c : V.t array =
  match n with
  | 3 -> [| a; b; c |]
  | 4 -> [| a; b; c; u |]
  | 5 -> [| a; b; c; u; u |]
  | 6 -> [| a; b; c; u; u; u |]
  | 7 -> [| a; b; c; u; u; u; u |]
  | 8 -> [| a; b; c; u; u; u; u; u |]
  | n ->
      let l = Array.make n u in
      l.(0) <- a;
      l.(1) <- b;
      l.(2) <- c;
      l

(** A frame of [n] slots holding [args] first, however many there are. *)
let with_args n (args : V.t array) =
  match args with
  | [| a |] -> with1 n a
  | [| a; b |] -> with2 n a b
  | [| a; b; c |] -> with3 n a b c
  | args ->
      let l = make n in
      Array.blit args 0 l 0 (Array.length args);
      l
