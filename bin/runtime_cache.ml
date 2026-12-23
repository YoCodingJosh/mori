(* The runtime's object files, kept between builds (D0125). The runtime's C is the same for
   every program, so `mori build` compiles it once for each compiler and set of flags, and
   later builds compile only the program.

   An entry is a directory of objects named by a hash of everything that decides them. It is
   filled under a temporary name and renamed into place, so a build sees a whole entry or
   none, and two builds that make the same one at once do no harm. The cache only saves time:
   where it cannot be read or written, a build compiles the runtime itself. *)

let prefix = "runtime-"

(* The language server's copies of the standard library's source (Lsp_command) grow old too. *)
let std_prefix = "stdlib-"

(* How long an entry that no build uses is kept: old ones come from an earlier `mori`, an
   earlier compiler or flags tried once. *)
let unused_days = 30.

(** Where entries are kept: `$MORI_CACHE_DIR`, or `mori` in the user's cache directory. [None] when
    `$MORI_CACHE_DIR` is empty, which turns the cache off, or when there is no home directory. *)
let dir () =
  let absolute name =
    match Sys.getenv_opt name with
    | Some d when not (Filename.is_relative d) -> Some d
    | Some _ | None -> None
  in
  match Sys.getenv_opt "MORI_CACHE_DIR" with
  | Some "" -> None
  | Some d -> Some d
  | None -> (
      match (absolute "XDG_CACHE_HOME", absolute "HOME") with
      | Some cache, _ -> Some (Filename.concat cache "mori")
      | None, Some home -> Some (List.fold_left Filename.concat home [ ".cache"; "mori" ])
      | None, None -> None)

(** The name of the entry that [parts] decide. *)
let key parts =
  prefix
  ^ Digest.BLAKE128.(
      to_hex
        (string
           (String.concat "" (List.map (fun p -> Printf.sprintf "%d:%s" (String.length p) p) parts))))

let rec make_dir d =
  if not (Sys.file_exists d) then begin
    make_dir (Filename.dirname d);
    try Unix.mkdir d 0o700 with Unix.Unix_error (EEXIST, _, _) -> ()
  end

(* Removes an entry, which holds only files. *)
let remove entry =
  try
    Array.iter (fun name -> Sys.remove (Filename.concat entry name)) (Sys.readdir entry);
    Unix.rmdir entry
  with Sys_error _ | Unix.Unix_error _ -> ()

(** The entry [name], if every one of [files] is in it. Using it keeps it from going stale. *)
let find name files =
  Option.bind (dir ()) (fun d ->
      let entry = Filename.concat d name in
      if List.for_all (fun f -> Sys.file_exists (Filename.concat entry f)) files then begin
        (try Unix.utimes entry 0. 0. with Unix.Unix_error _ -> ());
        Some entry
      end
      else None)

(** Forgets the entry [name]. *)
let forget name = Option.iter (fun d -> remove (Filename.concat d name)) (dir ())

let prune d =
  let oldest = Unix.time () -. (unused_days *. 86400.) in
  Array.iter
    (fun name ->
      let entry = Filename.concat d name in
      let ours =
        List.exists (fun prefix -> String.starts_with ~prefix name) [ prefix; std_prefix ]
      in
      if ours && (Unix.stat entry).st_mtime < oldest then remove entry)
    (Sys.readdir d)

let copy ~from ~into =
  let text = In_channel.with_open_bin from In_channel.input_all in
  Out_channel.with_open_bin into (fun oc -> Out_channel.output_string oc text)

(** Keeps [files], which are in [from], as the entry [name], and drops entries long unused. *)
let store name ~from files =
  match dir () with
  | None -> ()
  | Some d -> (
      try
        make_dir d;
        let fresh = Filename.temp_dir ~temp_dir:d (name ^ ".") "" in
        (try
           List.iter
             (fun f -> copy ~from:(Filename.concat from f) ~into:(Filename.concat fresh f))
             files;
           Unix.rename fresh (Filename.concat d name)
         with Sys_error _ | Unix.Unix_error _ ->
           (* Another build kept it first, or the disk is full. *)
           remove fresh);
        prune d
      with Sys_error _ | Unix.Unix_error _ -> ())
