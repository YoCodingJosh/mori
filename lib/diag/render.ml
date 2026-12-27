(* The human form of a diagnostic, in the style of Rust's: a header, the location, the
   source lines with carets under each span, then details, notes and fix titles. The JSON form
   is in Render_json. *)

let severity_name : Diagnostic.severity -> string = function
  | Error -> "error"
  | Warning -> "warning"
  | Hole -> "hole"

(* ANSI styles, used only when [color] is set. *)
let paint ~color style s = if color then "\027[" ^ style ^ "m" ^ s ^ "\027[0m" else s
let bold = "1"
let red = "1;31"
let yellow = "1;33"
let blue = "1;34"
let cyan = "1;36"

let severity_style : Diagnostic.severity -> string = function
  | Error -> red
  | Warning -> yellow
  | Hole -> cyan

(* [s] as a link to [url] in a terminal, by OSC 8. One that knows no links shows [s] alone. *)
let link ~color url s = if color then Printf.sprintf "\027]8;;%s\027\\%s\027]8;;\027\\" url s else s

type mark = { span : Span.t; primary : bool; text : string option }

(* The marks to draw, grouped by the line each starts on, in line order. *)
let marks_by_line src (d : Diagnostic.t) =
  let marks =
    { span = d.span; primary = true; text = d.span_label }
    :: List.filter_map
         (fun (l : Diagnostic.label) ->
           if l.label_span.file = d.span.file then
             Some { span = l.label_span; primary = false; text = Some l.text }
           else None)
         d.labels
  in
  let line_of m = (Source.position src m.span.start).line in
  let lines = List.sort_uniq compare (List.map line_of marks) in
  List.map
    (fun line ->
      let on_line = List.filter (fun m -> line_of m = line) marks in
      let on_line =
        List.stable_sort
          (fun a b -> compare (not a.primary, a.span.start) (not b.primary, b.span.start))
          on_line
      in
      (line, on_line))
    lines

(* One caret line: spaces up to the span, then carets as wide as the span's part on
   this line, at least one. *)
let caret_line ~color src (m : mark) =
  let text = src.Source.text in
  let start = m.span.start in
  let rec back i = if i > 0 && text.[i - 1] <> '\n' then back (i - 1) else i in
  let line_begin = back start in
  let line_end =
    match String.index_from_opt text start '\n' with Some j -> j | None -> String.length text
  in
  let stop = min m.span.stop line_end in
  let indent = Display.width text ~start:line_begin ~stop:start in
  let count = max 1 (Display.width text ~start ~stop) in
  let glyph = if m.primary then "^" else "-" in
  let carets = String.concat "" (List.init count (fun _ -> glyph)) in
  let style = if m.primary then red else blue in
  let label = match m.text with Some t -> " " ^ t | None -> "" in
  String.make indent ' ' ^ paint ~color style (carets ^ label)

let text ?(color = false) ~(source : int -> Source.t) (d : Diagnostic.t) =
  let src = source d.span.file in
  let { Source.line; column } = Source.position src d.span.start in
  let groups = marks_by_line src d in
  let widest = List.fold_left (fun acc (l, _) -> max acc l) line groups in
  let gutter = String.length (string_of_int widest) in
  let pad = String.make (gutter + 1) ' ' in
  let bar = paint ~color blue "|" in
  let buf = Buffer.create 256 in
  let add fmt = Printf.bprintf buf fmt in
  add "%s%s\n"
    (paint ~color (severity_style d.severity)
       (Printf.sprintf "%s[%s]" (severity_name d.severity)
          (link ~color (Codes.page d.code) d.code.id)))
    (paint ~color bold (": " ^ d.message));
  add "%s%s %s:%d:%d\n" (String.make gutter ' ') (paint ~color blue "-->") src.path line column;
  add "%s%s\n" pad bar;
  List.iter
    (fun (l, marks) ->
      let number = Printf.sprintf "%*d " gutter l in
      add "%s%s %s\n" (paint ~color blue number) bar (Display.printable (Source.line_text src l));
      List.iter (fun m -> add "%s%s %s\n" pad bar (caret_line ~color src m)) marks)
    groups;
  List.iter
    (fun (heading, text) -> add "%s%s %s: %s\n" pad (paint ~color blue "=") heading text)
    d.details;
  List.iter (fun note -> add "%s%s note: %s\n" pad (paint ~color blue "=") note) d.notes;
  List.iter
    (fun (fix : Diagnostic.fix) -> add "%s%s help: %s\n" pad (paint ~color blue "=") fix.title)
    d.fixes;
  (* A blank line separates one diagnostic from the next. *)
  Buffer.add_char buf '\n';
  Buffer.contents buf

(** What a terminal shows below [ds]: the command that prints the pages of their codes. *)
let explain (ds : Diagnostic.t list) =
  match List.sort_uniq String.compare (List.map (fun (d : Diagnostic.t) -> d.code.id) ds) with
  | [] -> ""
  | codes -> Printf.sprintf "`mori explain %s` says more.\n" (String.concat " " codes)
