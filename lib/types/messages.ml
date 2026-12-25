(* Messages to actors (D0041). `ref.name(args)` sends to the handler `name` of the actor, or
   the message of the protocol, that `ref` refers to. It is a call, which waits until the
   message is handled, whatever the handler returns (D0148). `send` casts instead, which waits for
   nothing; `try` makes a failed call a value of type
   `Result[T, CallError]`, and `async` returns a `Task[T]` to await. Only the runtime sends
   `upgrade` (D0053). *)

open Mori_diag
open Mori_syntax
module Def = Mori_resolve.Def
module Labels = Mori_resolve.Labels

let keyword : Ast.message_op -> string = function
  | Send -> "send"
  | Try_call -> "try"
  | Async -> "async"

(** The actor or protocol that [t] refers to when it is a [Ref], or the argument of one that is
    neither. *)
let referent (ctx : Ctx.t) t =
  match Ty.repr t with
  | Con (r, [ arg ]) when Known.is r (Ctx.known ctx).ref_ -> (
      match Ty.repr arg with
      | Con (d, []) -> Some (Ok d)
      | (Var _ | Error | Con _ | Tuple _ | Fn _ | Param _) as arg -> Some (Error arg))
  | Con _ | Tuple _ | Fn _ | Var _ | Param _ | Error -> None

let handlers (env : Env.t) (d : Def.t) =
  List.filter
    (fun (h : Proto.handler) -> h.name <> "upgrade")
    (Option.value (Hashtbl.find_opt env.handlers d.id) ~default:[])

let fits (h : Proto.handler) supplied =
  List.length h.labels = List.length supplied && List.for_all2 Labels.fits h.labels supplied

let signature (h : Proto.handler) =
  h.name ^ "("
  ^ String.concat "" (List.map (function Some l -> l ^ ":" | None -> "_:") h.labels)
  ^ ")"

(** {1 Reports} *)

let unknown (ctx : Ctx.t) (d : Def.t) (field : Ast.name) hs =
  let names = List.map (fun (h : Proto.handler) -> h.name) hs in
  let own = Hashtbl.find_opt ctx.env.actor_fn_keywords (d.id, field.text) in
  let label, fixes =
    match own with
    | Some keyword ->
        ( None,
          [
            Diagnostic.fix
              (Printf.sprintf "make `%s` a handler, `on %s(...)`" field.text field.text)
              [ Diagnostic.replace keyword "on" ];
          ] )
    | None ->
        Mori_resolve.Hints.did_you_mean field.span (Mori_resolve.Suggest.closest field.text names)
  in
  let notes =
    if Option.is_some own then
      [
        Printf.sprintf "`fn %s` is the actor's own, which only its code can call (D0041)" field.text;
      ]
    else if Known.is d (Ctx.known ctx).actor then
      [ "a `Ref[Actor]` takes no messages; it can be linked, monitored and supervised (D0047)" ]
    else if field.text = "upgrade" then
      [ "only the runtime sends `upgrade`, during hot reload (D0053)" ]
    else []
  in
  Ctx.report ctx
    (Diagnostic.error Codes.unknown_method field.span
       (Printf.sprintf "`%s` has no handler `%s`" d.name field.text)
       ?label ~fixes ~notes)

(** Reports a message through a [Ref] to [t], which is no actor or protocol, or not known yet. *)
let no_actor (ctx : Ctx.t) ~(target : Span.t) (field : Ast.name) t =
  match Ty.repr t with
  | Error -> ()
  | Var _ when not (Errors.is_literal t) ->
      Errors.unknown_receiver ctx ~span:target ~what:(Printf.sprintf "`.%s()`" field.text)
  | Var _ | Con _ | Tuple _ | Fn _ | Param _ ->
      Ctx.report ctx
        (Diagnostic.error Codes.unknown_method field.span
           (Printf.sprintf "%s has no handler `%s`" (Ctx.quoted ctx t) field.text)
           ~notes:[ "a `Ref` sends messages to an actor, or to a protocol of them (D0041)" ])

let no_labels (ctx : Ctx.t) (d : Def.t) (field : Ast.name) (hs : Proto.handler list) supplied =
  let candidates = List.filter (fun (h : Proto.handler) -> h.name = field.text) hs in
  let fix =
    List.find_map
      (fun (h : Proto.handler) ->
        if List.length h.labels = List.length supplied then
          match Labels.edits_for h.labels supplied with
          | [] -> None
          | edits -> Some (Diagnostic.fix (Printf.sprintf "send `%s`" (signature h)) edits)
        else None)
      candidates
  in
  Ctx.report ctx
    (Diagnostic.error Codes.call_labels field.span
       (Printf.sprintf "no handler `%s` of `%s` takes the labels `%s`" field.text d.name
          (Labels.shape supplied))
       ~notes:(List.map (fun h -> Printf.sprintf "it is declared as `%s`" (signature h)) candidates)
       ~fixes:(Option.to_list fix))

(** {1 Sends} *)

(** The handler [field] names on the actor or protocol [d], chosen by its labels, or [None] once the
    reason is reported. *)
