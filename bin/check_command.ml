(* `mori check`: resolves each file's names (M5) and reports the diagnostics, in the
   human form or with --json as one JSON array. M6 adds type checking here. Each file is
   its own program, whose imports are read relative to the file's directory (D0037). *)

open Mori_diag
open Mori_resolve

let read path =
  try Some (In_channel.with_open_bin path In_channel.input_all) with Sys_error _ -> None

let check_one ~first_file path =
  match Report.read ~command:"check" path with
  | None -> None
  | Some text -> Some (Resolver.resolve ~read ~root:(Filename.dirname path) ~first_file ~path text)

let run ~json paths =
  if paths = [] then begin
    prerr_endline "mori check: give one or more files";
    1
  end
  else
    (* Source ids run on from one file to the next, so one report can show them all. *)
    let first_file = ref 0 in
    let results =
      List.map
        (fun path ->
          let r = check_one ~first_file:!first_file path in
          Option.iter
            (fun (r : Resolver.result) -> first_file := !first_file + List.length r.sources)
            r;
          r)
        paths
    in
    let found = List.filter_map Fun.id results in
    let sources = List.concat_map (fun (r : Resolver.result) -> r.sources) found in
    let diagnostics = List.concat_map (fun (r : Resolver.result) -> r.diagnostics) found in
    Report.print (if json then Json else Human) ~sources diagnostics;
    if List.mem None results || List.exists Diagnostic.is_error diagnostics then 1 else 0
