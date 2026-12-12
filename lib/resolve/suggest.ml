(* Did-you-mean: the known name closest to an unknown one, if any is close enough to be
   the likely intent. Distance is Damerau-Levenshtein (a swap of neighbours counts once),
   and the threshold grows with the name's length, so `x` suggests nothing but
   `recieve` suggests `receive`. *)

let distance a b =
  let la = String.length a and lb = String.length b in
  let d = Array.make_matrix (la + 1) (lb + 1) 0 in
  for i = 0 to la do
    d.(i).(0) <- i
  done;
  for j = 0 to lb do
    d.(0).(j) <- j
  done;
  for i = 1 to la do
    for j = 1 to lb do
      let cost = if a.[i - 1] = b.[j - 1] then 0 else 1 in
      d.(i).(j) <- min (min (d.(i - 1).(j) + 1) (d.(i).(j - 1) + 1)) (d.(i - 1).(j - 1) + cost);
      if i > 1 && j > 1 && a.[i - 1] = b.[j - 2] && a.[i - 2] = b.[j - 1] then
        d.(i).(j) <- min d.(i).(j) (d.(i - 2).(j - 2) + 1)
    done
  done;
  d.(la).(lb)

(** The candidate closest to [name], ties going to the first in sorted order, or [None] if none is
    within a third of the name's length, and at least one edit from a name of three or more
    characters. A name differing only in case is closest of all: [Http] suggests [http]. Names of
    one or two characters are too short for an edit to say anything, so [y] suggests nothing. *)
let closest name candidates =
  let n = String.length name in
  let limit = if n <= 2 then 0 else max 1 (n / 3) in
  let scored =
    List.sort_uniq compare candidates
    |> List.filter (fun c -> c <> name)
    |> List.map (fun c ->
        let d =
          if String.lowercase_ascii c = String.lowercase_ascii name then 0 else distance name c
        in
        (d, c))
    |> List.filter (fun (d, _) -> d <= limit)
    |> List.sort compare
  in
  match scored with (_, c) :: _ -> Some c | [] -> None
