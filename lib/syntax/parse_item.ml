(* Items (grammar §4) and the members inside protocols, impls, derives, extensions,
   actors and extern blocks. *)

open Mori_diag
open Ast
module P = Parse_ctx
module C = Parse_common
module T = Parse_type
module E = Parse_expr

(* The doc comments before the declaration at the cursor. One that follows code on its line is about
   that code, not about the declaration on the next line, so it documents nothing (D0175). *)
let docs_of p =
  let on_own_line (c : Token.comment) = c.comment_newline_before || Option.is_none (P.previous p) in
  List.filter
    (fun (c : Token.comment) -> c.comment_kind = Token.Doc && on_own_line c)
    (P.peek p).comments

let next_is p n (k : Token.kind) = (P.peek_nth p n).kind = k

(** {1 Parameters} *)

(* `self`, `var self`, `name: T`, `label name: T` or `_ name: T`, any but `self` after `var`
   too, which the resolver allows only in an `extern` block (D0120). *)
let param p : param option =
  let start = P.start_of p in
  let finish param = Some { param; span = P.span_from p start } in
  let var_ =
    match (P.kind p, (P.peek_nth p 1).kind) with
    | Keyword Var, Keyword Self -> None
    | Keyword Var, _ -> Some (P.advance p).span
    | _ -> None
  in
  (* Whether the token [n] ahead, a [kind], is the parameter's name. A keyword before a `:` was
     meant as one. *)
  let a_name n : Token.kind -> bool = function
    | Lower _ -> true
    | Keyword _ -> next_is p (n + 1) (Punct Colon)
    | _ -> false
  in
  (* The name at the cursor. *)
  let name () : name =
    match P.kind p with
    | Keyword k ->
        let start = P.start_of p in
        let text = C.keyword_as_name p ~code:Codes.expected_pattern ~what:"a value's name" k in
        { text; span = P.span_from p start }
    | _ ->
        let t = P.advance p in
        { text = E.text_of p t.span; span = t.span }
  in
  let typed label name =
    ignore (C.expect p Colon);
    let annot = T.type_ p in
    finish (Param { var_; label; name; annot })
  in
  match (P.kind p, C.label_at p 0, (P.peek_nth p 1).kind) with
  | Keyword Self, _, _ ->
      ignore (P.advance p);
      finish (Self_param { var_ = false })
  | Keyword Var, _, Keyword Self ->
      ignore (P.advance p);
      ignore (P.advance p);
      finish (Self_param { var_ = true })
  | Underscore, _, kind when a_name 1 kind ->
      let underscore = P.advance p in
      typed (Some (No_label underscore.span)) (name ())
  | _, Some label, kind when a_name 1 kind ->
      let l = P.advance p in
      typed (Some (Label { text = label; span = l.span })) (name ())
  | kind, _, _ when a_name 0 kind -> typed None (name ())
  | _ ->
      C.expected p "a parameter, such as `name: Type`";
      None

(* Whether a parameter starts at the cursor with a keyword that elsewhere starts a statement: the
   `for` of `for time: Duration`, or the `var` of `var self`. *)
let labeled_param p =
  let named n =
    match (P.peek_nth p n).kind with
    | Lower _ | Keyword _ -> next_is p (n + 1) (Punct Colon)
    | _ -> false
  in
  match P.kind p with
  | Keyword Var ->
      next_is p 1 (Keyword Self) || named 1
      || (named 2 && (next_is p 1 Underscore || Option.is_some (C.label_at p 1)))
  | _ -> C.at_label_colon p || (Option.is_some (C.label_at p 0) && named 1)

let params p =
  match C.expect p Lparen with
  | Some opener ->
      List.filter_map Fun.id
        (fst (C.delimited p ~labeled:labeled_param ~opener ~close:Token.Rparen param))
  | None -> []

(** {1 Values} *)

(* After the value of a `const` or `state`, which a newline ends as it does a statement. [first] is
   its first token, and [what] a message's name for it. A declaration after it on the line has
   nothing wrong but its place, so it is read as usual. *)
