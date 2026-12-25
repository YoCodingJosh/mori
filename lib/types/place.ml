(* Places, which assignments and `var self` methods change. A place starts at a `var`
   binding, an actor's `state` field, or `self` in a `var self` method (grammar §5,
   D0029), and a block cannot change a binding it captured (D0043). *)

open Mori_diag
open Mori_syntax
module Def = Mori_resolve.Def
open Ast

(* The binding a place starts at. The parser has rejected any other place (E0029). *)
let rec root (e : expr) =
  match e.expr with
  | E_name _ | E_self -> Some e
  | E_index { target; _ } | E_field { target; _ } | E_paren target -> root target
  | E_literal _ | E_string _ | E_constructor _ | E_todo | E_unit | E_tuple _ | E_list _ | E_map _
  | E_record _ | E_block _ | E_if _ | E_match _ | E_binary_literal _ | E_spawn _ | E_unsafe _
  | E_call _ | E_try _ | E_unary _ | E_message _ | E_within _ | E_binary _ | E_error ->
      None

let is_ident c = Chars.is_ident_char c

(* The `let` keyword right before a binding's name, which the fix turns into `var`. *)
let let_before (text : string) (site : Span.t) =
  let i = ref (site.start - 1) in
  while !i >= 0 && (text.[!i] = ' ' || text.[!i] = '\t') do
    decr i
  done;
  let start = !i - 2 in
  if start >= 0 && String.sub text start 3 = "let" && (start = 0 || not (is_ident text.[start - 1]))
  then Some (Span.make ~file:site.file ~start ~stop:(start + 3))
  else None

(* What changes a place: an assignment, a `var self` method (D0029), or a C function that
   writes a `var` argument (D0120). *)
type change = Assigned | Changed_by of string | Written_by of string

let not_var (ctx : Ctx.t) ?(change = Assigned) (d : Def.t) (span : Span.t) =
  let site = Option.to_list d.site in
  let fixes, notes =
    match (d.kind, d.site) with
    | Local _, Some site when d.name = "self" ->
        ( [
            Diagnostic.fix "take `var self`"
              [ Diagnostic.replace (Span.point ~file:site.file site.start) "var " ];
          ],
          [ "a method that changes its receiver takes `var self` (D0029)" ] )
    | Local _, Some site -> (
        match let_before ctx.m.src.text site with
        | Some keyword ->
            ([ Diagnostic.fix "bind it with `var`" [ Diagnostic.replace keyword "var" ] ], [])
        | None -> ([], [ "only `var` bindings and an actor's `state` fields can be assigned" ]))
    | ( ( Local _ | Module _ | Type _ | Protocol | Actor _ | Type_param | Constructor _ | Fn _
        | Const | Sigil | Field ),
        _ ) ->
        ([], [ "only `var` bindings and an actor's `state` fields can be assigned" ])
  in
  let message, label =
    match change with
    | Assigned ->
        (Printf.sprintf "`%s` is not a `var`, so it cannot be assigned" d.name, "assigned here")
    | Changed_by m ->
        ( Printf.sprintf "`%s` is not a `var`, so `%s` cannot change it" d.name m,
          Printf.sprintf "`%s` takes `var self`" m )
    | Written_by f ->
        ( Printf.sprintf "`%s` is not a `var`, so `%s` cannot write it" d.name f,
          Printf.sprintf "`%s` takes it as `var`" f )
  in
  Ctx.report ctx
    (Diagnostic.error Codes.not_var span message ~label
       ~labels:(List.map (fun s -> Diagnostic.label s "bound here") site)
       ~notes ~fixes)

let captured (ctx : Ctx.t) ?(change = Assigned) (d : Def.t) (span : Span.t) =
  let message =
    match change with
    | Assigned -> Printf.sprintf "a block cannot assign `%s`, which it captured" d.name
    | Changed_by m -> Printf.sprintf "a block cannot call `%s` on `%s`, which it captured" m d.name
    | Written_by f ->
        Printf.sprintf "a block cannot pass `%s`, which it captured, to `%s` as `var`" d.name f
  in
  Ctx.report ctx
    (Diagnostic.error Codes.captured_assignment span message
       ~label:
         (match change with
         | Assigned -> "assigned inside a block"
         | Changed_by _ | Written_by _ -> "changed inside a block")
       ~labels:(List.map (fun s -> Diagnostic.label s "bound outside it") (Option.to_list d.site))
       ~notes:
         [
           "a block captures the values of the bindings it uses (D0043); use a `for` loop, or \
            return the new value from the block";
         ])

(** Checks that [place] can be assigned, or changed by a [var self] method. *)
let assignable (ctx : Ctx.t) ?(change = Assigned) (place : expr) =
  match root place with
  | None -> ()
  | Some r -> (
      match Env.def_at ctx.env r.span with
      | None -> ()
      | Some d -> (
          match d.kind with
          | Local { var = true } ->
              let bound = Option.value (Hashtbl.find_opt ctx.env.depths d.id) ~default:0 in
              if bound < ctx.depth then captured ctx ~change d r.span
          | Local { var = false }
          | Module _ | Type _ | Protocol | Actor _ | Type_param | Constructor _ | Fn _ | Const
          | Sigil | Field ->
              not_var ctx ~change d r.span))

(* The name after the innermost `?.` inside [e], as in [r.q?.items], if [e] has one. *)
let rec after_optional (e : expr) =
  match e.expr with
  | E_field { optional = true; field; _ } -> Some field.span
  | E_field { target; optional = false; _ } | E_index { target; _ } | E_paren target ->
      after_optional target
  | E_name _ | E_self | E_literal _ | E_string _ | E_constructor _ | E_todo | E_unit | E_tuple _
  | E_list _ | E_map _ | E_record _ | E_block _ | E_if _ | E_match _ | E_binary_literal _
  | E_spawn _ | E_unsafe _ | E_call _ | E_try _ | E_unary _ | E_message _ | E_within _ | E_binary _
  | E_error ->
      None

(* `?.` gives what it calls a copy of the value inside the option, which is stored nowhere,
   so a change to it would be lost. [after] is the name the `?.` comes before. *)
let through_optional (ctx : Ctx.t) ~by ~(after : Span.t) ~(at : Span.t) =
  let op = Options.operator_before ctx.m.src.text ~before:after "?." in
  Ctx.report ctx
    (Diagnostic.error Codes.optional_receiver (Option.value op ~default:after)
       (Printf.sprintf "`%s` changes its receiver, so it cannot be called through `?.`" by)
       ~label:"this reaches a copy of the value inside the option"
       ~labels:[ Diagnostic.label at (Printf.sprintf "`%s` takes `var self`" by) ]
       ~notes:
         [
           "a `var self` method changes a place (D0029), and the value inside an option is not \
            stored in one, so the change would be lost";
           "call a method that returns a changed copy and store the option back, as `xs = \
            xs?.appended(x)` does for a list, or take the value out with `if let`, change it and \
            store it back";
         ])

(** Checks that a call of the [var self] method [by], written at [at], can change its receiver
    [target]: a place that starts at a [var] (D0029), reached without `?.`. [optional] says whether
    the call itself is [target?.by(...)]. *)
let changeable (ctx : Ctx.t) (target : expr) ~by ~(at : Span.t) ~optional =
  let after = if optional then Some at else after_optional target in
  match (after, root target) with
  | Some after, _ -> through_optional ctx ~by ~after ~at
  | None, Some _ -> assignable ctx ~change:(Changed_by by) target
  | None, None ->
      Ctx.report ctx
        (Diagnostic.error Codes.not_place target.span
           (Printf.sprintf "`%s` changes its receiver, but this value is not stored anywhere" by)
           ~label:"a temporary value"
           ~notes:
             [
               "a `var self` method changes a place: a `var` binding, an actor's `state` field or \
                `self` in a `var self` method, then any fields and indexes (D0029); bind the value \
                with `var` first";
             ])

(** {1 `var` arguments (D0120)} *)

(** Checks that [arg], passed to C function [fn]'s [var] parameter, is a place: a `var` binding, an
    actor's `state` field or `self` in a `var self` method, then any fields and indexes, reached
    without `?.`. *)
let written (ctx : Ctx.t) (arg : expr) ~fn =
  match (after_optional arg, root arg) with
  | Some after, _ ->
      let op = Options.operator_before ctx.m.src.text ~before:after "?." in
      Ctx.report ctx
        (Diagnostic.error Codes.optional_receiver (Option.value op ~default:after)
           (Printf.sprintf "`%s` writes this argument, so it cannot be reached through `?.`" fn)
           ~label:"this reaches a copy of the value inside the option"
           ~notes:
             [
               "the value inside an option is not stored in a place, so what C wrote would be \
                lost; take it out with `if let`, pass that, and store it back";
             ])
  | None, Some _ -> assignable ctx ~change:(Written_by fn) arg
  | None, None ->
      Ctx.report ctx
        (Diagnostic.error Codes.not_place arg.span
           (Printf.sprintf "`%s` writes this argument, but it is not stored anywhere" fn)
           ~label:"a temporary value"
           ~notes:
             [
               "C writes a `var` parameter, and the argument's place takes what it wrote: a `var` \
                binding, an actor's `state` field or `self` in a `var self` method, then any \
                fields and indexes (D0120); bind the value with `var` first";
             ])

(* One step down from where a place starts: a field, by name, or an index, which may be any. *)
type step = Field_step of string | Index_step

(* The binding [e] starts at and the steps down from it, for a place. *)
let rec path (ctx : Ctx.t) (e : expr) =
  match e.expr with
  | E_name _ | E_self -> Option.map (fun (d : Def.t) -> (d, [])) (Env.def_at ctx.env e.span)
  | E_paren inner -> path ctx inner
  | E_field { target; field; _ } ->
      Option.map (fun (d, steps) -> (d, steps @ [ Field_step field.text ])) (path ctx target)
  | E_index { target; _ } ->
      Option.map (fun (d, steps) -> (d, steps @ [ Index_step ])) (path ctx target)
  | E_literal _ | E_string _ | E_constructor _ | E_todo | E_unit | E_tuple _ | E_list _ | E_map _
  | E_record _ | E_block _ | E_if _ | E_match _ | E_binary_literal _ | E_spawn _ | E_unsafe _
  | E_call _ | E_try _ | E_unary _ | E_message _ | E_within _ | E_binary _ | E_error ->
      None

(* Whether one of two paths from one binding leads into the other. Two indexes may be the same
   one, so they match. *)
let rec within a b =
  match (a, b) with
  | [], _ | _, [] -> true
  | Field_step x :: a, Field_step y :: b -> x = y && within a b
  | Index_step :: a, Index_step :: b -> within a b
  | Field_step _ :: _, Index_step :: _ | Index_step :: _, Field_step _ :: _ -> false

let text_of (ctx : Ctx.t) (s : Span.t) = String.sub ctx.m.src.text s.start (s.stop - s.start)

(** Reports each of C function [fn]'s [var] arguments [args] that names the place an earlier one
    does, or a place inside it or around it: C writes both, and the places take their values one
    after the other, so one write would be lost. *)
let overlapping (ctx : Ctx.t) ~fn (args : expr list) =
  let paths = List.filter_map (fun a -> Option.map (fun p -> (a, p)) (path ctx a)) args in
  let rec check = function
    | [] -> ()
    | ((earlier : expr), ((d : Def.t), steps)) :: rest ->
        List.iter
          (fun ((later : expr), ((e : Def.t), more)) ->
            if d.id = e.id && within steps more then
              Ctx.report ctx
                (Diagnostic.error Codes.overlapping_var later.span
                   (Printf.sprintf "`%s` overlaps `%s`, which `%s` also writes"
                      (text_of ctx later.span) (text_of ctx earlier.span) fn)
                   ~label:"the second `var` argument"
                   ~labels:[ Diagnostic.label earlier.span "the first" ]
                   ~notes:
                     [
                       "C writes both, and the places take what it wrote one after the other, so \
                        one write would be lost (D0120); two indexes may be the same, so they \
                        count as one place";
                     ]))
          rest;
        check rest
  in
  check paths
