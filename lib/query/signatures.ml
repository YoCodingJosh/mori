(* What a call takes, for showing while its arguments are written. *)

open Mori_diag
open Mori_syntax
module Pipeline = Mori_interp.Pipeline

type signature = { declaration : Declaration.t; param : int option  (** the one being written *) }
type t = { signatures : signature list; active : int  (** the one the arguments so far fit best *) }

(* Which argument of [call] holds [offset], from 0, and its label if it is written. *)
let argument (src : Source.t) (call : Surround.call) ~offset =
  let started = List.filter (fun (a : Ast.arg) -> a.span.start <= offset) call.args in
  let index = List.length started in
  match List.rev started with
  | [] -> (0, None)
  | last :: _ ->
      let gap = String.sub src.text last.span.stop (max 0 (offset - last.span.stop)) in
      if String.contains gap ',' then (index, None)
      else (index - 1, Option.map (fun (l : Ast.name) -> l.text) last.label)

let index_of x xs = List.find_index (fun y -> y = x) xs

(** The signatures of what the call around [offset] may call; [None] outside a call's parentheses,
    or when nothing says what is called. *)
let at (c : Pipeline.checked) ~offset =
  let main = c.resolved.main in
  Option.bind (Surround.call_at main.src main.file ~offset) (fun call ->
      let index, label = argument main.src call ~offset in
      let index = if call.piped then index + 1 else index in
      let declared = Declaration.remembering () in
      let given =
        List.filter_map
          (fun (a : Ast.arg) -> Option.map (fun (l : Ast.name) -> l.text) a.label)
          call.args
      in
      let candidates =
        List.filter_map
          (fun (m : Members.member) ->
            Option.map (fun (_, d) -> (m, d)) (Query.declaration ~declared c m.meaning))
          (Members.callable c call.callee)
      in
      let signature ((m : Members.member), declaration) =
        let position =
          match label with Some l -> index_of (Some l) m.labels | None -> Some index
        in
        let param =
          Option.bind position (fun i -> if i < List.length m.labels then Some i else None)
        in
        { declaration; param }
      in
      let fits ((m : Members.member), _) =
        (index < List.length m.labels || (index = 0 && call.args = []))
        && List.for_all (fun l -> List.mem (Some l) m.labels) given
      in
      match candidates with
      | [] -> None
      | _ :: _ ->
          Some
            {
              signatures = List.map signature candidates;
              active = Option.value (List.find_index fits candidates) ~default:0;
            })
