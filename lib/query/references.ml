(* Every use of a name, in every program that may use it (D0146). *)

module Pipeline = Mori_interp.Pipeline
module M = Mentions

type program = { entry : string; checked : Pipeline.checked; names : M.t }

type t = {
  targets : M.key list;  (** what the name means, with what must share its name *)
  meaning : Query.meaning option;  (** [None] for a label, which only calls and declarations have *)
  name : string;  (** as it is written *)
  programs : program list;  (** those that were checked to find its uses *)
  uses : M.mention list;  (** its declarations too, by file and in file order *)
}

let program ws entry =
  Option.map
    (fun checked -> { entry; checked; names = M.of_checked checked })
    (Workspace.check ws entry)

let is_std (key : M.key) = String.starts_with ~prefix:"stdlib/" key.path

(** The names that must be [name] too if one of [keys] is, by what [programs] link. *)
let rec linked programs keys =
  let more =
    List.concat_map
      (fun p ->
        List.concat_map
          (fun (a, b) ->
            match (List.mem a keys, List.mem b keys) with
            | true, false -> [ b ]
            | false, true -> [ a ]
            | true, true | false, false -> [])
          p.names.same)
      programs
    |> List.sort_uniq compare
  in
  if more = [] then keys else linked programs (more @ keys)

(* Checks what may use [keys], until no program links another key to them: an implementation in one
   file leads to its protocol in another, and that to the protocol's other implementations. Without
   [std], what uses the standard library's names is not looked for. *)
let gather ws ~std ~name programs keys =
  let rec go programs searched keys =
    let keys = linked programs keys in
    match
      List.find_opt (fun p -> not (List.mem p searched)) (List.map (fun (k : M.key) -> k.path) keys)
    with
    | None -> (programs, keys)
    | Some path ->
        let entries =
          if String.starts_with ~prefix:"stdlib/" path then
            if std then Workspace.programs ws ~name (ws.everywhere ()) else []
          else Workspace.programs ws ~about:path ~name (ws.near path)
        in
        let fresh =
          List.filter (fun e -> not (List.exists (fun p -> p.entry = e) programs)) entries
        in
        go (programs @ List.filter_map (program ws) fresh) (path :: searched) keys
  in
  go programs [] keys

let compare_mentions (a : M.mention) (b : M.mention) =
  compare (a.path, a.span.start, a.form) (b.path, b.span.start, b.form)

let same_place (a : M.mention) (b : M.mention) = a.path = b.path && a.span.start = b.span.start

(** The mentions of [keys] in [programs]. A file that two programs have is told once. *)
let mentions programs keys =
  List.concat_map
    (fun p ->
      List.filter
        (fun (m : M.mention) -> List.exists (fun k -> List.mem k keys) m.keys)
        p.names.mentions)
    programs
  |> List.stable_sort compare_mentions
  |> List.fold_left
       (fun acc (m : M.mention) ->
         match acc with
         | (last : M.mention) :: rest when same_place last m && last.form = m.form ->
             { last with keys = List.sort_uniq compare (last.keys @ m.keys) } :: rest
         | _ -> m :: acc)
       []
  |> List.rev

(** The uses, each place once, with its span and whether it declares the name. *)
let places t =
  List.fold_left
    (fun acc (m : M.mention) ->
      match acc with last :: _ when same_place last m -> acc | _ -> m :: acc)
    [] t.uses
  |> List.rev

let source t path = List.find_map (fun p -> List.assoc_opt path p.names.sources) t.programs

let of_keys ?(std = true) ws ~name ~meaning programs keys =
  let programs, targets = gather ws ~std ~name programs keys in
  { targets; meaning; name; programs; uses = mentions programs targets }

(** What the name at [offset] in the file at [path] means, wherever it is used. A lone name that
    stands for a field or label too is taken for its value, as going to its definition has it. *)
let at ?std ws ~path ~offset =
  let ws = Workspace.remembering ws in
  Option.bind (ws.read path) (fun text ->
      let src = Mori_diag.Source.make ~id:0 ~path text in
      let span = Query.name_span src (min offset (String.length text)) in
      let name = String.sub text span.start (Mori_diag.Span.length span) in
      if name = "" then None
      else
        let found p =
          match List.rev (M.at p.names ~path ~offset) with
          | [] -> None
          | m :: _ -> Some (m.keys, List.find_map (Hashtbl.find_opt p.names.meanings) m.keys)
        in
        let programs =
          List.filter_map (program ws) (Workspace.programs ws ~about:path ~name (ws.near path))
        in
        List.find_map found programs
        |> Option.map (fun (keys, meaning) -> of_keys ?std ws ~name ~meaning programs keys))

(** {1 What a file declares around a use} *)

(** The innermost function, handler, test or other item of [src] around [offset], as its outline
    names it with what it is in; [None] for a script's own statements. *)
let around src ~offset =
  let rec find (o : Outline.t) =
    if o.span.start <= offset && offset < o.span.stop then
      match List.find_map find o.children with
      | Some inner -> Some (o :: inner)
      | None -> Some [ o ]
    else None
  in
  List.find_map find (Outline.of_source src)
