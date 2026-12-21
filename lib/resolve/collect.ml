(* The first pass over a module: a definition for each item, in the module's own tables,
   before any body is resolved, so items can refer to each other in any order (D0012).
   Types, protocols and actors share the type namespace; functions, constructors and
   constants the value namespace, where functions may share a name if their labels
   differ (D0007, D0061); `fn T.name` and `const T.name` go in `T`'s namespace (D0013,
   D0070). *)

open Mori_diag
open Mori_syntax
open Ast
module P = Program

let duplicate prog (first : Def.t) (again : Def.t) =
  match again.site with
  | None -> ()
  | Some span ->
      let what = if Def.signature first <> first.name then Def.signature first else first.name in
      P.report prog
        (Diagnostic.error Codes.duplicate_definition span
           (Printf.sprintf "`%s` is defined twice" what)
           ~labels:
             (Option.to_list
                (Option.map (fun s -> Diagnostic.label s "first defined here") first.site))
           ~notes:
             [
               (match (first.site, again.kind) with
               | None, _ ->
                   "a C struct has a `ptr()` method of its own, which copies it for C (D0118); \
                    give this one another name"
               | Some _, Constructor _ ->
                   "two types in one module cannot share a constructor name (D0014); give one of \
                    them another name"
               | ( Some _,
                   ( Module _ | Type _ | Protocol | Actor _ | Type_param | Fn _ | Const | Sigil
                   | Local _ | Field ) ) ->
                   "give one of them another name");
             ])

let add_type prog (m : P.module_) (d : Def.t) =
  P.defined prog d;
  match Hashtbl.find_opt m.types d.name with
  | Some first -> duplicate prog first d
  | None -> Hashtbl.replace m.types d.name d

(* Adds [d] to a value table, where functions may share a name if their labels differ. *)
let add_to prog table (d : Def.t) =
  P.defined prog d;
  let existing = P.values_of table d.name in
  let clash (other : Def.t) =
    match (other.kind, d.kind) with
    | Fn a, Fn b -> a.labels = b.labels
    | ( ( Module _ | Type _ | Protocol | Actor _ | Type_param | Constructor _ | Fn _ | Const | Sigil
        | Local _ | Field ),
        _ ) ->
        true
  in
  match List.find_opt clash existing with
  | Some first -> duplicate prog first d
  | None -> Hashtbl.replace table d.name (existing @ [ d ])

let is_pub (item : item) = Option.is_some item.pub

let fn_kind ?(extern = false) (f : fn_def) ~owner : Def.kind =
  let method_ =
    List.exists
      (fun (p : param) -> match p.param with Self_param _ -> true | Param _ -> false)
      f.params
  in
  Fn
    {
      labels = Def.param_labels f.params;
      owner;
      method_;
      generic = f.type_params <> [];
      comptime = f.comptime;
      extern;
    }

(* A variant's fields at construction follow D0007: the first is unlabeled, and each later
   one takes its label, if it has one. *)
let constructor_labels (fields : variant_field list) =
  List.mapi
    (fun i (f : variant_field) ->
      if i = 0 then None else Option.map (fun (l : name) -> l.text) f.field_label)
    fields

(* Every argument to [spawn] is labeled (D0041): a header parameter's label is its declared
   one, or else its name. *)
let header_labels (params : param list) =
  List.filter_map
    (fun (p : param) ->
      match p.param with
      | Self_param _ -> None
      | Param { label = Some (Label l); _ } -> Some (Some l.text)
      | Param { label = Some (No_label _); _ } -> Some None
      | Param { label = None; name; _ } -> Some (Some name.text))
    params

type pending = { owner : name; member : Def.t }
(** A [fn T.name] or [const T.name], placed once every type in the module is known. *)

(* An [extend T] block's methods, which [Program.module_] keeps for the files that see them
   (D0038). [T] is checked when the walk resolves the block. *)
let extension prog (m : P.module_) (extended : type_expr) (members : member list) =
  match extended.ty with
  | T_named { name; _ } ->
      let written =
        String.concat ""
          (String.split_on_char ' '
             (String.sub m.src.text extended.span.start (extended.span.stop - extended.span.start)))
      in
      List.iter
        (fun (member : member) ->
          match member.member with
          | M_fn ({ fn_name = Fn_plain n; _ } as f) -> (
              let d =
                P.def prog m ~pub:(Option.is_some member.pub) ~site:n.span n.text
                  (fn_kind f ~owner:(Some name.name.text))
              in
              P.defined prog d;
              Hashtbl.replace prog.extended d.id written;
              let same (e : Def.t) =
                match (e.kind, d.kind) with
                | Fn a, Fn b ->
                    e.name = d.name && a.owner = b.owner && a.labels = b.labels
                    && Hashtbl.find_opt prog.extended e.id = Some written
                | ( ( Module _ | Type _ | Protocol | Actor _ | Type_param | Constructor _ | Fn _
                    | Const | Sigil | Local _ | Field ),
                    _ ) ->
                    false
              in
              match List.find_opt same m.extensions with
              | Some first -> duplicate prog first d
              | None -> m.extensions <- m.extensions @ [ d ])
          | M_fn { fn_name = Fn_in_type _ | Fn_sigil _; _ }
          | M_handler _ | M_state _ | M_type _ | M_error ->
              ())
        members
  | T_option _ | T_unit | T_tuple _ | T_function _ | T_error -> ()

