(* A Wadler-style document printer, in the form Prettier uses. A document describes
   text and the places it may break; [render] picks, group by group, whether each
   group fits on the rest of its line or breaks at every one of its lines.

   Beyond Wadler's [text], [line], [nest] and [group], three things serve Mori:

   - [alt] tries layouts in order and takes the first whose first line fits, which is
     how a call keeps `f(Hit {` on one line and breaks only the record.
   - [fill] keeps the links of a method chain on the line while they fit, lets a block
     that does not fit break where it stands, and starts a new line only before a link
     that cannot stay.
   - [suffix] holds a trailing `// comment` until the next newline, so a comment can
     move later in its line but can never swallow the code after it.
   - [verbatim_lines] prints the lines of a triple-quoted string, indented relative to
     the line the string starts on, without forcing the groups around it to break. *)

type mode = Flat | Break

type t =
  | Empty
  | Text of { text : string; width : int }
  | Cat of { left : t; right : t; hard : bool }
  | Nest of { indent : int; doc : t; hard : bool }
  | Line of { flat : string }  (** [flat] when its group is flat, else a newline *)
  | Hard  (** always a newline *)
  | Break_parent  (** prints nothing, but breaks the groups around it *)
  | Group of { doc : t; broken : bool }
  | Alt of t list
  | If_broken of { broken : t; flat : t }
  | Suffix of string
  | Verbatim_lines of { lines : string list; relative : bool }
      (** with [relative], each line is indented two columns past the current line *)
  | Fill of { indent : int; items : fill_item list; hard : bool }

and fill_item = {
  doc : t;
  hug : t option;  (** the item broken so it hugs its line *)
  own_line : bool;  (** the item starts a line, since a comment ends the one before *)
}

(* Whether a document forces the groups around it to break. An [alt] chooses its own
   layout, so a break inside it does not reach the groups outside. *)
let rec hard = function
  | Hard | Break_parent -> true
  | Cat { hard; _ } | Nest { hard; _ } | Fill { hard; _ } -> hard
  | Group { broken; _ } -> broken
  | If_broken { flat; _ } -> hard flat
  | Empty | Text _ | Line _ | Alt _ | Suffix _ | Verbatim_lines _ -> false

(* Whether a document prints a newline wherever it stands. A [break_parent] outside any group,
   which a comment moved to the end of the line leaves, breaks the groups around the document
   but adds no newline of its own. *)
let rec spans_lines = function
  | Hard -> true
  | Cat { left; right; _ } -> spans_lines left || spans_lines right
  | Nest { doc; _ } -> spans_lines doc
  | Group { broken; _ } -> broken
  | If_broken { flat; _ } -> spans_lines flat
  | Fill { hard; _ } -> hard
  | Break_parent | Empty | Text _ | Line _ | Alt _ | Suffix _ | Verbatim_lines _ -> false

(** {1 Building documents} *)

let empty = Empty

let is_empty = function
  | Empty -> true
  | Text _ | Cat _ | Nest _ | Line _ | Hard | Break_parent | Group _ | Alt _ | If_broken _
  | Suffix _ | Verbatim_lines _ | Fill _ ->
      false

(** Text without a newline. *)
let text s =
  if s = "" then Empty
  else Text { text = s; width = Mori_diag.Display.width s ~start:0 ~stop:(String.length s) }

let ( ^^ ) left right =
  match (left, right) with
  | Empty, d | d, Empty -> d
  | _ -> Cat { left; right; hard = hard left || hard right }

let concat docs = List.fold_left ( ^^ ) Empty docs

let join sep docs =
  match docs with [] -> Empty | d :: ds -> List.fold_left (fun acc d -> acc ^^ sep ^^ d) d ds

let nest indent doc = match doc with Empty -> Empty | _ -> Nest { indent; doc; hard = hard doc }

(** A space, or a newline when its group breaks. *)
let line = Line { flat = " " }

(** Nothing, or a newline when its group breaks. *)
let softline = Line { flat = "" }

let hardline = Hard
let break_parent = Break_parent
let group doc = Group { doc; broken = hard doc }

