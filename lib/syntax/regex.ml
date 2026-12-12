(* Regex syntax (grammar §1, Regex literals). The lexer keeps a regex literal's text as
   written; this module parses it, reports what is not Mori regex syntax, and lists the
   named captures, which become a match's fields and a match arm's bindings. M7 compiles
   the tree for matching.

   The syntax is Perl's core: literals, `.`, classes such as `[a-z]` and `[^,]`, the
   escapes `\d \w \s` and their negations, anchors `^ $ \b \B`, the quantifiers
   `* + ? {m} {m,} {m,n}` with a lazy `?` after them, alternation, `(?:...)` and
   `(?<name>...)`. A plain `(...)` group is an error, because it would capture text no
   name can reach; lookaround and backreferences are left out. *)

open Mori_diag

type escape = Digit | Not_digit | Word | Not_word | Space | Not_space

type class_item =
  | Single of int  (** a Unicode scalar value *)
  | Range of int * int
  | Escape_set of escape

type node =
  | Empty
  | Literal of int  (** a Unicode scalar value *)
  | Any  (** [.] *)
  | Line_start
  | Line_end
  | Word_boundary
  | Not_word_boundary
  | Escape_class of escape
  | Class of { negated : bool; items : class_item list }
  | Group of { capture : string option; body : node }  (** [None] for [(?:...)] *)
  | Concat of node list
  | Alternation of node list
  | Repeat of { body : node; min : int; max : int option; greedy : bool }

type capture = { name : string; span : Span.t }

type t = {
  tree : node;
  captures : capture list;  (** in the order their groups open *)
  diagnostics : Diagnostic.t list;
}

