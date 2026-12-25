(* Getting a package from a repository, with the `git` command (D0149).

   What a repository holds is not trusted. Nothing of it runs: it is cloned without a working tree,
   and only `mori.toml` and the `.mori` files under `src/` are read from it and written. *)

open Mori_project

exception Failed of string

let fail fmt = Printf.ksprintf (fun why -> raise (Failed why)) fmt

(* The project is likely in a repository of its own, whose settings say nothing about packages. So git
   looks for none above [scratch], and is not told of one, as a hook that runs `mori` would tell it. *)
let environment ~scratch =
  let own variable =
    List.exists
      (fun name -> String.starts_with ~prefix:(name ^ "=") variable)
      [
        "GIT_CEILING_DIRECTORIES";
        "GIT_DIR";
        "GIT_WORK_TREE";
        "GIT_INDEX_FILE";
        "GIT_OBJECT_DIRECTORY";
        "GIT_COMMON_DIR";
      ]
  in
  let kept = List.filter (fun v -> not (own v)) (Array.to_list (Unix.environment ())) in
  Array.of_list (("GIT_CEILING_DIRECTORIES=" ^ Filename.dirname scratch) :: kept)

(* Runs git with [input], and gives its output. *)
let run ~scratch ?(input = "") args =
  let file name = Filename.concat scratch name in
  Out_channel.with_open_bin (file "in") (fun oc -> output_string oc input);
  let opened name flags = Unix.openfile (file name) (Unix.O_CLOEXEC :: flags) 0o600 in
  let write = [ Unix.O_WRONLY; O_CREAT; O_TRUNC ] in
  let stdin = opened "in" [ O_RDONLY ] in
  let stdout = opened "out" write and stderr = opened "err" write in
  let status =
    Fun.protect
      ~finally:(fun () -> List.iter Unix.close [ stdin; stdout; stderr ])
      (fun () ->
        match
          Unix.create_process_env "git"
            (Array.of_list ("git" :: "-C" :: scratch :: args))
            (environment ~scratch) stdin stdout stderr
        with
        | pid -> snd (Unix.waitpid [] pid)
        | exception Unix.Unix_error _ -> fail "cannot run `git`, which gets packages")
  in
  let read name = In_channel.with_open_bin (file name) In_channel.input_all in
  match status with
  | WEXITED 0 -> read "out"
  | WEXITED 127 -> fail "cannot run `git`, which gets packages"
  | WEXITED _ | WSIGNALED _ | WSTOPPED _ ->
      fail "git could not read the repository\n  %s"
        (String.concat "\n  " (String.split_on_char '\n' (String.trim (read "err"))))

(* The version a tag is for, `v1.2.0` or `1.2.0`. *)
let version_of_tag tag =
  let n = String.length tag in
  Version.of_string (if n > 1 && tag.[0] = 'v' then String.sub tag 1 (n - 1) else tag)

(** The versions that the repository at [url] has tags for, each with its tag, newest first. *)
let versions ~scratch url =
  let prefix = "refs/tags/" in
  let n = String.length prefix in
  run ~scratch [ "ls-remote"; "--tags"; "--refs"; "--"; url ]
  |> String.split_on_char '\n'
  |> List.filter_map (fun line ->
      match String.split_on_char '\t' line with
      | [ _; name ] when String.starts_with ~prefix name ->
          let tag = String.sub name n (String.length name - n) in
          Option.map (fun v -> (v, tag)) (version_of_tag tag)
      | _ -> None)
  |> List.sort (fun a b -> compare b a)

(* A path that a package may write: plain names, none hidden or a way out of its directory. *)
let is_plain path =
  let plain c = Mori_syntax.Chars.is_ident_char c || c = '-' || c = '.' in
  List.for_all
    (fun name -> name <> "" && name.[0] <> '.' && String.for_all plain name)
    (String.split_on_char '/' path)

let wanted path =
  path = Manifest.file
  || (String.starts_with ~prefix:"src/" path && Filename.check_suffix path ".mori" && is_plain path)

(* The files of [commit] that a package has, as `git ls-tree` lists them: mode, type, object, path. *)
let listed ~scratch repository commit =
  run ~scratch [ "-C"; repository; "ls-tree"; "-r"; "-z"; "--full-tree"; commit ]
  |> String.split_on_char '\000'
  |> List.filter_map (fun entry ->
      match String.index_opt entry '\t' with
      | None -> None
      | Some i -> (
          let path = String.sub entry (i + 1) (String.length entry - i - 1) in
          match String.split_on_char ' ' (String.sub entry 0 i) with
          | [ mode; "blob"; id ] when wanted path ->
              if mode = "120000" then fail "%s in the repository is a link, not a file" path;
              Some (path, id)
          | _ -> None))

(* The contents of [ids], from what `git cat-file --batch` prints: for each, a line that ends in its
   size, its bytes and a line end. *)
let contents ~scratch repository ids =
  let input = String.concat "" (List.map (fun id -> id ^ "\n") ids) in
  let out = run ~scratch ~input [ "-C"; repository; "cat-file"; "--batch" ] in
  let rec go at = function
    | [] -> []
    | id :: rest -> (
        let stop = try String.index_from out at '\n' with Not_found | Invalid_argument _ -> -1 in
        let header = if stop < 0 then "" else String.sub out at (stop - at) in
        match String.split_on_char ' ' header with
        | [ _; "blob"; size ] ->
            let size = int_of_string size in
            let text = String.sub out (stop + 1) size in
            text :: go (stop + size + 2) rest
        | _ -> fail "git did not give the file %s" id)
  in
  go 0 ids

(** Writes the package that [tag] of the repository at [url] holds into [dir], which is new, and
    gives the tag's commit. *)
let fetch ~scratch ~url ~tag dir =
  let repository = Filename.concat scratch "repository" in
  Directory.remove repository;
  ignore
    (run ~scratch
       [
         "clone";
         "--quiet";
         "--bare";
         "--depth";
         "1";
         "--template=";
         "--branch";
         tag;
         "--";
         url;
         repository;
       ]);
  let commit =
    String.trim (run ~scratch [ "-C"; repository; "rev-parse"; "--verify"; "HEAD^{commit}" ])
  in
  let files = listed ~scratch repository commit in
  if not (List.mem_assoc Manifest.file files) then
    fail "%s has no `mori.toml` at %s, so it is not a package" url tag;
  let texts = contents ~scratch repository (List.map snd files) in
  Sys.mkdir dir 0o755;
  List.iter2
    (fun (path, _) text ->
      let path = Filename.concat dir path in
      Directory.make (Filename.dirname path);
      Out_channel.with_open_bin path (fun oc -> output_string oc text))
    files texts;
  commit
