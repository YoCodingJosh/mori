(* `mori query def FILE:LINE:COL`: where the name at a position is defined, printed as
   `PATH:LINE:COL` with what it is, one line per definition. A function named without a
   call that picks one by its labels prints each overload.

   `mori query type FILE:LINE:COL`: the type of the innermost expression or pattern at a
   position, in Mori's syntax. *)

open Mori_diag
open Mori_resolve
open Mori_types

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

(* [what], after the position of [site] when it has one. *)
let placed (r : Resolver.result) site what =
  match site with
  | None -> what
  | Some span -> (
      match Resolver.source_of r span with
      | None -> what
      | Some src ->
          let p = Source.position src span.start in
          Printf.sprintf "%s:%d:%d: %s" src.path p.line p.column what)

let describe (r : Resolver.result) (d : Def.t) =
  placed r d.site (Printf.sprintf "%s `%s`" (Def.describe d) (Def.signature d))

(* A message's handler, as `handler `Room.join(_:as:)``, or a protocol's message. *)
let describe_handler (r : Resolver.result) (h : Proto.handler) =
  let signature = Messages.signature h in
  let what =
    match h.owner with
    | Some ({ kind = Protocol; _ } as p) -> Printf.sprintf "message `%s.%s`" p.name signature
    | Some a -> Printf.sprintf "handler `%s.%s`" a.name signature
    | None -> Printf.sprintf "handler `%s`" signature
  in
  placed r (Some h.site) what

(* The start of the name around [offset], so a position anywhere in it finds what the checker
   recorded at its start. *)
let name_start (src : Source.t) offset =
  let rec back i =
    if i > 0 && Mori_syntax.Chars.is_ident_char src.text.[i - 1] then back (i - 1) else i
  in
  back offset

(* What the method call or message at [offset] chose, which needs the program's types. *)
let chosen (c : Check_command.checked) offset =
  match c.typed with
  | None -> None
  | Some typed -> (
      let src = c.resolved.main.src in
      match Checker.chosen_at typed ~file:src.id ~start:(name_start src offset) with
      | Some (Method d) -> Some [ describe c.resolved d ]
      | Some (Protocol_method (p, name)) ->
          Some [ placed c.resolved p.site (Printf.sprintf "method `%s.%s`" p.name name) ]
      | Some (Handler h) -> Some [ describe_handler c.resolved h ]
      | None -> None)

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
      let lines =
        match Resolver.definition_at c.resolved ~offset with
        | Some defs -> Some (List.map (describe c.resolved) defs)
        | None -> chosen c offset
      in
      match lines with
      | Some lines ->
          List.iter print_endline lines;
          0
      | None ->
          Printf.eprintf "mori query def: no name at %s\n%!" position;
          1)

let type_ position =
  at ~query:"type" position (fun c offset ->
      match c.typed with
      | None ->
          Report.print Human ~sources:c.resolved.sources c.diagnostics;
          1
      | Some typed -> (
          match Checker.type_at typed ~file:c.resolved.main.src.id ~offset with
          | Some (_, t) ->
              print_endline (Ty_print.to_string ~here:c.resolved.main.path t);
              0
          | None ->
              Printf.eprintf "mori query type: no expression at %s\n%!" position;
              1))
