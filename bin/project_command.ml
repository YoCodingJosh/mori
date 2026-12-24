(* The project around the working directory, for a command that is given no file, and `mori new`,
   which makes one (D0147). *)

open Mori_diag
open Mori_project

(** {1 The project here} *)

type t = { name : string; src : string  (** its `src/`, from the working directory *) }

(* Reads the project's manifest, and reports what is wrong with it. *)
let read_manifest ~command project =
  let path = Project.from_here (Project.manifest_path project) in
  match Report.read ~command path with
  | None -> None
  | Some text ->
      let src = Source.make ~id:0 ~path text in
      let manifest, diagnostics = Manifest.read src in
      Report.print Human ~sources:[ src ] diagnostics;
      if List.exists Diagnostic.is_error diagnostics then None else manifest

(** The project the working directory is in, or the exit code once the reason is said. [wanted] says
    what the command could be given instead. *)
let here ~command ~wanted =
  match Project.around "." with
  | None ->
      Printf.eprintf "mori %s: %s, or run it in a project, which has a `mori.toml`\n%!" command
        wanted;
      Error 1
  | Some project -> (
      match read_manifest ~command project with
      | None -> Error 1
      | Some { name; version = _ } -> Ok { name; src = Project.from_here (Project.src project) })

(** Its files, of which there must be one. *)
let files ~command t =
  match Mori_query.Workspace.below t.src with
  | [] ->
      Printf.eprintf "mori %s: %s has no `.mori` files\n%!" command t.src;
      Error 1
  | files -> Ok files

(** The program it runs as. *)
let main ~command t =
  let path = Project.under t.src "main.mori" in
  if Sys.file_exists path then Ok path
  else begin
    Printf.eprintf "mori %s: this project has no %s to %s\n%!" command path command;
    Error 1
  end

(** {1 `mori new`} *)

let manifest_text name = Printf.sprintf "[package]\nname = \"%s\"\nversion = \"0.1.0\"\n" name

let main_text name =
  Printf.sprintf
    {|module Main

/// What to say to `name`.
fn greeting(name: String) -> String {
  "Hello, #{name}!"
}

pub fn main(env: Env) -> Result[(), String] {
  env.stdio.print(greeting("%s"))
  Ok(())
}

test "a greeting names who it is for" {
  assert greeting("fern") == "Hello, fern!"
}
|}
    name

let write path text = Out_channel.with_open_bin path (fun oc -> output_string oc text)

let new_ name =
  let refuse message =
    Printf.eprintf "mori new: %s\n%!" message;
    1
  in
  if not (Manifest.is_name name) then
    refuse
      (Printf.sprintf "`%s` cannot name a package: %s%s" name Manifest.name_rule
         (match Manifest.similar_name name with
         | Some s -> Printf.sprintf "; try `mori new %s`" s
         | None -> ""))
  else if Sys.file_exists name then refuse (Printf.sprintf "%s is already here" name)
  else
    match
      Sys.mkdir name 0o777;
      Sys.mkdir (Filename.concat name "src") 0o777;
      write (Filename.concat name Manifest.file) (manifest_text name);
      write (Filename.concat name "src/main.mori") (main_text name);
      (* The binary that `mori build` makes. *)
      write (Filename.concat name ".gitignore") (Printf.sprintf "/%s\n" name)
    with
    | () ->
        Printf.printf "made %s; `cd %s`, then `mori run`\n" name name;
        0
    | exception Sys_error why -> refuse why
