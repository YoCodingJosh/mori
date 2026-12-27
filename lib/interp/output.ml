(* What a run writes to standard output and standard error, where a write may fail: the disk is
   full, or the stream is closed. A failed write does not stop the run, as it does not stop a built
   program. The end of the run reports it, once (D0176). *)

type t = {
  mutable failure : string option;  (** why the first write to standard output that failed did *)
}

let make () = { failure = None }

(* Once a write has failed the rest is dropped, so the output that arrives has no hole in it. *)
let write t f =
  if Option.is_none t.failure then try f () with Sys_error why -> t.failure <- Some why

(** Prints [text], which may wait in the buffer. *)
let print t text = write t (fun () -> print_string text)

(** Sends what has been printed so far. *)
let send t = write t (fun () -> flush stdout)

(** Writes [text] to standard error, after what was printed before. There is nowhere to report a
    failure of that. *)
let warn t text =
  send t;
  try
    prerr_string text;
    flush stderr
  with Sys_error _ -> ()

(** Ends a run that would exit with [code], and gives the code to exit with: 1 for a run that
    succeeded but whose output could not all be written, which is reported after [prefix]. *)
let finish t ~prefix code =
  send t;
  match t.failure with
  | None -> code
  | Some why ->
      warn t (Printf.sprintf "%s: cannot write to standard output: %s\n" prefix why);
      (* What is left in the buffer would fail once more as the process exits. *)
      close_out_noerr stdout;
      if code = 0 then 1 else code
