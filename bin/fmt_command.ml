(* `mori fmt`: rewrites files in the canonical style, or with --check lists the files
   that are not in it. A directory stands for every `.mori` file under it. *)

open Mori_diag

(* The `.mori` files under [path], in a stable order, or [path] itself if it is not a
   directory. *)
let rec expand path =
  if Sys.file_exists path && Sys.is_directory path then
    Sys.readdir path |> Array.to_list |> List.sort compare
    |> List.concat_map (fun entry ->
        let child = Filename.concat path entry in
        if Sys.is_directory child then expand child
        else if Filename.check_suffix entry ".mori" then [ child ]
        else [])
  else [ path ]

let write path text = Out_channel.with_open_bin path (fun oc -> output_string oc text)

type outcome = Unchanged | Changed | Failed

let format_file ~check id path =
  match Report.read ~command:"fmt" path with
  | None -> (Failed, None)
  | Some text -> (
      let src = Source.make ~id ~path text in
      match Mori_fmt.Formatter.format src with
      | Error diagnostics -> (Failed, Some (src, diagnostics))
      | Ok formatted when formatted = text -> (Unchanged, None)
      | Ok formatted ->
          if check then print_endline path else write path formatted;
          (Changed, None))

let format_all ~check paths =
  let outcomes = List.mapi (format_file ~check) (List.concat_map expand paths) in
  flush stdout;
  let failed = List.filter_map snd outcomes in
  Report.print Human ~sources:(List.map fst failed) (List.concat_map snd failed);
  let any outcome = List.exists (fun (o, _) -> o = outcome) outcomes in
  if any Failed || (check && any Changed) then 1 else 0

(** Formats what is at [paths], or with none the project here. *)
let run ~check = function
  | _ :: _ as paths -> format_all ~check paths
  | [] -> (
      let ( let* ) = Result.bind in
      match
        let* project =
          Project_command.here ~command:"fmt" ~wanted:"give one or more files or directories"
        in
        Project_command.files ~command:"fmt" project
      with
      | Error code -> code
      | Ok files -> format_all ~check files)
