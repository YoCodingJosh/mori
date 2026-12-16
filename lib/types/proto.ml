(* Protocols and their implementations, in the checker's terms (design: Protocols and
   generics). An implementation says that a type, maybe generic, implements a protocol
   for some arguments, given that its parameters implement others: `List[T]` is `Eq` when
   `T` is. Evidence says how a need was met, so lowering can pass the right methods. *)

open Mori_diag
module Def = Mori_resolve.Def

type method_ = {
  name : string;
  scheme : Ty.scheme;  (** over the protocol's [Self] and parameters, then the method's own *)
  labels : string option list;  (** each parameter's label after [self]; [None] for [_] *)
  names : string list;  (** each parameter's name after [self], for messages and fixes *)
  has_default : bool;
  var_self : bool;  (** whether it changes its receiver (D0029) *)
}

type protocol = {
  def : Def.t;
  self : Ty.param;
  params : Ty.param list;  (** [By] in [Multiply[By]] (D0044) *)
  methods : method_ list;
}

type handler = {
  owner : Def.t option;  (** the actor that handles it or the protocol that declares it *)
  name : string;
  labels : string option list;  (** each parameter's label; [None] for [_] *)
  names : string list;  (** each parameter's name, for messages and fixes *)
  params : Ty.t list;
  result : Ty.t;  (** [()] for a handler that returns nothing, which a send casts to *)
  site : Span.t;  (** its name *)
  result_site : Span.t option;  (** its result type, if written after [->] *)
}
(** A handler, or a protocol's message: what a [Ref] accepts (D0041). *)

type source =
  | Written of Span.t  (** an [impl] item, by its target's span *)
  | Derived of Span.t  (** a [derive(P)] clause, by the protocol's name in it *)
  | Built_in  (** built into the compiler for a built-in type (D0064) *)

type impl = {
  protocol : Def.t;
  params : Ty.param list;  (** what [target] and [args] are generic over *)
  target : Ty.t;
  args : Ty.t list;
  requires : (Ty.param * Def.t) list;  (** [T: Eq] for [List[T]]'s [Eq] *)
  source : source;
  package_std : bool;  (** whether the standard library made it, for coherence *)
}

type evidence =
  | By_impl of impl * evidence list  (** an impl, with evidence for each of its [requires] *)
  | By_bound of Ty.param  (** the bound on a type parameter in scope *)
  | Assumed  (** for a type already in error, so no second error follows *)

(** Which need at one place a piece of evidence meets: a plain one, or the bound a generic
    function's type parameter has, by the parameter's id, since one call can need several. *)
type need = Plain | Bound of int

type wanted = {
  protocol : Def.t;
  need : need;
  args : Ty.t list;
  ty : Ty.t;
  span : Span.t;
  because : string;  (** "`==` compares with `Eq`" *)
  level : int;
}
(** What a protocol needs, and why, for the message if no type meets it. *)
