(* Maps as the prelude defines them: persistent, and kept in insertion order (V.map). A
   lookup or an update is O(log n). Removing an entry leaves a gap in the order, and once
   gaps outnumber entries the map is rebuilt without them, so a map never holds more than
   twice its entries. *)

module V = Value

let empty : V.map = { entries = Pvec.empty; index = Ptree.empty; size = 0 }
let length (m : V.map) = m.size
let find = Compare.find
let mem m k = Option.is_some (find m k)

(** [m] with [k] mapped to [v]: in [k]'s place if it has one, otherwise at the end. *)
let set (m : V.map) k v : V.map =
  match Ptree.find Compare.compare k m.index with
  | Some pos -> { m with entries = Pvec.set m.entries pos (Some (k, v)) }
  | None ->
      {
        entries = Pvec.push m.entries (Some (k, v));
        index = Ptree.add Compare.compare k (Pvec.length m.entries) m.index;
        size = m.size + 1;
      }

(** The entries in insertion order. *)
let to_list (m : V.map) = List.filter_map Fun.id (Pvec.to_list m.entries)

let of_list pairs = List.fold_left (fun m (k, v) -> set m k v) empty pairs

(** Whether removing an entry of [m] may rebuild it without its gaps, which takes as long as making
    it again. *)
let sparse (m : V.map) = Pvec.length m.entries > (2 * (m.size - 1)) + 32

let remove (m : V.map) k : V.map =
  match Ptree.find Compare.compare k m.index with
  | None -> m
  | Some pos ->
      let m : V.map =
        {
          entries = Pvec.set m.entries pos None;
          index = Ptree.remove Compare.compare k m.index;
          size = m.size - 1;
        }
      in
      if Pvec.length m.entries > (2 * m.size) + 32 then of_list (to_list m) else m

let iter f (m : V.map) = Pvec.iter (function Some (k, v) -> f k v | None -> ()) m.entries
let keys m = Array.of_list (List.map fst (to_list m))
let values m = Array.of_list (List.map snd (to_list m))
