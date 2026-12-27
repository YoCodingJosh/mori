(* Expressions (grammar §6) and statements (§5). They nest in each other through
   blocks and bodies, so they share one recursive knot. Binary operators climb the
   precedence table in [infix]; prefix operators, `**` and postfix forms bind tighter
   and have their own functions. *)

open Mori_diag
open Ast
module P = Parse_ctx
module C = Parse_common
module T = Parse_type
module Pat = Parse_pattern

let make p expr start : expr = { expr; span = P.span_from p start; id = P.fresh_id p }
let make_stmt p stmt start : stmt = { stmt; span = P.span_from p start; id = P.fresh_id p }
let text_of p (span : Span.t) = String.sub p.P.src.text span.start (Span.length span)

(** {1 Shapes}

    The parser checks the shape of a few expressions: what may be assigned to, what [send] takes,
    and what may take a trailing block. *)

type shape =
  | Name of string
  | Self_ref
  | Index of expr
  | Field of { target : expr; optional : bool }
  | Call of { callee : expr; has_args : bool; has_trailing : bool }
  | Try of expr
  | Other

let shape (e : expr) =
  match e.expr with
  | E_name name -> Name name
  | E_self -> Self_ref
  | E_index { target; _ } -> Index target
  | E_field { target; optional; _ } -> Field { target; optional }
  | E_call { callee; args; trailing } ->
      Call { callee; has_args = Option.is_some args; has_trailing = Option.is_some trailing }
  | E_try inner -> Try inner
  | E_literal _ | E_string _ | E_constructor _ | E_todo | E_unit | E_paren _ | E_tuple _ | E_list _
  | E_map _ | E_record _ | E_block _ | E_if _ | E_match _ | E_binary_literal _ | E_spawn _
  | E_unsafe _ | E_unary _ | E_message _ | E_within _ | E_binary _ | E_error ->
      Other

(* A place: a name or `self`, then any `[...]` and `.field` (grammar §5). *)
let rec is_place e =
  match shape e with
  | Name _ | Self_ref -> true
  | Index target | Field { target; optional = false } -> is_place target
  | Field { optional = true; _ } | Call _ | Try _ | Other -> false

(* A message send: `ref.name(args)` (D0041), and maybe how long it may take (D0152). *)
let is_send (e : expr) =
  let e, _ = limited e in
  match shape e with
  | Call { callee; has_args = true; _ } -> (
      match shape callee with
      | Field { optional = false; _ } -> true
      | Field { optional = true; _ } | Name _ | Self_ref | Index _ | Call _ | Try _ | Other -> false
      )
  | Call { has_args = false; _ } | Name _ | Self_ref | Index _ | Field _ | Try _ | Other -> false

(* What may take a trailing block on its line (D0004): a name, a field or method, an
   index, or a call that has no block yet. *)
let takes_trailing e =
  match shape e with
  | Name _ | Index _ | Field _ -> true
  | Call { has_trailing; _ } -> not has_trailing
  | Self_ref | Try _ | Other -> false

let is_call e =
  match shape e with
  | Call _ -> true
  | Name _ | Self_ref | Index _ | Field _ | Try _ | Other -> false

(* At a `within` that says how long the call [e] may take (D0152). It is no keyword: nothing but an
   operator or the end of the statement can follow a call on its line, so a name there is one. *)
let at_within p e = match P.kind p with Lower "within" -> P.continues p && is_call e | _ -> false

(** {1 Operators} *)

type assoc = Left | Right | Neither

(* An infix token. Bare `..` and the shifts are not Mori operators; they are parsed so
   that the error can say what to write instead (D0032, D0006). *)
type infix_kind = Op of binary_op | Bare_range | Bits of string

type infix = {
  kind : infix_kind;
  level : int;  (** 1 is the loosest *)
  assoc : assoc;
  leads_line : bool;  (** may start a line and continue the expression above (D0001) *)
}

let op ?(leads_line = false) kind level assoc = Some { kind; level; assoc; leads_line }
let comparison_level = 4
let range_level = 6
let sum_level = 11
let product_level = 12

