(* The persistent collections the interpreter's lists and maps are made of, against plain
   models: Pvec against an array, Ptree against a sorted association list, and Vmap against
   a list of entries in insertion order. Sizes reach past 32 * 32 elements, so vectors
   three levels deep and their tails are exercised. *)

open Mori_interp

(** {1 Vectors} *)

type vec_op = Push of int | Set of int * int | Rebuild

let vec_ops =
  QCheck.Gen.(
    list_size (int_range 0 3000)
      (oneof_weighted
         [
           (12, map (fun x -> Push x) nat_small);
           (4, map2 (fun i x -> Set (i, x)) nat nat_small);
           (1, return Rebuild);
         ]))

(* Runs [ops] on a vector and on an array, then checks that they agree. *)
let vec_agrees ops =
  let step (v, model) op =
    match op with
    | Push x -> (Pvec.push v x, Array.append model [| x |])
    | Set (i, x) when Array.length model > 0 ->
        let i = i mod Array.length model in
        let model = Array.copy model in
        model.(i) <- x;
        (Pvec.set v i x, model)
    | Set _ -> (v, model)
    | Rebuild -> (Pvec.of_array (Pvec.to_array v), model)
  in
  let v, model = List.fold_left step (Pvec.empty, [||]) ops in
  Pvec.length v = Array.length model
  && Pvec.to_array v = model
  && Array.for_all Fun.id (Array.mapi (fun i x -> Pvec.get v i = x) model)
  && Pvec.of_array model |> Pvec.to_array = model
  && Pvec.fold_left (fun n _ -> n + 1) 0 v = Array.length model

(* Changing a vector leaves the one it came from as it was. *)
let vec_persists ops =
  let v = List.fold_left (fun v x -> Pvec.push v x) Pvec.empty (List.init 1100 Fun.id) in
  let before = Pvec.to_array v in
  ignore
    (List.fold_left
       (fun w op ->
         match op with
         | Push x -> Pvec.push w x
         | Set (i, x) -> Pvec.set w (i mod Pvec.length w) x
         | Rebuild -> w)
       v ops);
  Pvec.to_array v = before

(* Include tail boundaries and a second level of branches, and check that a slice
   can itself be edited and extended without changing the original. *)
let slice_agrees (n, a, b) =
  let start = a mod (n + 1) in
  let size = b mod (n - start + 1) in
  let v = Pvec.init n Fun.id in
  let sub = Pvec.sub v start size in
  let model = Array.init size (fun i -> start + i) in
  let pushed = Pvec.push sub (-1) in
  let changed = Pvec.set pushed 0 (-2) in
  Pvec.to_array sub = model
  && Pvec.to_array pushed = Array.append model [| -1 |]
  && Pvec.get changed 0 = -2
  && Pvec.to_array v = Array.init n Fun.id

(** {1 Trees} *)

type tree_op = Add of int * int | Remove of int

let tree_ops =
  QCheck.Gen.(
    list_size (int_range 0 800)
      (oneof_weighted
         [
           (3, map2 (fun k v -> Add (k, v)) (int_bound 300) nat_small);
           (1, map (fun k -> Remove k) (int_bound 300));
         ]))

let rec balanced : (int, int) Ptree.t -> bool = function
  | Empty -> true
  | Node { l; r; h; _ } ->
      abs (Ptree.height l - Ptree.height r) <= 1
      && h = 1 + max (Ptree.height l) (Ptree.height r)
      && balanced l && balanced r

let tree_agrees ops =
  let step (t, model) = function
    | Add (k, v) -> (Ptree.add Int.compare k v t, (k, v) :: List.remove_assoc k model)
    | Remove k -> (Ptree.remove Int.compare k t, List.remove_assoc k model)
  in
  let t, model = List.fold_left step (Ptree.empty, []) ops in
  balanced t
  && Ptree.to_list t = List.sort compare model
  && List.for_all
       (fun k -> Ptree.find Int.compare k t = List.assoc_opt k model)
       (List.init 310 Fun.id)

(** {1 Ordered maps} *)

let map_agrees ops =
  let key k = Value.Int k and value v = Value.Int v in
  let step (m, model) = function
    | Add (k, v) ->
        let model =
          if List.mem_assoc k model then
            List.map (fun (k', v') -> if k' = k then (k, v) else (k', v')) model
          else model @ [ (k, v) ]
        in
        (Vmap.set m (key k) (value v), model)
    | Remove k -> (Vmap.remove m (key k), List.remove_assoc k model)
  in
  let m, model = List.fold_left step (Vmap.empty, []) ops in
  Vmap.length m = List.length model
  && Vmap.to_list m = List.map (fun (k, v) -> (key k, value v)) model
  && List.for_all
       (fun k -> Vmap.find m (key k) = Option.map value (List.assoc_opt k model))
       (List.init 310 Fun.id)
  && Pvec.length m.entries <= (2 * m.size) + 33

let%test_unit "persistent collections agree with their models" =
  List.iter QCheck.Test.check_exn
    [
      QCheck.Test.make ~count:300 ~name:"vectors" (QCheck.make vec_ops) vec_agrees;
      QCheck.Test.make ~count:100 ~name:"vectors persist" (QCheck.make vec_ops) vec_persists;
      QCheck.Test.make ~count:500 ~name:"vector slices"
        QCheck.(triple (int_bound 4096) nat nat)
        slice_agrees;
      QCheck.Test.make ~count:300 ~name:"trees" (QCheck.make tree_ops) tree_agrees;
      QCheck.Test.make ~count:300 ~name:"ordered maps" (QCheck.make tree_ops) map_agrees;
    ]
