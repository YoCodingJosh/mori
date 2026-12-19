(* The prelude's sigils, `~d`, `~u` and `~v` (D0024). A sigil runs while compiling, so a bad
   literal fails the build; until M7's interpreter can run `comptime` functions, the
   checker runs these three in OCaml. Each returns the message its Mori declaration would
   return in `Err`, and M7's `Date.parse`, `Url.parse` and `Version.parse` share them. *)

let is_digit c = c >= '0' && c <= '9'
let all_digits s = s <> "" && String.for_all is_digit s

(** {1 Dates: [~d"2027-01-01"]} *)

let leap year = (year mod 4 = 0 && year mod 100 <> 0) || year mod 400 = 0

let days_in ~year month =
  match month with 2 -> if leap year then 29 else 28 | 4 | 6 | 9 | 11 -> 30 | _ -> 31

let date text =
  match String.split_on_char '-' text with
  | [ y; m; d ]
    when String.length y = 4
         && String.length m = 2
         && String.length d = 2
         && all_digits y && all_digits m && all_digits d ->
      let year = int_of_string y and month = int_of_string m and day = int_of_string d in
      if month < 1 || month > 12 then Error (Printf.sprintf "`%s` has no month %d" text month)
      else if day < 1 || day > days_in ~year month then
        Error (Printf.sprintf "`%s` has no day %d in month %d" text day month)
      else Ok ()
  | _ -> Error (Printf.sprintf "`%s` is not a date written `YYYY-MM-DD`" text)

(** {1 Versions: [~v"1.4.0"], as semantic versioning writes them} *)

(* A version number part: digits with no leading zero, as semver.org says. *)
let number part = all_digits part && (part = "0" || part.[0] <> '0')

let identifiers s =
  s <> ""
  && List.for_all
       (fun id ->
         id <> ""
         && String.for_all
              (fun c -> is_digit c || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c = '-')
              id)
       (String.split_on_char '.' s)

(* Keep the numbers the interpreter will store so the checker enforces the very same
   Int bounds on literals as Version.parse does on input. *)
let version_parts text =
  let core, build =
    match String.index_opt text '+' with
    | Some i -> (String.sub text 0 i, Some (String.sub text (i + 1) (String.length text - i - 1)))
    | None -> (text, None)
  in
  let core, pre =
    match String.index_opt core '-' with
    | Some i -> (String.sub core 0 i, Some (String.sub core (i + 1) (String.length core - i - 1)))
    | None -> (core, None)
  in
  let fine = function None -> true | Some s -> identifiers s in
  match String.split_on_char '.' core with
  | [ major; minor; patch ] as parts when List.for_all number parts && fine pre && fine build -> (
      match (Int64.of_string_opt major, Int64.of_string_opt minor, Int64.of_string_opt patch) with
      | Some major, Some minor, Some patch -> Ok (major, minor, patch, pre)
      | _ -> Error (Printf.sprintf "`%s` has a number too large for an `Int`" text))
  | [ _; _; _ ] as parts when List.for_all all_digits parts && fine pre && fine build ->
      let zero = List.find (fun p -> not (number p)) parts in
      Error (Printf.sprintf "`%s` has a leading zero in `%s`" text zero)
  | _ -> Error (Printf.sprintf "`%s` is not a version written `MAJOR.MINOR.PATCH`" text)

let version text = Result.map ignore (version_parts text)

(** {1 URLs: [~u"https://example.com"]} *)

let scheme_char c =
  (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || is_digit c || c = '+' || c = '-' || c = '.'

(* The host and port after `//`, up to the path, query or fragment. *)
let authority text rest =
  let stop =
    Option.value ~default:(String.length rest)
      (List.find_map
         (fun i -> if String.contains "/?#" rest.[i] then Some i else None)
         (List.init (String.length rest) Fun.id))
  in
  let auth = String.sub rest 0 stop in
  let host, port =
    match String.rindex_opt auth ':' with
    | Some i when (not (String.contains auth ']')) || i > String.rindex auth ']' ->
        (String.sub auth 0 i, Some (String.sub auth (i + 1) (String.length auth - i - 1)))
    | Some _ | None -> (auth, None)
  in
  if host = "" then Error (Printf.sprintf "`%s` has no host" text)
  else
    match port with
    | Some p when not (all_digits p && String.length p <= 5 && int_of_string p <= 65535) ->
        Error (Printf.sprintf "`%s` has no valid port" text)
    | Some _ | None -> Ok ()

let url text =
  if String.exists (fun c -> c = ' ' || c = '\t' || c = '\n') text then
    Error (Printf.sprintf "`%s` has a space in it" text)
  else
    match String.index_opt text ':' with
    | Some i
      when i > 0
           && (match text.[0] with 'a' .. 'z' | 'A' .. 'Z' -> true | _ -> false)
           && String.for_all scheme_char (String.sub text 0 i) ->
        let rest = String.sub text (i + 1) (String.length text - i - 1) in
        if String.starts_with ~prefix:"//" rest then
          authority text (String.sub rest 2 (String.length rest - 2))
        else Ok ()
    | Some _ | None -> Error (Printf.sprintf "`%s` has no scheme" text)

(** The check for the prelude's sigil [name], if it is one of the three. *)
let built_in = function "d" -> Some date | "u" -> Some url | "v" -> Some version | _ -> None
