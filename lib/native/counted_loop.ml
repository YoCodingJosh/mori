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
        when k = next && prim == Prim_table.appended && v = counter && List.mem xs carried
             && rep_of reps last = Int
             && (not (List.mem last params))
             && args = List.map (fun p -> if p = xs then out else p) carried ->
          Some (xs, counter, last)
      | _ -> None)
  | _ -> None
