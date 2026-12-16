(* What a set of patterns covers, reported: a `match` that misses values, an arm that
   earlier arms already cover, a catch-all arm that would hide a new variant (D0019), and
   a pattern that can fail where D0016 asks for one that cannot. The checks run when an
   item is done, so the types they split on are as settled as inference makes them. *)

open Mori_diag
open Mori_syntax
open Ast
module Def = Mori_resolve.Def
module P = Mori_resolve.Program
open Exhaust

(** {1 Types and patterns in the algorithm's terms} *)

let signature (ctx : Ctx.t) : signature =
 fun t ->
  let k = Ctx.known ctx in
  match Ty.repr t with
  | Tuple ts -> Some [ (Tuple (List.length ts), ts) ]
  | Con (d, []) when Known.is d k.bool -> Some [ (Bool true, []); (Bool false, []) ]
  | Con (d, args) -> (
      match Hashtbl.find_opt ctx.env.decls d.id with
      | Some decl -> (
          let pairs = List.map2 (fun (p : Ty.param) a -> (p.pid, a)) decl.params args in
          match decl.body with
          | Variants vs ->
              Some (List.map (fun (c, fs) -> (Variant c, List.map (Ty.subst pairs) fs)) vs)
          | Opaque inner -> Some [ (Only d, [ Ty.subst pairs inner ]) ]
          | Record _ | Built_in | Other -> None)
      | None -> None)
  | Fn _ | Var _ | Param _ | Error -> None

(* A literal that the algorithm cannot compare with others, such as a regex, matches
   values no other pattern names; its own key keeps it apart. *)
let unique (p : pattern) = Lit (Printf.sprintf "at %d:%d" p.span.file p.span.start)

let literal (p : pattern) (lit : literal) =
  match lit with
  | L_bool b -> Bool b
  | L_int text ->
      Lit ("int " ^ match Int64.of_string_opt text with Some n -> Int64.to_string n | None -> text)
  | L_string { text; _ } | L_raw_string text -> Lit ("string " ^ text)
  | L_float text -> Lit ("float " ^ text)
  | L_decimal text -> Lit ("decimal " ^ text)
  | L_duration _ | L_sigil _ | L_regex _ -> unique p

let arity (ctx : Ctx.t) (d : Def.t) =
  match Option.map (Ctx.instantiate ctx) (Hashtbl.find_opt ctx.env.values d.id) with
  | Some (Fn (fields, _)) -> Some (List.length fields)
  | Some (Con _ | Tuple _ | Var _ | Param _ | Error) -> Some 0
  | None -> None

(* [None] when the pattern has an error already reported, such as a wrong number of
   fields, so the match is not checked again. *)
let rec of_pattern (ctx : Ctx.t) (p : pattern) : pat option =
  match p.pat with
  | P_wildcard | P_bind _ -> Some Wild
  | P_error -> None
  | P_literal lit -> Some (Ctor (literal p lit, []))
  | P_binary _ -> Some (Ctor (unique p, []))
  | P_tuple ps -> Option.map (fun ps -> Ctor (Tuple (List.length ps), ps)) (all ctx ps)
  | P_constructor { name; args } -> (
      let args = Option.value args ~default:[] in
      match Env.def_at ctx.env name.name.span with
      | Some ({ kind = Constructor { opaque; _ }; _ } as d)
        when arity ctx d = Some (List.length args) -> (
          let ctor =
            if opaque then
              match Hashtbl.find_opt ctx.env.nodes (p.span.file, p.id) with
              | Some (_, t) -> (
                  match Ty.repr t with
                  | Con (td, _) -> Some (Only td)
                  | Tuple _ | Fn _ | Var _ | Param _ | Error -> None)
              | None -> None
            else Some (Variant d)
          in
          match (ctor, all ctx args) with
          | Some c, Some ps -> Some (Ctor (c, ps))
          | None, _ | _, None -> None)
      | Some _ | None -> None)

and all ctx ps =
  List.fold_right
    (fun p acc ->
      match (of_pattern ctx p, acc) with
      | Some x, Some xs -> Some (x :: xs)
      | None, _ | _, None -> None)
    ps (Some [])

(** {1 Showing a missing value} *)

(* A constructor as this module writes it: bare when its name is in scope, and otherwise
   through its module, as `json.Null`. *)
let constructor_name (ctx : Ctx.t) (d : Def.t) =
  let in_scope =
    d.module_path = "std/prelude" || d.module_path = ctx.m.path
    ||
    match Mori_resolve.Scope.find_value [ ctx.m.items ] d.name with
    | Some (_, defs) -> List.exists (fun (x : Def.t) -> x.id = d.id) defs
    | None -> false
  in
  if in_scope then d.name
  else
    let segments = String.split_on_char '/' d.module_path in
    List.nth segments (List.length segments - 1) ^ "." ^ d.name

let rec show ctx = function
  | Wild -> "_"
  | Ctor (Bool b, _) -> string_of_bool b
  | Ctor (Tuple _, ps) -> "(" ^ String.concat ", " (List.map (show ctx) ps) ^ ")"
  | Ctor ((Variant d | Only d), []) -> constructor_name ctx d
  | Ctor ((Variant d | Only d), ps) ->
      constructor_name ctx d ^ "(" ^ String.concat ", " (List.map (show ctx) ps) ^ ")"
  | Ctor (Lit key, _) -> Ice.fail "Coverage.show: the literal %s was given as a missing value" key

let listed = function
  | [] -> ""
  | [ a ] -> a
  | [ a; b ] -> a ^ " and " ^ b
  | many ->
      let rev = List.rev many in
      String.concat ", " (List.rev (List.tl rev)) ^ " and " ^ List.hd rev

let quoted_list ws = listed (List.map (fun w -> "`" ^ w ^ "`") ws)

(** {1 Source edits} *)

(* The spaces that start the line holding [offset]. *)
let indent_at (text : string) offset =
  let start = try String.rindex_from text (offset - 1) '\n' + 1 with Not_found -> 0 in
  let stop = ref start in
  while !stop < String.length text && (text.[!stop] = ' ' || text.[!stop] = '\t') do
    incr stop
  done;
  String.sub text start (!stop - start)

(* The whole lines from [span]'s start to its end, so deleting them leaves no blank line. *)
let lines_of (text : string) (span : Span.t) =
  let start = try String.rindex_from text (span.start - 1) '\n' + 1 with Not_found -> 0 in
  let stop =
    match String.index_from_opt text span.stop '\n' with Some i -> i + 1 | None -> span.stop
  in
  Span.make ~file:span.file ~start ~stop

let at (span : Span.t) offset = Span.make ~file:span.file ~start:offset ~stop:offset

(** {1 [match]} *)

let missing_arms (ctx : Ctx.t) ~(span : Span.t) (arms : arm list) witnesses =
  let shown = List.map (show ctx) witnesses in
  let fixes =
    match List.rev arms with
    | last :: _ ->
        let indent = indent_at ctx.m.src.text last.span.start in
        let text = String.concat "" (List.map (fun w -> "\n" ^ indent ^ w ^ " -> todo") shown) in
        [
          Diagnostic.fix "add an arm for each"
            [ Diagnostic.replace (at last.span last.span.stop) text ];
        ]
    | [] -> []
  in
  let more = if List.length witnesses >= Exhaust.limit then " and maybe more" else "" in
  Ctx.report ctx
    (Diagnostic.error Codes.non_exhaustive span
       (Printf.sprintf "`match` does not cover %s%s" (quoted_list shown) more)
       ~label:"not every value has an arm"
       ~notes:
         [ "`match` has an arm for every value (design: Data); `todo` marks one still to write" ]
       ~fixes)

let unreachable (ctx : Ctx.t) (a : arm) =
  Ctx.report ctx
    (Diagnostic.warning Codes.unreachable_arm a.pattern.span "this arm never matches"
       ~label:"the arms before it match every value it does"
       ~fixes:
         [
           Diagnostic.fix "remove the arm"
             [ Diagnostic.replace (lines_of ctx.m.src.text a.span) "" ];
         ])

(* D0019: a catch-all last arm over a variant type of this package. *)
let catch_all (ctx : Ctx.t) ty (arms : arm list) rows =
  match (List.rev arms, Ty.repr ty) with
  | ({ pattern = { pat = (P_wildcard | P_bind _) as pat; span; _ }; _ } as last) :: _, Con (d, _)
    -> (
      let project =
        match P.find_module ctx.env.prog d.module_path with Some m -> not m.std | None -> false
      in
      match Hashtbl.find_opt ctx.env.decls d.id with
      | Some { body = Variants _; _ } when project ->
          let before = List.filteri (fun i _ -> i < List.length rows - 1) rows in
          let covered =
            List.map (fun w -> show ctx (List.hd w)) (missing (signature ctx) [ ty ] before)
          in
          let text = ctx.m.src.text in
          let fixes =
            match pat with
            | P_wildcard when List.length covered < Exhaust.limit ->
                let rest = String.sub text span.stop (last.span.stop - span.stop) in
                let indent = indent_at text last.span.start in
                let arms = List.map (fun w -> w ^ rest) covered in
                [
                  Diagnostic.fix "write an arm for each"
                    [ Diagnostic.replace last.span (String.concat ("\n" ^ indent) arms) ];
                ]
            | P_wildcard | P_bind _ | P_literal _ | P_constructor _ | P_tuple _ | P_binary _
            | P_error ->
                []
          in
          Ctx.report ctx
            (Diagnostic.warning Codes.catch_all span
               (Printf.sprintf "a catch-all arm over `%s` would hide a new variant" d.name)
               ~label:("this covers " ^ quoted_list covered)
               ~notes:
                 [
                   Printf.sprintf
                     "when `%s` gains a variant, a `match` that names each one stops compiling \
                      until it handles the new one; a catch-all takes it silently (D0019)"
                     d.name;
                 ]
               ~fixes)
      | Some _ | None -> ())
  | _ :: _, (Con _ | Tuple _ | Fn _ | Var _ | Param _ | Error) | [], _ -> ()

(** Checks a [match] over a value of type [ty], once the item's types are settled. *)
let match_ (ctx : Ctx.t) ~(span : Span.t) ty (arms : arm list) =
  if not (Known.has_error (Ctx.known ctx) ty) then
    match all ctx (List.map (fun (a : arm) -> a.pattern) arms) with
    | None -> ()
    | Some pats ->
        let sigma = signature ctx in
        let rows = List.map (fun p -> [ p ]) pats in
        let redundant = ref false in
        List.iteri
          (fun i (a : arm) ->
            let before = List.filteri (fun j _ -> j < i) rows in
            if not (useful sigma [ ty ] before (List.nth rows i)) then (
              if i = List.length arms - 1 then redundant := true;
              unreachable ctx a))
          arms;
        (match missing sigma [ ty ] rows with
        | [] -> ()
        | ws -> missing_arms ctx ~span arms (List.map List.hd ws));
        if not !redundant then catch_all ctx ty arms rows

(** {1 Patterns that cannot fail (D0016)} *)

type site = Let_site of { value : expr } | Var_site | For_site | Param_site

let refutable (ctx : Ctx.t) site (p : pattern) ty =
  if not (Known.has_error (Ctx.known ctx) ty) then
    match of_pattern ctx p with
    | None -> ()
    | Some pat -> (
        match missing (signature ctx) [ ty ] [ [ pat ] ] with
        | [] -> ()
        | ws ->
            let where, fixes =
              match site with
              | Let_site { value } ->
                  ( "`let`",
                    [
                      Diagnostic.fix "write `let ... else`"
                        [
                          Diagnostic.replace (at value.span value.span.stop)
                            " else { panic(\"no match\") }";
                        ];
                    ] )
              | Var_site -> ("`var`", [])
              | For_site -> ("`for`", [])
              | Param_site -> ("a block parameter", [])
            in
            Ctx.report ctx
              (Diagnostic.error Codes.refutable p.span
                 (Printf.sprintf "%s needs a pattern that cannot fail" where)
                 ~label:
                   ("this does not match "
                   ^ quoted_list (List.map (fun w -> show ctx (List.hd w)) ws))
                 ~notes:
                   [
                     "`let`, `var`, `for` and block parameters bind names, tuples and the one \
                      constructor of a type; a pattern that can fail belongs in `match`, `if let` \
                      or `let ... else` (D0016)";
                   ]
                 ~fixes))
