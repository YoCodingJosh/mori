(* The tokens of a C header after the preprocessor has run, each with the file its line came
   from, as the preprocessor's line markers say: `# 12 "zlib.h" 2`. Extensions that say
   nothing about a function's C types, such as `__attribute__((...))`, are dropped, and their
   spellings of standard words, such as `__inline`, become those words, so the parser reads
   standard C. An `asm` label stays, as one token, since it gives the symbol another name. *)

type kind = Word | Number | Text | Punct | Asm_label
type t = { text : string; kind : kind; file : string }

let is_word_start c = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c = '_' || c = '$'
let is_digit c = c >= '0' && c <= '9'
let is_word_char c = is_word_start c || is_digit c

(* The file a line marker names, from the text after its `#`: ` 12 "zlib.h" 2` gives
   `zlib.h`. Another directive, such as `#pragma`, names none. *)
let marker_file line =
  let n = String.length line in
  let rec skip_spaces i =
    if i < n && (line.[i] = ' ' || line.[i] = '\t') then skip_spaces (i + 1) else i
  in
  let rec skip_digits i = if i < n && is_digit line.[i] then skip_digits (i + 1) else i in
  let start = skip_spaces 0 in
  let start =
    if String.length line >= start + 4 && String.sub line start 4 = "line" then
      skip_spaces (start + 4)
    else start
  in
  let digits = skip_digits start in
  let quote = skip_spaces digits in
  if digits = start || quote >= n || line.[quote] <> '"' then None
  else
    let b = Buffer.create 32 in
    let rec name i =
      if i >= n then None
      else
        match line.[i] with
        | '"' -> Some (Buffer.contents b)
        | '\\' when i + 1 < n ->
            Buffer.add_char b line.[i + 1];
            name (i + 2)
        | c ->
            Buffer.add_char b c;
            name (i + 1)
    in
    name (quote + 1)

(* Where the token starting at [start] stops. *)
let word_end text start =
  let n = String.length text in
  let rec go i = if i < n && is_word_char text.[i] then go (i + 1) else i in
  go start

let number_end text start =
  let n = String.length text in
  let rec go i =
    if i >= n then i
    else
      match text.[i] with
      | ('+' | '-') when i > start && String.contains "eEpP" text.[i - 1] -> go (i + 1)
      | c when is_word_char c || c = '.' -> go (i + 1)
      | _ -> i
  in
  go start

let quoted_end text start =
  let n = String.length text in
  let quote = text.[start] in
  let rec go i =
    if i >= n || text.[i] = '\n' then i
    else if text.[i] = '\\' then go (i + 2)
    else if text.[i] = quote then i + 1
    else go (i + 1)
  in
  go (start + 1)

(* The tokens of [text] as it stands, line markers read and other directives skipped, and the
   file the first marker names: the header the preprocessor was given. *)
let raw text =
  let n = String.length text in
  let rec go i ~line_start ~file ~main acc =
    if i >= n then (main, List.rev acc)
    else
      let c = text.[i] in
      let next = if i + 1 < n then text.[i + 1] else '\000' in
      let token kind stop =
        go stop ~line_start:false ~file ~main
          ({ text = String.sub text i (stop - i); kind; file } :: acc)
      in
      match c with
      | '\n' -> go (i + 1) ~line_start:true ~file ~main acc
      | ' ' | '\t' | '\r' | '\012' -> go (i + 1) ~line_start ~file ~main acc
      | '#' when line_start ->
          let stop = Option.value (String.index_from_opt text i '\n') ~default:n in
          let marked = marker_file (String.sub text (i + 1) (stop - i - 1)) in
          let file = Option.value marked ~default:file in
          let main = match main with Some _ -> main | None -> marked in
          go stop ~line_start:false ~file ~main acc
      | '/' when next = '*' ->
          let rec close j =
            if j + 1 >= n then n
            else if text.[j] = '*' && text.[j + 1] = '/' then j + 2
            else close (j + 1)
          in
          go (close (i + 2)) ~line_start ~file ~main acc
      | '/' when next = '/' ->
          go
            (Option.value (String.index_from_opt text i '\n') ~default:n)
            ~line_start ~file ~main acc
      | '"' | '\'' -> token Text (quoted_end text i)
      | '.' when i + 2 < n && next = '.' && text.[i + 2] = '.' -> token Punct (i + 3)
      | '.' when is_digit next -> token Number (number_end text i)
      | c when is_digit c -> token Number (number_end text i)
      | c when is_word_start c -> token Word (word_end text i)
      | _ -> token Punct (i + 1)
  in
  go 0 ~line_start:true ~file:"" ~main:None []

