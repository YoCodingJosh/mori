(* Name resolution: binds every name to its definition. It loads the checked file with the
   prelude and everything they import, builds each module's items frame, then walks every
   module's bodies. A module sees its items and imports, under the prelude's `pub` names
   (D0057); a script's statements also see `env`, `print` and `stdin` (D0060). *)

open Mori_diag
open Mori_syntax
module P = Program

type result = {
  program : P.t;
  main : P.module_;
  sources : Source.t list;  (** every module loaded, the standard library's included *)
  diagnostics : Diagnostic.t list;  (** in file order *)
}

(* The [pub] names of a std module, as a frame below a module's own. *)
let public_frame kind (m : P.module_ option) =
  let frame = Scope.frame kind in
  Option.iter
    (fun (m : P.module_) ->
      Hashtbl.iter
        (fun name (d : Def.t) -> if d.pub then Hashtbl.replace frame.types name d)
        m.types;
      Hashtbl.iter
        (fun name ds ->
          match List.filter (fun (d : Def.t) -> d.pub) ds with
          | [] -> ()
          | pub -> Hashtbl.replace frame.values name pub)
        m.values)
    m;
  frame

(* Every project module's header names it after its file, and each one an import reads has a
   header, checked once (D0037). *)
let check_headers prog =
  List.iter
    (fun (m : P.module_) -> if not m.std then Imports.check_name prog m)
    (List.rev prog.P.order);
  let seen = Hashtbl.create 8 in
  List.iter
    (fun (m : P.module_) ->
      List.iter
        (fun (import : Ast.import) ->
          let path = Load.target prog m import in
          match P.find_module prog path with
          | Some target when (not target.std) && not (Hashtbl.mem seen path) ->
              Hashtbl.replace seen path ();
              Imports.check_importable prog import target
          | Some _ | None -> ())
        m.file.imports)
    (List.rev prog.P.order)

let walk prog ~prelude ~script (m : P.module_) =
  let below = if m.path = "std/prelude" then [] else [ prelude ] in
  let ctx =
    {
      Ctx.prog;
      m;
      scope = m.items :: below;
      it_block = None;
      in_function = true;
      script_frame = None;
      self_site = None;
    }
  in
  (* A script's statements run first, so a function's unknown name can say when the
     statements bind it (D0012). *)
  let ctx =
    if P.is_script m then begin
      let frame = Scope.frame Local in
      let top = { ctx with scope = frame :: script :: ctx.scope; in_function = false } in
      List.iter (function Ast.Top_stmt s -> Walk.stmt top frame s | Top_item _ -> ()) m.file.top;
      { ctx with script_frame = Some frame }
    end
    else ctx
  in
  List.iter (function Ast.Top_item i -> Items.item ctx i | Top_stmt _ -> ()) m.file.top

(* Reserve the first source id for the main file. *)
let start ?plugin ~read ~root ~first_file () =
  let prog = P.create ?plugin ~root ~first_file:(first_file + 1) () in
  ignore (Load.load prog ~read ~stack:[] "std/prelude");
  ignore (Load.load prog ~read ~stack:[] "std/script");
  prog

let resolve_modules prog modules =
  List.iter (fun (m : P.module_) -> m.items <- Imports.frame prog m) modules;
  check_headers prog;
  Derive_expand.run prog ~pending:modules;
  let prelude = public_frame Prelude (P.find_module prog "std/prelude") in
  let script = public_frame Script (P.find_module prog "std/script") in
  List.iter (walk prog ~prelude ~script) modules

(** The implicit imports, resolved once when building the CLI. *)
let prelude () =
  let prog = start ~read:(fun _ -> None) ~root:"." ~first_file:0 () in
  (* Normally all top-level definitions are numbered before walking any
     bodies. Keep that numbering (including protocol candidate order and
     C wrapper names) by giving the precomputed locals a disjoint range. It starts at half
     the largest 31-bit int, since the playground's WebAssembly reads the result too. *)
  let locals = { prog with next_def = 0x2000_0000 } in
  resolve_modules locals (List.rev locals.order);
  { locals with next_def = prog.next_def }

(** Resolves the file [path], whose text is [text], with imports read through [read] relative to
    [root] (D0037). [name] is the module it is, as an import would name it: by default, its file's.
    [packages] is what its project's manifest says. Source ids start at [first_file], so several
    results can be shown together. With [plugin], the file is code that `Mori.eval` checks, with
    what was granted to it (D0085). *)
let resolve ?(examples = false) ?plugin ?prelude ?name ?packages ~read ~root ?(first_file = 0) ~path
    text =
  let prog =
    match prelude with None -> start ?plugin ~read ~root ~first_file () | Some (p : P.t) -> p
  in
  let prog = { prog with root; packages } in
  let src = Source.make ~id:first_file ~path text in
  let module_path =
    Option.value name ~default:(Filename.remove_extension (Filename.basename path))
  in
  let main = Load.add ~examples prog ~read ~stack:[] ~path:module_path ~package:"" src in
  let modules = List.rev prog.order in
  let pending =
    match prelude with None -> modules | Some p -> List.drop (List.length p.order) modules
  in
  resolve_modules prog pending;
  let copies = Hashtbl.fold (fun _ (c : P.copy) acc -> c.copy_src :: acc) prog.copies [] in
  {
    program = prog;
    main;
    sources =
      List.map (fun (m : P.module_) -> m.src) modules
      @ List.sort (fun (a : Source.t) b -> compare a.id b.id) copies;
    diagnostics = Diagnostic.sort prog.diagnostics;
  }

(** {1 Queries} *)

(** The definition that the name at [offset] in the main file binds to: the innermost name whose
    span holds the offset, or ends at it. *)
let definition_at r ~offset =
  Hashtbl.fold
    (fun (file, _) ((span : Span.t), binding) best ->
      if file = r.main.src.id && span.start <= offset && offset <= span.stop then
        match best with
        | Some ((b : Span.t), _) when Span.length b <= Span.length span -> best
        | Some _ | None -> Some (span, binding)
      else best)
    r.program.uses None
  |> Option.map (fun (_, binding) -> match binding with P.One d -> [ d ] | Overloads ds -> ds)

(** The source a definition's site points into. *)
let source_of r (span : Span.t) = List.find_opt (fun (s : Source.t) -> s.id = span.file) r.sources
