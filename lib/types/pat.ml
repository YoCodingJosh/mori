(* Patterns, checked against the type of the value they match. Each name a pattern binds
   gets the type of the part it matches; [bind] says how the binding is stored, so a `let`
   can generalize it. A regex pattern matches a `String` and binds its captures. *)

open Mori_diag
open Mori_syntax
module Def = Mori_resolve.Def
open Ast

type binder = Def.t -> Ty.t -> unit

let mono (ctx : Ctx.t) : binder = fun d t -> Hashtbl.replace ctx.env.values d.id (Ty.mono t)

(* Binds the name the resolver defined at [span], noting how many blocks enclose it. *)
let bind_name (ctx : Ctx.t) ~(bind : binder) (span : Span.t) t =
  match Env.def_at ctx.env span with
  | Some d ->
      Hashtbl.replace ctx.env.depths d.id ctx.depth;
      bind d t
  | None -> ()

(* The regex's named captures are `String`s; M6's step 5 types the optional ones. *)
let captures (ctx : Ctx.t) ~bind:b (span : Span.t) text =
  let regex = Regex.parse ~file:span.file ~offset:(span.start + 1) text in
  List.iter
    (fun (c : Regex.capture) -> bind_name ctx ~bind:b c.span (Known.con (Ctx.known ctx).string))
    regex.captures

let literal (ctx : Ctx.t) ~bind (p : pattern) (lit : literal) =
  match lit with
  | L_int text -> Lit.integer ctx p.span text
  | L_regex { pattern = text; _ } ->
      captures ctx ~bind p.span text;
      Known.con (Ctx.known ctx).string
  | L_sigil _ -> Lit.sigil ctx p.span
  | L_float _ | L_decimal _ | L_duration _ | L_bool _ | L_string _ | L_raw_string _ ->
      Lit.simple ctx lit

(** The fields and type a constructor pattern's name stands for, fresh for this use. *)
let constructor_type (ctx : Ctx.t) (q : qualified) =
  match Env.def_at ctx.env q.name.span with
  | Some ({ kind = Constructor _; _ } as d) -> (
      match Hashtbl.find_opt ctx.env.values d.id with
      | Some scheme -> (
          match Ctx.instantiate ctx scheme with
          | Fn (fields, result) -> Some (fields, result)
          | (Con _ | Tuple _ | Var _ | Param _ | Error) as result -> Some ([], result))
      | None -> None)
  | Some _ | None -> None

let count n what = Printf.sprintf "%d %s%s" n what (if n = 1 then "" else "s")

(* [Circle(r, extra)] for a [Circle] with one field. A pattern names every field, or uses
   `_` for the ones it ignores. *)
let wrong_arity (ctx : Ctx.t) (p : pattern) (name : qualified) ~fields ~given =
  let n = List.length fields and m = List.length given in
  let fixes =
    match (fields, given) with
    | _ :: _, [] ->
        let at = Span.make ~file:p.span.file ~start:p.span.stop ~stop:p.span.stop in
        let blanks = String.concat ", " (List.map (fun _ -> "_") fields) in
        [
          Diagnostic.fix
            (Printf.sprintf "match its fields: `(%s)`" blanks)
            [ Diagnostic.replace at ("(" ^ blanks ^ ")") ];
        ]
    | [], _ :: _ ->
        let drop = Span.make ~file:p.span.file ~start:name.name.span.stop ~stop:p.span.stop in
        [ Diagnostic.fix "remove the parentheses" [ Diagnostic.replace drop "" ] ]
    | [], [] | _ :: _, _ :: _ -> []
  in
  Ctx.report ctx
    (Diagnostic.error Codes.pattern_arity p.span
       (Printf.sprintf "`%s` has %s, but the pattern gives %d" name.name.text (count n "field") m)
       ~notes:[ "a constructor pattern matches each field; `_` ignores one" ]
       ~fixes)

let rec pattern (ctx : Ctx.t) ?(bind = mono ctx) (p : pattern) (expected : Ty.t) =
  Env.record ctx.env p.span p.id expected;
  let against found = Errors.expect ctx p.span ~expected ~found in
  match p.pat with
  | P_wildcard | P_error -> ()
  | P_bind _ -> bind_name ctx ~bind p.span expected
  | P_literal lit -> against (literal ctx ~bind p lit)
  | P_tuple ps ->
      let parts = List.map (fun _ -> Ctx.fresh ctx) ps in
      against (Ty.Tuple parts);
      List.iter2 (fun p t -> pattern ctx ~bind p t) ps parts
  | P_constructor { name; args } -> (
      match constructor_type ctx name with
      | None -> Option.iter (List.iter (fun p -> pattern ctx ~bind p Ty.Error)) args
      | Some (fields, result) ->
          against result;
          let given = Option.value args ~default:[] in
          if List.length given = List.length fields then
            List.iter2 (fun p t -> pattern ctx ~bind p t) given fields
          else (
            wrong_arity ctx p name ~fields ~given;
            List.iter (fun p -> pattern ctx ~bind p Ty.Error) given))
  | P_binary segments ->
      against (Known.con (Ctx.known ctx).bytes);
      List.iter
        (fun (s : segment_pattern) ->
          match s.value with
          | Seg_bind n -> bind_name ctx ~bind n.span Ty.Error
          | Seg_int _ | Seg_wildcard -> ())
        segments
