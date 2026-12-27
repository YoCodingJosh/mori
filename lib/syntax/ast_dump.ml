(* The syntax tree as S-expressions, for `mori parse` and golden tests. Spans and ids
   are left out so the output reads as the program's shape. *)

open Ast
module S = Sexp

let atom s = S.Atom s
let tagged tag items = S.List (S.Atom tag :: items)
let name (n : name) = atom n.text
let names ns = List.map name ns
let opt f = function Some x -> [ f x ] | None -> []
let error = atom "<error>"

let qualified_text (q : qualified) =
  match q.qualifier with Some m -> m.text ^ "." ^ q.name.text | None -> q.name.text

let qualified q = atom (qualified_text q)

let rec type_ (t : type_expr) =
  match t.ty with
  | T_named { name; args = [] } -> qualified name
  | T_named { name; args } -> S.List (qualified name :: List.map type_ args)
  | T_option inner -> tagged "?" [ type_ inner ]
  | T_unit -> atom "()"
  | T_tuple ts -> tagged "tuple" (List.map type_ ts)
  | T_function { params; result } -> tagged "fn" [ S.List (List.map type_ params); type_ result ]
  | T_error -> error

let literal = function
  | L_int s | L_float s -> atom s
  | L_decimal s -> atom (s ^ "d")
  | L_duration { amount; unit } -> atom (amount ^ Token.time_unit_text unit)
  | L_bool b -> atom (string_of_bool b)
  | L_string { quote = Quoted; text } -> atom (S.quote text)
  | L_string { quote = Triple; text } -> tagged "triple" [ atom (S.quote text) ]
  | L_raw_string text -> atom ("r" ^ S.quote text)
  | L_sigil { sigil; text } -> atom ("~" ^ sigil ^ S.quote text)
  | L_regex { pattern; flags } -> atom ("/" ^ pattern ^ "/" ^ flags)

let segment_kind { kind_name; size } =
  match size with
  | None -> name kind_name
  | Some (Size_int s) -> S.List [ name kind_name; atom s ]
  | Some (Size_name n) -> S.List [ name kind_name; name n ]

let segment_pattern (s : segment_pattern) =
  let value =
    match s.value with Seg_int n -> atom n | Seg_bind n -> name n | Seg_wildcard -> atom "_"
  in
  S.List (value :: opt segment_kind s.kind)

let rec pattern (p : pattern) =
  match p.pat with
  | P_wildcard -> atom "_"
  | P_bind n -> atom n
  | P_literal l -> literal l
  | P_constructor { name; args = None } -> qualified name
  | P_constructor { name; args = Some args } -> S.List (qualified name :: List.map pattern args)
  | P_tuple ps -> tagged "tuple" (List.map pattern ps)
  | P_binary segments -> tagged "bits" (List.map segment_pattern segments)
  | P_error -> error

let binary_op = function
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

let assign_op = function
  | Assign -> "="
  | Add_assign -> "+="
  | Sub_assign -> "-="
  | Mul_assign -> "*="
  | Div_assign -> "/="

let message_op = function Send -> "send" | Try_call -> "try" | Async -> "async"

let rec expr (e : expr) =
  match e.expr with
  | E_literal l -> literal l
  | E_string { quote; parts } ->
      tagged
        (match quote with Quoted -> "str" | Triple -> "triple-str")
        (List.map string_part parts)
  | E_name n -> atom n
  | E_constructor q -> qualified q
  | E_self -> atom "self"
  | E_todo -> atom "todo"
  | E_unit -> atom "()"
  | E_paren inner -> tagged "paren" [ expr inner ]
  | E_tuple es -> tagged "tuple" (List.map expr es)
  | E_list es -> tagged "list" (List.map expr es)
  | E_map entries ->
      tagged "map"
        (List.map (fun (m : map_entry) -> tagged "=>" [ expr m.key; expr m.value ]) entries)
  | E_record { type_name; base; fields } ->
      tagged "record"
        (opt qualified type_name
        @ opt (fun b -> tagged ".." [ expr b ]) base
        @ List.map field_init fields)
  | E_block b -> block b
  | E_if i -> if_expr i
  | E_match { scrutinee; arms } -> tagged "match" (expr scrutinee :: List.map arm arms)
  | E_binary_literal segments -> tagged "bits" (List.map segment segments)
  | E_spawn { actor; args } -> tagged "spawn" (qualified actor :: List.map arg args)
  | E_unsafe b -> tagged "unsafe" (body b)
  | E_call { callee; args = Some args; trailing } ->
      tagged "call"
        ((expr callee :: List.map arg args) @ opt (fun b -> tagged "trailing" [ block b ]) trailing)
  | E_call { callee; args = None; trailing } ->
      tagged "call-block" (expr callee :: opt block trailing)
  | E_index { target; args } -> tagged "index" (expr target :: List.map arg args)
  | E_field { target; field; optional } ->
      tagged (if optional then "?." else ".") [ expr target; name field ]
  | E_try inner -> tagged "?" [ expr inner ]
  | E_unary { op; operand } -> tagged (match op with Neg -> "neg" | Not -> "!") [ expr operand ]
  | E_message { op; send } -> tagged (message_op op) [ expr send ]
  | E_within { call; limit } -> tagged "within" [ expr call; expr limit ]
  | E_binary { op; left; right; _ } -> tagged (binary_op op) [ expr left; expr right ]
  | E_error -> error

and string_part = function Text { text; _ } -> atom (S.quote text) | Interpolation e -> expr e

and field_init (f : field_init) =
  match f.value with Some v -> S.List [ name f.field; expr v ] | None -> S.List [ name f.field ]

and arg (a : arg) =
  match a.label with Some l -> tagged (l.text ^ ":") [ expr a.value ] | None -> expr a.value

and segment (s : segment) = S.List (expr s.segment :: opt name s.segment_kind)

and block (b : block) =
  let params = match b.params with [] -> [] | ps -> [ tagged "params" (List.map pattern ps) ] in
  tagged "block" (params @ List.map stmt b.body)

and body (b : body) = List.map stmt b.stmts

and if_expr { condition; then_; else_ } =
  let condition =
    match condition with
    | Cond e -> expr e
    | Cond_let { pattern = pat; value } -> tagged "let" [ pattern pat; expr value ]
  in
  let else_ =
    match else_ with
    | None -> []
    | Some (Else b) -> [ tagged "else" (body b) ]
    | Some (Else_if e) -> [ tagged "else" [ expr e ] ]
  in
  tagged "if" ([ condition; tagged "then" (body then_) ] @ else_)

and arm (a : arm) =
  let result =
    match a.result with
    | Arm_body b -> tagged "do" (body b)
    | Arm_jump j -> jump j []
    | Arm_expr e -> expr e
  in
  tagged "arm" [ pattern a.pattern; result ]

and jump (j : Ast.jump) guard =
  match j.jump with
  | J_return value -> tagged "return" (opt expr value @ guard)
  | J_finish value -> tagged "finish" (opt expr value @ guard)
  | J_break -> tagged "break" guard
  | J_continue -> tagged "continue" guard
  | J_panic message -> tagged "panic" (expr message :: guard)

and stmt (s : stmt) =
  match s.stmt with
  | S_let { pattern = pat; annot; value; else_ } ->
      tagged "let"
        ((pattern pat :: opt type_ annot)
        @ [ expr value ]
        @ opt (fun b -> tagged "else" (body b)) else_)
  | S_var { pattern = pat; annot; value } ->
      tagged "var" ((pattern pat :: opt type_ annot) @ [ expr value ])
  | S_assign { place; op; value } -> tagged (assign_op op) [ expr place; expr value ]
  | S_for { comptime; pattern = pat; iterable; body = b } ->
      tagged
        (if comptime then "comptime-for" else "for")
        [ pattern pat; expr iterable; tagged "do" (body b) ]
  | S_jump { jump = j; guard } -> jump j (opt (fun g -> tagged "if" [ expr g ]) guard)
  | S_assert e -> tagged "assert" [ expr e ]
  | S_forall { bindings; body = b } ->
      tagged "forall" (List.map forall_binding bindings @ [ tagged "do" (body b) ])
  | S_expr e -> expr e
  | S_error -> error

and forall_binding = function
  | Forall_type { name = n; annot } -> S.List [ name n; type_ annot ]
  | Forall_in { name = n; values } -> S.List [ name n; atom "in"; expr values ]

(** {1 Items} *)

let type_param (t : type_param) =
  match t.bounds with
  | [] -> name t.param_name
  | bounds -> S.List (name t.param_name :: names bounds)

let type_params = function [] -> [] | ps -> [ tagged "type-params" (List.map type_param ps) ]

let param (p : param) =
  match p.param with
  | Self_param { var_ = false } -> atom "self"
  | Self_param { var_ = true } -> S.List [ atom "var"; atom "self" ]
  | Param { var_; label; name = n; annot } ->
      let var_ = match var_ with Some _ -> [ atom "var" ] | None -> [] in
      let label =
        match label with
        | None -> []
        | Some (Label l) -> [ name l ]
        | Some (No_label _) -> [ atom "_" ]
      in
      S.List (var_ @ label @ [ name n; type_ annot ])

let params ps = tagged "params" (List.map param ps)
let pub_flag = function Some _ -> [ atom "pub" ] | None -> []

let fn_name = function
  | Fn_plain n -> name n
  | Fn_in_type { type_name; name = n } -> atom (type_name.text ^ "." ^ n.text)
  | Fn_sigil n -> atom ("~" ^ n.text)

let fn_def ~pub (f : fn_def) =
  tagged "fn"
    (pub_flag pub
    @ (if f.comptime then [ atom "comptime" ] else [])
    @ (match f.blocking with Some _ -> [ atom "blocking" ] | None -> [])
    @ [ fn_name f.fn_name ]
    @ type_params f.type_params
    @ [ params f.params ]
    @ opt (fun t -> tagged "->" [ type_ t ]) f.result
    @ opt (fun b -> tagged "body" (body b)) f.fn_body
    @ opt (fun (s, _) -> tagged "=" [ atom (S.quote s) ]) f.c_symbol)

let docs (comments : Token.comment list) =
  match comments with
  | [] -> []
  | cs -> [ tagged "doc" (List.map (fun (c : Token.comment) -> atom (S.quote c.text)) cs) ]

let variant (v : variant) =
  match v.fields with
  | [] -> name v.variant_name
  | fields ->
      S.List
        (name v.variant_name
        :: List.map
             (fun (f : variant_field) ->
               match f.field_label with
               | Some l -> tagged (l.text ^ ":") [ type_ f.field_type ]
               | None -> type_ f.field_type)
             fields)

let type_body = function
  | Variants vs -> tagged "variants" (List.map variant vs)
  | Record fields ->
      tagged "record"
        (List.map
           (fun (f : record_field) -> S.List [ name f.field_name; type_ f.field_type ])
           fields)
  | Alias t -> tagged "alias" [ type_ t ]
  | Built_in -> atom "built-in"

let type_def ~pub { opaque; type_name; type_params = tps; type_body = b; derives; c_struct } =
  tagged "type"
    (pub_flag pub
    @ (if opaque then [ atom "opaque" ] else [])
    @ (if c_struct then [ atom "c-struct" ] else [])
    @ [ name type_name ]
    @ type_params tps
    @ [ type_body b ]
    @ match derives with [] -> [] | ds -> [ tagged "derive" (names ds) ])

let member (m : member) =
  let shape =
    match m.member with
    | M_fn f -> fn_def ~pub:m.pub f
    | M_handler { handler_name; params = ps; result; body = b } ->
        tagged "on"
          (pub_flag m.pub
          @ [ name handler_name; params ps ]
          @ opt (fun t -> tagged "->" [ type_ t ]) result
          @ opt (fun b -> tagged "body" (body b)) b)
    | M_state { state_name; annot; init } ->
        tagged "state" (pub_flag m.pub @ [ name state_name; type_ annot; expr init ])
    | M_type t -> type_def ~pub:m.pub t
    | M_error -> error
  in
  docs m.docs @ [ shape ]

let members ms = List.concat_map member ms

let item (i : item) =
  let pub = pub_flag i.pub in
  let shape =
    match i.item with
    | I_fn f -> fn_def ~pub:i.pub f
    | I_type t -> type_def ~pub:i.pub t
    | I_protocol { protocol_name; type_params = tps; members = ms } ->
        tagged "protocol" (pub @ [ name protocol_name ] @ type_params tps @ members ms)
    | I_impl { protocol; target; members = ms } ->
        tagged "impl" (pub @ [ type_ protocol; atom "for"; type_ target ] @ members ms)
    | I_derive { derived; target; members = ms } ->
        tagged "derive" (pub @ [ name derived; atom "for"; name target ] @ members ms)
    | I_extend { extended; members = ms } -> tagged "extend" (pub @ [ type_ extended ] @ members ms)
    | I_actor { actor_name; header; protocols; members = ms } ->
        tagged "actor"
          (pub
          @ [ name actor_name ]
          @ opt params header
          @ (match protocols with [] -> [] | ps -> [ tagged ":" (List.map qualified ps) ])
          @ members ms)
    | I_test { test_name; test_body; _ } ->
        tagged "test" (atom (S.quote test_name) :: body test_body)
    | I_const { const_owner; const_name; annot; value } ->
        let full =
          match const_owner with
          | Some o -> atom (o.text ^ "." ^ const_name.text)
          | None -> name const_name
        in
        tagged "const" (pub @ [ full ] @ opt type_ annot @ opt expr value)
    | I_extern { abi; library; functions } ->
        tagged "extern"
          (pub
          @ [ atom (S.quote abi) ]
          @ opt (fun l -> tagged "from" [ atom (S.quote l) ]) library
          @ members functions)
    | I_error -> error
  in
  docs i.docs @ [ shape ]

let import (i : import) =
  let path = atom (String.concat "/" (List.map (fun (n : name) -> n.text) i.path)) in
  let names =
    match i.names with
    | None -> []
    | Some ns when i.braces -> [ S.List (names ns) ]
    | Some ns -> names ns
  in
  tagged "import" (path :: names)

(** The file as a list of S-expressions, one per header, import, item or statement. *)
let file (f : file) =
  opt (fun n -> tagged "module" [ name n ]) f.module_name
  @ List.map import f.imports
  @ List.concat_map (function Top_item i -> item i | Top_stmt s -> [ stmt s ]) f.top

let to_string f = String.concat "\n" (List.map Sexp.to_string (file f)) ^ "\n"
