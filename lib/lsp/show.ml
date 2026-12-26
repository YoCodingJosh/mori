(* Mori's answers as the protocol's JSON. *)

open Mori_diag
open Mori_query

type json = Yojson.Safe.t

let error_page (code : Codes.t) =
  Printf.sprintf "https://github.com/YoCodingJosh/mori/blob/main/docs/errors/%s.md" code.id

let severity : Diagnostic.severity -> int = function Error -> 1 | Warning -> 2 | Hole -> 3

(* All that `mori check` prints around the source it shows, since an editor shows one text. *)
let message (d : Diagnostic.t) =
  String.concat "\n"
    ((d.message :: Option.to_list d.span_label)
    @ List.map (fun (heading, text) -> heading ^ ": " ^ text) d.details
    @ List.map (fun note -> "note: " ^ note) d.notes)

(** [d] in [src], where [locate] gives the URI and source of a span's file. *)
let diagnostic encoding ~locate src (d : Diagnostic.t) : json =
  let related (l : Diagnostic.label) =
    Option.map
      (fun (uri, src) : json ->
        `Assoc
          [
            ( "location",
              `Assoc [ ("uri", `String uri); ("range", Position.range encoding src l.label_span) ]
            );
            ("message", `String l.text);
          ])
      (locate l.label_span)
  in
  `Assoc
    [
      ("range", Position.range encoding src d.span);
      ("severity", `Int (severity d.severity));
      ("code", `String d.code.id);
      ("codeDescription", `Assoc [ ("href", `String (error_page d.code)) ]);
      ("source", `String "mori");
      ("message", `String (message d));
      ("relatedInformation", `List (List.filter_map related d.labels));
    ]

let location encoding ~uri src span : json =
  `Assoc [ ("uri", `String uri); ("range", Position.range encoding src span) ]

