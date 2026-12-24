(* The part of TOML that `mori.toml` uses: comments, `[table]` headers, and keys whose values are
   strings, lists or inline tables. The rest of TOML, such as numbers and dates, is reported as
   something a manifest does not hold, so nothing in one is silently read another way. *)

open Mori_diag

type value = { value : kind; span : Span.t }
and kind = String of string | List of value list | Table of entry list
and entry = { key : string; key_span : Span.t; value : value }

type table = { name : string; name_span : Span.t; entries : entry list }
(** A `[name]` and the keys after it. Keys before any header are in a table named [""]. *)

(* Where reading stops at a mistake; the rest of its line is skipped, and reading goes on. *)
exception Wrong of Diagnostic.t

type reader = { src : Source.t; mutable at : int; mutable found : Diagnostic.t list }

let span r start stop = Span.make ~file:r.src.id ~start ~stop

let wrong r ?(notes = []) ?(fixes = []) start stop message =
  raise (Wrong (Diagnostic.error ~notes ~fixes Codes.manifest_syntax (span r start stop) message))

let peek r = if r.at < String.length r.src.text then Some r.src.text.[r.at] else None
let next r = r.at <- r.at + 1

let rec blanks r =
  match peek r with
  | Some (' ' | '\t' | '\r') ->
      next r;
      blanks r
  | Some _ | None -> ()

let comment r =
  if peek r = Some '#' then
    r.at <-
      Option.value (String.index_from_opt r.src.text r.at '\n') ~default:(String.length r.src.text)

(* Blanks, comments and line ends, as between a list's values. *)
let rec gaps r =
  blanks r;
  comment r;
  if peek r = Some '\n' then begin
    next r;
    gaps r
  end

(* What is at the reader, for a message, and where it ends. *)
let here r =
  match peek r with
  | None -> ("the end of the file", r.at)
  | Some '\n' -> ("the end of the line", r.at)
  | Some _ ->
      let width = Uchar.utf_decode_length (String.get_utf_8_uchar r.src.text r.at) in
      ("`" ^ String.sub r.src.text r.at width ^ "`", r.at + width)

let expected r what =
  let found, stop = here r in
  wrong r r.at stop (Printf.sprintf "expected %s, found %s" what found)

let is_bare = function 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_' | '-' -> true | _ -> false

let rec bare r =
  match peek r with
  | Some c when is_bare c ->
      next r;
      bare r
  | Some _ | None -> ()

(** {1 Values} *)

(* Up to eight hex digits after `\u` or `\U`. *)
let unicode r buffer ~digits start =
  let stop = r.at + digits in
  let code =
    if stop > String.length r.src.text then None
    else
      let hex = String.sub r.src.text r.at digits in
      if String.for_all Mori_syntax.Chars.is_hex hex then int_of_string_opt ("0x" ^ hex) else None
  in
  match code with
  | Some code when Uchar.is_valid code ->
      Buffer.add_utf_8_uchar buffer (Uchar.of_int code);
      r.at <- stop
  | Some _ | None ->
      wrong r start r.at (Printf.sprintf "expected %d hex digits of a character" digits)

let string r quote =
  let start = r.at in
  next r;
  let b = Buffer.create 16 in
  let rec go () =
    match peek r with
    | None | Some '\n' -> wrong r start r.at "this string is never closed"
    | Some c when c = quote -> next r
    | Some '\\' when quote = '"' ->
        let escape = r.at in
        next r;
        let c = peek r in
        if c <> None then next r;
        (match c with
        | Some (('"' | '\\') as c) -> Buffer.add_char b c
        | Some 'n' -> Buffer.add_char b '\n'
        | Some 't' -> Buffer.add_char b '\t'
        | Some 'u' -> unicode r b ~digits:4 escape
        | Some 'U' -> unicode r b ~digits:8 escape
        | Some _ | None -> wrong r escape r.at "unknown escape in a string");
        go ()
    | Some c ->
        Buffer.add_char b c;
        next r;
        go ()
  in
  go ();
  { value = String (Buffer.contents b); span = span r start r.at }

let key r =
  let start = r.at in
  match peek r with
  | Some (('"' | '\'') as quote) -> (
      match string r quote with
      | { value = String key; span } -> (key, span)
      | { value = List _ | Table _; _ } -> Ice.fail "Toml.key: a string reads as a string")
  | Some _ | None ->
      bare r;
      if r.at = start then expected r "a key";
      (String.sub r.src.text start (r.at - start), span r start r.at)

let rec value r =
  let start = r.at in
  match peek r with
  | Some (('"' | '\'') as quote) -> string r quote
  | Some '[' ->
      next r;
      let values = items r ~close:']' ~gaps value in
      { value = List values; span = span r start r.at }
  | Some '{' ->
      next r;
      let entries = items r ~close:'}' ~gaps:blanks entry in
      { value = Table entries; span = span r start r.at }
  | Some c when is_bare c || c = '+' ->
      let rec word () =
        match peek r with
        | Some c when is_bare c || c = '+' || c = '.' || c = ':' ->
            next r;
            word ()
        | Some _ | None -> ()
      in
      word ();
      let text = String.sub r.src.text start (r.at - start) in
      wrong r start r.at
        (Printf.sprintf "`%s` is not a string" text)
        ~fixes:
          [
            Diagnostic.fix "put it in quotes"
              [ Diagnostic.replace (span r start r.at) (Printf.sprintf "\"%s\"" text) ];
          ]
        ~notes:[ "a value in `mori.toml` is a string, a list or a table" ]
  | Some _ | None -> expected r "a value"

(* What is between a list's or a table's brackets, whose opening one was read. *)
and items : 'a. reader -> close:char -> gaps:(reader -> unit) -> (reader -> 'a) -> 'a list =
 fun r ~close ~gaps item ->
  let rec go acc =
    gaps r;
    if peek r = Some close then begin
      next r;
      List.rev acc
    end
    else
      let x = item r in
      gaps r;
      match peek r with
      | Some ',' ->
          next r;
          go (x :: acc)
      | Some c when c = close -> go (x :: acc)
      | Some _ | None -> expected r (Printf.sprintf "`,` or `%c`" close)
  in
  go []

