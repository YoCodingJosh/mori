(* The diagnostics for a name that resolves to nothing, each with the likeliest intent:
   a close name in scope, `None` for `null`, an import for a std module, or a note saying
   why a name that exists elsewhere is not visible here. *)

open Mori_diag
open Mori_syntax
module P = Program

let is_upper name = name <> "" && Char.uppercase_ascii name.[0] = name.[0] && name.[0] <> '_'

let did_you_mean ?(title = Printf.sprintf "use `%s`") (span : Span.t) = function
  | None -> (None, [])
  | Some s ->
      ( Some (Printf.sprintf "did you mean `%s`?" s),
        [ Diagnostic.fix (title s) [ Diagnostic.replace span s ] ] )

(* Names in scope that start the same way as [name]: lowercase for values, capitalized for
   constructors. *)
let candidates names name = List.filter (fun n -> is_upper n = is_upper name) names

let script_note = function
  | "env" | "print" | "stdin" ->
      [
        "`env`, `print` and `stdin` belong to a script's top-level statements (D0060); pass a \
         function the capability it needs, such as `env.stdio`";
      ]
  | _ -> []

(* `print` or `stdin` in the statements of a plugin that was not granted `Stdio` (D0085). *)
let not_granted (ctx : Ctx.t) name (span : Span.t) =
  Ctx.report ctx
    (Diagnostic.error Codes.not_granted span
       (Printf.sprintf "`%s` was not granted to this plugin" name)
       ~notes:[ "a plugin has `print` and `stdin` when it is granted `Stdio`" ])

let unknown_name (ctx : Ctx.t) name (span : Span.t) =
  match name with
  | _
    when Option.is_some ctx.prog.plugin && (not ctx.in_function) && List.mem name Plugin.stdio_names
    ->
      not_granted ctx name span
  | "null" | "nil" ->
      Ctx.report ctx
        (Diagnostic.error Codes.unknown_name span
           (Printf.sprintf "unknown name `%s`" name)
           ~label:"Mori has no null"
           ~notes:[ "a value that may be absent has type `T?`, and its absence is `None`" ]
           ~fixes:[ Diagnostic.fix "use `None`" [ Diagnostic.replace span "None" ] ])
  | _ ->
      let label, fixes =
        did_you_mean span (Suggest.closest name (candidates (Scope.value_names ctx.scope) name))
      in
      let script_binding =
        match ctx.script_frame with
        | Some f when ctx.in_function && Hashtbl.mem f.values name ->
            [
              Printf.sprintf
                "`%s` is bound by the script's statements, which functions do not see (D0012); \
                 declare it with `const` for functions to see it"
                name;
            ]
        | Some _ | None -> []
      in
      let it_note =
        if name = "it" then [ "`it` is the parameter of a block that declares none (D0009)" ]
        else []
      in
      Ctx.report ctx
        (Diagnostic.error Codes.unknown_name span
           (Printf.sprintf "unknown name `%s`" name)
           ?label ~fixes
           ~notes:(script_note name @ script_binding @ it_note))

let unknown_type (ctx : Ctx.t) name (span : Span.t) =
  let label, fixes = did_you_mean span (Suggest.closest name (Scope.type_names ctx.scope)) in
  let notes =
    if name = "Self" then
      [
        "`Self` names the type that a protocol, `impl`, `derive` or `extend` block is about (D0044)";
      ]
    else []
  in
  Ctx.report ctx
    (Diagnostic.error Codes.unknown_type span
       (Printf.sprintf "unknown type `%s`" name)
       ?label ~fixes ~notes)

(** Where a new import goes: after the last one, after the module header, or at the top. *)
let import_edit (m : P.module_) line =
  let file = m.src.id in
  match (List.rev m.file.imports, m.file.module_name) with
  | last :: _, _ -> Diagnostic.replace (Span.point ~file last.span.stop) ("\n" ^ line)
  | [], Some header -> Diagnostic.replace (Span.point ~file header.span.stop) ("\n\n" ^ line)
  | [], None ->
      (* After a `#!` line, which must stay first. *)
      let start =
        if String.starts_with ~prefix:"#!" m.src.text then
          match String.index_opt m.src.text '\n' with
          | Some i -> i + 1
          | None -> String.length m.src.text
        else 0
      in
      Diagnostic.replace (Span.point ~file start) (line ^ "\n\n")

(** A lowercase qualifier that names nothing: an unimported std module, or a typo. *)
let unknown_qualifier (ctx : Ctx.t) name (span : Span.t) =
  let std = "std/" ^ name in
  if List.mem_assoc name Std_sources.all && name <> "prelude" && name <> "script" then
    Ctx.report ctx
      (Diagnostic.error Codes.unknown_module span
         (Printf.sprintf "`%s` is not imported" name)
         ~label:(Printf.sprintf "`%s` is a standard module" std)
         ~fixes:
           [
             Diagnostic.fix
               (Printf.sprintf "add `import %s`" std)
               [ import_edit ctx.m ("import " ^ std) ];
           ])
  else unknown_name ctx name span

