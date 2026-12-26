(* What `Mori.eval[T]` asks of the code it checks (D0049, D0085): its last statement must be
   an expression of type [T].

   [T] is the host's type, from a program of its own, so it is first made the plugin's. A
   type from a std module the plugin has loaded becomes the plugin's own definition of it.
   Any other type, such as one the host defines or a type parameter, becomes a rigid type
   the plugin cannot name, so only a value of every type, such as `None`, fits it. The last
   statement is inferred and then unified with [T], before integer literals settle, so `42`
   can end a plugin asked for an `Int64`. *)

open Mori_diag
open Mori_syntax
open Ast
module Def = Mori_resolve.Def
module P = Mori_resolve.Program

(** {1 The host's type} *)

(* The plugin's own definition of the std type [d], if it has loaded [d]'s module. *)
let own (env : Env.t) (d : Def.t) =
  if not (String.starts_with ~prefix:"std/" d.module_path) then None
  else
    match P.find_module env.prog d.module_path with
    | Some m -> (
        match Hashtbl.find_opt m.types d.name with
        | Some own when own.pub -> Some own
        | Some _ | None -> None)
    | None -> None

(** The host's type [t] as the plugin's; [here] is the host's module, where messages name [t]'s
    parts as the host wrote them. *)
let translate (env : Env.t) ~here t =
  let rigid t =
    let pid = env.next_param in
    env.next_param <- pid - 1;
    Ty.Param { pid; name = Ty_print.to_string ~here t }
  in
  let rec go t =
    match Ty.repr t with
    | Con (d, args) -> (
        match own env d with Some d -> Ty.Con (d, List.map go args) | None -> rigid t)
    | Tuple ts -> Ty.Tuple (List.map go ts)
    | Fn (ps, r) -> Ty.Fn (List.map go ps, go r)
    | (Var _ | Param _ | Error) as t -> rigid t
  in
  go t

(** {1 The last statement} *)

(* A type as the message quotes it, with its article: "an `Int`", "a `List[String]`", "`()`".
   An integer literal that nothing has fixed is an `Int`, as it would become (D0031). *)
let described (ctx : Ctx.t) t =
  if Errors.is_literal t then "an `Int`"
  else if Ty.is_unit t then "`()`"
  else
    let text = Ctx.show ctx t in
    let vowel = match text.[0] with 'A' | 'E' | 'I' | 'O' | 'U' -> true | _ -> false in
    Printf.sprintf "%s `%s`" (if vowel then "an" else "a") text

let what_ends (s : stmt) =
  match s.stmt with
  | S_let _ -> Some "a `let`"
  | S_var _ -> Some "a `var`"
  | S_assign _ -> Some "an assignment"
  | S_for _ -> Some "a `for` loop"
  | S_assert _ -> Some "an `assert`"
  | S_forall _ -> Some "a `forall`"
  | S_expr _ | S_jump _ | S_error -> None

(* Reports that the plugin ends with a value of type [found] rather than [expected]. *)
let wrong_end (ctx : Ctx.t) ~(span : Span.t) ~expected ~found (last : stmt option) =
  let notes =
    match (last, Option.bind last what_ends) with
    | None, _ -> [ "it has no statements, so its value is `()`; its value is its last expression" ]
    | Some _, Some what ->
        [
          Printf.sprintf "it ends with %s, which gives `()`; its value is its last expression" what;
        ]
    | Some _, None -> []
  in
  Ctx.report ctx
    (Diagnostic.error Codes.eval_result span
       (Printf.sprintf "the plugin must end with %s, not %s" (described ctx expected)
          (described ctx found))
       ~notes)

(** Checks a plugin's statements, in order, and that the last one gives [expected]. [span] is the
    plugin's file, where a plugin with no statements ends. *)
let statements (ctx : Ctx.t) (ss : stmt list) ~(span : Span.t) expected =
  let rec go ?before = function
    | [] -> (Ty.unit, None)
    | [ last ] -> (Stmts.last_stmt ctx last Infer ~ends_script:true, Some last)
    | s :: rest ->
        Stmts.stmt ?before ctx s;
        go ~before:s rest
  in
  let found, last = go ss in
  match Unify.unify (Ctx.known ctx) found expected with
  | Ok () -> ()
  | Error _ when Known.has_error (Ctx.known ctx) found -> ()
  | Error _ ->
      let span =
        match last with Some s -> s.span | None -> Span.point ~file:span.file span.stop
      in
      (* Once the integer literals settle, so `Some(1)` is quoted as the `Int?` it becomes. *)
      ctx.env.later <- (fun () -> wrong_end ctx ~span ~expected ~found last) :: ctx.env.later
