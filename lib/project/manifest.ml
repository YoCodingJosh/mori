(* What `mori.toml` says of a package (D0147) and of those it depends on (D0149). *)

open Mori_diag

let file = "mori.toml"

type source =
  | Git of { url : string; version : Version.t }  (** a repository, and the lowest version to use *)
  | Folder of string  (** another project's directory, from the one the manifest is in *)

type dependency = { name : string; source : source; span : Span.t  (** its value *) }

type t = {
  name : string;
  version : Version.t;
  uses : Mori_resolve.Package.use list;
  dependencies : dependency list;
}

(** {1 Names and versions} *)

(* An import will start with a package's name, so it is written as one: a lowercase name that is no
   keyword. *)
let is_name name =
  name <> ""
  && Mori_syntax.Chars.is_lower name.[0]
  && String.for_all (fun c -> Mori_syntax.Chars.(is_lower c || is_digit c || c = '_')) name
  && Option.is_none (Mori_syntax.Token.keyword_of_string name)
  && name <> "std"

let name_rule =
  "a package's name starts with a lowercase letter, has only lowercase letters, digits and `_`, \
   and is no keyword"

(** A name like [name] that a package could have. *)
let similar_name name =
  let like = function
    | 'A' .. 'Z' as c -> Char.lowercase_ascii c
    | '-' | ' ' | '.' -> '_'
    | c -> c
  in
  let name = String.map like name in
  if is_name name then Some name else None

(** Why [url] is not a repository to get a package from. Another package's manifest may have written
    it, so only the addresses that git reads over a safe connection, or from a file, are taken. *)
let refused_url url =
  let starts prefix = String.starts_with ~prefix url in
  let plain c = Char.code c > 32 && Char.code c < 127 in
  let host = List.nth_opt (String.split_on_char '/' url) 2 in
  if not (String.for_all plain url) then Some "it has a space or another character no address has"
  else if starts "https://" then
    if Option.fold ~none:false ~some:(fun h -> String.contains h '@') host then
      Some "it has a user or password in it, which `mori.toml` would show to everyone"
    else None
  else if starts "ssh://" || starts "file:///" then None
  else
    match (String.index_opt url '@', String.index_opt url ':') with
    | Some at, Some colon
      when at > 0 && at < colon
           && url.[0] <> '-'
           && not (String.contains (String.sub url 0 colon) '/') ->
        None
    | _ -> Some "it should start with `https://`, `ssh://`, `file:///` or `git@host:`"

(** {1 Reading} *)

let keys = [ "name"; "version"; "uses" ]

let quoted names =
  match List.rev_map (Printf.sprintf "`%s`") names with
  | [] -> ""
  | [ one ] -> one
  | last :: rest -> String.concat ", " (List.rev rest) ^ " and " ^ last

let error ?label ?notes ?fixes span message =
  Diagnostic.error ?label ?notes ?fixes Codes.manifest span message

let unknown ~what ~known name span =
  let suggestion = Mori_resolve.Suggest.closest name known in
  error span
    (Printf.sprintf "`mori.toml` has no %s `%s`" what name)
    ?label:(Option.map (Printf.sprintf "did you mean `%s`?") suggestion)
    ~fixes:
      (Option.to_list
         (Option.map
            (fun s -> Diagnostic.fix (Printf.sprintf "use `%s`" s) [ Diagnostic.replace span s ])
            suggestion))
    ~notes:[ Printf.sprintf "it may have %s" (quoted known) ]

let wrong_name span name =
  if is_name name then None
  else
    let fixes =
      Option.to_list
        (Option.map
           (fun s ->
             Diagnostic.fix (Printf.sprintf "name it `%s`" s)
               [ Diagnostic.replace span (Printf.sprintf "\"%s\"" s) ])
           (similar_name name))
    in
    Some (error span (Printf.sprintf "`%s` cannot name a package" name) ~notes:[ name_rule ] ~fixes)

let read_name span name = match wrong_name span name with None -> Ok name | Some d -> Error [ d ]

let read_version span text =
  match Version.of_string text with
  | Some v -> Ok v
  | None ->
      Error
        [
          error span
            (Printf.sprintf "`%s` is not a version" text)
            ~notes:[ "a version is three numbers, as `1.2.0`" ];
        ]

let problems = function Ok _ -> [] | Error ds -> ds

(* The string that [entries] have under [key], read by [read]. [lacking] is what to report without
   one. *)
let string_field (entries : Toml.entry list) key ~lacking read =
  match List.find_opt (fun (e : Toml.entry) -> e.key = key) entries with
  | None -> Error lacking
  | Some { value = { value = String text; span }; _ } -> read span text
  | Some { value = { value = List _ | Table _; span }; _ } ->
      Error [ error span (Printf.sprintf "`%s` should be a string" key) ]

let unknown_keys ~known (entries : Toml.entry list) =
  List.filter_map
    (fun (e : Toml.entry) ->
      if List.mem e.key known then None else Some (unknown ~what:"key" ~known e.key e.key_span))
    entries

let read_uses (entries : Toml.entry list) =
  let one (v : Toml.value) =
    match v.value with
    | String text -> (
        match Mori_resolve.Package.use_of_name text with
        | Some use -> Either.Left use
        | None ->
            Right
              (error v.span
                 (Printf.sprintf "a package cannot use `%s`" text)
                 ~notes:[ "`uses` may have \"ffi\", for code that calls C, and \"unsafe\"" ]))
    | List _ | Table _ -> Right (error v.span "`uses` lists strings")
  in
  match List.find_opt (fun (e : Toml.entry) -> e.key = "uses") entries with
  | None -> Ok []
  | Some { value = { value = List vs; _ }; _ } -> (
      match List.partition_map one vs with
      | uses, [] -> Ok (List.sort_uniq compare uses)
      | _, wrong -> Error wrong)
  | Some { value = { value = String _ | Table _; span }; _ } ->
      Error [ error span "`uses` should be a list, such as `[\"unsafe\"]`" ]

let source_note =
  "a package comes from a repository, `{ git = \"https://...\", version = \"1.2.0\" }`, or from a \
   folder, `{ path = \"../shapes\" }`"

let read_dependency ~own (e : Toml.entry) =
  let made source = Ok { name = e.key; source; span = e.value.span } in
  let name =
    if own = Some e.key then
      Error [ error e.key_span (Printf.sprintf "`%s` cannot depend on itself" e.key) ]
    else read_name e.key_span e.key
  in
  let source =
    match e.value.value with
    | Table fields -> (
        let has key = List.exists (fun (f : Toml.entry) -> f.key = key) fields in
        let shape known =
          match unknown_keys ~known fields with [] -> Ok () | wrong -> Error wrong
        in
        let lacking = [ error e.value.span "this package has no source" ~notes:[ source_note ] ] in
        match (has "git", has "path") with
        | true, false -> (
            let url =
              string_field fields "git" ~lacking (fun span url ->
                  match refused_url url with
                  | None -> Ok url
                  | Some why ->
                      Error [ error span "this is not an address of a repository" ~notes:[ why ] ])
            in
            let lacking = [ error e.value.span "this package has no `version`" ] in
            let version = string_field fields "version" ~lacking read_version in
            match (shape [ "git"; "version" ], url, version) with
            | Ok (), Ok url, Ok version -> made (Git { url; version })
            | shape, url, version -> Error (problems shape @ problems url @ problems version))
        | false, true -> (
            match
              (shape [ "path" ], string_field fields "path" ~lacking (fun _ path -> Ok path))
            with
            | Ok (), Ok path -> made (Folder path)
            | shape, path -> Error (problems shape @ problems path))
        | false, false | true, true -> Error lacking)
    | String _ | List _ ->
        Error [ error e.value.span "this is not a source of a package" ~notes:[ source_note ] ]
  in
  match (name, source) with
  | Ok _, Ok dependency -> Ok dependency
  | name, source -> Error (problems name @ problems source)

(** What [src], the text of a `mori.toml`, says, and what is wrong with it. *)
let read (src : Source.t) : t option * Diagnostic.t list =
  let tables, syntax = Toml.parse src in
  let known = [ "package"; "dependencies" ] in
  let table name = List.find_opt (fun (t : Toml.table) -> t.name = name) tables in
  let loose =
    List.map
      (fun (e : Toml.entry) ->
        error e.key_span
          (Printf.sprintf "`%s` is in no table" e.key)
          ~notes:[ "what describes the package goes after a `[package]` line" ])
      (match table "" with Some t -> t.entries | None -> [])
  in
  let others =
    List.filter_map
      (fun (t : Toml.table) ->
        if t.name = "" || List.mem t.name known then None
        else Some (unknown ~what:"table" ~known t.name t.name_span))
      tables
  in
  let package, inside =
    match table "package" with
    | None ->
        let whole = syntax = [] && loose = [] && others = [] in
        ( Error [],
          if whole then [ error (Span.point ~file:src.id 0) "`mori.toml` has no `[package]` table" ]
          else [] )
    | Some { entries; name_span; _ } ->
        let extra = unknown_keys ~known:keys entries in
        let field key read =
          (* A mistake already reported may be where it was. *)
          let lacking =
            if syntax <> [] || extra <> [] then []
            else [ error name_span (Printf.sprintf "`[package]` has no `%s`" key) ]
          in
          string_field entries key ~lacking read
        in
        let name = field "name" read_name and version = field "version" read_version in
        let uses = read_uses entries in
        ( (match (name, version, uses) with
          | Ok name, Ok version, Ok uses -> Ok (name, version, uses)
          | _ -> Error []),
          extra @ problems name @ problems version @ problems uses )
  in
  let own = match package with Ok (name, _, _) -> Some name | Error _ -> None in
  let dependencies, wrong =
    List.partition_map
      (fun e -> match read_dependency ~own e with Ok d -> Either.Left d | Error ds -> Right ds)
      (match table "dependencies" with Some t -> t.entries | None -> [])
  in
  let diagnostics = Diagnostic.sort (syntax @ loose @ others @ inside @ List.concat wrong) in
  match package with
  | Ok (name, version, uses) when diagnostics = [] ->
      (Some { name; version; uses; dependencies }, [])
  | Ok _ | Error _ -> (None, diagnostics)

(** {1 Writing} *)

let source_text = function
  | Git { url; version } ->
      Printf.sprintf "{ git = \"%s\", version = \"%s\" }" url (Version.to_string version)
  | Folder path -> Printf.sprintf "{ path = \"%s\" }" path

(** [src] with the dependency [name] on [source], in place of the one it has, if any. The rest of
    the file, comments too, stays as it is. *)
let with_dependency (src : Source.t) name source =
  let tables, _ = Toml.parse src in
  let insert ~start ~stop text =
    String.sub src.text 0 start ^ text ^ String.sub src.text stop (String.length src.text - stop)
  in
  let line = Printf.sprintf "%s = %s" name (source_text source) in
  (* After the line that [at] is in. *)
  let after at =
    match String.index_from_opt src.text at '\n' with
    | Some i -> insert ~start:(i + 1) ~stop:(i + 1) (line ^ "\n")
    | None -> src.text ^ "\n" ^ line ^ "\n"
  in
  match List.find_opt (fun (t : Toml.table) -> t.name = "dependencies") tables with
  | None ->
      let gap = if String.ends_with ~suffix:"\n" src.text then "\n" else "\n\n" in
      src.text ^ gap ^ "[dependencies]\n" ^ line ^ "\n"
  | Some t -> (
      match List.find_opt (fun (e : Toml.entry) -> e.key = name) t.entries with
      | Some e -> insert ~start:e.value.span.start ~stop:e.value.span.stop (source_text source)
      | None -> (
          match List.rev t.entries with
          | last :: _ -> after last.value.span.stop
          | [] -> after t.name_span.stop))