let not_a_module (ctx : Ctx.t) (d : Def.t) (span : Span.t) =
  Ctx.report ctx
    (Diagnostic.error Codes.unknown_module span
       (Printf.sprintf "`%s` is a %s, not a module" d.name (Def.describe d))
       ~notes:[ "only an imported module's name comes before `.` and a capitalized name" ])

(** A type with its arguments, [List[Int]], where a value goes. [name] is the type's name in
    [whole]; [bare] says whether the name alone is right there, which makes the edit clear. *)
let applied_type (ctx : Ctx.t) (d : Def.t) ~(name : Span.t) ~(whole : Span.t) ~bare =
  let brackets = Span.make ~file:whole.file ~start:name.stop ~stop:whole.stop in
  let fixes =
    if bare then
      [ Diagnostic.fix "leave out the type arguments" [ Diagnostic.replace brackets "" ] ]
    else []
  in
  Ctx.report ctx
    (Diagnostic.error Codes.unknown_name whole
       (Printf.sprintf "`%s` is %s, not a value"
          (String.sub ctx.m.src.text whole.start (whole.stop - whole.start))
          (match d.kind with
          | Actor _ -> "an " ^ Def.describe d
          | Type _ | Protocol | Type_param | Module _ | Constructor _ | Fn _ | Const | Sigil
          | Local _ | Field ->
              "a " ^ Def.describe d))
       ~notes:
         [
           Printf.sprintf
             "a type's functions are called on its name alone, `%s.name(...)`, and its arguments \
              are inferred"
             d.name;
         ]
       ~fixes)

(** A value used where a constructor goes, or a type used as a value. *)
let unknown_constructor (ctx : Ctx.t) name (span : Span.t) =
  match Scope.find_type ctx.scope name with
  | Some (_, ({ kind = Type { fields = Some _; _ }; _ } as d)) ->
      Ctx.report ctx
        (Diagnostic.error Codes.unknown_name span
           (Printf.sprintf "`%s` is a record type, not a value" d.name)
           ~notes:[ Printf.sprintf "build one with a record literal: `%s { ... }`" d.name ])
  | Some (_, d) ->
      Ctx.report ctx
        (Diagnostic.error Codes.unknown_name span
           (Printf.sprintf "`%s` is a %s, not a value" d.name (Def.describe d))
           ~notes:[ "only constructors are capitalized values" ])
  | None ->
      let label, fixes =
        did_you_mean span (Suggest.closest name (candidates (Scope.value_names ctx.scope) name))
      in
      Ctx.report ctx
        (Diagnostic.error Codes.unknown_name span
           (Printf.sprintf "unknown constructor `%s`" name)
           ?label ~fixes)

(** {1 Braces in a plain string} *)