let end_value p ~first ~what =
  let next = P.peek p in
  let declares =
    match next.kind with
    | Keyword (State | On | Comptime | Derive) -> true
    | kind -> C.starts_statement_only kind
  in
  if declares && (not next.newline_before) && not p.P.recovering then
    P.report p
      (Diagnostic.error Codes.statement_end next.span
         (Printf.sprintf "expected the end of the line after %s, found %s" what (C.found p))
         ~notes:[ "a newline ends its value; there are no `;` separators" ]
         ~fixes:
           [
             Diagnostic.fix "start a new line"
               [ Diagnostic.replace (P.span p p.P.last_stop next.span.start) "\n" ];
           ])
  else E.end_statement p ~first

(** {1 Functions} *)

(* [Built_in] is a top-level function's rule: the body may be missing where the line ends,
   which the resolver allows only in the standard library (D0057). *)

(** Whether a function in this place has a body. *)
type body_rule = Required | Optional | Built_in | Forbidden

(* Whether the declaration being read stops here, with nothing more on its line. *)
let line_ends p = (P.peek p).newline_before || P.at_eof p

let fn_name p =
  match ((P.peek p).kind, (P.peek_nth p 1).kind) with
  | Upper type_name, Punct Dot ->
      let t = P.advance p in
      ignore (P.advance p);
      Option.map
        (fun name -> Fn_in_type { type_name = { text = type_name; span = t.span }; name })
        (C.lower_name p ~what:"a function name")
  | Punct Tilde, _ ->
      ignore (P.advance p);
      Option.map (fun n -> Fn_sigil n) (C.lower_name p ~what:"a sigil name")
  | _ -> Option.map (fun n -> Fn_plain n) (C.lower_name p ~what:"a function name")

let misplaced_member p span message =
  P.report p (Diagnostic.error Codes.misplaced_member span message)

(* `blocking` before `fn` marks a C function that may block (D0114). It is an ordinary name
   anywhere else, as `from` is. *)
let at_blocking p =
  match ((P.peek p).kind, (P.peek_nth p 1).kind) with
  | Lower "blocking", Keyword Fn -> true
  | _ -> false

