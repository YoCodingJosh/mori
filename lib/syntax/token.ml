(* Tokens. A newline is not a token: each token records whether one came before it,
   and the parser uses that to end statements (D0001). Comments ride along as trivia
   on the token that follows them, so the formatter can put them back. *)

open Mori_diag

type keyword =
  | Actor
  | Assert
  | Async
  | Break
  | Comptime
  | Const
  | Continue
  | Derive
  | Else
  | Extend
  | Extern
  | False
  | Finish
  | Fn
  | For
  | Forall
  | If
  | Impl
  | Import
  | In
  | Let
  | Match
  | Module
  | On
  | Opaque
  | Panic
  | Protocol
  | Pub
  | Return
  | Self
  | Send
  | Spawn
  | State
  | Test
  | Todo
  | True
  | Try
  | Type
  | Unsafe
  | Var

type punct =
  | Plus  (** [+] *)
  | Minus  (** [-] *)
  | Star  (** [*] *)
  | Slash  (** [/], when the parser did not ask for a regex *)
  | Percent  (** [%] *)
  | Power  (** [**] *)
  | Eq_eq  (** [==] *)
  | Not_eq  (** [!=] *)
  | Lt  (** [<] *)
  | Le  (** [<=] *)
  | Gt  (** [>] *)
  | Ge  (** [>=] *)
  | Match_op  (** [=~] *)
  | And_and  (** [&&] *)
  | Or_or  (** [||] *)
  | Bang  (** [!] *)
  | Question  (** [?] *)
  | Question_dot  (** [?.] *)
  | Coalesce  (** [??] *)
  | Pipe  (** [|>] *)
  | Dot_dot  (** [..], which only starts a record update's base *)
  | Range_excl  (** [..<] *)
  | Range_incl  (** [..=] *)
  | Assign  (** [=] *)
  | Plus_assign  (** [+=] *)
  | Minus_assign  (** [-=] *)
  | Star_assign  (** [*=] *)
  | Slash_assign  (** [/=] *)
  | Arrow  (** [->] *)
  | Fat_arrow  (** [=>] *)
  | Dot  (** [.] *)
  | Comma  (** [,] *)
  | Colon  (** [:] *)
  | Bar  (** [|] *)
  | Lparen  (** [(] *)
  | Rparen  (** [)] *)
  | Lbracket  (** [\[] *)
  | Rbracket  (** [\]] *)
  | Lbrace  (** [{] *)
  | Rbrace  (** [}] *)
  | Map_open  (** [%{] *)
  | Binary_open  (** [<<] *)
  | Binary_close  (** [>>] *)
  | Tilde  (** [~], as in [comptime fn ~port] *)
  | Hash  (** [#] *)

type time_unit = Ns | Us | Ms | S | M | H

(** [amount] of [unit] in nanoseconds, or [None] past what 64 bits hold (D0179). A whole amount is
    scaled as an integer, since a Float would round it. For a fraction, the range is checked before
    the conversion, whose result outside it depends on the processor. *)
let nanoseconds amount unit =
  let size =
    match unit with
    | Ns -> 1L
    | Us -> 1_000L
    | Ms -> 1_000_000L
    | S -> 1_000_000_000L
    | M -> 60_000_000_000L
    | H -> 3_600_000_000_000L
  in
  match Int64.of_string_opt amount with
  | Some n -> if n <= Int64.div Int64.max_int size then Some (Int64.mul n size) else None
  | None ->
      let ns = Float.round (float_of_string amount *. Int64.to_float size) in
      if ns >= -0x1p63 && ns < 0x1p63 then Some (Int64.of_float ns) else None

(** Which delimiters a string used. Raw strings are their own token. *)
type quote = Quoted | Triple

(** An interpolated string is several tokens, with the expressions' tokens between them:
    ["a #{x} b #{y} c"] is a [Head] "a ", then [x], a [Middle] " b ", then [y], and a [Tail] " c". A
    string with no interpolation is one [Whole] token. *)
type piece = Whole | Head | Middle | Tail

type kind =
  | Lower of string  (** a lowercase identifier other than a keyword *)
  | Upper of string  (** a capitalized identifier *)
  | Underscore  (** [_] alone *)
  | Keyword of keyword
  | Int of string  (** digits without underscores; a hex literal keeps its [0x] *)
  | Float of string  (** as written, without underscores *)
  | Decimal of string  (** [19.99d] holds ["19.99"] *)
  | Duration of { amount : string; unit : time_unit }
  | String of { quote : quote; piece : piece; text : string }
      (** [text] has its escapes applied, and a triple-quoted string's indentation removed (grammar
          §1). *)
  | Raw_string of string
  | Sigil of { name : string; text : string }  (** [~d"2026-12-05"] *)
  | Regex of { pattern : string; flags : string }
  | Punct of punct
  | Foreign of char
      (** [&] or [^], which other languages have for an integer's bits. Mori has no such token; the
          parser says what to write in its place (D0129) *)
  | Eof

type comment_kind = Line | Doc | Shebang

type comment = {
  comment_kind : comment_kind;
  text : string;  (** after the [//], [///] or [#!], up to the end of the line *)
  comment_span : Span.t;
  comment_newline_before : bool;
}
(** A comment whose [comment_newline_before] is false sits at the end of the line before it, as in
    [x = 1 // note]. *)

type t = {
  kind : kind;
  span : Span.t;
  newline_before : bool;
  comments : comment list;  (** trivia between the previous token and this one *)
}

let keyword_text = function
  | Actor -> "actor"
  | Assert -> "assert"
  | Async -> "async"
  | Break -> "break"
  | Comptime -> "comptime"
  | Const -> "const"
  | Continue -> "continue"
  | Derive -> "derive"
  | Else -> "else"
  | Extend -> "extend"
  | Extern -> "extern"
  | False -> "false"
  | Finish -> "finish"
  | Fn -> "fn"
  | For -> "for"
  | Forall -> "forall"
  | If -> "if"
  | Impl -> "impl"
  | Import -> "import"
  | In -> "in"
  | Let -> "let"
  | Match -> "match"
  | Module -> "module"
  | On -> "on"
  | Opaque -> "opaque"
  | Panic -> "panic"
  | Protocol -> "protocol"
  | Pub -> "pub"
  | Return -> "return"
  | Self -> "self"
  | Send -> "send"
  | Spawn -> "spawn"
  | State -> "state"
  | Test -> "test"
  | Todo -> "todo"
  | True -> "true"
  | Try -> "try"
  | Type -> "type"
  | Unsafe -> "unsafe"
  | Var -> "var"

(** Every keyword, in the grammar's order. A unit test checks that this list and [keyword_of_string]
    agree with [keyword_text]. *)
let keywords =
  [
    Actor;
    Assert;
    Async;
    Break;
    Comptime;
    Const;
    Continue;
    Derive;
    Else;
    Extend;
    Extern;
    False;
    Finish;
    Fn;
    For;
    Forall;
    If;
    Impl;
    Import;
    In;
    Let;
    Match;
    Module;
    On;
    Opaque;
    Panic;
    Protocol;
    Pub;
    Return;
    Self;
    Send;
    Spawn;
    State;
    Test;
    Todo;
    True;
    Try;
    Type;
    Unsafe;
    Var;
  ]

let keyword_of_string =
  let table = Hashtbl.create 64 in
  List.iter (fun k -> Hashtbl.replace table (keyword_text k) k) keywords;
  Hashtbl.find_opt table

let punct_text = function
  | Plus -> "+"
  | Minus -> "-"
  | Star -> "*"
  | Slash -> "/"
  | Percent -> "%"
  | Power -> "**"
  | Eq_eq -> "=="
  | Not_eq -> "!="
  | Lt -> "<"
  | Le -> "<="
  | Gt -> ">"
  | Ge -> ">="
  | Match_op -> "=~"
  | And_and -> "&&"
  | Or_or -> "||"
  | Bang -> "!"
  | Question -> "?"
  | Question_dot -> "?."
  | Coalesce -> "??"
  | Pipe -> "|>"
  | Dot_dot -> ".."
  | Range_excl -> "..<"
  | Range_incl -> "..="
  | Assign -> "="
  | Plus_assign -> "+="
  | Minus_assign -> "-="
  | Star_assign -> "*="
  | Slash_assign -> "/="
  | Arrow -> "->"
  | Fat_arrow -> "=>"
  | Dot -> "."
  | Comma -> ","
  | Colon -> ":"
  | Bar -> "|"
  | Lparen -> "("
  | Rparen -> ")"
  | Lbracket -> "["
  | Rbracket -> "]"
  | Lbrace -> "{"
  | Rbrace -> "}"
  | Map_open -> "%{"
  | Binary_open -> "<<"
  | Binary_close -> ">>"
  | Tilde -> "~"
  | Hash -> "#"

(** Every punctuation token, longest first, so the lexer can take the first one whose text matches
    and get the longest match. *)
let puncts_longest_first =
  let all =
    [
      Plus;
      Minus;
      Star;
      Slash;
      Percent;
      Power;
      Eq_eq;
      Not_eq;
      Lt;
      Le;
      Gt;
      Ge;
      Match_op;
      And_and;
      Or_or;
      Bang;
      Question;
      Question_dot;
      Coalesce;
      Pipe;
      Dot_dot;
      Range_excl;
      Range_incl;
      Assign;
      Plus_assign;
      Minus_assign;
      Star_assign;
      Slash_assign;
      Arrow;
      Fat_arrow;
      Dot;
      Comma;
      Colon;
      Bar;
      Lparen;
      Rparen;
      Lbracket;
      Rbracket;
      Lbrace;
      Rbrace;
      Map_open;
      Binary_open;
      Binary_close;
      Tilde;
      Hash;
    ]
  in
  List.stable_sort
    (fun a b -> compare (String.length (punct_text b)) (String.length (punct_text a)))
    all

let time_unit_text = function
  | Ns -> "ns"
  | Us -> "us"
  | Ms -> "ms"
  | S -> "s"
  | M -> "m"
  | H -> "h"

let time_unit_of_string = function
  | "ns" -> Some Ns
  | "us" -> Some Us
  | "ms" -> Some Ms
  | "s" -> Some S
  | "m" -> Some M
  | "h" -> Some H
  | _ -> None
