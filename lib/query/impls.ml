(* What implements a protocol: types by an [impl], a [derive] or the compiler, and actors by naming
   it (D0146). *)

open Mori_diag
open Mori_resolve
open Mori_types
module Pipeline = Mori_interp.Pipeline

type t = {
  what : string;  (** the type or actor, and what it needs of its parameters *)
  how : string;
  place : Query.place option;  (** [None] for what the compiler makes *)
}

let of_impl (c : Pipeline.checked) (p : Def.t) (i : Proto.impl) =
  let here = c.resolved.main.path in
  let show = Ty_print.to_string ~here in
  let bound ((param : Ty.param), (d : Def.t)) = Printf.sprintf "%s: %s" param.name d.name in
  let what =
    show i.target
    ^ if i.requires = [] then "" else " where " ^ String.concat ", " (List.map bound i.requires)
  in
  let protocol =
    p.name ^ if i.args = [] then "" else "[" ^ String.concat ", " (List.map show i.args) ^ "]"
  in
  let at how span = { what; how; place = Query.place_of c.resolved span } in
  match i.source with
  | Built_in -> { what; how = "built-in " ^ protocol; place = None }
  | Derived span -> at ("derive " ^ protocol) span
  | Written span -> (
      (* A program's own derive makes an impl for each type that asks (D0034). *)
      match Hashtbl.find_opt c.resolved.program.copies span.file with
      | Some copy -> at ("derive " ^ protocol) copy.asked_by
      | None -> at ("impl " ^ protocol) span)

(** What implements [p], in every module of the program and the standard library. *)
let of_protocol (c : Pipeline.checked) (p : Def.t) =
  match c.typed with
  | None -> []
  | Some { env; _ } ->
      let impls = Option.value (Hashtbl.find_opt env.impls p.id) ~default:[] in
      let actors =
        List.concat_map
          (fun (m : Program.module_) ->
            Hashtbl.fold
              (fun _ (a : Def.t) acc ->
                let declared = Option.value (Hashtbl.find_opt env.protocols a.id) ~default:[] in
                if List.exists (fun (d : Def.t) -> d.id = p.id) declared then
                  {
                    what = a.name;
                    how = "actor " ^ p.name;
                    place = Option.bind a.site (Query.place_of c.resolved);
                  }
                  :: acc
                else acc)
              m.types [])
          c.resolved.program.order
      in
      List.map (of_impl c p) impls @ actors

let is_std t =
  match t.place with None -> true | Some p -> String.starts_with ~prefix:"stdlib/" p.src.path

(** In order: the program's own by place, the standard library's, then the compiler's. *)
let sorted ts =
  let rank t =
    match t.place with
    | None -> (2, "", 0, t.what)
    | Some { src; span } -> ((if is_std t then 1 else 0), src.path, (span : Span.t).start, t.what)
  in
  List.sort_uniq (fun a b -> compare (rank a, a.how) (rank b, b.how)) ts
