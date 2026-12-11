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
  mutable replaying : int;  (** how deep the formatter is in building a node a second time *)
}

let make (src : Source.t) (tokens : Token.t list) =
  let comments = List.concat_map (fun (t : Token.t) -> t.comments) tokens in
  {
    src;
    tokens = Array.of_list tokens;
    comments = Array.of_list comments;
    next = 0;
    reached = 0;
    replaying = 0;
  }

(* OCaml evaluates a function's arguments right to left, so `f a ^^ f b` builds [b]
   first, and [b] would take [a]'s comments. Asking about offsets in source order is
   the invariant that keeps every comment with its node; breaking it is a bug in the
   formatter, so it raises even when no comment is there to misplace. *)
let reach t offset =
  if t.replaying = 0 then begin
    if offset < t.reached then
      Ice.fail "Trivia: the formatter asked about offset %d after offset %d, out of source order"
        offset t.reached;
    t.reached <- offset
  end

(** Builds a node again, for another layout of it. Only a node with no comments inside may be built
    twice, since building takes its comments. *)
let replay t f =
  t.replaying <- t.replaying + 1;
  Fun.protect ~finally:(fun () -> t.replaying <- t.replaying - 1) f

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

(** The first token that starts at or after [offset]. *)
let token_from t offset =
  let rec search low high =
    if low >= high then low
    else
      let mid = (low + high) / 2 in
      if t.tokens.(mid).span.start < offset then search (mid + 1) high else search low mid
  in
  let last = Array.length t.tokens - 1 in
  t.tokens.(min last (search 0 last))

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

(** Whether the comment begins its line, rather than following code on it. *)
let own_line t (c : Token.comment) = starts_line t c.comment_span.start

let peek t = if t.next < Array.length t.comments then Some t.comments.(t.next) else None

(** Takes the comments that start before [offset]. *)
let take_before t offset =
  reach t offset;
  let rec go acc =
    match peek t with
    | Some c when c.comment_span.start < offset ->
        if t.replaying > 0 then
          Ice.fail "Trivia: a node built a second time holds a comment at offset %d"
            c.comment_span.start;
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

(** Whether any comment not yet printed starts before [offset]. A layout that tries several
    alternatives builds a node more than once, so it checks this first: comments are taken as they
    are printed, and only a node with none inside can be built twice. *)
let any_before t offset =
  match peek t with Some c -> c.comment_span.start < offset | None -> false

(** Drops the comments inside text printed verbatim, which already holds them. *)
let skip_before t offset = ignore (take_before t offset)
