(* The documents an editor has open, and what checking each found.

   Checking a program takes a few milliseconds, so every edit checks the whole of it again, and
   nothing is kept from one check to the next (D0144). *)

open Mori_diag
module Pipeline = Mori_interp.Pipeline
module Project = Mori_project.Project

type manifest = { source : Source.t; mistakes : Diagnostic.t list }

type checked = {
  program : Pipeline.checked option;  (** [None] for a `mori.toml` *)
  manifest : manifest option;
      (** the document itself when it is a `mori.toml`, or else the one that its project has saved
      *)
  reads : string list;  (** the paths its imports looked for, whether or not a file was there *)
}

type document = {
  uri : string;
  path : string option;  (** [None] for a document in no file *)
  version : int option;
  text : string;
  mutable checked : checked option;  (** [None] when it changed since it was last checked *)
}

type t = {
  open_ : (string, document) Hashtbl.t;  (** by URI *)
  is_std : string -> bool;  (** whether a path is a copy of the standard library's source *)
  log : string -> unit;
}

let create ~is_std ~log = { open_ = Hashtbl.create 8; is_std; log }
let find t uri = Hashtbl.find_opt t.open_ uri

(** The open documents, in a steady order. *)
let all t =
  Hashtbl.fold (fun _ d acc -> d :: acc) t.open_ []
  |> List.sort (fun a b -> String.compare a.uri b.uri)

(** Whether the document is a `mori.toml` (D0150). Any other is taken for a program. *)
let is_manifest d =
  Option.fold ~none:false ~some:(fun p -> Filename.basename p = Mori_project.Manifest.file) d.path

(** {1 Changes} *)

(* A `mori.toml` or `mori.lock` that comes, goes or changes decides where imports are read from. *)

(** Marks what imports the file at [path], or looked for it, to be checked again. *)
let settles_imports path =
  List.mem (Filename.basename path) [ Mori_project.Manifest.file; Mori_project.Lock.file ]

let touched t path =
  Hashtbl.iter
    (fun _ d ->
      match d.checked with
      | Some c when List.mem path c.reads || settles_imports path -> d.checked <- None
      | Some _ | None -> ())
    t.open_

let set t uri ~version text =
  let path = Uri.to_path uri in
  let d = { uri; path; version; text; checked = None } in
  Hashtbl.replace t.open_ uri d;
  (* Imports are read as the saved `mori.toml` says: one that is half typed would put errors in
     every file of the project. *)
  if not (is_manifest d) then Option.iter (touched t) path

let close t uri =
  match find t uri with
  | None -> ()
  | Some d ->
      Hashtbl.remove t.open_ uri;
      (* What imports it reads the file again, which may differ from what was open. *)
      Option.iter (touched t) d.path

(** {1 Checking} *)

exception Too_long

(** How long a program's compile-time code may run. `mori check` allows more, by counting its steps
    (D0155), but an editor waiting for that could answer nothing. *)
let comptime_seconds = 0.5

(* Runs [f], or gives [None] when it takes longer than [seconds]. The interpreter allocates as it
   runs, so the signal's handler gets its turn. *)
let within seconds f =
  let set_timer it_value = ignore (Unix.setitimer ITIMER_REAL { it_value; it_interval = 0. }) in
  (* The signal may come just as [f] ends, when there is nothing left to stop. *)
  let running = ref true in
  let stop _ = if !running then raise Too_long in
  let previous = Sys.signal Sys.sigalrm (Signal_handle stop) in
  let restore () =
    set_timer 0.;
    Sys.set_signal Sys.sigalrm previous
  in
  match
    set_timer seconds;
    let v = f () in
    running := false;
    v
  with
  | v ->
      restore ();
      Some v
  | exception Too_long ->
      restore ();
      None
  | exception e ->
      restore ();
      raise e

let read_file path =
  try Some (In_channel.with_open_bin path In_channel.input_all) with Sys_error _ -> None

(* A bug that only half-typed code meets costs its types, not its diagnostics. *)
let on_bug t path e =
  t.log (Printf.sprintf "%s: its types are not known: %s" path (Printexc.to_string e))

(* An open document's text, or else the file's. *)
let read_open t path =
  match find t (Uri.of_path path) with Some d -> Some d.text | None -> read_file path

(* An untitled document's path is in no project, though the server may run in one. *)
let packages path = if Filename.is_relative path then None else Mori_project.Packages.of_file path

(* A document in no file has no directory for its imports. *)
let place t d =
  match d.path with
  | Some path -> (path, Project.place path, read_open t)
  | None -> ("untitled.mori", { Project.root = "."; name = None }, fun _ -> None)

(** Checks [text] as if it were [d]'s, to answer a question about it. No code runs. *)
let check_text t d text =
  let path, { Project.root; name }, read = place t d in
  Pipeline.check ~prelude:Mori_driver.Checked_prelude.fresh ~load:Mori_interp.Eval.load
    ~comptime:false ~partial:(on_bug t path) ?name ?packages:(packages path) ~read ~root
    ~first_file:0 ~path text

(** The programs around the open documents and the files on the disk, for a question about every use
    of a name. [folders] are the directories the editor has open. *)
let workspace t ~folders : Mori_query.Workspace.t =
  let programs = List.filter (fun d -> not (is_manifest d)) in
  let open_paths () = List.filter_map (fun d -> d.path) (programs (all t)) in
  let project path = not (t.is_std path) in
  {
    read = read_open t;
    check =
      (fun ~path ~read text ->
        let { Project.root; name } = Project.place path in
        Pipeline.check ~prelude:Mori_driver.Checked_prelude.fresh ~load:Mori_interp.Eval.load
          ~comptime:false ~partial:(on_bug t path) ?name ?packages:(packages path) ~read ~root
          ~first_file:0 ~path text);
    (* A document may be open that is not saved yet. *)
    near = (fun path -> Mori_query.Workspace.importers path @ List.filter project (open_paths ()));
    everywhere =
      (fun () ->
        List.concat_map Mori_query.Workspace.below folders @ List.filter project (open_paths ()));
  }

let read_manifest path text =
  let source = Source.make ~id:0 ~path text in
  { source; mistakes = snd (Mori_project.Manifest.read source) }

(* The manifest of the project that the file at [path] is in. *)
let saved_manifest path =
  Option.bind
    (Project.around (Filename.dirname path))
    (fun project ->
      let path = Project.manifest_path project in
      Option.map (read_manifest path) (read_file path))

let check_program t d =
  let path, { Project.root; name }, read = place t d in
  let reads = ref [] in
  let read path =
    reads := path :: !reads;
    read path
  in
  let check ~comptime () =
    Pipeline.check ~prelude:Mori_driver.Checked_prelude.fresh ~load:Mori_interp.Eval.load ~comptime
      ~partial:(on_bug t path) ?name ?packages:(packages path) ~read ~root ~first_file:0 ~path
      d.text
  in
  let program =
    match within comptime_seconds (check ~comptime:true) with
    | Some program -> program
    | None ->
        t.log
          (Printf.sprintf "%s: its compile-time code ran for more than %g s, so it was stopped" path
             comptime_seconds);
        check ~comptime:false ()
  in
  { program = Some program; manifest = Option.bind d.path saved_manifest; reads = !reads }

let run_check t d =
  match d.path with
  | Some path when is_manifest d ->
      { program = None; manifest = Some (read_manifest path d.text); reads = [] }
  | Some _ | None -> check_program t d

(* What checking [d]'s text finds, checking it now if it changed. [None] for a copy of the standard
   library's source, which only the compiler can check: it has built-in functions. *)
let found t d =
  match (d.path, d.checked) with
  | Some path, _ when t.is_std path -> None
  | _, Some c -> Some c
  | _, None ->
      let c = run_check t d in
      d.checked <- Some c;
      Some c

(** The checked program that [d] is, if it is one of the reader's. *)
let checked t d = Option.bind (found t d) (fun c -> c.program)

(** The manifest that [d] is, or that its project has saved. *)
let manifest t d = Option.bind (found t d) (fun c -> c.manifest)

(** The documents that changed since they were checked. *)
let stale t =
  List.filter
    (fun d ->
      Option.is_none d.checked
      && match d.path with Some path -> not (t.is_std path) | None -> true)
    (all t)

(** What the directory [dir], from where the document's imports start, holds: each name, and whether
    it is a directory. The document is left out, since a file cannot import itself. The packages
    that its project lists are there too. *)
let entries d dir =
  match d.path with
  | None -> []
  | Some path -> (
      let list dir =
        try
          Sys.readdir dir |> Array.to_list
          |> List.filter (fun name -> Filename.concat dir name <> path)
          |> List.map (fun name -> (name, Sys.is_directory (Filename.concat dir name)))
        with Sys_error _ -> []
      in
      let package, rest =
        match String.index_opt dir '/' with
        | Some i -> (String.sub dir 0 i, String.sub dir (i + 1) (String.length dir - i - 1))
        | None -> (dir, "")
      in
      let own = list (Filename.concat (Project.place path).root dir) in
      match packages path with
      | Some { own = Ok p; find } ->
          if dir = "" then List.map (fun name -> (name, true)) p.depends @ own
          else if List.mem package p.depends then
            match find package with
            | Ok found -> list (Filename.concat found.root rest)
            | Error _ -> []
          else own
      | Some { own = Error _; _ } | None -> own)

(** The document's text, for what needs no check. *)
let source d = Source.make ~id:0 ~path:(Option.value d.path ~default:"untitled.mori") d.text
