(* Where a file's program finds the packages its manifest lists (D0149).

   A package from a repository is in `.mori/packages/` in the project, as `mori add` left it, and
   its files must still have the hash that `mori.lock` gives. One in a folder is used where it is.
   Nothing here downloads or writes anything. *)

open Mori_diag
module Package = Mori_resolve.Package

let installed_dir home name = List.fold_left Filename.concat home [ ".mori"; "packages"; name ]

(* The project that installed the one in [dir], when it is an installed package. *)
let home dir =
  let packages = Filename.dirname dir in
  let hidden = Filename.dirname packages in
  if Filename.basename packages = "packages" && Filename.basename hidden = ".mori" then
    Filename.dirname hidden
  else dir

let read_text path =
  try Some (In_channel.with_open_bin path In_channel.input_all) with Sys_error _ -> None

(** The manifest of the project in [dir], if it has one without mistakes. *)
let manifest dir =
  let path = Filename.concat dir Manifest.file in
  Option.bind (read_text path) (fun text -> fst (Manifest.read (Source.make ~id:0 ~path text)))

let lock dir = Option.bind (read_text (Filename.concat dir Lock.file)) Lock.read

(** A folder that a manifest in [dir] names. *)
let folder dir path =
  Project.absolute (if Filename.is_relative path then Filename.concat dir path else path)

(** Whether [entry], in the lock of [home], is what a manifest in [dir] asks for with [d]. *)
let agrees ~home ~dir (d : Manifest.dependency) (entry : Lock.entry) =
  match (d.source, entry.origin) with
  | Git { url; version }, Git locked ->
      url = locked.url && Version.satisfies ~wanted:version entry.version
  | Folder path, Folder locked -> folder dir path = folder home locked
  | Git _, Folder _ | Folder _, Git _ -> false

let trouble ?(notes = []) problem : Package.trouble =
  {
    code = Codes.missing_package;
    problem;
    notes = notes @ [ "`mori add` installs what `mori.toml` lists" ];
  }

(* Whether the folder `src/NAME` would be read by the same imports as the package [name]. *)
let shadowed src name =
  let path = Filename.concat src name in
  Sys.file_exists path && Sys.is_directory path

(** The packages of the program at [path], or [None] for a file in no project. *)
let of_file path : Package.set option =
  let shown dir = if Filename.is_relative path then Project.from_here dir else dir in
  Option.map
    (fun (project : Project.t) ->
      let home = home project.dir in
      let own = manifest project.dir in
      let lock = lazy (lock home) in
      let package dir name (m : Manifest.t) : Package.t =
        {
          name;
          root = shown (Filename.concat dir "src");
          depends = List.map (fun (d : Manifest.dependency) -> d.name) m.dependencies;
          uses = m.uses;
        }
      in
      let locked (d : Manifest.dependency) =
        Option.bind (Lazy.force lock) (List.find_opt (fun (e : Lock.entry) -> e.name = d.name))
      in
      let settled dir (m : Manifest.t) =
        List.for_all
          (fun d -> Option.fold ~none:false ~some:(agrees ~home ~dir d) (locked d))
          m.dependencies
      in
      let read (e : Lock.entry) =
        let name = e.name in
        match e.origin with
        | Git { hash; _ } -> (
            let dir = installed_dir home name in
            if not (Sys.file_exists dir) then
              Error (trouble (Printf.sprintf "the package `%s` is not installed" name))
            else if Tree.hash dir <> Some hash then
              Error
                (trouble
                   (Printf.sprintf "the files of the package `%s` were changed" name)
                   ~notes:
                     [
                       Printf.sprintf "%s does not have the hash in `mori.lock`" (shown dir);
                       "to change a package, copy it and depend on the folder";
                     ])
            else
              match manifest dir with
              | Some m -> Ok (package dir name m)
              | None -> Error (trouble (Printf.sprintf "the package `%s` has no manifest" name)))
        | Folder path -> (
            let dir = folder home path in
            match manifest dir with
            | None ->
                Error
                  (trouble
                     (Printf.sprintf "%s has no `mori.toml` that describes `%s`" (shown dir) name))
            | Some m
              when m.name <> name
                   || (not (settled dir m))
                   || not (List.for_all (fun u -> List.mem u e.uses) m.uses) ->
                Error
                  (trouble
                     (Printf.sprintf "the package `%s` has changed what it needs" name)
                     ~notes:[ "its `mori.toml` does not agree with `mori.lock`" ])
            | Some m -> Ok (package dir name m))
      in
      let find name =
        let listed =
          Option.bind own (fun (m : Manifest.t) ->
              List.find_opt (fun (d : Manifest.dependency) -> d.name = name) m.dependencies)
        in
        let src = Filename.concat project.dir "src" in
        match
          ( listed,
            Option.map (List.find_opt (fun (e : Lock.entry) -> e.name = name)) (Lazy.force lock) )
        with
        | Some _, _ when shadowed src name ->
            Error
              {
                Package.code = Codes.shadowed_package;
                problem = Printf.sprintf "`%s` is a package and a folder in `src/`" name;
                notes = [ "an import could mean either, so rename the folder" ];
              }
        | _, (None | Some None) ->
            Error (trouble (Printf.sprintf "the package `%s` is not in `mori.lock`" name))
        | Some d, Some (Some e) when not (agrees ~home ~dir:project.dir d e) ->
            Error
              (trouble
                 (Printf.sprintf "`mori.lock` has another `%s` than `mori.toml` asks for" name))
        | _, Some (Some e) -> read e
      in
      let found = Hashtbl.create 4 in
      {
        Package.own =
          (match own with
          | Some m -> Ok (package project.dir "" m)
          | None -> Error "`mori.toml` has mistakes, so its packages are not known");
        find =
          (fun name ->
            match Hashtbl.find_opt found name with
            | Some p -> p
            | None ->
                let p = find name in
                Hashtbl.replace found name p;
                p);
      })
    (Project.around (Filename.dirname path))