let infix_of : Token.kind -> infix option = function
  | Punct Pipe -> op (Op Pipe) 1 Left ~leads_line:true
  | Punct Or_or -> op (Op Or) 2 Left
  | Punct And_and -> op (Op And) 3 Left
  | Punct Eq_eq -> op (Op Eq) comparison_level Neither
  | Punct Not_eq -> op (Op Not_eq) comparison_level Neither
  | Punct Lt -> op (Op Lt) comparison_level Neither
  | Punct Le -> op (Op Le) comparison_level Neither
  | Punct Gt -> op (Op Gt) comparison_level Neither
  | Punct Ge -> op (Op Ge) comparison_level Neither
  | Punct Match_op -> op (Op Matches) comparison_level Neither
  | Punct Coalesce -> op (Op Coalesce) 5 Right ~leads_line:true
  | Punct Range_excl -> op (Op Range_excl) range_level Neither
  | Punct Range_incl -> op (Op Range_incl) range_level Neither
  | Punct Dot_dot -> op Bare_range range_level Neither
  (* What Mori has methods for, where Rust puts it: looser than `+`, tighter than comparisons. *)
  | Punct Bar -> op (Bits "bit_or") 7 Left
  | Foreign '^' -> op (Bits "bit_xor") 8 Left
  | Foreign '&' -> op (Bits "bit_and") 9 Left
  | Punct Binary_open -> op (Bits "shl") 10 Left
  | Punct Binary_close -> op (Bits "shr") 10 Left
  | Punct Plus -> op (Op Add) sum_level Left
  | Punct Minus -> op (Op Sub) sum_level Left
  | Punct Star -> op (Op Mul) product_level Left
  | Punct Slash -> op (Op Div) product_level Left
  | Punct Percent -> op (Op Rem) product_level Left
  | _ -> None

(* The infix operator at the cursor, if it continues the current expression. *)
let infix_here p =
  P.operator_position p;
  match infix_of (P.kind p) with
  | Some o when P.continues p || o.leads_line -> Some o
  | Some _ | None -> None

let assign_op : Token.kind -> assign_op option = function
  | Punct Assign -> Some Assign
  | Punct Plus_assign -> Some Add_assign
  | Punct Minus_assign -> Some Sub_assign
  | Punct Star_assign -> Some Mul_assign
  | Punct Slash_assign -> Some Div_assign
  | _ -> None

let starts_jump : Token.kind -> bool = function
  | Keyword (Return | Finish | Break | Continue | Panic) -> true
  | _ -> false

(** {1 Errors with hints} *)

let bare_range p (op_token : Token.t) =
  P.report p
    (Diagnostic.error Codes.bare_range op_token.span "`..` is not a range operator"
       ~notes:[ "`..` only starts the base of a record update: `{ ..point, x: 0 }`" ]
       ~fixes:
         [
           Diagnostic.fix "stop before the end: `..<`" [ Diagnostic.replace op_token.span "..<" ];
           Diagnostic.fix "include the end: `..=`" [ Diagnostic.replace op_token.span "..=" ];
         ])

