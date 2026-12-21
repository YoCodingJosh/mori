(* The declarations of a preprocessed C header: enough of C's declaration syntax to read each
   function's type, each typedef, which later declarations may use, and each struct's fields
   (D0118). A declaration this cannot read is kept as unreadable, so bindgen can list it, and
   the rest still parse. *)

module T = C_lex

type ctype = { shape : shape; const : bool }

and shape =
  | Base of string  (** a type C names with keywords: `unsigned long`, `char`, `void` *)
  | Named of string  (** a typedef's name *)
  | Tagged of { keyword : string; tag : string option; body : body option }
      (** a struct, union or enum, with its fields where this defines it *)
  | Pointer of ctype
  | Array of ctype
  | Function of signature

and signature = {
  result : ctype;
  params : param list option;
      (** [None] for `()`, which before C23 says nothing about the parameters *)
  varargs : bool;
}

and param = { name : string option; type_ : ctype }

and body = { fields : field list; text : string  (** as the header writes it, on one line *) }
(** A struct's or union's definition. *)

and field = {
  field_name : string option;  (** [None] for an anonymous struct or union inside *)
  field_type : ctype;
  bits : bool;  (** whether it is a bitfield *)
}

type fn = {
  fname : string;
  signature : signature;
  defined : bool;  (** whether the header gives its body *)
  static : bool;
  asm : string option;  (** the symbol an `asm` label names instead *)
  file : string;
  source : string;  (** its declaration, as the preprocessor left it *)
}

type decl =
  | Fn of fn
  | Unreadable of { file : string; source : string }
  | Other  (** a typedef, a variable, or a struct's or enum's definition *)

(* A declaration that does not parse, caught where it began. *)
exception Cannot_read

type state = {
  tokens : T.t array;
  mutable at : int;
  stop : int;
  typedefs : (string, ctype) Hashtbl.t;
  bodies : (string, body) Hashtbl.t;  (** each struct's and union's by tag, as `struct point` *)
}

let peek st = if st.at < st.stop then Some st.tokens.(st.at) else None
let peek_at st k = if st.at + k < st.stop then Some st.tokens.(st.at + k) else None
let advance st = st.at <- st.at + 1
let at_end st = st.at >= st.stop

let is st text =
  match peek st with
  | Some t -> t.text = text && (t.kind = T.Punct || t.kind = T.Word)
  | None -> false

let expect st text = if is st text then advance st else raise Cannot_read

(* Skips the group that starts at the current token, [opening], through its [closing]. *)
let skip_group st opening closing =
  let rec go depth =
    match peek st with
    | None -> raise Cannot_read
    | Some t when t.kind = T.Punct && t.text = closing ->
        advance st;
        if depth > 1 then go (depth - 1)
    | Some t when t.kind = T.Punct && t.text = opening ->
        advance st;
        go (depth + 1)
    | Some _ ->
        advance st;
        go depth
  in
  expect st opening;
  go 1

let base_words =
  [
    "void";
    "char";
    "short";
    "int";
    "long";
    "float";
    "double";
    "signed";
    "unsigned";
    "_Bool";
    "_Complex";
  ]

let ignored_words = [ "extern"; "register"; "auto"; "_Thread_local"; "__thread"; "volatile" ]

(* The one name C's keywords give a type: `long unsigned int` is `unsigned long`. *)
let base_name words =
  let has w = List.mem w words in
  let longs = List.length (List.filter (( = ) "long") words) in
  let sign plain = if has "unsigned" then "unsigned " ^ plain else plain in
  if has "_Complex" then "_Complex"
  else if has "void" then "void"
  else if has "_Bool" then "_Bool"
  else if has "float" then "float"
  else if has "double" then if longs > 0 then "long double" else "double"
  else if has "char" then
    if has "unsigned" then "unsigned char" else if has "signed" then "signed char" else "char"
  else if has "short" then sign "short"
  else if longs = 1 then sign "long"
  else if longs >= 2 then sign "long long"
  else sign "int"

(* A declaration as the header writes it, on one line, without `extern` or an `asm` label:
   `uLong crc32(uLong crc, const Bytef *buf, uInt len)`. *)
let render (tokens : T.t list) =
  let tokens = List.filter (fun (t : T.t) -> t.kind <> T.Asm_label && t.text <> "extern") tokens in
  let b = Buffer.create 80 in
  let rec go prev = function
    | [] -> ()
    | (t : T.t) :: rest ->
        let glued =
          match prev with
          | None -> true
          | Some (p : T.t) -> (
              p.text = "(" || p.text = "[" || p.text = "*"
              ||
              match t.text with
              | "," | ")" | "]" | ";" | "[" -> true
              | "(" -> (
                  (p.kind = T.Word || p.text = ")")
                  && match rest with n :: _ -> n.text <> "*" | [] -> true)
              | _ -> false)
        in
        if not glued then Buffer.add_char b ' ';
        Buffer.add_string b t.text;
        go (Some t) rest
  in
  go None tokens;
  Buffer.contents b

type specifiers = {
  typedef : bool;
  static : bool;
  const : bool;
  base : string list;
  named : shape option;
}

let no_specifiers = { typedef = false; static = false; const = false; base = []; named = None }

let rec skip_qualifiers st =
  if is st "const" || is st "volatile" then (
    advance st;
    skip_qualifiers st)

type suffix = Array_suffix | Function_suffix of (param list option * bool)

(* The specifiers before a declarator: storage, qualifiers and the type. A word where no type
   has been given yet names one, as a typedef must. A struct's or union's fields are read where
   it is defined; an enum's body is skipped. *)
let rec specifiers st s =
  match peek st with
  | Some ({ kind = T.Word; _ } as t) -> (
      let next s =
        advance st;
        specifiers st s
      in
      match t.text with
      | "typedef" -> next { s with typedef = true }
      | "static" -> next { s with static = true }
      | "inline" -> next s
      | "const" -> next { s with const = true }
      | w when List.mem w ignored_words -> next s
      | w when List.mem w base_words -> next { s with base = w :: s.base }
      | ("struct" | "union" | "enum") as keyword ->
          let from = st.at in
          advance st;
          let tag =
            match peek st with
            | Some ({ kind = T.Word; _ } as t) ->
                advance st;
                Some t.text
            | Some _ | None -> None
          in
          let body =
            if not (is st "{") then None
            else if keyword = "enum" then (
              skip_group st "{" "}";
              None)
            else begin
              advance st;
              let fields = fields st [] in
              let text = render (Array.to_list (Array.sub st.tokens from (st.at - from))) in
              let body = { fields; text } in
              Option.iter (fun tag -> Hashtbl.replace st.bodies (keyword ^ " " ^ tag) body) tag;
              Some body
            end
          in
          specifiers st { s with named = Some (Tagged { keyword; tag; body }) }
      | w when s.base = [] && s.named = None -> next { s with named = Some (Named w) }
      | _ -> s)
  | Some _ | None -> s

(* A struct's fields after its `{`, through its `}`. A bitfield's width is skipped. *)
and fields st acc =
  if is st "}" then begin
    advance st;
    List.rev acc
  end
  else
    let base = specified (specifiers st no_specifiers) in
    if is st ";" then begin
      advance st;
      fields st ({ field_name = None; field_type = base; bits = false } :: acc)
    end
    else
      let rec each acc =
        let name, build = declarator st in
        let bits = is st ":" in
        if bits then begin
          advance st;
          while not (is st "," || is st ";" || at_end st) do
            advance st
          done
        end;
        let acc = { field_name = name; field_type = build base; bits } :: acc in
        if is st "," then begin
          advance st;
          each acc
        end
        else begin
          expect st ";";
          acc
        end
      in
      fields st (each acc)

and specified s =
  match (s.named, s.base) with
  | Some shape, [] -> { shape; const = s.const }
  | None, (_ :: _ as words) -> { shape = Base (base_name words); const = s.const }
  | None, [] | Some _, _ :: _ -> raise Cannot_read

(* A declarator: the name it declares, if any, and how it makes the declared type from the
   specifiers' one. In `const char *names[4]`, `names` is an array of pointers to `const char`.
   A declarator in parentheses, as a function pointer's is, applies after the suffixes that
   follow it. *)
and declarator st : string option * (ctype -> ctype) =
  if is st "*" then begin
    advance st;
    let const = is st "const" in
    skip_qualifiers st;
    let name, build = declarator st in
    (name, fun base -> build { shape = Pointer base; const })
  end
  else direct st

and direct st =
  let name, inner =
    match peek st with
    | Some ({ kind = T.Word; _ } as t) ->
        advance st;
        (Some t.text, Fun.id)
    | Some t when t.kind = T.Punct && t.text = "(" && nested st ->
        advance st;
        let r = declarator st in
        expect st ")";
        r
    | Some _ | None -> (None, Fun.id)
  in
  let suffixes = suffixes st [] in
  (name, fun base -> inner (List.fold_right apply suffixes base))

(* Whether the `(` here starts a declarator in parentheses, as a function pointer's does,
   rather than the parameters of an unnamed function, as in `int (int)`. *)
and nested st =
  match peek_at st 1 with
  | Some t when t.kind = T.Punct -> t.text = "*" || t.text = "(" || t.text = "^"
  | Some t when t.kind = T.Word ->
      not
        (List.mem t.text base_words || List.mem t.text ignored_words
        || List.mem t.text [ "const"; "struct"; "union"; "enum"; "void" ]
        || Hashtbl.mem st.typedefs t.text)
  | Some _ | None -> false

and suffixes st acc =
  if is st "(" then begin
    advance st;
    let p = params st in
    suffixes st (Function_suffix p :: acc)
  end
  else if is st "[" then begin
    skip_group st "[" "]";
    suffixes st (Array_suffix :: acc)
  end
  else List.rev acc

and apply suffix result =
  match suffix with
  | Array_suffix -> { shape = Array result; const = false }
  | Function_suffix (params, varargs) ->
      { shape = Function { result; params; varargs }; const = false }

(* The parameters after a function's `(`, through its `)`. *)
and params st =
  if is st ")" then (
    advance st;
    (None, false))
  else if is st "void" && Option.map (fun (t : T.t) -> t.text) (peek_at st 1) = Some ")" then begin
    advance st;
    advance st;
    (Some [], false)
  end
  else
    let rec more acc =
      if is st "..." then begin
        advance st;
        expect st ")";
        (Some (List.rev acc), true)
      end
      else
        let s = specifiers st no_specifiers in
        let base = specified s in
        let name, build = declarator st in
        let acc = { name; type_ = build base } :: acc in
        if is st "," then (
          advance st;
          more acc)
        else begin
          expect st ")";
          (Some (List.rev acc), false)
        end
    in
    more []

(* Skips a declarator's initializer, up to the next `,` or the end, outside any brackets. *)
let skip_initializer st =
  let rec go depth =
    match peek st with
    | None -> ()
    | Some t when t.kind = T.Punct && depth = 0 && t.text = "," -> ()
    | Some t when t.kind = T.Punct && List.mem t.text [ "("; "["; "{" ] ->
        advance st;
        go (depth + 1)
    | Some t when t.kind = T.Punct && List.mem t.text [ ")"; "]"; "}" ] ->
        advance st;
        go (depth - 1)
    | Some _ ->
        advance st;
        go depth
  in
  go 0

(* The declarations in tokens [start] to [stop], one C declaration that ended at a `;` or,
   when [defined], before a function's body. *)
let declaration typedefs bodies tokens ~start ~stop ~defined =
  let st = { tokens; at = start; stop; typedefs; bodies } in
  let file = if start < stop then tokens.(start).file else "" in
  let slice a b = Array.to_list (Array.sub tokens a (b - a)) in
  let source () = render (slice start stop) in
  try
    if is st "_Static_assert" || is st "static_assert" || at_end st then [ Other ]
    else
      let s = specifiers st no_specifiers in
      if at_end st then [ Other ]
      else
        let base = specified s in
        let specified_to = st.at in
        let rec declarators acc =
          let from = st.at in
          let name, build = declarator st in
          (* This declarator's own declaration, as if it were the only one. *)
          let own = render (slice start specified_to @ slice from st.at) in
          let asm =
            match peek st with
            | Some ({ kind = T.Asm_label; _ } as t) ->
                advance st;
                Some t.text
            | Some _ | None -> None
          in
          if is st "=" then skip_initializer st;
          let t = build base in
          let decl =
            match (name, t.shape) with
            | Some n, _ when s.typedef ->
                Hashtbl.replace typedefs n t;
                Other
            | Some fname, Function signature ->
                Fn { fname; signature; defined; static = s.static; asm; file; source = own }
            | Some _, (Base _ | Named _ | Tagged _ | Pointer _ | Array _) | None, _ -> Other
          in
          if is st "," then (
            advance st;
            declarators (decl :: acc))
          else if at_end st then List.rev (decl :: acc)
          else raise Cannot_read
        in
        declarators []
  with Cannot_read -> [ Unreadable { file; source = source () } ]

(** Each declaration in a header's tokens, in order, its typedefs, and its structs' and unions'
    definitions by tag, as `struct point`. A function's body is skipped, and an `asm` label is read
    where a declarator ends. *)
let declarations (tokens : T.t list) =
  let tokens = Array.of_list tokens in
  let n = Array.length tokens in
  let typedefs = Hashtbl.create 256 in
  let bodies = Hashtbl.create 64 in
  let rec go start i depth acc =
    if i >= n then List.rev acc
    else
      let t = tokens.(i) in
      let punct text = t.kind = T.Punct && t.text = text in
      if depth = 0 && punct ";" then
        go (i + 1) (i + 1) 0
          (List.rev_append (declaration typedefs bodies tokens ~start ~stop:i ~defined:false) acc)
      else if depth = 0 && punct "{" && i > start && tokens.(i - 1).text = ")" then
        (* A function's body: skip it, through its closing brace. *)
        let rec close j d =
          if j >= n then n
          else if tokens.(j).kind = T.Punct && tokens.(j).text = "{" then close (j + 1) (d + 1)
          else if tokens.(j).kind = T.Punct && tokens.(j).text = "}" then
            if d = 1 then j + 1 else close (j + 1) (d - 1)
          else close (j + 1) d
        in
        let after = close i 0 in
        go after after 0
          (List.rev_append (declaration typedefs bodies tokens ~start ~stop:i ~defined:true) acc)
      else if punct "(" || punct "[" || punct "{" then go start (i + 1) (depth + 1) acc
      else if punct ")" || punct "]" || punct "}" then go start (i + 1) (max 0 (depth - 1)) acc
      else go start (i + 1) depth acc
  in
  (go 0 0 0 [], typedefs, bodies)
