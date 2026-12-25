(* Answers about a checked program, by position in its main file: what a name means, where it is
   defined, and the type and declaration to show for it. *)

open Mori_diag
open Mori_resolve
open Mori_types
module Pipeline = Mori_interp.Pipeline

(** {1 What a name means} *)

type meaning =
  | Definition of Def.t
  | Protocol_method of Def.t * string  (** a protocol's method, by the protocol and its name *)
  | Handler of Proto.handler  (** an actor's handler, or a protocol's message *)

(* The start of the name around [offset], so a position anywhere in it finds what the checker
   recorded at its start. *)
let name_start (src : Source.t) offset =
  let rec back i =
    if i > 0 && Mori_syntax.Chars.is_ident_char src.text.[i - 1] then back (i - 1) else i
  in
  back offset

(* What the method call, message or field at [offset] chose, which needs the program's types. *)
let chosen (c : Pipeline.checked) offset =
  Option.bind c.typed (fun typed ->
      let src = c.resolved.main.src in
      Checker.chosen_at typed ~file:src.id ~start:(name_start src offset))
  |> Option.map (function
    | Checker.Method d | Field d -> Definition d
    | Protocol_method (p, name) -> Protocol_method (p, name)
    | Handler h -> Handler h)

(** What the name at [offset] means: nothing when no name is there, and several definitions for a
    function named without a call that picks one by its labels. *)
let meanings_at (c : Pipeline.checked) ~offset =
  match Resolver.definition_at c.resolved ~offset with
  | Some defs -> List.map (fun d -> Definition d) defs
  | None -> Option.to_list (chosen c offset)

let describe = function
  | Definition d -> Printf.sprintf "%s `%s`" (Def.describe d) (Def.signature d)
  | Protocol_method (p, name) -> Printf.sprintf "method `%s.%s`" p.name name
  | Handler h -> (
      let signature = Messages.signature h in
      match h.owner with
      | Some ({ kind = Protocol; _ } as p) -> Printf.sprintf "message `%s.%s`" p.name signature
      | Some a -> Printf.sprintf "handler `%s.%s`" a.name signature
      | None -> Printf.sprintf "handler `%s`" signature)

(** {1 Where it is defined} *)

type place = { src : Source.t; span : Span.t }

(* A derive's copy for one type has the derive's own text, so its offsets are right there too
   (D0034). *)
let place_of (r : Resolver.result) (span : Span.t) =
  match Hashtbl.find_opt r.program.copies span.file with
  | Some copy -> Some { src = copy.origin; span = { span with file = copy.origin.id } }
  | None -> Option.map (fun src -> { src; span }) (Resolver.source_of r span)

(** Where [meaning] is defined; [None] for what no source declares, such as an implicit [it]. A
    protocol's method is at the protocol. *)
let place (c : Pipeline.checked) meaning =
  let site =
    match meaning with
    | Definition d -> d.site
    | Protocol_method (p, _) -> p.site
    | Handler h -> Some h.site
  in
  Option.bind site (place_of c.resolved)

(** The declaration of [meaning]: for a protocol's method, the method's own. [declared] gives a
    source's declarations. *)
let declaration ?(declared = Declaration.all) (c : Pipeline.checked) meaning =
  Option.bind (place c meaning) (fun { src; span } ->
      match meaning with
      | Definition _ | Handler _ ->
          List.find_opt (fun (d : Declaration.t) -> d.name.start = span.start) (declared src)
          |> Option.map (fun d -> (src, d))
      | Protocol_method (_, name) ->
          (* The first of that name after the protocol's own is the protocol's. *)
          declared src
          |> List.filter (fun (d : Declaration.t) ->
              d.name.start > span.start
              && String.sub src.text d.name.start (Span.length d.name) = name)
          |> List.sort (fun (a : Declaration.t) (b : Declaration.t) ->
              Int.compare a.name.start b.name.start)
          |> List.find_opt (fun _ -> true)
          |> Option.map (fun d -> (src, d)))

(** Where to go for [meaning]'s definition: as [place], but at a protocol's method itself. *)
let definition c meaning =
  match (meaning, declaration c meaning) with
  | Protocol_method _, Some (src, d) -> Some { src; span = d.name }
  | Protocol_method _, None | (Definition _ | Handler _), (Some _ | None) -> place c meaning

(** {1 Types} *)

(** The type of the innermost expression or pattern at [offset], as the file would write it, with
    the span it is the type of. *)
let type_at (c : Pipeline.checked) ~offset =
  Option.bind c.typed (fun typed -> Checker.type_at typed ~file:c.resolved.main.src.id ~offset)
  (* The checker's error type says only that a diagnostic is near. *)
  |> Option.to_seq
  |> Seq.find (fun (_, t) -> not (Ty.is_error t))
  |> Option.map (fun (span, t) -> (span, Ty_print.to_string ~here:c.resolved.main.path t))

(** {1 What to show} *)

type summary = {
  span : Span.t;  (** what it is about *)
  code : string;  (** in Mori's syntax *)
  docs : string;  (** Markdown, or [""] *)
}

let name_span (src : Source.t) offset =
  let start = name_start src offset in
  let rec forward i =
    if i < String.length src.text && Mori_syntax.Chars.is_ident_char src.text.[i] then
      forward (i + 1)
    else i
  in
  Span.make ~file:src.id ~start ~stop:(forward start)

(** What to show for the code at [offset]: the declaration and docs of the name there, or else the
    type of the expression. *)
let summary_at (c : Pipeline.checked) ~offset =
  let src = c.resolved.main.src in
  let typed () = Option.map (fun (span, t) -> { span; code = t; docs = "" }) (type_at c ~offset) in
  match meanings_at c ~offset with
  | [] -> typed ()
  | meanings -> (
      let span = name_span src offset in
      let shown meaning =
        match (declaration c meaning, meaning) with
        | Some (_, d), (Definition _ | Protocol_method _ | Handler _) -> Some (d.text, d.docs)
        | None, Definition { kind = Module path; _ } -> Some ("import " ^ Def.written_path path, "")
        (* A binding has no declaration to show but its type. *)
        | None, Definition ({ kind = Local _; _ } as d) ->
            Option.map (fun (_, t) -> (Printf.sprintf "%s: %s" d.name t, "")) (type_at c ~offset)
        | None, (Definition _ | Protocol_method _ | Handler _) -> None
      in
      match List.filter_map shown meanings with
      | [] -> typed ()
      | shown ->
          (* Overloads show together, with the docs of each that has them. *)
          let add seen docs = if docs = "" || List.mem docs seen then seen else docs :: seen in
          let docs = List.rev (List.fold_left add [] (List.map snd shown)) in
          Some
            {
              span;
              code = String.concat "\n" (List.map fst shown);
              docs = String.concat "\n\n" docs;
            })
