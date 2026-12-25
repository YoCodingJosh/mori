(* The server: takes a message, and gives the messages to send back. It does no input or output
   of its own but reading the files that documents import, so tests talk to it directly.

   Messages that change documents only mark them. [settle] checks what changed and gives its
   diagnostics, which bin/lsp_command.ml asks for when no message is waiting, so a burst of
   edits is checked once. *)

open Mori_diag
open Mori_query
module D = Documents
module Resolver = Mori_resolve.Resolver

type json = Yojson.Safe.t
type phase = New | Running | Shut_down

type t = {
  documents : D.t;
  version : string;
  std_file : string -> string -> string option;
      (** where a copy of a standard module's source is, by its name and text, to open it *)
  mutable phase : phase;
  mutable encoding : Position.encoding;
  mutable folders : string list;  (** the directories the editor has open *)
  mutable published : (string * json) list;
      (** by URI, the diagnostics the editor shows, but for the URIs that have none *)
  mutable exit : int option;  (** set once the editor asks the server to end *)
}

let create ?(is_std = fun _ -> false) ?(std_file = fun _ _ -> None) ?(log = ignore) ~version () =
  {
    documents = D.create ~is_std ~log;
    version;
    std_file;
    phase = New;
    encoding = Utf16;
    folders = [];
    published = [];
    exit = None;
  }

(** {1 Reading messages} *)

exception Bad_params of string

exception Cannot of string
(** Why a request that is well formed cannot be done, for the reader. *)

let member name : json -> json = function
  | `Assoc fields -> Option.value (List.assoc_opt name fields) ~default:`Null
  | _ -> `Null

let path names json = List.fold_left (fun json name -> member name json) json names

let string names json =
  match path names json with
  | `String s -> s
  | _ -> raise (Bad_params (String.concat "." names ^ " should be a string"))

let int names json =
  match path names json with
  | `Int n when n >= 0 -> n
  | _ -> raise (Bad_params (String.concat "." names ^ " should be a number from 0"))

let position names json = (int (names @ [ "line" ]) json, int (names @ [ "character" ]) json)

(** {1 Files} *)

let std_prefix = "stdlib/"

(** The URI and source of [span]'s file, if an editor can open it. *)
let locate t (d : D.document) (r : Resolver.result) (span : Span.t) =
  if span.file = r.main.src.id then Some (d.uri, r.main.src)
  else
    Option.bind (Query.place_of r span) (fun { src; _ } ->
        if String.starts_with ~prefix:std_prefix src.path then
          let n = String.length std_prefix in
          let name = String.sub src.path n (String.length src.path - n) in
          Option.map (fun path -> (Uri.of_path path, src)) (t.std_file name src.text)
        else Some (Uri.of_path src.path, src))

(* The same, but only for files whose text is the reader's to change. *)
let locate_own t d (r : Resolver.result) span =
  match Query.place_of r span with
  | Some { src; _ } when String.starts_with ~prefix:std_prefix src.path -> None
  | Some _ | None -> locate t d r span

(** {1 Diagnostics} *)

(* A manifest's fixes and labels are all in it. [d] is the manifest, or a program of its project. *)
let locate_in_manifest (d : D.document) (m : D.manifest) _ =
  Some ((if D.is_manifest d then d.uri else Uri.of_path m.source.path), m.source)

(* The mistakes in the `mori.toml` of [d]'s project, which may be [d] itself (D0150). *)
let mistakes_of t (d : D.document) =
  match D.manifest t.documents d with
  | None -> []
  | Some m ->
      let locate = locate_in_manifest d m in
      List.filter_map
        (fun (x : Diagnostic.t) ->
          Option.map
            (fun (uri, src) -> (uri, Show.diagnostic t.encoding ~locate src x))
            (locate x.span))
        m.mistakes

(* What checking [d] found, as (URI, diagnostic) pairs. An imported file's are the import's. *)
let diagnostics_of t (d : D.document) =
  mistakes_of t d
  @
  match D.checked t.documents d with
  | None -> []
  | Some c ->
      let r = c.resolved in
      let locate = locate t d r in
      List.map
        (fun (diagnostic : Diagnostic.t) ->
          match locate diagnostic.span with
          | Some (uri, src) -> (uri, Show.diagnostic t.encoding ~locate src diagnostic)
          | None ->
              Ice.fail "Server.diagnostics_of: %s is in no file an editor can open"
                diagnostic.code.id)
        c.diagnostics

(* The same, but a bug in Mori that a document meets leaves it without diagnostics, rather than
   every document without a server. *)
let found t (d : D.document) =
  try diagnostics_of t d
  with e ->
    t.documents.log (Printf.sprintf "%s: %s" d.uri (Printexc.to_string e));
    []

let publish uri version diagnostics : json =
  let version = match version with Some v -> [ ("version", `Int v) ] | None -> [] in
  `Assoc
    [
      ("jsonrpc", `String "2.0");
      ("method", `String "textDocument/publishDiagnostics");
      ("params", `Assoc ((("uri", `String uri) :: version) @ [ ("diagnostics", diagnostics) ]));
    ]

(** Checks the documents that changed, and gives the diagnostics that did. *)
let settle t =
  if D.stale t.documents = [] && t.published = [] then []
  else
    let documents = D.all t.documents in
    let all = List.map (fun (d : D.document) -> (d, found t d)) documents in
    (* An open document's own check says what is wrong with it; what imports it would only
       repeat that. *)
    let is_open uri = Option.is_some (D.find t.documents uri) in
    let shown =
      List.concat_map
        (fun ((d : D.document), found) ->
          List.filter (fun (uri, _) -> uri = d.uri || not (is_open uri)) found)
        all
    in
    let uris = List.sort_uniq String.compare (List.map fst shown) in
    let next =
      List.map
        (fun uri ->
          let add seen (u, d) = if u = uri && not (List.mem d seen) then d :: seen else seen in
          (uri, (`List (List.rev (List.fold_left add [] shown)) : json)))
        uris
    in
    let version uri = Option.bind (D.find t.documents uri) (fun (d : D.document) -> d.version) in
    let changed =
      List.filter (fun (uri, ds) -> List.assoc_opt uri t.published <> Some ds) next
      |> List.map (fun (uri, ds) -> publish uri (version uri) ds)
    in
    let cleared =
      List.filter (fun (uri, _) -> not (List.mem_assoc uri next)) t.published
      |> List.map (fun (uri, _) -> publish uri (version uri) (`List []))
    in
    t.published <- next;
    changed @ cleared

(** {1 Requests} *)

let document t params =
  let uri = string [ "textDocument"; "uri" ] params in
  match D.find t.documents uri with
  | Some d -> d
  | None -> raise (Bad_params (uri ^ " is not open"))

(* Answers about the checked program and the offset a request points at. *)
let at_position t params answer : json =
  let d = document t params in
  match D.checked t.documents d with
  | None -> `Null
  | Some c ->
      let offset =
        Position.to_offset t.encoding c.resolved.main.src (position [ "position" ] params)
      in
      answer d c offset

let hover t params =
  at_position t params (fun _ c offset ->
      match Query.summary_at c ~offset with
      | Some summary -> Show.hover t.encoding c.resolved.main.src summary
      | None -> `Null)

let definition t params =
  at_position t params (fun d c offset ->
      let location meaning =
        Option.bind (Query.definition c meaning) (fun { span; _ } ->
            Option.map
              (fun (uri, src) : json ->
                `Assoc [ ("uri", `String uri); ("range", Position.range t.encoding src span) ])
              (locate t d c.resolved span))
      in
      `List (List.filter_map location (Query.meanings_at c ~offset)))

(* Answers about the text of a program. A `mori.toml` is not Mori code, so it has no answer. *)
let about_program t params answer : json =
  let d = document t params in
  if D.is_manifest d then `Null else answer d

(* Asks [answer] about the name at the position, in every program that may use it. A document in no
   file is no program that others can import, and Mori's own source is not the reader's. *)
let everywhere t params answer : json =
  about_program t params @@ fun d ->
  match d.path with
  | Some path when not (t.documents.is_std path) ->
      let src = D.source d in
      let offset = Position.to_offset t.encoding src (position [ "position" ] params) in
      answer src (D.workspace t.documents ~folders:t.folders) ~path ~offset
  | Some _ | None -> `Null

let references t params =
  let declares = path [ "context"; "includeDeclaration" ] params <> `Bool false in
  everywhere t params (fun _ ws ~path ~offset ->
      match References.at ws ~path ~offset with
      | None -> `Null
      | Some found ->
          let location (m : Mentions.mention) =
            if m.declares && not declares then None
            else
              Option.map
                (fun src -> Show.location t.encoding ~uri:(Uri.of_path m.path) src m.span)
                (References.source found m.path)
          in
          `List (List.filter_map location (References.places found)))

let or_refuse f = try f () with Rename.Refused why -> raise (Cannot why)

let prepare_rename t params =
  everywhere t params (fun src ws ~path ~offset ->
      match or_refuse (fun () -> Rename.target ws ~path ~offset) with
      | None -> `Null
      | Some (found, span) ->
          `Assoc
            [ ("range", Position.range t.encoding src span); ("placeholder", `String found.name) ])

let rename t params =
  let name = string [ "newName" ] params in
  everywhere t params (fun _ ws ~path ~offset ->
      match or_refuse (fun () -> Rename.edits ws ~path ~offset name) with
      | None -> `Null
      | Some edits ->
          Show.renaming t.encoding
            ~source:(fun path -> Option.map (Source.make ~id:0 ~path) (ws.read path))
            edits)

(* What fits at the cursor. The text is checked again with a stand-in for the name there
   (D0145), so this needs no check of the document itself. *)
let completion t params : json =
  about_program t params @@ fun d ->
  let src = D.source d in
  let offset = Position.to_offset t.encoding src (position [ "position" ] params) in
  Complete.at ~check:(D.check_text t.documents d) ~entries:(D.entries d) src ~offset
  |> Show.completion t.encoding src

let signature_help t params =
  at_position t params (fun _ c offset ->
      match Signatures.at c ~offset with
      | Some signatures -> Show.signatures signatures
      | None -> `Null)

let symbols t params : json =
  about_program t params @@ fun d ->
  let src = D.source d in
  `List (List.map (Show.symbol t.encoding src) (Outline.of_source src))

(* A file with errors is left as it is: its diagnostics already say why. *)
let formatting t params : json =
  about_program t params @@ fun d ->
  let src = D.source d in
  match Mori_fmt.Formatter.format src with
  | Ok text -> Show.rewrite t.encoding src text
  | Error _ -> `Null

(* The fixes of those of [diagnostics] in [src] that touch the range. [locate_own] finds only the
   files that a fix may change. *)
let fixes t params ~locate ~locate_own (src : Source.t) diagnostics : json =
  let edge name = Position.to_offset t.encoding src (position [ "range"; name ] params) in
  let start = edge "start" and stop = edge "end" in
  let touches (x : Diagnostic.t) =
    x.span.file = src.id && x.span.start <= stop && start <= x.span.stop
  in
  let actions (x : Diagnostic.t) =
    List.filter_map
      (fun (fix : Diagnostic.fix) ->
        Option.map
          (fun edit : json ->
            `Assoc
              [
                ("title", `String fix.title);
                ("kind", `String "quickfix");
                ("diagnostics", `List [ Show.diagnostic t.encoding ~locate src x ]);
                ("isPreferred", `Bool (List.length x.fixes = 1));
                ("edit", edit);
              ])
          (Show.workspace_edit t.encoding ~locate:locate_own fix))
      x.fixes
  in
  `List (List.concat_map actions (List.filter touches diagnostics))

let code_actions t params : json =
  let d = document t params in
  match (D.checked t.documents d, D.manifest t.documents d) with
  | Some { resolved = r; diagnostics; _ }, _ ->
      fixes t params ~locate:(locate t d r) ~locate_own:(locate_own t d r) r.main.src diagnostics
  | None, Some m ->
      let locate = locate_in_manifest d m in
      fixes t params ~locate ~locate_own:locate m.source m.mistakes
  | None, None -> `List []

(* The directories an editor has open, as newer editors and older ones say it. *)
let folders params =
  let uris =
    match (member "workspaceFolders" params, member "rootUri" params) with
    | `List (_ :: _ as folders), _ -> List.map (member "uri") folders
    | _, uri -> [ uri ]
  in
  List.filter_map (function `String uri -> Uri.to_path uri | _ -> None) uris

let initialize t params : json =
  let offered =
    match path [ "capabilities"; "general"; "positionEncodings" ] params with
    | `List names -> names
    | _ -> []
  in
  t.encoding <- (if List.mem (`String "utf-8") offered then Utf8 else Utf16);
  t.phase <- Running;
  t.folders <- folders params;
  `Assoc
    [
      ( "capabilities",
        `Assoc
          [
            ("positionEncoding", `String (Position.name t.encoding));
            (* An edit sends the whole document, which costs less than checking it. *)
            ( "textDocumentSync",
              `Assoc [ ("openClose", `Bool true); ("change", `Int 1); ("save", `Bool true) ] );
            ("hoverProvider", `Bool true);
            ("definitionProvider", `Bool true);
            ("referencesProvider", `Bool true);
            ("renameProvider", `Assoc [ ("prepareProvider", `Bool true) ]);
            ( "completionProvider",
              `Assoc [ ("triggerCharacters", `List [ `String "."; `String "/" ]) ] );
            ( "signatureHelpProvider",
              `Assoc [ ("triggerCharacters", `List [ `String "("; `String "," ]) ] );
            ("documentSymbolProvider", `Bool true);
            ("documentFormattingProvider", `Bool true);
            ("codeActionProvider", `Assoc [ ("codeActionKinds", `List [ `String "quickfix" ]) ]);
          ] );
      ("serverInfo", `Assoc [ ("name", `String "mori"); ("version", `String t.version) ]);
    ]

(* What answers the request [name], if anything does. *)
let request t name : (json -> json) option =
  match name with
  | "textDocument/hover" -> Some (hover t)
  | "textDocument/definition" -> Some (definition t)
  | "textDocument/references" -> Some (references t)
  | "textDocument/prepareRename" -> Some (prepare_rename t)
  | "textDocument/rename" -> Some (rename t)
  | "textDocument/completion" -> Some (completion t)
  | "textDocument/signatureHelp" -> Some (signature_help t)
  | "textDocument/documentSymbol" -> Some (symbols t)
  | "textDocument/formatting" -> Some (formatting t)
  | "textDocument/codeAction" -> Some (code_actions t)
  | "shutdown" ->
      Some
        (fun _ ->
          t.phase <- Shut_down;
          `Null)
  | _ -> None

(** {1 Notifications} *)

(* The last change is the document's whole text. *)
let changed_text params =
  match path [ "contentChanges" ] params with
  | `List (_ :: _ as changes) -> string [ "text" ] (List.nth changes (List.length changes - 1))
  | _ -> raise (Bad_params "contentChanges should have a change")

let notification t name params =
  let uri () = string [ "textDocument"; "uri" ] params in
  let version () =
    match path [ "textDocument"; "version" ] params with `Int v -> Some v | _ -> None
  in
  match name with
  | "textDocument/didOpen" ->
      D.set t.documents (uri ()) ~version:(version ()) (string [ "textDocument"; "text" ] params)
  | "textDocument/didChange" ->
      D.set t.documents (uri ()) ~version:(version ()) (changed_text params)
  | "textDocument/didClose" -> D.close t.documents (uri ())
  (* Not every editor watches the disk, and imports follow the saved `mori.toml`. *)
  | "textDocument/didSave" -> Option.iter (D.touched t.documents) (Uri.to_path (uri ()))
  | "workspace/didChangeWatchedFiles" -> (
      match path [ "changes" ] params with
      | `List changes ->
          List.iter
            (fun change ->
              Option.iter (D.touched t.documents) (Uri.to_path (string [ "uri" ] change)))
            changes
      | _ -> raise (Bad_params "changes should be a list"))
  (* `initialized`, `$/cancelRequest` and whatever else an editor tells need nothing done. *)
  | _ -> ()

(** {1 Messages} *)

let reply id result : json = `Assoc [ ("jsonrpc", `String "2.0"); ("id", id); ("result", result) ]

let refuse id code message : json =
  `Assoc
    [
      ("jsonrpc", `String "2.0");
      ("id", id);
      ("error", `Assoc [ ("code", `Int code); ("message", `String message) ]);
    ]

let answer t id name params =
  match (t.phase, name) with
  | New, "initialize" -> reply id (initialize t params)
  | New, _ -> refuse id (-32002) "the server is not initialized"
  | Shut_down, _ -> refuse id (-32600) "the server is shutting down"
  | Running, _ -> (
      match request t name with
      | None -> refuse id (-32601) (Printf.sprintf "mori lsp has no `%s`" name)
      | Some answer -> reply id (answer params))

(** Takes one message's JSON text, and gives the messages to send for it. A bug in Mori fails the
    request that met it, not the server. *)
let handle t text : json list =
  match Yojson.Safe.from_string text with
  | exception Yojson.Json_error why -> [ refuse `Null (-32700) why ]
  | message -> (
      let params = member "params" message in
      match (member "id" message, member "method" message) with
      | `Null, `String "exit" ->
          t.exit <- Some (match t.phase with Shut_down -> 0 | New | Running -> 1);
          []
      | `Null, `String name -> (
          match if t.phase = Running then notification t name params with
          | () -> []
          | exception Bad_params why ->
              t.documents.log (Printf.sprintf "%s: %s" name why);
              [])
      | id, `String name -> (
          match answer t id name params with
          | reply -> [ reply ]
          | exception Bad_params why -> [ refuse id (-32602) why ]
          | exception Cannot why -> [ refuse id (-32803) why ]
          | exception e -> [ refuse id (-32603) (Printexc.to_string e) ])
      (* An answer to a request, of which this server makes none. *)
      | _, _ -> [])
