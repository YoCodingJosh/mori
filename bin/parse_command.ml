(* `mori parse`. With --tokens it lexes each file and prints its tokens; with --json
   it prints only the diagnostics, as JSON. The syntax tree arrives with the
   parser. *)

open Mori_diag
open Mori_syntax

let tokens ~json paths =
  let several = List.length paths > 1 in
  let results =
    List.mapi
      (fun id path ->
        match Report.read ~command:"parse" path with
        | None -> None
        | Some text ->
            let src = Source.make ~id ~path text in
            let tokens, diagnostics = Tokens.all src in
            if not json then begin
              if several then print_endline ("# " ^ path);
              List.iter print_endline (Token_dump.lines src tokens)
            end;
            Some (src, diagnostics))
      paths
  in
  flush stdout;
  let found = List.filter_map Fun.id results in
  let sources = List.map fst found and diagnostics = List.concat_map snd found in
  Report.print (if json then Json else Human) ~sources diagnostics;
  if List.mem None results || List.exists Diagnostic.is_error diagnostics then 1 else 0
