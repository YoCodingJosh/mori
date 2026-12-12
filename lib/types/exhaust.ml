(* Exhaustiveness and redundancy, after Maranget's "Warnings for pattern matching" (2007).
   A pattern matrix has one row per arm and one column per value being matched. A pattern
   vector is useful against a matrix when some value matches it and no row; a match is
   exhaustive when the all-wildcard vector is not useful, and an arm is redundant when
   its pattern is not useful against the arms before it.

   The algorithm splits on the first column's constructors. When those constructors are
   all of the column type's constructors, it tries each; otherwise the values made by the
   others are covered only by the wildcard rows, so it continues with those. *)

open Mori_diag
module Def = Mori_resolve.Def

type ctor =
  | Variant of Def.t  (** a variant type's constructor *)
  | Only of Def.t  (** the one constructor of an opaque type, named by the type (D0023) *)
  | Tuple of int
  | Bool of bool
  | Lit of string  (** a literal of a type with too many values to list, such as [Int] *)

type pat = Wild | Ctor of ctor * pat list

type signature = Ty.t -> (ctor * Ty.t list) list option
(** Every constructor of a type, with its fields' types for the type's arguments; [None] when the
    values are too many to list. *)

let same a b =
  match (a, b) with
  | Variant x, Variant y | Only x, Only y -> x.id = y.id
  | Tuple n, Tuple m -> n = m
  | Bool x, Bool y -> x = y
  | Lit x, Lit y -> String.equal x y
  | (Variant _ | Only _ | Tuple _ | Bool _ | Lit _), _ -> false

let wilds n = List.init n (fun _ -> Wild)

let rec split n xs =
  if n = 0 then ([], xs)
  else
    match xs with
    | x :: rest ->
        let a, b = split (n - 1) rest in
        (x :: a, b)
    | [] -> Ice.fail "Exhaust.split: a witness is shorter than its constructor's arity"

(* The rows that match constructor [c] with [n] fields, its fields first. *)
let specialize c n rows =
  List.filter_map
    (function
      | Ctor (c', ps) :: rest -> if same c c' then Some (ps @ rest) else None
      | Wild :: rest -> Some (wilds n @ rest)
      | [] -> Ice.fail "Exhaust.specialize: a row is shorter than its columns")
    rows

(* The rows whose first pattern is a wildcard, without it. *)
let default rows =
  List.filter_map
    (function
      | Wild :: rest -> Some rest
      | Ctor _ :: _ -> None
      | [] -> Ice.fail "Exhaust.default: a row is shorter than its columns")
    rows

(* The distinct constructors heading the rows, in order of first use. *)
let heads rows =
  List.fold_left
    (fun acc row ->
      match row with
      | Ctor (c, _) :: _ when not (List.exists (same c) acc) -> acc @ [ c ]
      | Ctor _ :: _ | Wild :: _ | [] -> acc)
    [] rows

(* The column type's constructors, when the rows use every one of them. *)
let complete (sigma : signature) ty rows =
  match sigma ty with
  | Some all ->
      let used = heads rows in
      if List.for_all (fun (c, _) -> List.exists (same c) used) all then Some all else None
  | None -> None

(* The types of constructor [c]'s [n] fields in a column of type [ty]. *)
let fields (sigma : signature) ty c n =
  match Option.bind (sigma ty) (List.find_opt (fun (c', _) -> same c c')) with
  | Some (_, ts) when List.length ts = n -> ts
  | Some _ | None -> List.init n (fun _ -> Ty.Error)

(** Whether some value matches [q] and none of [rows]; [tys] are the columns' types. *)
let rec useful sigma tys rows q =
  match (tys, q) with
  | [], [] -> rows = []
  | ty :: tys', Ctor (c, ps) :: q' ->
      let n = List.length ps in
      useful sigma (fields sigma ty c n @ tys') (specialize c n rows) (ps @ q')
  | ty :: tys', Wild :: q' -> (
      match complete sigma ty rows with
      | Some all ->
          List.exists
            (fun (c, fs) ->
              let n = List.length fs in
              useful sigma (fs @ tys') (specialize c n rows) (wilds n @ q'))
            all
      | None -> useful sigma tys' (default rows) q')
  | [], _ :: _ | _ :: _, [] -> Ice.fail "Exhaust.useful: a vector and its types differ in length"

let limit = 8
let first n xs = List.filteri (fun i _ -> i < n) xs

(** Values that no row matches, as pattern vectors with a wildcard wherever any value is missing; at
    most [limit] of them, and none when [rows] cover every value. *)
let rec missing sigma tys rows =
  match tys with
  | [] -> if rows = [] then [ [] ] else []
  | ty :: tys' -> (
      match complete sigma ty rows with
      | Some all ->
          first limit
            (List.concat_map
               (fun (c, fs) ->
                 let n = List.length fs in
                 List.map
                   (fun w ->
                     let args, rest = split n w in
                     Ctor (c, args) :: rest)
                   (missing sigma (fs @ tys') (specialize c n rows)))
               all)
      | None -> (
          match missing sigma tys' (default rows) with
          | [] -> []
          | ws ->
              let used = heads rows in
              let absent =
                match (sigma ty, used) with
                | Some all, _ :: _ ->
                    List.filter_map
                      (fun (c, fs) ->
                        if List.exists (same c) used then None
                        else Some (Ctor (c, wilds (List.length fs))))
                      all
                | Some _, [] | None, _ -> [ Wild ]
              in
              first limit (List.concat_map (fun p -> List.map (fun w -> p :: w) ws) absent)))
