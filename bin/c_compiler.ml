(* What `mori build` and `mori run` share in running the system's C compiler: `$CC`, or `cc`,
   with `$CFLAGS` after Mori's own flags, in a directory of its own. *)

let words s = String.split_on_char ' ' s |> List.filter (fun w -> w <> "")

let env_words name default =
  match Sys.getenv_opt name with Some v when words v <> [] -> words v | Some _ | None -> default

(** The C compiler's command, as words. *)
let cc () = env_words "CC" [ "cc" ]

(** [f] of a fresh directory for the C, removed once [f] returns. *)
let with_temp_dir f =
  let dir = Filename.temp_dir "mori-build" "" in
  Fun.protect
    ~finally:(fun () ->
      Array.iter (fun name -> Sys.remove (Filename.concat dir name)) (Sys.readdir dir);
      Sys.rmdir dir)
    (fun () -> f dir)

(* How many compilers run at once: each takes a core and tens of megabytes, and several builds
   may run beside each other, as the tests' do. *)
let max_jobs = 8

(** Runs each of [commands], shell command lines, several at once, and gives their exit statuses in
    order. *)
let run_all commands =
  let commands = Array.of_list commands in
  let statuses = Array.make (Array.length commands) 0 in
  let running = Hashtbl.create max_jobs in
  let start i =
    let pid =
      Unix.create_process "/bin/sh"
        [| "sh"; "-c"; commands.(i) |]
        Unix.stdin Unix.stdout Unix.stderr
    in
    Hashtbl.replace running pid i
  in
  let rec wait_one () =
    match Unix.wait () with
    | exception Unix.Unix_error (EINTR, _, _) -> wait_one ()
    | pid, status -> (
        match Hashtbl.find_opt running pid with
        | None -> wait_one ()
        | Some i ->
            Hashtbl.remove running pid;
            statuses.(i) <- (match status with WEXITED n -> n | WSIGNALED _ | WSTOPPED _ -> 255))
  in
  let jobs = max 1 (min max_jobs (Domain.recommended_domain_count ())) in
  Array.iteri
    (fun i _ ->
      if Hashtbl.length running >= jobs then wait_one ();
      start i)
    commands;
  while Hashtbl.length running > 0 do
    wait_one ()
  done;
  Array.to_list statuses

let write path text = Out_channel.with_open_bin path (fun oc -> Out_channel.output_string oc text)
