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
               && v = i && Vars.mem out.id p.unchecked && j.label = next
               && j.args = List.map (fun x -> if x = xs then out else x) carried -> (
            match constant literals index a b with
            | Some mask when mask >= 0L -> Some (xs, stride, mask)
            | Some _ | None -> None)
        | _ -> None
      in
      scan [] i 1L body
  | _ -> None
