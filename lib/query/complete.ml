(* What could be written at a place in a file.

   A half-typed name rarely parses as what it will become, so this checks the text again with a
   stand-in for the name: a whole one, that nothing declares. `xs.` alone is a syntax error, but
   `xs.stand_in` is a field, whose target has a type; and the resolver records what was in scope
   where a name meant nothing (D0145). *)

open Mori_diag
open Mori_syntax
open Mori_resolve
open Mori_types
module Pipeline = Mori_interp.Pipeline

type kind =
  | Variable
  | Function
  | Method
  | Field
  | Constructor
  | Constant
  | Type
  | Record
  | Protocol
  | Actor
  | Module
  | Label
  | Keyword
  | Folder

type item = {
  text : string;  (** what to write in place of the name *)
  kind : kind;
  detail : string;  (** its type or declaration, on one line *)
  docs : string;  (** Markdown, or [""] *)
  rank : int;  (** lower comes first *)
  calls : bool;
      (** whether `()` after it makes the only call there is: a method of the value before the dot,
          with no parameters and no overloads *)
}

type t = { replace : Span.t;  (** the name being written, up to the cursor *) items : item list }

(** {1 Items} *)

let kind_of (d : Def.t) =
  match d.kind with
  | Module _ -> Module
  | Type { fields = Some _; _ } -> Record
  | Type _ | Type_param -> Type
  | Protocol -> Protocol
  | Actor _ -> Actor
  | Constructor _ -> Constructor
  | Fn { method_ = true; _ } -> Method
  | Fn { method_ = false; _ } | Sigil -> Function
  | Const -> Constant
  | Local _ -> Variable
  | Field -> Field

let is_type i =
  match i.kind with
  | Type | Record | Protocol | Actor -> true
  | Variable | Function | Method | Field | Constructor | Constant | Module | Label | Keyword
  | Folder ->
      false

let one_line text =
  String.split_on_char '\n' text |> List.map String.trim
  |> List.filter (( <> ) "")
  |> String.concat " "

let show (c : Pipeline.checked) t = Ty_print.to_string ~here:c.resolved.main.path t

(* The type of a local binding; an implicit [it] keeps its own, by its block (D0026). *)
let local_type (c : Pipeline.checked) (d : Def.t) =
  Option.bind c.typed (fun { env; _ } ->
      match (Hashtbl.find_opt env.values d.id, d.site) with
      | Some s, _ -> Some (Ty_print.scheme ~here:c.resolved.main.path s)
      | None, Some site when d.name = "it" ->
          Option.bind
            (Hashtbl.find_opt env.its (site.file, site.start))
            (fun (s : Env.it_slot) -> Option.map (show c) s.it_type)
      | None, (Some _ | None) -> None)

(* One item for each name: overloads share it, since only the arguments choose among them. *)
let gather items =
  let first = Hashtbl.create 64 and count = Hashtbl.create 64 in
  List.iter
    (fun i ->
      let f = Option.value (Hashtbl.find_opt first i.text) ~default:i in
      Hashtbl.replace first i.text f;
      (* A type and its constructor of one name are no overloads. *)
      if i.kind = f.kind then
        Hashtbl.replace count i.text (1 + Option.value (Hashtbl.find_opt count i.text) ~default:0))
    items;
  List.filter_map
    (fun i ->
      if Hashtbl.find first i.text != i then None
      else
        match Hashtbl.find count i.text with
        | 1 -> Some i
        | n ->
            let detail = Printf.sprintf "%s (+%d more)" i.detail (n - 1) in
            Some { i with detail; calls = false })
    items

let plain ~rank kind text = { text; kind; detail = ""; docs = ""; rank; calls = false }

let of_meaning ?declared c ~rank ~kind ?type_ text meaning =
  let declaration = Option.map snd (Query.declaration ?declared c meaning) in
  let detail =
    match (type_, declaration) with
    | Some t, _ -> t
    | None, Some d -> one_line d.text
    | None, None -> ""
  in
  {
    text;
    kind;
    detail;
    docs = Option.fold ~none:"" ~some:(fun (d : Declaration.t) -> d.docs) declaration;
    rank;
    calls = false;
  }

