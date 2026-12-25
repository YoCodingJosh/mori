(* Stopping code from outside, however long one step of it takes (D0144): an editor waits for the
   answer, so counting steps, as the compiler does, is not enough. *)

exception Interrupted

(** Runs [f], or gives [None] when it takes longer than [seconds]. The interpreter allocates as it
    runs, so the signal's handler gets its turn. *)
let within seconds f =
  let set_timer it_value = ignore (Unix.setitimer ITIMER_REAL { it_value; it_interval = 0. }) in
  (* The signal may come just as [f] ends, when there is nothing left to stop. *)
  let running = ref true in
  let stop _ = if !running then raise Interrupted in
  let previous = Sys.signal Sys.sigalrm (Signal_handle stop) in
  let restore () =
    set_timer 0.;
    Sys.set_signal Sys.sigalrm previous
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
