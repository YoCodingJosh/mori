(* The formatter's context: the source, its tokens, and a cursor over its comments.

   The tree does not hold comments; they ride on tokens. The formatter walks the tree
   in source order and, before each node, prints the comments that come before it, so
   every comment reaches the output exactly once. Where a node keeps a leaf only as
   text, such as an extern block's ABI string, the token table gives back the source. *)

open Mori_diag
open Mori_syntax

type t = {
  src : Source.t;
  tokens : Token.t array;  (** in source order, ending with Eof *)
  comments : Token.comment array;  (** in source order *)
  mutable next : int;  (** the first comment not yet printed *)
  mutable reached : int;  (** the furthest offset asked about so far *)
  mutable moved : bool;  (** whether a comment was sent on to the end of a line *)
}

let make (src : Source.t) (tokens : Token.t list) =
  let comments = List.concat_map (fun (t : Token.t) -> t.comments) tokens in
  {
    src;
    tokens = Array.of_list tokens;
    comments = Array.of_list comments;
    next = 0;
    reached = 0;
    moved = false;
  }

(* OCaml evaluates a function's arguments right to left, so `f a ^^ f b` builds [b]
   first, and [b] would take [a]'s comments. Asking about offsets in source order is
   the invariant that keeps every comment with its node; breaking it is a bug in the
   formatter, so it raises even when no comment is there to misplace. *)
let reach t offset =
  if offset < t.reached then
    Ice.fail "Trivia: the formatter asked about offset %d after offset %d, out of source order"
      offset t.reached;
  t.reached <- offset

(** Builds one node in two layouts, of which the printer picks one. Building takes the node's
    comments, so the cursor goes back before the second, and both layouts must print them all. *)
let twice t first second =
  let next = t.next and reached = t.reached in
  let a = first () in
  let next_after = t.next and reached_after = t.reached in
  t.next <- next;
  t.reached <- reached;
  let b = second () in
  if t.next <> next_after then
    Ice.fail "Trivia.twice: two layouts of a node print %d and %d comments" (next_after - next)
      (t.next - next);
  t.reached <- max t.reached reached_after;
  (a, b)

(** {1 Source text} *)

let slice t (span : Span.t) = String.sub t.src.text span.start (Span.length span)

(* Whether only spaces and tabs sit between the start of [offset]'s line and [offset]. *)
let starts_line t offset =
  let rec back i =
    i < 0 || match t.src.text.[i] with ' ' | '\t' -> back (i - 1) | _ -> t.src.text.[i] = '\n'
  in
  back (offset - 1)

(** Whether a blank line comes right before [offset], counting back over whitespace. *)
let blank_before t offset =
  let rec back i newlines =
    if i < 0 then false
    else
      match t.src.text.[i] with
      | '\n' -> newlines >= 1 || back (i - 1) (newlines + 1)
      | ' ' | '\t' | '\r' -> back (i - 1) newlines
      | _ -> false
  in
  back (offset - 1) 0

(* The index of the first token that starts at or after [offset]. *)
let index_from t offset =
  let rec search low high =
    if low >= high then low
    else
      let mid = (low + high) / 2 in
      if t.tokens.(mid).span.start < offset then search (mid + 1) high else search low mid
  in
  let last = Array.length t.tokens - 1 in
  min last (search 0 last)

(** The first token that starts at or after [offset]. *)
let token_from t offset = t.tokens.(index_from t offset)

(** Where the token before the one at [offset] starts, such as the bracket that opens a list, before
    its first item. At the start of the file, that is 0. *)
let token_before t offset =
  match index_from t offset with 0 -> 0 | i -> t.tokens.(i - 1).span.start

(** The first token from [offset] on that is [kind], such as the `(` that opens a function's
    parameters after its name and type parameters. *)
let find_from t offset (kind : Token.kind) =
  let rec go (tok : Token.t) =
    if tok.kind = kind then tok
    else
      match tok.kind with
      | Eof -> Ice.fail "Trivia.find_from: no such token after offset %d" offset
      | _ -> go (token_from t tok.span.stop)
  in
  go (token_from t offset)

(** Where the closing bracket of a list is, given where its last item or its opener ends: the first
    token from there that is not a comma. *)
let closer_from t offset =
  let tok = token_from t offset in
  match tok.kind with Punct Comma -> (token_from t tok.span.stop).span.start | _ -> tok.span.start

(** {1 Comments} *)

let comment_text (c : Token.comment) =
  let marker = match c.comment_kind with Line -> "//" | Doc -> "///" | Shebang -> "#!" in
  let text = c.text in
  let n = ref (String.length text) in
  while !n > 0 && (text.[!n - 1] = ' ' || text.[!n - 1] = '\t' || text.[!n - 1] = '\r') do
    decr n
  done;
  marker ^ String.sub text 0 !n

(** Notes that a comment leaves its place for the end of whatever line it lands on. *)
let note_moved t = t.moved <- true

(** Whether the comment begins its line, rather than following code on it. *)
let own_line t (c : Token.comment) = starts_line t c.comment_span.start

let peek t = if t.next < Array.length t.comments then Some t.comments.(t.next) else None

(** Takes the comments that start before [offset]. *)
let take_before t offset =
  reach t offset;
  let rec go acc =
    match peek t with
    | Some c when c.comment_span.start < offset ->
        t.next <- t.next + 1;
        go (c :: acc)
    | Some _ | None -> List.rev acc
  in
  go []

(** Takes the comment that ends the current line, if one does before [offset]. *)
let take_trailing t offset =
  reach t offset;
  match peek t with
  | Some c when c.comment_span.start < offset && not (own_line t c) ->
      t.next <- t.next + 1;
      Some c
  | Some _ | None -> None

(** Runs [f], and says whether it took any comments. *)
let noting_comments t f =
  let next = t.next in
  let result = f () in
  (result, t.next > next)

(** Whether a comment from [start] to [stop] is outside all of [spans], as one between the items of
    a list is. *)
let any_outside t ~start ~stop (spans : Span.t list) =
  let inside at = List.exists (fun (s : Span.t) -> s.start <= at && at < s.stop) spans in
  let rec go i =
    i < Array.length t.comments
    &&
    let at = t.comments.(i).comment_span.start in
    at < stop && ((at >= start && not (inside at)) || go (i + 1))
  in
  go t.next

(** Drops the comments inside text printed verbatim, which already holds them. *)
let skip_before t offset = ignore (take_before t offset)
