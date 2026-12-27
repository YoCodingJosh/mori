(* The syntax tree. Every node carries its span and a stable id, numbered in the order
   the parser builds nodes, so later stages can key tables by id. The tree keeps what
   the formatter needs to write the source back, such as parentheses, the quotes a
   string used and whether a call had an argument list; comments stay on the tokens.

   Constructors carry a prefix naming their type, as OCaml's own Parsetree does:
   T_ for types, P_ for patterns, E_ for expressions, S_ for statements, I_ for items
   and M_ for members of items. *)

open Mori_diag

type id = int
type name = { text : string; span : Span.t }

type qualified = { qualifier : name option; name : name; span : Span.t }
(** A capitalized name, maybe qualified by a module: [Get] or [json.Null]. *)

(** {1 Types} *)

type type_expr = { ty : type_kind; span : Span.t; id : id }

and type_kind =
  | T_named of { name : qualified; args : type_expr list }  (** [Map[String, Int]] *)
  | T_option of type_expr  (** [T?] *)
  | T_unit  (** [()] *)
  | T_tuple of type_expr list
  | T_function of { params : type_expr list; result : type_expr }  (** [(A, B) -> C] *)
  | T_error  (** where the parser recovered from an error *)

(** {1 Literals and patterns} *)

type literal =
  | L_int of string  (** digits as written, without underscores; may start with [-] in a pattern *)
  | L_float of string
  | L_decimal of string
  | L_duration of { amount : string; unit : Token.time_unit }
  | L_bool of bool
  | L_string of { quote : Token.quote; text : string }  (** a string with no interpolation *)
  | L_raw_string of string
  | L_sigil of { sigil : string; text : string }
  | L_regex of { pattern : string; flags : string }

type pattern = { pat : pattern_kind; span : Span.t; id : id }

and pattern_kind =
  | P_wildcard
  | P_bind of string
  | P_literal of literal
  | P_constructor of { name : qualified; args : pattern list option }
      (** [None] when the constructor is written without parentheses *)
  | P_tuple of pattern list
  | P_binary of segment_pattern list
  | P_error

and segment_pattern = { value : segment_value; kind : segment_kind option; span : Span.t }
and segment_value = Seg_int of string | Seg_bind of name | Seg_wildcard

and segment_kind = { kind_name : name; size : segment_size option }
(** [u16be], or [bytes(size)] *)

and segment_size = Size_int of string | Size_name of name

(** {1 Expressions and statements} *)

type unary_op = Neg | Not

(** The prefixes that take a message send (D0010, D0041). *)
type message_op = Send | Try_call | Async

type binary_op =
  | Add
  | Sub
  | Mul
  | Div
  | Rem
  | Pow
  | Eq
  | Not_eq
  | Lt
  | Le
  | Gt
  | Ge
  | Matches  (** [=~] *)
  | And
  | Or
  | Coalesce
  | Range_excl
  | Range_incl
  | Pipe

type assign_op = Assign | Add_assign | Sub_assign | Mul_assign | Div_assign

type expr = { expr : expr_kind; span : Span.t; id : id }

and expr_kind =
  | E_literal of literal
  | E_string of { quote : Token.quote; parts : string_part list }
      (** an interpolated string; a plain one is an [L_string] literal *)
  | E_name of string  (** a lowercase name, [it] included *)
  | E_constructor of qualified  (** a capitalized name, maybe qualified *)
  | E_self
  | E_todo
  | E_unit  (** [()] *)
  | E_paren of expr
  | E_tuple of expr list
  | E_list of expr list
  | E_map of map_entry list
  | E_record of { type_name : qualified option; base : expr option; fields : field_init list }
      (** [Point { x: 1 }], [{ ..p, x: 1 }] or [{ x: 1 }] *)
  | E_block of block
  | E_if of if_expr
  | E_match of { scrutinee : expr; arms : arm list }
  | E_binary_literal of segment list  (** [<<0xCA, len: u16be>>] *)
  | E_spawn of { actor : qualified; args : arg list }
  | E_unsafe of body
  | E_call of { callee : expr; args : arg list option; trailing : block option }
      (** [args] is [None] for [f { ... }], which has a trailing block and no parentheses *)
  | E_index of { target : expr; args : arg list }  (** index or type application (D0005) *)
  | E_field of { target : expr; field : name; optional : bool }  (** [a.b], or [a?.b] *)
  | E_try of expr  (** postfix [?] *)
  | E_unary of { op : unary_op; operand : expr }
  | E_message of { op : message_op; send : expr }
  | E_within of { call : expr; limit : expr }
      (** [r.m() within 500ms]: the longest a message may take to be handled (D0152). [call] is an
          [E_call] *)
  | E_binary of { op : binary_op; op_span : Span.t; left : expr; right : expr }
  | E_error

