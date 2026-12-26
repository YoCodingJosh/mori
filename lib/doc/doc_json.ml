(* A reference as JSON, for tools and for a site with pages of its own. docs/reference-json.md
   documents the schema, which stays stable: fields may be added, never renamed or removed. *)

open Reference

let kind_name = function
  | Type -> "type"
  | Protocol -> "protocol"
  | Actor -> "actor"
  | Function -> "function"
  | Method -> "method"
  | Message -> "message"
  | Constant -> "constant"
  | Sigil -> "sigil"
  | Implementation -> "implementation"

let role_name = function
  | Plain -> "plain"
  | Keyword -> "keyword"
  | Type_name -> "type"
  | Declared -> "name"

let string s : Yojson.Safe.t = `String s
let list f xs : Yojson.Safe.t = `List (List.map f xs)

let part p : Yojson.Safe.t =
  let target =
    match p.target with
    | Some t -> [ ("target", `Assoc [ ("module", string t.module_path); ("name", string t.name) ]) ]
    | None -> []
  in
  `Assoc ([ ("text", string p.text); ("role", string (role_name p.role)) ] @ target)

let docs ~link text : (string * Yojson.Safe.t) list =
  let example (e : Markdown.example) : Yojson.Safe.t =
    `Assoc [ ("code", string e.code); ("value", string e.value) ]
  in
  [
    ("docs", string text);
    ("html", string (Markdown.html ~link text));
    ("examples", list example (Markdown.examples text));
  ]

let rec entry ~link (e : entry) : Yojson.Safe.t =
  `Assoc
    ([
       ("kind", string (kind_name e.kind));
       ("name", string e.name);
       ("anchor", string e.anchor);
       ("signature", list part e.signature);
     ]
    @ docs ~link:(link ~from:e.anchor) e.docs
    @ [
        ("variants", list string e.variants);
        ("extends", match e.extends with Some t -> string t | None -> `Null);
        ("provided", `Bool e.provided);
        ("members", list (entry ~link) e.members);
      ])

let module_ (m : module_) : Yojson.Safe.t =
  let link = Links.within m in
  `Assoc
    ((("path", string m.path) :: docs ~link:(link ~from:"") m.docs)
    @ [ ("entries", list (entry ~link) m.entries) ])

(** The reference of the package [name] as one JSON document. *)
let text ~name ~version modules =
  Yojson.Safe.pretty_to_string
    (`Assoc
       [ ("name", string name); ("version", string version); ("modules", list module_ modules) ])
  ^ "\n"
