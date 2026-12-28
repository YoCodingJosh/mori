(* Expressions (grammar §6) and statements (§5).

   Every line break this module offers is one the grammar allows (D0001): inside
   brackets, after a binary operator or a comma, and before `.`, `?.`, `??` or `|>`.
   It never breaks before a call's `(`, a trailing block's `{`, an `else` or a
   postfix `if`, where a newline would change what the code means.

   Documents are built in source order, with `let`, because building a node takes the
   comments before it (see [Trivia.reach]). *)

open Mori_syntax
open Ast
open Doc
module L = Layout
module Tr = Trivia
module Ty = Fmt_type
module Pat = Fmt_pattern

(** {1 Operators} *)

let binary_op_text = function
  | Add -> "+"
  | Sub -> "-"
  | Mul -> "*"
  | Div -> "/"
  | Rem -> "%"
  | Pow -> "**"
  | Eq -> "=="
  | Not_eq -> "!="
  | Lt -> "<"
  | Le -> "<="
  | Gt -> ">"
  | Ge -> ">="
  | Matches -> "=~"
  | And -> "&&"
  | Or -> "||"
  | Coalesce -> "??"
  | Range_excl -> "..<"
  | Range_incl -> "..="
  | Pipe -> "|>"

(* Binding strength, loosest first, as in the parser's table. *)
let level = function
  | Pipe -> 1
  | Or -> 2
  | And -> 3
  | Eq | Not_eq | Lt | Le | Gt | Ge | Matches -> 4
  | Coalesce -> 5
  | Range_excl | Range_incl -> 6
  | Add | Sub -> 8
  | Mul | Div | Rem -> 9
  | Pow -> 10

type shape =
  | Chain  (** a run of one operator level, broken after each operator *)
  | Leading_chain  (** `|>` or `??`, broken before each operator (D0001) *)
  | Right_chain  (** `??`, which groups to the right *)
  | Single  (** a comparison, which does not chain *)
  | Tight  (** a range, which takes no spaces and never breaks *)
  | Power  (** `**`, which never breaks *)

let shape = function
  | Or | And | Add | Sub | Mul | Div | Rem -> Chain
  | Pipe -> Leading_chain
  | Coalesce -> Right_chain
  | Eq | Not_eq | Lt | Le | Gt | Ge | Matches -> Single
  | Range_excl | Range_incl -> Tight
  | Pow -> Power

let assign_text = function
  | Assign -> "="
  | Add_assign -> "+="
  | Sub_assign -> "-="
  | Mul_assign -> "*="
  | Div_assign -> "/="

(** {1 Shapes of expressions} *)

let binary_parts (e : expr) =
  match e.expr with
  | E_binary { op; op_span; left; right } -> Some (op, op_span, left, right)
  | E_literal _ | E_string _ | E_name _ | E_constructor _ | E_self | E_todo | E_unit | E_paren _
  | E_tuple _ | E_list _ | E_map _ | E_record _ | E_block _ | E_if _ | E_match _
  | E_binary_literal _ | E_spawn _ | E_unsafe _ | E_call _ | E_index _ | E_field _ | E_try _
  | E_unary _ | E_message _ | E_within _ | E_error ->
      None

(* An expression that can open on the end of a line and close on a line of its own,
   as `Hit {` ... `}` does as a call's last argument. *)
let huggable (e : expr) =
  match e.expr with
  | E_list (_ :: _) | E_map (_ :: _) | E_tuple _ | E_block { body = _ :: _; _ } -> true
  | E_record { base; fields; _ } -> Option.is_some base || fields <> []
  | E_list [] | E_map [] | E_block { body = []; _ } -> false
  | E_literal _ | E_string _ | E_name _ | E_constructor _ | E_self | E_todo | E_unit | E_paren _
  | E_if _ | E_match _ | E_binary_literal _ | E_spawn _ | E_unsafe _ | E_call _ | E_index _
  | E_field _ | E_try _ | E_unary _ | E_message _ | E_within _ | E_binary _ | E_error ->
      false

(* Whether [e] ends in the limit of a call, as `try w.estimate() within 1s` does. A `+` after it adds
   to the call's result, and looks as if it added to the limit. *)
let rec ends_in_limit (e : expr) =
  match e.expr with
  | E_within _ -> true
  | E_unary { operand = last; _ } | E_message { send = last; _ } | E_binary { right = last; _ } ->
      ends_in_limit last
  | E_literal _ | E_string _ | E_name _ | E_constructor _ | E_self | E_todo | E_unit | E_paren _
  | E_tuple _ | E_list _ | E_map _ | E_record _ | E_block _ | E_if _ | E_match _
  | E_binary_literal _ | E_spawn _ | E_unsafe _ | E_call _ | E_index _ | E_field _ | E_try _
  | E_error ->
      false

(** {1 Postfix chains} *)

(* `a.b(x).c { ... }?` read from the inside out: the head `a`, then its links. *)
type link =
  | Field of { name : name; optional : bool }
  | Call of { callee_stop : int; stop : int; args : arg list option; trailing : block option }
  | Index of { stop : int; args : arg list }
  | Try

let rec unchain (e : expr) links =
  match e.expr with
  | E_field { target; field; optional } -> unchain target (Field { name = field; optional } :: links)
  | E_call { callee; args; trailing } ->
      unchain callee
        (Call { callee_stop = callee.span.stop; stop = e.span.stop; args; trailing } :: links)
  | E_index { target; args } -> unchain target (Index { stop = e.span.stop; args } :: links)
  | E_try inner -> unchain inner (Try :: links)
  | E_literal _ | E_string _ | E_name _ | E_constructor _ | E_self | E_todo | E_unit | E_paren _
  | E_tuple _ | E_list _ | E_map _ | E_record _ | E_block _ | E_if _ | E_match _
  | E_binary_literal _ | E_spawn _ | E_unsafe _ | E_unary _ | E_message _ | E_within _ | E_binary _
  | E_error ->
      (e, links)

let is_field = function Field _ -> true | Call _ | Index _ | Try -> false
let is_call = function Call _ -> true | Field _ | Index _ | Try -> false

(* The head keeps what comes right after it, and the fields that are not methods:
   `env.stdio` in `env.stdio.lines().first()`. *)
let rec split_head head = function
  | ((Call _ | Index _ | Try) as l) :: rest -> split_head (l :: head) rest
  | (Field _ as l) :: (Field _ :: _ as rest) -> split_head (l :: head) rest
  | [ (Field _ as l) ] -> (List.rev (l :: head), [])
  | (Field _ :: (Call _ | Index _ | Try) :: _ as rest) | ([] as rest) -> (List.rev head, rest)

let rec take_while p = function
  | x :: rest when p x ->
      let taken, rest = take_while p rest in
      (x :: taken, rest)
  | rest -> ([], rest)

(* Each segment is one or more fields, then the calls, indexes and `?` after them. *)
let rec segments = function
  | [] -> []
  | links ->
      let fields, rest = take_while is_field links in
      let calls, rest = take_while (fun l -> not (is_field l)) rest in
      (fields @ calls) :: segments rest

(* All on one line, else hugging, else broken. A layout that must break, as a list
   with a blank line in it must, cannot be on one line, so hugging comes first. *)
let hug_alt ~normal ~hugged =
  if hard normal then alt [ hugged; normal ] else alt [ normal; hugged; normal ]

(** {1 Expressions} *)

let rec expr ?(force = false) ctx (e : expr) =
  let comments = L.inline_comments ctx e.span.start in
  comments ^^ expr_kind ~force ctx e

and expr_kind ~force ctx (e : expr) =
  let closer = e.span.stop - 1 in
  match e.expr with
  | E_literal l -> Leaf.literal ctx e.span l
  | E_string { quote = Triple; parts } ->
      Leaf.triple ctx e.span ~reindent:(not (interpolation_spans_lines ctx parts))
  | E_string { quote = Quoted; parts } -> quoted_string ctx parts
  | E_name n -> text n
  | E_constructor q -> Leaf.qualified q
  | E_self -> text "self"
  | E_todo -> text "todo"
  | E_unit -> text "()"
  | E_paren inner ->
      let inner = expr ctx inner in
      let comments = L.inline_comments ctx closer in
      text "(" ^^ inner ^^ comments ^^ text ")"
  | E_tuple es -> exprs ctx ~force ~opener:"(" ~closer:")" ~stop:closer es
  | E_list es -> exprs ctx ~force ~opener:"[" ~closer:"]" ~stop:closer es
  | E_map entries ->
      L.delimited ctx ~force ~padded:true ~opener:"%{" ~closer:"}" ~stop:closer
        (List.map (fun (m : map_entry) -> L.item m.span (fun () -> map_entry ctx m)) entries)
  | E_record { type_name; base; fields } -> record ctx ~force ~stop:closer type_name base fields
  | E_block b -> block ctx ~force b
  | E_if i -> if_expr ctx i
  | E_match { scrutinee; arms } -> match_expr ctx ~stop:closer scrutinee arms
  | E_binary_literal segments ->
      L.delimited ctx ~force ~opener:"<<" ~closer:">>" ~stop:(e.span.stop - 2)
        (List.map (fun (s : segment) -> L.item s.span (fun () -> segment ctx s)) segments)
  | E_spawn { actor; args } ->
      text "spawn " ^^ Leaf.qualified actor ^^ arguments ctx ~stop:closer args
  | E_unsafe b -> text "unsafe " ^^ body ctx b
  | E_call _ | E_index _ | E_field _ | E_try _ -> chain ctx e
  | E_unary { op; operand } -> text (match op with Neg -> "-" | Not -> "!") ^^ expr ctx operand
  | E_message { op; send } ->
      text (match op with Send -> "send " | Try_call -> "try " | Async -> "async ")
      ^^ expr ctx send
  | E_within { call; limit } ->
      let call = expr ctx call in
      call ^^ text " within " ^^ expr ctx limit
  | E_binary _ -> binary ctx e
  | E_error -> Leaf.ice "Fmt_expr.expr: an expression with a syntax error"

and exprs ctx ~force ~opener ~closer ~stop es =
  L.delimited ctx ~force ~opener ~closer ~stop
    (List.map (fun (e : expr) -> L.item e.span (fun () -> expr ctx e)) es)

(* An interpolated string on one line: its text as written, and each interpolation
   laid out flat, since it cannot leave the line. *)
and quoted_string ctx parts =
  concat
    (List.map
       (function
         | Ast.Text { span; _ } -> text (Tr.slice ctx span)
         | Ast.Interpolation e -> text (Doc.render_flat (expr ctx e)))
       parts)

(* Whether a newline sits inside one of a triple-quoted string's interpolations. *)
and interpolation_spans_lines ctx parts =
  let rec go = function
    | Ast.Text { span = a; _ } :: Ast.Interpolation _ :: (Ast.Text { span = b; _ } :: _ as rest) ->
        String.contains (Tr.slice ctx { a with start = a.stop; stop = b.start }) '\n' || go rest
    | (Ast.Text _ | Ast.Interpolation _) :: rest -> go rest
    | [] -> false
  in
  go parts

and map_entry ctx (m : map_entry) =
  let key = expr ctx m.key in
  let value = expr ctx m.value in
  key ^^ text " => " ^^ value

and record ctx ~force ~stop type_name base fields =
  let base =
    match base with
    | Some b ->
        let span = { b.span with start = Tr.token_before ctx b.span.start } in
        [ L.item span (fun () -> text ".." ^^ expr ctx b) ]
    | None -> []
  in
  let field (f : field_init) =
    match f.value with
    | Some v -> Leaf.name f.field ^^ text ": " ^^ expr ctx v
    | None -> Leaf.name f.field
  in
  let fields = List.map (fun (f : field_init) -> L.item f.span (fun () -> field f)) fields in
  let prefix = match type_name with Some q -> Leaf.qualified q ^^ text " " | None -> empty in
  prefix ^^ L.delimited ctx ~force ~padded:true ~opener:"{" ~closer:"}" ~stop (base @ fields)

and segment ctx (s : segment) =
  let value = expr ctx s.segment in
  match s.segment_kind with Some k -> value ^^ text ": " ^^ Leaf.name k | None -> value

(** {2 Calls} *)

and argument ?(force = false) ctx (a : arg) =
  let value = expr ~force ctx a.value in
  match a.label with Some l -> text (l.text ^ ": ") ^^ value | None -> value

(* `(a, b)`. When the last argument can hug the parentheses, as in `Some(Hit {`,
   that layout comes between all on one line and one argument per line. *)
and arguments ctx ?(hug = false) ~stop args =
  let normal () =
    L.delimited ctx ~opener:"(" ~closer:")" ~stop
      (List.map (fun (a : arg) -> L.item a.span (fun () -> argument ctx a)) args)
  in
  let hugged () =
    let rec go = function
      | [] -> []
      | [ last ] -> [ argument ~force:true ctx last ]
      | a :: rest ->
          let d = argument ctx a in
          d :: go rest
    in
    let args = go args in
    text "(" ^^ join (text ", ") args ^^ text ")"
  in
  if hug then hugged ()
  else
    match List.rev args with
    | last :: _ when huggable last.value && not (loose_comments ctx ~stop args) ->
        let normal, hugged = Tr.twice ctx normal hugged in
        hug_alt ~normal ~hugged
    | _ :: _ | [] -> normal ()

(* Whether a comment stands between the arguments that end at [stop]. It keeps one argument per line,
   so none of them hugs the parentheses. *)
and loose_comments ctx ~stop args =
  match args with
  | [] -> false
  | first :: _ ->
      Tr.any_outside ctx
        ~start:(Tr.token_before ctx first.span.start)
        ~stop
        (List.map (fun (a : arg) -> a.span) args)

(* One link of a chain. With [force], a call's last argument or block breaks so that
   it hugs the end of the line. *)
and link ctx ~force = function
  | Field { name; optional } ->
      let comments = L.inline_comments ctx name.span.start in
      comments ^^ text (if optional then "?." else ".") ^^ Leaf.name name
  | Call { callee_stop; stop; args; trailing } ->
      let args =
        match args with
        | None -> empty
        | Some args ->
            let stop =
              match trailing with
              | None -> stop - 1
              | Some _ ->
                  let lparen = Tr.token_from ctx callee_stop in
                  Tr.closer_from ctx
                    (match List.rev args with a :: _ -> a.span.stop | [] -> lparen.span.stop)
            in
            arguments ctx ~hug:(force && Option.is_none trailing) ~stop args
      in
      let trailing =
        match trailing with Some b -> text " " ^^ block ctx ~force b | None -> empty
      in
      args ^^ trailing
  | Index { stop; args } ->
      L.delimited ctx ~opener:"[" ~closer:"]" ~stop:(stop - 1)
        (List.map (fun (a : arg) -> L.item a.span (fun () -> argument ctx a)) args)
  | Try -> text "?"

(* Whether a link's last argument or block can hug the end of its line. *)
and can_hug ctx = function
  | Call { trailing = Some { body = _ :: _; _ }; _ } -> true
  | Call { trailing = None; args = Some args; stop; _ } -> (
      match List.rev args with
      | last :: _ -> huggable last.value && not (loose_comments ctx ~stop:(stop - 1) args)
      | [] -> false)
  | Call { trailing = Some { body = []; _ }; _ } | Call { args = None; trailing = None; _ } -> false
  | Field _ | Index _ | Try -> false

and links ctx ls = concat (List.map (link ctx ~force:false) ls)

(* A chain with two or more method calls fills its line: each call stays while it
   fits, a call whose block or last argument does not fit breaks inside itself while
   its first line fits, and otherwise a new line starts with the call's `.`. *)
and chain ctx (e : expr) =
  let head, all_links = unchain e [] in
  let head_links, rest = split_head [] all_links in
  let head_doc =
    let h = expr ctx head in
    h ^^ links ctx head_links
  in
  let segs = segments rest in
  let calls = List.length (List.filter (List.exists is_call) segs) in
  if calls < 2 then head_doc ^^ concat (List.map (links ctx) segs)
  else
    (* [tail] ends the segment's last line in either layout. *)
    let item ~own_line ~tail seg =
      match List.rev seg with
      | last :: _ when can_hug ctx last ->
          let rec build = function
            | [] -> empty
            | [ l ] -> link ctx ~force:true l
            | l :: ls ->
                let d = link ctx ~force:false l in
                d ^^ build ls
          in
          let doc, hug = Tr.twice ctx (fun () -> links ctx seg) (fun () -> build seg) in
          let tail = tail () in
          fill_item ~own_line ~hug:(hug ^^ tail) (doc ^^ tail)
      | _ :: _ | [] ->
          let doc = links ctx seg in
          fill_item ~own_line (doc ^^ tail ())
    in
    (* The comments before a segment's `.` end the line before it, where they were written, and
       the segment starts the next line. *)
    let comments_before = function
      | (Field { name; _ } :: _) :: _ -> L.comments_at_break ctx name.span.start
      | ((Call _ | Index _ | Try) :: _ | []) :: _ | [] -> empty
    in
    let rec items ~own_line = function
      | [] -> []
      | seg :: rest ->
          let after = ref empty in
          let tail () =
            after := comments_before rest;
            !after
          in
          let it = item ~own_line ~tail seg in
          it :: items ~own_line:(not (is_empty !after)) rest
    in
    let before = comments_before segs in
    let head_doc = head_doc ^^ before in
    head_doc ^^ fill ~indent:2 (items ~own_line:(not (is_empty before)) segs)

(** {2 Binary operators} *)

and binary ctx (e : expr) =
  match binary_parts e with
  | None -> Leaf.ice "Fmt_expr.binary: not a binary expression"
  | Some (op, op_span, left, right) -> (
      match shape op with
      | Tight ->
          let l = expr ctx left in
          let comments = L.inline_comments ctx op_span.start in
          l ^^ comments ^^ text (binary_op_text op) ^^ after_operator ctx ~gap:empty right
      | Power ->
          let l = expr ctx left in
          let comments = L.inline_comments ctx op_span.start in
          l ^^ comments ^^ text " **" ^^ after_operator ctx ~gap:(text " ") right
      | Single -> operator_chain ctx left [ (op, op_span, right) ]
      | Chain | Leading_chain ->
          let first, rest = collect_left (level op) e [] in
          operator_chain ctx first rest
      | Right_chain -> operator_chain ctx left (collect_right (level op) (op, op_span) right))

(* The right side of an operator that no line breaks at, after [gap], except for a comment written
   between the two, which ends the operator's line. *)
and after_operator ctx ~gap (right : expr) =
  let comments = L.inline_comments ctx right.span.start in
  let right = expr ctx right in
  if is_empty comments then gap ^^ right else comments ^^ nest 2 (hardline ^^ right)

(* `a + b - c` is `(a + b) - c`: the operands of one level, read from the left. *)
and collect_left lvl (e : expr) acc =
  match binary_parts e with
  | Some (op, op_span, left, right) when level op = lvl ->
      collect_left lvl left ((op, op_span, right) :: acc)
  | Some _ | None -> (e, acc)

(* `a ?? b ?? c` is `a ?? (b ?? c)`. *)
and collect_right lvl (op, op_span) (right : expr) =
  match binary_parts right with
  | Some (op2, span2, l2, r2) when level op2 = lvl ->
      (op, op_span, l2) :: collect_right lvl (op2, span2) r2
  | Some _ | None -> [ (op, op_span, right) ]

(* Operands joined by operators, all on one line or broken at every operator. A
   comparison whose right side is a list or record may instead open it on the line:
   `assert names == [`. A comment between an operator and its operand ends the line above the
   break, and keeps it. *)
and operator_chain ctx first rest =
  let first_doc = operand_before ctx first rest in
  let comments_around (op_span : Mori_diag.Span.t) (operand : expr) =
    let before = L.comments_at_break ctx op_span.start in
    before ^^ L.comments_at_break ctx operand.span.start
  in
  let step op comments operand =
    match shape op with
    | Leading_chain | Right_chain -> comments ^^ line ^^ text (binary_op_text op ^ " ") ^^ operand
    | Chain | Single | Tight | Power ->
        text (" " ^ binary_op_text op) ^^ comments ^^ line ^^ operand
  in
  let normal steps = group (first_doc ^^ nest 2 (concat steps)) in
  match rest with
  | [ (op, op_span, operand) ] when huggable operand && shape op = Single ->
      let comments = comments_around op_span operand in
      let plain, forced =
        Tr.twice ctx (fun () -> expr ctx operand) (fun () -> expr ~force:true ctx operand)
      in
      let normal = normal [ step op comments plain ] in
      if is_empty comments then
        hug_alt ~normal ~hugged:(first_doc ^^ text (" " ^ binary_op_text op ^ " ") ^^ forced)
      else normal
  | _ :: _ | [] ->
      let rec steps = function
        | [] -> []
        | (op, op_span, operand) :: rest ->
            let comments = comments_around op_span operand in
            let operand = operand_before ctx operand rest in
            step op comments operand :: steps rest
      in
      normal (steps rest)

(* An operand, given the operators after it. Parentheses show that a limit ends before a `+` or `-`:
   `(w.estimate() within 1s) + 500ms`. *)
and operand_before ctx (operand : expr) rest =
  let doc = expr ctx operand in
  match rest with
  | ((Add | Sub), _, _) :: _ when ends_in_limit operand -> text "(" ^^ doc ^^ text ")"
  | _ :: _ | [] -> doc

(** {2 Blocks and bodies} *)

and statements ctx ~stop stmts =
  L.sequence ctx ~stop (List.map (fun (s : stmt) -> L.item s.span (fun () -> stmt ctx s)) stmts)

(* A body that stays on one line when it holds one short statement: an `if` or `else`
   branch, a `let ... else`, a match arm or `unsafe`. *)
and body ctx (b : body) = L.braces (statements ctx ~stop:(b.span.stop - 1) b.stmts)

(* A function's, loop's or test's body, whose statements always take lines of their own. *)
and broken_body ctx (b : body) = L.broken_braces (statements ctx ~stop:(b.span.stop - 1) b.stmts)

and block ctx ?(force = false) (b : block) =
  let head =
    match b.params with
    | [] -> empty
    | ps ->
        let ps = List.map (Pat.pattern ctx) ps in
        join (text ", ") ps ^^ text " ->"
  in
  let opening, inner = statements ctx ~stop:(b.span.stop - 1) b.body in
  if is_empty inner && is_empty opening && not (is_empty head) then text "{ " ^^ head ^^ text " }"
  else L.braces ~force ~head (opening, inner)

(** {2 Control flow} *)

(* An `if` and its `else if`s form one group: on one line, or every branch broken. *)
and if_expr ctx (i : if_expr) =
  let branch (b : body) =
    let opening, inner = statements ctx ~stop:(b.span.stop - 1) b.stmts in
    if is_empty inner && is_empty opening then text "{}"
    else text "{" ^^ opening ^^ nest 2 (line ^^ inner) ^^ line ^^ text "}"
  in
  let rec chain (i : if_expr) =
    let condition = condition ctx i.condition in
    let then_ = branch i.then_ in
    let else_ =
      match i.else_ with
      | None -> empty
      | Some (Else b) -> text " else " ^^ branch b
      | Some (Else_if e) -> (
          let comments = L.inline_comments ctx e.span.start in
          match e.expr with
          | E_if i -> text " else " ^^ comments ^^ chain i
          | E_literal _ | E_string _ | E_name _ | E_constructor _ | E_self | E_todo | E_unit
          | E_paren _ | E_tuple _ | E_list _ | E_map _ | E_record _ | E_block _ | E_match _
          | E_binary_literal _ | E_spawn _ | E_unsafe _ | E_call _ | E_index _ | E_field _ | E_try _
          | E_unary _ | E_message _ | E_within _ | E_binary _ | E_error ->
              Leaf.ice "Fmt_expr.if_expr: an `else if` that is not an `if`")
    in
    text "if " ^^ condition ^^ text " " ^^ then_ ^^ else_
  in
  group (chain i)

and condition ctx = function
  | Cond e -> expr ctx e
  | Cond_let { pattern; value } ->
      let p = Pat.pattern ctx pattern in
      let v = expr ctx value in
      text "let " ^^ p ^^ text " = " ^^ v

and match_expr ctx ~stop scrutinee arms =
  let scrutinee = expr ctx scrutinee in
  let arms = match_arms ctx ~stop arms in
  text "match " ^^ scrutinee ^^ text " " ^^ L.broken_braces arms

(* Arms one per line. Consecutive arms line up their arrows, as gofmt lines up
   columns: a blank line, a comment line or an arm that spans lines ends the run. *)
and match_arms ctx ~stop arms =
  let build (a : arm) () =
    let pattern = Pat.pattern ctx a.pattern in
    let result =
      match a.result with
      | Arm_body b -> body ctx b
      | Arm_jump j -> jump ctx j
      | Arm_expr e -> expr ctx e
    in
    (pattern, result)
  in
  let lines = L.parts ctx ~stop (List.map (fun (a : arm) -> (a.span, build a)) arms) in
  let width (p : _ L.part) = flat_width (fst p.value) in
  (* Split into runs of arms whose arrows line up. *)
  let rec runs current acc = function
    | [] -> List.rev (List.rev current :: acc)
    | (p : _ L.part) :: rest ->
        let current, acc =
          if (p.apart || width p = None) && current <> [] then ([], List.rev current :: acc)
          else (current, acc)
        in
        let current = p :: current in
        let pattern, result = p.value in
        if spans_lines pattern || spans_lines result then runs [] (List.rev current :: acc) rest
        else runs current acc rest
  in
  let laid_out =
    List.concat_map
      (fun run ->
        let column = List.fold_left (fun m p -> max m (Option.value (width p) ~default:0)) 0 run in
        List.map
          (fun (p : _ L.part) ->
            let pattern, result = p.value in
            let pad = column - Option.value (width p) ~default:column in
            { p with value = pattern ^^ text (String.make pad ' ') ^^ text " -> " ^^ result })
          run)
      (runs [] [] lines.parts |> List.filter (fun run -> run <> []))
  in
  (lines.opening, L.assemble { lines with parts = laid_out })

and jump ctx (j : jump) =
  match j.jump with
  | J_return None -> text "return"
  | J_return (Some e) -> text "return " ^^ expr ctx e
  | J_finish None -> text "finish"
  | J_finish (Some e) -> text "finish " ^^ expr ctx e
  | J_break -> text "break"
  | J_continue -> text "continue"
  | J_panic e ->
      (* `panic` takes one expression, not an argument list, so a comma after it is an error. *)
      text "panic"
      ^^ L.delimited ctx ~trailing_comma:false ~opener:"(" ~closer:")" ~stop:(j.span.stop - 1)
           [ L.item e.span (fun () -> expr ctx e) ]

(** {1 Statements} *)

and annotation ctx = function Some t -> text ": " ^^ Ty.type_ ctx t | None -> empty

and stmt ctx (s : stmt) =
  let comments = L.inline_comments ctx s.span.start in
  comments ^^ stmt_kind ctx s

and stmt_kind ctx (s : stmt) =
  match s.stmt with
  | S_let { pattern; annot; value; else_ } ->
      let pattern = Pat.pattern ctx pattern in
      let annot = annotation ctx annot in
      let value = expr ctx value in
      let else_ = match else_ with Some b -> text " else " ^^ body ctx b | None -> empty in
      text "let " ^^ pattern ^^ annot ^^ text " = " ^^ value ^^ else_
  | S_var { pattern; annot; value } ->
      let pattern = Pat.pattern ctx pattern in
      let annot = annotation ctx annot in
      let value = expr ctx value in
      text "var " ^^ pattern ^^ annot ^^ text " = " ^^ value
  | S_assign { place; op; value } ->
      let place = expr ctx place in
      let value = expr ctx value in
      place ^^ text (" " ^ assign_text op ^ " ") ^^ value
  | S_for { comptime; pattern; iterable; body } ->
      let pattern = Pat.pattern ctx pattern in
      let iterable = expr ctx iterable in
      let body = broken_body ctx body in
      (if comptime then text "comptime " else empty)
      ^^ text "for " ^^ pattern ^^ text " in " ^^ iterable ^^ text " " ^^ body
  | S_jump { jump = j; guard } ->
      let j = jump ctx j in
      let guard = match guard with Some g -> text " if " ^^ expr ctx g | None -> empty in
      j ^^ guard
  | S_assert e -> text "assert " ^^ expr ctx e
  | S_forall { bindings; body } ->
      let bindings = List.map (forall_binding ctx) bindings in
      let body = broken_body ctx body in
      text "forall " ^^ join (text ", ") bindings ^^ text " " ^^ body
  | S_expr e -> expr ctx e
  | S_error -> Leaf.ice "Fmt_expr.stmt: a statement with a syntax error"

and forall_binding ctx = function
  | Forall_type { name; annot } -> Leaf.name name ^^ text ": " ^^ Ty.type_ ctx annot
  | Forall_in { name; values } -> Leaf.name name ^^ text " in " ^^ expr ctx values
