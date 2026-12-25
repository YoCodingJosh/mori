(* The project a file is in, and so where its imports start (D0147).

   The nearest `mori.toml` in the file's directory or above it marks a project, whose code is in
   `src/` beside it. Every file of a project reads its imports from there, wherever it is. A file in
   no project reads them from its own directory (D0037). *)

type t = { dir : string  (** absolute *) }

(** {1 Paths} *)

let segments path = List.filter (fun s -> s <> "" && s <> ".") (String.split_on_char '/' path)

(* An absolute path without `.` or `..`. *)
let absolute path =
  let path = if Filename.is_relative path then Filename.concat (Sys.getcwd ()) path else path in
  let up seen = function
    | ".." -> ( match seen with [] -> [] | _ :: rest -> rest)
    | s -> s :: seen
  in
  "/" ^ String.concat "/" (List.rev (List.fold_left up [] (segments path)))

(** The absolute path [path] as written from the absolute directory [from]. *)
let relative ~from path =
  let rec go here there =
    match (here, there) with
    | a :: here, b :: there when a = b -> go here there
    | _, _ -> List.map (fun _ -> "..") here @ there
  in
  match go (segments from) (segments path) with [] -> "." | steps -> String.concat "/" steps

(** [path] as written from the working directory. *)
let from_here path = relative ~from:(Sys.getcwd ()) path

let under dir name = if dir = "." then name else Filename.concat dir name

(** {1 Finding} *)

(** The project that the directory [dir] is in. *)
let around dir =
  let rec go dir =
    if Sys.file_exists (Filename.concat dir Manifest.file) then Some { dir }
    else
      let parent = Filename.dirname dir in
      if parent = dir then None else go parent
  in
  go (absolute dir)

let src t = Filename.concat t.dir "src"
let manifest_path t = Filename.concat t.dir Manifest.file

type place = {
  root : string;  (** the directory that imports are read from, relative if the file's path is *)
  name : string option;
      (** the module the file is in the project, such as [lib/bird]; [None] outside a project *)
}

(** Where the file at [path] is. *)
let place path =
  match around (Filename.dirname path) with
  | None -> { root = Filename.dirname path; name = None }
  | Some t ->
      let src = src t in
      let module_ = Filename.remove_extension (absolute path) in
      let inside = src ^ "/" in
      let name =
        if String.starts_with ~prefix:inside module_ then
          let n = String.length inside in
          String.sub module_ n (String.length module_ - n)
          (* No import can name it, so it is never taken for a module of `src/`. *)
        else "../" ^ Filename.basename module_
      in
      { root = (if Filename.is_relative path then from_here src else src); name = Some name }
