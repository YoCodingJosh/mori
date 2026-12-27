(* The shapes every part of the formatter shares: comments, comma-separated lists in
   brackets, and sequences of lines such as statements, arms and items.

   A comment is printed in one of two ways. One that begins its line stays on a line
   of its own, which is safe at the start of a statement or a list item, where a
   newline is always allowed. Any other comment becomes a suffix of the line it ends
   up on, so it never puts a newline where the grammar forbids one (D0001). *)

open Mori_diag
open Mori_syntax
open Doc
module Tr = Trivia

(** A comment that ends a line. It breaks the groups around it, since the line must end. *)
let trailing_comment c = suffix (" " ^ Tr.comment_text c) ^^ break_parent

(** Comments before a node in the middle of an expression, moved to the end of the line. They may
    leave the groups they were written in, which then must not break for them: formatted again, such
    a group would no longer hold them, and would close up. The list or statement they stay in breaks
    instead. *)
let inline_comments ctx offset =
  match Tr.take_before ctx offset with
  | [] -> empty
  | comments ->
      Tr.note_moved ctx;
      concat (List.map (fun c -> suffix (" " ^ Tr.comment_text c)) comments)

(** Comments right before a place where the line may break, which end the line there. *)
let comments_at_break ctx offset = concat (List.map trailing_comment (Tr.take_before ctx offset))

(** The comment that ends the line, if one comes before [offset]. *)
let trailing ctx offset =
  match Tr.take_trailing ctx offset with Some c -> trailing_comment c | None -> empty

(* Comments before an item of a list or sequence: a comment on its own line stays
   there, and a blank line between two of them is kept when [blank_lines] is set. One that
   follows only a comma, after a comment with its own line, takes a line too, to stay in order.
   The result says whether any had a line of its own. *)
let leading_comments ctx ~blank_lines offset =
  List.fold_left
    (fun (doc, own) (c : Token.comment) ->
      if own || Tr.own_line ctx c then
        let blank =
          if blank_lines && own && Tr.blank_before ctx c.comment_span.start then hardline else empty
        in
        (doc ^^ blank ^^ text (Tr.comment_text c) ^^ hardline, true)
      else (doc ^^ trailing_comment c, own))
    (empty, false) (Tr.take_before ctx offset)

(* Where an element's first line starts: at its first comment on a line of its own, or
   at the element itself. *)
let first_offset ctx (span : Span.t) =
  match Tr.peek ctx with
  | Some c when c.comment_span.start < span.start && Tr.own_line ctx c -> c.comment_span.start
  | Some _ | None -> span.start

(** {1 Lists in brackets} *)

type item = { span : Span.t; build : unit -> Doc.t }

let item span build = { span; build }

(* Builds the element at [span], and adds to its tail the comments inside it that no part of it took,
   such as one before the `=` of a C function's symbol. An element with a comment in it breaks what
   it is in, as a comment at the end of its line does. *)
let build_element ctx (span : Span.t) build =
  let (value, rest), commented =
    Tr.noting_comments ctx (fun () ->
        let value = build () in
        (value, inline_comments ctx span.stop))
  in
  (value, if commented then rest ^^ break_parent else rest)

(** A comma-separated list between [opener] and [closer], which sits at offset [stop]. Flat, it
    reads [(a, b)], or [{ a, b }] when [padded]; broken, each item takes a line of its own and,
    where the grammar allows, a trailing comma. With [force] it breaks, as the last argument of a
    call does when it hugs the parentheses. *)
let delimited ctx ?(force = false) ?(padded = false) ?(trailing_comma = true) ~opener ~closer ~stop
    items =
  (* A comment before the bracket is not in the list. *)
  let first = match items with it :: _ -> it.span.start | [] -> stop in
  let before = inline_comments ctx (Tr.token_before ctx first) in
  let opening = trailing ctx first in
  let rec go ~first = function
    | [] -> []
    | it :: rest ->
        (* A blank line between items stays, and keeps the list broken. *)
        let separator =
          if first then empty
          else if Tr.blank_before ctx (first_offset ctx it.span) then hardline ^^ hardline
          else line
        in
        let lead, _ = leading_comments ctx ~blank_lines:false it.span.start in
        let doc, rest_comments = build_element ctx it.span it.build in
        let doc = doc ^^ rest_comments in
        let bound = match rest with next :: _ -> next.span.start | [] -> stop in
        let comma =
          match rest with
          | _ :: _ -> text ","
          | [] -> if trailing_comma then if_broken (text ",") else empty
        in
        let tail = trailing ctx bound in
        (separator ^^ lead ^^ doc ^^ comma ^^ tail) :: go ~first:false rest
  in
  let docs = go ~first:true items in
  let dangling =
    List.mapi
      (fun i (c : Token.comment) ->
        if Tr.own_line ctx c then
          (if docs = [] && i = 0 then empty else hardline)
          ^^ text (Tr.comment_text c)
          ^^ break_parent
        else trailing_comment c)
      (Tr.take_before ctx stop)
  in
  before
  ^^
  match (docs, dangling) with
  | [], [] when is_empty opening -> text (opener ^ closer)
  | _ ->
      let edge = if padded then line else softline in
      (if force then broken_group else group)
        (text opener ^^ opening
        ^^ nest 2 (edge ^^ concat docs ^^ concat dangling)
        ^^ edge ^^ text closer)

