(* A map over the syntax tree that rewrites every span, with hooks that replace chosen
   expressions and statement lists. Derive expansion (D0034) copies a derive's functions
   into an impl with it: each copy moves into a file of its own, so the tables later
   stages key by file and offset tell the copies apart, while the offsets still point
   into the derive's text. Doc comments are dropped, since nothing reads a copy's. *)

open Mori_diag
open Ast

type t = {
  span : Span.t -> Span.t;
  on_expr : t -> expr -> expr;  (** [expr], unless a hook replaces it *)
  on_stmts : t -> stmt list -> stmt list;  (** [stmts], unless a hook replaces them *)
  on_type : t -> type_expr -> type_expr;  (** [type_expr], unless a hook replaces it *)
}

let name m (n : name) : name = { n with span = m.span n.span }

let qualified m (q : qualified) : qualified =
  { qualifier = Option.map (name m) q.qualifier; name = name m q.name; span = m.span q.span }

let type_expr m (t : type_expr) : type_expr =
  let ty =
    match t.ty with
    | T_named { name = n; args } ->
        T_named { name = qualified m n; args = List.map (m.on_type m) args }
    | T_option inner -> T_option (m.on_type m inner)
    | T_tuple ts -> T_tuple (List.map (m.on_type m) ts)
    | T_function { params; result } ->
        T_function { params = List.map (m.on_type m) params; result = m.on_type m result }
    | (T_unit | T_error) as k -> k
  in
  { t with ty; span = m.span t.span }

let segment_pattern m (s : segment_pattern) : segment_pattern =
  let value =
    match s.value with Seg_bind n -> Seg_bind (name m n) | (Seg_int _ | Seg_wildcard) as v -> v
  in
  let size = function Size_name n -> Size_name (name m n) | Size_int _ as s -> s in
  let kind =
    Option.map
      (fun (k : segment_kind) -> { kind_name = name m k.kind_name; size = Option.map size k.size })
      s.kind
  in
  { value; kind; span = m.span s.span }

let rec pattern m (p : pattern) : pattern =
  let pat =
    match p.pat with
    | P_constructor { name = n; args } ->
        P_constructor { name = qualified m n; args = Option.map (List.map (pattern m)) args }
    | P_tuple ps -> P_tuple (List.map (pattern m) ps)
    | P_binary segments -> P_binary (List.map (segment_pattern m) segments)
    | (P_wildcard | P_bind _ | P_literal _ | P_error) as k -> k
  in
  { p with pat; span = m.span p.span }

(** {1 Expressions and statements} *)

let rec expr m (e : expr) : expr =
  let ex = m.on_expr m in
  let kind =
    match e.expr with
    | E_string { quote; parts } ->
        let part = function
          | Text { text; span } -> Text { text; span = m.span span }
          | Interpolation inner -> Interpolation (ex inner)
        in
        E_string { quote; parts = List.map part parts }
    | E_constructor q -> E_constructor (qualified m q)
    | E_paren inner -> E_paren (ex inner)
    | E_tuple es -> E_tuple (List.map ex es)
    | E_list es -> E_list (List.map ex es)
    | E_map entries ->
        E_map
          (List.map
             (fun (en : map_entry) ->
               { key = ex en.key; value = ex en.value; span = m.span en.span })
             entries)
    | E_record { type_name; base; fields } ->
        E_record
          {
            type_name = Option.map (qualified m) type_name;
            base = Option.map ex base;
            fields = List.map (field_init m) fields;
          }
    | E_block b -> E_block (block m b)
    | E_if i -> E_if (if_expr m i)
    | E_match { scrutinee; arms } ->
        E_match { scrutinee = ex scrutinee; arms = List.map (arm m) arms }
    | E_binary_literal segments ->
        E_binary_literal
          (List.map
             (fun (s : segment) ->
               {
                 segment = ex s.segment;
                 segment_kind = Option.map (name m) s.segment_kind;
                 span = m.span s.span;
               })
             segments)
    | E_spawn { actor; args } -> E_spawn { actor = qualified m actor; args = List.map (arg m) args }
    | E_unsafe b -> E_unsafe (body m b)
    | E_call { callee; args; trailing } ->
        E_call
          {
            callee = ex callee;
            args = Option.map (List.map (arg m)) args;
            trailing = Option.map (block m) trailing;
          }
    | E_index { target; args } -> E_index { target = ex target; args = List.map (arg m) args }
    | E_field { target; field; optional } ->
        E_field { target = ex target; field = name m field; optional }
    | E_try inner -> E_try (ex inner)
    | E_unary { op; operand } -> E_unary { op; operand = ex operand }
    | E_message { op; send } -> E_message { op; send = ex send }
    | E_within { call; limit } -> E_within { call = ex call; limit = ex limit }
    | E_binary { op; op_span; left; right } ->
        E_binary { op; op_span = m.span op_span; left = ex left; right = ex right }
    | (E_literal _ | E_name _ | E_self | E_todo | E_unit | E_error) as k -> k
  in
  { e with expr = kind; span = m.span e.span }

and field_init m (f : field_init) : field_init =
  { field = name m f.field; value = Option.map (m.on_expr m) f.value; span = m.span f.span }

and arg m (a : arg) : arg =
  { label = Option.map (name m) a.label; value = m.on_expr m a.value; span = m.span a.span }

and block m (b : block) : block =
  { params = List.map (pattern m) b.params; body = m.on_stmts m b.body; span = m.span b.span }

and body m (b : body) : body = { stmts = m.on_stmts m b.stmts; span = m.span b.span }