and entry r =
  let key, key_span = key r in
  blanks r;
  if peek r = Some '.' then
    wrong r key_span.start (r.at + 1) "`mori.toml` has no dotted keys; use a `[table]`";
  if peek r <> Some '=' then expected r (Printf.sprintf "`=` after `%s`" key);
  next r;
  blanks r;
  { key; key_span; value = value r }

(** {1 The file} *)

let line_end r =
  blanks r;
  comment r;
  match peek r with None | Some '\n' -> () | Some _ -> expected r "the end of the line"

let header r =
  next r;
  blanks r;
  let name, name_span = key r in
  blanks r;
  if peek r <> Some ']' then expected r (Printf.sprintf "`]` after `%s`" name);
  next r;
  { name; name_span; entries = [] }

let twice name (first : Span.t) (again : Span.t) =
  Diagnostic.error Codes.manifest_syntax again
    (Printf.sprintf "`%s` is given twice" name)
    ~labels:[ Diagnostic.label first "first given here" ]

(** The tables of [src], in order, with what is wrong in it. *)
let parse (src : Source.t) =
  let r = { src; at = 0; found = [] } in
  let report d = r.found <- d :: r.found in
  let skip_line () =
    r.at <-
      Option.value
        (String.index_from_opt src.text (min r.at (String.length src.text)) '\n')
        ~default:(String.length src.text)
  in
  let start = { name = ""; name_span = span r 0 0; entries = [] } in
  let add table entry =
    (match List.find_opt (fun e -> e.key = entry.key) table.entries with
    | Some first -> report (twice entry.key first.key_span entry.key_span)
    | None -> ());
    { table with entries = entry :: table.entries }
  in
  let rec go table done_ =
    gaps r;
    match peek r with
    | None -> List.rev (table :: done_)
    | Some c -> (
        match
          let read = if c = '[' then Either.Left (header r) else Either.Right (entry r) in
          line_end r;
          read
        with
        | Left next ->
            let earlier = table :: done_ in
            (match List.find_opt (fun t -> t.name = next.name) earlier with
            | Some first -> report (twice ("[" ^ next.name ^ "]") first.name_span next.name_span)
            | None -> ());
            go next earlier
        | Right entry -> go (add table entry) done_
        | exception Wrong d ->
            report d;
            skip_line ();
            go table done_)
  in
  let tables = go start [] in
  ( List.filter (fun t -> t.name <> "" || t.entries <> []) tables
    |> List.map (fun t -> { t with entries = List.rev t.entries }),
    List.rev r.found )
