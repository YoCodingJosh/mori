(* Plain-text rendering, one line per diagnostic with its notes and fixes below.
   M3 replaces this with source snippets, carets and color. *)

let severity_name : Diagnostic.severity -> string = function
  | Error -> "error"
  | Warning -> "warning"

(** [text ~source d] renders [d]; [source] finds the file a span points into. *)
let text ~(source : int -> Source.t) (d : Diagnostic.t) =
  let src = source d.span.file in
  let { Source.line; column } = Source.position src d.span.start in
  let buf = Buffer.create 80 in
  Printf.bprintf buf "%s:%d:%d: %s[%s]: %s\n" src.path line column (severity_name d.severity)
    d.code.id d.message;
  List.iter (fun note -> Printf.bprintf buf "  note: %s\n" note) d.notes;
  List.iter (fun (fix : Diagnostic.fix) -> Printf.bprintf buf "  help: %s\n" fix.title) d.fixes;
  Buffer.contents buf
