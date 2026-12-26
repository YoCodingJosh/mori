(* The files a program's `Fs` capability reaches: the system's, or for the playground, which
   gives a program none of the reader's, files in memory that last as long as the run (D0142).
   Paths are relative to where the program runs, and each operation raises [Refused] when it
   cannot be done. *)

(** Why the system would not do something. *)
type refusal = Missing  (** there is no such file or directory *) | Because of string

exception Refused of refusal

type t = {
  make_dir : string -> unit;  (** makes the directory and those above it, unless they exist *)
  read : string -> string;
  write : string -> string -> unit;  (** [write path text] makes the file or replaces it *)
}

(* Runs [f] again when a signal cut it short. *)
let rec unbroken f = try f () with Unix.Unix_error (EINTR, _, _) -> unbroken f

(* [f path]'s result, with the system's errors as [Refused]. *)
let refusing f path =
  try f path with
  | Unix.Unix_error (ENOENT, _, _) -> raise (Refused Missing)
  | Unix.Unix_error (e, _, _) -> raise (Refused (Because (System_error.reason e)))

(* Opens [path], gives [f] the descriptor, and closes it. A write's failure may show only as the
   file closes, so closing can fail too. *)
let with_file path flags f =
  let fd = unbroken (fun () -> Unix.openfile path (O_CLOEXEC :: flags) 0o666) in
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

let system =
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
    make_dir = refusing make_dir;
    read = refusing (fun path -> with_file path [ O_RDONLY ] read_all);
    write =
      (fun path text ->
        refusing (fun path -> with_file path [ O_WRONLY; O_CREAT; O_TRUNC ] (write_all text)) path);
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
  let read path =
    match find (names path) with
    | Some (File text) -> text
    | Some Directory -> is_directory ()
    | None -> missing ()
  in
  let write path text =
    match (names path, find (names path)) with
    | _ :: parent, (Some (File _) | None) when find parent = Some Directory ->
        Hashtbl.replace entries (names path) (File text)
    | _, Some Directory -> is_directory ()
    | _ -> missing ()
  in
  { make_dir; read; write }
