(* The operators of absence and failure (design: No null, no exceptions). `e?` unwraps an
   `Option` or a `Result`, returning the `None` or the `Err` from the function as it is;
   `a?.f` reads a field through an option; and `a ?? b` is the value in `a`, or `b`. *)

open Mori_diag
open Mori_syntax
open Ast

type shape =
  | Option of Ty.t  (** the value inside *)
  | Result of Ty.t * Ty.t  (** the value and the error *)
  | Unknown  (** not known yet *)
  | Erroneous  (** the error type, already reported *)
  | Neither

let shape (k : Known.t) t =
  match Ty.repr t with
  | Con (d, [ inner ]) when Known.is d k.option -> Option inner
  | Con (d, [ ok; err ]) when Known.is d k.result -> Result (ok, err)
  | Var _ -> Unknown
  | Error -> Erroneous
  | Con _ | Tuple _ | Fn _ | Param _ -> Neither

(* The span of a token that ends just before [stop], such as the `?` of `e?`. *)
let token_ending (text : string) ~file ~stop tok =
  let n = String.length tok in
  if stop >= n && String.sub text (stop - n) n = tok then
    Some (Span.make ~file ~start:(stop - n) ~stop)
  else None

(* The span of the operator [tok] that ends before [before], past any spaces and newlines,
   as a `?.` that starts a line. *)
let operator_before (text : string) ~(before : Span.t) tok =
  let i = ref (before.start - 1) in
  while !i >= 0 && String.contains " \t\r\n" text.[!i] do
    decr i
  done;
  let n = String.length tok in
  let start = !i + 1 - n in
  if start >= 0 && String.sub text start n = tok then
    Some (Span.make ~file:before.file ~start ~stop:(start + n))
  else None

(** {1 [?]} *)

let try_note =
  "`?` returns a `None` or an `Err` from the function as it is (design: No null, no exceptions)"

let not_failable (ctx : Ctx.t) (e : expr) found =
  let fixes =
    match token_ending ctx.m.src.text ~file:e.span.file ~stop:e.span.stop "?" with
    | Some q -> [ Diagnostic.fix "remove the `?`" [ Diagnostic.replace q "" ] ]
    | None -> []
  in
  Ctx.report ctx
    (Diagnostic.error Codes.try_operand e.span
       (Printf.sprintf "`?` needs an `Option` or a `Result`, found %s" (Ctx.quoted ctx found))
       ~notes:[ try_note ] ~fixes)

(* What the enclosing function returns cannot carry the failure. *)
let wrong_return (ctx : Ctx.t) (e : expr) ~what result ~notes =
  let returns =
    match result with
    | Some r -> Printf.sprintf "a function that returns %s" (Ctx.quoted ctx r)
    | None -> "code that is not in a function"
  in
  Ctx.report ctx
    (Diagnostic.error Codes.try_context e.span
       (Printf.sprintf "`?` on %s in %s" what returns)
       ~notes:(try_note :: notes))