let of_def ?declared (c : Pipeline.checked) ~rank (d : Def.t) =
  match d.kind with
  | Local _ ->
      let detail = Option.value (local_type c d) ~default:"" in
      { (plain ~rank Variable d.name) with detail }
  | Module path -> { (plain ~rank Module d.name) with detail = Def.written_path path }
  | Type _ | Protocol | Actor _ | Type_param | Constructor _ | Fn _ | Const | Sigil | Field ->
      of_meaning ?declared c ~rank ~kind:(kind_of d) d.name (Definition d)

let of_member ~declared c (m : Members.member) =
  let kind =
    match m.meaning with Definition d -> kind_of d | Protocol_method _ | Handler _ -> Method
  in
  let rank = match m.field_type with Some _ -> 0 | None -> if m.from_protocol then 2 else 1 in
  of_meaning ~declared c ~rank ~kind
    ?type_:(Option.map (show c) m.field_type)
    (Members.name m) m.meaning

(** {1 Keywords} *)

(* Where a keyword can come. They are the lexer's, so a new one must be put in a list here or left
   out on purpose. *)

let in_expression : Token.keyword list =
  [ If; Match; True; False; Spawn; Send; Try; Async; Unsafe; Todo; Panic ]

let starts_statement : Token.keyword list =
  [ Let; Var; For; Return; Finish; Break; Continue; Assert; Forall ]

let starts_item : Token.keyword list =
  Token.
    [
      Fn;
      Type;
      Actor;
      Protocol;
      Impl;
      Extend;
      Derive;
      Const;
      Test;
      Pub;
      Import;
      Comptime;
      Opaque;
      Extern;
      On;
      State;
    ]

let keywords ks = List.map (fun k -> plain ~rank:6 Keyword (Token.keyword_text k)) ks

(** {1 Names in scope} *)

let frame_rank : Scope.kind -> int = function Local -> 1 | Items -> 2 | Script | Prelude -> 4

(* Every definition in [scope] that a plain name reaches, with its rank, nearest first. *)
let in_scope table (scope : Scope.t) =
  let hidden = Hashtbl.create 64 in
  List.concat_map
    (fun (f : Scope.frame) ->
      let here = table f in
      let seen = List.filter (fun (name, _) -> not (Hashtbl.mem hidden name)) here in
      List.iter (fun (name, _) -> Hashtbl.replace hidden name ()) here;
      List.concat_map (fun (_, ds) -> List.map (fun d -> (frame_rank f.kind, d)) ds) seen)
    scope

let values (f : Scope.frame) = Hashtbl.fold (fun name ds acc -> (name, ds) :: acc) f.values []
let types (f : Scope.frame) = Hashtbl.fold (fun name d acc -> (name, [ d ]) :: acc) f.types []
let is_constructor (d : Def.t) = match kind_of d with Constructor -> true | _ -> false

