(* `mori add` (D0149): adds a package to the project, or with none installs what it lists.

   Everything is read and checked first, in a directory of its own. Only then does the project
   change, and `mori.lock` last, so a refusal or a failure on the way leaves it as it was. *)

open Mori_diag
open Mori_project
module Package = Mori_resolve.Package

let fail = Git.fail

type node = {
  manifest : Manifest.t;
  origin : Lock.origin;
  dir : string;  (** where its files are now *)
  by : string;  (** the package that asked for it *)
}

type t = {
  home : string;  (** the project's directory *)
  own : Manifest.t;
  old : Lock.t;  (** the lock before this command *)
  scratch : string;
  fetched : (string * Version.t, node) Hashtbl.t;  (** by repository and version *)
  versions : (string, (Version.t * string) list) Hashtbl.t;  (** by repository *)
}

let show = Version.to_string

(** {1 Reading packages} *)

(* The manifest in [dir], which messages call [shown]. *)
let read_manifest ~shown dir =
  let path = Filename.concat dir Manifest.file in
  match Packages.read_text path with
  | None -> fail "%s has no `mori.toml`, so it is not a package" shown
  | Some text -> (
      let src = Source.make ~id:0 ~path:(shown ^ "/" ^ Manifest.file) text in
      match Manifest.read src with
      | Some m, _ -> m
      | None, diagnostics ->
          Report.print Human ~sources:[ src ] diagnostics;
          fail "%s cannot be used until its `mori.toml` is right" shown)

(* A package says what it uses, and is refused if its code uses more. *)
let check_uses ~shown dir (m : Manifest.t) =
  List.iter
    (fun path ->
      match Packages.read_text path with
      | None -> fail "cannot read %s" path
      | Some text ->
          let src = Source.make ~id:0 ~path text in
          let tokens = (Mori_syntax.Parser.parse src).tokens in
          List.iter
            (fun (use, (span : Span.t)) ->
              if not (List.mem use m.uses) then
                let name = Package.use_name use in
                let inside = String.length dir + 1 in
                fail "%s uses \"%s\" at %s:%d, which its `mori.toml` does not say" shown name
                  (String.sub path inside (String.length path - inside))
                  (Source.position src span.start).line)
            (Package.uses_of tokens))
    (Mori_query.Workspace.below (Filename.concat dir "src"))

let check_folders ~shown dir (m : Manifest.t) =
  List.iter
    (fun (d : Manifest.dependency) ->
      if Packages.shadowed (Filename.concat dir "src") d.name then
        fail "%s has a folder `src/%s`, which imports could not tell from the package `%s`" shown
          d.name d.name)
    m.dependencies

let check ~shown dir (m : Manifest.t) =
  check_uses ~shown dir m;
  check_folders ~shown dir m

let versions t url =
  match Hashtbl.find_opt t.versions url with
  | Some versions -> versions
  | None ->
      let versions = Git.versions ~scratch:t.scratch url in
      Hashtbl.replace t.versions url versions;
      versions

let tag t url version =
  match List.assoc_opt version (versions t url) with
  | Some tag -> tag
  | None ->
      fail "%s has no version %s: %s" url (show version)
        (match versions t url with
        | [] -> "it has no tags like `v1.2.0`"
        | vs -> "it has " ^ String.concat ", " (List.map (fun (v, _) -> show v) vs))

(* What the lock says a repository's version was. *)
let locked t url version =
  List.find_map
    (fun (e : Lock.entry) ->
      match e.origin with
      | Git g when g.url = url && e.version = version -> Some (e, g.commit, g.hash)
      | Git _ | Folder _ -> None)
    t.old

let download t ~by url version =
  let shown = Printf.sprintf "%s at %s" url (show version) in
  let dir = Filename.concat t.scratch (Printf.sprintf "package-%d" (Hashtbl.length t.fetched)) in
  let commit = Git.fetch ~scratch:t.scratch ~url ~tag:(tag t url version) dir in
  let hash =
    match Tree.hash dir with Some h -> h | None -> fail "cannot read what git gave for %s" shown
  in
  (match locked t url version with
  | Some (e, was, expected) when expected <> hash ->
      fail
        "refused `%s` %s: it is not the package that `mori.lock` has\n\
        \  the lock has commit %s, and the repository now gives %s"
        e.name (show version) was commit
  | Some _ | None -> ());
  let manifest = read_manifest ~shown dir in
  if manifest.version <> version then
    fail "%s says in its `mori.toml` that it is version %s" shown (show manifest.version);
  List.iter
    (fun (d : Manifest.dependency) ->
      match d.source with
      | Folder _ -> fail "%s depends on a folder, `%s`, which only its author has" shown d.name
      | Git _ -> ())
    manifest.dependencies;
  check ~shown dir manifest;
  { manifest; origin = Git { url; commit; hash }; dir; by }

(* A version that is installed and has the hash in the lock is not downloaded again. *)
let from_repository t ~by url version =
  match Hashtbl.find_opt t.fetched (url, version) with
  | Some node -> node
  | None ->
      let installed =
        Option.bind (locked t url version) (fun ((e : Lock.entry), _, hash) ->
            let dir = Packages.installed_dir t.home e.name in
            if Sys.file_exists dir && Tree.hash dir = Some hash then
              Option.map
                (fun manifest -> { manifest; origin = e.origin; dir; by })
                (Packages.manifest dir)
            else None)
      in
      let node = match installed with Some node -> node | None -> download t ~by url version in
      Hashtbl.replace t.fetched (url, version) node;
      node

let from_folder t ~by dir =
  let shown = Project.from_here dir in
  let manifest = read_manifest ~shown dir in
  check ~shown dir manifest;
  { manifest; origin = Folder (Project.relative ~from:t.home dir); dir; by }

(* The package that the manifest in [dir], of the package [by], lists as [d]. *)
let obtain t ~by ~dir (d : Manifest.dependency) =
  let node =
    match d.source with
    | Git { url; version } -> from_repository t ~by url version
    | Folder path -> from_folder t ~by (Packages.folder dir path)
  in
  let name = node.manifest.name in
  if name <> d.name then fail "`%s` lists a package as `%s` that calls itself `%s`" by d.name name;
  if name = t.own.name then fail "`%s` depends on `%s`, which is this project" by name;
  node

(** {1 Choosing versions} *)

let origin_text = function Lock.Git { url; _ } -> url | Folder path -> "the folder " ^ path

(* One name is one package: from one place, and of one major version (D0149). *)
let check_same name (a : node) (b : node) =
  let place node = match node.origin with Git { url; _ } -> url | Folder _ -> node.dir in
  if place a <> place b then
    fail "two packages are called `%s`:\n  %s, which `%s` lists\n  %s, which `%s` lists" name
      (origin_text a.origin) a.by (origin_text b.origin) b.by;
  if Version.major a.manifest.version <> Version.major b.manifest.version then
    fail
      "`%s` needs `%s` %s and `%s` needs %s: Mori cannot use two major versions of one package yet"
      a.by name (show a.manifest.version) b.by (show b.manifest.version)

(* The packages that a walk from the project's own manifest reaches, each once. [node_of] gives the
   one to use for a dependency. *)
let reachable t node_of =
  let found = Hashtbl.create 8 in
  let rec visit ~by ~dir (m : Manifest.t) =
    List.iter
      (fun (d : Manifest.dependency) ->
        if not (Hashtbl.mem found d.name) then begin
          let node = node_of ~by ~dir d in
          Hashtbl.replace found d.name node;
          visit ~by:d.name ~dir:node.dir node.manifest
        end)
      m.dependencies
  in
  visit ~by:t.own.name ~dir:t.home t.own;
  Hashtbl.fold (fun _ node nodes -> node :: nodes) found []
  |> List.sort (fun a b -> compare a.manifest.name b.manifest.name)

(* For each package, the lowest version that all who need it can use: the highest that one asks
   for. Every version asked for on the way counts, as in Go, so the answer depends on the manifests
   alone and not on what was released since. *)
let solve t =
  let chosen = Hashtbl.create 8 and seen = Hashtbl.create 8 in
  let rec visit ~by ~dir (m : Manifest.t) =
    List.iter
      (fun (d : Manifest.dependency) ->
        let node = obtain t ~by ~dir d in
        (match Hashtbl.find_opt chosen d.name with
        | None -> Hashtbl.replace chosen d.name node
        | Some best ->
            check_same d.name best node;
            if node.manifest.version > best.manifest.version then Hashtbl.replace chosen d.name node);
        let key = (d.name, node.manifest.version) in
        if not (Hashtbl.mem seen key) then begin
          Hashtbl.replace seen key ();
          visit ~by:d.name ~dir:node.dir node.manifest
        end)
      m.dependencies
  in
  visit ~by:t.own.name ~dir:t.home t.own;
  reachable t (fun ~by:_ ~dir:_ d -> Hashtbl.find chosen d.name)

(* The packages that the lock has, or [None] when it does not agree with the manifests. *)
let as_locked t =
  let exception Stale in
  let node_of ~by ~dir (d : Manifest.dependency) =
    match List.find_opt (fun (e : Lock.entry) -> e.name = d.name) t.old with
    | Some e when Packages.agrees ~home:t.home ~dir d e -> (
        match e.origin with
        | Git { url; _ } -> obtain t ~by ~dir { d with source = Git { url; version = e.version } }
        | Folder _ -> obtain t ~by ~dir d)
    | Some _ | None -> raise Stale
  in
  match reachable t node_of with nodes -> Some nodes | exception Stale -> None

(** {1 Asking} *)

let meaning = function Package.Ffi -> "calls C (\"ffi\")" | Unsafe -> "has \"unsafe\" code"

(* C and `unsafe` code can do whatever the user can, so a package that has either is agreed to
   first. What the lock shows was agreed to before is not asked again. *)
let ask t (node : node) =
  let m = node.manifest in
  let agreed =
    List.exists
      (fun (e : Lock.entry) ->
        e.name = m.name
        && (match (e.origin, node.origin) with
          | Git a, Git b -> a.url = b.url
          | Folder a, Folder b -> a = b
          | Git _, Folder _ | Folder _, Git _ -> false)
        && List.for_all (fun u -> List.mem u e.uses) m.uses)
      t.old
  in
  if m.uses <> [] && not agreed then begin
    Printf.printf
      "`%s` %s, from %s, %s.\nMori cannot limit what such code does. Install it? [y/N] %!" m.name
      (show m.version) (origin_text node.origin)
      (String.concat " and " (List.map meaning m.uses));
    let answer = Option.map String.trim (In_channel.input_line stdin) in
    if not (Unix.isatty Unix.stdin) then print_newline ();
    match Option.map String.lowercase_ascii answer with
    | Some ("y" | "yes") -> ()
    | Some _ | None -> fail "nothing was added"
  end

(** {1 Changing the project} *)

let write path text = Out_channel.with_open_bin path (fun oc -> output_string oc text)

let install t nodes =
  let names = List.map (fun n -> n.manifest.Manifest.name) nodes in
  let from_git n = match n.origin with Lock.Git _ -> true | Folder _ -> false in
  let kept = List.filter from_git nodes in
  let packages = Filename.dirname (Packages.installed_dir t.home "any") in
  if kept <> [] then Directory.make packages;
  List.iter
    (fun n ->
      let dir = Packages.installed_dir t.home n.manifest.name in
      if n.dir <> dir then begin
        Directory.remove dir;
        Sys.rename n.dir dir
      end)
    kept;
  if Sys.file_exists packages then
    Array.iter
      (fun name ->
        if not (List.exists (fun n -> n.manifest.Manifest.name = name) kept) then
          Directory.remove (Filename.concat packages name))
      (Sys.readdir packages);
  let entry n : Lock.entry =
    let m = n.manifest in
    { name = m.name; version = m.version; origin = n.origin; uses = m.uses }
  in
  let lock = List.map entry nodes in
  let path = Filename.concat t.home Lock.file in
  if names <> [] || Sys.file_exists path then
    if Packages.read_text path <> Some (Lock.text lock) then write path (Lock.text lock);
  lock

(* A line for each package that is new, gone or another version. *)
let report ~(old : Lock.t) (lock : Lock.t) =
  let find name = List.find_opt (fun (e : Lock.entry) -> e.name = name) in
  let changes =
    List.filter_map
      (fun (e : Lock.entry) ->
        match find e.name old with
        | None -> Some (Printf.sprintf "added %s %s" e.name (show e.version))
        | Some was when was.version <> e.version ->
            Some (Printf.sprintf "changed %s %s to %s" e.name (show was.version) (show e.version))
        | Some was when was.origin <> e.origin ->
            Some (Printf.sprintf "changed where %s %s comes from" e.name (show e.version))
        | Some _ -> None)
      lock
    @ List.filter_map
        (fun (e : Lock.entry) ->
          if find e.name lock = None then Some (Printf.sprintf "removed %s" e.name) else None)
        old
  in
  if changes = [] then print_endline "every package is installed"
  else List.iter print_endline changes

(* The name and source of the package that the command names. *)
let named t source version : string * Manifest.source =
  if Sys.file_exists source && Sys.is_directory source then begin
    if version <> None then fail "a folder has no versions to choose from";
    let dir = Project.absolute source in
    if dir = t.home then fail "%s is this project" source;
    let node = from_folder t ~by:t.own.name dir in
    (node.manifest.name, Folder (Project.relative ~from:t.home dir))
  end
  else begin
    Option.iter
      (fun why -> fail "%s is no folder here, and no address of a repository: %s" source why)
      (Manifest.refused_url source);
    let version =
      match version with
      | None -> (
          match versions t source with
          | (newest, _) :: _ -> newest
          | [] -> fail "%s has no versions: it needs a tag like `v1.2.0`" source)
      | Some text -> (
          match Version.of_string text with
          | Some v -> v
          | None -> fail "`%s` is not a version, such as `1.2.0`" text)
    in
    let node = from_repository t ~by:t.own.name source version in
    (node.manifest.name, Git { url = source; version })
  end

let add ~home ~scratch (src : Source.t) own package =
  let old = Option.value (Packages.lock home) ~default:[] in
  let t = { home; own; old; scratch; fetched = Hashtbl.create 8; versions = Hashtbl.create 8 } in
  let text, own =
    match package with
    | None -> (src.text, own)
    | Some (source, version) -> (
        let name, source = named t source version in
        let text = Manifest.with_dependency src name source in
        let changed = Source.make ~id:0 ~path:src.path text in
        match Manifest.read changed with
        | Some own, _ -> (text, own)
        | None, diagnostics ->
            Report.print Human ~sources:[ changed ] diagnostics;
            fail "nothing was added")
  in
  let t = { t with own } in
  check_folders ~shown:"this project" home own;
  let nodes =
    match (package, as_locked t) with None, Some nodes -> nodes | (None | Some _), _ -> solve t
  in
  List.iter (ask t) nodes;
  if text <> src.text then write (Filename.concat home Manifest.file) text;
  report ~old (install t nodes)

(** Adds the package at [source], a folder or a repository, of which [version] or the newest;
    without [package], installs what the project lists. *)
let run package =
  match Project_command.project "add" with
  | Error code -> code
  | Ok (project, src, own) -> (
      let hidden = Filename.concat project.dir ".mori" in
      let scratch = Filename.concat hidden (Printf.sprintf "new-%d" (Unix.getpid ())) in
      match
        Directory.make scratch;
        (* Git leaves out a directory that ignores all it holds. *)
        write (Filename.concat hidden ".gitignore") "*\n";
        Fun.protect
          ~finally:(fun () -> Directory.remove scratch)
          (fun () -> add ~home:project.dir ~scratch src own package)
      with
      | () -> 0
      | exception (Git.Failed why | Sys_error why) ->
          Printf.eprintf "mori add: %s\n%!" why;
          1
      | exception Unix.Unix_error (e, _, path) ->
          Printf.eprintf "mori add: %s: %s\n%!" path (Unix.error_message e);
          1)
