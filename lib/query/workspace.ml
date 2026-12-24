(* The programs that a question about every use of a name must ask.

   A file is a program when run and a module when imported. In a project, any file may import any
   module of it (D0147). Elsewhere the imports of a program are read from its own directory
   (D0037), so what may import a file is in the file's directory or in one above it. Checking takes
   a few milliseconds a program, so a program is only checked when its text says that it could
   matter. *)

module Pipeline = Mori_interp.Pipeline

type t = {
  read : string -> string option;  (** a file's text, as an editor has it if it is open *)
  check : path:string -> read:(string -> string option) -> string -> Pipeline.checked;
      (** checks a file, given its text, with its imports read by [read] *)
  near : string -> string list;  (** the files that may import the one at a path, and it *)
  everywhere : unit -> string list;  (** every file there is to ask about *)
}

(* A directory's file, named as the loader names an import from there. *)
let under dir name = if dir = "." then name else Filename.concat dir name
let is_mori name = Filename.check_suffix name ".mori" && not (String.starts_with ~prefix:"." name)

let list dir =
  try
    let names = Sys.readdir dir in
    Array.sort String.compare names;
    Array.to_list names
  with Sys_error _ -> []

let is_directory path = try Sys.is_directory path with Sys_error _ -> false

(* The files in [path]'s directory and those above it. *)
let above path =
  let rec go dir =
    let here = List.map (under dir) (List.filter is_mori (list dir)) in
    let parent = Filename.dirname dir in
    if parent = dir then here else here @ go parent
  in
  go (Filename.dirname path)

let is_link path =
  match Unix.lstat path with
  | { st_kind = S_LNK; _ } -> true
  | { st_kind = S_REG | S_DIR | S_CHR | S_BLK | S_FIFO | S_SOCK; _ } -> false
  | exception Unix.Unix_error _ -> false

(** The files under [dir], but for those in hidden directories and in what tools build or fetch. *)
let rec below dir =
  List.concat_map
    (fun name ->
      let path = under dir name in
      if String.starts_with ~prefix:"." name || List.mem name [ "_build"; "node_modules" ] then []
      else if is_directory path then if is_link path then [] else below path
      else if is_mori name then [ path ]
      else [])
    (list dir)

(** The files that may import the one at [path], and it: any of its project's (D0147). *)
let importers path =
  match Mori_project.Project.around (Filename.dirname path) with
  | Some project -> below project.dir
  | None -> above path

(** {1 Imports} *)

(* The project modules that [text] imports, from its lines that look like imports. One that only
   looks like one costs a check at most. *)
let imports text =
  let keyword = "import " in
  let n = String.length keyword in
  let path line =
    let line = String.trim line in
    if not (String.starts_with ~prefix:keyword line) then None
    else
      let rest = String.trim (String.sub line n (String.length line - n)) in
      let rec stop i =
        if
          i < String.length rest
          && (Mori_syntax.Chars.is_ident_char rest.[i] || rest.[i] = '/' || rest.[i] = '-')
        then stop (i + 1)
        else i
      in
      let path = String.sub rest 0 (stop 0) in
      if path = "" || String.starts_with ~prefix:"std/" path then None else Some path
  in
  List.filter_map path (String.split_on_char '\n' text)

(* The files a program is made of, itself first. *)
let files t entry =
  let root = (Mori_project.Project.place entry).root in
  let rec go seen = function
    | [] -> List.rev seen
    | path :: rest when List.mem_assoc path seen -> go seen rest
    | path :: rest -> (
        match t.read path with
        | None -> go seen rest
        | Some text ->
            let next = List.map (fun i -> under root (i ^ ".mori")) (imports text) in
            go ((path, text) :: seen) (next @ rest))
  in
  go [] [ entry ]

(* Whether [name] is written in [text] as a whole name. *)
let mentions name text =
  let n = String.length name in
  let edge i = i < 0 || i >= String.length text || not (Mori_syntax.Chars.is_ident_char text.[i]) in
  let rec from i =
    match String.index_from_opt text i name.[0] with
    | None -> false
    | Some i ->
        (i + n <= String.length text && String.sub text i n = name && edge (i - 1) && edge (i + n))
        || from (i + 1)
  in
  n > 0 && from 0

(* The fewest of [entries] whose programs hold every file, with those files. A file that a larger
   program imports is not one of its own: checked alone it might not find its imports. *)
let covering t ?about entries =
  let all =
    List.sort_uniq String.compare entries
    |> List.filter_map (fun entry ->
        match files t entry with
        | [] -> None
        | fs -> (
            match about with
            | Some path when not (List.mem_assoc path fs) -> None
            | Some _ | None -> Some (entry, fs)))
    |> List.stable_sort (fun (_, a) (_, b) -> Int.compare (List.length b) (List.length a))
  in
  let covered taken entry = List.exists (fun (_, fs) -> List.mem_assoc entry fs) taken in
  List.fold_left (fun taken (e, fs) -> if covered taken e then taken else (e, fs) :: taken) [] all
  |> List.rev

(** The fewest programs that hold every use of [name] in [entries]' files. With [about], only those
    that have the file there, and one at least if any has it. *)
let programs t ?about ~name entries =
  let tops = covering t ?about entries in
  let uses (_, fs) =
    List.exists (fun (path, text) -> Some path <> about && mentions name text) fs
  in
  match (List.filter uses tops, tops, about) with
  | [], top :: _, Some _ -> [ fst top ]
  | used, _, _ -> List.map fst used

(** Checks the program that starts at [entry]. *)
let check t entry = Option.map (fun text -> t.check ~path:entry ~read:t.read text) (t.read entry)

(** [t], reading each file once: for one question, during which nothing changes. *)
let remembering t =
  let texts = Hashtbl.create 16 in
  let read path =
    match Hashtbl.find_opt texts path with
    | Some text -> text
    | None ->
        let text = t.read path in
        Hashtbl.replace texts path text;
        text
  in
  { t with read }

(** The fewest programs that between them check every one of [entries], read by [read]. *)
let entry_points ~read entries =
  let t =
    remembering
      {
        read;
        check = (fun ~path ~read:_ _ -> Mori_diag.Ice.fail "Workspace: %s is not checked" path);
        near = (fun _ -> []);
        everywhere = (fun () -> []);
      }
  in
  List.sort String.compare (List.map fst (covering t entries))
