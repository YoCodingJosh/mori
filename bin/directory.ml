(* Making and removing directories that `mori` itself keeps. *)

let rec make dir =
  if not (Sys.file_exists dir) then begin
    make (Filename.dirname dir);
    Sys.mkdir dir 0o755
  end

(** Removes [path] and what is in it, if it is there. A link is removed, not what it leads to. *)
let rec remove path =
  match (Unix.lstat path).st_kind with
  | exception Unix.Unix_error (ENOENT, _, _) -> ()
  | S_DIR ->
      Array.iter (fun name -> remove (Filename.concat path name)) (Sys.readdir path);
      Unix.rmdir path
  | S_REG | S_LNK | S_CHR | S_BLK | S_FIFO | S_SOCK -> Unix.unlink path
