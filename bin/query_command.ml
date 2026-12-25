(* `mori query def FILE:LINE:COL`: where the name at a position is defined, printed as
   `PATH:LINE:COL` with what it is, one line per definition. A function named without a
   call that picks one by its labels prints each overload.

   `mori query type FILE:LINE:COL`: the type of the innermost expression or pattern at a
   position, in Mori's syntax.

   `mori query callers NAME`: each use of a function, in the files under some directories, and what
   it is used in. `mori query impls PROTOCOL`: what implements a protocol. *)

open Mori_diag
open Mori_query
open Mori_project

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

(** {1 Questions about a name (D0146)} *)

(* The files that [paths] name or hold; reports a path that is not there. *)
let files ~query paths =
  let tidy p =
    let n = String.length p in
    if n > 2 && String.starts_with ~prefix:"./" p then String.sub p 2 (n - 2)
    else if n > 1 && p.[n - 1] = '/' then String.sub p 0 (n - 1)
    else p
  in
  let one path =
    let path = tidy path in
    if not (Sys.file_exists path) then begin
      Printf.eprintf "mori query %s: cannot read %s: no such file or directory\n%!" query path;
      None
    end
    else Some (if Sys.is_directory path then Workspace.below path else [ path ])
  in
  let found = List.map one paths in
  (* A project's imports are read from its `src/`, which may be above the working directory, so
     one file has one path only if it is absolute. *)
  if List.mem None found then None
  else Some (List.map Project.absolute (List.concat (List.filter_map Fun.id found)))

let check ~path ~read text =
  let { Project.root; name } = Project.place path in
  Mori_interp.Pipeline.check ~prelude:Mori_driver.Checked_prelude.fresh ~load:Check_command.load
    ~comptime:false ~partial:raise ?name ?packages:(Packages.of_file path) ~read ~root ~first_file:0
    ~path text

let workspace files =
  Workspace.remembering
    { read = Check_command.read; check; near = (fun _ -> files); everywhere = (fun () -> files) }

let position (src : Source.t) offset =
  let p = Source.position src offset in
  let path = if Filename.is_relative src.path then src.path else Project.from_here src.path in
  Printf.sprintf "%s:%d:%d" path p.line p.column

(* What a use is in, by its innermost function, test or type. *)
let within src offset =
  match References.around src ~offset with
  | None -> "the script"
  | Some outline ->
      let titles = List.map (fun (o : Outline.t) -> o.title) outline in
      let test = List.exists (fun (o : Outline.t) -> o.kind = Test) outline in
      Printf.sprintf (if test then "test `%s`" else "`%s`") (String.concat ", " titles)

let callers name paths =
  match files ~query:"callers" paths with
  | None -> 1
  | Some files -> (
      let ws = workspace files in
      let programs =
        List.filter_map (References.program ws)
          (Workspace.programs ws ~name:(Named.word name) files)
      in
      let meanings =
        List.concat_map
          (fun (p : References.program) ->
            List.filter_map
              (fun m -> Option.map (fun key -> (key, m)) (Mentions.key_of p.checked.resolved m))
              (Named.callables p.checked name))
          programs
      in
      match List.sort_uniq compare (List.map fst meanings) with
      | [] ->
          Printf.eprintf "mori query callers: no function `%s` is used or declared in %s\n%!" name
            (String.concat ", " paths);
          1
      | keys ->
          let found = References.of_keys ws ~name:(Named.word name) ~meaning:None programs keys in
          let calls =
            List.filter
              (fun (m : Mentions.mention) ->
                match m.form with
                | Import _ -> false
                | Plain | Pun_label | Pun_value -> not m.declares)
              (References.places found)
          in
          if calls = [] then Printf.eprintf "mori query callers: nothing calls `%s`\n%!" name;
          List.iter
            (fun (m : Mentions.mention) ->
              Option.iter
                (fun src ->
                  Printf.printf "%s: in %s\n" (position src m.span.start) (within src m.span.start))
                (References.source found m.path))
            calls;
          0)

let impls name paths =
  match files ~query:"impls" paths with
  | None -> 1
  | Some files ->
      let ws = workspace files in
      let programs =
        List.filter_map (Workspace.check ws) (Workspace.programs ws ~name:(Named.word name) files)
      in
      (* The standard library's are there with no file that names the protocol. *)
      let programs =
        if programs = [] then [ check ~path:"none.mori" ~read:(fun _ -> None) "" ] else programs
      in
      let protocols = List.map (fun c -> (c, Named.protocols c name)) programs in
      if List.for_all (fun (_, ps) -> ps = []) protocols then begin
        Printf.eprintf "mori query impls: no protocol `%s` is used or declared in %s\n%!" name
          (String.concat ", " paths);
        1
      end
      else
        let found =
          List.concat_map (fun (c, ps) -> List.concat_map (Impls.of_protocol c) ps) protocols
          |> Impls.sorted
        in
        if found = [] then Printf.eprintf "mori query impls: nothing implements `%s`\n%!" name;
        List.iter
          (fun (i : Impls.t) ->
            match i.place with
            | Some { src; span } ->
                Printf.printf "%s: %s: %s\n" (position src span.start) i.how i.what
            | None -> Printf.printf "%s: %s\n" i.how i.what)
          found;
        0