(** {1 The parser's state} *)

type state = {
  text : string;
  file : int;
  offset : int;  (** where [text] starts in its file *)
  mutable pos : int;
  mutable captures : capture list;  (** newest first *)
  mutable diagnostics : Diagnostic.t list;  (** newest first *)
}

let max_count = 65535
let escapes_note = "the escapes are `\\d \\w \\s \\D \\W \\S \\b \\B \\n \\t \\r` and `\\u{...}`"
let span st start stop = Span.make ~file:st.file ~start:(st.offset + start) ~stop:(st.offset + stop)
let peek st = if st.pos < String.length st.text then Some st.text.[st.pos] else None

let looking_at st s =
  let n = String.length s in
  st.pos + n <= String.length st.text && String.sub st.text st.pos n = s

let report st ?(code = Codes.invalid_regex) ?(notes = []) ?(fixes = []) ?labels start stop message =
  let d = Diagnostic.error ~notes ~fixes ?labels code (span st start stop) message in
  st.diagnostics <- d :: st.diagnostics

let replace st title start stop text =
  Diagnostic.fix title [ Diagnostic.replace (span st start stop) text ]

(* The fix that escapes the character at [at], so it matches itself. *)
let escape_fix st at c =
  replace st (Printf.sprintf "match a literal `%c`" c) at (at + 1) (Printf.sprintf "\\%c" c)

(* The scalar value at the cursor, which moves past it. The lexer has already reported
   invalid UTF-8, so a bad byte stands for U+FFFD here. *)
let scalar st =
  match Chars.utf8_at st.text st.pos with
  | Ok (u, n) ->
      st.pos <- st.pos + n;
      Uchar.to_int u
  | Error n ->
      st.pos <- st.pos + n;
      0xFFFD

(** {1 Escapes} *)

let escape_class = function
  | 'd' -> Some Digit
  | 'D' -> Some Not_digit
  | 'w' -> Some Word
  | 'W' -> Some Not_word
  | 's' -> Some Space
  | 'S' -> Some Not_space
  | _ -> None

let is_ascii_punct c = Char.code c < 0x80 && (not (Chars.is_ident_char c)) && c > ' ' && c <> '\x7f'

(* `\u{...}` after the backslash at [start]; the cursor is on the `u`. *)
let unicode_escape st start =
  st.pos <- st.pos + 1;
  let fail () =
    report st start st.pos "`\\u` needs a Unicode scalar value in hex, in braces, such as `\\u{e9}`";
    0xFFFD
  in
  if peek st <> Some '{' then fail ()
  else
    let digits = st.pos + 1 in
    let rec hex i = if Chars.is_hex (Chars.at st.text i) then hex (i + 1) else i in
    let stop = hex digits in
    if Chars.at st.text stop <> '}' || stop = digits || stop - digits > 6 then (
      st.pos <- (if Chars.at st.text stop = '}' then stop + 1 else stop);
      fail ())
    else begin
      st.pos <- stop + 1;
      let code = int_of_string ("0x" ^ String.sub st.text digits (stop - digits)) in
      if code > 0x10FFFF || (code >= 0xD800 && code <= 0xDFFF) then fail () else code
    end

type escaped = Char of int | Set of escape | Boundary of node | Bad

(* The escape whose backslash is at the cursor. [in_class] rules out the anchors. *)
let escape st ~in_class =
  let start = st.pos in
  st.pos <- st.pos + 1;
  match peek st with
  | None ->
      report st start st.pos "a regex cannot end with `\\`" ~notes:[ "a `\\` is written `\\\\`" ];
      Bad
  | Some c -> (
      match (c, escape_class c) with
      | _, Some e ->
          st.pos <- st.pos + 1;
          Set e
      | 'n', None ->
          st.pos <- st.pos + 1;
          Char 0x0A
      | 't', None ->
          st.pos <- st.pos + 1;
          Char 0x09
      | 'r', None ->
          st.pos <- st.pos + 1;
          Char 0x0D
      | 'u', None -> Char (unicode_escape st start)
      | ('b' | 'B'), None when in_class ->
          st.pos <- st.pos + 1;
          report st start st.pos
            (Printf.sprintf
               "`\\%c` matches a position between characters, so a class cannot hold it" c);
          Bad
      | 'b', None ->
          st.pos <- st.pos + 1;
          Boundary Word_boundary
      | 'B', None ->
          st.pos <- st.pos + 1;
          Boundary Not_word_boundary
      | c, None when Chars.is_digit c || c = 'k' ->
          st.pos <- st.pos + 1;
          report st start st.pos "Mori regexes have no backreferences"
            ~notes:[ "name the group, `(?<name>...)`, and compare the capture in code" ];
          Bad
      | c, None when is_ascii_punct c ->
          st.pos <- st.pos + 1;
          Char (Char.code c)
      | _, None ->
          let _ = scalar st in
          report st start st.pos
            (Printf.sprintf "`%s` is not a regex escape"
               (String.sub st.text start (st.pos - start)))
            ~notes:[ escapes_note ];
          Bad)

(** {1 Classes} *)

(* One member of a class: a scalar value or an escape set, and where it starts. *)
let class_atom st =
  let start = st.pos in
  match peek st with
  | Some '\\' -> (
      match escape st ~in_class:true with
      | Char c -> (start, `Char c)
      | Set e -> (start, `Set e)
      | Boundary _ | Bad -> (start, `Bad))
  | Some _ | None -> (start, `Char (scalar st))

(* A class whose `[` is at the cursor. *)
let char_class st =
  let open_ = st.pos in
  st.pos <- st.pos + 1;
  let negated = peek st = Some '^' in
  if negated then st.pos <- st.pos + 1;
  if peek st = Some ']' then begin
    st.pos <- st.pos + 1;
    report st open_ st.pos "a character class needs at least one character"
      ~notes:[ "a `]` right after the `[` closes the class; write `\\]` to include one" ];
    Class { negated; items = [] }
  end
  else
    let rec items acc =
      match peek st with
      | None ->
          report st open_ (open_ + 1) "this character class has no closing `]`"
            ~notes:[ "a `[` that matches itself is written `\\[`" ];
          List.rev acc
      | Some ']' ->
          st.pos <- st.pos + 1;
          List.rev acc
      | Some _ -> (
          let start, first = class_atom st in
          let is_range =
            peek st = Some '-' && st.pos + 1 < String.length st.text && st.text.[st.pos + 1] <> ']'
          in
          match first with
          | `Char low when is_range -> (
              let dash = st.pos in
              st.pos <- st.pos + 1;
              let high_start, last = class_atom st in
              match last with
              | `Char high when low <= high -> items (Range (low, high) :: acc)
              | `Char _ ->
                  (* Swapping the ends' source text keeps any escapes as written. *)
                  let text a b = String.sub st.text a (b - a) in
                  let swapped = text high_start st.pos ^ "-" ^ text start dash in
                  report st start st.pos
                    (Printf.sprintf "the range `%s` runs backwards" (text start st.pos))
                    ~fixes:[ replace st "swap its ends" start st.pos swapped ];
                  items acc
              | `Set _ ->
                  report st start st.pos "a range must end in a single character, not a class"
                    ~notes:[ "write `-` last in the class to match a `-` itself" ];
                  items acc
              | `Bad -> items acc)
          | `Char c -> items (Single c :: acc)
          | `Set e -> items (Escape_set e :: acc)
          | `Bad -> items acc)
    in
    Class { negated; items = items [] }

(** {1 Groups and capture names} *)

let is_keyword name = Option.is_some (Token.keyword_of_string name)

let valid_name name =
  name <> "" && name <> "_"
  && Chars.is_ident_start name.[0]
  && (not (Chars.is_upper name.[0]))
  && String.for_all Chars.is_ident_char name

(* Checks a capture's name, whose text runs from [start] to [stop] in the pattern, and
   records it if it is valid. *)
let capture_name st name ~start ~stop =
  let code = Codes.capture_name in
  if name <> "" && Chars.is_upper name.[0] && String.for_all Chars.is_ident_char name then
    report st ~code start stop
      (Printf.sprintf "`%s` is capitalized, but a capture becomes a field, which is lowercase" name)
      ~fixes:[ replace st "lowercase it" start stop (String.uncapitalize_ascii name) ]
  else if not (valid_name name) then
    report st ~code start stop
      (if name = "" then "this capture has no name" else Printf.sprintf "`%s` is not a name" name)
      ~notes:[ "a capture's name is a lowercase name, as in `(?<year>\\d{4})`" ]
  else if is_keyword name then
    report st ~code start stop
      (Printf.sprintf "`%s` is a keyword, so no field or binding can have that name" name)
  else
    match List.find_opt (fun (c : capture) -> c.name = name) st.captures with
    | Some first ->
        report st ~code start stop
          (Printf.sprintf "the capture `%s` appears twice" name)
          ~labels:[ Diagnostic.label first.span "first here" ]
          ~notes:[ "each named capture becomes one field of the match" ]
    | None -> st.captures <- { name; span = span st start stop } :: st.captures

type opening = Captures of string option | Lookaround | Unknown

(* What follows a `(` at [open_]; the cursor is past the `(` and moves past the rest of
   the opening. *)
let opening st open_ =
  let after = st.pos in
  if looking_at st "?:" then (
    st.pos <- st.pos + 2;
    Captures None)
  else if looking_at st "?<=" || looking_at st "?<!" || looking_at st "?=" || looking_at st "?!"
  then begin
    st.pos <- (st.pos + if looking_at st "?<" then 3 else 2);
    report st open_ st.pos "Mori regexes have no lookaround"
      ~notes:[ "match more text and pick out the part you want with a named capture" ];
    Lookaround
  end
  else if looking_at st "?<" then begin
    let start = st.pos + 2 in
    let rec close i =
      if i >= String.length st.text || st.text.[i] = ')' then None
      else if st.text.[i] = '>' then Some i
      else close (i + 1)
    in
    match close start with
    | Some stop ->
        st.pos <- stop + 1;
        let name = String.sub st.text start (stop - start) in
        capture_name st name ~start ~stop;
        Captures (if valid_name name && not (is_keyword name) then Some name else None)
    | None ->
        st.pos <- start;
        report st ~code:Codes.capture_name open_ start "this capture's name has no closing `>`"
          ~notes:[ "a named capture is written `(?<name>...)`" ];
        Unknown
  end
  else if looking_at st "?" then begin
    st.pos <- st.pos + 1;
    report st open_ st.pos "Mori regexes have no `(?` groups besides `(?:...)` and `(?<name>...)`"
      ~notes:[ "flags go after the closing `/`, as in `/abc/i`" ];
    Unknown
  end
  else begin
    report st open_ after "a plain group would capture text that no name can reach"
      ~fixes:[ replace st "group without capturing" open_ after "(?:" ]
      ~notes:[ "name the group, `(?<name>...)`, to capture it" ];
    Captures None
  end

(** {1 Repetition} *)

(* A count `{m}`, `{m,}` or `{m,n}` starting at the cursor's `{`: its bounds and where it
   ends, or [None] if the brace does not start one. *)
let count st =
  let text = st.text in
  let digits i =
    let rec go j = if Chars.is_digit (Chars.at text j) then go (j + 1) else j in
    let j = go i in
    if j = i || j - i > 6 then None else Some (int_of_string (String.sub text i (j - i)), j)
  in
  match digits (st.pos + 1) with
  | None -> None
  | Some (min, i) -> (
      match Chars.at text i with
      | '}' -> Some (min, Some min, i + 1)
      | ',' -> (
          if Chars.at text (i + 1) = '}' then Some (min, None, i + 2)
          else
            match digits (i + 1) with
            | Some (max, j) when Chars.at text j = '}' -> Some (min, Some max, j + 1)
            | Some _ | None -> None)
      | _ -> None)

let is_quantifier st =
  match peek st with
  | Some ('*' | '+' | '?') -> true
  | Some '{' -> Option.is_some (count st)
  | Some _ | None -> false

(* The quantifier at the cursor, applied to [body], which started at [start]. *)
let quantified st body ~start ~repeatable =
  let q = st.pos in
  let bounds =
    match peek st with
    | Some '*' ->
        st.pos <- st.pos + 1;
        Some (0, None)
    | Some '+' ->
        st.pos <- st.pos + 1;
        Some (1, None)
    | Some '?' ->
        st.pos <- st.pos + 1;
        Some (0, Some 1)
    | Some '{' -> (
        match count st with
        | Some (min, max, stop) ->
            st.pos <- stop;
            Some (min, max)
        | None -> None)
    | Some _ | None -> None
  in
  match bounds with
  | None -> body
  | Some (min, max) ->
      let greedy = not (peek st = Some '?') in
      if not greedy then st.pos <- st.pos + 1;
      (match max with
      | Some max when min > max ->
          report st q st.pos
            (Printf.sprintf "the count {%d,%d} runs backwards" min max)
            ~fixes:[ replace st "swap its bounds" q st.pos (Printf.sprintf "{%d,%d}" max min) ]
      | Some _ | None -> ());
      if min > max_count || Option.fold ~none:false ~some:(fun m -> m > max_count) max then
        report st q st.pos (Printf.sprintf "a repeat count is at most %d" max_count);
      if not repeatable then
        report st start st.pos "an anchor matches a position, so repeating it means nothing"
          ~fixes:[ replace st "remove the repeat" q st.pos "" ];
      if is_quantifier st then begin
        let again = st.pos in
        let skip = match count st with Some (_, _, stop) -> stop | None -> again + 1 in
        st.pos <- skip;
        report st again st.pos "a repeat cannot repeat again"
          ~notes:[ "group it first, as in `(?:a{2})+`" ]
      end;
      Repeat { body; min; max; greedy }

(** {1 Sequences and alternatives} *)

let rec alternation st ~depth =
  let first = concat st ~depth in
  let rec more acc =
    if peek st = Some '|' then begin
      st.pos <- st.pos + 1;
      more (concat st ~depth :: acc)
    end
    else List.rev acc
  in
  match more [ first ] with [ one ] -> one | branches -> Alternation branches

and concat st ~depth =
  let finish acc = match List.rev acc with [] -> Empty | [ one ] -> one | nodes -> Concat nodes in
  let rec go acc =
    match peek st with
    | None | Some '|' -> finish acc
    | Some ')' when depth > 0 -> finish acc
    | Some ')' ->
        report st st.pos (st.pos + 1) "this `)` closes no group" ~fixes:[ escape_fix st st.pos ')' ];
        st.pos <- st.pos + 1;
        go acc
    | Some (('*' | '+' | '?' | '{') as c) when is_quantifier st ->
        let at = st.pos in
        ignore (quantified st Empty ~start:at ~repeatable:true);
        report st at (at + 1)
          (Printf.sprintf "`%c` has nothing before it to repeat" c)
          ~fixes:[ escape_fix st at c ];
        go acc
    | Some '{' ->
        report st st.pos (st.pos + 1) "a `{` starts a repeat count, such as `{2,5}`"
          ~fixes:[ escape_fix st st.pos '{' ];
        st.pos <- st.pos + 1;
        go (Literal (Char.code '{') :: acc)
    | Some _ ->
        let start = st.pos in
        let node, repeatable = atom st ~depth in
        go (quantified st node ~start ~repeatable :: acc)
  in
  go []

(* One atom and whether a quantifier may follow it. *)
and atom st ~depth =
  match peek st with
  | Some '(' ->
      let open_ = st.pos in
      st.pos <- st.pos + 1;
      let opening = opening st open_ in
      let body = alternation st ~depth:(depth + 1) in
      if peek st = Some ')' then st.pos <- st.pos + 1
      else
        report st open_ (open_ + 1) "this group has no closing `)`"
          ~notes:[ "a `(` that matches itself is written `\\(`" ];
      let capture = match opening with Captures c -> c | Lookaround | Unknown -> None in
      (Group { capture; body }, true)
  | Some '[' -> (char_class st, true)
  | Some '.' ->
      st.pos <- st.pos + 1;
      (Any, true)
  | Some '^' ->
      st.pos <- st.pos + 1;
      (Line_start, false)
  | Some '$' ->
      st.pos <- st.pos + 1;
      (Line_end, false)
  | Some '\\' -> (
      match escape st ~in_class:false with
      | Char c -> (Literal c, true)
      | Set e -> (Escape_class e, true)
      | Boundary b -> (b, false)
      | Bad -> (Empty, true))
  | Some _ | None -> (Literal (scalar st), true)

(** {1 Entry point} *)

(** Parses [pattern], the text between a regex literal's slashes, which starts at byte [offset] of
    file [file]. *)
let parse ~file ~offset pattern =
  let st = { text = pattern; file; offset; pos = 0; captures = []; diagnostics = [] } in
  let tree = alternation st ~depth:0 in
  if st.pos < String.length pattern then Ice.fail "Regex.parse: stopped at %d of %S" st.pos pattern;
  { tree; captures = List.rev st.captures; diagnostics = List.rev st.diagnostics }

(** The names of [pattern]'s captures, in order. *)
let capture_names (t : t) = List.map (fun (c : capture) -> c.name) t.captures
