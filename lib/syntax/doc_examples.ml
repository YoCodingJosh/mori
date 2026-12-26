(* Doc examples (D0040). A doc line `/// > expr` is an example, and the doc line after it
   holds the expected value. Each becomes a test item that asserts the two are equal, so it
   is resolved, checked and run as a test is, in the module's scope.

   Each expression is parsed where it sits, from a copy of the file with everything else
   blanked out, so its spans and diagnostics point into the doc comment itself. *)

open Mori_diag
open Ast

(* The file's text with only [start, stop) kept; newlines stay, so lines still count. *)
let only (src : Source.t) ~start ~stop =
  let text =
    String.mapi (fun i c -> if (i >= start && i < stop) || c = '\n' then c else ' ') src.text
  in
  Source.make ~id:src.id ~path:src.path text

(* Where a doc comment's text after [>] starts, if it is an example line. *)
let prompt (c : Token.comment) =
  let text = c.text in
  let n = String.length text in
  let rec skip i = if i < n && text.[i] = ' ' then skip (i + 1) else i in
  let i = skip 0 in
  if i < n && text.[i] = '>' then Some (c.comment_span.start + 3 + i) else None

(* Where a doc comment's text starts, past `///`. *)
let text_start (c : Token.comment) = c.comment_span.start + 3

type state = { mutable next_id : int; mutable diagnostics : Diagnostic.t list }

let parse_expr st (src : Source.t) ~start ~stop =
  let p = Parse_ctx.make (only src ~start ~stop) in
  p.next_id <- st.next_id;
  let e = Parse_expr.expr p in
  if not (Parse_ctx.at_eof p) then Parse_common.expected p "the end of the example";
  st.next_id <- p.next_id;
  st.diagnostics <- Parse_ctx.diagnostics p @ st.diagnostics;
  e

let fresh st =
  let id = st.next_id in
  st.next_id <- id + 1;
  id

(* The examples in one item's doc comments. *)
let rec examples st src (docs : Token.comment list) =
  match docs with
  | ex :: expected :: rest when Option.is_some (prompt ex) && Option.is_none (prompt expected) ->
      let gt = Option.get (prompt ex) in
      let value = parse_expr st src ~start:(gt + 1) ~stop:ex.comment_span.stop in
      let want = parse_expr st src ~start:(text_start expected) ~stop:expected.comment_span.stop in
      let gt_span = Span.make ~file:src.id ~start:gt ~stop:(gt + 1) in
      (* The comparison spans the example's expression, which a failure shows. *)
      let compare =
        {
          expr = E_binary { op = Eq; op_span = gt_span; left = value; right = want };
          span = value.span;
          id = fresh st;
        }
      in
      let line = (Source.position src gt).line in
      let assertion = { stmt = S_assert compare; span = compare.span; id = fresh st } in
      let span =
        Span.make ~file:src.id ~start:ex.comment_span.start ~stop:expected.comment_span.stop
      in
      let item =
        {
          item =
            I_test
              {
                test_name = Printf.sprintf "example at line %d" line;
                name_span = gt_span;
                test_body = { stmts = [ assertion ]; span };
                example = true;
              };
          span;
          id = fresh st;
          docs = [];
          pub = None;
        }
      in
      item :: examples st src rest
  | _ :: rest -> examples st src rest
  | [] -> []

let member_docs (m : member) = m.docs

let item_docs (i : item) =
  i.docs
  ::
  (match i.item with
  | I_protocol { members; _ }
  | I_impl { members; _ }
  | I_derive { members; _ }
  | I_extend { members; _ } ->
      List.map member_docs members
  | I_actor { members; _ } -> List.map member_docs members
  | I_fn _ | I_type _ | I_test _ | I_const _ | I_extern _ | I_error -> [])

(** The file's doc examples as test items, in file order, and the diagnostics from parsing them.
    Their node ids start at [first_id], past the file's own. *)
let items (src : Source.t) (file : file) ~first_id =
  let st = { next_id = first_id; diagnostics = [] } in
  let items =
    List.concat_map
      (function Top_item i -> List.concat_map (examples st src) (item_docs i) | Top_stmt _ -> [])
      file.top
  in
  let items = examples st src file.module_docs @ items in
  (items, List.rev st.diagnostics)
