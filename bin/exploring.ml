(* `mori test --explore 10m` (D0172): once every test has passed, the ones that called `simulate` take
   turns with new seeds until the time is up or one fails. A turn is what `mori test --seed` does, so
   the seed of a failure replays it. *)

open Mori_interp

let count n one = Printf.sprintf "%d %s%s" n one (if n = 1 then "" else "s")

(** Explores for [time] nanoseconds, and says whether nothing failed. *)
let run ~time (loaded : Test_runner.t list) =
  let tests =
    List.concat_map (fun (l : Test_runner.t) -> List.map (fun t -> (l, t)) l.simulating) loaded
  in
  let stop = Unix.gettimeofday () +. (Int64.to_float time /. 1e9) in
  let entropy = Entropy.system () in
  (* [turns] are the tests left in this round. *)
  let rec go runs = function
    | _ when Unix.gettimeofday () >= stop -> Ok runs
    | [] -> go runs tests
    | (l, t) :: turns -> (
        match Entropy.next entropy with
        | None -> Error "the system gave no random bytes"
        | Some seed ->
            let passed, made = Test_runner.replay l t seed in
            let runs = runs + made in
            if passed then go runs turns
            else Error (Printf.sprintf "a test failed after %s" (count runs "new run")))
  in
  match
    if tests = [] then Error "no test calls `simulate`, so there is nothing to explore"
    else go 0 tests
  with
  | Ok runs ->
      Printf.printf "explored %s of %s in %s\n%!" (count runs "new run")
        (count (List.length tests) "test")
        (Value.duration_text time);
      true
  | Error why ->
      Printf.printf "%s\n%!" why;
      false
