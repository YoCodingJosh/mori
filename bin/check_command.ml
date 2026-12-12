(* `mori check`: resolves each file's names (M5), checks its types (M6) and reports the
   diagnostics, in the human form or with --json as one JSON array. Types are checked only
   when every name resolved, since a name bound to nothing would only make the type errors
   about it longer. Each file is its own program, whose imports are read relative to the
   file's directory (D0037). *)

open Mori_diag
open Mori_resolve
open Mori_types

let read path =
  try Some (In_channel.with_open_bin path In_channel.input_all) with Sys_error _ -> None

type checked = {
  resolved : Resolver.result;
  typed : Checker.result option;  (** [None] when resolution found errors *)
  diagnostics : Diagnostic.t list;  (** both stages', in file order *)
}

let check_one ?(examples = false) ~first_file path =
  match Report.read ~command:"check" path with
  | None -> None
  | Some text ->
      let resolved =
        Resolver.resolve ~examples ~read ~root:(Filename.dirname path) ~first_file ~path text
      in
      let typed =
        if List.exists Diagnostic.is_error resolved.diagnostics then None
        else Some (Checker.check resolved)
      in
      let diagnostics =
        Diagnostic.sort
          (resolved.diagnostics @ match typed with Some t -> t.diagnostics | None -> [])
      in
      Some { resolved; typed; diagnostics }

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
          let c = check_one ~first_file:!first_file path in
          Option.iter (fun c -> first_file := !first_file + List.length c.resolved.sources) c;
          c)
        paths
    in
    let found = List.filter_map Fun.id results in
    let sources = List.concat_map (fun c -> c.resolved.sources) found in
    let diagnostics = List.concat_map (fun c -> c.diagnostics) found in
    Report.print (if json then Json else Human) ~sources diagnostics;
    if List.mem None results || List.exists Diagnostic.is_error diagnostics then 1 else 0