(* Words that say nothing about a function's C types: nullability, `restrict`, which only
   promises the pointers do not overlap, and calling conventions that 64-bit platforms
   ignore. *)
let dropped =
  [
    "__extension__";
    "__restrict";
    "__restrict__";
    "restrict";
    "_Nullable";
    "_Nonnull";
    "_Null_unspecified";
    "__nullable";
    "__nonnull";
    "_Noreturn";
    "__cdecl";
    "__stdcall";
    "__fastcall";
  ]

(* Compilers' own spellings of standard words. *)
let spelled =
  [
    ("__inline", "inline");
    ("__inline__", "inline");
    ("__const", "const");
    ("__volatile", "volatile");
    ("__volatile__", "volatile");
    ("__signed", "signed");
    ("__signed__", "signed");
  ]

(* Words followed by a parenthesized group that says nothing about C types either. *)
let grouped = [ "__attribute__"; "__attribute"; "__declspec"; "_Alignas" ]
let asm_words = [ "__asm__"; "__asm"; "asm" ]
let is_punct text (t : t) = t.kind = Punct && t.text = text

(* The tokens inside the parenthesized group [ts] starts with, and those after it. *)
let group ts =
  match ts with
  | t :: rest when is_punct "(" t ->
      let rec go depth inside = function
        | [] -> (List.rev inside, [])
        | t :: rest when is_punct ")" t && depth = 0 -> (List.rev inside, rest)
        | t :: rest when is_punct ")" t -> go (depth - 1) (t :: inside) rest
        | t :: rest when is_punct "(" t -> go (depth + 1) (t :: inside) rest
        | t :: rest -> go depth (t :: inside) rest
      in
      go 0 [] rest
  | _ -> ([], ts)

(* A string literal's text, without its quotes. *)
let unquoted (t : t) =
  if String.length t.text >= 2 then String.sub t.text 1 (String.length t.text - 2) else t.text

(* [ts] as standard C, after [acc], which holds those already read, newest first. A header
   and what it includes can be a hundred thousand tokens, so this is a loop. *)
let rec standard acc (ts : t list) =
  match ts with
  | [] -> List.rev acc
  | t :: rest when t.kind = Word && List.mem t.text dropped -> standard acc rest
  | t :: rest when t.kind = Word && List.mem_assoc t.text spelled ->
      standard ({ t with text = List.assoc t.text spelled } :: acc) rest
  | t :: rest when t.kind = Word && List.mem t.text grouped -> standard acc (snd (group rest))
  | t :: rest when t.kind = Word && List.mem t.text asm_words ->
      let rec qualifiers = function
        | q :: rest
          when q.kind = Word && List.mem q.text [ "volatile"; "__volatile__"; "goto"; "inline" ] ->
            qualifiers rest
        | rest -> rest
      in
      let inside, rest = group (qualifiers rest) in
      let label =
        String.concat ""
          (List.filter_map
             (fun (s : t) -> if s.kind = Text then Some (unquoted s) else None)
             inside)
      in
      standard ({ t with text = label; kind = Asm_label } :: acc) rest
  | t :: rest -> standard (t :: acc) rest

(** The tokens of a preprocessed header, as standard C, and the file the preprocessor was given,
    when a line marker names it. *)
let tokens text =
  let main, ts = raw text in
  (main, standard [] ts)
