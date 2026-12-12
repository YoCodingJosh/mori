(* Types as the checker sees them. A nominal type is the definition that declares it,
   with its arguments; type variables are mutable cells that unification links, each with
   the level of the `let` that made it, as in OCaml's own checker. A type parameter is
   rigid inside the item that declares it and becomes a fresh variable wherever the item
   is used. *)

module Def = Mori_resolve.Def

type t =
  | Con of Def.t * t list  (** [Int], [List[String]], a record, a variant type, an actor *)
  | Tuple of t list  (** [()] is the empty tuple *)
  | Fn of t list * t  (** [(A, B) -> C]; labels belong to named functions, not to types *)
  | Var of var ref
  | Param of param
  | Error  (** where an error was reported, or what the checker cannot type yet *)

and var = Unbound of unbound | Link of t

and unbound = {
  id : int;
  level : int;
  literal : bool;  (** made by an integer literal, so only an integer type fits (D0031) *)
}

and param = { pid : int; name : string }
(** A declared parameter's [pid] is its definition's id; a generalized variable's is negative. *)

type scheme = { quantified : param list; body : t }
(** A type with parameters that each use replaces by fresh variables. *)

let unit = Tuple []
let mono body = { quantified = []; body }

(** The type behind any links. *)
let rec repr t =
  match t with
  | Var ({ contents = Link inner } as cell) ->
      let r = repr inner in
      cell := Link r;
      r
  | Con _ | Tuple _ | Fn _ | Var { contents = Unbound _ } | Param _ | Error -> t

let is_unit t =
  match repr t with Tuple [] -> true | Con _ | Tuple _ | Fn _ | Var _ | Param _ | Error -> false

let is_error t =
  match repr t with Error -> true | Con _ | Tuple _ | Fn _ | Var _ | Param _ -> false

(** Whether [t] still holds an unbound variable or an error, so a message about it would say less
    than the one that caused it. *)
let rec has_error t =
  match repr t with
  | Error -> true
  | Con (_, args) | Tuple args -> List.exists has_error args
  | Fn (params, result) -> List.exists has_error params || has_error result
  | Var _ | Param _ -> false

(** Replaces each parameter that [pairs] names. *)
let rec subst pairs t =
  match repr t with
  | Param p -> ( match List.assoc_opt p.pid pairs with Some t -> t | None -> t)
  | Con (d, args) -> Con (d, List.map (subst pairs) args)
  | Tuple ts -> Tuple (List.map (subst pairs) ts)
  | Fn (params, result) -> Fn (List.map (subst pairs) params, subst pairs result)
  | (Var _ | Error) as t -> t
