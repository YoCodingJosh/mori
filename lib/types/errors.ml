(* The diagnostics that several parts of the checker give. A mismatch names both types in
   Mori's syntax, and says why when the reason is not the types themselves: an integer
   literal that cannot be a Float (D0031), or a type that would contain itself. *)

open Mori_diag

(* An integer literal where a Float or Decimal is expected is written `2.0` or `2d`
   (D0031); the fix adds the suffix. *)
let literal_fix (ctx : Ctx.t) (span : Span.t) expected =
  let k = Ctx.known ctx in
  let suffix =
    match Ty.repr expected with
    | Con (d, []) when Known.is d k.float -> Some ".0"
    | Con (d, []) when Known.is d k.decimal -> Some "d"
    | Con _ | Tuple _ | Fn _ | Var _ | Param _ | Error -> None
  in
  let text = String.sub ctx.m.src.text span.start (Span.length span) in
  let digits = text <> "" && String.for_all (fun c -> (c >= '0' && c <= '9') || c = '_') text in
  match suffix with
  | Some suffix when digits ->
      [
        Diagnostic.fix
          (Printf.sprintf "write `%s%s`" text suffix)
          [ Diagnostic.replace (Span.point ~file:span.file span.stop) suffix ];
      ]
  | Some _ | None -> []

let is_literal t =
  match Ty.repr t with
  | Var { contents = Unbound { literal; _ } } -> literal
  | Con _ | Tuple _ | Fn _ | Var _ | Param _ | Error -> false

let is_stream (ctx : Ctx.t) t =
  match Ty.repr t with
  | Con (d, _) -> Known.is d (Ctx.known ctx).stream
  | Tuple _ | Fn _ | Var _ | Param _ | Error -> false

