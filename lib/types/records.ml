(* Records are nominal (design: Data). A literal names its type, `Point { x: 1 }`; an update
   takes its base's type, `{ ..p, x: 1 }`; and `{ x: 1 }` takes the record type its place
   expects (D0004). A field read takes the field's type for the record's arguments. *)

open Mori_diag
open Mori_syntax
open Ast
module Def = Mori_resolve.Def

type field = Def.t * Ty.t

(** The declaration of the record type [t] is, with its fields for [t]'s arguments. *)
let rec fields_of (ctx : Ctx.t) t : (Decl.t * field list) option =
  match Ty.repr t with
  | Con (d, [ captures ]) when Known.is d (Ctx.known ctx).match_ ->
      (* A match's fields are its regex's captures (D0067). *)
      fields_of ctx captures
  | Con (d, args) -> (
      match Hashtbl.find_opt ctx.env.decls d.id with
      | Some decl -> Option.map (fun fs -> (decl, fs)) (Decl.fields decl args)
      | None -> None)
  | Tuple _ | Fn _ | Var _ | Param _ | Error -> None

(* The field that [name] names, which is recorded for queries. *)
let find (ctx : Ctx.t) (fields : field list) (name : name) =
  let found = List.find_opt (fun ((d : Def.t), _) -> d.name = name.text) fields in
  Option.iter
    (fun (d, _) -> Hashtbl.replace ctx.env.fields (name.span.file, name.span.start) d)
    found;
  found

let quote_names names = String.concat ", " (List.map (fun n -> "`" ^ n ^ "`") names)

(** Reports that type [owner] has no field named [field], with the closest field as a fix. *)
let unknown_field (ctx : Ctx.t) ~owner ?(notes = []) (fields : field list) (field : name) =
  let names = List.map (fun ((d : Def.t), _) -> d.name) fields in
  let suggestion = Mori_resolve.Suggest.closest field.text names in
  let label, fixes = Mori_resolve.Hints.did_you_mean field.span suggestion in
  let notes =
    match names with [] -> notes | _ :: _ -> notes @ [ "its fields are " ^ quote_names names ]
  in
  Ctx.report ctx
    (Diagnostic.error Codes.unknown_field field.span
       (Printf.sprintf "%s has no field `%s`" owner field.text)
       ?label ~fixes ~notes)

(* Checks each field a literal or update gives against the field's declared type. The
   resolver has already reported unknown fields of a literal that names its type. *)
let inits (ctx : Ctx.t) ~owner ~report_unknown (fields : field list) (inits : field_init list) =
  List.iter
    (fun (f : field_init) ->
      let expected =
        match find ctx fields f.field with
        | Some (_, t) -> t
        | None ->
            if report_unknown then unknown_field ctx ~owner fields f.field;
            Ty.Error
      in
      match f.value with
      | Some v -> Ctx.check ctx v expected
      | None -> Errors.expect ctx f.field.span ~expected ~found:(Ctx.name ctx f.field.span))
    inits

(* A literal gives every field once; an update may leave any out. *)
let complete (ctx : Ctx.t) ~owner ~(span : Span.t) (fields : field list) (given : field_init list) =
  let missing =
    List.filter_map
      (fun ((d : Def.t), _) ->
        if List.exists (fun (f : field_init) -> f.field.text = d.name) given then None
        else Some d.name)
      fields
  in
  match missing with
  | [] -> ()
  | _ :: _ ->
      let n = List.length missing in
      Ctx.report ctx
        (Diagnostic.error Codes.missing_fields span
           (Printf.sprintf "%s is missing %s %s" owner
              (if n = 1 then "field" else "fields")
              (quote_names missing))
           ~notes:
             [ "a record literal gives every field; `{ ..base, field: value }` copies the rest" ])

(* The record types this module declares whose fields are exactly [names], for a fix. *)
let types_with_fields (ctx : Ctx.t) names =
  let sorted = List.sort compare names in
  Hashtbl.fold
    (fun _ (d : Def.t) acc ->
      match d.kind with
      | Type { fields = Some fs; _ }
        when List.sort compare (List.map (fun (f : Def.t) -> f.name) fs) = sorted ->
          d :: acc
      | Type _ | Module _ | Protocol | Actor _ | Type_param | Constructor _ | Fn _ | Const | Sigil
      | Local _ | Field ->
          acc)
    ctx.m.types []

(* `{ x: 1 }` where nothing says which record type it builds. *)
let unknown_type (ctx : Ctx.t) (span : Span.t) (given : field_init list) =
  let fixes =
    match types_with_fields ctx (List.map (fun (f : field_init) -> f.field.text) given) with
    | [ d ] ->
        let at = Span.make ~file:span.file ~start:span.start ~stop:span.start in
        [
          Diagnostic.fix
            (Printf.sprintf "write `%s {`" d.name)
            [ Diagnostic.replace at (d.name ^ " ") ];
        ]
    | [] | _ :: _ :: _ -> []
  in
  Ctx.report ctx
    (Diagnostic.error Codes.record_type_unknown span "cannot tell which record type this builds"
       ~notes:
         [
           "`{ field: value }` builds the record type its place expects (D0004); elsewhere, name \
            the type: `Point { x: 1 }`";
         ]
       ~fixes)

let not_a_record (ctx : Ctx.t) (d : Def.t) span =
  Ctx.report ctx
    (Diagnostic.error Codes.mismatched_types span
       (Printf.sprintf "`%s` is not a record type" d.name)
       ~notes:[ "`Point { x: 1 }` builds a record; other values are not made with braces" ])

(** A record literal or update. [expected] is the type its place needs, when one is known. *)
let literal (ctx : Ctx.t) (e : expr) ~type_name ~base ~(given : field_init list) ~expected =
  match (type_name, base) with
  | Some (q : qualified), _ -> (
      Option.iter (fun b -> ignore (Ctx.infer ctx b)) base;
      match Env.def_at ctx.env q.name.span with
      | Some d -> (
          match Hashtbl.find_opt ctx.env.decls d.id with
          | Some decl -> (
              let args = List.map (fun _ -> Ctx.fresh ctx) decl.params in
              let t = Ty.Con (d, args) in
              (* The expected type fills in arguments the fields leave open, as in `Box { items: [] }`. *)
              Option.iter (fun x -> ignore (Unify.unify (Ctx.known ctx) t x)) expected;
              match Decl.fields decl args with
              | Some fields ->
                  let owner = "`" ^ d.name ^ "`" in
                  inits ctx ~owner ~report_unknown:false fields given;
                  complete ctx ~owner ~span:q.name.span fields given;
                  t
              | None ->
                  inits ctx ~owner:"" ~report_unknown:false [] given;
                  not_a_record ctx d q.span;
                  Ty.Error)
          | None ->
              inits ctx ~owner:"" ~report_unknown:false [] given;
              not_a_record ctx d q.span;
              Ty.Error)
      | None ->
          inits ctx ~owner:"" ~report_unknown:false [] given;
          Ty.Error)
  | None, Some b -> (
      let t = Ctx.infer ctx b in
      (match (Ty.repr t, expected) with
      | Var _, Some x -> Errors.expect ctx b.span ~expected:x ~found:t
      | (Var _ | Con _ | Tuple _ | Fn _ | Param _ | Error), (Some _ | None) -> ());
      match fields_of ctx t with
      | Some (_, fields) ->
          inits ctx ~owner:(Ctx.quoted ctx t) ~report_unknown:true fields given;
          t
      | None -> (
          inits ctx ~owner:"" ~report_unknown:false [] given;
          match Ty.repr t with
          | Var _ when not (Errors.is_literal t) -> Ty.Error
          | Error -> Ty.Error
          | Var _ | Con _ | Tuple _ | Fn _ | Param _ ->
              Ctx.report ctx
                (Diagnostic.error Codes.mismatched_types b.span
                   (Printf.sprintf "expected a record, found %s" (Ctx.quoted ctx t))
                   ~label:"the base of a record update"
                   ~notes:[ "`{ ..base, field: value }` copies a record with some fields changed" ]);
              Ty.Error))
  | None, None -> (
      match Option.bind expected (fun x -> Option.map (fun f -> (x, f)) (fields_of ctx x)) with
      | Some (t, (_, fields)) ->
          let owner = Ctx.quoted ctx t in
          inits ctx ~owner ~report_unknown:true fields given;
          complete ctx ~owner ~span:e.span fields given;
          t
      | None ->
          (match Option.map Ty.repr expected with
          | Some Error -> ()
          | Some (Con _ | Tuple _ | Fn _ | Var _ | Param _) | None -> unknown_type ctx e.span given);
          inits ctx ~owner:"" ~report_unknown:false [] given;
          Ty.Error)

(** The type of field [field] of a value of type [t]. *)
let read (ctx : Ctx.t) t (field : name) =
  match fields_of ctx t with
  | Some (_, fields) -> (
      match find ctx fields field with
      | Some (_, ft) -> ft
      | None ->
          let granted = List.map (fun ((d : Def.t), _) -> d.name) fields in
          if not (Granted.not_granted ctx t field ~granted) then
            unknown_field ctx ~owner:(Ctx.quoted ctx t) fields field;
          Ty.Error)
  | None -> (
      let k = Ctx.known ctx in
      match Ty.repr t with
      | Con (d, [ captures ]) when Known.is d k.match_ -> (
          match Ty.repr captures with
          | Param _ ->
              unknown_field ctx ~owner:(Ctx.quoted ctx t) [] field
                ~notes:
                  [
                    "this `Match` comes from whichever regex the caller passes, so its captures \
                     are not known here; read them where the regex literal is in view (D0067)";
                  ];
              Ty.Error
          | Var _ ->
              unknown_field ctx ~owner:(Ctx.quoted ctx t) [] field
                ~notes:
                  [
                    "which regex this `Match` comes from is not known here, so neither are its \
                     captures; read them where the regex literal is in view (D0067)";
                  ];
              Ty.Error
          | Con _ | Tuple _ | Fn _ | Error -> Ty.Error)
      (* An integer literal's type is known to be an integer, which has no fields. *)
      | Var _ when not (Errors.is_literal t) ->
          Errors.unknown_receiver ctx ~span:field.span ~what:(Printf.sprintf "`.%s`" field.text);
          Ty.Error
      | Error -> Ty.Error
      | Var _ | Con _ | Tuple _ | Fn _ | Param _ ->
          unknown_field ctx ~owner:(Ctx.quoted ctx t) [] field
            ~notes:[ "only records have fields; a method call takes parentheses: `x.name()`" ];
          Ty.Error)
