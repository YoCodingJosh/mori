(* Lexing a whole file at once, for `mori parse --tokens` and tests. The parser
   arrives in M3 and will drive [Lexer.next] itself; until then this guesses where
   the parser would ask for a regex, as JavaScript tools do: after a token that
   cannot end an operand, or at the start of a line outside brackets. *)

open Mori_diag

let ends_operand : Token.kind -> bool = function
  | Lower _ | Upper _ | Underscore | Int _ | Float _ | Decimal _ | Duration _ | Raw_string _
  | Sigil _ | Regex _ ->
      true
  | String { piece = Whole | Tail; _ } -> true
  | String { piece = Head | Middle; _ } -> false
  | Keyword (Self | True | False | Todo) -> true
  | Keyword
      ( Actor | Assert | Async | Break | Comptime | Const | Continue | Derive | Else | Extend
      | Extern | Fn | For | Forall | If | Impl | Import | In | Let | Match | Module | On | Opaque
      | Panic | Protocol | Pub | Return | Send | Spawn | State | Test | Try | Type | Unsafe | Var )
    ->
      false
  | Punct (Rparen | Rbracket | Rbrace | Question | Binary_close) -> true
  | Punct
      ( Plus | Minus | Star | Slash | Percent | Power | Eq_eq | Not_eq | Lt | Le | Gt | Ge
      | Match_op | And_and | Or_or | Bang | Question_dot | Coalesce | Pipe | Dot_dot | Range_excl
      | Range_incl | Assign | Plus_assign | Minus_assign | Star_assign | Slash_assign | Arrow
      | Fat_arrow | Dot | Comma | Colon | Bar | Lparen | Lbracket | Lbrace | Map_open | Binary_open
      | Tilde | Hash ) ->
      false
  | Eof -> false

(* Brackets inside which a newline does not end a statement. *)
let bracket_change : Token.kind -> int = function
  | Punct (Lparen | Lbracket) -> 1
  | Punct (Rparen | Rbracket) -> -1
  | _ -> 0

let wants_regex ~previous ~depth (token : Token.t) =
  (match previous with None -> true | Some kind -> not (ends_operand kind))
  || (token.newline_before && depth = 0)

(** Every token in [src], ending with [Eof], and the diagnostics found. *)
let all (src : Source.t) =
  let rec go state ~previous ~depth tokens diagnostics =
    let step = Lexer.next src state ~regex:false in
    let step =
      match step.token.kind with
      | Punct (Slash | Slash_assign) when wants_regex ~previous ~depth step.token ->
          Lexer.next src state ~regex:true
      | _ -> step
    in
    let tokens = step.token :: tokens in
    let diagnostics = List.rev_append step.diagnostics diagnostics in
    match step.token.kind with
    | Eof -> (List.rev tokens, List.rev diagnostics)
    | kind ->
        go step.state ~previous:(Some kind)
          ~depth:(max 0 (depth + bracket_change kind))
          tokens diagnostics
  in
  go Lexer.start ~previous:None ~depth:0 [] []
