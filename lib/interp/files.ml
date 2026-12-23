(* The files a program's `Fs` capability reaches: the system's, or for the playground, which
   gives a program none of the reader's, files in memory that last as long as the run (D0142).
   Paths are relative to where the program runs, and each operation raises [Sys_error] when it
   cannot be done. *)

type t = {
  make_dir : string -> unit;  (** makes the directory and those above it, unless they exist *)
  read : string -> string;
  write : string -> string -> unit;  (** [write path text] makes the file or replaces it *)
}

let system =
  let rec make_dir path =
    if path <> "" && path <> "." && path <> "/" && not (Sys.file_exists path) then begin
      make_dir (Filename.dirname path);
      Sys.mkdir path 0o755
    end
  in
  {
    make_dir;
    read = (fun path -> In_channel.with_open_bin path In_channel.input_all);
    write = (fun path text -> Out_channel.with_open_bin path (fun oc -> output_string oc text));
  }

type entry = Directory | File of string

(** An empty directory in memory, whose parent is itself. *)
let in_memory () =
  let entries = Hashtbl.create 8 in
  (* A path's names from the root down, without `.` and with each `..` taken. *)
  let names path =
    List.fold_left
      (fun above name ->
        match (name, above) with
        | ("" | "."), _ | "..", [] -> above
        | "..", _ :: rest -> rest
        | _ -> name :: above)
      [] (String.split_on_char '/' path)
  in
  (* Names are innermost first, so a path's tail is its parent. *)
  let find = function [] -> Some Directory | names -> Hashtbl.find_opt entries names in
  let fail path = raise (Sys_error (path ^ ": no such file or directory")) in
  let make_dir path =
    let rec make names =
      match (find names, names) with
      | Some Directory, _ -> ()
      | Some (File _), _ | None, [] -> fail path
      | None, _ :: parent ->
          make parent;
          Hashtbl.replace entries names Directory
    in
    make (names path)
  in
  let read path =
    match find (names path) with Some (File text) -> text | Some Directory | None -> fail path
  in
  let write path text =
    match (names path, find (names path)) with
    | _ :: parent, (Some (File _) | None) when find parent = Some Directory ->
        Hashtbl.replace entries (names path) (File text)
    | _ -> fail path
  in
  { make_dir; read; write }
