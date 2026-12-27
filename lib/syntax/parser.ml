(* The parser's entry point: a whole file (grammar §3). It returns a tree even for a
   file with errors, with error nodes where parsing went wrong, so a single run can
   report every problem it finds. *)

open Mori_diag
open Ast
module P = Parse_ctx
module C = Parse_common
module E = Parse_expr
module I = Parse_item

type result = {
  file : Ast.file;
  tokens : Token.t list;  (** as the parser read them, ending with Eof *)
  lex_diagnostics : Diagnostic.t list;
  parse_diagnostics : Diagnostic.t list;
  next_id : int;  (** past every node id in [file] *)
}

(* `name` in an import: lowercase or capitalized. *)
let import_name p : name option =
  match P.kind p with
  | Lower text | Upper text -> Some { text; span = (P.advance p).span }
  | _ ->
      C.expected p "a name to import";
      None

(* `import std/http`, `import std/json.Value` or `import std/http.{Request, Response}`. *)
let import p : import =
  let start = P.start_of p in
  ignore (P.advance p);
  let rec path acc =
    let acc = match C.lower_name p ~what:"a module path" with Some n -> n :: acc | None -> acc in
    if P.at p Slash && P.continues p then begin
      ignore (P.advance p);
      path acc
    end
    else List.rev acc
  in
  let path = path [] in
  let names, braces =
    if P.at p Dot && P.continues p then begin
      ignore (P.advance p);
      if P.at p Lbrace then
        let opener = (P.advance p).span in
        ( Some (List.filter_map Fun.id (fst (C.delimited p ~opener ~close:Token.Rbrace import_name))),
          true )
      else (Some (Option.to_list (import_name p)), false)
    end
    else (None, false)
  in
  { path; names; braces; span = P.span_from p start; id = P.fresh_id p }

let misplaced_header p span message =
  P.report p (Diagnostic.error Codes.misplaced_header span message)

let statement_in_module p (s : stmt) =
  P.report p
    (Diagnostic.error Codes.statement_in_module s.span
       "a module holds only items; this statement belongs in a function"
       ~notes:[ "a file without a `module` header is a script, which may hold statements" ])

let stray_closer p =
  let t = P.advance p in
  P.report p
    (Diagnostic.error Codes.unexpected_token t.span
       (Printf.sprintf "unexpected %s, which closes nothing" (C.describe t)))

(* The items, statements and imports after the module header, in source order. *)
let top_level p ~is_module =
  let rec loop imports top ~seen_code =
    let before = p.P.pos in
    P.begin_statement p;
    match P.kind p with
    | Eof -> (List.rev imports, List.rev top)
    | Keyword Import ->
        let i = import p in
        if seen_code then misplaced_header p i.span "imports come before items and statements";
        next (i :: imports) top ~seen_code ~before
    | Keyword Module ->
        let t = P.advance p in
        ignore (C.upper_name p ~what:"a module name");
        misplaced_header p (P.span_from p t.span.start) "the `module` header must come first";
        next imports top ~seen_code ~before
    | Punct (Rbrace | Rparen | Rbracket) ->
        stray_closer p;
        next imports top ~seen_code ~before
    | Keyword Pub when not (I.starts_item p) ->
        I.misplaced_pub p (P.advance p).span;
        next imports top ~seen_code ~before
    | _ when I.starts_item p ->
        let item = I.item p in
        if p.P.recovering then C.skip_line p;
        P.synced p;
        next imports (Top_item item :: top) ~seen_code:true ~before
    | _ ->
        let first = P.peek p in
        let s = E.statement p in
        if is_module then statement_in_module p s;
        E.end_statement p ~first;
        next imports (Top_stmt s :: top) ~seen_code:true ~before
  and next imports top ~seen_code ~before =
    if p.P.pos = before then ignore (P.advance p);
    loop imports top ~seen_code
  in
  loop [] [] ~seen_code:false

let file_of p =
  let module_docs, module_name =
    if P.at_keyword p Module then begin
      let docs = Parse_item.docs_of p in
      ignore (P.advance p);
      (docs, C.upper_name p ~what:"a module name")
    end
    else ([], None)
  in
  let imports, top = top_level p ~is_module:(Option.is_some module_name) in
  let eof = P.peek p in
  {
    module_docs;
    module_name;
    imports;
    top;
    span = P.span p 0 (String.length p.P.src.text);
    end_comments = eof.comments;
  }

(* `MAX_SIZE` and `MaxSize` as Mori writes a value's name: `max_size`. *)
let in_lowercase name =
  let is_lower c = (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') in
  let word i c =
    let starts = i > 0 && Char.lowercase_ascii c <> c && is_lower name.[i - 1] in
    (if starts then "_" else "") ^ String.make 1 (Char.lowercase_ascii c)
  in
  String.concat "" (List.mapi word (List.of_seq (String.to_seq name)))

(* `const MAX = 3`, as most languages write it. Every use needs the new name too, so this waits
   for the whole file: one fix then renames them all, and Resolve takes the uses as they are. *)
let capitalized_constant p (tokens : Token.t list) (name : name) =
  let lower = in_lowercase name.text in
  let uses =
    List.filter_map
      (fun (t : Token.t) ->
        match t.kind with Upper text when text = name.text -> Some t.span | _ -> None)
      tokens
  in
  let taken =
    List.exists
      (fun (t : Token.t) -> match t.kind with Lower text -> text = lower | _ -> false)
      tokens
    || Option.is_some (Token.keyword_of_string lower)
  in
  let fixes =
    if taken then []
    else
      [
        Diagnostic.fix
          (Printf.sprintf "name it `%s`" lower)
          (List.map (fun span -> Diagnostic.replace span lower) uses);
      ]
  in
  P.report p
    (Diagnostic.error Codes.unexpected_token name.span
       (Printf.sprintf "a constant's name starts with a lowercase letter, found `%s`" name.text)
       ~notes:[ "a capitalized name is a type or a constructor" ]
       ~fixes)

(** Parses [src]. *)
let parse (src : Source.t) =
  let p = P.make src in
  let file = file_of p in
  let tokens, lex_diagnostics = P.tokens p in
  List.iter (capitalized_constant p tokens) p.capitalized;
  { file; tokens; lex_diagnostics; parse_diagnostics = P.diagnostics p; next_id = p.next_id }

(** Every diagnostic, lexical and syntactic, in file order. *)
let diagnostics r = Diagnostic.sort (r.lex_diagnostics @ r.parse_diagnostics)
