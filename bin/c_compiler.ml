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

let write path text = Out_channel.with_open_bin path (fun oc -> Out_channel.output_string oc text)
