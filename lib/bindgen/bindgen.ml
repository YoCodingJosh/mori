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
  | "char" -> Error "`char`, which is signed on some platforms and unsigned on others"
  | "float" -> Error "`float`, and Mori's `Float` is C's `double`"
  | "_Complex" -> Error "a complex number"
  | other -> Error (Printf.sprintf "`%s`" other)

let tag_name = function Some tag -> Printf.sprintf "`%s`" tag | None -> "with no name"

(* [t] with each typedef it names replaced by its definition, except those Mori maps itself. A
   `const` on the name holds for what it stands for. *)
let rec resolve typedefs (t : P.ctype) =
  match t.shape with
  | Named n when not (List.mem_assoc n fixed) -> (
      match Hashtbl.find_opt typedefs n with
      | Some (d : P.ctype) -> resolve typedefs { d with const = d.const || t.const }
      | None -> t)
  | Named _ | Base _ | Tagged _ | Pointer _ | Array _ | Function _ -> t

(* The Mori type of a parameter ([param]) or a result of C type [t], or what [t] is when Mori
   cannot pass it. A parameter's pointer must be to `const`: C must only read through it,
   since Mori's values never change (D0054). *)
let rec value typedefs ~param (t : P.ctype) =
  let t = resolve typedefs t in
  match t.shape with
  | Named n -> (
      match List.assoc_opt n fixed with
      | Some mori -> Ok mori
      | None -> Error (Printf.sprintf "`%s`, which no header declares" n))
  | Base b -> base b
  | Tagged { keyword = "enum"; tag } -> Error (Printf.sprintf "the enum %s" (tag_name tag))
  | Tagged { keyword; tag } ->
      Error (Printf.sprintf "the %s %s, passed by value" keyword (tag_name tag))
  | Function _ -> Error "a function"
  | Pointer target | Array target -> (
      let target = resolve typedefs target in
      let element =
        match target.shape with
        | Base ("void" | "char") -> Ok "UInt8"
        (* A header does not say whether C keeps the function for later, which a Mori function
           C calls back may not be (D0121); and C gives Mori no function to call. *)
        | Function _ when param ->
            Error
              "a function pointer, which C may keep; declare it with a function type by hand if C \
               calls it only during the call (D0121)"
        | Function _ -> Error "a function pointer, which Mori cannot call"
        | Tagged { keyword; tag } ->
            Error (Printf.sprintf "a pointer to the %s %s" keyword (tag_name tag))
        | Named _ | Base _ | Pointer _ | Array _ -> value typedefs ~param target
      in
      match element with
      | Error _ as e -> e
      | Ok _ when param && not target.const ->
          Error "a pointer C may write through, and Mori's values never change"
      | Ok e -> Ok (Printf.sprintf "Ptr[%s]" e))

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

type written = { doc : string;  (** the C declaration *) line : string }
type skipped = { name : string; why : string }
type outcome = Written of written | Skipped of skipped

(* What bindgen makes of function [f]: its declaration, or why there is none. *)
let function_ typedefs (f : P.fn) =
  let skip why = Skipped { name = f.fname; why } in
  let s = f.signature in
  if f.defined then skip "the header defines it, so no library has it"
  else if f.static then skip "it is `static`, so no library has it"
  else if f.fname.[0] >= 'A' && f.fname.[0] <= 'Z' then
    skip "its name begins with a capital letter, which a Mori function's cannot"
  else if not (mori_word f.fname) then skip "its name has a character a Mori name cannot"
  else if String.starts_with ~prefix:"__" f.fname then
    skip "C reserves names that begin with `__` for its own implementation"
  else if is_keyword f.fname then skip "its name is a word Mori reserves"
  else
    match (f.asm, s.params) with
    | Some symbol, _ -> skip (Printf.sprintf "its symbol is `%s`, not its name" symbol)
    | None, None -> skip "`()` says nothing of its parameters; `(void)` would say it has none"
    | None, Some _ when s.varargs -> skip "it takes a variable number of arguments"
    | None, Some params -> (
        let rec each i taken acc = function
          | [] -> Ok (List.rev acc)
          | (p : P.param) :: rest -> (
              let name = param_name ~taken i p.name in
              match value typedefs ~param:true p.type_ with
              | Ok t -> each (i + 1) (name :: taken) ((name ^ ": " ^ t) :: acc) rest
              | Error why ->
                  let which =
                    match p.name with
                    | Some n -> Printf.sprintf "its parameter `%s`" n
                    | None -> Printf.sprintf "its parameter %d" (i + 1)
                  in
                  Error (Printf.sprintf "%s is %s" which why))
        in
        let result =
          match resolve typedefs s.result with
          | { shape = Base "void"; _ } -> Ok ""
          | t -> (
              match value typedefs ~param:false t with
              | Ok mori -> Ok (" -> " ^ mori)
              | Error why -> Error (Printf.sprintf "it returns %s" why))
        in
        match (each 0 [] [] params, result) with
        | Ok ps, Ok arrow ->
            Written
              {
                doc = f.source;
                line = Printf.sprintf "fn %s(%s)%s" f.fname (String.concat ", " ps) arrow;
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

(** The Mori declarations for the functions [preprocessed] declares in [header], its main file,
    found in the C library [library], or in C's own when [library] is [None]. *)
let write ~header ~library preprocessed =
  let main, tokens = C_lex.tokens preprocessed in
  let decls, typedefs = P.declarations tokens in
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
  let outcomes = List.map (function_ typedefs) fns in
  let written = List.filter_map (function Written w -> Some w | Skipped _ -> None) outcomes in
  let skipped = List.filter_map (function Skipped s -> Some s | Written _ -> None) outcomes in
  let b = Buffer.create 4096 in
  let from =
    match library with Some l -> Printf.sprintf "the C library `%s`" l | None -> "C's own library"
  in
  Printf.bprintf b
    "// Written by `mori bindgen` from %s (D0106): the functions it declares whose C types\n\
     // Mori can pass, found in %s.\n\n"
    header from;
  (match written with
  | [] -> Buffer.add_string b "// It declares no function Mori can call.\n"
  | _ :: _ ->
      Printf.bprintf b "extern \"C\"%s {\n"
        (match library with Some l -> Printf.sprintf " from \"%s\"" l | None -> "");
      List.iteri
        (fun i { doc; line } ->
          if i > 0 then Buffer.add_char b '\n';
          Printf.bprintf b "  /// `%s`\n  %s\n" doc line)
        written;
      Buffer.add_string b "}\n");
  if skipped <> [] || unreadable <> [] then begin
    Buffer.add_string b "\n// Not written, and why:\n";
    List.iter (fun s -> Printf.bprintf b "// - `%s`: %s\n" s.name s.why) skipped;
    List.iter
      (fun source -> Printf.bprintf b "// - a declaration bindgen could not read: `%s`\n" source)
      unreadable
  end;
  Buffer.contents b
