(* Persistent balanced binary trees (AVL), keyed by an order passed to each operation.
   OCaml's own Map is a functor over its key, and a map's keys here are runtime values whose
   order lives in Compare, which needs the value type first; taking the order as an
   argument breaks that cycle. Every operation is O(log n) and copies only its path. *)

type ('k, 'v) t = Empty | Node of { l : ('k, 'v) t; k : 'k; v : 'v; r : ('k, 'v) t; h : int }

let empty = Empty
let height = function Empty -> 0 | Node n -> n.h
let node l k v r = Node { l; k; v; r; h = 1 + max (height l) (height r) }

(* Rebuilds a node whose subtrees' heights differ by at most 2, as an insertion or a
   removal leaves them, so that they differ by at most 1. *)
let balance l k v r =
  let hl = height l and hr = height r in
  if hl > hr + 1 then
    match l with
    | Node { l = ll; k = lk; v = lv; r = lr; _ } when height ll >= height lr ->
        node ll lk lv (node lr k v r)
    | Node { l = ll; k = lk; v = lv; r = Node lr; _ } ->
        node (node ll lk lv lr.l) lr.k lr.v (node lr.r k v r)
    | Node _ | Empty -> invalid_arg "Ptree.balance"
  else if hr > hl + 1 then
    match r with
    | Node { l = rl; k = rk; v = rv; r = rr; _ } when height rr >= height rl ->
        node (node l k v rl) rk rv rr
    | Node { l = Node rl; k = rk; v = rv; r = rr; _ } ->
        node (node l k v rl.l) rl.k rl.v (node rl.r rk rv rr)
    | Node _ | Empty -> invalid_arg "Ptree.balance"
  else node l k v r

let rec find cmp key = function
  | Empty -> None
  | Node n ->
      let c = cmp key n.k in
      if c = 0 then Some n.v else find cmp key (if c < 0 then n.l else n.r)

let rec add cmp key value = function
  | Empty -> node Empty key value Empty
  | Node n ->
      let c = cmp key n.k in
      if c = 0 then Node { n with k = key; v = value }
      else if c < 0 then balance (add cmp key value n.l) n.k n.v n.r
      else balance n.l n.k n.v (add cmp key value n.r)

(* The smallest binding, and the tree without it. *)
let rec take_min = function
  | Empty -> invalid_arg "Ptree.take_min"
  | Node { l = Empty; k; v; r; _ } -> ((k, v), r)
  | Node n ->
      let least, l = take_min n.l in
      (least, balance l n.k n.v n.r)

let rec remove cmp key = function
  | Empty -> Empty
  | Node n -> (
      let c = cmp key n.k in
      if c < 0 then balance (remove cmp key n.l) n.k n.v n.r
      else if c > 0 then balance n.l n.k n.v (remove cmp key n.r)
      else
        match (n.l, n.r) with
        | Empty, t | t, Empty -> t
        | l, r ->
            let (k, v), r = take_min r in
            balance l k v r)

(** The bindings in key order. *)
let to_list t =
  let rec go acc = function Empty -> acc | Node n -> go ((n.k, n.v) :: go acc n.r) n.l in
  go [] t
