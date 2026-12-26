(* Opening a file under a directory without leaving it, which OCaml's Unix cannot do (D0164). *)

external open_beneath : string -> string -> writing:bool -> Unix.file_descr
  = "mori_files_open_beneath"
(** [open_beneath root name ~writing] opens the file [name] under the directory [root], to read, or
    to replace or make when [writing]. A link is followed while it stays inside, and one that leads
    outside raises [EXDEV]. *)
