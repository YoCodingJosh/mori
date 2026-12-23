(* `mori query def FILE:LINE:COL`: where the name at a position is defined, printed as
   `PATH:LINE:COL` with what it is, one line per definition. A function named without a
   call that picks one by its labels prints each overload.

   `mori query type FILE:LINE:COL`: the type of the innermost expression or pattern at a
   position, in Mori's syntax. *)

open Mori_diag
open Mori_query

(* FILE:LINE:COL, splitting from the right so a path may hold colons. *)
let parse_position text =
  match List.rev (String.split_on_char ':' text) with
  | col :: line :: (_ :: _ as path) -> (
      match (int_of_string_opt line, int_of_string_opt col) with
      | Some line, Some col when line >= 1 && col >= 1 ->
          Some (String.concat ":" (List.rev path), line, col)
      | (Some _ | None), (Some _ | None) -> None)
  | [] | [ _ ] | [ _; _ ] -> None

(* The byte offset of a 1-based line and column, counting the column in characters. *)
let offset_of (src : Source.t) ~line ~col =
  if line > Source.line_count src then None
  else
    let start = (Lazy.force src.line_starts).(line - 1) in
    let rec walk offset remaining =
      if remaining = 0 || offset >= String.length src.text || src.text.[offset] = '\n' then
        if remaining = 0 then Some offset else None
      else
        let width = Uchar.utf_decode_length (String.get_utf_8_uchar src.text offset) in
        walk (offset + width) (remaining - 1)
    in
    walk start (col - 1)

(* A definition as `PATH:LINE:COL: what it is`, or only what it is when no source has it. *)
let line c meaning =
  let what = Query.describe meaning in
  match Query.place c meaning with
  | None -> what
  | Some { src; span } ->
      let p = Source.position src span.start in
      Printf.sprintf "%s:%d:%d: %s" src.path p.line p.column what

(* Checks the file at [position] and runs [answer] on the offset there. *)
let at ~query position answer =
  match parse_position position with
  | None ->
      Printf.eprintf "mori query %s: expected FILE:LINE:COL, got %s\n%!" query position;
      1
  | Some (path, line, col) -> (
      match Check_command.check_one ~first_file:0 path with
      | None -> 1
      | Some c -> (
          match offset_of c.resolved.main.src ~line ~col with
          | None ->
              Printf.eprintf "mori query %s: %s has no line %d, column %d\n%!" query path line col;
              1
          | Some offset -> answer c offset))

let def position =
  at ~query:"def" position (fun c offset ->
      match Query.meanings_at c ~offset with
      | [] ->
          Printf.eprintf "mori query def: no name at %s\n%!" position;
          1
      | meanings ->
          List.iter (fun m -> print_endline (line c m)) meanings;
          0)

let type_ position =
  at ~query:"type" position (fun c offset ->
      match (c.typed, Query.type_at c ~offset) with
      | None, _ ->
          Report.print Human ~sources:c.resolved.sources c.diagnostics;
          1
      | Some _, Some (_, t) ->
          print_endline t;
          0
      | Some _, None ->
          Printf.eprintf "mori query type: no expression at %s\n%!" position;
          1)