let item prog (m : P.module_) (i : item) : pending list =
  let pub = is_pub i in
  let def = P.def prog m ~pub in
  match i.item with
  | I_fn ({ fn_name = Fn_plain n; _ } as f) ->
      add_to prog m.values (def ~site:n.span n.text (fn_kind f ~owner:None));
      []
  | I_fn ({ fn_name = Fn_in_type { type_name; name }; _ } as f) ->
      let member = def ~site:name.span name.text (fn_kind f ~owner:(Some type_name.text)) in
      [ { owner = type_name; member } ]
  | I_fn { fn_name = Fn_sigil n; _ } ->
      let d = def ~site:n.span n.text Sigil in
      P.defined prog d;
      (match Hashtbl.find_opt m.sigils n.text with
      | Some first -> duplicate prog first d
      | None -> Hashtbl.replace m.sigils n.text d);
      []
  | I_type { opaque; type_name; type_body; c_struct; _ } ->
      let fields =
        match type_body with
        | Record fields ->
            Some
              (List.map
                 (fun (f : record_field) -> def ~site:f.field_name.span f.field_name.text Field)
                 fields)
        | Variants _ | Alias _ | Built_in -> None
      in
      Option.iter (List.iter (P.defined prog)) fields;
      let built_in =
        match type_body with Built_in -> true | Variants _ | Record _ | Alias _ -> false
      in
      add_type prog m
        (def ~site:type_name.span type_name.text (Type { fields; opaque; built_in; c_struct }));
      (match type_body with
      | Variants variants ->
          List.iter
            (fun (v : variant) ->
              add_to prog m.values
                (def ~site:v.variant_name.span v.variant_name.text
                   (Constructor
                      {
                        type_name = type_name.text;
                        labels = constructor_labels v.fields;
                        opaque = false;
                      })))
            variants
      | Alias _ when opaque ->
          (* An opaque type's one constructor shares its name (D0023). *)
          add_to prog m.values
            (def ~site:type_name.span type_name.text
               (Constructor { type_name = type_name.text; labels = [ None ]; opaque = true }))
      | Alias _ | Record _ | Built_in -> ());
      if c_struct then
        (* [s.ptr()] (D0118): Core makes it C. It has no site, which names the type. *)
        [
          {
            owner = type_name;
            member =
              def "ptr"
                (Fn
                   {
                     labels = [];
                     owner = Some type_name.text;
                     method_ = true;
                     generic = false;
                     comptime = false;
                     extern = false;
                   });
          };
        ]
      else []
  | I_protocol { protocol_name; _ } ->
      add_type prog m (def ~site:protocol_name.span protocol_name.text Protocol);
      []
  | I_actor { actor_name; header; _ } ->
      add_type prog m
        (def ~site:actor_name.span actor_name.text
           (Actor { header = Option.map header_labels header }));
      []
  | I_const { const_owner = None; const_name; _ } ->
      add_to prog m.values (def ~site:const_name.span const_name.text Const);
      []
  | I_const { const_owner = Some owner; const_name; _ } ->
      [ { owner; member = def ~site:const_name.span const_name.text Const } ]
  | I_extern { functions; _ } ->
      (* `pub extern "C"` makes each of the block's functions public (D0109); the parser refuses
         `pub` on one of them. *)
      List.iter
        (fun (member : member) ->
          match member.member with
          | M_fn ({ fn_name = Fn_plain n; _ } as f) ->
              add_to prog m.values (def ~site:n.span n.text (fn_kind f ~owner:None ~extern:true))
          (* The loader hoisted the block's C structs to types of their own (Load). *)
          | M_fn { fn_name = Fn_in_type _ | Fn_sigil _; _ }
          | M_handler _ | M_state _ | M_type _ | M_error ->
              ())
        functions;
      []
  | I_extend { extended; members } ->
      extension prog m extended members;
      []
  | I_impl _ | I_derive _ | I_test _ | I_error -> []

(** Builds [m]'s tables. A [fn T.name] or [const T.name] for one of [m]'s own types goes in that
    type's namespace; the walk reports the others, once it can tell an unknown type from another
    module's. *)
let module_ prog (m : P.module_) =
  let pending =
    List.concat_map (function Top_item i -> item prog m i | Top_stmt _ -> []) m.file.top
  in
  (* What the compiler makes, as a C struct's [ptr], goes first, so the code's own clashing
     definition is the one reported, wherever it is. *)
  let made { member; _ } = Option.is_none member.site in
  let pending = List.filter made pending @ List.filter (fun p -> not (made p)) pending in
  List.iter
    (fun { owner; member } ->
      match Hashtbl.find_opt m.types owner.text with
      | Some t -> add_to prog (P.namespace prog t) member
      | None -> ())
    pending