let is_ident_char c =
  (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c = '_' || (c >= 'A' && c <= 'Z')

(* Each [{name}] in the literal's source whose name is a value in scope: a binding, a parameter
   or a constant. A string with interpolation is an [E_string], so this literal has none. *)
let string_braces (ctx : Ctx.t) (span : Span.t) =
  let text = ctx.m.src.text in
  let visible name =
    match Scope.find_value ctx.scope name with
    | Some (_, { kind = Local _ | Const | Field; _ } :: _) -> true
    | Some (_, _) | None -> false
  in
  let rec scan i =
    if i < span.stop then
      match text.[i] with
      | '\\' -> scan (i + 2)
      | '{' ->
          let j = ref (i + 1) in
          while !j < span.stop && is_ident_char text.[!j] do
            incr j
          done;
          let name = String.sub text (i + 1) (!j - i - 1) in
          if !j < span.stop && text.[!j] = '}' && name <> "" && visible name then begin
            let brace = Span.make ~file:span.file ~start:i ~stop:(!j + 1) in
            Ctx.report ctx
              (Diagnostic.warning Codes.plain_string_braces brace
                 (Printf.sprintf "`{%s}` is plain text in this string" name)
                 ~label:(Printf.sprintf "`%s` is in scope" name)
                 ~notes:[ "a string interpolates with `#{...}`" ]
                 ~fixes:
                   [
                     Diagnostic.fix
                       (Printf.sprintf "interpolate `%s`" name)
                       [ Diagnostic.replace (Span.point ~file:span.file i) "#" ];
                   ])
          end;
          scan !j
      | _ -> scan (i + 1)
  in
  scan span.start

(** {1 Nested [it]} *)

(* A parameter name for the outer block that its text does not use already. *)
let fresh_param (ctx : Ctx.t) (b : Ast.block) =
  let text = String.sub ctx.m.src.text b.span.start (Span.length b.span) in
  let used name =
    let n = String.length name in
    let rec at i =
      i + n <= String.length text
      && (String.sub text i n = name
          && (i = 0 || not (is_ident_char text.[i - 1]))
          && (i + n = String.length text || not (is_ident_char text.[i + n]))
         || at (i + 1))
    in
    at 0
  in
  List.find_opt (fun n -> not (used n)) [ "x"; "y"; "item"; "value"; "outer" ]

let nested_it (ctx : Ctx.t) ~(outer : Ctx.it_block) ~(inner : Ctx.it_block) =
  match (List.rev inner.uses, List.rev outer.uses) with
  | inner_use :: _, outer_use :: _ ->
      let fixes =
        match fresh_param ctx outer.block with
        | None -> []
        | Some name ->
            let brace = Span.point ~file:outer.block.span.file (outer.block.span.start + 1) in
            [
              Diagnostic.fix
                (Printf.sprintf "name the outer block's parameter `%s`" name)
                (Diagnostic.replace brace (Printf.sprintf " %s ->" name)
                :: List.map (fun s -> Diagnostic.replace s name) (List.rev outer.uses));
            ]
      in
      Ctx.report ctx
        (Diagnostic.error Codes.nested_it inner_use
           "this `it` is inside another block that uses `it`"
           ~labels:[ Diagnostic.label outer_use "the outer block's `it`" ]
           ~notes:[ "a block that uses `it` may not contain another that does (D0009)" ]
           ~fixes)
  | [], _ | _, [] -> ()

(** Reports what a finished block's nesting breaks, then hands its unreported inner blocks to the
    block around it. *)
let finish_it (ctx : Ctx.t) (b : Ctx.it_block) =
  let pass_up blocks = match b.parent with Some p -> p.nested <- p.nested @ blocks | None -> () in
  if b.uses <> [] then begin
    List.iter (fun inner -> nested_it ctx ~outer:b ~inner) b.nested;
    pass_up [ b ]
  end
  else pass_up b.nested

let module_as_value (ctx : Ctx.t) (d : Def.t) (span : Span.t) =
  Ctx.report ctx
    (Diagnostic.error Codes.unknown_name span
       (Printf.sprintf "`%s` is a module, not a value" d.name)
       ~notes:[ Printf.sprintf "name one of its items, such as `%s.name`" d.name ])

(** A name shared by the functions [defs], used where no call's labels choose one of them. *)
let overloaded_value (ctx : Ctx.t) (defs : Def.t list) (span : Span.t) =
  let quoted = List.map (fun d -> "`" ^ Def.signature d ^ "`") defs in
  let name = Def.qualified_name (List.hd defs) in
  Ctx.report ctx
    (Diagnostic.error Codes.ambiguous_call span
       (Printf.sprintf "`%s` could mean %s" name
          (if List.length defs <= 4 then String.concat " or " quoted
           else Printf.sprintf "any of %d functions" (List.length defs)))
       ~notes:
         [
           Printf.sprintf
             "a call's labels choose between them (D0007); to use one as a value, call it in a \
              block, as `{ x -> %s(x) }`"
             name;
         ])

(** `?.` before [field], after [what], which is a name rather than a value. *)
let optional_after (ctx : Ctx.t) (target : Span.t) (field : Ast.name) what =
  let rec operator at =
    if at + 2 > field.span.start then None
    else if String.sub ctx.m.src.text at 2 = "?." then
      Some (Span.make ~file:target.file ~start:at ~stop:(at + 2))
    else operator (at + 1)
  in
  let op = operator target.stop in
  Ctx.report ctx
    (Diagnostic.error Codes.not_optional
       (Option.value op ~default:field.span)
       (Printf.sprintf "`?.` needs an optional value, but this is %s" what)
       ~fixes:
         (List.map
            (fun op -> Diagnostic.fix "use `.`" [ Diagnostic.replace op "." ])
            (Option.to_list op)))

let self_outside (ctx : Ctx.t) (span : Span.t) =
  let report fix =
    Ctx.report ctx
      (Diagnostic.error Codes.self_outside_method span "`self` outside a method"
         ~notes:[ "only a function whose first parameter is `self` can use it (D0013)" ]
         ~fixes:
           (Option.to_list
              (Option.map (fun e -> Diagnostic.fix "take `self` as the first parameter" [ e ]) fix)))
  in
  match ctx.self_site with
  | Some site when site.reported -> ()
  | Some site ->
      site.reported <- true;
      report site.fix
  | None -> report None