and string_part = Text of { text : string; span : Span.t } | Interpolation of expr
and map_entry = { key : expr; value : expr; span : Span.t }

and field_init = { field : name; value : expr option; span : Span.t }
(** [value] is [None] for a pun: [Point { x }] *)

and arg = { label : name option; value : expr; span : Span.t }
and segment = { segment : expr; segment_kind : name option; span : Span.t }

and block = { params : pattern list; body : stmt list; span : Span.t }
(** A closure (D0011). [params] is empty when the block declares none. *)

and body = { stmts : stmt list; span : Span.t }
(** The braces and statements of a function, [if], [for] or match arm. *)

and if_expr = { condition : condition; then_ : body; else_ : else_branch option }
and condition = Cond of expr | Cond_let of { pattern : pattern; value : expr }
and else_branch = Else of body | Else_if of expr
and arm = { pattern : pattern; result : arm_result; span : Span.t; id : id }
and arm_result = Arm_body of body | Arm_jump of jump | Arm_expr of expr
and jump = { jump : jump_kind; span : Span.t }

and jump_kind =
  | J_return of expr option
  | J_finish of expr option  (** replies, and ends the actor's life (D0168) *)
  | J_break
  | J_continue
  | J_panic of expr

and stmt = { stmt : stmt_kind; span : Span.t; id : id }

and stmt_kind =
  | S_let of { pattern : pattern; annot : type_expr option; value : expr; else_ : body option }
  | S_var of { pattern : pattern; annot : type_expr option; value : expr }
  | S_assign of { place : expr; op : assign_op; value : expr }
  | S_for of { comptime : bool; pattern : pattern; iterable : expr; body : body }
  | S_jump of { jump : jump; guard : expr option }
  | S_assert of expr
  | S_forall of { bindings : forall_binding list; body : body }
  | S_expr of expr
  | S_error

and forall_binding =
  | Forall_type of { name : name; annot : type_expr }  (** [xs: List[Int]] *)
  | Forall_in of { name : name; values : expr }  (** [size in 1..=6] *)

(** {1 Items} *)

type label = Label of name | No_label of Span.t  (** [_] *)

type param = { param : param_kind; span : Span.t }

and param_kind =
  | Self_param of { var_ : bool }  (** [self], or [var self] (D0029) *)
  | Param of {
      var_ : Span.t option;
          (** the [var] keyword, which only a C function's parameter may have (D0120) *)
      label : label option;
      name : name;
      annot : type_expr;
    }

type type_param = { param_name : name; bounds : name list; span : Span.t }

type fn_name =
  | Fn_plain of name
  | Fn_in_type of { type_name : name; name : name }  (** [fn Money.parse] (D0013) *)
  | Fn_sigil of name  (** [comptime fn ~port] (D0024) *)

type fn_def = {
  comptime : bool;
  blocking : Span.t option;
      (** [blocking fn] in an extern block: a C function that may block, so a built program runs it
          on the blocking pool (D0114) *)
  fn_name : fn_name;
  type_params : type_param list;
  params : param list;
  result : type_expr option;
  fn_body : body option;
      (** [None] in a protocol's required method, an extern block or a built-in (D0057) *)
  c_symbol : (string * Span.t) option;
      (** [= "InitWindow"] after a function in an extern block: the C symbol it binds, when that
          differs from its name (D0119) *)
}

type variant_field = { field_label : name option; field_type : type_expr; span : Span.t }

type variant = { variant_name : name; fields : variant_field list; span : Span.t }
(** [fields] is empty when the variant has no parentheses. *)

type record_field = { field_name : name; field_type : type_expr; span : Span.t }

type type_body =
  | Variants of variant list
  | Record of record_field list
  | Alias of type_expr  (** only with [opaque] (D0023) *)
  | Built_in  (** [type Int] with no [=], allowed only in the standard library (D0057) *)

type type_def = {
  opaque : bool;
  type_name : name;
  type_params : type_param list;
  type_body : type_body;
  derives : name list;
  c_struct : bool;
      (** declared in an extern block, so it is also a C struct's layout (D0118). The resolver's
          loader hoists each such member to a top-level type with this set. *)
}

type handler = {
  handler_name : name;
  params : param list;
  result : type_expr option;
  body : body option;
}
(** [on name(...)]; [body] is [None] for a message declared in a protocol, or for a built-in actor's
    handler in the standard library (D0057). *)

type member = {
  member : member_kind;
  span : Span.t;
  id : id;
  docs : Token.comment list;
  pub : Span.t option;
}

and member_kind =
  | M_fn of fn_def
  | M_handler of handler
  | M_state of { state_name : name; annot : type_expr; init : expr }
  | M_type of type_def  (** a C struct in an extern block (D0118) *)
  | M_error

type item = {
  item : item_kind;
  span : Span.t;
  id : id;
  docs : Token.comment list;  (** the doc comments right before the item *)
  pub : Span.t option;
}

and item_kind =
  | I_fn of fn_def
  | I_type of type_def
  | I_protocol of { protocol_name : name; type_params : type_param list; members : member list }
  | I_impl of { protocol : type_expr; target : type_expr; members : member list }
  | I_derive of { derived : name; target : name; members : member list }  (** [derive Row for T] *)
  | I_extend of { extended : type_expr; members : member list }
  | I_actor of {
      actor_name : name;
      header : param list option;  (** [None] when the actor has no parentheses *)
      protocols : qualified list;
      members : member list;
    }
  | I_test of {
      test_name : string;
      name_span : Span.t;
      test_body : body;
      example : bool;  (** made from a doc example (D0040) rather than written *)
    }
  | I_const of {
      const_owner : name option;  (** [Some Money] for [const Money.zero] (D0070) *)
      const_name : name;
      annot : type_expr option;
      value : expr option;
    }
      (** [value] is [None] for a value the runtime provides, only in the standard library (D0057)
      *)
  | I_extern of { abi : string; library : string option; functions : member list }
  | I_error

type import = {
  path : name list;  (** [std/http] is [std], [http] *)
  names : name list option;  (** [None] imports the module for qualified access *)
  braces : bool;  (** whether the names were in braces *)
  span : Span.t;
  id : id;
}

type top = Top_item of item | Top_stmt of stmt

type file = {
  module_docs : Token.comment list;  (** the doc comments right before [module] (D0158) *)
  module_name : name option;  (** [None] for a script *)
  imports : import list;
  top : top list;  (** items and, in a script, statements, in source order *)
  span : Span.t;
  end_comments : Token.comment list;  (** comments after the last token *)
}

(** A call, and its limit when [e] is one with [within]; any other expression as it is. *)
let limited (e : expr) =
  match e.expr with
  | E_within { call; limit } -> (call, Some limit)
  | E_literal _ | E_string _ | E_name _ | E_constructor _ | E_self | E_todo | E_unit | E_paren _
  | E_tuple _ | E_list _ | E_map _ | E_record _ | E_block _ | E_if _ | E_match _
  | E_binary_literal _ | E_spawn _ | E_unsafe _ | E_call _ | E_index _ | E_field _ | E_try _
  | E_unary _ | E_message _ | E_binary _ | E_error ->
      (e, None)
