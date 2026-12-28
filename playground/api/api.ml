(* The playground's requests (D0142): a JSON object in, a JSON object out. README.md in
   playground/ lists the fields. A program's output is not in the answer: it goes to standard
   output and error as the program runs, which the page's worker sends on as it comes. *)

open Mori_diag
open Mori_driver
open Mori_query
module Pipeline = Mori_interp.Pipeline

type request = {
  op : string;
  file : string;  (** the program's name, which reports and `import` go by *)
  source : string;
  args : string list;
  input : string;
  seed : int64 option;
  modules : (string * string) list;  (** the files an `import` can read, by path *)
  offset : int;  (** where in [source] a question is about, in bytes *)
}

exception Bad_request of string

let request_of_json json =
  let bad field = raise (Bad_request (Printf.sprintf "`%s` is missing or malformed" field)) in
  let fields = match json with `Assoc fields -> fields | _ -> bad "request" in
  let string ?default field =
    match (List.assoc_opt field fields, default) with
    | Some (`String s), _ -> s
    | (None | Some `Null), Some s -> s
    | _ -> bad field
  in
  let args =
    match List.assoc_opt "args" fields with
    | None | Some `Null -> []
    | Some (`List args) -> List.map (function `String s -> s | _ -> bad "args") args
    | Some _ -> bad "args"
  in
  let modules =
    match List.assoc_opt "modules" fields with
    | None | Some `Null -> []
    | Some (`Assoc files) ->
        List.map (function name, `String text -> (name, text) | _ -> bad "modules") files
    | Some _ -> bad "modules"
  in
  let seed =
    match string ~default:"" "seed" with
    | "" -> None
    | text -> (
        match Running.seed_of_string text with Some seed -> Some seed | None -> bad "seed")
  in
  let source = string ~default:"" "source" in
  let offset =
    match List.assoc_opt "offset" fields with
    | None | Some `Null -> 0
    | Some (`Int n) when n >= 0 && n <= String.length source -> n
    | Some _ -> bad "offset"
  in
  {
    op = string "op";
    file = Filename.basename (string ~default:"main.mori" "file");
    source;
    args;
    input = string ~default:"" "input";
    seed;
    modules;
    offset;
  }

(** {1 Answers} *)

(* An answer's diagnostics, as `mori check --json` gives them and as `mori check` prints them. *)
let with_diagnostics ~(sources : Source.t list) diagnostics fields : Yojson.Safe.t =
  let source id =
    match List.find_opt (fun (s : Source.t) -> s.id = id) sources with
    | Some s -> s
    | None -> Ice.fail "Api.with_diagnostics: no source with id %d" id
  in
  let diagnostics = Diagnostic.sort diagnostics in
  let report = String.concat "" (List.map (Render.text ~color:false ~source) diagnostics) in
  `Assoc
    (("diagnostics", `List (List.map (Render_json.diagnostic ~source) diagnostics))
    :: ("report", `String report)
    :: fields)

let text s = [ ("text", `String s) ]

(** {1 Operations} *)

let format r =
  let src = Source.make ~id:0 ~path:r.file r.source in
  match Mori_fmt.Formatter.format src with
  | Ok formatted -> with_diagnostics ~sources:[ src ] [] (text formatted)
  | Error diagnostics -> with_diagnostics ~sources:[ src ] diagnostics []

let checked ?(tests = false) ?comptime ?partial r =
  let read path =
    let path =
      if String.starts_with ~prefix:"./" path then String.sub path 2 (String.length path - 2)
      else path
    in
    List.assoc_opt path r.modules
  in
  Pipeline.check ~prelude:Checked_prelude.fresh ~load:Mori_interp.Eval.load ?comptime ?partial
    ~examples:tests ~read ~root:"." ~first_file:0 ~path:r.file r.source

let check r =
  let c = checked r in
  with_diagnostics ~sources:c.resolved.sources c.diagnostics []

(* Gives [go] the program, once it checks, for the rest of the answer. *)
let lowered ?tests r go =
  let c = checked ?tests r in
  let sources = c.resolved.sources in
  match Pipeline.lower ?tests c with
  | None -> with_diagnostics ~sources c.diagnostics []
  | Some program -> (
      match go program c.resolved with
      | Ok fields -> with_diagnostics ~sources c.diagnostics fields
      | Error more -> with_diagnostics ~sources (c.diagnostics @ more) [])

let offline = "the playground has no network"

(* Runs the program or its tests, unless it calls C, which the playground cannot. *)
let running ?tests r go =
  lowered ?tests r (fun program found ->
      match Mori_interp.No_c.calls ~who:"the playground" program with
      | [] ->
          let code = go program found in
          flush stdout;
          flush stderr;
          (* Let the page suggest Test without having to parse the command's stderr. *)
          let idle =
            match if r.op = "run" then Running.idle found.main else None with
            | Some n -> [ ("idleTests", `Int n) ]
            | None -> []
          in
          Ok (("exit", `Int code) :: idle)
      | refused -> Error refused)

let run ?entropy r =
  running r
    (Running.run ?replay:r.seed ~files:(Mori_interp.Files.in_memory ()) ?entropy ~offline
       ~input:r.input ~path:r.file ~args:r.args)

let test ?entropy r =
  running ~tests:true r (fun program found ->
      let tests =
        Running.tests ?replay:r.seed ~files:(Mori_interp.Files.in_memory ()) ?entropy ~offline
          ~input:r.input ~path:r.file program found
      in
      if Mori_interp.Test_runner.run tests then 0 else 1)

(** {1 Questions about the text}

    An editor asks these while a program is being written, as it asks the language server (D0151).
    So the text may have errors, no code runs, and a bug that only half-typed code meets costs an
    answer, not the page. *)

let asked r source = checked ~comptime:false ~partial:ignore { r with source }

(* What a directory of the request's modules holds, but for the program itself. *)
let entries r dir =
  let inside = if dir = "" then "" else dir ^ "/" in
  let n = String.length inside in
  List.filter_map
    (fun (path, _) ->
      if path = r.file || not (String.starts_with ~prefix:inside path) then None
      else
        let rest = String.sub path n (String.length path - n) in
        match String.index_opt rest '/' with
        | Some i -> Some (String.sub rest 0 i, true)
        | None -> Some (rest, false))
    r.modules
  |> List.sort_uniq compare

let complete r : Yojson.Safe.t =
  let src = Source.make ~id:0 ~path:r.file r.source in
  let found = Complete.at ~check:(asked r) ~entries:(entries r) src ~offset:r.offset in
  let item (i : Complete.item) =
    `Assoc
      ([ ("text", `String i.text); ("detail", `String i.detail); ("docs", `String i.docs) ]
      @ if i.calls then [ ("calls", `Bool true) ] else [])
  in
  `Assoc [ ("start", `Int found.replace.start); ("items", `List (List.map item found.items)) ]

let hover r : Yojson.Safe.t =
  match Query.summary_at (asked r r.source) ~offset:r.offset with
  | None -> `Assoc []
  | Some { span; code; docs } ->
      `Assoc
        [
          ("start", `Int span.start);
          ("end", `Int span.stop);
          ("code", `String code);
          ("docs", `String docs);
        ]

let answer ?entropy r =
  let path = r.file in
  match r.op with
  | "version" -> `Assoc [ ("version", `String Build_info.version) ]
  | "format" -> format r
  | "check" -> check r
  | "complete" -> complete r
  | "hover" -> hover r
  | "run" -> run ?entropy r
  | "test" -> test ?entropy r
  | "core" -> lowered r (fun program found -> Ok (text (Views.core program found)))
  | "nir" -> lowered r (fun program found -> Result.map text (Views.nir ~path program found))
  | "c" ->
      lowered r (fun program found -> Result.map text (Views.c ~release:false ~path program found))
  | op -> raise (Bad_request (Printf.sprintf "there is no operation `%s`" op))

(** Answers the request in [json]. A request that is no request, or one that meets a bug in Mori,
    gets an [error] and nothing else. [entropy] is what `env.random` draws from, where the system
    has no device for it, as a browser has not. *)
let handle ?entropy json =
  let answer =
    match answer ?entropy (request_of_json (Yojson.Safe.from_string json)) with
    | answer -> answer
    | exception Bad_request why -> `Assoc [ ("error", `String why) ]
    | exception Yojson.Json_error why -> `Assoc [ ("error", `String why) ]
    | exception Out_of_memory -> `Assoc [ ("error", `String "out of memory") ]
    | exception e -> `Assoc [ ("error", `String (Printexc.to_string e)) ]
  in
  Yojson.Safe.to_string answer
