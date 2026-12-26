(* The Markdown that doc comments are written in, as HTML: paragraphs, lists, headings, fenced
   code, and in a line, code, emphasis and links. An example (D0040) is code with its value under
   it, where other Markdown would have a quotation.

   Anything else is shown as it is written. Text is always escaped and a link leads only to a web
   page or an entry, so another project's comments cannot put a script in the pages. *)

type example = { code : string; value : string }

type block =
  | Paragraph of string list
  | Heading of string
  | Items of { numbered : bool; items : string list list }
  | Code of string list
  | Examples of example list

let escape text =
  let b = Buffer.create (String.length text + 16) in
  String.iter
    (function
      | '&' -> Buffer.add_string b "&amp;"
      | '<' -> Buffer.add_string b "&lt;"
      | '>' -> Buffer.add_string b "&gt;"
      | '"' -> Buffer.add_string b "&quot;"
      | '\'' -> Buffer.add_string b "&#39;"
      | c -> Buffer.add_char b c)
    text;
  Buffer.contents b

(** {1 Blocks} *)

let after prefix line =
  let n = String.length prefix in
  if String.starts_with ~prefix line then Some (String.sub line n (String.length line - n))
  else None

(* As Doc_examples finds them, so what the page shows as an example is what `mori test` runs. *)
let example_line line = Option.map String.trim (after ">" (String.trim line))
let is_fence line = String.starts_with ~prefix:"```" (String.trim line)

let heading line =
  List.find_map (fun marks -> after marks line) [ "# "; "## "; "### "; "#### " ]
  |> Option.map String.trim

(* A list item's text, and whether its list is numbered. *)
let item line =
  let line = String.trim line in
  match (after "- " line, after "* " line, String.index_opt line '.') with
  | Some text, _, _ | None, Some text, _ -> Some (false, text)
  | None, None, Some dot
    when dot > 0
         && dot + 1 < String.length line
         && line.[dot + 1] = ' '
         && String.for_all (fun c -> c >= '0' && c <= '9') (String.sub line 0 dot) ->
      Some (true, String.sub line (dot + 2) (String.length line - dot - 2))
  | None, None, (Some _ | None) -> None

let blocks text =
  let is_blank line = String.trim line = "" in
  let starts_block line =
    is_blank line || is_fence line
    || Option.is_some (example_line line)
    || Option.is_some (heading line)
    || Option.is_some (item line)
  in
  let rec take_while keep = function
    | line :: rest when keep line ->
        let taken, rest = take_while keep rest in
        (line :: taken, rest)
    | rest -> ([], rest)
  in
  let plain line = not (starts_block line) in
  let rec examples = function
    | line :: value :: rest
      when Option.is_some (example_line line) && Option.is_none (example_line value) ->
        let found, rest = examples rest in
        ({ code = Option.get (example_line line); value = String.trim value } :: found, rest)
    | rest -> ([], rest)
  in
  let rec items ~numbered = function
    | line :: rest when match item line with Some (n, _) -> n = numbered | None -> false ->
        let first = snd (Option.get (item line)) in
        let more, rest = take_while plain rest in
        let others, rest = items ~numbered rest in
        ((first :: List.map String.trim more) :: others, rest)
    | rest -> ([], rest)
  in
  let rec go = function
    | [] -> []
    | line :: rest when is_blank line -> go rest
    | line :: rest when is_fence line ->
        let code, rest = take_while (fun l -> not (is_fence l)) rest in
        Code code :: go (match rest with [] -> [] | _ :: rest -> rest)
    | line :: rest as lines -> (
        match (examples lines, heading line, item line) with
        | ((_ :: _ as found), rest), _, _ -> Examples found :: go rest
        | ([], _), Some text, _ -> Heading text :: go rest
        | ([], _), None, Some (numbered, _) ->
            let found, rest = items ~numbered lines in
            Items { numbered; items = found } :: go rest
        | ([], _), None, None ->
            let more, rest = take_while plain rest in
            Paragraph (line :: more) :: go rest)
  in
  go (String.split_on_char '\n' text)

(** The examples in [text], in order. *)
let examples text =
  List.concat_map
    (function Examples found -> found | Paragraph _ | Heading _ | Items _ | Code _ -> [])
    (blocks text)

(** {1 Lines} *)

let find text ~from needle =
  let n = String.length needle in
  let rec go i =
    if i + n > String.length text then None
    else if String.sub text i n = needle then Some i
    else go (i + 1)
  in
  go from

let is_web url =
  String.starts_with ~prefix:"https://" url || String.starts_with ~prefix:"http://" url

(* [link] gives the address of the entry that some code names, if there is one. *)
let rec inline ~link text =
  let n = String.length text in
  let b = Buffer.create (n + 32) in
  let sub a z = String.sub text a (z - a) in
  let code body =
    let shown = "<code>" ^ escape body ^ "</code>" in
    match link body with
    | Some url -> Printf.sprintf "<a href=\"%s\">%s</a>" (escape url) shown
    | None -> shown
  in
  (* What is between the [mark] at [i] and the next, if that is some text without outer spaces. *)
  let between i mark =
    let from = i + String.length mark in
    match find text ~from mark with
    | Some stop when stop > from && text.[from] <> ' ' && text.[stop - 1] <> ' ' ->
        Some (sub from stop, stop + String.length mark)
    | Some _ | None -> None
  in
  let in_word i = i > 0 && Mori_syntax.Chars.is_ident_char text.[i - 1] in
  let web_link i =
    Option.bind (find text ~from:i "](") (fun middle ->
        Option.bind (find text ~from:middle ")") (fun stop ->
            let url = sub (middle + 2) stop and label = sub (i + 1) middle in
            if is_web url && not (String.contains url ' ' || String.contains label ']') then
              Some (label, url, stop + 1)
            else None))
  in
  let rec go i =
    if i < n then begin
      let html, next =
        match text.[i] with
        | '`' -> (
            match find text ~from:(i + 1) "`" with
            | Some stop when stop > i + 1 -> (code (sub (i + 1) stop), stop + 1)
            | Some _ | None -> ("`", i + 1))
        | '[' -> (
            match web_link i with
            | Some (label, url, next) ->
                ( Printf.sprintf "<a href=\"%s\">%s</a>" (escape url)
                    (inline ~link:(fun _ -> None) label),
                  next )
            | None -> ("[", i + 1))
        | '*' when i + 1 < n && text.[i + 1] = '*' -> (
            match between i "**" with
            | Some (body, next) -> ("<strong>" ^ inline ~link body ^ "</strong>", next)
            | None -> ("**", i + 2))
        | ('*' | '_') as mark when not (in_word i) -> (
            match between i (String.make 1 mark) with
            | Some (body, next) when next >= n || not (Mori_syntax.Chars.is_ident_char text.[next])
              ->
                ("<em>" ^ inline ~link body ^ "</em>", next)
            | Some _ | None -> (String.make 1 mark, i + 1))
        | c -> (escape (String.make 1 c), i + 1)
      in
      Buffer.add_string b html;
      go next
    end
  in
  go 0;
  Buffer.contents b

(** {1 HTML} *)

(** [text] as HTML. [link] gives the address of the entry that some code in it names. *)
let html ~link text =
  let line lines = inline ~link (String.concat "\n" (List.map String.trim lines)) in
  let block = function
    | Paragraph lines -> "<p>" ^ line lines ^ "</p>\n"
    | Heading text -> "<h4>" ^ inline ~link text ^ "</h4>\n"
    | Items { numbered; items } ->
        let tag = if numbered then "ol" else "ul" in
        let item lines = "<li>" ^ line lines ^ "</li>\n" in
        Printf.sprintf "<%s>\n%s</%s>\n" tag (String.concat "" (List.map item items)) tag
    | Code lines -> "<pre><code>" ^ escape (String.concat "\n" lines) ^ "</code></pre>\n"
    | Examples examples ->
        let example { code; value } =
          Printf.sprintf "<span class=\"example\">%s</span>\n<span class=\"value\">%s</span>"
            (escape code) (escape value)
        in
        Printf.sprintf "<pre class=\"examples\"><code>%s</code></pre>\n"
          (String.concat "\n" (List.map example examples))
  in
  String.concat "" (List.map block (blocks text))

(** The first sentence of [text], for a list: up to a full stop that ends a word, or its first
    paragraph. *)
let summary text =
  match blocks text with
  | Paragraph lines :: _ ->
      let whole = String.concat " " (List.map String.trim lines) in
      let n = String.length whole in
      let rec stop i ~in_code =
        if i >= n then n
        else
          match whole.[i] with
          | '`' -> stop (i + 1) ~in_code:(not in_code)
          | '.' when (not in_code) && (i + 1 = n || whole.[i + 1] = ' ') -> i + 1
          | _ -> stop (i + 1) ~in_code
      in
      String.sub whole 0 (stop 0 ~in_code:false)
  | (Heading _ | Items _ | Code _ | Examples _) :: _ | [] -> ""

(** A line of Markdown as the reader sees it, without its marks. *)
let plain text =
  let html = inline ~link:(fun _ -> None) text in
  let b = Buffer.create (String.length html) in
  let entities =
    [ ("&amp;", '&'); ("&lt;", '<'); ("&gt;", '>'); ("&quot;", '"'); ("&#39;", '\'') ]
  in
  let rec go i =
    if i < String.length html then
      match html.[i] with
      | '<' -> go (String.index_from html i '>' + 1)
      | '&' ->
          let is_here (entity, _) =
            let n = String.length entity in
            i + n <= String.length html && String.sub html i n = entity
          in
          let entity, c = List.find is_here entities in
          Buffer.add_char b c;
          go (i + String.length entity)
      | c ->
          Buffer.add_char b c;
          go (i + 1)
  in
  go 0;
  Buffer.contents b
