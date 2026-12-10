(* `mori parse`: prints each file's syntax tree as S-expressions, or with --tokens the
   tokens the parser read, or with --json only the diagnostics, as JSON. *)

open Mori_diag
open Mori_syntax

type mode = Tree | Tokens | Json

let rec run mode paths =
  if paths = [] then begin
    prerr_endline "mori parse: give one or more files";
    1
  end
  else parse mode paths

and parse mode paths =
  let several = List.length paths > 1 in
  let results =
    List.mapi
      (fun id path ->
        match Report.read ~command:"parse" path with
        | None -> None
        | Some text ->
            let src = Source.make ~id ~path text in
            let result = Parser.parse src in
            let header () = if several then print_endline ("# " ^ path) in
            (match mode with
            | Tree ->
                header ();
                print_string (Ast_dump.to_string result.file)
            | Tokens ->
                header ();
                List.iter print_endline (Token_dump.lines src result.tokens)
            | Json -> ());
            (* The token view shows what the lexer found; the others show everything. *)
            let diagnostics =
              match mode with
              | Tokens -> result.lex_diagnostics
              | Tree | Json -> Parser.diagnostics result
            in
            Some (src, diagnostics))
      paths
  in
  flush stdout;
  let found = List.filter_map Fun.id results in
  let sources = List.map fst found and diagnostics = List.concat_map snd found in
  Report.print (match mode with Json -> Json | Tree | Tokens -> Human) ~sources diagnostics;
  if List.mem None results || List.exists Diagnostic.is_error diagnostics then 1 else 0