(* At `blocking fn`: takes `blocking`, reporting it unless the function is C's. *)
let blocking p ~in_extern =
  let span = (P.advance p).span in
  if not in_extern then begin
    (* The fix removes the space after `blocking` too. *)
    let removed = { span with stop = (P.peek p).span.start } in
    P.report p
      (Diagnostic.error Codes.misplaced_blocking span
         "only a function in an `extern` block can be `blocking`"
         ~label:"Mori runs this function itself"
         ~notes:
           [
             "`blocking fn` marks a C function that may block, so a built program runs it on a \
              thread of its own";
           ]
         ~fixes:[ Diagnostic.fix "remove `blocking`" [ Diagnostic.replace removed "" ] ]);
    None
  end
  else Some span

(* Whether [s] is a C identifier, which a symbol must be to be linked. *)
let c_identifier s =
  s <> ""
  && (match s.[0] with 'a' .. 'z' | 'A' .. 'Z' | '_' -> true | _ -> false)
  && String.for_all (function 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_' -> true | _ -> false) s

(* `= "InitWindow"` after a C function's signature names the symbol it binds (D0119). *)
let c_symbol p =
  if P.eat p Assign then
    match C.plain_string p ~what:"a C symbol" with
    | Some (text, span) when c_identifier text -> Some (text, span)
    | Some (text, span) ->
        P.report p
          (Diagnostic.error Codes.c_symbol span
             (Printf.sprintf "`%s` is not a C symbol" (String.escaped text))
             ~label:"not a C identifier"
             ~notes:
               [
                 "a C symbol is a letter or `_`, then letters, digits and `_`, as `\"InitWindow\"` \
                  is";
               ]);
        None
    | None -> None
  else None

(* At `fn`. *)
let fn_def ?blocking p ~comptime ~body:rule : fn_def option =
  ignore (P.advance p);
  Option.map
    (fun fn_name ->
      let type_params = T.type_params p in
      let params = params p in
      let result = if P.eat p Arrow then Some (T.type_ p) else None in
      let c_symbol =
        match rule with Forbidden -> c_symbol p | Required | Optional | Built_in -> None
      in
      let fn_body =
        match rule with
        | Required -> Some (E.body p)
        | Optional -> if P.at p Lbrace then Some (E.body p) else None
        | Built_in -> if line_ends p && not (P.at p Lbrace) then None else Some (E.body p)
        | Forbidden ->
            if P.at p Lbrace then begin
              let b = E.body p in
              misplaced_member p b.span "a function in an `extern` block has no body";
              None
            end
            else None
      in
      { comptime; blocking; fn_name; type_params; params; result; fn_body; c_symbol })
    (fn_name p)

(** {1 Types} *)

let variant_field p : variant_field =
  let start = P.start_of p in
  let field_label = C.label_colon p in
  let field_type = T.type_ p in
  { field_label; field_type; span = P.span_from p start }

(* `| Name` or `| Name(fields)`. The first may lack its bar, which is reported. *)
let variant p : variant option =
  let start = P.start_of p in
  ignore (P.eat p Bar);
  Option.map
    (fun variant_name ->
      let fields =
        if P.at p Lparen && P.continues p then
          let opener = (P.advance p).span in
          fst (C.delimited p ~labeled:C.at_label_colon ~opener ~close:Token.Rparen variant_field)
        else []
      in
      { variant_name; fields; span = P.span_from p start })
    (C.upper_name p ~what:"a variant name")

let variants p =
  let rec loop acc =
    if P.at p Bar then
      let acc = match variant p with Some v -> v :: acc | None -> acc in
      loop acc
    else List.rev acc
  in
  loop []

let record_field p : record_field option =
  let start = P.start_of p in
  Option.map
    (fun field_name ->
      ignore (C.expect p Colon);
      let field_type = T.type_ p in
      { field_name; field_type; span = P.span_from p start })
    (C.lower_name p ~what:"a field name")

(* `type T = A | B(Int)`: a variant type whose first variant has no bar. *)
let bare_first_variant p =
  match ((P.peek p).kind, (P.peek_nth p 1).kind) with
  | Upper _, Punct (Bar | Lparen) -> true
  | _ -> false

let type_body p ~opaque =
  if P.at p Bar then Variants (variants p)
  else if P.at p Lbrace then begin
    let opener = (P.advance p).span in
    Record (List.filter_map Fun.id (fst (C.delimited p ~opener ~close:Token.Rbrace record_field)))
  end
  else if bare_first_variant p then begin
    let at = P.span p (P.start_of p) (P.start_of p) in
    P.report p
      (Diagnostic.error Codes.variant_bar (P.peek p).span "every variant starts with `|`"
         ~notes:
           [ "the first variant too, so that variants line up: `type Shape = | Circle | Square`" ]
         ~fixes:[ Diagnostic.fix "insert `|`" [ Diagnostic.replace at "| " ] ]);
    let first = Option.to_list (variant p) in
    Variants (first @ variants p)
  end
  else begin
    let target = T.type_ p in
    if not opaque then
      P.report p
        (Diagnostic.error Codes.type_alias target.span "type aliases are not part of Mori yet"
           ~notes:
             [
               "`opaque type T = R` makes a new type over `R`, and a variant type starts with `|`: \
                `type T = | R`";
             ]);
    Alias target
  end

(* `derive(Show, Json)`, after a type. It may start a new line (grammar §4). *)
let derives p =
  if P.at_keyword p Derive && next_is p 1 (Punct Lparen) then begin
    ignore (P.advance p);
    let opener = (P.advance p).span in
    List.filter_map Fun.id
      (fst
         (C.delimited p ~opener ~close:Token.Rparen (fun p ->
              C.upper_name p ~what:"a protocol to derive")))
  end
  else []

(* At `type`. A C struct in an extern block is parsed as any type is; the checker holds it to
   a record of C types (D0118). *)
let type_def p ~opaque : type_def option =
  ignore (P.advance p);
  match C.upper_name p ~what:"a type name" with
  | None -> None
  | Some type_name ->
      let type_params = T.type_params p in
      if (not opaque) && (not (P.at p Assign)) && line_ends p then
        Some
          { opaque; type_name; type_params; type_body = Built_in; derives = []; c_struct = false }
      else begin
        ignore (C.expect p Assign);
        let type_body = type_body p ~opaque in
        let derives = derives p in
        Some { opaque; type_name; type_params; type_body; derives; c_struct = false }
      end

let type_item p ~opaque : item_kind =
  match type_def p ~opaque with Some t -> I_type t | None -> I_error

let extern_type p ~opaque : member_kind =
  match type_def p ~opaque with Some t -> M_type t | None -> M_error

(** {1 Members} *)

type container = In_protocol | In_impl | In_derive | In_extend | In_actor | In_extern

let container_name = function
  | In_protocol -> "a protocol"
  | In_impl -> "an `impl`"
  | In_derive -> "a derive"
  | In_extend -> "an `extend` block"
  | In_actor -> "an actor"
  | In_extern -> "an `extern` block"

let fn_rule = function
  | In_protocol -> Optional
  (* The standard library extends its own types with built-in methods (D0057, D0066). *)
  | In_extend -> Built_in
  | In_impl | In_derive | In_actor -> Required
  | In_extern -> Forbidden

(* `on name(params) -> T { ... }`: a handler in an actor, a message in a protocol. *)
let handler p ~container start : member_kind =
  ignore (P.advance p);
  match C.lower_name p ~what:"a message name" with
  | None -> M_error
  | Some handler_name ->
      let params = params p in
      let result = if P.eat p Arrow then Some (T.type_ p) else None in
      let body =
        match container with
        | In_actor -> if line_ends p && not (P.at p Lbrace) then None else Some (E.body p)
        | In_protocol ->
            if P.at p Lbrace then
              misplaced_member p (E.body p).span "a message in a protocol has no body";
            None
        | In_impl | In_derive | In_extend | In_extern ->
            let b = if P.at p Lbrace then Some (E.body p) else None in
            misplaced_member p (P.span_from p start)
              ("a message handler belongs in an actor, not " ^ container_name container);
            b
      in
      M_handler { handler_name; params; result; body }

let state p ~container start : member_kind =
  let first = P.advance p in
  match C.lower_name p ~what:"a state field's name" with
  | None -> M_error
  | Some state_name ->
      ignore (C.expect p Colon);
      let annot = T.type_ p in
      ignore (C.expect p Assign);
      let init = E.expr p in
      end_value p ~first ~what:"a state field";
      (match container with
      | In_actor -> ()
      | In_protocol | In_impl | In_derive | In_extend | In_extern ->
          misplaced_member p (P.span_from p start)
            ("`state` belongs in an actor, not " ^ container_name container));
      M_state { state_name; annot; init }

(* [notes] add to the usual one where `pub` belongs nearby. *)
let misplaced_pub ?(notes = []) ?fix p span =
  let remove = Diagnostic.fix "remove `pub`" [ Diagnostic.replace span "" ] in
  P.report p
    (Diagnostic.error Codes.misplaced_pub span "`pub` does not apply here"
       ~notes:("`pub` marks items, and methods in an `extend` block" :: notes)
       ~fixes:[ Option.value ~default:remove fix ])

(* `pub fn` in an actor, where what other code calls is a handler. *)
let pub_in_actor p (pub : Span.t) =
  match P.kind p with
  | Keyword Fn ->
      let through = P.span p pub.start (P.peek p).span.stop in
      misplaced_pub p pub
        ~notes:
          [
            "other code sends an actor messages, which its `on` handlers take; its `fn`s are its \
             own";
          ]
        ~fix:(Diagnostic.fix "make it a handler, `on`" [ Diagnostic.replace through "on" ])
  | _ -> misplaced_pub p pub

let member p ~container : member =
  let start = P.start_of p in
  let docs = docs_of p in
  let pub =
    if P.at_keyword p Pub then begin
      let span = (P.advance p).span in
      (match container with
      | In_extend -> ()
      | In_extern ->
          misplaced_pub p span
            ~notes:[ "`pub extern \"C\" { ... }` makes each of a block's functions public" ]
      | In_actor -> pub_in_actor p span
      | In_protocol | In_impl | In_derive -> misplaced_pub p span);
      Some span
    end
    else None
  in
  let member =
    match P.kind p with
    | Keyword Fn -> (
        match fn_def p ~comptime:false ~body:(fn_rule container) with
        | Some f -> M_fn f
        | None -> M_error)
    | Lower "blocking" when at_blocking p -> (
        let blocking = blocking p ~in_extern:(container = In_extern) in
        match fn_def ?blocking p ~comptime:false ~body:(fn_rule container) with
        | Some f -> M_fn f
        | None -> M_error)
    | Keyword On -> handler p ~container start
    | Keyword State -> state p ~container start
    | Keyword Type when container = In_extern -> extern_type p ~opaque:false
    (* An opaque struct is parsed whole, so the checker can say what a C struct is (E0112). *)
    | Keyword Opaque when container = In_extern ->
        ignore (P.advance p);
        if P.at_keyword p Type then extern_type p ~opaque:true
        else begin
          C.expected p "keyword `type`";
          M_error
        end
    | _ ->
        C.expected p
          (match container with
          | In_actor -> "`fn`, `on` or `state`"
          | In_protocol -> "`fn` or `on`"
          | In_extern -> "`fn` or `type`"
          | In_impl | In_derive | In_extend -> "`fn`");
        M_error
  in
  { member; span = P.span_from p start; id = P.fresh_id p; docs; pub }

(* A braced list of members. After an error the rest of its line is skipped. *)
let members p ~container =
  match C.expect p Lbrace with
  | None -> []
  | Some opener ->
      P.in_body p (fun () ->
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
              let before = p.P.pos in
              P.begin_statement p;
              let m = member p ~container in
              if p.P.recovering then C.skip_line p;
              if p.P.pos = before then ignore (P.advance p);
              P.synced p;
              loop (m :: acc)
            end
          in
          loop [])

(** {1 Other items} *)

let protocol p : item_kind =
  ignore (P.advance p);
  match C.upper_name p ~what:"a protocol name" with
  | None -> I_error
  | Some protocol_name ->
      let type_params = T.type_params p in
      I_protocol { protocol_name; type_params; members = members p ~container:In_protocol }

let impl p : item_kind =
  ignore (P.advance p);
  let protocol = T.type_ p in
  ignore (C.expect_keyword p For);
  let target = T.type_ p in
  I_impl { protocol; target; members = members p ~container:In_impl }

let derive_item p : item_kind =
  ignore (P.advance p);
  match C.upper_name p ~what:"a protocol name" with
  | None -> I_error
  | Some derived -> (
      ignore (C.expect_keyword p For);
      match C.upper_name p ~what:"a type parameter" with
      | None -> I_error
      | Some target -> I_derive { derived; target; members = members p ~container:In_derive })

let extend p : item_kind =
  ignore (P.advance p);
  let extended = T.type_ p in
  I_extend { extended; members = members p ~container:In_extend }

let actor p : item_kind =
  ignore (P.advance p);
  match C.upper_name p ~what:"an actor name" with
  | None -> I_error
  | Some actor_name ->
      let header = if P.at p Lparen then Some (params p) else None in
      let protocols =
        if P.eat p Colon then
          let rec loop acc =
            let acc =
              match C.qualified p with
              | Some q -> q :: acc
              | None ->
                  C.expected p "a protocol name";
                  acc
            in
            if P.eat p Comma then loop acc else List.rev acc
          in
          loop []
        else []
      in
      I_actor { actor_name; header; protocols; members = members p ~container:In_actor }

let test p : item_kind =
  ignore (P.advance p);
  match C.plain_string p ~what:"a test's name" with
  | None -> I_error
  | Some (test_name, name_span) ->
      I_test { test_name; name_span; test_body = E.body p; example = false }

let const p : item_kind =
  let first = P.advance p in
  (* `const Money.zero` puts the constant in `Money`'s namespace (D0070). *)
  let const_owner =
    match ((P.peek p).kind, (P.peek_nth p 1).kind) with
    | Upper type_name, Punct Dot ->
        let t = P.advance p in
        ignore (P.advance p);
        Some { text = type_name; span = t.span }
    | _ -> None
  in
  let name =
    match P.kind p with
    | Upper text ->
        let name : Ast.name = { text; span = (P.advance p).span } in
        p.P.capitalized <- name :: p.P.capitalized;
        Some name
    | _ -> C.lower_name p ~what:"a constant's name"
  in
  match name with
  | None -> I_error
  | Some const_name ->
      let annot = if P.eat p Colon then Some (T.type_ p) else None in
      if Option.is_some annot && (not (P.at p Assign)) && line_ends p then
        I_const { const_owner; const_name; annot; value = None }
      else begin
        ignore (C.expect p Assign);
        let value = E.expr p in
        end_value p ~first ~what:"a constant";
        I_const { const_owner; const_name; annot; value = Some value }
      end

(* `extern "C" from "z" { ... }`. `from` is an ordinary name except here (D0054). C is the
   only ABI, so any other is reported and the block is read as if it named C. *)
let extern p : item_kind =
  ignore (P.advance p);
  match C.plain_string p ~what:"an ABI string" with
  | None -> I_error
  | Some (abi, span) ->
      if abi <> "C" then
        P.report p
          (Diagnostic.error Codes.extern_abi span
             (Printf.sprintf "Mori calls C functions only, not `%s` ones" abi)
             ~label:"not `\"C\"`"
             ~notes:[ "a library with another ABI usually also offers a C interface" ]
             ~fixes:[ Diagnostic.fix "use the C ABI" [ Diagnostic.replace span "\"C\"" ] ]);
      let library =
        match P.kind p with
        | Lower "from" ->
            ignore (P.advance p);
            Option.map fst (C.plain_string p ~what:"a library name")
        | _ -> None
      in
      I_extern { abi; library; functions = members p ~container:In_extern }

let fn_item ?blocking p ~comptime : item_kind =
  match fn_def ?blocking p ~comptime ~body:Built_in with Some f -> I_fn f | None -> I_error

(* Whether the token [n] ahead starts an item, not counting `pub`. *)
let item_keyword_at p n =
  match (P.peek_nth p n).kind with
  | Keyword (Fn | Type | Opaque | Protocol | Impl | Extend | Actor | Test | Const | Extern) -> true
  | Keyword Comptime -> next_is p (n + 1) (Keyword Fn)
  | Keyword Derive -> ( match (P.peek_nth p (n + 1)).kind with Upper _ -> true | _ -> false)
  | Lower "blocking" -> next_is p (n + 1) (Keyword Fn)
  | _ -> false

(** Whether the tokens at the cursor start an item rather than a statement. *)
let starts_item p = item_keyword_at p 0 || (P.at_keyword p Pub && item_keyword_at p 1)

(** Parses an item, with its doc comments and [pub]. Call it where [starts_item]. *)
let item p : item =
  let start = P.start_of p in
  let docs = docs_of p in
  let pub = if P.at_keyword p Pub then Some (P.advance p).span else None in
  let item =
    match P.kind p with
    | Keyword Fn -> fn_item p ~comptime:false
    | Lower "blocking" when at_blocking p ->
        let blocking = blocking p ~in_extern:false in
        fn_item ?blocking p ~comptime:false
    | Keyword Comptime ->
        ignore (P.advance p);
        if P.at_keyword p Fn then fn_item p ~comptime:true
        else begin
          C.expected p "keyword `fn`";
          I_error
        end
    | Keyword Type -> type_item p ~opaque:false
    | Keyword Opaque ->
        ignore (P.advance p);
        if P.at_keyword p Type then type_item p ~opaque:true
        else begin
          C.expected p "keyword `type`";
          I_error
        end
    | Keyword Protocol -> protocol p
    | Keyword Impl -> impl p
    | Keyword Derive -> derive_item p
    | Keyword Extend -> extend p
    | Keyword Actor -> actor p
    | Keyword Test -> test p
    | Keyword Const -> const p
    | Keyword Extern -> extern p
    | _ ->
        C.expected p "an item after `pub`";
        I_error
  in
  { item; span = P.span_from p start; id = P.fresh_id p; docs; pub }
