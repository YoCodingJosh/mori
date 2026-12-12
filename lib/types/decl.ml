(* What a type declaration says, in the checker's terms: its parameters, and its
   constructors' or fields' types written over those parameters. Using the type with
   arguments substitutes them for the parameters. *)

module Def = Mori_resolve.Def

type body =
  | Variants of (Def.t * Ty.t list) list  (** each constructor with its fields' types *)
  | Record of (Def.t * Ty.t) list  (** each field with its type, in declaration order *)
  | Opaque of Ty.t  (** the one constructor's field (D0023) *)
  | Built_in  (** values only built-in functions make (D0057) *)
  | Other  (** a protocol or an actor, which later steps describe *)

type t = { def : Def.t; params : Ty.param list; body : body }

(** The type the declaration makes with its own parameters as arguments. *)
let self_type d = Ty.Con (d.def, List.map (fun p -> Ty.Param p) d.params)

(** [d]'s fields for the arguments [args], or [None] if it is not a record. *)
let fields d args =
  match d.body with
  | Record fields ->
      let pairs = List.map2 (fun (p : Ty.param) a -> (p.pid, a)) d.params args in
      Some (List.map (fun (f, t) -> (f, Ty.subst pairs t)) fields)
  | Variants _ | Opaque _ | Built_in | Other -> None
