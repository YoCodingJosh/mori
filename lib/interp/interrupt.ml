(* Stopping code from outside, however long one step of it takes (D0144): an editor waits for the
   answer, so counting steps, as the compiler does, is not enough. *)

exception Interrupted

type clock = Wall | Processor

(* A browser and Windows have no such timers. *)
let has_timers = match Sys.backend_type with Native | Bytecode -> not Sys.win32 | Other _ -> false

(** Runs [f], or gives [None] when it takes longer than [seconds] by [clock]. The interpreter
    allocates as it runs, so the signal's handler gets its turn. *)
let within ?(clock = Wall) seconds f =
  let timer, signal =
    match clock with
    | Wall -> (Unix.ITIMER_REAL, Sys.sigalrm)
    | Processor -> (Unix.ITIMER_PROF, Sys.sigprof)
  in
  let set_timer it_value = ignore (Unix.setitimer timer { it_value; it_interval = 0. }) in
  (* The signal may come just as [f] ends, when there is nothing left to stop. *)
  let running = ref true in
  let stop _ = if !running then raise Interrupted in
  let previous = Sys.signal signal (Signal_handle stop) in
  let restore () =
    set_timer 0.;
    Sys.set_signal signal previous
  in
  match
    (* A timer set to zero would never ring. *)
    set_timer (Float.max seconds 1e-6);
    let v = f () in
    running := false;
    v
  with
  | v ->
      restore ();
      Some v
  | exception Interrupted ->
      restore ();
      None
  | exception e ->
      restore ();
      raise e