(* Why an operator for an integer's bits is not one, and what else its reader may have meant. *)
let bits_notes = function
  | "shl" | "shr" -> [ "`<<` and `>>` delimit binary literals; shifts are methods (D0006)" ]
  | name ->
      "an integer's bits are methods (D0129)"
      ::
      (match name with
      | "bit_and" -> [ "`&&` joins two `Bool`s" ]
      | "bit_or" -> [ "`||` joins two `Bool`s" ]
      | "bit_xor" -> [ "`**` raises to a power" ]
      | _ -> [])

(* Whether `.name` after [e] would be on part of it: `-x.abs()` is `-(x.abs())`. An operator that
   was itself a mistake is an [E_error] here. *)
let binds_loosely (e : expr) =
  match e.expr with
  | E_unary _ | E_message _ | E_within _ | E_binary _ | E_error -> true
  | E_literal _ | E_string _ | E_name _ | E_self | E_constructor _ | E_todo | E_unit | E_paren _
  | E_tuple _ | E_list _ | E_map _ | E_record _ | E_block _ | E_if _ | E_match _
  | E_binary_literal _ | E_spawn _ | E_unsafe _ | E_index _ | E_field _ | E_call _ | E_try _ ->
      false

(* An operator other languages have for an integer's bits, which Mori has method [name] for: `a >> b`
   is `a.shr(b)`, and `~a`, which has no [right], `a.bit_not()`. *)
let bits p name (op_token : Token.t) (left : expr) (right : expr option) =
  let insert at text = Diagnostic.replace (Span.point ~file:(P.file p) at) text in
  let loose = binds_loosely left in
  let before = if loose then [ insert left.span.start "(" ] else [] in
  let call = (if loose then ")." else ".") ^ name ^ "(" in
  let edits =
    match right with
    | Some right ->
        let gap = P.span p left.span.stop right.span.start in
        before @ [ Diagnostic.replace gap call; insert right.span.stop ")" ]
    | None ->
        let gap = P.span p op_token.span.start left.span.start in
        [ Diagnostic.replace gap (if loose then "(" else ""); insert left.span.stop (call ^ ")") ]
  in
  P.report p
    (Diagnostic.error Codes.bit_operator op_token.span
       (Printf.sprintf "Mori has no `%s` operator" (text_of p op_token.span))
       ~notes:(bits_notes name)
       ~fixes:
         [
           Diagnostic.fix
             (Printf.sprintf "call `.%s(%s)`" name (if Option.is_some right then "..." else ""))
             edits;
         ])

let chained p (op_token : Token.t) (middle : expr) ~level =
  if level = comparison_level then
    P.report p
      (Diagnostic.error Codes.chained_comparison op_token.span "comparisons do not chain"
         ~notes:[ "`a < b < c` would compare a `Bool` with `c`" ]
         ~fixes:
           [
             Diagnostic.fix "compare each pair, joined with `&&`"
               [
                 Diagnostic.replace
                   (Span.point ~file:(P.file p) middle.span.stop)
                   (" && " ^ text_of p middle.span);
               ];
           ])
  else
    P.report p
      (Diagnostic.error Codes.unexpected_token op_token.span
         "a range cannot be the end of another range; add parentheses")

let fat_arrow p (t : Token.t) =
  P.report p
    (Diagnostic.error Codes.fat_arrow t.span "expected `->`, found `=>`"
       ~notes:[ "match arms and block parameters use `->`; `=>` is only for map entries" ]
       ~fixes:[ Diagnostic.fix "write `->`" [ Diagnostic.replace t.span "->" ] ])

(* `try store.get(key)?` applies `?` before `try`; the fix moves it outside. *)
let not_a_send p (keyword : Token.t) (operand : expr) =
  let fixes =
    match shape operand with
    | Try inner when is_send inner ->
        [
          Diagnostic.fix "apply `?` to the result of the send"
            [
              Diagnostic.replace (Span.point ~file:(P.file p) keyword.span.start) "(";
              Diagnostic.replace (Span.point ~file:(P.file p) inner.span.stop) ")";
            ];
        ]
    | Try _ | Name _ | Self_ref | Index _ | Field _ | Call _ | Other -> []
  in
  P.report p
    (Diagnostic.error Codes.message_send operand.span ~fixes
       (Printf.sprintf "`%s` takes a message send, such as `ref.name(args)`"
          (text_of p keyword.span))
       ~labels:[ Diagnostic.label keyword.span "this needs a message send" ])

let statement_end_error p ~(first : Token.t) =
  let notes =
    match (first.kind, Option.map (fun (t : Token.t) -> t.kind) (P.previous p)) with
    | Lower "while", _ -> [ "Mori has no `while`; `for` is the only loop (D0020)" ]
    | _ when P.kind p = Lower "within" ->
        [
          "`within` comes right after a message to an actor, before any `?`, as `(try \
           store.get(key) within 1s)?` (D0152)";
        ]
    | Lower "within", _ -> [ "`within` goes on the line where its call ends (D0152)" ]
    | _, Some (Punct Question) ->
        [ "`?` passes an error up; a conditional is written `if c { a } else { b }`" ]
    | _ -> [ "a newline ends a statement; there are no `;` separators" ]
  in
  C.expected ~code:Codes.statement_end ~notes p "the end of the statement"

(** {1 Expressions} *)

let rec expr p : expr = binary p 1

(** An expression in the head of an [if], [for] or [match], where the first brace at the top level
    opens the body (D0003). *)
and head_expr p = P.in_head p (fun () -> expr p)

and binary p min =
  let start = P.start_of p in
  climb p start min (unary p) ~chain:None

(* Precedence climbing. [chain] remembers a non-associative operator just applied, so
   that `a < b < c` is reported rather than read as `(a < b) < c`. *)
and climb p start min left ~chain =
  match infix_here p with
  | Some o when o.level >= min ->
      let op_token = P.advance p in
      (match chain with
      | Some (level, middle) when level = o.level -> chained p op_token middle ~level
      | Some _ | None -> ());
      let right =
        binary p (match o.assoc with Right -> o.level | Left | Neither -> o.level + 1)
      in
      let combined = combine p start o op_token left right in
      let chain = match o.assoc with Neither -> Some (o.level, right) | Left | Right -> None in
      climb p start min combined ~chain
  | Some _ | None -> left

and combine p start o op_token left right =
  match o.kind with
  | Op op -> make p (E_binary { op; op_span = op_token.span; left; right }) start
  | Bare_range ->
      bare_range p op_token;
      make p E_error start
  | Bits name ->
      (* An operand that is not there, as in `&x`, was reported and leaves nothing to fix. *)
      let written (e : expr) = Span.length e.span > 0 in
      if written left && written right then bits p name op_token left (Some right);
      make p E_error start

and unary p =
  P.operand_position p;
  let start = P.start_of p in
  let prefix op =
    ignore (P.advance p);
    let operand = unary p in
    make p (E_unary { op; operand }) start
  in
  match P.kind p with
  | Punct Minus -> prefix Neg
  | Punct Bang -> prefix Not
  | Punct Tilde ->
      let op_token = P.advance p in
      let operand = unary p in
      bits p "bit_not" op_token operand None;
      make p E_error start
  | Keyword Send -> message p start Send
  | Keyword Try -> message p start Try_call
  | Keyword Async -> message p start Async
  | _ -> power p

and message p start op =
  let keyword = P.advance p in
  let send = unary p in
  if not (is_send send) then not_a_send p keyword send;
  make p (E_message { op; send }) start

(* `**` binds tighter than prefix operators, so `-x ** 2` is `-(x ** 2)`, and its right
   side may itself be negated: `2 ** -1`. *)
and power p =
  let start = P.start_of p in
  let base = within p start (postfix p) in
  P.operator_position p;
  if P.at p Power && P.continues p then begin
    let op_token = P.advance p in
    let exponent = unary p in
    make p (E_binary { op = Pow; op_span = op_token.span; left = base; right = exponent }) start
  end
  else base

(* `r.m() within limit * 2`: the limit is a product, so `r.count() within 1s + 2` adds to the count. *)
and within p start e =
  if at_within p e then begin
    ignore (P.advance p);
    let limit = binary p product_level in
    make p (E_within { call = e; limit }) start
  end
  else e

and postfix p =
  let start = P.start_of p in
  postfix_loop p start (primary p)

and postfix_loop p start e =
  let continue_with expr = postfix_loop p start (make p expr start) in
  match P.kind p with
  | Punct Lparen when P.continues p ->
      let opener = (P.advance p).span in
      let args = arguments p ~opener ~close:Token.Rparen in
      let trailing = trailing_block p ~call_start:start in
      continue_with (E_call { callee = e; args = Some args; trailing })
  | Punct Lbracket when P.continues p ->
      let opener = (P.advance p).span in
      continue_with (E_index { target = e; args = arguments p ~opener ~close:Token.Rbracket })
  | Punct Dot -> field p e ~optional:false |> Option.fold ~none:e ~some:continue_with
  | Punct Question_dot -> field p e ~optional:true |> Option.fold ~none:e ~some:continue_with
  | Punct Question when P.continues p ->
      ignore (P.advance p);
      continue_with (E_try e)
  | Punct Lbrace when P.continues p && (not p.P.head) && takes_trailing e ->
      continue_with (E_call { callee = e; args = None; trailing = Some (block p) })
  | Punct Lbrace when P.continues p && p.P.head && takes_trailing e && P.block_then_brace p ->
      continue_with (E_call { callee = e; args = None; trailing = Some (head_block p start) })
  | _ -> e

and field p target ~optional =
  ignore (P.advance p);
  Option.map
    (fun field -> E_field { target; field; optional })
    (C.lower_name p ~what:"a field or method name")

(* A call's trailing block, which must start on the callee's line (D0004). *)
and trailing_block p ~call_start =
  if P.at p Lbrace && P.continues p && not p.P.head then Some (block p)
  else if p.P.head && P.continues p && P.block_then_brace p then Some (head_block p call_start)
  else None

(* A block in a head, which D0003 rules out, read as the trailing block it was meant to be, so
   the body after it parses too. The call it ends, from [call_start], gains parentheses in the
   fix, which lift the rule. *)
and head_block p call_start =
  let opener = (P.peek p).span in
  let b = block p in
  let call = P.span_from p call_start in
  P.report p
    (Diagnostic.error Codes.head_block opener
       "a trailing block in the head of an `if`, `for` or `match` needs parentheses"
       ~label:"this `{` would open the body"
       ~notes:
         [
           "the first `{` at the top level of a head opens the body, so a block there must be \
            inside parentheses (D0003)";
         ]
       ~fixes:
         [
           Diagnostic.fix "put the call in parentheses"
             [
               Diagnostic.replace (P.span p call.start call.start) "(";
               Diagnostic.replace (P.span p call.stop call.stop) ")";
             ];
         ]);
  b

and arguments p ~opener ~close = fst (C.delimited p ~opener ~close argument)

(* `value` or `label: value`. *)
and argument p : arg =
  let start = P.start_of p in
  let label = C.label_colon p in
  let value = expr p in
  { label; value; span = P.span_from p start }

and primary p =
  P.operand_position p;
  let start = P.start_of p in
  match C.qualified p with
  | Some name ->
      if P.at p Lbrace && P.continues p && not p.P.head then record p start ~type_name:(Some name)
      else make p (E_constructor name) start
  | None -> (
      let t = P.peek p in
      let simple expr =
        ignore (P.advance p);
        make p expr start
      in
      match t.kind with
      | String { quote; piece = Head; text } -> interpolated p start quote text
      | Lower name -> simple (E_name name)
      | Keyword Self -> simple E_self
      | Keyword Todo -> simple E_todo
      | Punct Lparen -> parenthesized p start
      | Punct Lbracket ->
          let opener = (P.advance p).span in
          make p (E_list (fst (C.delimited p ~opener ~close:Token.Rbracket expr))) start
      | Punct Map_open ->
          let opener = (P.advance p).span in
          make p (E_map (fst (C.delimited p ~opener ~close:Token.Rbrace map_entry))) start
      | Punct Lbrace when not p.P.head -> brace p start
      | Keyword If -> if_expr p start
      | Keyword Match -> match_expr p start
      | Punct Binary_open -> binary_literal p start
      | Keyword Spawn -> spawn p start
      | Keyword Unsafe ->
          ignore (P.advance p);
          make p (E_unsafe (body p)) start
      | kind -> (
          match C.literal kind with
          | Some lit -> simple (E_literal lit)
          | None when match kind with Keyword k -> C.names_already p k | _ -> false ->
              let t = P.advance p in
              make p (E_name (text_of p t.span)) start
          | None ->
              C.expected ~code:Codes.expected_expression p "an expression";
              make p E_error start))

(* `"a #{x} b"` arrives as a Head, the tokens of `x`, and a Tail; a Middle sits
   between two interpolations. *)
and interpolated p start quote first =
  let head = P.advance p in
  (* After a Head or Middle: the interpolated expression, then the piece that resumes
     the string. *)
  let rec after_opening parts =
    let e = P.nested p (fun () -> expr p) in
    resume (Interpolation e :: parts)
  and resume parts =
    match P.kind p with
    | String { piece = Middle; text; _ } ->
        let t = P.advance p in
        after_opening (Text { text; span = t.span } :: parts)
    | String { piece = Tail; text; _ } ->
        let t = P.advance p in
        List.rev (Text { text; span = t.span } :: parts)
    | _ -> (
        let stray = P.missing_span p and found = C.found p in
        match skip_to_string_piece p with
        | `Eof -> List.rev parts
        | `Piece ->
            P.syntax_error p
              (Diagnostic.error Codes.unexpected_token stray
                 (Printf.sprintf "expected `}` to end the interpolation, found %s" found));
            resume parts)
  in
  let parts = after_opening [ Text { text = first; span = head.span } ] in
  make p (E_string { quote; parts }) start

(* Skips to the Middle or Tail that ends the current interpolation. If the file ends
   first, the lexer has already reported the unterminated interpolation. *)
and skip_to_string_piece p =
  let rec go depth =
    match P.kind p with
    | Eof -> `Eof
    | String { piece = Middle | Tail; _ } when depth = 0 -> `Piece
    | String { piece = Head; _ } ->
        ignore (P.advance p);
        go (depth + 1)
    | String { piece = Tail; _ } ->
        ignore (P.advance p);
        go (depth - 1)
    | _ ->
        ignore (P.advance p);
        go depth
  in
  go 0

(* `()`, `(e)` or a tuple `(a, b)`. *)
and parenthesized p start =
  let opener = (P.advance p).span in
  if P.eat p Rparen then make p E_unit start
  else
    let first = P.nested p (fun () -> expr p) in
    if P.eat p Rparen then make p (E_paren first) start
    else if P.eat p Comma then begin
      let rest, _ = C.delimited p ~opener ~close:Token.Rparen expr in
      if rest = [] then
        P.syntax_error p
          (Diagnostic.error Codes.expected_expression (P.span_from p start)
             "a tuple needs two or more elements");
      make p (E_tuple (first :: rest)) start
    end
    else begin
      let rest, _ =
        if C.list_stops p ~close:Token.Rparen then begin
          C.unclosed p ~opener ~close:Token.Rparen;
          ([], None)
        end
        else begin
          C.expected p "`,` or `)`";
          C.skip p ~stop:(fun p -> P.at p Comma || C.list_stops p ~close:Token.Rparen);
          C.delimited p ~opener ~close:Token.Rparen expr
        end
      in
      make p (match rest with [] -> E_paren first | _ -> E_tuple (first :: rest)) start
    end

and map_entry p : map_entry =
  let start = P.start_of p in
  let key = expr p in
  let value =
    match P.kind p with
    | Punct Fat_arrow ->
        ignore (P.advance p);
        expr p
    | Punct Colon ->
        (* `%{ "a": 1 }`, as JSON writes it. *)
        let colon = P.advance p in
        P.report p
          (Diagnostic.error Codes.unexpected_token colon.span
             "expected `=>` between a key and its value, found `:`"
             ~fixes:[ Diagnostic.fix "write `=>`" [ Diagnostic.replace colon.span " =>" ] ]);
        expr p
    | _ ->
        C.expected p "`=>` between a key and its value";
        make p E_error (P.start_of p)
  in
  { key; value; span = P.span_from p start }

(* A `{` in expression position: a record update, a record built from context, or a
   block (D0004). *)
and brace p start =
  match ((P.peek_nth p 1).kind, (P.peek_nth p 2).kind) with
  | Punct Dot_dot, _ | Lower _, Punct Colon -> record p start ~type_name:None
  | _ -> make p (E_block (block p)) start

and record p start ~type_name =
  let opener = (P.advance p).span in
  let base =
    if Option.is_none type_name && P.at p Dot_dot then begin
      ignore (P.advance p);
      let base = P.nested p (fun () -> expr p) in
      if not (P.at p Rbrace) then ignore (C.expect p Comma);
      Some base
    end
    else None
  in
  let fields, _ = C.delimited p ~opener ~close:Token.Rbrace field_init in
  make p (E_record { type_name; base; fields = List.filter_map Fun.id fields }) start

(* `name: value`, or `name` alone, which is a pun. *)
and field_init p : field_init option =
  let start = P.start_of p in
  Option.map
    (fun field ->
      let value = if P.eat p Colon then Some (expr p) else None in
      { field; value; span = P.span_from p start })
    (C.lower_name p ~what:"a field name")

and binary_literal p start =
  let opener = (P.advance p).span in
  let segments, _ = C.delimited p ~opener ~close:Token.Binary_close segment in
  make p (E_binary_literal segments) start

(* `value` or `value: kind`, where the value is a postfix expression (D0030). *)
and segment p : segment =
  let start = P.start_of p in
  let segment = postfix p in
  let segment_kind =
    if P.eat p Colon then C.lower_name p ~what:"a segment kind, such as `u8` or `bytes`" else None
  in
  { segment; segment_kind; span = P.span_from p start }

and spawn p start =
  ignore (P.advance p);
  match C.qualified p with
  | None ->
      C.expected p "the name of an actor";
      make p E_error start
  | Some actor ->
      let args =
        match C.expect p Lparen with
        | Some opener -> arguments p ~opener ~close:Token.Rparen
        | None -> []
      in
      List.iter (check_spawn_argument p) args;
      make p (E_spawn { actor; args }) start

(* Every argument of `spawn` is labeled, or is a name that puns its label (D0041,
   D0046). *)
and check_spawn_argument p (a : arg) =
  let punned =
    match shape a.value with
    | Name _ -> true
    | Self_ref | Index _ | Field _ | Call _ | Try _ | Other -> false
  in
  if Option.is_none a.label && not punned then
    P.report p
      (Diagnostic.error Codes.spawn_label a.span "this argument to `spawn` needs a label"
         ~notes:
           [
             "an actor's header parameters are always passed by label: `spawn Member(name: \
              \"ada\")`";
           ])

(** {1 Blocks and bodies} *)

(* A block is a closure (D0011). It has parameters when its first line, up to `->`,
   reads as a list of patterns; the parser tries that reading and backs out of it. *)
and block p : block =
  let start = P.start_of p in
  let opener = (P.advance p).span in
  P.in_body p (fun () ->
      let params = block_params p in
      let body = statements p ~opener in
      { params; body; span = P.span_from p start })

and block_params p =
  if P.at p Rbrace then []
  else
    let mark = P.save p in
    let patterns =
      P.nested p (fun () ->
          let rec loop acc =
            let acc = Pat.pattern p :: acc in
            if P.eat p Comma then loop acc else List.rev acc
          in
          loop [])
    in
    match P.kind p with
    | Punct Arrow ->
        ignore (P.advance p);
        patterns
    | Punct Fat_arrow ->
        fat_arrow p (P.advance p);
        patterns
    | _ ->
        P.restore p mark;
        []

(** The braces and statements of a function, [if], [for] or match arm. *)
and body p : body =
  let start = P.start_of p in
  match C.expect p Lbrace with
  | Some opener ->
      P.in_body p (fun () ->
          let stmts = statements p ~opener in
          { stmts; span = P.span_from p start })
  | None -> { stmts = []; span = P.span_from p start }

(* Statements up to the `}` that closes the brace at [opener]. *)
and statements p ~opener =
  let rec loop acc =
    if P.at p Rbrace then begin
      ignore (P.advance p);
      P.synced p;
      List.rev acc
    end
    else if P.at_eof p then begin
      C.unclosed p ~opener ~close:Token.Rbrace;
      List.rev acc
    end
    else begin
      let before = p.P.pos and first = P.peek p in
      P.begin_statement p;
      let s = statement p in
      end_statement p ~first;
      if p.P.pos = before then skip_stray p;
      loop (s :: acc)
    end
  in
  loop []

(** After a statement or match arm: the next token must start a new line or close the body. Anything
    else on the line is reported and skipped. *)
and end_statement p ~first =
  if not (P.at p Rbrace || P.at_eof p || (P.peek p).newline_before) then begin
    statement_end_error p ~first;
    C.skip_line p
  end;
  P.synced p

(* A token no statement can start with, such as a stray `)`: the error is already
   reported, so step over it. *)
and skip_stray p =
  if not (P.at p Rbrace || P.at_eof p) then begin
    if not p.P.recovering then C.expected ~code:Codes.expected_expression p "a statement";
    ignore (P.advance p)
  end

(** {1 Control flow} *)

and if_expr p start =
  ignore (P.advance p);
  let condition =
    if P.eat_keyword p Let then begin
      let pattern = Pat.pattern p in
      ignore (C.expect p Assign);
      Cond_let { pattern; value = head_expr p }
    end
    else Cond (head_expr p)
  in
  if P.at p Assign then assignment_in_condition p;
  let then_ = body p in
  let else_ =
    if P.at_keyword p Else && P.continues p then begin
      ignore (P.advance p);
      if P.at_keyword p If then Some (Else_if (if_expr p (P.start_of p))) else Some (Else (body p))
    end
    else None
  in
  make p (E_if { condition; then_; else_ }) start

(* `if a = b {`: the fix compares instead. The rest of the condition is read and
   dropped so the body still parses. *)
and assignment_in_condition p =
  let t = P.advance p in
  P.report p
    (Diagnostic.error Codes.unexpected_token t.span "expected `{`, found `=`"
       ~notes:[ "`=` binds or assigns; a condition compares with `==`" ]
       ~fixes:[ Diagnostic.fix "compare with `==`" [ Diagnostic.replace t.span "==" ] ]);
  ignore (head_expr p)

and match_expr p start =
  ignore (P.advance p);
  let scrutinee = head_expr p in
  let arms =
    match C.expect p Lbrace with
    | Some opener -> P.in_body p (fun () -> arms p ~opener)
    | None -> []
  in
  make p (E_match { scrutinee; arms }) start

and arms p ~opener =
  let rec loop acc =
    if P.at p Rbrace then begin
      ignore (P.advance p);
      P.synced p;
      List.rev acc
    end
    else if P.at_eof p then begin
      C.unclosed p ~opener ~close:Token.Rbrace;
      List.rev acc
    end
    else begin
      let before = p.P.pos and first = P.peek p in
      P.begin_statement p;
      let a = arm p in
      end_arm p ~first;
      if p.P.pos = before then skip_stray p;
      loop (a :: acc)
    end
  in
  loop []

(* After an arm. Other languages end one with a comma, or write several on a line, so those two
   say what to write, and the arms after them are read. *)
and end_arm p ~first =
  let next = P.peek p in
  let ended (t : Token.t) = t.newline_before || t.kind = Punct Rbrace || t.kind = Eof in
  let report ~what label (edit : Diagnostic.edit) =
    P.report p
      (Diagnostic.error Codes.statement_end next.span what
         ~notes:[ "each match arm is on a line of its own, with nothing after it" ]
         ~fixes:[ Diagnostic.fix label [ edit ] ])
  in
  let new_line (from : int) (upto : int) = Diagnostic.replace (P.span p from upto) "\n" in
  if ended next then P.synced p
  else if P.at p Comma then begin
    ignore (P.advance p);
    let what = "a match arm does not end with a `,`" in
    if ended (P.peek p) then report ~what "remove the `,`" (Diagnostic.replace next.span "")
    else report ~what "start a new line" (new_line next.span.start (P.start_of p));
    P.synced p
  end
  else if P.arm_on_line p then
    report ~what:"this match arm is on the same line as the last" "start a new line"
      (new_line p.P.last_stop next.span.start)
  else end_statement p ~first

and arm p : arm =
  let start = P.start_of p in
  let pattern = Pat.pattern p in
  (match P.kind p with
  | Punct Arrow -> ignore (P.advance p)
  | Punct Fat_arrow -> fat_arrow p (P.advance p)
  | _ -> C.expected p "`->` after the pattern");
  let result =
    match P.kind p with
    | Punct Lbrace -> Arm_body (body p)
    | kind when starts_jump kind -> Arm_jump (jump p)
    | _ -> Arm_expr (expr p)
  in
  { pattern; result; span = P.span_from p start; id = P.fresh_id p }

(** {1 Statements} *)

and statement p : stmt =
  let start = P.start_of p in
  let first = P.peek p in
  match first.kind with
  | Keyword Let -> let_statement p start
  | Keyword Var -> var_statement p start
  | Keyword For -> for_statement p start ~comptime:false
  | Keyword Comptime when match (P.peek_nth p 1).kind with Keyword For -> true | _ -> false ->
      ignore (P.advance p);
      for_statement p start ~comptime:true
  | kind when starts_jump kind ->
      let jump = jump p in
      let guard =
        if P.at_keyword p If && P.continues p then (
          ignore (P.advance p);
          Some (expr p))
        else None
      in
      make_stmt p (S_jump { jump; guard }) start
  | Keyword Assert ->
      ignore (P.advance p);
      make_stmt p (S_assert (expr p)) start
  | Keyword Forall -> forall_statement p start
  | Keyword Else -> else_on_new_line p start
  | _ -> expression_statement p start

and let_statement p start =
  ignore (P.advance p);
  let pattern = Pat.pattern p in
  let annot = if P.eat p Colon then Some (T.type_ p) else None in
  ignore (C.expect p Assign);
  let value = expr p in
  let else_ =
    if P.at_keyword p Else && P.continues p then begin
      ignore (P.advance p);
      Some (body p)
    end
    else None
  in
  make_stmt p (S_let { pattern; annot; value; else_ }) start

and var_statement p start =
  ignore (P.advance p);
  let pattern = Pat.pattern p in
  let annot = if P.eat p Colon then Some (T.type_ p) else None in
  ignore (C.expect p Assign);
  let value = expr p in
  make_stmt p (S_var { pattern; annot; value }) start

and for_statement p start ~comptime =
  ignore (P.advance p);
  let pattern = Pat.pattern p in
  ignore (C.expect_keyword p In);
  let iterable = head_expr p in
  let body = body p in
  make_stmt p (S_for { comptime; pattern; iterable; body }) start

(* `return` and `finish` take a value only if one starts on the same line (grammar §5). *)
and jump p : jump =
  let start = P.start_of p in
  let value () =
    let ends = P.at p Rbrace || P.at_eof p || P.at_keyword p If || not (P.continues p) in
    if ends then None else Some (expr p)
  in
  let t = P.advance p in
  let jump =
    match t.kind with
    | Keyword Return -> J_return (value ())
    | Keyword Finish -> J_finish (value ())
    | Keyword Break -> J_break
    | Keyword Continue -> J_continue
    | Keyword Panic -> (
        match C.expect p Lparen with
        | Some opener ->
            let message = P.nested p (fun () -> expr p) in
            if not (P.eat p Rparen) then C.unclosed p ~opener ~close:Token.Rparen;
            J_panic message
        | None -> J_panic (make p E_error (P.start_of p)))
    | _ -> Ice.fail "Parse_expr.jump: called at %s" (C.describe t)
  in
  { jump; span = P.span_from p start }

and forall_statement p start =
  ignore (P.advance p);
  let rec bindings acc =
    let acc = match forall_binding p with Some b -> b :: acc | None -> acc in
    if P.eat p Comma then bindings acc else List.rev acc
  in
  let bindings = bindings [] in
  let body = body p in
  make_stmt p (S_forall { bindings; body }) start

(* `xs: List[Int]` draws generated values; `size in 1..=6` draws from a range. *)
and forall_binding p =
  match C.lower_name p ~what:"a name to bind" with
  | None -> None
  | Some name ->
      if P.eat p Colon then Some (Forall_type { name; annot = T.type_ p })
      else if P.eat_keyword p In then Some (Forall_in { name; values = head_expr p })
      else begin
        C.expected p "`:` and a type, or `in` and values";
        None
      end

(* `}` then `else` on the next line: the `if` ended at the newline. The fix joins the
   lines; the `else` branch is read and dropped. *)
and else_on_new_line p start =
  let previous = P.previous p in
  let t = P.advance p in
  let fixes =
    match previous with
    | Some { kind = Punct Rbrace; span; _ } ->
        [
          Diagnostic.fix "move `else` up after the `}`"
            [ Diagnostic.replace (P.span p span.stop t.span.start) " " ];
        ]
    | Some _ | None -> []
  in
  P.report p
    (Diagnostic.error Codes.else_newline t.span "`else` must follow the `}` on the same line"
       ~notes:[ "a newline after `}` ends the `if` (D0001)" ]
       ~fixes);
  if P.at_keyword p If then ignore (if_expr p (P.start_of p)) else ignore (body p);
  make_stmt p S_error start

and expression_statement p start =
  let place = expr p in
  P.operator_position p;
  match assign_op (P.kind p) with
  | Some op when P.continues p ->
      ignore (P.advance p);
      let value = expr p in
      if not (is_place place) then
        P.report p
          (Diagnostic.error Codes.not_a_place place.span "this cannot be assigned to"
             ~notes:
               [
                 "a place is a `var` binding, a `state` field or `self`, followed by any `[...]` \
                  or `.field`";
               ]);
      make_stmt p (S_assign { place; op; value }) start
  | Some _ | None -> make_stmt p (S_expr place) start
