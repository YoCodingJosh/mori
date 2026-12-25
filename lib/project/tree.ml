(* A directory's files as one hash (D0149), which `mori.lock` keeps for each package it installed. A
   file that is added, removed, renamed or changed changes it, and so does a link. *)

let rec files dir prefix =
  let names = Sys.readdir dir in
  Array.sort String.compare names;
  List.concat_map
    (fun name ->
      let path = Filename.concat dir name and shown = prefix ^ name in
      match (Unix.lstat path).st_kind with
      | S_DIR -> files path (shown ^ "/")
      | S_REG -> [ (shown, In_channel.with_open_bin path In_channel.input_all) ]
      | S_LNK | S_CHR | S_BLK | S_FIFO | S_SOCK -> [ (shown ^ "@", "") ])
    (Array.to_list names)

(** The hash of what is in [dir], or [None] if it cannot be read. *)
let hash dir =
  match files dir "" with
  | exception (Sys_error _ | Unix.Unix_error _) -> None
  | files ->
      let part text = Printf.sprintf "%d:%s" (String.length text) text in
      let all = List.concat_map (fun (path, text) -> [ part path; part text ]) files in
      Some ("blake2b-256:" ^ Digest.BLAKE256.(to_hex (string (String.concat "" all))))
