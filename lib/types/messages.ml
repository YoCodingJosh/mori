(* Messages to actors (D0041). `ref.name(args)` sends to the handler `name` of the actor, or
   the message of the protocol, that `ref` refers to. A handler that returns a value makes
   the send a call, which waits for the reply; one that returns nothing makes it a cast.
   `send` casts whatever the handler returns, `try` makes a failed call a value of type
   `Result[T, CallError]`, and `async` returns a `Task[T]` to await. Only the runtime sends
   `upgrade` (D0053). *)

open Mori_diag
open Mori_syntax
module Def = Mori_resolve.Def
module Labels = Mori_resolve.Labels

let is_cast (h : Proto.handler) =
  match Ty.repr h.result with
  | Tuple [] -> true
  | Con _ | Tuple _ | Fn _ | Var _ | Param _ | Error -> false

let keyword : Ast.message_op -> string = function
  | Send -> "send"
  | Try_call -> "try"
  | Async -> "async"

(** The actor or protocol a [Ref] refers to, when [t] is one whose argument is known. *)
let referent (ctx : Ctx.t) t =
  match Ty.repr t with
  | Con (r, [ arg ]) when Known.is r (Ctx.known ctx).ref_ -> (
      match Ty.repr arg with
      | Con (d, []) -> Some (Some d)
      | Var _ | Error -> Some None
      | Con _ | Tuple _ | Fn _ | Param _ -> Some None)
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
    cast. [span] is the whole send and [operand] the message after the keyword. *)
let result (ctx : Ctx.t) ~(op : Ast.message_op option) ~(span : Span.t) ~(operand : Span.t)
    (h : Proto.handler) =
  let k = Ctx.known ctx in
  let needs_reply (op : Ast.message_op) wrap =
    if is_cast h then begin
      let keyword_span = Span.make ~file:span.file ~start:span.start ~stop:operand.start in
      Ctx.report ctx
        (Diagnostic.error Codes.no_reply keyword_span
           (Printf.sprintf "`%s` returns nothing, so `%s` has no reply to wait for" h.name
              (keyword op))
           ~labels:
             [
               (match h.result_site with
               | Some written -> Diagnostic.label written "returns `()`"
               | None -> Diagnostic.label h.site "declared without `->`");
             ]
           ~notes:
             [
               "a handler that returns nothing is sent to as a cast, which never replies (D0041)";
               Printf.sprintf
                 "to wait until `%s` is handled, give it a result, such as `-> Bool`, and keep `%s`"
                 h.name (keyword op);
             ]
           ~fixes:
             [
               Diagnostic.fix
                 (Printf.sprintf "remove `%s`" (keyword op))
                 [ Diagnostic.replace keyword_span "" ];
             ]);
      Ty.Error
    end
    else wrap h.result
  in
  match op with
  | None -> h.result
  | Some Send -> Ty.unit
  | Some Try_call ->
      needs_reply Try_call (fun t -> Ty.Con (k.result, [ t; Known.con k.call_error ]))
  | Some Async -> needs_reply Async (fun t -> Ty.Con (k.task, [ t ]))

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
