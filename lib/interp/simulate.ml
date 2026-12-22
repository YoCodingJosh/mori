(* Simulation tests (D0048, D0083). `simulate(runs: n) { sim -> ... }` runs its block n
   times, each as the main process of a simulated run: a scheduler of its own that draws
   every choice from the run's seed and keeps time of its own (Sched). The seeds come from
   the test's name, so every `mori test` makes the same runs, and `mori test --seed S` makes
   only the run with seed S. A run that crashes fails the test, naming its seed, and its
   actors' crash reports, held back while it ran, go to standard error. *)

module V = Value

(* The seed of each run: drawn in turn from the test's name, or the one being replayed. *)
let seeds (rt : Rt.t) runs =
  match rt.st.replay with
  | Some seed -> [ seed ]
  | None ->
      let r = Splitmix.make (Splitmix.seed_of rt.st.test_name) in
      List.init runs (fun _ -> Splitmix.next r)

(* What a run's crash says after its own message: which run it was, and the command that
   replays it, with the file and arguments it was run with. *)
let replay_note (rt : Rt.t) ~run ~total seed =
  Printf.sprintf "in run %d of %d (seed %016Lx); `%s` replays it" run total seed (rt.st.rerun seed)

(* Runs [body] once, with [seed], and gives the crash that ended it, if one did. *)
let run_once (rt : Rt.t) body seed =
  let mode = Proc.Simulated { choices = Splitmix.make seed; now = 0L } in
  let sim = V.Record { type_name = "Sim"; fields = [| V.Handle Clock |]; floats = [] } in
  match Sched.run_main rt mode (fun () -> Rt.call rt body [| sim |]) with
  | Ok _, _ -> None
  | Error (V.Crash { message; at; inner }, _), s ->
      flush stdout;
      List.iter prerr_string (List.rev s.held);
      flush stderr;
      Some (message, at, inner)
  | Error (e, trace), _ -> Printexc.raise_with_backtrace e trace

(** Runs [body] under [runs] simulated runs, or the one `--seed` names, stopping at the first that
    crashes. *)
let run (rt : Rt.t) ~at runs body =
  if runs < 1 then V.crash at "`simulate` needs at least one run, not %d" runs;
  let seeds = seeds rt runs in
  let total = List.length seeds in
  List.iteri
    (fun i seed ->
      rt.st.runs <- rt.st.runs + 1;
      match run_once rt body seed with
      | None -> ()
      | Some (message, at, inner) ->
          let message = message ^ "\n" ^ replay_note rt ~run:(i + 1) ~total seed in
          raise (V.Crash { message; at; inner }))
    seeds;
  V.Unit

let entries : Prim.entry list =
  [
    Prim.rt_at "simulate(runs:_:)" (fun rt at ->
        A2 (fun runs body -> run rt ~at (Int64.to_int (V.to_int runs)) body));
    Prim.with_rt "Sim.settle()" (fun rt ->
        A1
          (fun _ ->
            Sched.settle rt;
            V.Unit));
  ]
