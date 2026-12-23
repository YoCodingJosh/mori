(* Prepare only the compiler's implicit imports. The generated reader takes
   no input: its data is a literal built with the very same compiler types.
   Every check needs its own mutable resolution and type tables. *)
open Mori_syntax.Ast
module P = Mori_resolve.Program
module Env = Mori_types.Env

(* A primitive's type is already in the environment. Only a full recheck
   needs the parameter syntax and name bindings that produced it. *)
let split (env : Env.t) : Mori_types.Checker.signatures =
  let hidden = Hashtbl.create 4 in
  let extract (m : P.module_) =
    let mask = Bytes.make (String.length m.src.text) '\000' in
    Hashtbl.add hidden m.src.id mask;
    let primitive = function
      | Top_item { item = I_fn ({ fn_body = None; _ } as f); span; _ } -> (
          match Env.def_at env (Mori_types.Items.fn_name f).span with
          | Some d ->
              Hashtbl.replace env.primitives d.id ();
              Bytes.fill mask span.start (Mori_diag.Span.length span) '\001';
              true
          | None -> false)
      | Top_stmt _ | Top_item _ -> false
    in
    let top, slots =
      List.fold_right
        (fun item (top, slots) ->
          if primitive item then (top, Some item :: slots) else (item :: top, None :: slots))
        m.file.top ([], [])
    in
    m.file <- { m.file with top };
    slots
  in
  let declarations = List.map extract env.prog.order in
  let uses = ref [] in
  Hashtbl.filter_map_inplace
    (fun (file, start) value ->
      match Hashtbl.find_opt hidden file with
      | Some mask when start < Bytes.length mask && Bytes.get mask start = '\001' ->
          uses := value :: !uses;
          None
      | Some _ | None -> Some value)
    env.prog.uses;
  { declarations; uses = !uses }

let () =
  let env = Mori_types.Checker.prelude () in
  (* Force the line tables so the snapshot holds data only, no closures. *)
  List.iter (fun (m : P.module_) -> ignore (Lazy.force m.src.line_starts)) env.prog.order;
  let signatures = split env in
  Printf.printf
    {|let fresh () : Mori_types.Checker.prelude =
  { checked = Marshal.from_string %S 0; signatures = lazy (Marshal.from_string %S 0) }
|}
    (Marshal.to_string env []) (Marshal.to_string signatures [])