(* The enclosing function's result must be an [Option] or [Result] like [found]; when it
   is not known yet, as a block's may not be, [found] decides it. *)
let no_return = "a function that uses `?` returns an `Option` or a `Result`"

let propagates (ctx : Ctx.t) (e : expr) ~what ~matches ~fits =
  match ctx.result with
  | None -> wrong_return ctx e ~what None ~notes:[ no_return ]
  | Some r -> (
      match shape (Ctx.known ctx) r with
      | Unknown -> Errors.expect ctx e.span ~expected:r ~found:(fits ())
      | (Option _ | Result _ | Erroneous | Neither) as s -> (
          match matches s with
          | `Fits -> ()
          | `Other note -> wrong_return ctx e ~what ctx.result ~notes:[ note ]))

(** [e?], where [inner] is [e] without its [?]. *)
let try_ (ctx : Ctx.t) (e : expr) inner =
  let k = Ctx.known ctx in
  let found = Ctx.infer ctx inner in
  match shape k found with
  | Erroneous -> Ty.Error
  | Neither ->
      not_failable ctx e found;
      Ty.Error
  | Option value ->
      propagates ctx e ~what:"an `Option`"
        ~fits:(fun () -> Known.option k (Ctx.fresh ctx))
        ~matches:(function
          | Option _ | Erroneous -> `Fits
          | Result _ -> `Other "turn the option into a result first, with `match` or `let ... else`"
          | Unknown | Neither -> `Other no_return);
      value
  | Result (value, err) ->
      propagates ctx e ~what:"a `Result`"
        ~fits:(fun () -> Ty.Con (k.result, [ Ctx.fresh ctx; err ]))
        ~matches:(function
          | Result (_, err') ->
              Errors.expect ctx inner.span ~expected:err' ~found:err
                ~notes:
                  [ "`?` passes the error on unchanged; convert it first with `.map_err(...)`" ];
              `Fits
          | Erroneous -> `Fits
          | Option _ ->
              `Other "turn the result into an option first, with `match` or `let ... else`"
          | Unknown | Neither -> `Other no_return);
      value
  | Unknown -> (
      let value = Ctx.fresh ctx in
      match Option.map (shape k) ctx.result with
      | Some (Option _) ->
          Errors.expect ctx inner.span ~expected:(Known.option k value) ~found;
          value
      | Some (Result (_, err)) ->
          Errors.expect ctx inner.span ~expected:(Ty.Con (k.result, [ value; err ])) ~found;
          value
      | Some Erroneous -> Ty.Error
      | Some Unknown ->
          Ctx.report ctx
            (Diagnostic.error Codes.try_operand e.span
               "cannot tell whether `?` unwraps an `Option` or a `Result` here"
               ~notes:[ try_note; "give the value or the block's result a type" ]);
          Ty.Error
      | Some Neither | None ->
          wrong_return ctx e ~what:"a value" ctx.result ~notes:[ no_return ];
          Ty.Error)

(** {1 [?.] and [??]} *)

let not_optional (ctx : Ctx.t) span found ~what ~fixes =
  Ctx.report ctx
    (Diagnostic.error Codes.not_optional span
       (Printf.sprintf "%s needs an optional value, found %s" what (Ctx.quoted ctx found))
       ~notes:[ "a value of type `T?` may be `None`; other values are always there" ]
       ~fixes)

(** What [a?.f] and [a?.f(...)] reach through: the value inside the option [t], which [target] has,
    and how to wrap what they find, as an option that is not nested. *)
let through (ctx : Ctx.t) (target : expr) (field : name) t =
  let k = Ctx.known ctx in
  let wrap ft =
    match shape k ft with
    | Option _ | Unknown | Erroneous -> ft
    | Result _ | Neither -> Known.option k ft
  in
  match shape k t with
  | Erroneous -> (Ty.Error, fun _ -> Ty.Error)
  | Option inner -> (inner, wrap)
  | Unknown ->
      let inner = Ctx.fresh ctx in
      Errors.expect ctx target.span ~expected:(Known.option k inner) ~found:t;
      (inner, wrap)
  | Result _ | Neither ->
      let fixes =
        match operator_before ctx.m.src.text ~before:field.span "?." with
        | Some op when op.start >= target.span.stop ->
            [ Diagnostic.fix "use `.`" [ Diagnostic.replace op "." ] ]
        | Some _ | None -> []
      in
      not_optional ctx target.span t ~what:"`?.`" ~fixes;
      (t, Fun.id)

(** [target?.field]: [None] when [target] is, and otherwise the field, which is not wrapped again
    when it is already an option. *)
let chain (ctx : Ctx.t) (target : expr) (field : name) =
  let inner, wrap = through ctx target field (Ctx.infer ctx target) in
  wrap (Records.read ctx inner field)

(** [left ?? right]: the value in [left], or [right] when [left] is [None]. *)
let coalesce (ctx : Ctx.t) left right =
  let k = Ctx.known ctx in
  let l = Ctx.infer ctx left in
  match shape k l with
  | Erroneous ->
      ignore (Ctx.infer ctx right);
      Ty.Error
  | Option inner ->
      Ctx.check ctx right inner;
      inner
  | Unknown ->
      let inner = Ctx.fresh ctx in
      Errors.expect ctx left.span ~expected:(Known.option k inner) ~found:l;
      Ctx.check ctx right inner;
      inner
  | Result _ | Neither ->
      let drop = Span.make ~file:left.span.file ~start:left.span.stop ~stop:right.span.stop in
      not_optional ctx left.span l ~what:"`??`"
        ~fixes:[ Diagnostic.fix "remove the `??` and its default" [ Diagnostic.replace drop "" ] ];
      ignore (Ctx.infer ctx right);
      l
