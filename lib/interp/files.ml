(* The files a program's `Fs` capability reaches: the system's, or for the playground, which
   gives a program none of the reader's, files in memory that last as long as the run (D0142).
   Paths are relative to where the program runs, and each operation raises [Refused] when it
   cannot be done. *)

(** Why the system would not do something. *)
type refusal =
  | Missing  (** there is no such file or directory *)
  | Beyond  (** a link leads outside the directory *)
  | Because of string

exception Refused of refusal

(** How a file is opened: to read it, to replace or make it, or to add to its end or make it. *)
type mode = Read | Write | Append

(** What a name in a directory is. A link is a link, wherever it leads. *)
type kind = File | Directory | Symlink | Other

type t = {
  make_dir : string -> unit;  (** makes the directory and those above it, unless they exist *)
  read : string -> string -> string;  (** [read dir name] gives the bytes of a file under [dir] *)
  write : string -> string -> string -> unit;
      (** [write dir name bytes] makes a file under [dir], or replaces it *)
  append : string -> string -> string -> unit;
      (** [append dir name bytes] adds to the end of a file under [dir], or makes it *)
  list : string -> string -> (string * kind) list;
      (** [list dir name] is what the directory [name] under [dir] holds, in the order of the names'
          bytes *)
}

(* Runs [f] again when a signal cut it short. *)
let rec unbroken f = try f () with Unix.Unix_error (EINTR, _, _) -> unbroken f

(* [f ()]'s result, with the system's errors as [Refused]. *)
let refusing f =
  try f () with
  | Unix.Unix_error (ENOENT, _, _) -> raise (Refused Missing)
  | Unix.Unix_error (EXDEV, _, _) -> raise (Refused Beyond)
  | Unix.Unix_error (e, _, _) -> raise (Refused (Because (System_error.reason e)))

(* Gives [f] the descriptor [fd], and closes it. A write's failure may show only as the file
   closes, so closing can fail too. *)
let using fd f =
  match f fd with
  | v ->
      Unix.close fd;
      v
  | exception e ->
      (try Unix.close fd with Unix.Unix_error _ -> ());
      raise e

let read_all fd =
  let text = Buffer.create 4096 and chunk = Bytes.create 65_536 in
  let rec go () =
    match unbroken (fun () -> Unix.read fd chunk 0 (Bytes.length chunk)) with
    | 0 -> Buffer.contents text
    | n ->
        Buffer.add_subbytes text chunk 0 n;
        go ()
  in
  go ()

let write_all text fd =
  let rec go off =
    if off < String.length text then
      go
        (off
        + unbroken (fun () -> Unix.single_write_substring fd text off (String.length text - off)))
  in
  go 0

(** The system's files. [open_beneath dir name mode] opens a file without leaving [dir], and
    [list_beneath dir name] lists a directory so. Both raise [EXDEV] when a link leads outside. They
    take C, which the interpreter does not hold, so the `mori` command gives them (D0164). *)
let system ~(open_beneath : string -> string -> mode -> Unix.file_descr) ~list_beneath =
  let put mode dir name text =
    refusing (fun () -> using (open_beneath dir name mode) (write_all text))
  in
  let rec make_dir path =
    if path <> "" && path <> "." && path <> "/" then
      if not (Sys.file_exists path) then begin
        make_dir (Filename.dirname path);
        Unix.mkdir path 0o755
      end
      else if not (Sys.is_directory path) then
        raise (Refused (Because (System_error.reason ENOTDIR)))
  in
  {
    make_dir = (fun path -> refusing (fun () -> make_dir path));
    read = (fun dir name -> refusing (fun () -> using (open_beneath dir name Read) read_all));
    write = put Write;
    append = put Append;
    list = (fun dir name -> refusing (fun () -> list_beneath dir name));
  }

(** For a run whose code no capability reaches, such as compile-time code. *)
let none =
  let unreachable _ = Mori_diag.Ice.fail "Files.none: a run given no files used them" in
  {
    make_dir = unreachable;
    read = unreachable;
    write = unreachable;
    append = unreachable;
    list = unreachable;
  }

type entry = Folder | Text of string

(** An empty directory in memory, whose parent is itself. It has no links. *)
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
  let find = function [] -> Some Folder | names -> Hashtbl.find_opt entries names in
  let missing () = raise (Refused Missing) in
  let is_directory () = raise (Refused (Because "is a directory")) in
  let not_directory () = raise (Refused (Because "not a directory")) in
  let make_dir path =
    let rec make names =
      match (find names, names) with
      | Some Folder, _ -> ()
      | Some (Text _), _ -> not_directory ()
      | None, [] -> missing ()
      | None, _ :: parent ->
          make parent;
          Hashtbl.replace entries names Folder
    in
    make (names path)
  in
  let read dir name =
    let path = Filename.concat dir name in
    match find (names path) with
    | Some (Text text) -> text
    | Some Folder -> is_directory ()
    | None -> missing ()
  in
  let write dir name text =
    let path = Filename.concat dir name in
    match (names path, find (names path)) with
    | _ :: parent, (Some (Text _) | None) when find parent = Some Folder ->
        Hashtbl.replace entries (names path) (Text text)
    | _, Some Folder -> is_directory ()
    | _ -> missing ()
  in
  let append dir name text =
    let before =
      match find (names (Filename.concat dir name)) with
      | Some (Text before) -> before
      | Some Folder | None -> ""
    in
    write dir name (before ^ text)
  in
  let list dir name =
    let within = names (Filename.concat dir name) in
    match find within with
    | None -> missing ()
    | Some (Text _) -> not_directory ()
    | Some Folder ->
        Hashtbl.fold
          (fun path entry found ->
            match path with
            | name :: parent when parent = within ->
                (name, match entry with Folder -> Directory | Text _ -> File) :: found
            | _ :: _ | [] -> found)
          entries []
        |> List.sort compare
  in
  { make_dir; read; write; append; list }
