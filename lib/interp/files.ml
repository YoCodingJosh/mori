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

type t = {
  make_dir : string -> unit;  (** makes the directory and those above it, unless they exist *)
  read : string -> string -> string;  (** [read dir name] gives the text of a file under [dir] *)
  write : string -> string -> string -> unit;
      (** [write dir name text] makes a file under [dir], or replaces it *)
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

(** The system's files. [open_beneath dir name ~writing] opens a file without leaving [dir], and
    raises [EXDEV] when a link leads outside. It takes C, which the interpreter does not hold, so
    the `mori` command gives it (D0164). *)
let system ~(open_beneath : string -> string -> writing:bool -> Unix.file_descr) =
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
    read =
      (fun dir name -> refusing (fun () -> using (open_beneath dir name ~writing:false) read_all));
    write =
      (fun dir name text ->
        refusing (fun () -> using (open_beneath dir name ~writing:true) (write_all text)));
  }

(** For a run whose code no capability reaches, such as compile-time code. *)
let none =
  let unreachable _ = Mori_diag.Ice.fail "Files.none: a run given no files used them" in
  { make_dir = unreachable; read = unreachable; write = unreachable }

type entry = Directory | File of string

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
  let find = function [] -> Some Directory | names -> Hashtbl.find_opt entries names in
  let missing () = raise (Refused Missing) in
  let is_directory () = raise (Refused (Because "is a directory")) in
  let make_dir path =
    let rec make names =
      match (find names, names) with
      | Some Directory, _ -> ()
      | Some (File _), _ -> raise (Refused (Because "not a directory"))
      | None, [] -> missing ()
      | None, _ :: parent ->
          make parent;
          Hashtbl.replace entries names Directory
    in
    make (names path)
  in
  let read dir name =
    let path = Filename.concat dir name in
    match find (names path) with
    | Some (File text) -> text
    | Some Directory -> is_directory ()
    | None -> missing ()
  in
  let write dir name text =
    let path = Filename.concat dir name in
    match (names path, find (names path)) with
    | _ :: parent, (Some (File _) | None) when find parent = Some Directory ->
        Hashtbl.replace entries (names path) (File text)
    | _, Some Directory -> is_directory ()
    | _ -> missing ()
  in
  { make_dir; read; write }