(* An opaque type's constructor works only in its own module (D0023). *)
let usable (c : Pipeline.checked) (d : Def.t) =
  match d.kind with
  | Constructor { opaque; _ } -> (not opaque) || d.module_path = c.resolved.main.path
  | Module _ | Type _ | Protocol | Actor _ | Type_param | Fn _ | Const | Sigil | Local _ | Field ->
      true

(** {1 Where the cursor is} *)

type cursor = {
  src : Source.t;
  start : int;  (** the start of the name being written, or the cursor *)
  offset : int;  (** the cursor *)
}

let cursor (src : Source.t) offset = { src; start = Query.name_start src offset; offset }
let prefix k = String.sub k.src.text k.start (k.offset - k.start)

(* The text between the start of the line and the name. *)
let line_before k =
  let start =
    if k.start = 0 then 0
    else
      match String.rindex_from_opt k.src.text (k.start - 1) '\n' with Some n -> n + 1 | None -> 0
  in
  String.sub k.src.text start (k.start - start)

(* Whether the character at [i], the last of its line, is in a comment. Text with `//` in it is taken
   for one too, which only costs completion after a dot on the next line. *)
let ends_comment (src : Source.t) i =
  let line = Source.line_text src (Source.position src i).line in
  let rec opens j =
    j + 1 < String.length line && ((line.[j] = '/' && line.[j + 1] = '/') || opens (j + 1))
  in
  i + 1 < String.length src.text && src.text.[i + 1] = '\n' && opens 0

(* Where the expression or name before the dot before [k] ends, and whether the dot is a `?.`. *)
let before_dot k =
  let text = k.src.text in
  let rec back i =
    if i > 0 && (Chars.is_blank text.[i - 1] || text.[i - 1] = '\n') then back (i - 1) else i
  in
  let dot = back k.start - 1 in
  if dot < 1 || text.[dot] <> '.' || text.[dot - 1] = '.' || ends_comment k.src dot then None
  else if text.[dot - 1] = '?' then Some (back (dot - 1), true)
  else Some (back dot, false)

let stand_in ~upper = if upper then "StandIn" else "stand_in"

(* The text with the stand-in for the whole name at the cursor. *)
let with_stand_in k ~upper =
  let text = k.src.text in
  let rec name_end i =
    if i < String.length text && Chars.is_ident_char text.[i] then name_end (i + 1) else i
  in
  let stop = name_end k.offset in
  String.sub text 0 k.start ^ stand_in ~upper ^ String.sub text stop (String.length text - stop)

(** {1 What fits there} *)

let after_dot ~declared (c : Pipeline.checked) (stop, optional) =
  let of_named (m : Members.member) =
    match m.meaning with
    | Definition d -> if usable c d then Some (of_def ~declared c ~rank:1 d) else None
    | Protocol_method _ | Handler _ -> Some (of_member ~declared c m)
  in
  let of_value () =
    Option.fold ~none:[] ~some:(Members.of_type c ~optional) (Members.type_ending c ~stop)
    |> List.map (fun (m : Members.member) ->
        let item = of_member ~declared c m in
        { item with calls = item.kind = Method && m.labels = [] })
  in
  match Members.name_ending c ~stop with
  | Some (One d) -> (
      match Members.of_name c d with
      | Some members -> List.filter_map of_named members
      | None -> of_value ())
  | Some (Overloads _) | None -> of_value ()

(* The fields a record literal does not give yet. *)
let record_fields ~declared (c : Pipeline.checked) ~start =
  match (Surround.record_at c.resolved.main.file ~start, c.typed) with
  | Some (e, given), Some { env; _ } ->
      let t = Option.map snd (Hashtbl.find_opt env.nodes (e.span.file, e.id)) in
      Option.map
        (fun t ->
          Members.of_type c t
          |> List.filter (fun (m : Members.member) ->
              Option.is_some m.field_type && not (List.mem (Members.name m) given))
          |> List.map (of_member ~declared c))
        t
  | Some _, None | None, _ -> None

(* The labels of the call around the stand-in that no argument has yet. *)
let labels (c : Pipeline.checked) ~start =
  let main = c.resolved.main in
  match Surround.call_at main.src main.file ~offset:start with
  | Some call
    when List.exists (fun (a : Ast.arg) -> a.span.start = start && Option.is_none a.label) call.args
    ->
      let given =
        List.filter_map
          (fun (a : Ast.arg) -> Option.map (fun (l : Ast.name) -> l.text) a.label)
          call.args
      in
      Members.callable c call.callee
      |> List.concat_map (fun (m : Members.member) -> List.filter_map Fun.id m.labels)
      |> List.sort_uniq String.compare
      |> List.filter (fun l -> not (List.mem l given))
      |> List.map (fun l -> plain ~rank:0 Label (l ^ ": "))
  | Some _ | None -> []

(* How [scope] writes the constructor [d]: plainly, or through its module, as `json.Null`. *)
let written_in (scope : Scope.t) (d : Def.t) =
  match Scope.find_value scope d.name with
  | Some (_, found :: _) when found.id = d.id -> Some d.name
  | Some _ | None ->
      List.find_map
        (fun (_, (m : Def.t)) ->
          match m.kind with
          | Module path when path = d.module_path -> Some (m.name ^ "." ^ d.name)
          | Module _ | Type _ | Protocol | Actor _ | Type_param | Constructor _ | Fn _ | Const
          | Sigil | Local _ | Field ->
              None)
        (in_scope values scope)

(* The variants of the type matched where a pattern should be. *)
let variants ~declared (c : Pipeline.checked) scope ~start ~stop =
  let main = c.resolved.main.src.id in
  Option.bind c.typed (fun { env; _ } ->
      Hashtbl.fold
        (fun (f, _) ((span : Span.t), t) found ->
          if f = main && span.start = start && span.stop = stop then Some t else found)
        env.nodes None
      |> Fun.flip Option.bind (fun t ->
          match Ty.repr t with
          | Con (d, _) -> (
              match Hashtbl.find_opt env.decls d.id with
              | Some { body = Variants vs; _ } ->
                  Some
                    (List.filter_map
                       (fun (v, _) ->
                         Option.map
                           (fun text -> { (of_def ~declared c ~rank:0 v) with text })
                           (written_in scope v))
                       vs)
              | Some { body = Record _ | Opaque _ | Built_in | Other; _ } | None -> None)
          | Tuple _ | Fn _ | Var _ | Param _ | Error -> None))

let first_on_line k = String.trim (line_before k) = ""

(* What the resolver would have taken at the stand-in, or [None] when no name is wanted there. *)
let plain_name ~declared (c : Pipeline.checked) k ~upper =
  let file = c.resolved.main.src.id in
  let items table keep scope =
    in_scope table scope
    |> List.filter (fun (_, d) -> keep d && usable c d)
    |> List.map (fun (rank, d) -> of_def ~declared c ~rank d)
  in
  let any _ = true in
  let types_too scope = List.map (fun i -> { i with rank = 5 }) (items types any scope) in
  match
    ( record_fields ~declared c ~start:k.start,
      Hashtbl.find_opt c.resolved.program.unbound (file, k.start) )
  with
  | Some fields, _ -> Some fields
  | None, None -> None
  | None, Some (Value, scope) ->
      Some
        (labels c ~start:k.start @ items values any scope @ types_too scope @ keywords in_expression
        @ if first_on_line k then keywords (starts_statement @ starts_item) else [])
  | None, Some (Type, scope) -> Some (items types any scope @ items values Def.is_module scope)
  | None, Some (Constructor, scope) -> (
      let stop = k.start + String.length (stand_in ~upper) in
      match variants ~declared c scope ~start:k.start ~stop with
      | Some variants -> Some variants
      | None -> Some (items values is_constructor scope @ types_too scope))

(** {1 Imports} *)

(* `import std/js`: the modules and directories that start as the path does. [entries] lists a
   directory of the project, without the file itself. *)
let import_path ~entries before =
  let dir =
    match String.rindex_opt before '/' with Some i -> String.sub before 0 i | None -> ""
  in
  let std =
    if dir = "std" then
      List.filter_map
        (fun (name, _) ->
          if name = "prelude" || name = "script" then None else Some (plain ~rank:0 Module name))
        Std_sources.all
    else []
  in
  let project =
    List.filter_map
      (fun (name, is_dir) ->
        if String.starts_with ~prefix:"." name || String.starts_with ~prefix:"_" name then None
        else if is_dir then Some (plain ~rank:1 Folder (name ^ "/"))
        else if Filename.extension name <> ".mori" then None
        else Some (plain ~rank:0 Module (Filename.remove_extension name)))
      (if dir = "std" then [] else entries dir)
  in
  let top = if dir = "" then [ plain ~rank:0 Folder "std/" ] else [] in
  top @ std @ project

(* The line's `import` clause up to the cursor, if it is one: the path so far, or the whole path
   when the cursor is among the names in braces. *)
type import = Path of string * int  (** and where its last part starts *) | Names of string

let import_of k =
  let line = line_before k ^ prefix k in
  let keyword = "import " in
  if not (String.starts_with ~prefix:keyword line) then None
  else
    let n = String.length keyword in
    let rest = String.sub line n (String.length line - n) in
    match String.index_opt rest '.' with
    | Some dot -> Some (Names (String.trim (String.sub rest 0 dot)))
    | None ->
        let last = match String.rindex_opt rest '/' with Some i -> i + 1 | None -> 0 in
        Some (Path (rest, k.offset - (String.length rest - last)))

let import_names ~declared (c : Pipeline.checked) path =
  let main = c.resolved.main in
  let own = Load.package c.resolved.program main.package in
  let path = match own with Ok p -> Load.in_package p path | Error _ -> path in
  match Program.find_module c.resolved.program path with
  | None -> []
  | Some m ->
      Hashtbl.fold (fun _ d acc -> d :: acc) m.types []
      @ Hashtbl.fold (fun _ ds acc -> ds @ acc) m.values []
      |> List.filter (fun (d : Def.t) -> d.pub)
      |> List.map (of_def ~declared c ~rank:0)

(* Whether the name declares a function or constant, where a capitalized one is the type it is for:
   `fn Point.shift`. *)
let names_owner k =
  let before = String.trim (line_before k) in
  List.exists (fun word -> String.ends_with ~suffix:word before) [ "fn"; "const" ]

(* The types that a module's own functions may be for (D0013). *)
let owners ~declared (c : Pipeline.checked) =
  Hashtbl.fold (fun _ d acc -> d :: acc) c.resolved.main.types []
  |> List.map (of_def ~declared c ~rank:0)
  |> List.filter (fun i -> i.kind <> Protocol)

(** {1 Completion} *)

(** What could be written at [offset] in [src]. [check] checks a text in the file's place, and
    [entries] lists a directory by its path from the file's: each name, and whether it is a
    directory. *)
let at ~check ~entries (src : Source.t) ~offset =
  let k = cursor src offset in
  let declared = Declaration.remembering () in
  let result ?(start = k.start) items =
    let order a b =
      match Int.compare a.rank b.rank with 0 -> String.compare a.text b.text | n -> n
    in
    {
      replace = Span.make ~file:src.id ~start ~stop:offset;
      items = List.stable_sort order (gather items);
    }
  in
  let written = prefix k in
  let starts test = written <> "" && test written.[0] in
  let try_ ~upper = check (with_stand_in k ~upper) in
  match (import_of k, before_dot k) with
  | Some (Path (before, start)), _ -> result ~start (import_path ~entries before)
  | Some (Names path), _ -> result (import_names ~declared (try_ ~upper:false) path)
  | None, _ when starts Chars.is_digit -> result []
  | None, Some target -> (
      let first = try_ ~upper:false in
      let name = Members.name_ending first ~stop:(fst target) in
      (* `json.` starts a pattern as a new binding would, until a capitalized name follows. *)
      let binds =
        match name with
        | Some (One { site = Some site; kind = Local _; _ }) ->
            site.file = src.id && site.stop = fst target
        | Some (One _ | Overloads _) | None -> false
      in
      match (after_dot ~declared first target, name) with
      | (_ :: _ as items), (Some (Overloads _) | None) -> result items
      | (_ :: _ as items), Some (One d) when not (binds || Def.is_module d) -> result items
      | _, _ -> (
          (* In a type, only a type can follow a module's name, and only a capitalized stand-in
             tells that a type is wanted. *)
          let c = try_ ~upper:true in
          let items = after_dot ~declared c target in
          match Hashtbl.find_opt c.resolved.program.unbound (src.id, k.start) with
          | Some (Type, _) -> result (List.filter is_type items)
          | Some ((Constructor | Value), _) | None ->
              result (if binds then List.filter (fun i -> i.kind = Constructor) items else items)))
  | None, None -> (
      let upper = starts Chars.is_upper in
      let first = try_ ~upper in
      match plain_name ~declared first k ~upper with
      | Some items -> result items
      | None when names_owner k && (upper || written = "") -> result (owners ~declared first)
      | None when upper -> result []
      | None -> (
          (* A pattern or a type wants a capitalized name. A lowercase one in a pattern names a new
             binding, which nothing can complete. *)
          let second = try_ ~upper:true in
          let wanted = Hashtbl.find_opt second.resolved.program.unbound (src.id, k.start) in
          match wanted with
          | Some (Type, _) ->
              result (Option.value (plain_name ~declared second k ~upper:true) ~default:[])
          | Some ((Constructor | Value), _) when written = "" ->
              result (Option.value (plain_name ~declared second k ~upper:true) ~default:[])
          | Some ((Constructor | Value), _) -> result []
          | None ->
              let reported =
                List.exists
                  (fun (d : Diagnostic.t) -> d.span.file = src.id && d.span.start = k.start)
                  first.diagnostics
              in
              result (if first_on_line k && reported then keywords starts_item else [])))
