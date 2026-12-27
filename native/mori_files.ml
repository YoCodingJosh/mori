(* Opening a file and listing a directory under another without leaving it, which OCaml's Unix cannot
   do (D0164). *)

(** How to open a file: to read it, to replace or make it, or to add to its end or make it. The stub
    numbers these in this order. *)
type mode = Read | Write | Append

external open_beneath : string -> string -> mode -> Unix.file_descr = "mori_files_open_beneath"
(** [open_beneath root name mode] opens the file [name] under the directory [root]. A link is
    followed while it stays inside, and one that leads outside raises [EXDEV]. *)

(** What a name in a directory is, numbered as the runtime does (rt_beneath.h). *)
type kind = File | Directory | Symlink | Other

external list_beneath : string -> string -> (string * kind) array = "mori_files_list_beneath"
(** [list_beneath root name] is what the directory [name] under [root] holds, in the order of the
    names' bytes. *)