(** {1 Sequences of lines} *)

type 'a part = {
  separator : Doc.t;  (** the newline before the element, and a blank line if the source had one *)
  comments : Doc.t;  (** the comments above it *)
  apart : bool;  (** whether a blank line or a comment line sets it apart from the one before *)
  value : 'a;
  tail : Doc.t;  (** a comment ending its last line *)
}

type 'a lines = {
  opening : Doc.t;  (** a comment ending the line the sequence opens on, after its opening brace *)
  parts : 'a part list;
  dangling : Doc.t;  (** the comments after the last element *)
}

(** The parts of a sequence of statements, arms, members or items, one per line, keeping one blank
    line wherever the source had any, and the comments after the last one, before [stop]. Each
    element is built in order, after the comments above it are taken; [doc] is what its value
    prints. *)
let parts ctx ~stop (items : (Span.t * (unit -> 'a)) list) =
  let first = match items with (span, _) :: _ -> span.Span.start | [] -> stop in
  (* A comment before the opening brace ends the brace's line too. *)
  let before = comments_at_break ctx (Tr.token_before ctx first) in
  let opening = before ^^ trailing ctx first in
  let rec go ~first = function
    | [] -> []
    | (span, build) :: rest ->
        let blank = (not first) && Tr.blank_before ctx (first_offset ctx span) in
        let separator = if first then empty else if blank then hardline ^^ hardline else hardline in
        let lead, own = leading_comments ctx ~blank_lines:true span.start in
        let lead = if own && Tr.blank_before ctx span.start then lead ^^ hardline else lead in
        let value, rest_comments = build_element ctx span build in
        let bound = match rest with (next, _) :: _ -> next.Span.start | [] -> stop in
        let tail = rest_comments ^^ trailing ctx bound in
        let part = { separator; comments = lead; apart = blank || own; value; tail } in
        part :: go ~first:false rest
  in
  let parts = go ~first:true items in
  let dangling =
    List.fold_left
      (fun acc (c : Token.comment) ->
        if Tr.own_line ctx c then
          let sep =
            if is_empty acc && parts = [] then empty
            else if Tr.blank_before ctx c.comment_span.start then hardline ^^ hardline
            else hardline
          in
          acc ^^ sep ^^ text (Tr.comment_text c) ^^ break_parent
        else acc ^^ trailing_comment c)
      empty (Tr.take_before ctx stop)
  in
  { opening; parts; dangling }

(** The elements of [lines], whose values are documents, one per line. It starts with the first,
    without a newline before it. *)
let assemble lines =
  concat (List.map (fun p -> p.separator ^^ p.comments ^^ p.value ^^ p.tail) lines.parts)
  ^^ lines.dangling

(** Statements, members or items, one per line. *)
let sequence ctx ~stop items =
  let lines = parts ctx ~stop (List.map (fun it -> (it.span, it.build)) items) in
  (lines.opening, assemble lines)

(** A body in braces whose statements always take lines of their own, as a function's do. *)
let broken_braces (opening, inner) =
  if is_empty inner then
    if is_empty opening then text "{}" else text "{" ^^ opening ^^ hardline ^^ text "}"
  else text "{" ^^ opening ^^ nest 2 (hardline ^^ inner) ^^ hardline ^^ text "}"

(** A body in braces that stays on one line when it holds one short statement. [head] follows the
    opening brace, as a block's parameters do. With [force] it breaks, so that it can hug the end of
    the line before it. *)
let braces ?(force = false) ?(head = empty) (opening, inner) =
  if is_empty inner && is_empty head && is_empty opening then text "{}"
  else
    let head = if is_empty head then empty else text " " ^^ head in
    (if force then broken_group else group)
      (text "{" ^^ head ^^ opening ^^ nest 2 (line ^^ inner) ^^ line ^^ text "}")
