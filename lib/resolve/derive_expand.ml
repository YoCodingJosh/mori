(* User-defined derives (D0034). For each type whose `derive(...)` names a protocol that a
   `derive P for T` item derives, the item's functions are copied into an ordinary
   `impl P for` the type, which later stages resolve, check and lower like any impl.

   In a copy, `T` is the type, and each `comptime for field in T.fields { ... }` becomes one
   copy of its body per field, in declaration order, where `field.name` is the field's name
   and `field.get(value)` reads that field. The copy lives in the derive's module, so its
   names mean what they mean there. Each copy, and each field's copy of a loop body, gets
   a file of its own (Program.copy); a diagnostic in one is moved to the `derive(P)` that
   asked for it, naming the line in the derive and the field. *)

open Mori_diag
open Mori_syntax
open Ast
module P = Program

type derive_item = {
  in_module : P.module_;
  item : item;
  derived : name;
  type_param : name;
  members : member list;
}

let derive_items (prog : P.t) =
  List.concat_map
    (fun (m : P.module_) ->
      List.filter_map
        (function
          | Top_item ({ item = I_derive { derived; target; members }; _ } as item) ->
              Some { in_module = m; item; derived; type_param = target; members }
          | Top_item _ | Top_stmt _ -> None)
        m.file.top)
    prog.order

let type_in (m : P.module_) (n : name) = Option.map snd (Scope.find_type [ m.items ] n.text)
let move file (span : Span.t) = { span with file }

let copy_file (prog : P.t) (d : derive_item) ~asked_by ~for_type ~field =
  let id = P.fresh_file prog in
  let copy_src = Source.make ~id ~path:d.in_module.src.path d.in_module.src.text in
  Hashtbl.replace prog.copies id { copy_src; origin = d.in_module.src; asked_by; for_type; field };
  id

(** {1 Recognizing what a copy rewrites} *)

(* Whether [e] is `T.fields`. *)
let reads_fields ~type_param (e : expr) =
  match e.expr with
  | E_field
      {
        target = { expr = E_constructor { qualifier = None; name; _ }; _ };
        field;
        optional = false;
      } ->
      name.text = type_param && field.text = "fields"
  | E_field _ | E_literal _ | E_string _ | E_name _ | E_constructor _ | E_self | E_todo | E_unit
  | E_paren _ | E_tuple _ | E_list _ | E_map _ | E_record _ | E_block _ | E_if _ | E_match _
  | E_binary_literal _ | E_spawn _ | E_unsafe _ | E_call _ | E_index _ | E_try _ | E_unary _
  | E_message _ | E_within _ | E_binary _ | E_error ->
      false

(* The loop variable and body of `comptime for field in T.fields { ... }`. *)
let fields_loop ~type_param (s : stmt) =
  match s.stmt with
  | S_for { comptime = true; pattern = { pat = P_bind var; _ }; iterable; body }
    when reads_fields ~type_param iterable ->
      Some (var, body)
  | S_for _ | S_let _ | S_var _ | S_assign _ | S_jump _ | S_assert _ | S_forall _ | S_expr _
  | S_error ->
      None

type field_use = Field_name | Field_get of { value : expr; get : name }

(* `field.name` or `field.get(value)`, for the loop variable [var]. *)
let field_use ~var (e : expr) =
  let is_var (target : expr) =
    match target.expr with
    | E_name v -> v = var
    | E_literal _ | E_string _ | E_constructor _ | E_self | E_todo | E_unit | E_paren _ | E_tuple _
    | E_list _ | E_map _ | E_record _ | E_block _ | E_if _ | E_match _ | E_binary_literal _
    | E_spawn _ | E_unsafe _ | E_call _ | E_index _ | E_field _ | E_try _ | E_unary _ | E_message _
    | E_within _ | E_binary _ | E_error ->
        false
  in
  match e.expr with
  | E_field { target; field = { text = "name"; _ }; optional = false } when is_var target ->
      Some Field_name
  | E_call
      {
        callee =
          { expr = E_field { target; field = { text = "get"; _ } as get; optional = false }; _ };
        args = Some [ { label = None; value; _ } ];
        trailing = None;
      }
    when is_var target ->
      Some (Field_get { value; get })
  | E_field _ | E_call _ | E_literal _ | E_string _ | E_name _ | E_constructor _ | E_self | E_todo
  | E_unit | E_paren _ | E_tuple _ | E_list _ | E_map _ | E_record _ | E_block _ | E_if _
  | E_match _ | E_binary_literal _ | E_spawn _ | E_unsafe _ | E_index _ | E_try _ | E_unary _
  | E_message _ | E_within _ | E_binary _ | E_error ->
      None

(** {1 Copying} *)

(* `T`, written in a copy, stands for the type that asked. *)
let pin_type (prog : P.t) ~type_param ~(target : Def.t) (m : Ast_map.t) (t : type_expr) =
  let t = Ast_map.type_expr m t in
  (match t.ty with
  | T_named { name = { qualifier = None; name; _ }; args = [] } when name.text = type_param ->
      Hashtbl.replace prog.pinned (name.span.file, name.span.start) target
  | T_named _ | T_option _ | T_unit | T_tuple _ | T_function _ | T_error -> ());
  t

