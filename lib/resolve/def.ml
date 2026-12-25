(* What a name can mean. The resolver makes one definition for each thing a program
   names, numbered in the order it finds them, and binds every use to one (or, for a
   function named without a call, to its overloads). The type checker keys its tables
   by these ids. *)

open Mori_diag

type label = string option
(** A parameter's label at a call (D0007): [None] when the argument is written without one. *)

type t = {
  id : int;
  name : string;
  kind : kind;
  site : Span.t option;  (** where it is defined; [None] for an implicit [it] *)
  module_path : string;
      (** the module that defines it, such as [std/json], or [@shapes/circle] (Package) *)
  pub : bool;
}

and kind =
  | Module of string  (** an imported module, for qualified access; its path *)
  | Type of type_info
  | Protocol
  | Actor of { header : label list option }
      (** [header] holds the labels [spawn] takes, or [None] when there are no parentheses *)
  | Type_param
  | Constructor of { type_name : string; labels : label list; opaque : bool }
  | Fn of fn_info
  | Const
  | Sigil
  | Local of { var : bool }  (** a binding: [let], [var], a parameter, a pattern, a capture *)
  | Field  (** a field of a record type, or of an actor's [State] *)

and type_info = {
  fields : t list option;  (** a record's fields, in order; [None] for any other type *)
  opaque : bool;
  built_in : bool;  (** declared in the standard library with no [=] (D0057) *)
  c_struct : bool;  (** declared in an extern block, so also a C struct's layout (D0118) *)
}

and fn_info = {
  labels : label list;  (** one per parameter, not counting [self] *)
  owner : string option;  (** [Some "Money"] for [fn Money.parse] (D0013) *)
  method_ : bool;  (** whether [self] comes first *)
  generic : bool;  (** whether it takes type parameters, so [f[T]] applies them (D0005) *)
  comptime : bool;  (** runs only while compiling (D0033) *)
  extern : bool;
      (** a C function, declared in an `extern` block, which only `unsafe` calls (D0054) *)
}

(** The path [path] as an import writes it: another package's `@shapes/circle` is `shapes/circle`.
*)
let written_path path =
  if String.starts_with ~prefix:"@" path then String.sub path 1 (String.length path - 1) else path

(** The module that defines [d], as an import writes it. *)
let module_name d = written_path d.module_path

(** What the kind is called in messages: "function", "type", ... *)
let describe d =
  match d.kind with
  | Module _ -> "module"
  | Type _ -> "type"
  | Protocol -> "protocol"
  | Actor _ -> "actor"
  | Type_param -> "type parameter"
  | Constructor _ -> "constructor"
  | Fn { method_ = true; _ } -> "method"
  | Fn { method_ = false; _ } -> "function"
  | Const -> "constant"
  | Sigil -> "sigil"
  | Local _ -> "binding"
  | Field -> "field"

(** The name as a program writes it: [Money.parse], [~d] or [x]. *)
let qualified_name d =
  match d.kind with
  | Fn { owner = Some owner; _ } -> owner ^ "." ^ d.name
  | Sigil -> "~" ^ d.name
  | Module _ | Type _ | Protocol | Actor _ | Type_param | Constructor _
  | Fn { owner = None; _ }
  | Const | Local _ | Field ->
      d.name

(** A function's identity with its labels, as D0007 writes it: [transfer(_:from:to:)]. *)
let signature d =
  match d.kind with
  | Fn { labels; _ } | Constructor { labels; _ } ->
      let label = function Some l -> l ^ ":" | None -> "_:" in
      qualified_name d ^ "(" ^ String.concat "" (List.map label labels) ^ ")"
  | Actor { header = Some labels } ->
      "spawn " ^ d.name ^ "("
      ^ String.concat "" (List.map (function Some l -> l ^ ":" | None -> "_:") labels)
      ^ ")"
  | Module _ | Type _ | Protocol
  | Actor { header = None }
  | Type_param | Const | Sigil | Local _ | Field ->
      qualified_name d

(** The labels a parameter list gives its calls (D0007). The first parameter after [self] is
    unlabeled unless it declares a label; every later one is labeled with its name unless it
    declares another label or [_]. *)
let param_labels (params : Mori_syntax.Ast.param list) =
  let named =
    List.filter_map
      (fun (p : Mori_syntax.Ast.param) ->
        match p.param with Self_param _ -> None | Param { label; name; _ } -> Some (label, name))
      params
  in
  List.mapi
    (fun i ((label : Mori_syntax.Ast.label option), (name : Mori_syntax.Ast.name)) ->
      match label with
      | Some (Label l) -> Some l.text
      | Some (No_label _) -> None
      | None -> if i = 0 then None else Some name.text)
    named

(** {1 Kinds} *)

let callable d =
  match d.kind with
  | Fn _ | Constructor _ -> true
  | Module _ | Type _ | Protocol | Actor _ | Type_param | Const | Sigil | Local _ | Field -> false

let generic d =
  match d.kind with
  | Fn { generic; _ } -> generic
  | Module _ | Type _ | Protocol | Actor _ | Type_param | Constructor _ | Const | Sigil | Local _
  | Field ->
      false

(** A record type's fields, or [State]'s; [None] for any other definition. *)
let record_fields d =
  match d.kind with
  | Type { fields; _ } -> fields
  | Module _ | Protocol | Actor _ | Type_param | Constructor _ | Fn _ | Const | Sigil | Local _
  | Field ->
      None

let is_type_param d =
  match d.kind with
  | Type_param -> true
  | Module _ | Type _ | Protocol | Actor _ | Constructor _ | Fn _ | Const | Sigil | Local _ | Field
    ->
      false

let is_module d =
  match d.kind with
  | Module _ -> true
  | Type _ | Protocol | Actor _ | Type_param | Constructor _ | Fn _ | Const | Sigil | Local _
  | Field ->
      false