and if_expr m (i : if_expr) : if_expr =
  let condition =
    match i.condition with
    | Cond c -> Cond (m.on_expr m c)
    | Cond_let { pattern = p; value } ->
        Cond_let { pattern = pattern m p; value = m.on_expr m value }
  in
  let else_ = function Else b -> Else (body m b) | Else_if e -> Else_if (m.on_expr m e) in
  { condition; then_ = body m i.then_; else_ = Option.map else_ i.else_ }

and arm m (a : arm) : arm =
  let result =
    match a.result with
    | Arm_body b -> Arm_body (body m b)
    | Arm_jump j -> Arm_jump (jump m j)
    | Arm_expr e -> Arm_expr (m.on_expr m e)
  in
  { a with pattern = pattern m a.pattern; result; span = m.span a.span }

and jump m (j : jump) : jump =
  let kind =
    match j.jump with
    | J_return e -> J_return (Option.map (m.on_expr m) e)
    | J_finish e -> J_finish (Option.map (m.on_expr m) e)
    | J_panic e -> J_panic (m.on_expr m e)
    | (J_break | J_continue) as k -> k
  in
  { jump = kind; span = m.span j.span }

and stmt m (s : stmt) : stmt =
  let ex = m.on_expr m in
  let kind =
    match s.stmt with
    | S_let { pattern = p; annot; value; else_ } ->
        S_let
          {
            pattern = pattern m p;
            annot = Option.map (m.on_type m) annot;
            value = ex value;
            else_ = Option.map (body m) else_;
          }
    | S_var { pattern = p; annot; value } ->
        S_var { pattern = pattern m p; annot = Option.map (m.on_type m) annot; value = ex value }
    | S_assign { place; op; value } -> S_assign { place = ex place; op; value = ex value }
    | S_for { comptime; pattern = p; iterable; body = b } ->
        S_for { comptime; pattern = pattern m p; iterable = ex iterable; body = body m b }
    | S_jump { jump = j; guard } -> S_jump { jump = jump m j; guard = Option.map ex guard }
    | S_assert e -> S_assert (ex e)
    | S_forall { bindings; body = b } ->
        let binding = function
          | Forall_type { name = n; annot } ->
              Forall_type { name = name m n; annot = m.on_type m annot }
          | Forall_in { name = n; values } -> Forall_in { name = name m n; values = ex values }
        in
        S_forall { bindings = List.map binding bindings; body = body m b }
    | S_expr e -> S_expr (ex e)
    | S_error -> S_error
  in
  { s with stmt = kind; span = m.span s.span }

let stmts m ss = List.map (stmt m) ss

(** A map that rewrites spans with [span] and nothing else. *)
let respan span = { span; on_expr = expr; on_stmts = stmts; on_type = type_expr }

(** {1 Members} *)

let label m = function Label n -> Label (name m n) | No_label span -> No_label (m.span span)

let param m (p : param) : param =
  let kind =
    match p.param with
    | Param { var_; label = l; name = n; annot } ->
        Param
          {
            var_ = Option.map m.span var_;
            label = Option.map (label m) l;
            name = name m n;
            annot = m.on_type m annot;
          }
    | Self_param _ as k -> k
  in
  { param = kind; span = m.span p.span }

let type_param m (tp : type_param) : type_param =
  { param_name = name m tp.param_name; bounds = List.map (name m) tp.bounds; span = m.span tp.span }

let fn_name m = function
  | Fn_plain n -> Fn_plain (name m n)
  | Fn_in_type { type_name; name = n } ->
      Fn_in_type { type_name = name m type_name; name = name m n }
  | Fn_sigil n -> Fn_sigil (name m n)

let fn_def m (f : fn_def) : fn_def =
  {
    f with
    blocking = Option.map m.span f.blocking;
    fn_name = fn_name m f.fn_name;
    type_params = List.map (type_param m) f.type_params;
    params = List.map (param m) f.params;
    result = Option.map (m.on_type m) f.result;
    fn_body = Option.map (body m) f.fn_body;
    c_symbol = Option.map (fun (s, span) -> (s, m.span span)) f.c_symbol;
  }

let type_body m = function
  | Variants vs ->
      Variants
        (List.map
           (fun (v : variant) ->
             {
               variant_name = name m v.variant_name;
               fields =
                 List.map
                   (fun (f : variant_field) ->
                     {
                       field_label = Option.map (name m) f.field_label;
                       field_type = m.on_type m f.field_type;
                       span = m.span f.span;
                     })
                   v.fields;
               span = m.span v.span;
             })
           vs)
  | Record fs ->
      Record
        (List.map
           (fun (f : record_field) ->
             {
               field_name = name m f.field_name;
               field_type = m.on_type m f.field_type;
               span = m.span f.span;
             })
           fs)
  | Alias t -> Alias (m.on_type m t)
  | Built_in -> Built_in

let type_def m (t : type_def) : type_def =
  {
    t with
    type_name = name m t.type_name;
    type_params = List.map (type_param m) t.type_params;
    type_body = type_body m t.type_body;
    derives = List.map (name m) t.derives;
  }

let member m (mem : member) : member =
  let kind =
    match mem.member with
    | M_fn f -> M_fn (fn_def m f)
    | M_handler h ->
        M_handler
          {
            handler_name = name m h.handler_name;
            params = List.map (param m) h.params;
            result = Option.map (m.on_type m) h.result;
            body = Option.map (body m) h.body;
          }
    | M_state { state_name; annot; init } ->
        M_state
          { state_name = name m state_name; annot = m.on_type m annot; init = m.on_expr m init }
    | M_type t -> M_type (type_def m t)
    | M_error -> M_error
  in
  { mem with member = kind; span = m.span mem.span; docs = []; pub = Option.map m.span mem.pub }
