(* The canonical formatter. It prints the syntax tree and its comments at a 100-column
   limit, with no options. It works on syntax alone and never needs names or types.

   Only a file that parses cleanly is formatted: a tree with errors in it does not say
   what its author meant, so the formatter returns the diagnostics instead. *)

open Mori_diag
open Mori_syntax
open Ast
open Doc
module L = Layout
module Tr = Trivia

let top ctx = function Top_item i -> Fmt_item.item ctx i | Top_stmt s -> Fmt_expr.stmt ctx s
let top_span = function Top_item i -> i.span | Top_stmt s -> s.span

(* The module header, imports, items and statements, one per line, keeping a blank
   line wherever the source had one, then the comments at the end of the file. *)
let file ctx (f : file) =
  let header =
    match f.module_name with
    | Some name ->
        let keyword = Tr.find_from ctx 0 (Keyword Module) in
        let span = Span.cover keyword.span name.span in
        [ L.item span (fun () -> text "module " ^^ Leaf.name name) ]
    | None -> []
  in
  let imports =
    List.map (fun (i : import) -> L.item i.span (fun () -> Fmt_item.import ctx i)) f.imports
  in
  let tops = List.map (fun t -> L.item (top_span t) (fun () -> top ctx t)) f.top in
  let opening, body =
    L.sequence ctx ~stop:(String.length ctx.Tr.src.text) (header @ imports @ tops)
  in
  (* Nothing comes before the first line, so no comment can end it. *)
  if not (is_empty opening) then Leaf.ice "Formatter.file: a comment before the first line";
  body

(* A comment in the middle of an expression moves to the end of its line, wherever the layout ends
   that line. There it may change the layout: in a list, for one, it keeps one item per line. So the
   text is laid out again with the comment where it landed, until nothing changes. The second time is
   nearly always the last. The limit is there so that a mistake here cannot hang an editor. *)
let max_layouts = 5

let rec lay_out (src : Source.t) ~layouts =
  let parsed = Parser.parse src in
  let diagnostics = Parser.diagnostics parsed in
  if List.exists Diagnostic.is_error diagnostics then Error diagnostics
  else
    let ctx = Tr.make src parsed.tokens in
    let doc = file ctx parsed.file in
    (match Tr.peek ctx with
    | Some c ->
        Ice.fail "Formatter.format: the comment at offset %d was never printed" c.comment_span.start
    | None -> ());
    let text = Doc.render doc in
    if ctx.moved && layouts > 1 && text <> src.text then
      match lay_out (Source.make ~id:src.id ~path:src.path text) ~layouts:(layouts - 1) with
      | Ok _ as again -> again
      | Error _ -> Ice.fail "Formatter.format: the formatted text does not parse"
    else Ok text

(** The canonical text of [src], or the errors that keep it from being formatted. *)
let format (src : Source.t) = lay_out src ~layouts:max_layouts
