(* An actor's private functions (D0041) run inside the actor and change its state, so the
   actor's own code may only call them, and only outside any block (D0077). A function
   value or a block can leave the actor, as a handler's result or in a message, and
   calling it there would reach the actor's state from outside. *)

open Mori_diag
module Def = Mori_resolve.Def

(* The actor whose private function the name at [span] is, if it is one. *)
let owner (ctx : Ctx.t) (span : Span.t) =
  Option.bind (Env.def_at ctx.env span) (fun (d : Def.t) ->
      Option.map (fun actor -> (d, actor)) (Hashtbl.find_opt ctx.env.actor_fns d.id))

(** Reports the name at [span] when it is an actor's private function, which is used here as a value
    rather than called. *)
let as_value (ctx : Ctx.t) (span : Span.t) =
  match owner ctx span with
  | None -> ()
  | Some (f, (actor : Def.t)) ->
      Ctx.report ctx
        (Diagnostic.error Codes.actor_fn_escapes span
           (Printf.sprintf "`%s` runs inside `%s`, so it can only be called" f.name actor.name)
           ~label:"used as a value"
           ~notes:
             [
               Printf.sprintf
                 "a function value can leave the actor, and calling it there would change `%s`'s \
                  state from outside (D0077)"
                 actor.name;
               Printf.sprintf
                 "code outside the actor sends it a message instead, whose handler calls `%s`"
                 f.name;
             ])

(** Reports a call, at [span], of an actor's private function from inside a block. *)
let called (ctx : Ctx.t) (span : Span.t) =
  match owner ctx span with
  | Some (f, (actor : Def.t)) when ctx.depth > 0 ->
      Ctx.report ctx
        (Diagnostic.error Codes.actor_fn_escapes span
           (Printf.sprintf "a block cannot call `%s`, which runs inside `%s`" f.name actor.name)
           ~label:"called inside a block"
           ~notes:
             [
               Printf.sprintf
                 "a block can leave the actor, as a value or in a message, so it cannot reach \
                  `%s`'s state (D0043, D0077)"
                 actor.name;
               Printf.sprintf "use a `for` loop, or call `%s` outside the block" f.name;
             ])
  | Some _ | None -> ()

(** Whether the name at [span] is an actor's private function. *)
let is_one (ctx : Ctx.t) (span : Span.t) = Option.is_some (owner ctx span)
