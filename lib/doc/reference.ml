(* What a module offers those who import it: its `pub` declarations with their doc comments, each
   under the type it belongs to.

   Declarations come from the source's syntax, so a signature reads as its author wrote it. What
   the names in one mean comes from the resolver, so each can lead to its own entry. *)

open Mori_diag
open Mori_syntax
open Mori_resolve
open Ast

type kind =
  | Type
  | Protocol
  | Actor
  | Function
  | Method  (** a function that takes [self] *)
  | Message  (** what an actor handles, [on name()] *)
  | Constant
  | Sigil
  | Implementation

type target = { module_path : string;  (** as an import writes it *) name : string }
(** A type, protocol or actor that a signature names. *)

type role = Plain | Keyword | Type_name | Declared  (** the name being declared *)
type part = { text : string; role : role; target : target option }

type entry = {
  kind : kind;
  name : string;  (** as a program writes it: [Money.parse], [~u]; [impl Show for Money] *)
  labels : string;  (** a function's, as D0007 writes them: [(_:with:)]; [""] for the rest *)
  anchor : string;  (** unique in its module, without spaces *)
  signature : part list;  (** the parts' text, one after another, is the declaration *)
  docs : string;  (** Markdown, with its examples (D0040); [""] when it has none *)
  variants : string list;  (** a type's constructors, unless it is opaque *)
  extends : string option;  (** the type an [extend] block adds a method to: [List[String]] *)
  provided : bool;  (** a protocol's function with a body, which an [impl] may leave out *)
  members : entry list;
}

type module_ = {
  path : string;  (** as an import writes it, such as [lib/shapes] *)
  docs : string;
  entries : entry list;  (** in the source's order *)
}

(** {1 Signatures} *)

type source = {
  src : Source.t;
  tokens : Token.t list;
  uses : (int * int, Span.t * Program.binding) Hashtbl.t;
}

let target_of (d : Def.t) =
  match d.kind with
  | Type _ | Protocol | Actor _ -> Some { module_path = Def.module_name d; name = d.name }
  | Module _ | Type_param | Constructor _ | Fn _ | Const | Sigil | Local _ | Field -> None

(* What the name at [span] means, if it is one that can have an entry. *)
let target s (span : Span.t) =
  match Hashtbl.find_opt s.uses (s.src.id, span.start) with
  | Some (_, One d) | Some (_, Overloads (d :: _)) -> target_of d
  | Some (_, Overloads []) | None -> None

(* [text] without up to [indent] spaces at the start of each line after the first: a member's
   declaration starts further in than the text of it that is shown. *)
let dedent indent text =
  let strip line =
    let rec spaces i =
      if i < indent && i < String.length line && line.[i] = ' ' then spaces (i + 1) else i
    in
    let n = spaces 0 in
    String.sub line n (String.length line - n)
  in
  match String.split_on_char '\n' text with
  | [] -> ""
  | first :: rest -> String.concat "\n" (first :: List.map strip rest)

(* How far in the line that holds [offset] starts. *)
let indent_at (src : Source.t) offset =
  let line = (Source.position src offset).line in
  let start = (Lazy.force src.line_starts).(line - 1) in
  let rec spaces i = if i < offset && src.text.[i] = ' ' then spaces (i + 1) else i - start in
  spaces start

(* The text from [start] to [stop] in parts. [declared] is where the declared name is. *)
let parts s ~declared (start, stop) =
  let slice a b = String.sub s.src.text a (b - a) in
  let indent = indent_at s.src start in
  let plain a b =
    if a >= b then [] else [ { text = dedent indent (slice a b); role = Plain; target = None } ]
  in
  let part (t : Token.t) =
    let text = slice t.span.start t.span.stop in
    if List.exists (fun (d : Span.t) -> d.start = t.span.start) declared then
      { text; role = Declared; target = None }
    else
      match t.kind with
      | Keyword _ -> { text; role = Keyword; target = None }
      | Upper _ -> { text; role = Type_name; target = target s t.span }
      | _ -> { text; role = Plain; target = None }
  in
  let rec go at = function
    | (t : Token.t) :: rest when t.span.start < stop && t.span.stop > t.span.start ->
        plain at t.span.start @ (part t :: go t.span.stop rest)
    | _ -> plain at stop
  in
  go start (List.filter (fun (t : Token.t) -> t.span.start >= start) s.tokens)

let joined ranges =
  List.concat
    (List.mapi
       (fun i ps -> if i = 0 then ps else { text = " "; role = Plain; target = None } :: ps)
       ranges)

let trimmed_stop s start stop =
  start + String.length (String.trim (String.sub s.src.text start (stop - start)))

(* Where a declaration starts once `pub` is left out: everything shown is public. *)
let start_of s (span : Span.t) (pub : Span.t option) =
  match pub with
  | None -> span.start
  | Some pub -> (
      match List.find_opt (fun (t : Token.t) -> t.span.start >= pub.stop) s.tokens with
      | Some t -> t.span.start
      | None -> span.start)

let first_token s ~start ~stop kind =
  List.find_opt
    (fun (t : Token.t) -> t.kind = kind && t.span.start >= start && t.span.start < stop)
    s.tokens

let signature s ~declared (span : Span.t) pub ~stop =
  let start = start_of s span pub in
  parts s ~declared (start, trimmed_stop s start stop)

(* An opaque type's representation is its module's own business. *)
let type_signature s (span : Span.t) pub (t : type_def) =
  let declared = [ t.type_name.span ] in
  let start = start_of s span pub in
  let assign = first_token s ~start ~stop:span.stop (Punct Assign) in
  match assign with
  | Some eq when t.opaque ->
      let before = parts s ~declared (start, trimmed_stop s start eq.span.start) in
      let derives =
        if t.derives = [] then None
        else first_token s ~start:eq.span.stop ~stop:span.stop (Keyword Derive)
      in
      joined
        (before
        ::
        (match derives with
        | Some d -> [ parts s ~declared (d.span.start, span.stop) ]
        | None -> []))
  | Some _ | None -> parts s ~declared (start, span.stop)

let before_body (span : Span.t) (body : body option) =
  match body with Some b -> b.span.start | None -> span.stop

let before_brace s (span : Span.t) =
  match first_token s ~start:span.start ~stop:span.stop (Punct Lbrace) with
  | Some t -> t.span.start
  | None -> span.stop

(** {1 Entries} *)

let text s (span : Span.t) = String.sub s.src.text span.start (Span.length span)

(* An entry's anchor is its name, until [settle] sees the others. *)
let entry ?(labels = "") ?(variants = []) ?extends ?(provided = false) ?(members = []) kind name
    signature docs =
  {
    kind;
    name;
    labels;
    anchor = String.map (fun c -> if c = ' ' || c = '\n' then '-' else c) name;
    signature;
    docs = Mori_query.Declaration.docs_text docs;
    variants;
    extends;
    provided;
    members;
  }

let labels params =
  let label = function Some l -> l ^ ":" | None -> "_:" in
  "(" ^ String.concat "" (List.map label (Def.param_labels params)) ^ ")"

let takes_self (f : fn_def) =
  match f.params with
  | { param = Self_param _; _ } :: _ -> true
  | { param = Param _; _ } :: _ | [] -> false

(* [owner] is the type, protocol or actor whose member it is, if its own name does not say. *)
let of_fn s ?owner ?extends ?provided (span : Span.t) pub docs (f : fn_def) =
  let named kind name (declared : name) =
    entry ~labels:(labels f.params) ?extends ?provided kind name
      (signature s ~declared:[ declared.span ] span pub ~stop:(before_body span f.fn_body))
      docs
  in
  let kind = if takes_self f then Method else Function in
  match f.fn_name with
  | Fn_plain name ->
      let full = match owner with Some o -> o ^ "." ^ name.text | None -> name.text in
      named kind full name
  | Fn_in_type { type_name; name } -> named kind (type_name.text ^ "." ^ name.text) name
  | Fn_sigil name -> named Sigil ("~" ^ name.text) name

let of_type s (span : Span.t) pub docs (t : type_def) =
  let variants =
    match t.type_body with
    | Variants vs when not t.opaque -> List.map (fun (v : variant) -> v.variant_name.text) vs
    | Variants _ | Record _ | Alias _ | Built_in -> []
  in
  entry ~variants Type t.type_name.text (type_signature s span pub t) docs

let of_handler s ~owner (m : member) (h : handler) =
  entry ~labels:(labels h.params) Message
    (owner ^ "." ^ h.handler_name.text)
    (signature s ~declared:[ h.handler_name.span ] m.span None ~stop:(before_body m.span h.body))
    m.docs

let protocol_member s ~owner (m : member) =
  match m.member with
  | M_fn f -> Some (of_fn s ~owner ~provided:(Option.is_some f.fn_body) m.span None m.docs f)
  | M_handler h -> Some (of_handler s ~owner m h)
  | M_state _ | M_type _ | M_error -> None

(* An actor's functions and fields are its own: others only send to it. *)
let actor_member s ~owner (m : member) =
  match m.member with
  | M_handler h -> Some (of_handler s ~owner m h)
  | M_fn _ | M_state _ | M_type _ | M_error -> None

(* The name a written type starts with: `List` of `List[Int]`. *)
let head s (t : type_expr) =
  let rec stop i text =
    if i < String.length text && Chars.is_ident_char text.[i] then stop (i + 1) text else i
  in
  let whole = text s t.span in
  String.sub whole 0 (stop 0 whole)

(* Where an entry goes: by itself, or under the type of the module that has the name. *)
type placed = { under : string option; entry : entry }

let alone entry = { under = None; entry }

(* A program's entry point is for running it, not for importing it. *)
let is_main (f : fn_def) =
  match f.fn_name with
  | Fn_plain { text = "main"; _ } -> true
  | Fn_plain _ | Fn_in_type _ | Fn_sigil _ -> false

let of_item s ~private_ (i : item) =
  let public = Option.is_some i.pub in
  let hidden name = List.mem name private_ in
  match i.item with
  | I_fn f when public && not (is_main f) -> (
      let e = of_fn s i.span i.pub i.docs f in
      match f.fn_name with
      | Fn_in_type { type_name; _ } when hidden type_name.text -> []
      | Fn_in_type { type_name; _ } -> [ { under = Some type_name.text; entry = e } ]
      | Fn_plain _ | Fn_sigil _ -> [ alone e ])
  | I_type t when public -> [ alone (of_type s i.span i.pub i.docs t) ]
  | I_protocol { protocol_name = name; members; _ } when public ->
      let members = List.filter_map (protocol_member s ~owner:name.text) members in
      let signature =
        signature s ~declared:[ name.span ] i.span i.pub ~stop:(before_brace s i.span)
      in
      [ alone (entry ~members Protocol name.text signature i.docs) ]
  | I_actor { actor_name = name; members; _ } when public ->
      let members = List.filter_map (actor_member s ~owner:name.text) members in
      let signature =
        signature s ~declared:[ name.span ] i.span i.pub ~stop:(before_brace s i.span)
      in
      [ alone (entry ~members Actor name.text signature i.docs) ]
  | I_const { const_owner; const_name; annot; _ } when public -> (
      let stop = match annot with Some t -> t.span.stop | None -> i.span.stop in
      let signature = signature s ~declared:[ const_name.span ] i.span i.pub ~stop in
      match const_owner with
      | Some owner when hidden owner.text -> []
      | Some owner ->
          let e = entry Constant (owner.text ^ "." ^ const_name.text) signature i.docs in
          [ { under = Some owner.text; entry = e } ]
      | None -> [ alone (entry Constant const_name.text signature i.docs) ])
  | I_extend { extended; members } when not (hidden (head s extended)) ->
      let owner = head s extended in
      let extends = text s extended.span in
      List.filter_map
        (fun (m : member) ->
          match (m.member, m.pub) with
          | M_fn f, Some _ ->
              let e = of_fn s ~owner ~extends m.span m.pub m.docs f in
              Some { under = Some owner; entry = e }
          | (M_fn _ | M_handler _ | M_state _ | M_type _ | M_error), _ -> None)
        members
  | I_impl { protocol; target; _ } when not (hidden (head s protocol) || hidden (head s target)) ->
      let name = Printf.sprintf "impl %s for %s" (text s protocol.span) (text s target.span) in
      let e =
        entry Implementation name
          (signature s ~declared:[] i.span i.pub ~stop:(before_brace s i.span))
          i.docs
      in
      [ { under = Some (head s target); entry = e } ]
  | I_extern { functions; _ } ->
      List.filter_map
        (fun (m : member) ->
          match (m.member, m.pub) with
          | M_fn f, Some _ -> Some (alone (of_fn s m.span m.pub m.docs f))
          | M_type t, Some _ -> Some (alone (of_type s m.span m.pub m.docs t))
          | (M_fn _ | M_handler _ | M_state _ | M_type _ | M_error), _ -> None)
        functions
  | I_fn _ | I_type _ | I_protocol _ | I_actor _ | I_const _ | I_extend _ | I_impl _ | I_derive _
  | I_test _ | I_error ->
      []

(* The types, protocols and actors that only the module itself can name. *)
let private_names items =
  let name (i : item) =
    match i.item with
    | I_type t -> [ (t.type_name.text, i.pub) ]
    | I_protocol { protocol_name = n; _ } | I_actor { actor_name = n; _ } -> [ (n.text, i.pub) ]
    | I_extern { functions; _ } ->
        List.filter_map
          (fun (m : member) ->
            match m.member with
            | M_type t -> Some (t.type_name.text, m.pub)
            | M_fn _ | M_handler _ | M_state _ | M_error -> None)
          functions
    | I_fn _ | I_impl _ | I_derive _ | I_extend _ | I_test _ | I_const _ | I_error -> []
  in
  List.concat_map name items
  |> List.filter_map (fun (name, pub) -> if Option.is_none pub then Some name else None)

let can_have_members e =
  match e.kind with
  | Type | Protocol | Actor -> true
  | Function | Method | Message | Constant | Sigil | Implementation -> false

(* Puts each entry under the type it belongs to, if this module declares that. *)
let nested placed =
  let owners =
    List.filter_map (fun p -> if can_have_members p.entry then Some p.entry.name else None) placed
  in
  let is_under name p = p.under = Some name in
  let top p = match p.under with Some name -> not (List.mem name owners) | None -> true in
  List.filter top placed
  |> List.map (fun p ->
      if can_have_members p.entry then
        let theirs = List.map (fun q -> q.entry) (List.filter (is_under p.entry.name) placed) in
        { p.entry with members = p.entry.members @ theirs }
      else p.entry)

(* Gives each entry an anchor of its own. An overload after the first has its labels in it, so
   adding another rarely moves a link; what is still taken is numbered. *)
let settle entries =
  let taken = Hashtbl.create 64 in
  let is_free anchor = not (Hashtbl.mem taken anchor) in
  let rec numbered anchor n =
    let candidate = Printf.sprintf "%s-%d" anchor n in
    if is_free candidate then candidate else numbered anchor (n + 1)
  in
  let choose e =
    let labelled = e.anchor ^ e.labels in
    if is_free e.anchor then e.anchor
    else if is_free labelled then labelled
    else numbered labelled 2
  in
  let rec go e =
    let anchor = choose e in
    Hashtbl.replace taken anchor ();
    { e with anchor; members = List.map go e.members }
  in
  List.map go entries

(** {1 Modules} *)

(** What the module [m] offers, given what its program's names mean. *)
let of_module (program : Program.t) (m : Program.module_) =
  (* Parsed again: the command's copy of the standard library leaves out the syntax of its built-in
     functions (Checker.restore), and a derive's copies are not the author's. *)
  let parsed = Parser.parse m.src in
  let s = { src = m.src; tokens = parsed.tokens; uses = program.uses } in
  let items =
    List.filter_map (function Top_item i -> Some i | Top_stmt _ -> None) parsed.file.top
  in
  let private_ = private_names items in
  {
    path = Def.written_path m.path;
    docs = Mori_query.Declaration.docs_text parsed.file.module_docs;
    entries = settle (nested (List.concat_map (of_item s ~private_) items));
  }

(** The modules that [programs] are made of and [wanted] picks, once each and by path. A module that
    offers nothing is left out, but for its impls: they alone are no reason to import it. *)
let of_programs ~wanted (programs : Resolver.result list) =
  let known = Hashtbl.create 16 in
  let offers m = List.exists (fun e -> e.kind <> Implementation) m.entries in
  List.iter
    (fun (r : Resolver.result) ->
      List.iter
        (fun (m : Program.module_) ->
          if wanted m && not (Hashtbl.mem known m.path) then
            Hashtbl.replace known m.path (of_module r.program m))
        r.program.order)
    programs;
  Hashtbl.fold (fun _ m acc -> if offers m then m :: acc else acc) known []
  |> List.sort (fun a b -> String.compare a.path b.path)
