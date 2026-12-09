(* `mori parse`. With --tokens it lexes each file and prints its tokens to standard
   output and its diagnostics to standard error. The syntax tree arrives in M3. *)

open Mori_diag
open Mori_syntax

(* A file that cannot be read has no source to point into, so it is reported as a
   plain message rather than as a diagnostic with a span. *)
let read path =
  match In_channel.with_open_bin path In_channel.input_all with
  | text -> Ok text
  | exception Sys_error reason -> Error reason

let tokens paths =
  let several = List.length paths > 1 in
  let failed = ref false in
  List.iteri
    (fun id path ->
      match read path with
      | Error reason ->
          Printf.eprintf "mori parse: cannot read %s\n%!" reason;
          failed := true
      | Ok text ->
          let src = Source.make ~id ~path text in
          let tokens, diagnostics = Tokens.all src in
          (* Found order can run backwards, as when a string ends a line before the
             interpolation it holds; readers expect file order. *)
          let diagnostics =
            List.stable_sort
              (fun (a : Diagnostic.t) (b : Diagnostic.t) -> compare a.span.start b.span.start)
              diagnostics
          in
          if several then print_endline ("# " ^ path);
          List.iter print_endline (Token_dump.lines src tokens);
          flush stdout;
          List.iter (fun d -> prerr_string (Render.text ~source:(fun _ -> src) d)) diagnostics;
          flush stderr;
          if List.exists Diagnostic.is_error diagnostics then failed := true)
    paths;
  if !failed then 1 else 0
