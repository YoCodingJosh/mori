(* How the CLI shows diagnostics: in the human form on standard error, with color
   when that is a terminal, or as a JSON array on standard output for tools. *)

open Mori_diag

type format = Human | Json

(* NO_COLOR (https://no-color.org) and a dumb terminal both turn color off. *)
let color_wanted () =
  Unix.isatty Unix.stderr
  && Sys.getenv_opt "NO_COLOR" = None
  && Sys.getenv_opt "TERM" <> Some "dumb"

(** Prints [diagnostics], whose spans point into [sources], in file order. *)
let print format ~(sources : Source.t list) diagnostics =
  let source id =
    match List.find_opt (fun (s : Source.t) -> s.id = id) sources with
    | Some s -> s
    | None -> Ice.fail "Report.print: no source with id %d" id
  in
  let diagnostics = Diagnostic.sort diagnostics in
  match format with
  | Json -> print_string (Render_json.text ~source diagnostics)
  | Human ->
      let color = color_wanted () in
      List.iter (fun d -> prerr_string (Render.text ~color ~source d)) diagnostics;
      if color then prerr_string (Render.explain diagnostics);
      flush stderr

(* A file that cannot be read has no source to point into, so it is reported as a
   plain message rather than as a diagnostic with a span. *)
let read ~command path =
  match In_channel.with_open_bin path In_channel.input_all with
  | text -> Some text
  | exception Sys_error reason ->
      Printf.eprintf "mori %s: cannot read %s\n%!" command reason;
      None
