(* Where a module program starts: `pub fn main(env: Env) -> Result[(), E]`, with an [E] that
   shows (D0027). The runtime calls `main` itself, so no call in the program would report one of
   another shape. Only the file being checked is a program: a module it imports may name a
   function `main` as it likes. *)

open Mori_diag
open Mori_syntax.Ast
module Def = Mori_resolve.Def
module P = Mori_resolve.Program

(* Where each `main` of a module program is, in file order. A file with statements is a script,
   which starts at the first of them (D0012). *)
let starts (m : P.module_) =
  let statement = function Top_stmt _ -> true | Top_item _ -> false in
  if List.exists statement m.file.top then []
  else
    P.values_of m.values "main"
    |> List.map (fun (d : Def.t) ->
        match d.site with
        | Some span -> (span, d)
        | None -> Ice.fail "Entry.starts: `main` in `%s` has no site" m.path)
    |> List.sort (fun ((a : Span.t), _) ((b : Span.t), _) -> Int.compare a.start b.start)

(* The function that defines `main`, or [None] if a constant does. *)
let written (m : P.module_) =
  List.find_map
    (function
      | Top_item { item = I_fn ({ fn_name = Fn_plain name; _ } as f); _ } when name.text = "main" ->
          Some (f, name)
      | Top_item _ | Top_stmt _ -> None)
    m.file.top

(** {1 What is wrong with a `main`} *)

let params_problem (env : Env.t) ~here params =
  match List.map Ty.repr params with
  | [ Con (d, []) ] when Known.is d env.known.env -> None
  | [ p ] -> Some (Printf.sprintf "takes %s" (Ty_print.quoted ~here p))
  | [] -> Some "takes no parameters"
  | ps -> Some (Printf.sprintf "takes %d parameters" (List.length ps))

(* The [E] of a result `Result[(), E]`. *)
let error_type (env : Env.t) result =
  match Ty.repr result with
  | Con (d, [ value; e ]) when Known.is d env.known.result && Ty.is_unit value -> Some e
  | Con _ | Tuple _ | Fn _ | Var _ | Param _ | Error -> None

(** {1 The fix} *)

let insert (span : Span.t) at text = Diagnostic.replace { span with start = at; stop = at } text

(* The one parameter, for a `main` that takes none. *)
let param_edits (m : P.module_) (f : fn_def) (name : name) =
  let after = name.span.stop in
  let opens = after < String.length m.src.text && m.src.text.[after] = '(' in
  if f.params = [] && opens then [ insert name.span (after + 1) "env: Env" ] else []

(* The result, and the value that ends the program well, for a `main` that returns nothing. A
   result of any other type means something to whoever wrote it, so there is no clear edit. *)
let result_edits (m : P.module_) (f : fn_def) result =
  match f.fn_body with
  | Some body when Ty.is_unit result ->
      let close = body.span.stop - 1 in
      let brace_on_own_line = m.src.text.[close - 1] = '\n' in
      [
        (match f.result with
        | Some t -> Diagnostic.replace t.span "Result[(), String]"
        | None -> insert body.span body.span.start "-> Result[(), String] ");
        insert body.span close (if brace_on_own_line then "  Ok(())\n" else "\n  Ok(())\n");
      ]
  | Some _ | None -> []

(** {1 Checking} *)

let report (env : Env.t) span ~label edits =
  Env.report env
    (Diagnostic.error Codes.main_signature span
       "a program's `main` must be `pub fn main(env: Env) -> Result[(), E]`"
       ~label:("this one " ^ label)
       ~notes:
         [
           "the runtime gives `main` the root capabilities, and an `Err` from it is shown and ends \
            the program with status 1 (D0027)";
         ]
       ~fixes:
         (if edits = [] then []
          else [ Diagnostic.fix "give `main` the signature a program starts with" edits ]))

let check_signature (env : Env.t) (m : P.module_) ((f : fn_def), (name : name)) ~params ~result =
  let here = m.path in
  let params_problem = params_problem env ~here params and error = error_type env result in
  match (params_problem, error) with
  | None, Some e ->
      let ctx = Infer.context env m in
      let span = match f.result with Some t -> t.span | None -> name.span in
      Infer.within_item ctx (fun () ->
          Solve.require ctx ~span env.known.show e
            ~because:"the runtime shows the error `main` returns")
  | (Some _ | None), (Some _ | None) ->
      let result_problem =
        if Option.is_some error then None
        else Some (Printf.sprintf "returns %s" (Ty_print.quoted ~here result))
      in
      let edits problem make = if problem = None then Some [] else make () in
      let some = function [] -> None | edits -> Some edits in
      (* A fix that mended half of the signature would only move the error. *)
      let whole =
        match
          ( edits params_problem (fun () -> some (param_edits m f name)),
            edits result_problem (fun () -> some (result_edits m f result)) )
        with
        | Some a, Some b -> a @ b
        | Some _, None | None, (Some _ | None) -> []
      in
      report env name.span whole
        ~label:(String.concat " and " (List.filter_map Fun.id [ params_problem; result_problem ]))

(** Checks that [m], the file being checked, can start, if it is a module program. *)
let check (env : Env.t) (m : P.module_) =
  match starts m with
  | [] -> ()
  | _ :: (_ :: _ as others) ->
      List.iter (fun (span, _) -> report env span ~label:"is another `main`" []) others
  | [ (span, d) ] -> (
      match (written m, Hashtbl.find_opt env.values d.id) with
      | None, _ -> report env span ~label:"is not a function" []
      | Some _, Some { quantified = _ :: _; _ } -> report env span ~label:"is generic" []
      | Some f, Some { quantified = []; body } -> (
          match Ty.repr body with
          | Fn (params, result) when not (Known.has_error env.known body) ->
              check_signature env m f ~params ~result
          (* Its annotation is a mistake already reported. *)
          | Fn _ | Con _ | Tuple _ | Var _ | Param _ | Error -> ())
      | Some _, None -> Ice.fail "Entry.check: `main` in `%s` has no type" m.path)
