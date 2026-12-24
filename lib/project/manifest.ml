(* What `mori.toml` says of a package (D0147). *)

open Mori_diag

let file = "mori.toml"

type t = { name : string; version : string }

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

let is_version text =
  let number n =
    n <> ""
    && String.length n < 10
    && String.for_all Mori_syntax.Chars.is_digit n
    && (n = "0" || n.[0] <> '0')
  in
  match String.split_on_char '.' text with
  | [ major; minor; patch ] -> List.for_all number [ major; minor; patch ]
  | _ -> false

(** {1 Reading} *)

let keys = [ "name"; "version" ]
let quoted names = String.concat " and " (List.map (Printf.sprintf "`%s`") names)

(* Not yet part of a manifest, but in PLAN.md, so a reader may try them. *)
let planned name = List.mem name [ "dependencies"; "uses" ]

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
    ~notes:
      [
        (if planned name then "this version of Mori has no packages to depend on yet"
         else Printf.sprintf "it may have %s" (quoted known));
      ]

let check_name (v : Toml.value) name =
  if is_name name then None
  else
    let fixes =
      Option.to_list
        (Option.map
           (fun s ->
             Diagnostic.fix (Printf.sprintf "name it `%s`" s)
               [ Diagnostic.replace v.span (Printf.sprintf "\"%s\"" s) ])
           (similar_name name))
    in
    Some
      (error v.span (Printf.sprintf "`%s` cannot name a package" name) ~notes:[ name_rule ] ~fixes)

let check_version (v : Toml.value) version =
  if is_version version then None
  else
    Some
      (error v.span
         (Printf.sprintf "`%s` is not a version" version)
         ~notes:[ "a version is three numbers, as `1.2.0`" ])

(** What [src], the text of a `mori.toml`, says, and what is wrong with it. *)
let read (src : Source.t) : t option * Diagnostic.t list =
  let tables, syntax = Toml.parse src in
  let tables, loose = List.partition (fun (t : Toml.table) -> t.name <> "") tables in
  let loose =
    List.concat_map
      (fun (t : Toml.table) ->
        List.map
          (fun (e : Toml.entry) ->
            error e.key_span
              (Printf.sprintf "`%s` is in no table" e.key)
              ~notes:[ "what describes the package goes after a `[package]` line" ])
          t.entries)
      loose
  in
  let others =
    List.filter_map
      (fun (t : Toml.table) ->
        if t.name = "package" then None
        else Some (unknown ~what:"table" ~known:[ "package" ] t.name t.name_span))
      tables
  in
  let package, inside =
    match List.find_opt (fun (t : Toml.table) -> t.name = "package") tables with
    | None ->
        let whole = syntax = [] && loose = [] && others = [] in
        ( None,
          if whole then [ error (Span.point ~file:src.id 0) "`mori.toml` has no `[package]` table" ]
          else [] )
    | Some table ->
        let extra =
          List.filter_map
            (fun (e : Toml.entry) ->
              if List.mem e.key keys then None
              else Some (unknown ~what:"key" ~known:keys e.key e.key_span))
            table.entries
        in
        let field key check =
          match List.find_opt (fun (e : Toml.entry) -> e.key = key) table.entries with
          (* A mistake already reported may be where it was. *)
          | None when syntax <> [] || extra <> [] -> Error []
          | None -> Error [ error table.name_span (Printf.sprintf "`[package]` has no `%s`" key) ]
          | Some { value = { value = String text; _ } as v; _ } -> (
              match check v text with None -> Ok text | Some d -> Error [ d ])
          | Some { value = { value = List _ | Table _; span }; _ } ->
              Error [ error span (Printf.sprintf "`%s` should be a string" key) ]
        in
        let name = field "name" check_name and version = field "version" check_version in
        let problems = function Ok _ -> [] | Error ds -> ds in
        ( (match (name, version) with
          | Ok name, Ok version -> Some { name; version }
          | (Ok _ | Error _), (Ok _ | Error _) -> None),
          extra @ problems name @ problems version )
  in
  (package, Diagnostic.sort (syntax @ loose @ others @ inside))