(** Where a list is needed and the value at [span] is a stream, the fix that makes it one (D0169). A
    name's is made where the `let` gives it its value: `.to_list()` at each use would leave nothing
    for the next. After a pipeline it would be the last call's, so there is none. *)
let to_list_fix (ctx : Ctx.t) (span : Span.t) ~found =
  let value =
    match Env.def_at ctx.env span with
    | Some { kind = Local _; id; name; _ } when Span.length span = String.length name ->
        Hashtbl.find_opt ctx.env.streams id
    | Some _ | None -> Some span
  in
  let piped (at : Span.t) =
    String.exists (fun c -> c = '|') (String.sub ctx.m.src.text at.start (Span.length at))
  in
  match value with
  | Some at when is_stream ctx found && not (piped at) ->
      [
        Diagnostic.fix "keep all its values with `.to_list()`"
          [ Diagnostic.replace (Span.point ~file:at.file at.stop) ".to_list()" ];
      ]
  | Some _ | None -> []

let stream_note =
  "a `Stream` gives each value once, as it comes; `.to_list()` keeps them all (D0169)"

(** Reports that the value at [span] has type [found] where [expected] is needed. *)
let mismatch ?(notes = []) ?(labels = []) (ctx : Ctx.t) (span : Span.t) ~expected ~found
    (failure : Unify.failure) =
  let quoted = Ctx.quoted ctx in
  let wants_list =
    is_stream ctx found
    &&
    match Ty.repr expected with
    | Con (d, _) -> Known.is d (Ctx.known ctx).list
    | Tuple _ | Fn _ | Var _ | Param _ | Error -> false
  in
  match failure with
  | Mismatch ->
      Ctx.report ctx
        (Diagnostic.error Codes.mismatched_types span
           (Printf.sprintf "expected %s, found %s" (quoted expected) (quoted found))
           ~label:(Printf.sprintf "expected %s" (quoted expected))
           ~labels
           ~notes:(if wants_list then notes @ [ stream_note ] else notes)
           ~fixes:(if wants_list then to_list_fix ctx span ~found else []))
  | Not_integer when is_literal expected ->
      Ctx.report ctx
        (Diagnostic.error Codes.mismatched_types span
           (Printf.sprintf "expected an integer, found %s" (quoted found))
           ~label:"expected an integer" ~labels ~notes)
  | Not_integer ->
      Ctx.report ctx
        (Diagnostic.error Codes.mismatched_types span
           (Printf.sprintf "expected %s, found an integer" (quoted expected))
           ~label:"an integer literal" ~labels
           ~notes:
             (notes
             @ [
                 "an integer literal has an integer type; a Float is written `2.0` and a Decimal \
                  `2d` (D0031)";
               ])
           ~fixes:(literal_fix ctx span expected))
  | Occurs ->
      Ctx.report ctx
        (Diagnostic.error Codes.mismatched_types span
           (Printf.sprintf "expected %s, found %s" (quoted expected) (quoted found))
           ~label:"this type would have to contain itself" ~labels ~notes)

(* A `Ref[A]` converts to a `Ref[P]` when actor [A] declares protocol [P], and any ref
   converts to a `Ref[Actor]` (D0041, D0047). *)
let ref_target (ctx : Ctx.t) t =
  let k = Ctx.known ctx in
  match Ty.repr t with
  | Con (r, [ arg ]) when Known.is r k.ref_ -> (
      match Ty.repr arg with
      | Con (d, []) -> Some d
      | Con _ | Tuple _ | Fn _ | Var _ | Param _ | Error -> None)
  | Con _ | Tuple _ | Fn _ | Var _ | Param _ | Error -> None

(* Why a `Ref` to an actor did not convert to a `Ref` to a protocol. *)
let ref_notes (ctx : Ctx.t) ~expected ~found =
  match (ref_target ctx expected, ref_target ctx found) with
  | Some ({ kind = Protocol; _ } as p), Some ({ kind = Actor _; _ } as a) ->
      [
        Printf.sprintf
          "`%s` does not declare `%s`; an actor converts to the protocols it lists after `:` \
           (D0041)"
          a.name p.name;
      ]
  | Some _, Some _ | Some _, None | None, (Some _ | None) -> []

let ref_converts (ctx : Ctx.t) ~expected ~found =
  let k = Ctx.known ctx in
  let target t =
    match Ty.repr t with
    | Con (r, [ inner ]) when Known.is r k.ref_ -> (
        match Ty.repr inner with
        | Con (d, []) -> Some d
        | Con _ | Tuple _ | Fn _ | Var _ | Param _ | Error -> None)
    | Con _ | Tuple _ | Fn _ | Var _ | Param _ | Error -> None
  in
  match (target expected, target found) with
  | Some ({ kind = Protocol; _ } as p), Some ({ kind = Actor _ | Protocol; _ } as a) ->
      Known.is p k.actor
      || List.exists (Known.is p)
           (Option.value (Hashtbl.find_opt ctx.env.protocols a.id) ~default:[])
  | Some _, Some _ | Some _, None | None, (Some _ | None) -> false

(** Checks that a value of type [found] can go where [expected] is needed, unifying the two; reports
    a mismatch at [span]. *)
let expect ?notes ?labels (ctx : Ctx.t) (span : Span.t) ~expected ~found =
  if not (ref_converts ctx ~expected ~found) then
    match Unify.unify (Ctx.known ctx) expected found with
    | Ok () -> ()
    | Error failure ->
        let notes = Option.value notes ~default:[] @ ref_notes ctx ~expected ~found in
        mismatch ~notes ?labels ctx span ~expected ~found failure

(** Notes for a block whose arity does not fit the function expected (D0026). *)
let block_notes (b : Mori_syntax.Ast.block) expected =
  match (b.params, Ty.repr expected) with
  | [], Fn (_ :: _ :: _, _) ->
      [ "a block for a function of two or more parameters names them: `{ a, b -> ... }` (D0026)" ]
  | [], Fn ([], _) ->
      [ "`it` makes a block take one argument, and a block here takes none (D0026)" ]
  | ([] | _ :: _), (Fn _ | Con _ | Tuple _ | Var _ | Param _ | Error) -> []

(** A method call, field read or index on a value whose type nothing has fixed yet, as a block's
    parameter that no expected type gave a type. [what] is the call or read: "`.name()`". *)
let unknown_receiver (ctx : Ctx.t) ~(span : Span.t) ~what =
  Ctx.report ctx
    (Diagnostic.error Codes.unknown_receiver span
       (Printf.sprintf "cannot tell the type of the value %s is used on" what)
       ~label:"its type is not known yet here"
       ~notes:
         [
           "methods, fields and indexes are found through the value's type, so that type must be \
            known where they are used; give the binding that holds it a type, or pass a block \
            where a function type is expected";
         ])
