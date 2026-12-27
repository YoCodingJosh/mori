(* The JSON form of diagnostics, for agents and editors. docs/diagnostics.md
   documents the schema, which stays stable: fields may be added, never renamed or
   removed. *)

let position src offset : Yojson.Safe.t =
  let { Source.line; column } = Source.position src offset in
  `Assoc [ ("offset", `Int offset); ("line", `Int line); ("column", `Int column) ]

let span src (s : Span.t) : Yojson.Safe.t =
  `Assoc [ ("start", position src s.start); ("end", position src s.stop) ]

let diagnostic ~(source : int -> Source.t) (d : Diagnostic.t) : Yojson.Safe.t =
  let src = source d.span.file in
  let label (l : Diagnostic.label) =
    let lsrc = source l.label_span.file in
    `Assoc
      [ ("file", `String lsrc.path); ("span", span lsrc l.label_span); ("message", `String l.text) ]
  in
  let edit (e : Diagnostic.edit) =
    let esrc = source e.span.file in
    `Assoc
      [
        ("file", `String esrc.path);
        ("span", span esrc e.span);
        ("replacement", `String e.replacement);
      ]
  in
  let fix (f : Diagnostic.fix) =
    `Assoc [ ("title", `String f.title); ("edits", `List (List.map edit f.edits)) ]
  in
  `Assoc
    [
      ("code", `String d.code.id);
      ("title", `String d.code.title);
      ("page", `String (Codes.page d.code));
      ("severity", `String (Render.severity_name d.severity));
      ("message", `String d.message);
      ("file", `String src.path);
      ("span", span src d.span);
      ("label", match d.span_label with Some t -> `String t | None -> `Null);
      ("labels", `List (List.map label d.labels));
      ( "details",
        `List
          (List.map
             (fun (heading, text) ->
               `Assoc [ ("heading", `String heading); ("text", `String text) ])
             d.details) );
      ("notes", `List (List.map (fun n -> `String n) d.notes));
      ("fixes", `List (List.map fix d.fixes));
    ]

(** A JSON array of [ds], pretty-printed, ending in a newline. *)
let text ~source ds = Yojson.Safe.pretty_to_string (`List (List.map (diagnostic ~source) ds)) ^ "\n"
