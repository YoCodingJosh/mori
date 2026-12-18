(* Persistent vectors: the radix-balanced tries of Clojure's PersistentVector. A vector is a
   tree of 32-wide nodes holding every element but the last few, which sit in a separate
   tail. Reading or replacing an element walks log32(n) nodes, about four for a million
   elements, and copies only that path; appending usually copies just the tail. So a
   program that updates a list in a loop pays per update for the path, not for the list.

   Nodes hold as many children as they have, rather than 32 with gaps, so a node is never
   wider than it needs to be. *)

let bits = 5
let width = 1 lsl bits
let mask = width - 1

type 'a node = Leaf of 'a array | Branch of 'a node array

type 'a t = {
  size : int;
  shift : int;  (** how far the root's index digit is shifted: 5 for a root over leaves *)
  root : 'a node;  (** every element before the tail *)
  tail : 'a array;  (** the last 1 to 32 elements, or none when the vector is empty *)
}

let empty = { size = 0; shift = bits; root = Branch [||]; tail = [||] }
let[@inline] length v = v.size
let is_empty v = v.size = 0

(* The index of the tail's first element: the tree holds whole leaves only. *)
let[@inline] tail_offset size = if size < width then 0 else ((size - 1) lsr bits) lsl bits

(* The walks down the tree are top-level functions, not local ones: a local function that
   uses [i] would be a closure allocated at every read. *)
let rec leaf_below node i level =
  match node with
  | Branch children -> leaf_below children.((i lsr level) land mask) i (level - bits)
  | Leaf items -> items

let[@inline] leaf v i = if i >= tail_offset v.size then v.tail else leaf_below v.root i v.shift

let[@inline] get v i =
  if i < 0 || i >= v.size then invalid_arg "Pvec.get" else (leaf v i).(i land mask)

let rec set_below node i x level =
  match node with
  | Branch children ->
      let j = (i lsr level) land mask in
      let children = Array.copy children in
      children.(j) <- set_below children.(j) i x (level - bits);
      Branch children
  | Leaf items ->
      let items = Array.copy items in
      items.(i land mask) <- x;
      Leaf items

let set v i x =
  if i < 0 || i >= v.size then invalid_arg "Pvec.set"
  else
    let t = tail_offset v.size in
    if i >= t then begin
      let tail = Array.copy v.tail in
      tail.(i - t) <- x;
      { v with tail }
    end
    else { v with root = set_below v.root i x v.shift }

(* A chain of single-child branches from [level] down to [leaf]. *)
let rec path level leaf = if level = 0 then leaf else Branch [| path (level - bits) leaf |]

let snoc a x =
  let n = Array.length a in
  let b = Array.make (n + 1) x in
  Array.blit a 0 b 0 n;
  b

(* Puts a full tail into the tree, whose last element will be at index [last]. *)
let rec push_tail last level node leaf =
  match node with
  | Branch children ->
      let j = (last lsr level) land mask in
      if level = bits then Branch (snoc children leaf)
      else if j < Array.length children then begin
        let children = Array.copy children in
        children.(j) <- push_tail last (level - bits) children.(j) leaf;
        Branch children
      end
      else Branch (snoc children (path (level - bits) leaf))
  | Leaf _ -> invalid_arg "Pvec.push_tail: a leaf above the bottom"

let push v x =
  if Array.length v.tail < width then { v with size = v.size + 1; tail = snoc v.tail x }
  else
    let leaf = Leaf v.tail in
    let leaves_after = v.size lsr bits in
    let root, shift =
      if leaves_after > 1 lsl v.shift then (Branch [| v.root; path v.shift leaf |], v.shift + bits)
      else (push_tail (v.size - 1) v.shift v.root leaf, v.shift)
    in
    { size = v.size + 1; shift; root; tail = [| x |] }

(* Groups [nodes] into branches of up to 32. *)
let group nodes =
  let n = Array.length nodes in
  Array.init
    ((n + width - 1) / width)
    (fun g -> Branch (Array.sub nodes (g * width) (min width (n - (g * width)))))

(* Build each leaf in order, including the tail last. A range's map can call user
   code in [chunk], so the order is observable. *)
let of_chunks size chunk =
  if size = 0 then empty
  else
    let off = tail_offset size in
    let leaves = Array.init (off / width) (fun l -> Leaf (chunk (l * width) width)) in
    let tail = chunk off (size - off) in
    let rec build nodes shift =
      if Array.length nodes <= width then (Branch nodes, shift)
      else build (group nodes) (shift + bits)
    in
    let root, shift = build leaves bits in
    { size; shift; root; tail }

let of_array a = of_chunks (Array.length a) (Array.sub a)
let init size f = of_chunks size (fun pos n -> Array.init n (fun i -> f (pos + i)))

(* Read only the leaves the slice needs. Aligned whole leaves can be shared because
   updates always copy the path. An unaligned chunk spans at most two leaves. *)
let sub v start size =
  if start < 0 || size < 0 || start > v.size - size then invalid_arg "Pvec.sub";
  if size = v.size then v
  else
    of_chunks size (fun pos n ->
        let i = start + pos in
        let items = leaf v i and off = i land mask in
        if off = 0 && n = Array.length items then items
        else if off + n <= width then Array.sub items off n
        else begin
          let out = Array.make n items.(off) in
          let first = width - off in
          Array.blit items off out 0 first;
          Array.blit (leaf v (i + first)) 0 out first (n - first);
          out
        end)

let to_array v =
  if v.size = 0 then [||]
  else
    let out = Array.make v.size v.tail.(0) in
    let pos = ref 0 in
    let rec walk = function
      | Leaf items ->
          Array.blit items 0 out !pos (Array.length items);
          pos := !pos + Array.length items
      | Branch children -> Array.iter walk children
    in
    walk v.root;
    Array.blit v.tail 0 out !pos (Array.length v.tail);
    out

let of_list l = of_array (Array.of_list l)
let to_list v = Array.to_list (to_array v)

let iter f v =
  let rec walk = function
    | Leaf items -> Array.iter f items
    | Branch children -> Array.iter walk children
  in
  walk v.root;
  Array.iter f v.tail

(* The index of the first element [f] holds for. The searches walk the tree in place and stop
   at the first match, rather than copying every element out first (to_array). *)
let find_index f v =
  let before = ref 0 in
  let rec walk = function
    | Leaf items -> (
        match Array.find_index f items with
        | Some i -> Some (!before + i)
        | None ->
            before := !before + Array.length items;
            None)
    | Branch children -> Array.find_map walk children
  in
  match walk v.root with
  | Some _ as found -> found
  | None -> Option.map (fun i -> !before + i) (Array.find_index f v.tail)

let find_opt f v = Option.map (get v) (find_index f v)
let exists f v = Option.is_some (find_index f v)
let for_all f v = not (exists (fun x -> not (f x)) v)

let fold_left f init v =
  let acc = ref init in
  iter (fun x -> acc := f !acc x) v;
  !acc

let last v = if v.size = 0 then None else Some v.tail.(Array.length v.tail - 1)