(* The `T` of `T.name(...)` in a copy, too: a protocol's function on that type (D0153). *)
let pin_owner (prog : P.t) ~type_param ~(target : Def.t) (m : Ast_map.t) (e : expr) =
  let e = Ast_map.expr m e in
  (match e.expr with
  | E_field { target = { expr = E_constructor { qualifier = None; name; _ }; _ }; _ }
    when name.text = type_param ->
      Hashtbl.replace prog.pinned (name.span.file, name.span.start) target
  | E_field _ | E_literal _ | E_string _ | E_name _ | E_constructor _ | E_self | E_todo | E_unit
  | E_paren _ | E_tuple _ | E_list _ | E_map _ | E_record _ | E_block _ | E_if _ | E_match _
  | E_binary_literal _ | E_spawn _ | E_unsafe _ | E_call _ | E_index _ | E_try _ | E_unary _
  | E_message _ | E_within _ | E_binary _ | E_error ->
      ());
  e

let not_a_record (prog : P.t) (d : derive_item) ~asked_by ~for_type =
  P.report prog
    (Diagnostic.error Codes.derive_fields asked_by
       (Printf.sprintf "`derive(%s)` reads the fields of `%s`, but `%s` is not a record"
          d.derived.text for_type for_type)
       ~label:"asks for a derive that needs fields"
       ~notes:[ "`comptime for field in T.fields` works only for record types (D0034)" ])

(* The impl that [d] derives for type [target], whose fields are [fields] if it is a record. *)
let impl_for (prog : P.t) (d : derive_item) ~(protocol : Def.t) ~(target : Def.t) ~fields ~asked_by
    =
  let for_type = target.name and type_param = d.type_param.text in
  let file = copy_file prog d ~asked_by ~for_type ~field:None in
  let field_files =
    List.map
      (fun f -> (f, copy_file prog d ~asked_by ~for_type ~field:(Some f)))
      (Option.value fields ~default:[])
  in
  let pin = pin_type prog ~type_param ~target in
  let copy_expr = pin_owner prog ~type_param ~target in
  (* One field's copy of a loop body. *)
  let field_copy ~var (field, field_file) (body : body) =
    let rec on_expr (m : Ast_map.t) (e : expr) =
      match field_use ~var e with
      | Some Field_name ->
          {
            e with
            expr = E_literal (L_string { quote = Quoted; text = field });
            span = m.span e.span;
          }
      | Some (Field_get { value; get }) ->
          let field_name = { text = field; span = m.span get.span } in
          {
            e with
            expr = E_field { target = on_expr m value; field = field_name; optional = false };
            span = m.span e.span;
          }
      | None -> copy_expr m e
    in
    let m = { Ast_map.span = move field_file; on_expr; on_stmts = Ast_map.stmts; on_type = pin } in
    m.on_stmts m body.stmts
  in
  let on_stmts (m : Ast_map.t) (stmts : stmt list) =
    List.concat_map
      (fun (s : stmt) ->
        match fields_loop ~type_param s with
        | Some (var, body) -> (
            match fields with
            | Some _ -> List.concat_map (fun ff -> field_copy ~var ff body) field_files
            | None ->
                not_a_record prog d ~asked_by ~for_type;
                [])
        | None -> [ Ast_map.stmt m s ])
      stmts
  in
  let m = { Ast_map.span = move file; on_expr = copy_expr; on_stmts; on_type = pin } in
  let members = List.map (Ast_map.member m) d.members in
  let protocol_name = Ast_map.name m d.derived in
  let target_name = { text = for_type; span = move file d.type_param.span } in
  Hashtbl.replace prog.pinned (protocol_name.span.file, protocol_name.span.start) protocol;
  Hashtbl.replace prog.pinned (target_name.span.file, target_name.span.start) target;
  (* Parser ids are never negative, so these two cannot meet one. *)
  let named (n : name) id =
    {
      ty = T_named { name = { qualifier = None; name = n; span = n.span }; args = [] };
      span = n.span;
      id;
    }
  in
  {
    item = I_impl { protocol = named protocol_name (-1); target = named target_name (-2); members };
    span = move file d.item.span;
    id = d.item.id;
    docs = [];
    pub = None;
  }

(** {1 Where `comptime for` may go} *)

let misplaced_loop (prog : P.t) (m : P.module_) (s : stmt) =
  let keyword = "comptime " in
  let n = String.length keyword in
  let fixes =
    if
      s.span.start + n <= String.length m.src.text && String.sub m.src.text s.span.start n = keyword
    then
      [
        Diagnostic.fix "make it a loop that runs: remove `comptime`"
          [ Diagnostic.replace { s.span with stop = s.span.start + n } "" ];
      ]
    else []
  in
  P.report prog
    (Diagnostic.error Codes.comptime_loop s.span
       "`comptime for` runs only over `T.fields`, in a derive"
       ~label:"not a derive's loop over its type's fields"
       ~notes:
         [
           "`comptime for field in T.fields { ... }` copies its body once per field of the type \
            that asks for a `derive P for T` (D0034)";
         ]
       ~fixes)

(* Reports each `comptime for` in [m] that is not a derive function's loop over `T.fields`,
   outside any other such loop: expansion copies only those. *)
let check_loops (prog : P.t) (m : P.module_) =
  let inspect ~derive_param =
    let rec on_stmts allowed (map : Ast_map.t) (stmts : stmt list) =
      List.iter
        (fun (s : stmt) ->
          match (s.stmt, derive_param) with
          | S_for { comptime = true; body; _ }, Some type_param
            when allowed && Option.is_some (fields_loop ~type_param s) ->
              ignore (Ast_map.body (walker false) body)
          | S_for { comptime = true; _ }, (Some _ | None) -> misplaced_loop prog m s
          | ( ( S_for _ | S_let _ | S_var _ | S_assign _ | S_jump _ | S_assert _ | S_forall _
              | S_expr _ | S_error ),
              (Some _ | None) ) ->
              ())
        stmts;
      Ast_map.stmts map stmts
    and walker allowed = { (Ast_map.respan Fun.id) with on_stmts = on_stmts allowed } in
    walker true
  in
  let members ~derive_param ms =
    List.iter (fun mem -> ignore (Ast_map.member (inspect ~derive_param) mem)) ms
  in
  List.iter
    (function
      | Top_stmt s ->
          ignore ((inspect ~derive_param:None).on_stmts (inspect ~derive_param:None) [ s ])
      | Top_item { item; _ } -> (
          match item with
          | I_fn f -> ignore (Ast_map.fn_def (inspect ~derive_param:None) f)
          | I_derive { target; members = ms; _ } -> members ~derive_param:(Some target.text) ms
          | I_protocol { members = ms; _ }
          | I_impl { members = ms; _ }
          | I_extend { members = ms; _ }
          | I_actor { members = ms; _ }
          | I_extern { functions = ms; _ } ->
              members ~derive_param:None ms
          | I_test { test_body; _ } -> ignore (Ast_map.body (inspect ~derive_param:None) test_body)
          | I_const { value; _ } ->
              Option.iter (fun v -> ignore (Ast_map.expr (inspect ~derive_param:None) v)) value
          | I_type _ | I_error -> ()))
    m.file.top

let expand (prog : P.t) derives =
  let deriving (protocol : Def.t) =
    List.find_opt
      (fun d ->
        match type_in d.in_module d.derived with Some p -> p.id = protocol.id | None -> false)
      derives
  in
  List.iter
    (fun d ->
      Option.iter
        (fun (p : Def.t) -> Hashtbl.replace prog.user_derives p.id ())
        (type_in d.in_module d.derived))
    derives;
  List.iter
    (fun (m : P.module_) ->
      List.iter
        (function
          | Top_item { item = I_type { type_name; type_body; derives = names; _ }; _ } ->
              let fields =
                match type_body with
                | Record fs -> Some (List.map (fun (f : record_field) -> f.field_name.text) fs)
                | Variants _ | Alias _ | Built_in -> None
              in
              List.iter
                (fun (n : name) ->
                  match (type_in m n, Hashtbl.find_opt m.types type_name.text) with
                  | Some protocol, Some target -> (
                      match deriving protocol with
                      | Some d ->
                          let impl = impl_for prog d ~protocol ~target ~fields ~asked_by:n.span in
                          d.in_module.file <-
                            { d.in_module.file with top = d.in_module.file.top @ [ Top_item impl ] }
                      | None -> ())
                  | Some _, None | None, _ -> ())
                names
          | Top_item _ | Top_stmt _ -> ())
        m.file.top)
    prog.order

(** Check newly loaded bodies. A user-defined derive can apply to types in any module, including one
    resolved earlier. *)
let run (prog : P.t) ~pending =
  List.iter (check_loops prog) pending;
  match derive_items prog with [] -> () | derives -> expand prog derives

(** A diagnostic in a derive copy, moved to the `derive(P)` that asked for the copy. *)
let relocate (prog : P.t) (d : Diagnostic.t) =
  match Hashtbl.find_opt prog.copies d.span.file with
  | None -> d
  | Some c ->
      let p = Source.position c.origin d.span.start in
      let field = match c.field with Some f -> Printf.sprintf " for field `%s`" f | None -> "" in
      let where =
        Printf.sprintf "at %s:%d:%d, in the derive's copy%s (D0034)" c.origin.path p.line p.column
          field
      in
      let back (span : Span.t) =
        if Hashtbl.mem prog.copies span.file then { span with file = c.origin.id } else span
      in
      {
        d with
        span = c.asked_by;
        span_label = Some (Printf.sprintf "the derive for `%s` fails" c.for_type);
        labels =
          List.map
            (fun (l : Diagnostic.label) -> { l with label_span = back l.label_span })
            d.labels;
        notes = where :: d.notes;
        fixes =
          List.map
            (fun (f : Diagnostic.fix) ->
              {
                f with
                edits =
                  List.map (fun (e : Diagnostic.edit) -> { e with span = back e.span }) f.edits;
              })
            d.fixes;
      }
