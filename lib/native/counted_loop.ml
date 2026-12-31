open Nir

(* Lower.loop gives each counted loop a continuation. Its parameters
   carry the new state to the exit or to the next iteration. *)
let find label counter = function
  | Join
      {
        label = next;
        params;
        body;
        handler =
          Let
            ( at_end,
              Prim { prim; args = [ i; last ]; _ },
              If
                {
                  cond;
                  then_ = Jump { label = exit; _ };
                  else_ =
                    Let
                      ( succ,
                        Prim { prim = step; args = [ j ]; _ },
                        Jump { label = back; args = first :: carried } );
                } );
      }
    when prim.name = "==" && i = counter && cond = at_end && step == Prim_table.iter_succ
         && j = counter && succ = first && label = back && params = carried
         && not (List.mem last params) ->
      Some (next, params, last, exit, body)
  | _ -> None

(* Only an append of the counter, carrying everything else unchanged. In
   particular a loop with a scheduler tick must keep its ordinary steps. *)
let append reps label params handler =
  match params with
  | counter :: carried when rep_of reps counter = Int -> (
      match find label counter handler with
      | Some
          (next, _, last, _, Let (out, Prim { prim; args = [ xs; v ]; _ }, Jump { label = k; args }))
        when k = next
             && (prim == Prim_table.appended || prim == Prim_table.fill)
             && v = counter && List.mem xs carried
             && rep_of reps last = Int
             && (not (List.mem last params))
             && args = List.map (fun p -> if p = xs then out else p) carried ->
          Some (xs, counter, last)
      | _ -> None)
  | _ -> None

(* A straight-line loop ending in one integer-key assignment. The key must
   depend on the counter, but it need not be distinct on every iteration.
   Keep the ordinary body, including checked arithmetic and its exit. *)
let map_insert reps label params first handler =
  match (params, first) with
  | counter :: carried, Jump { label = start; args = lo :: initial }
    when start = label
         && rep_of reps counter = Int
         && rep_of reps lo = Int
         && List.length carried = List.length initial -> (
      match find label counter handler with
      | Some (next, _, last, _, body) when rep_of reps last = Int && not (List.mem last params) ->
          let rec scan varying = function
            | Let (out, Prim { prim; args = [ m; key; _ ]; _ }, Jump j)
              when prim.name = "Map.set" && j.label = next && List.mem m carried
                   && rep_of reps m = Boxed
                   && Vars.mem key.id varying
                   && j.args = List.map (fun p -> if p = m then out else p) carried ->
                let input = List.assoc m (List.combine carried initial) in
                if rep_of reps input = Boxed then Some (input, lo, last) else None
            | Let (_, Lit _, rest) -> scan varying rest
            | Let (x, Prim { args; _ }, rest) when rep_of reps x = Int ->
                let depends = List.exists (fun v -> Vars.mem v.id varying) args in
                scan (if depends then Vars.add x.id varying else varying) rest
            | _ -> None
          in
          scan (Vars.singleton counter.id) body
      | _ -> None)
  | _ -> None

(* A scatter of the counter to [xs[(i * stride) & mask]]. Bounds guards the
   list and the mask. Require a single write, with no other work, reads or
   scheduler ticks. The index can also be the unscaled counter masked directly. *)
let masked_store (p : Bounds.plan) params handler =
  let i = p.counter in
  let constant literals v a b =
    if a = v then List.assoc_opt b literals else if b = v then List.assoc_opt a literals else None
  in
  match (params, p.written, find p.label i handler) with
  | first :: carried, [ (xs, Values) ], Some (next, _, last, _, body)
    when first = i && last = p.last && not (List.mem last params) ->
      let rec scan literals index stride = function
        | Let (x, Lit (Int n), rest) -> scan ((x, n) :: literals) index stride rest
        | Let (x, Prim { prim; args = [ a; b ]; _ }, rest) when prim.name = "*" && index = i ->
            Option.bind (constant literals i a b) (fun n -> scan literals x n rest)
        | Let
            ( at,
              Prim { prim; args = [ a; b ]; _ },
              Let (out, Prim { prim = set; args = [ target; k; v ]; _ }, Jump j) )
          when prim.name = "Int.bit_and(_:)" && set.name = "List.set" && target = xs && at = k
               && v = i && Vars.mem out.id p.direct
               && (not (Vars.mem out.id p.checked))
               && j.label = next
               && j.args = List.map (fun x -> if x = xs then out else x) carried -> (
            match constant literals index a b with
            | Some mask when mask >= 0L -> Some (xs, stride, mask)
            | Some _ | None -> None)
        | _ -> None
      in
      scan [] i 1L body
  | _ -> None
