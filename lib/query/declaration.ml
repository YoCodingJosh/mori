(* The text that declares a name, and its doc comments, for showing where the name is used.

   They come from parsing the source again rather than from the checked program, because the
   command's copy of the standard library leaves out the syntax of its built-in functions
   (Checker.restore). *)

open Mori_diag
open Mori_syntax
open Ast

type t = {
  name : Span.t;  (** the name declared *)
  text : string;  (** its declaration, without a function's body or an actor's members *)
  docs : string;  (** its doc comments' text, which is Markdown; [""] when it has none *)
  params : (int * int) list;
      (** where in [text] each parameter is, but [self]: what a call's arguments fill *)
  labels : Span.t option list;
      (** what gives each of those its label at a call (D0007), if it has one: the label written, or
          else the parameter's name *)
}

let slice (src : Source.t) start stop = String.trim (String.sub src.text start (stop - start))

(* A doc comment's text starts with the space after [///]. *)
let docs_text (docs : Token.comment list) =
  let line (c : Token.comment) =
    if String.starts_with ~prefix:" " c.text then String.sub c.text 1 (String.length c.text - 1)
    else c.text
  in
  String.concat "\n" (List.map line docs)

let fn_name (f : fn_def) =
  match f.fn_name with Fn_plain name | Fn_in_type { name; _ } | Fn_sigil name -> name

(* What an item with braces says before them. No brace can come sooner: only its name, its
   parameters and their types do. *)
let before_brace (src : Source.t) (span : Span.t) =
  match String.index_from_opt src.text span.start '{' with
  | Some brace when brace < span.stop -> slice src span.start brace
  | Some _ | None -> slice src span.start span.stop

let whole src (span : Span.t) = slice src span.start span.stop

(* Where each of [spans] is in the text of a declaration that starts at [start]. *)
let within start spans = List.map (fun (s : Span.t) -> (s.start - start, s.stop - start)) spans

let param_spans params =
  List.filter_map
    (fun (p : param) -> match p.param with Self_param _ -> None | Param _ -> Some p.span)
    params

(* As Def.param_labels has it, and with [spawned], Collect.header_labels: every argument to
   [spawn] has a label. *)
let label_spans ~spawned params =
  List.filter_map
    (fun (p : param) ->
      match p.param with Self_param _ -> None | Param { label; name; _ } -> Some (label, name))
    params
  |> List.mapi (fun i (label, (name : name)) ->
      match label with
      | Some (Label l) -> Some l.span
      | Some (No_label _) -> None
      | None -> if i = 0 && not spawned then None else Some name.span)

let of_fn ?(spawned = false) name text docs (span : Span.t) params =
  {
    name;
    text;
    docs;
    params = within span.start (param_spans params);
    labels = label_spans ~spawned params;
  }

(* Up to a body, if there is one. *)
let before src (span : Span.t) (body : body option) =
  slice src span.start (match body with Some b -> b.span.start | None -> span.stop)

let in_type src (t : type_def) =
  match t.type_body with
  | Variants variants ->
      (* From its name, since the first [|] is part of its span. *)
      let variant (v : variant) =
        let name = v.variant_name.span in
        {
          name;
          text = slice src name.start v.span.stop;
          docs = "";
          params = within name.start (List.map (fun (f : variant_field) -> f.span) v.fields);
          (* Building one never writes the first field's label. *)
          labels =
            List.mapi
              (fun i (f : variant_field) ->
                if i = 0 then None else Option.map (fun (l : name) -> l.span) f.field_label)
              v.fields;
        }
      in
      List.map variant variants
  | Record fields ->
      let field (f : record_field) =
        { name = f.field_name.span; text = whole src f.span; docs = ""; params = []; labels = [] }
      in
      List.map field fields
  | Alias _ | Built_in -> []

let of_type src span docs (t : type_def) =
  {
    name = t.type_name.span;
    text = whole src span;
    docs = docs_text docs;
    params = [];
    labels = [];
  }
  :: in_type src t

let of_member src (m : member) =
  let docs = docs_text m.docs in
  match m.member with
  | M_fn f -> [ of_fn (fn_name f).span (before src m.span f.fn_body) docs m.span f.params ]
  | M_handler h -> [ of_fn h.handler_name.span (before src m.span h.body) docs m.span h.params ]
  | M_state { state_name; annot; _ } ->
      [
        {
          name = state_name.span;
          text = slice src m.span.start annot.span.stop;
          docs;
          params = [];
          labels = [];
        };
      ]
  | M_type t -> of_type src m.span m.docs t
  | M_error -> []

let of_item src (i : item) =
  let docs = docs_text i.docs in
  let members = List.concat_map (of_member src) in
  match i.item with
  | I_fn f -> [ of_fn (fn_name f).span (before src i.span f.fn_body) docs i.span f.params ]
  | I_type t -> of_type src i.span i.docs t
  | I_protocol { protocol_name; members = ms; _ } ->
      { name = protocol_name.span; text = before_brace src i.span; docs; params = []; labels = [] }
      :: members ms
  | I_actor { actor_name; header; members = ms; _ } ->
      of_fn ~spawned:true actor_name.span (before_brace src i.span) docs i.span
        (Option.value header ~default:[])
      :: members ms
  | I_const { const_name; annot; value; _ } ->
      let stop =
        match (annot, value) with
        | Some t, (Some _ | None) -> t.span.stop
        | None, Some _ | None, None -> i.span.stop
      in
      [
        {
          name = const_name.span;
          text = slice src i.span.start stop;
          docs;
          params = [];
          labels = [];
        };
      ]
  | I_impl { members = ms; _ } | I_derive { members = ms; _ } | I_extend { members = ms; _ } ->
      members ms
  | I_extern { functions; _ } -> members functions
  | I_test _ | I_error -> []

(** Every declaration in [file], whose source is [src], but its local bindings. *)
let of_file src (file : file) =
  List.concat_map (function Top_item i -> of_item src i | Top_stmt _ -> []) file.top

(** [of_file] for a source not parsed yet. *)
let all (src : Source.t) = of_file src (Parser.parse src).file

(** [all], but parsing each source once, for a question about many names. *)
let remembering () =
  let known = Hashtbl.create 4 in
  fun (src : Source.t) ->
    match Hashtbl.find_opt known src.id with
    | Some declarations -> declarations
    | None ->
        let declarations = all src in
        Hashtbl.replace known src.id declarations;
        declarations
