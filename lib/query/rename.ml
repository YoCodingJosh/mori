(* Giving a name another, everywhere it is used (D0146).

   The edits are tried before they are given: the programs are checked again with them, and every
   name must still mean what it did. So a new name that another already has where one is used, or
   that hides one, is refused rather than allowed to change what a program does. *)

open Mori_diag
open Mori_syntax
open Mori_resolve
module Pipeline = Mori_interp.Pipeline
module M = Mentions
module R = References

type edit = { path : string; span : Span.t; text : string }

exception Refused of string

let refuse fmt = Printf.ksprintf (fun why -> raise (Refused why)) fmt

(** {1 What can be renamed} *)

let place (src : Source.t) offset =
  let p = Source.position src offset in
  Printf.sprintf "%s:%d:%d" (Filename.basename src.path) p.line p.column

let source (r : R.t) path =
  match R.source r path with
  | Some src -> src
  | None -> Ice.fail "Rename.source: no program has %s" path

(* The names the runtime looks for, which it would not find under another. *)
let runtime's (r : R.t) =
  match r.meaning with
  | Some (Definition { kind = Fn { owner = None; _ }; name = "main"; site = Some _; _ }) ->
      Some "a program starts at its `main`"
  | Some (Handler { name = ("down" | "upgrade") as name; _ }) ->
      Some (Printf.sprintf "the runtime sends `%s`" name)
  | Some (Definition _ | Handler _ | Protocol_method _) | None -> None

