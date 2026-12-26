(* Where the names in a reference lead. *)

open Reference

(* A percent sign and two digits for whatever an address cannot have as it is. *)
let encode text =
  let b = Buffer.create (String.length text) in
  String.iter
    (function
      | ('a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '-' | '_' | '.' | '~' | '(' | ')' | ':') as c ->
          Buffer.add_char b c
      | c -> Buffer.add_string b (Printf.sprintf "%%%02X" (Char.code c)))
    text;
  Buffer.contents b

let rec all entries = List.concat_map (fun e -> e :: all e.members) entries

(** The address, in [m]'s own page, of the entry that some code in its docs names: [Money.parse], or
    [Money.parse()]. The entry [from] does not lead to itself. *)
let within (m : module_) =
  let anchors = Hashtbl.create 64 in
  List.iter
    (fun (e : entry) ->
      if not (Hashtbl.mem anchors e.name) then Hashtbl.add anchors e.name e.anchor)
    (all m.entries);
  fun ~from code ->
    let name =
      if String.ends_with ~suffix:"()" code then String.sub code 0 (String.length code - 2)
      else code
    in
    match Hashtbl.find_opt anchors name with
    | Some anchor when anchor <> from -> Some ("#" ^ encode anchor)
    | Some _ | None -> None

(** The page of the module at [path], from the folder of pages. *)
let page path = "modules/" ^ String.map (fun c -> if c = '/' then '.' else c) path ^ ".html"

(** The page on the web of the standard library's module at [path]: `std/json`. *)
let std_page path = "https://mori-lang.org/docs/" ^ path

(** The address of the entry that a signature names, if there is a page with it. [modules] have
    theirs in the folder of pages, which [up] leads to, and those of [std] are on the web. *)
let target ~std modules =
  let anchors = Hashtbl.create 256 in
  let add page (m : module_) =
    List.iter
      (fun (e : entry) ->
        if can_have_members e then
          Hashtbl.replace anchors (m.path, e.name) (page m.path ^ "#" ^ encode e.anchor))
      m.entries
  in
  let here = Hashtbl.create 16 in
  List.iter
    (fun (m : module_) ->
      Hashtbl.replace here m.path ();
      add page m)
    modules;
  List.iter (add std_page) std;
  fun ~up (t : target) ->
    let up = if Hashtbl.mem here t.module_path then up else "" in
    Option.map (( ^ ) up) (Hashtbl.find_opt anchors (t.module_path, t.name))
