(* `mori bindgen`: an `extern "C"` block for the functions a C header declares, from the
   header as the preprocessor leaves it (D0106). A function is written when Mori can pass each
   of its C types as D0104 settles them; the others are listed after the block with why. Only
   the header's own functions are written: those of the headers it includes, such as
   `stdio.h`, belong to other libraries. Its typedefs are followed wherever they are. *)

module P = C_parse

(* Typedef names Mori maps itself, whose definitions differ by platform. *)
let fixed =
  [
    ("int8_t", "Int8");
    ("int16_t", "Int16");
    ("int32_t", "Int32");
    ("int64_t", "Int64");
    ("uint8_t", "UInt8");
    ("uint16_t", "UInt16");
    ("uint32_t", "UInt32");
    ("uint64_t", "UInt64");
    ("size_t", "CSize");
    ("bool", "Bool");
  ]

(* The Mori type for a type C names with keywords, or what it is when there is none. `short`
   and `long long` are 16 and 64 bits on every platform Mori builds for. *)
let base = function
  | "_Bool" -> Ok "Bool"
  | "signed char" -> Ok "Int8"
  | "unsigned char" -> Ok "UInt8"
  | "short" -> Ok "Int16"
  | "unsigned short" -> Ok "UInt16"
  | "int" -> Ok "CInt"
  | "unsigned int" -> Ok "CUInt"
  | "long" -> Ok "CLong"
  | "unsigned long" -> Ok "CULong"
  | "long long" -> Ok "Int64"
  | "unsigned long long" -> Ok "UInt64"
  | "double" -> Ok "Float"
  | "float" -> Ok "CFloat"
  | "char" -> Error "`char`, which is signed on some platforms and unsigned on others"
  | "_Complex" -> Error "a complex number"
  | other -> Error (Printf.sprintf "`%s`" other)

let tag_name = function Some tag -> Printf.sprintf "`%s`" tag | None -> "with no name"
let is_keyword w = Option.is_some (Mori_syntax.Token.keyword_of_string w)