let check_renamable (r : R.t) =
  if List.exists R.is_std r.targets then refuse "`%s` is declared in the standard library" r.name;
  (* What another package declares is changed there, for everyone who uses it (D0149). *)
  let packaged (p : R.program) (key : M.key) =
    List.exists
      (fun (m : Program.module_) -> m.package <> "" && m.src.path = key.path)
      p.checked.resolved.program.order
  in
  if List.exists (fun key -> List.exists (fun p -> packaged p key) r.programs) r.targets then
    refuse "`%s` is declared in another package" r.name;
  (match r.meaning with
  | Some (Definition d) when Def.is_module d ->
      refuse "a module is named by its file: rename `%s.mori` and its imports" d.name
  | Some (Definition _ | Handler _ | Protocol_method _) | None -> ());
  if r.name = "self" || not (List.exists (fun (m : M.mention) -> m.declares) r.uses) then
    refuse "`%s` is a name of the language" r.name;
  Option.iter (fun why -> refuse "`%s` cannot be renamed: %s" r.name why) (runtime's r)

(** The name at [offset] that a rename would change, and its span; [None] where there is no name.
    Raises [Refused] for one that cannot change. *)
let target ws ~path ~offset =
  Option.map
    (fun (r : R.t) ->
      check_renamable r;
      let here =
        List.find_opt
          (fun (m : M.mention) -> m.path = path && m.span.start <= offset && offset <= m.span.stop)
          r.uses
      in
      match here with
      | Some m -> (r, m.span)
      | None -> Ice.fail "Rename.target: `%s` is not used where it is written" r.name)
    (R.at ~std:false ws ~path ~offset)

let check_name ~old name =
  let whole = name <> "" && String.for_all Chars.is_ident_char name in
  let first c = if Chars.is_upper old.[0] then Chars.is_upper c else Chars.is_lower c in
  if not (whole && first name.[0]) then
    refuse
      "`%s` is not a name: one like `%s` starts with %s letter and has only letters, digits and `_`"
      name old
      (if Chars.is_upper old.[0] then "a capital" else "a lowercase");
  if Option.is_some (Token.keyword_of_string name) then refuse "`%s` is a keyword" name;
  if List.mem name [ "it"; "Self" ] then refuse "`%s` is a name of the language" name

(** {1 The edits} *)

(* A lone name whose value and label are renamed as one, as in a function's call of itself with its
   own parameter, stays a lone name. *)
let whole_pun (r : R.t) (m : M.mention) = List.length (List.filter (R.same_place m) r.uses) > 1

let edit (r : R.t) name (m : M.mention) =
  let text =
    match m.form with
    | _ when whole_pun r m -> name
    | Plain -> name
    | Pun_label -> name ^ ": " ^ r.name
    | Pun_value -> r.name ^ ": " ^ name
    | Import { braces } ->
        (* The import may bring in functions of this name that keep it. *)
        if List.for_all (fun k -> List.mem k r.targets) m.keys then name
        else
          let both = r.name ^ ", " ^ name in
          if braces then both else "{" ^ both ^ "}"
  in
  { path = m.path; span = m.span; text }

(* A C function without a symbol of its own is linked by its name, which must stay (D0119). *)
let symbol (r : R.t) =
  match r.meaning with
  | Some (Definition ({ kind = Fn { extern = true; _ }; _ } as d)) ->
      let declared (m : M.mention) =
        let src = source r m.path in
        let file = (Parser.parse src).file in
        List.concat_map
          (function
            | Ast.Top_item { item = I_extern { functions; _ }; _ } -> functions
            | Top_item _ | Top_stmt _ -> [])
          file.top
        |> List.find_map (fun (f : Ast.member) ->
            match f.member with
            | M_fn { fn_name = Fn_plain n; c_symbol = None; _ } when n.span.start = m.span.start ->
                Some
                  {
                    path = m.path;
                    span = { m.span with start = f.span.stop; stop = f.span.stop };
                    text = Printf.sprintf " = \"%s\"" d.name;
                  }
            | M_fn _ | M_handler _ | M_state _ | M_type _ | M_error -> None)
      in
      List.filter_map declared (List.filter (fun (m : M.mention) -> m.declares) r.uses)
  | Some (Definition _ | Handler _ | Protocol_method _) | None -> []

(* [text] with [edits], which are in its order and do not overlap. *)
let apply text edits =
  let b = Buffer.create (String.length text + 64) in
  let at =
    List.fold_left
      (fun at e ->
        Buffer.add_string b (String.sub text at (e.span.start - at));
        Buffer.add_string b e.text;
        e.span.stop)
      0 edits
  in
  Buffer.add_string b (String.sub text at (String.length text - at));
  Buffer.contents b

(** {1 Trying them} *)

(* What a mention becomes: where it starts and what it means, once [edits] are made. *)
let moved (r : R.t) name edits =
  let shift path offset =
    List.fold_left
      (fun by e ->
        if e.path = path && e.span.start < offset then
          by + String.length e.text - Span.length e.span
        else by)
      offset edits
  in
  let key (k : M.key) =
    let part = if List.mem k r.targets && k.part <> "" then name else k.part in
    { k with start = shift k.path k.start; part }
  in
  fun (m : M.mention) ->
    let start = shift m.path m.span.start in
    let ours, others = List.partition (fun k -> List.mem k r.targets) m.keys in
    let after text = start + String.length text in
    let at start keys = (m.path, start, List.sort_uniq compare (List.map key keys)) in
    let renamed_pun =
      m.form <> Plain && List.exists (fun e -> e.path = m.path && e.span.start = m.span.start) edits
    in
    match m.form with
    | (Pun_label | Pun_value) when (not renamed_pun) || whole_pun r m -> [ at start m.keys ]
    | Pun_label -> [ at start m.keys ]
    | Pun_value ->
        let label = if ours = [] then name else r.name in
        [ at (after (label ^ ": ")) m.keys ]
    | Import { braces } when ours <> [] && others <> [] ->
        let start = if braces then start else start + 1 in
        [ at start others; at (start + String.length r.name + 2) ours ]
    | Plain | Import _ -> [ at start m.keys ]

let codes (c : Pipeline.checked) =
  List.sort compare
    (List.filter_map
       (fun (d : Diagnostic.t) ->
         match d.severity with Error | Warning -> Some d.code.id | Hole -> None)
       c.diagnostics)

(* The first diagnostic in [after] of a code that it has more of than [before]. *)
let broken before (after : Pipeline.checked) =
  let count code = List.length (List.filter (( = ) code) (codes before)) in
  let seen = Hashtbl.create 4 in
  List.find_opt
    (fun (d : Diagnostic.t) ->
      let n = 1 + Option.value (Hashtbl.find_opt seen d.code.id) ~default:0 in
      Hashtbl.replace seen d.code.id n;
      match d.severity with Error | Warning -> n > count d.code.id | Hole -> false)
    after.diagnostics

let try_ ws (r : R.t) name edits =
  let read path =
    Option.map
      (fun text -> apply text (List.filter (fun e -> e.path = path) edits))
      (ws.Workspace.read path)
  in
  let ws = Workspace.remembering { ws with read } in
  let moved = moved r name edits in
  List.iter
    (fun (p : R.program) ->
      match R.program ws p.entry with
      | None -> Ice.fail "Rename.try_: %s is gone" p.entry
      | Some after -> (
          (match broken p.checked after.checked with
          | None -> ()
          | Some d ->
              let where =
                match Resolver.source_of after.checked.resolved d.span with
                | Some src -> place src d.span.start
                | None -> Filename.basename p.entry
              in
              refuse "renaming `%s` to `%s` would be an error at %s: %s" r.name name where d.message);
          let expected = List.sort_uniq compare (List.concat_map moved p.names.mentions) in
          let found =
            List.map
              (fun (m : M.mention) -> (m.path, m.span.start, List.sort_uniq compare m.keys))
              after.names.mentions
            |> List.sort_uniq compare
          in
          let missing a b = List.find_opt (fun x -> not (List.mem x b)) a in
          match
            if expected = found then None
            else
              match missing found expected with Some x -> Some x | None -> missing expected found
          with
          | None -> ()
          | Some (path, start, _) ->
              let where =
                match List.assoc_opt path after.names.sources with
                | Some src -> place src start
                | None -> Filename.basename path
              in
              refuse "renaming `%s` to `%s` would change what the name at %s means" r.name name
                where))
    r.programs

(** The edits that rename what is at [offset] in the file at [path], by file and in order; [None]
    where there is no name. Raises [Refused] with the reason when the rename cannot be made. *)
let edits ws ~path ~offset name =
  let ws = Workspace.remembering ws in
  Option.map
    (fun ((r : R.t), _) ->
      if name = r.name then []
      else begin
        check_name ~old:r.name name;
        let edits =
          List.map (edit r name) r.uses @ symbol r
          |> List.sort_uniq (fun a b ->
              compare
                (a.path, a.span.start, a.span.stop, a.text)
                (b.path, b.span.start, b.span.stop, b.text))
        in
        try_ ws r name edits;
        edits
      end)
    (target ws ~path ~offset)