(** A group that always breaks, as a long call's last argument does when it hugs the parentheses. *)
let broken_group doc = Group { doc; broken = true }

(** The first layout whose first line fits, or else the last, broken. *)
let alt = function [] -> Empty | [ d ] -> d | docs -> Alt docs

(** Items laid out one after another while each fits on the line. An item that does not fit stays if
    its [hug] layout's first line fits; otherwise a new line starts before it, [indent] columns in.
*)
let fill ~indent items =
  match items with
  | [] -> Empty
  | _ -> Fill { indent; items; hard = List.exists (fun i -> i.own_line || hard i.doc) items }

let fill_item ?hug ~own_line doc = { doc; hug; own_line }

(** The group [doc] is, or ends with, made to break. *)
let rec force_break = function
  | Group g -> Group { g with broken = true }
  | Cat { left; right; hard = _ } -> left ^^ force_break right
  | ( Empty | Text _ | Nest _ | Line _ | Hard | Break_parent | Alt _ | If_broken _ | Suffix _
    | Verbatim_lines _ | Fill _ ) as d ->
      d

let if_broken ?(flat = Empty) broken = If_broken { broken; flat }
let suffix s = Suffix s

(** Lines printed as they are. With [relative], each is indented two columns past the line the first
    one follows; otherwise each carries its own indentation. *)
let verbatim_lines ~relative lines =
  match lines with [] -> Empty | _ -> Verbatim_lines { lines; relative }

(** The width of a document on one line, or [None] if it must break. *)
let rec flat_width = function
  | Empty | Break_parent | Suffix _ -> Some 0
  | Text { width; _ } -> Some width
  | Line { flat } -> Some (String.length flat)
  | Hard | Verbatim_lines _ -> None
  | Cat { left; right; _ } -> (
      match (flat_width left, flat_width right) with Some a, Some b -> Some (a + b) | _ -> None)
  | Nest { doc; _ } -> flat_width doc
  | Group { doc; broken } -> if broken then None else flat_width doc
  | Alt docs -> flat_width (List.hd docs)
  | If_broken { flat; _ } -> flat_width flat
  | Fill { items; _ } ->
      List.fold_left
        (fun acc i ->
          match (acc, flat_width i.doc) with Some a, Some b -> Some (a + b) | _ -> None)
        (Some 0) items

let concat_items items =
  List.fold_left (fun acc i -> (if i.own_line then acc ^^ Hard else acc) ^^ i.doc) Empty items

(** {1 Rendering} *)

type command = { indent : int; mode : mode; doc : t }

(* Whether the commands fit in [room] columns before the next newline. The commands
   after [cmds] keep the modes already chosen for them; a group not yet decided counts
   as flat unless it must break. *)
let rec fits room cmds rest =
  if room < 0 then false
  else
    match cmds with
    | [] -> ( match rest with [] -> true | r :: rs -> fits room [ r ] rs)
    | c :: cmds -> (
        let next doc = fits room ({ c with doc } :: cmds) rest in
        match c.doc with
        | Empty | Break_parent | Suffix _ -> fits room cmds rest
        | Text { width; _ } -> fits (room - width) cmds rest
        | Cat { left; right; _ } ->
            fits room ({ c with doc = left } :: { c with doc = right } :: cmds) rest
        | Nest { indent; doc; _ } ->
            fits room ({ c with indent = c.indent + indent; doc } :: cmds) rest
        | Line { flat } -> (
            match c.mode with Break -> true | Flat -> fits (room - String.length flat) cmds rest)
        | Hard | Verbatim_lines _ -> true
        | Group { doc; broken } ->
            fits room ({ c with doc; mode = (if broken then Break else c.mode) } :: cmds) rest
        | Alt docs -> (
            match c.mode with
            | Flat -> next (List.hd docs)
            | Break -> next (List.nth docs (List.length docs - 1)))
        | If_broken { broken; flat } -> (
            match c.mode with Break -> next broken | Flat -> next flat)
        | Fill { items; _ } -> next (concat_items items))

(* The output, and where the printer is in it. Indentation is written lazily, just
   before the next text, so blank lines carry no trailing spaces. *)
type out = {
  buf : Buffer.t;
  mutable column : int;
  mutable line_indent : int;  (** the indentation of the current line *)
  mutable pending_indent : int option;
  mutable suffixes : string list;  (** trailing comments waiting for the newline, newest first *)
  mutable verbatim_end : bool;
      (** the line ends in a triple-quoted string's text, whose trailing spaces are content *)
}

let write out s width =
  if s <> "" then begin
    (match out.pending_indent with
    | Some n ->
        Buffer.add_string out.buf (String.make n ' ');
        out.pending_indent <- None
    | None -> ());
    Buffer.add_string out.buf s;
    out.column <- out.column + width;
    out.verbatim_end <- false
  end

let trim_trailing_spaces buf =
  let n = ref (Buffer.length buf) in
  while !n > 0 && Buffer.nth buf (!n - 1) = ' ' do
    decr n
  done;
  Buffer.truncate buf !n

let flush_suffixes out =
  List.iter (fun s -> write out s 0) (List.rev out.suffixes);
  out.suffixes <- []

let newline out indent =
  flush_suffixes out;
  if not out.verbatim_end then trim_trailing_spaces out.buf;
  Buffer.add_char out.buf '\n';
  out.verbatim_end <- false;
  out.pending_indent <- Some indent;
  out.line_indent <- indent;
  out.column <- indent

(* A triple-quoted string's lines sit two columns in from the line it starts on. A comment waiting
   for its newline waits until the string has ended, or it would become part of the string. *)
let verbatim out ~relative lines =
  let indent = if relative then out.line_indent + 2 else 0 in
  let waiting = out.suffixes in
  out.suffixes <- [];
  List.iter
    (fun l ->
      newline out indent;
      if l <> "" then begin
        write out l (Mori_diag.Display.width l ~start:0 ~stop:(String.length l));
        out.verbatim_end <- true
      end)
    lines;
  out.suffixes <- waiting

(** Lays the document out in [width] columns. The result ends with one newline unless it is empty.
*)
let render ?(width = 100) doc =
  let out =
    {
      buf = Buffer.create 4096;
      column = 0;
      line_indent = 0;
      pending_indent = None;
      suffixes = [];
      verbatim_end = false;
    }
  in
  let rec go = function
    | [] -> ()
    | c :: rest -> (
        let push doc = go ({ c with doc } :: rest) in
        match c.doc with
        | Empty | Break_parent -> go rest
        | Text { text; width } ->
            write out text width;
            go rest
        | Cat { left; right; _ } -> go ({ c with doc = left } :: { c with doc = right } :: rest)
        | Nest { indent; doc; _ } -> go ({ c with indent = c.indent + indent; doc } :: rest)
        | Line { flat } ->
            (match c.mode with
            | Flat -> write out flat (String.length flat)
            | Break -> newline out c.indent);
            go rest
        | Hard ->
            newline out c.indent;
            go rest
        | Group { doc; broken } ->
            let mode =
              if broken then Break
              else
                match c.mode with
                | Flat -> Flat
                | Break ->
                    if fits (width - out.column) [ { c with mode = Flat; doc } ] rest then Flat
                    else Break
            in
            go ({ c with mode; doc } :: rest)
        | Alt docs -> (
            match c.mode with
            | Flat -> push (List.hd docs)
            | Break ->
                let rec choose = function
                  | [] -> go rest
                  | [ last ] -> go ({ c with doc = last } :: rest)
                  | d :: ds ->
                      let flat = { c with mode = Flat; doc = d } in
                      if fits (width - out.column) [ flat ] rest then go (flat :: rest)
                      else choose ds
                in
                choose docs)
        | If_broken { broken; flat } -> (
            match c.mode with Break -> push broken | Flat -> push flat)
        | Suffix s ->
            out.suffixes <- s :: out.suffixes;
            go rest
        | Verbatim_lines { lines; relative } ->
            verbatim out ~relative lines;
            go rest
        | Fill { indent; items; hard = _ } -> (
            match (c.mode, items) with
            | _, [] -> go rest
            | Flat, _ when not (List.exists (fun i -> i.own_line) items) ->
                push (concat_items items)
            | (Flat | Break), item :: later -> (
                (* The last item is measured with what follows it; the others need room only
                   for themselves, since the next item makes its own choice. *)
                let after = match later with [] -> rest | _ :: _ -> [] in
                let room = width - out.column in
                let flat doc = { c with mode = Flat; doc } in
                let remaining = { c with doc = Fill { indent; items = later; hard = false } } in
                if (not item.own_line) && fits room [ flat item.doc ] after then
                  go (flat item.doc :: remaining :: rest)
                else
                  match item.hug with
                  | Some hug when (not item.own_line) && fits room [ flat hug ] after ->
                      go (flat hug :: remaining :: rest)
                  | Some _ | None ->
                      let indent = c.indent + indent in
                      newline out indent;
                      let mode =
                        if fits (width - indent) [ { indent; mode = Flat; doc = item.doc } ] after
                        then Flat
                        else Break
                      in
                      go ({ indent; mode; doc = item.doc } :: remaining :: rest))))
  in
  go [ { indent = 0; mode = Break; doc } ];
  flush_suffixes out;
  if not out.verbatim_end then trim_trailing_spaces out.buf;
  (* Exactly one newline at the end, or none for an empty document. *)
  let s = Buffer.contents out.buf in
  let n = ref (String.length s) in
  while !n > 0 && s.[!n - 1] = '\n' do
    decr n
  done;
  if !n = 0 then "" else String.sub s 0 !n ^ "\n"

(** The document on a single line, as the inside of a one-line string's `#{}` must be. *)
let render_flat doc =
  let s = render ~width:max_int doc in
  if s = "" then s else String.sub s 0 (String.length s - 1)