let mori_word w =
  w <> ""
  && (match w.[0] with 'a' .. 'z' | '_' -> true | _ -> false)
  && String.for_all (function 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_' -> true | _ -> false) w

(* A parameter's Mori name: the C name without the leading underscores system headers use,
   its first letter lowercase, and a `_` after a word Mori reserves. Calls label the arguments
   after the first with these names (D0007), so each is unique. An unnamed parameter is
   `arg` and its position. *)
let param_name ~taken i (name : string option) =
  let numbered = Printf.sprintf "arg%d" (i + 1) in
  let plain =
    match name with
    | Some n ->
        let rec strip j = if j < String.length n && n.[j] = '_' then strip (j + 1) else j in
        let n = String.sub n (strip 0) (String.length n - strip 0) in
        let n = String.uncapitalize_ascii n in
        if mori_word n then if is_keyword n then n ^ "_" else n else numbered
    | None -> numbered
  in
  if List.mem plain taken then plain ^ string_of_int (i + 1) else plain

(* What bindgen knows of a header: its typedefs and its structs' definitions, the typedef that
   names each tagged struct, and what it has made of each struct it met, by Mori name. *)
type env = {
  typedefs : (string, P.ctype) Hashtbl.t;
  bodies : (string, P.body) Hashtbl.t;
  names : (string, string) Hashtbl.t;  (** `struct point` to the typedef naming it *)
  structs : (string, made) Hashtbl.t;
}

(* A struct's declaration, or why it has none. One still being made, which a field reaches
   through a pointer to itself, is taken to have one. *)
and made = Making | Made of (struct_ * string list, string) result
and struct_ = { mori : string; doc : string; fields : string list  (** as [name: Type] *) }

(* [t] with each typedef it names replaced by its definition, except those Mori maps itself, and
   the last typedef it went through, which names a struct that has no tag. A `const` on the name
   holds for what it stands for. *)
let rec resolve ?via env (t : P.ctype) =
  match t.shape with
  | Named n when not (List.mem_assoc n fixed) -> (
      match Hashtbl.find_opt env.typedefs n with
      | Some (d : P.ctype) -> resolve ~via:n env { d with const = d.const || t.const }
      | None -> (t, via))
  | Named _ | Base _ | Tagged _ | Pointer _ | Array _ | Function _ -> (t, via)

(* A Mori type name for a C struct's: a typedef's, or its tag's, capitalized. *)
let type_name name =
  let n = String.capitalize_ascii name in
  if
    n <> ""
    && n.[0] >= 'A'
    && n.[0] <= 'Z'
    && String.for_all (function 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '_' -> true | _ -> false) n
  then Some n
  else None

(* The Mori type of a parameter ([param]), a result or a struct's field of C type [t], and the
   structs it uses, or what [t] is when Mori cannot pass it. A parameter's pointer must be to
   `const`: Mori's values never change, though a `var` parameter, which bindgen cannot tell
   from a header, may take what C writes (D0054, D0120). *)
let rec value env ~param (t : P.ctype) =
  let t, via = resolve env t in
  match t.shape with
  | Named n -> (
      match List.assoc_opt n fixed with
      | Some mori -> Ok (mori, [])
      | None -> Error (Printf.sprintf "`%s`, which no header declares" n))
  | Base b -> Result.map (fun m -> (m, [])) (base b)
  | Tagged { keyword = "struct"; tag; body } -> struct_type env ~via tag body
  | Tagged { keyword = "enum"; tag; _ } -> Error (Printf.sprintf "the enum %s" (tag_name tag))
  | Tagged { keyword; tag; _ } ->
      Error (Printf.sprintf "the %s %s, passed by value" keyword (tag_name tag))
  (* A header does not say whether C keeps the function for later, which a Mori function C
     calls back may not be (D0121); and C gives Mori no function to call. *)
  | Function _ -> Error "a function"
  | Pointer target | Array target -> (
      let target', _ = resolve env target in
      let element =
        match target'.shape with
        | Base ("void" | "char") -> Ok ("UInt8", [])
        | Function _ when param ->
            Error
              "a function pointer, which C may keep; declare it with a function type by hand if C \
               calls it only during the call (D0121)"
        | Function _ -> Error "a function pointer, which Mori cannot call"
        | Tagged { keyword = "struct"; _ } -> (
            match value env ~param:false target with
            | Ok _ as ok -> ok
            | Error why -> Error ("a pointer to " ^ why))
        | Tagged { keyword; tag; _ } ->
            Error (Printf.sprintf "a pointer to the %s %s" keyword (tag_name tag))
        | Named _ | Base _ | Pointer _ | Array _ -> value env ~param target
      in
      match element with
      | Error _ as e -> e
      | Ok _ when param && not target'.const ->
          Error
            "a pointer C may write through; declare it `var` by hand if C writes one value there \
             (D0120)"
      | Ok (e, uses) -> Ok (Printf.sprintf "Ptr[%s]" e, uses))

(* The struct [tag] or [via] names, which Mori takes by value as a record (D0118). *)
and struct_type env ~via tag body =
  let found =
    match tag with Some t -> Hashtbl.find_opt env.bodies ("struct " ^ t) | None -> None
  in
  let name =
    match (via, tag) with
    | Some n, _ -> Some n
    | None, Some t -> Some (Option.value (Hashtbl.find_opt env.names ("struct " ^ t)) ~default:t)
    | None, None -> None
  in
  match (Option.bind name type_name, match body with Some b -> Some b | None -> found) with
  | None, _ -> Error (Printf.sprintf "the struct %s, which has no Mori name" (tag_name tag))
  | Some _, None ->
      Error (Printf.sprintf "the struct %s, which the header does not define" (tag_name tag))
  | Some mori, Some body -> (
      match struct_ env mori body with
      | Ok _ -> Ok (mori, [ mori ])
      | Error why -> Error (Printf.sprintf "the struct `%s`, whose %s" mori why))

(* What bindgen makes of the struct it calls [mori], defined by [body]: its fields and the
   structs they use, or why it has no declaration. *)
and struct_ env mori (body : P.body) =
  match Hashtbl.find_opt env.structs mori with
  | Some Making -> Ok ({ mori; doc = body.text; fields = [] }, [])
  | Some (Made m) -> m
  | None ->
      Hashtbl.replace env.structs mori Making;
      let rec each i taken acc uses = function
        | [] -> Ok ({ mori; doc = body.text; fields = List.rev acc }, uses)
        | (f : P.field) :: rest -> (
            match f.field_name with
            | None -> Error "fields include a struct or union with no name"
            | Some n when f.bits -> Error (Printf.sprintf "field `%s` is a bitfield" n)
            | Some n -> (
                let name = param_name ~taken i (Some n) in
                let t, _ = resolve env f.field_type in
                let mapped =
                  match t.shape with
                  | Array _ -> Error "an array"
                  | Named _ | Base _ | Tagged _ | Pointer _ | Function _ ->
                      value env ~param:false f.field_type
                in
                match mapped with
                | Ok (t, more) ->
                    each (i + 1) (name :: taken) ((name ^ ": " ^ t) :: acc) (uses @ more) rest
                | Error why -> Error (Printf.sprintf "field `%s` is %s" n why)))
      in
      let m = each 0 [] [] [] body.fields in
      Hashtbl.replace env.structs mori (Made m);
      m

(* A C function's name in Mori's snake case: a word starts at a capital after a small letter,
   and at the last of a run of capitals or digits before a small letter, so `InitWindow` is
   `init_window`, `DrawFPS` `draw_fps` and `Vector2Add` `vector2_add` (D0119). *)
let snake name =
  let n = String.length name in
  let b = Buffer.create (n + 4) in
  let upper c = c >= 'A' && c <= 'Z' and lower c = c >= 'a' && c <= 'z' in
  let digit c = c >= '0' && c <= '9' in
  String.iteri
    (fun i c ->
      (if upper c && i > 0 then
         let prev = name.[i - 1] in
         let before_small = i + 1 < n && lower name.[i + 1] in
         if lower prev || ((upper prev || digit prev) && before_small) then Buffer.add_char b '_');
      Buffer.add_char b (Char.lowercase_ascii c))
    name;
  Buffer.contents b

(* The Mori name of the C function [name], and the symbol `= "..."` binds when they differ. *)
let mori_name name =
  let s = snake name in
  let s = if is_keyword s then s ^ "_" else s in
  (s, if s = name then None else Some name)

type written = {
  doc : string;  (** the C declaration *)
  line : string;
  uses : string list;  (** the structs its types name, by Mori name *)
}

type skipped = { name : string; why : string }
type outcome = Written of written | Skipped of skipped

(* What bindgen makes of function [f]: its declaration, or why there is none. *)
let function_ env (f : P.fn) =
  let skip why = Skipped { name = f.fname; why } in
  let s = f.signature in
  let mori, symbol = mori_name f.fname in
  if f.defined then skip "the header defines it, so no library has it"
  else if f.static then skip "it is `static`, so no library has it"
  else if not (mori_word mori) then skip "its name has a character a Mori name cannot"
  else if String.starts_with ~prefix:"__" f.fname then
    skip "C reserves names that begin with `__` for its own implementation"
  else
    match (f.asm, s.params) with
    | Some symbol, _ -> skip (Printf.sprintf "its symbol is `%s`, not its name" symbol)
    | None, None -> skip "`()` says nothing of its parameters; `(void)` would say it has none"
    | None, Some _ when s.varargs -> skip "it takes a variable number of arguments"
    | None, Some params -> (
        let rec each i taken acc uses = function
          | [] -> Ok (List.rev acc, uses)
          | (p : P.param) :: rest -> (
              let name = param_name ~taken i p.name in
              match value env ~param:true p.type_ with
              | Ok (t, more) ->
                  each (i + 1) (name :: taken) ((name ^ ": " ^ t) :: acc) (uses @ more) rest
              | Error why ->
                  let which =
                    match p.name with
                    | Some n -> Printf.sprintf "its parameter `%s`" n
                    | None -> Printf.sprintf "its parameter %d" (i + 1)
                  in
                  Error (Printf.sprintf "%s is %s" which why))
        in
        let result =
          match resolve env s.result with
          | { shape = Base "void"; _ }, _ -> Ok ("", [])
          | _ -> (
              match value env ~param:false s.result with
              | Ok (mori, uses) -> Ok (" -> " ^ mori, uses)
              | Error why -> Error (Printf.sprintf "it returns %s" why))
        in
        match (each 0 [] [] [] params, result) with
        | Ok (ps, uses), Ok (arrow, more) ->
            Written
              {
                doc = f.source;
                line =
                  Printf.sprintf "fn %s(%s)%s%s" mori (String.concat ", " ps) arrow
                    (match symbol with Some c -> Printf.sprintf " = \"%s\"" c | None -> "");
                uses = uses @ more;
              }
        | Error why, _ | Ok _, Error why -> skip why)

(* The first declaration of each function, so one declared twice is written once. *)
let first_of_each fns =
  let seen = Hashtbl.create 64 in
  List.filter
    (fun (f : P.fn) ->
      if Hashtbl.mem seen f.fname then false
      else begin
        Hashtbl.replace seen f.fname ();
        true
      end)
    fns

(* The second of two functions with one Mori name is not written (D0119). *)
let distinct outcomes =
  let taken = Hashtbl.create 64 in
  List.map
    (fun (o, (f : P.fn)) ->
      match o with
      | Written _ -> (
          let mori, _ = mori_name f.fname in
          match Hashtbl.find_opt taken mori with
          | Some first ->
              Skipped
                {
                  name = f.fname;
                  why = Printf.sprintf "its Mori name `%s` is `%s`'s already" mori first;
                }
          | None ->
              Hashtbl.replace taken mori f.fname;
              o)
      | Skipped _ -> o)
    outcomes

(* The structs [written] use and those they hold, each after those it holds (D0118). *)
let structs_of env written =
  let seen = Hashtbl.create 16 in
  let order = ref [] in
  let rec visit mori =
    if not (Hashtbl.mem seen mori) then begin
      Hashtbl.replace seen mori ();
      match Hashtbl.find_opt env.structs mori with
      | Some (Made (Ok (s, uses))) ->
          List.iter visit uses;
          order := s :: !order
      | Some (Made (Error _) | Making) | None -> ()
    end
  in
  List.iter (fun w -> List.iter visit w.uses) written;
  List.rev !order

(* The typedef naming each tagged struct, as `typedef struct point Point` names `struct point`.
   Of several, the one spelled as the tag is, then the first in order. *)
let struct_names typedefs =
  let names = Hashtbl.create 64 in
  let candidates =
    Hashtbl.fold
      (fun n (d : P.ctype) acc ->
        match d.shape with
        | Tagged { keyword = "struct"; tag = Some t; _ } -> (t, n) :: acc
        | Tagged _ | Named _ | Base _ | Pointer _ | Array _ | Function _ -> acc)
      typedefs []
  in
  let rank (t, n) = ((if String.lowercase_ascii n = String.lowercase_ascii t then 0 else 1), n) in
  List.iter
    (fun (t, n) ->
      let key = "struct " ^ t in
      match Hashtbl.find_opt names key with
      | Some m when compare (rank (t, m)) (rank (t, n)) <= 0 -> ()
      | Some _ | None -> Hashtbl.replace names key n)
    candidates;
  names

(** The Mori declarations for the functions [preprocessed] declares in [header], its main file,
    found in the C library [library], or in C's own when [library] is [None], and the structs they
    use. *)
let write ~header ~library preprocessed =
  let main, tokens = C_lex.tokens preprocessed in
  let decls, typedefs, bodies = P.declarations tokens in
  let env = { typedefs; bodies; names = struct_names typedefs; structs = Hashtbl.create 64 } in
  let own file = match main with Some m -> file = m | None -> true in
  let fns =
    first_of_each
      (List.filter_map
         (function P.Fn f when own f.file -> Some f | P.Fn _ | P.Unreadable _ | P.Other -> None)
         decls)
  in
  let unreadable =
    List.filter_map
      (function
        | P.Unreadable u when own u.file -> Some u.source
        | P.Unreadable _ | P.Fn _ | P.Other -> None)
      decls
  in
  let outcomes = distinct (List.map (fun f -> (function_ env f, f)) fns) in
  let written = List.filter_map (function Written w -> Some w | Skipped _ -> None) outcomes in
  let skipped = List.filter_map (function Skipped s -> Some s | Written _ -> None) outcomes in
  let structs = structs_of env written in
  let b = Buffer.create 4096 in
  let from =
    match library with Some l -> Printf.sprintf "the C library `%s`" l | None -> "C's own library"
  in
  Printf.bprintf b
    "// Written by `mori bindgen` from %s (D0106): the functions it declares whose C types\n\
     // Mori can pass, found in %s, and the structs they use.\n\n"
    header from;
  (match written with
  | [] -> Buffer.add_string b "// It declares no function Mori can call.\n"
  | _ :: _ ->
      Printf.bprintf b "extern \"C\"%s {\n"
        (match library with Some l -> Printf.sprintf " from \"%s\"" l | None -> "");
      let items =
        List.map
          (fun (s : struct_) ->
            (s.doc, Printf.sprintf "type %s = { %s }" s.mori (String.concat ", " s.fields)))
          structs
        @ List.map (fun (w : written) -> (w.doc, w.line)) written
      in
      List.iteri
        (fun i (doc, line) ->
          if i > 0 then Buffer.add_char b '\n';
          Printf.bprintf b "  /// `%s`\n  %s\n" doc line)
        items;
      Buffer.add_string b "}\n");
  if skipped <> [] || unreadable <> [] then begin
    Buffer.add_string b "\n// Not written, and why:\n";
    List.iter (fun s -> Printf.bprintf b "// - `%s`: %s\n" s.name s.why) skipped;
    List.iter
      (fun source -> Printf.bprintf b "// - a declaration bindgen could not read: `%s`\n" source)
      unreadable
  end;
  Buffer.contents b