(* Edits as the protocol has them: a list for each file, by its URI. *)
let changes edits : json =
  let uris = List.sort_uniq String.compare (List.map fst edits) in
  let of_uri uri = List.filter_map (fun (u, e) -> if u = uri then Some e else None) edits in
  `Assoc [ ("changes", `Assoc (List.map (fun u -> (u, `List (of_uri u))) uris)) ]

(** A rename's edits, where [source] gives a file's text. *)
let renaming encoding ~source edits : json =
  let edit (e : Rename.edit) =
    Option.map
      (fun src ->
        ( Uri.of_path e.path,
          (`Assoc [ ("range", Position.range encoding src e.span); ("newText", `String e.text) ]
            : json) ))
      (source e.path)
  in
  changes (List.filter_map edit edits)

(** A fix as an edit of files; [None] when it would change one that [locate] does not give. *)
let workspace_edit encoding ~locate (fix : Diagnostic.fix) : json option =
  let edit (e : Diagnostic.edit) =
    Option.map
      (fun (uri, src) ->
        ( uri,
          (`Assoc
             [ ("range", Position.range encoding src e.span); ("newText", `String e.replacement) ]
            : json) ))
      (locate e.span)
  in
  let edits = List.filter_map edit fix.edits in
  if List.length edits < List.length fix.edits then None else Some (changes edits)

(* [docs] with its examples (D0040) as code, each value a comment under what gives it. As they are
   written, an editor would take an example for a quotation and run the value into it. *)
let examples_as_code docs =
  let example line =
    let line = String.trim line in
    if String.starts_with ~prefix:">" line then
      Some (String.trim (String.sub line 1 (String.length line - 1)))
    else None
  in
  let rec go ~inside = function
    | line :: value :: rest when Option.is_some (example line) && Option.is_none (example value) ->
        let shown = [ Option.get (example line); "// " ^ String.trim value ] in
        (if inside then shown else "```mori" :: shown) @ go ~inside:true rest
    | rest when inside -> "```" :: go ~inside:false rest
    | line :: rest -> line :: go ~inside rest
    | [] -> []
  in
  String.concat "\n" (go ~inside:false (String.split_on_char '\n' docs))

let markdown text : json = `Assoc [ ("kind", `String "markdown"); ("value", `String text) ]

let hover encoding src (s : Query.summary) : json =
  let code = Printf.sprintf "```mori\n%s\n```" s.code in
  let value = if s.docs = "" then code else code ^ "\n\n" ^ examples_as_code s.docs in
  `Assoc [ ("contents", markdown value); ("range", Position.range encoding src s.span) ]

(* The protocol's CompletionItemKind. *)
let completion_kind : Complete.kind -> int = function
  | Method -> 2
  | Function -> 3
  | Constructor -> 20
  | Field | Label -> 5
  | Variable -> 6
  | Type -> 7
  | Actor -> 7
  | Protocol -> 8
  | Module -> 9
  | Keyword -> 14
  | Folder -> 19
  | Constant -> 21
  | Record -> 22

let completion encoding src (c : Complete.t) : json =
  let range = Position.range encoding src c.replace in
  let item (i : Complete.item) : json =
    let some name value = if value = "" then [] else [ (name, value) ] in
    `Assoc
      ([
         ("label", `String (String.trim i.text));
         ("kind", `Int (completion_kind i.kind));
         ("sortText", `String (Printf.sprintf "%d%s" i.rank i.text));
         ("textEdit", `Assoc [ ("range", range); ("newText", `String i.text) ]);
       ]
      @ List.map (fun (name, text) -> (name, `String text)) (some "detail" i.detail)
      @ List.map
          (fun (name, text) -> (name, markdown text))
          (some "documentation" (examples_as_code i.docs)))
  in
  `Assoc [ ("isIncomplete", `Bool false); ("items", `List (List.map item c.items)) ]

(* A parameter is named by where it is in the signature's text, always in UTF-16 units. *)
let signatures (s : Signatures.t) : json =
  let signature (s : Signatures.signature) : json =
    let { Declaration.text; docs; params; _ } = s.declaration in
    let at bytes = `Int (Position.units Utf16 text (min bytes (String.length text))) in
    let param (start, stop) : json = `Assoc [ ("label", `List [ at start; at stop ]) ] in
    (* Past the last parameter means that none is being written. *)
    let active = Option.value s.param ~default:(List.length params) in
    `Assoc
      ([ ("label", `String text); ("parameters", `List (List.map param params)) ]
      @ [ ("activeParameter", `Int active) ]
      @ if docs = "" then [] else [ ("documentation", markdown docs) ])
  in
  let active = List.nth s.signatures s.active in
  `Assoc
    [
      ("signatures", `List (List.map signature s.signatures));
      ("activeSignature", `Int s.active);
      ( "activeParameter",
        `Int (Option.value active.param ~default:(List.length active.declaration.params)) );
    ]

(* The protocol's SymbolKind. *)
let symbol_kind : Outline.kind -> int = function
  | Function -> 12
  | Method -> 6
  | Record -> 23
  | Sum -> 10
  | Type -> 5
  | Variant -> 22
  | Field -> 8
  | Protocol -> 11
  | Actor -> 5
  | Implementation -> 19
  | Constant -> 14
  | Test -> 12
  | Library -> 2

let rec symbol encoding src (o : Outline.t) : json =
  `Assoc
    [
      ("name", `String o.title);
      ("kind", `Int (symbol_kind o.kind));
      ("range", Position.range encoding src o.span);
      ("selectionRange", Position.range encoding src o.name);
      ("children", `List (List.map (symbol encoding src) o.children));
    ]

(** The edits that turn [src] into [text]: one, of the lines from the first that differs to the
    last, so that an editor keeps its cursor and folds elsewhere. *)
let rewrite encoding (src : Source.t) text : json =
  let old = src.text in
  let n = String.length old and m = String.length text in
  if old = text then `List []
  else
    let rec same_start i = if i < min n m && old.[i] = text.[i] then same_start (i + 1) else i in
    let line_start i =
      match if i = 0 then None else String.rindex_from_opt old (i - 1) '\n' with
      | Some newline -> newline + 1
      | None -> 0
    in
    let start = line_start (same_start 0) in
    let rec same_end k =
      if k < min n m - start && old.[n - k - 1] = text.[m - k - 1] then same_end (k + 1) else k
    in
    (* The end starts a line too, so back up to just after a newline. *)
    let rec at_line k =
      if k = 0 || (n - k > start && old.[n - k - 1] = '\n' && text.[m - k - 1] = '\n') then k
      else at_line (k - 1)
    in
    let kept = at_line (same_end 0) in
    `List
      [
        `Assoc
          [
            ("range", Position.range encoding src (Span.make ~file:src.id ~start ~stop:(n - kept)));
            ("newText", `String (String.sub text start (m - kept - start)));
          ];
      ]
