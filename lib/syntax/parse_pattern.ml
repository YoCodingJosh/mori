(* Patterns (grammar §7). *)

open Mori_diag
open Ast
module P = Parse_ctx
module C = Parse_common

let make p pat start : pattern = { pat; span = P.span_from p start; id = P.fresh_id p }

let negative p start (t : Token.t) =
  match t.kind with
  | Int digits -> make p (P_literal (L_int ("-" ^ digits))) start
  | Float digits -> make p (P_literal (L_float ("-" ^ digits))) start
  | _ -> Ice.fail "Parse_pattern.negative: not a number"

let rec pattern p : pattern =
  P.operand_position p;
  let start = P.start_of p in
  match C.qualified p with
  | Some name -> constructor p start name
  | None -> (
      let t = P.peek p in
      match t.kind with
      | Underscore ->
          ignore (P.advance p);
          make p P_wildcard start
      | Lower name ->
          ignore (P.advance p);
          make p (P_bind name) start
      | Int _ | Float _
      | Keyword (True | False)
      | Regex _
      | String { quote = Quoted; piece = Whole; _ } -> (
          ignore (P.advance p);
          match C.literal t.kind with
          | Some lit -> make p (P_literal lit) start
          | None -> Ice.fail "Parse_pattern.pattern: a literal token without a literal")
      | Punct Minus when is_number (P.peek_nth p 1).kind ->
          ignore (P.advance p);
          negative p start (P.advance p)
      | String { piece = Head; _ } ->
          ignore (C.plain_string p ~what:"a string pattern");
          make p P_error start
      | Punct Lparen -> tuple p start
      | Punct Binary_open -> binary p start
      | Keyword k when names_value (P.peek_nth p 1).kind ->
          make p
            (P_bind (C.keyword_as_name p ~code:Codes.expected_pattern ~what:"a value's name" k))
            start
      | _ ->
          C.expected ~code:Codes.expected_pattern p "a pattern";
          make p P_error start)

(* Whether a pattern's keyword was meant as a name, by what follows it: `let state = 1`, `for type
   in types`, `(on, off)`, `{ match -> match + 1 }`. *)
and names_value : Token.kind -> bool = function
  | Punct (Assign | Colon | Comma | Rparen | Arrow) | Keyword In -> true
  | _ -> false

and is_number : Token.kind -> bool = function Int _ | Float _ -> true | _ -> false

and constructor p start name =
  let args =
    if P.at p Lparen && P.continues p then
      let opener = (P.advance p).span in
      Some (fst (C.delimited p ~opener ~close:Token.Rparen pattern))
    else None
  in
  make p (P_constructor { name; args }) start

(* `(a, b)`. A pattern in parentheses alone is not a tuple, and not a pattern. *)
and tuple p start =
  let opener = (P.advance p).span in
  let items, closing = C.delimited p ~opener ~close:Token.Rparen pattern in
  match (items, closing) with
  | ([] | [ _ ]), Some _ ->
      P.syntax_error p
        (Diagnostic.error Codes.expected_pattern (P.span_from p start)
           "a tuple pattern needs two or more elements");
      make p P_error start
  | _ -> make p (P_tuple items) start

and binary p start =
  let opener = (P.advance p).span in
  let segments, _ = C.delimited p ~opener ~close:Token.Binary_close segment in
  make p (P_binary (List.filter_map Fun.id segments)) start

(* `0xCA`, `size: u16be`, `body: bytes(size)` or `_: bytes`. *)
and segment p : segment_pattern option =
  let start = P.start_of p in
  let value =
    match P.kind p with
    | Int digits ->
        ignore (P.advance p);
        Some (Seg_int digits)
    | Punct Minus when is_number (P.peek_nth p 1).kind -> (
        ignore (P.advance p);
        match (P.advance p).kind with
        | Int digits -> Some (Seg_int ("-" ^ digits))
        | _ ->
            P.syntax_error p
              (Diagnostic.error Codes.expected_pattern (P.span_from p start)
                 "a binary segment's value is a whole number");
            None)
    | Lower text ->
        let t = P.advance p in
        Some (Seg_bind { text; span = t.span })
    | Underscore ->
        ignore (P.advance p);
        Some Seg_wildcard
    | _ ->
        C.expected ~code:Codes.expected_pattern p "a segment: a number, a name or `_`";
        None
  in
  Option.map
    (fun value ->
      let kind = if P.eat p Colon then segment_kind p else None in
      { value; kind; span = P.span_from p start })
    value

and segment_kind p =
  Option.map
    (fun kind_name ->
      let size =
        if P.at p Lparen then begin
          let opener = (P.advance p).span in
          let size =
            match P.kind p with
            | Int digits ->
                ignore (P.advance p);
                Some (Size_int digits)
            | Lower text -> Some (Size_name { text; span = (P.advance p).span })
            | _ ->
                C.expected p "a size: a number or a name";
                None
          in
          if not (P.eat p Rparen) then C.unclosed p ~opener ~close:Token.Rparen;
          size
        end
        else None
      in
      { kind_name; size })
    (C.lower_name p ~what:"a segment kind, such as `u8` or `bytes`")