let find (ctx : Ctx.t) (d : Def.t) (field : Ast.name) supplied =
  let hs = handlers ctx.env d in
  match List.filter (fun (h : Proto.handler) -> h.name = field.text && fits h supplied) hs with
  | h :: _ ->
      let others =
        List.filter_map
          (fun (o : Proto.handler) ->
            if o == h || o.name <> h.name then None else Some (o, o.labels))
          hs
      in
      let signature (o : Proto.handler) =
        o.name ^ "("
        ^ String.concat "" (List.map (function Some l -> l ^ ":" | None -> "_:") o.labels)
        ^ ")"
      in
      List.iter (Ctx.report ctx) (Labels.deciding_puns ~chosen:h.labels ~others ~signature supplied);
      Some h
  | [] ->
      if List.exists (fun (h : Proto.handler) -> h.name = field.text) hs then
        no_labels ctx d field hs supplied
      else unknown ctx d field hs;
      None

(** What a send to [h] gives, by the keyword before it, if any: the reply for a call, [()] for a
    [send]. *)
let result (ctx : Ctx.t) ~(op : Ast.message_op option) (h : Proto.handler) =
  let k = Ctx.known ctx in
  match op with
  | None -> h.result
  | Some Send -> Ty.unit
  | Some Try_call -> Ty.Con (k.result, [ h.result; Known.con k.call_error ])
  | Some Async -> Ty.Con (k.task, [ h.result ])

(** Reports a [send], [try] or [async] whose operand is not a message to an actor. *)
let not_a_message (ctx : Ctx.t) ~(op : Ast.message_op) ~(span : Span.t) ~(operand : Ast.expr) =
  let keyword_span = Span.make ~file:span.file ~start:span.start ~stop:operand.span.start in
  Ctx.report ctx
    (Diagnostic.error Codes.not_a_message operand.span
       (Printf.sprintf "`%s` needs a message to an actor" (keyword op))
       ~label:"not a message"
       ~notes:
         [
           "`send`, `try` and `async` work on a message to an actor's handler, as `try \
            store.get(key)` (D0041)";
         ]
       ~fixes:
         [
           Diagnostic.fix
             (Printf.sprintf "remove `%s`" (keyword op))
             [ Diagnostic.replace keyword_span "" ];
         ])

(** {1 Limits (D0152)} *)

(** Whether the checker found [call] to be a message to an actor. *)
let is_sent (ctx : Ctx.t) (call : Ast.expr) =
  match call.expr with
  | E_call { callee = { expr = E_field { field; _ }; _ }; _ } ->
      Hashtbl.mem ctx.env.sends (field.span.file, field.span.start)
  | E_literal _ | E_string _ | E_name _ | E_constructor _ | E_self | E_todo | E_unit | E_paren _
  | E_tuple _ | E_list _ | E_map _ | E_record _ | E_block _ | E_if _ | E_match _
  | E_binary_literal _ | E_spawn _ | E_unsafe _ | E_call _ | E_index _ | E_field _ | E_try _
  | E_unary _ | E_message _ | E_within _ | E_binary _ | E_error ->
      false

(* `within limit` after [call], and the fix that removes it. *)
let misplaced_within (ctx : Ctx.t) ~(call : Ast.expr) ~(limit : Ast.expr) ~label ~notes message =
  let written = Span.make ~file:call.span.file ~start:call.span.stop ~stop:limit.span.stop in
  Ctx.report ctx
    (Diagnostic.error Codes.misplaced_within
       (Span.make ~file:call.span.file ~start:(call.span.stop + 1) ~stop:limit.span.stop)
       message ~label ~notes
       ~fixes:[ Diagnostic.fix "remove the limit" [ Diagnostic.replace written "" ] ])

(* Whether [call] is [task.await()], whose message has its limit already. *)
let awaits (ctx : Ctx.t) (call : Ast.expr) =
  match call.expr with
  | E_call { callee = { expr = E_field { target; field; _ }; _ }; _ } -> (
      field.text = "await"
      &&
      match Hashtbl.find_opt ctx.env.nodes (target.span.file, target.id) with
      | Some (_, t) -> (
          match Ty.repr t with
          | Con (d, _) -> Known.is d (Ctx.known ctx).task
          | Tuple _ | Fn _ | Var _ | Param _ | Error -> false)
      | None -> false)
  | E_literal _ | E_string _ | E_name _ | E_constructor _ | E_self | E_todo | E_unit | E_paren _
  | E_tuple _ | E_list _ | E_map _ | E_record _ | E_block _ | E_if _ | E_match _
  | E_binary_literal _ | E_spawn _ | E_unsafe _ | E_call _ | E_index _ | E_field _ | E_try _
  | E_unary _ | E_message _ | E_within _ | E_binary _ | E_error ->
      false

(** Reports a limit on a call that is no message to an actor. *)
let not_limited (ctx : Ctx.t) ~call ~limit =
  misplaced_within ctx ~call ~limit "`within` needs a message to an actor"
    ~label:"this call is not a message"
    ~notes:
      [
        (if awaits ctx call then
           "a task keeps the limit its message was sent with, as `async store.save() within 500ms` \
            (D0152)"
         else
           "`within` says how long to wait for an actor to handle a message, as `store.save() \
            within 500ms`; a function always runs to its end (D0152)");
      ]

(** Reports a limit on a [send], which waits for nothing. *)
let nothing_waits (ctx : Ctx.t) ~call ~limit =
  misplaced_within ctx ~call ~limit "`send` does not wait, so it takes no `within`"
    ~label:"nothing waits here"
    ~notes:
      [
        "`send` goes on at once, and never learns whether the message was handled; without `send`, \
         the call waits (D0148)";
      ]
