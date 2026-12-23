(* `mori lsp`: the language server (D0144), over standard input and output. An editor starts it
   and asks it to end. *)

open Mori_lsp

(* The directory for this compiler's copies of the standard library's source, which an editor
   opens to show a definition there. [None] where there is no cache. *)
let std_dir =
  lazy
    (let texts = List.concat_map (fun (n, t) -> [ n; t ]) Mori_resolve.Std_sources.all in
     let hash = Digest.BLAKE128.(to_hex (string (String.concat "\000" texts))) in
     Option.map
       (fun d -> Filename.concat d (Runtime_cache.std_prefix ^ hash))
       (Runtime_cache.dir ()))

let is_std path =
  match Lazy.force std_dir with Some dir -> Filename.dirname path = dir | None -> false

(* Writes the copy the first time it is wanted. It cannot be written to, since changing it would
   change nothing. *)
let std_file name text =
  Option.bind (Lazy.force std_dir) (fun dir ->
      let path = Filename.concat dir name in
      try
        if not (Sys.file_exists path) then begin
          Runtime_cache.make_dir dir;
          let fresh = Filename.temp_file ~temp_dir:dir name ".new" in
          Out_channel.with_open_bin fresh (fun oc -> Out_channel.output_string oc text);
          Unix.chmod fresh 0o444;
          Unix.rename fresh path
        end;
        Unix.utimes dir 0. 0.;
        Some path
      with Sys_error _ | Unix.Unix_error _ -> None)

let log message = Printf.eprintf "mori lsp: %s\n%!" message

let run () =
  (* Only messages go to standard output. Anything else that would print there goes to standard
     error, which editors keep as the server's log. *)
  let out = Unix.out_channel_of_descr (Unix.dup ~cloexec:true Unix.stdout) in
  Unix.dup2 Unix.stderr Unix.stdout;
  let input = Wire.input Unix.stdin in
  let server = Server.create ~is_std ~std_file ~log ~version:Build_info.version () in
  let rec serve () =
    if not (Wire.pending input) then List.iter (Wire.write out) (Server.settle server);
    match server.exit with
    | Some code -> code
    | None -> (
        match Wire.read input with
        | None -> 1
        | Some text ->
            List.iter (Wire.write out) (Server.handle server text);
            serve ())
  in
  try serve () with
  | Wire.Broken why ->
      log why;
      1
  (* The editor is gone. *)
  | Sys_error _ -> 1
