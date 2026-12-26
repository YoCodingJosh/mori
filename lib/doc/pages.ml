(* A reference as a folder of HTML pages: one for each module, and a front page that lists them.
   They need no server and no network, so they work where they are written. The search reads
   `names.js`, a script rather than JSON, since a page opened as a file may not fetch another. *)

open Reference

let escape = Markdown.escape
let printf = Printf.sprintf

(* How a page reaches the folder: "" from the front page, "../" from a module's. *)
type page = { up : string; package : string; version : string; modules : module_ list }

let section_title = function
  | Type -> "Types"
  | Protocol -> "Protocols"
  | Actor -> "Actors"
  | Function | Method | Message -> "Functions"
  | Constant -> "Constants"
  | Sigil -> "Sigils"
  | Implementation -> "Implementations"

(* What a module adds to types that are not its own has a heading that says so. *)
let is_extension e = e.kind = Method

let sections entries =
  let of_kind kind = List.filter (fun e -> e.kind = kind) entries in
  List.filter
    (fun (_, es) -> es <> [])
    ((section_title Type, of_kind Type)
    :: (section_title Protocol, of_kind Protocol)
    :: (section_title Actor, of_kind Actor)
    :: ("Methods on other types", List.filter is_extension entries)
    :: List.map
         (fun kind -> (section_title kind, of_kind kind))
         [ Function; Constant; Sigil; Implementation ])

(** {1 Parts of a page} *)

let link url inner = printf "<a href=\"%s\">%s</a>" (escape url) inner

let signature page ~target (e : entry) =
  let part p =
    let text = escape p.text in
    let shown =
      match p.role with
      | Plain | Type_name -> text
      | Keyword -> printf "<span class=\"keyword\">%s</span>" text
      | Declared -> printf "<b>%s</b>" text
    in
    match Option.bind p.target (target ~up:page.up) with
    | Some url -> link url shown
    | None -> shown
  in
  String.concat "" (List.map part e.signature)

(* A method in an [extend] block does not say whose it is, so a note does, unless it is listed under
   just that type. *)
let notes ?under e =
  let note text = printf "<p class=\"note\">%s</p>\n" text in
  (match e.extends with
    | Some t when under <> Some t -> note (printf "On <code>%s</code>." (escape t))
    | Some _ | None -> "")
  ^ if e.provided then note "Has a default, which an <code>impl</code> may leave out." else ""

let rec entry ?under page ~target ~docs_link (e : entry) =
  let members =
    String.concat "" (List.map (entry ~under:e.name page ~target ~docs_link) e.members)
  in
  printf
    "<section class=\"entry\" id=\"%s\">\n\
     <h3><a class=\"self\" href=\"#%s\" aria-label=\"Link to %s\">#</a><code>%s</code></h3>\n\
     %s%s%s</section>\n"
    (escape e.anchor)
    (escape (Links.encode e.anchor))
    (escape e.name) (signature page ~target e) (notes ?under e)
    (Markdown.html ~link:(docs_link ~from:e.anchor) e.docs)
    (if members = "" then "" else printf "<div class=\"members\">\n%s</div>\n" members)

let module_link page ?(current = false) (m : module_) =
  printf "<a href=\"%s\"%s>%s</a>"
    (escape (page.up ^ Links.page m.path))
    (if current then " aria-current=\"page\"" else "")
    (escape m.path)

let sidebar page ?current () =
  let is_current (m : module_) =
    match current with Some (c : module_) -> c.path = m.path | None -> false
  in
  let contents (m : module_) =
    let item (e : entry) =
      printf "<li>%s</li>\n" (link ("#" ^ Links.encode e.anchor) (escape e.name))
    in
    let group (title, es) =
      printf "<p>%s</p>\n<ul>\n%s</ul>\n" title (String.concat "" (List.map item es))
    in
    "<div class=\"contents\">\n"
    ^ String.concat "" (List.map group (sections m.entries))
    ^ "</div>\n"
  in
  let item m =
    let current = is_current m in
    printf "<li>%s\n%s</li>\n" (module_link page ~current m) (if current then contents m else "")
  in
  printf
    "<nav aria-label=\"Modules\">\n\
     <a class=\"package\" href=\"%sindex.html\">%s</a> <span class=\"version\">%s</span>\n\
     <form role=\"search\" hidden><input type=\"search\" placeholder=\"Search\" \
     aria-label=\"Search names\" autocomplete=\"off\" spellcheck=\"false\"></form>\n\
     <ul class=\"modules\">\n\
     %s</ul>\n\
     </nav>\n"
    page.up (escape page.package) (escape page.version)
    (String.concat "" (List.map item page.modules))

let html page ?current ~title body =
  printf
    "<!doctype html>\n\
     <html lang=\"en\" data-up=\"%s\">\n\
     <head>\n\
     <meta charset=\"utf-8\">\n\
     <meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">\n\
     <title>%s</title>\n\
     <link rel=\"stylesheet\" href=\"%sdoc.css\">\n\
     <script src=\"%snames.js\" defer></script>\n\
     <script src=\"%sdoc.js\" defer></script>\n\
     </head>\n\
     <body>\n\
     %s<main>\n\
     <div id=\"results\" aria-live=\"polite\" hidden></div>\n\
     <div id=\"page\">\n\
     %s</div>\n\
     </main>\n\
     </body>\n\
     </html>\n"
    page.up (escape title) page.up page.up page.up (sidebar page ?current ()) body

(** {1 Pages} *)

let front page =
  let row (m : module_) =
    let summary = Markdown.(inline ~link:(fun _ -> None) (summary m.docs)) in
    printf "<li>%s%s</li>\n" (module_link page m)
      (if summary = "" then "" else printf " <span>%s</span>" summary)
  in
  html page ~title:page.package
    (printf "<h1>%s</h1>\n<ul class=\"front\">\n%s</ul>\n" (escape page.package)
       (String.concat "" (List.map row page.modules)))

let of_module page ~target (m : module_) =
  let docs_link = Links.within m in
  let section (title, es) =
    printf "<h2>%s</h2>\n%s" title (String.concat "" (List.map (entry page ~target ~docs_link) es))
  in
  let import =
    (* Every program has these without an import (D0057, D0060), as their docs say. *)
    if m.path = "std/prelude" || m.path = "std/script" then ""
    else printf "<p><code><span class=\"keyword\">import</span> %s</code></p>\n" (escape m.path)
  in
  html page ~current:m
    ~title:(printf "%s, %s" m.path page.package)
    (printf "<h1>%s</h1>\n%s%s%s" (escape m.path) import
       (Markdown.html ~link:(docs_link ~from:"") m.docs)
       (String.concat "" (List.map section (sections m.entries))))

(* What the search looks through. A constructor leads to its type. *)
let names modules =
  let row (m : module_) kind name anchor docs : Yojson.Safe.t =
    `List
      (List.map
         (fun s -> `String s)
         [
           name;
           kind;
           m.path;
           Links.page m.path ^ "#" ^ Links.encode anchor;
           Markdown.plain (Markdown.summary docs);
         ])
  in
  let of_entry m (e : entry) =
    row m (Doc_json.kind_name e.kind) e.name e.anchor e.docs
    :: List.map (fun v -> row m "constructor" (e.name ^ "." ^ v) e.anchor "") e.variants
  in
  let rows =
    List.concat_map
      (fun (m : module_) -> List.concat_map (of_entry m) (Links.all m.entries))
      modules
  in
  "window.mori_names = [\n" ^ String.concat ",\n" (List.map Yojson.Safe.to_string rows) ^ "\n];\n"

(** The files of the pages, by their paths from the folder that holds them. Types of [std], the
    standard library's modules, link to its reference on the web. *)
let files ~name ~version ~std modules =
  let page up = { up; package = name; version; modules } in
  let target = Links.target ~std modules in
  (("index.html", front (page "")) :: ("names.js", names modules) :: Assets.all)
  @ List.map (fun (m : module_) -> (Links.page m.path, of_module (page "../") ~target m)) modules
