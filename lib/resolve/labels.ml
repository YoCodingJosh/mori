(* Which function a call means, by its labels. A function's identity includes its labels
   (D0007), so a call picks the overload whose labels its arguments fit. The value piped
   in by `|>` fills the first parameter and a trailing block the last, whatever their
   labels (D0025); an unlabeled bare name may stand for a label that is its own name
   (D0046). Arguments keep their order. *)

open Mori_diag
open Mori_syntax

type supplied =
  | Piped  (** the left side of [x |> f(...)] *)
  | Arg of Ast.arg
  | Trailing  (** a trailing block *)

let supplied ~piped (args : Ast.arg list) ~trailing =
  (if piped then [ Piped ] else [])
  @ List.map (fun a -> Arg a) args
  @ if trailing then [ Trailing ] else []

(* The name an unlabeled argument may stand for (D0046): only a lone name counts. *)
let pun (a : Ast.arg) = match a.value.expr with E_name n -> Some n | _ -> None

let fits (expected : Def.label) = function
  | Piped | Trailing -> true
  | Arg { label = Some l; _ } -> expected = Some l.text
  | Arg ({ label = None; _ } as a) -> (
      match expected with None -> true | Some l -> pun a = Some l)

let labels_of (d : Def.t) =
  match d.kind with
  | Fn { labels; _ } | Constructor { labels; _ } | Actor { header = Some labels } -> Some labels
  | Actor { header = None } -> Some []
  | Module _ | Type _ | Protocol | Type_param | Const | Sigil | Local _ | Field -> None

let matches (d : Def.t) supplied =
  match labels_of d with
  | Some labels -> List.length labels = List.length supplied && List.for_all2 fits labels supplied
  | None -> true

type outcome = Found of Def.t | No_match | Ambiguous of Def.t list

let choose candidates supplied =
  match List.filter (fun d -> matches d supplied) candidates with
  | [ d ] -> Found d
  | [] -> No_match
  | ds -> Ambiguous ds

(** How a call's arguments read, as D0007 writes identities: [(_:form:to:)]. *)
let shape supplied =
  let one = function
    | Piped | Trailing | Arg { label = None; _ } -> "_:"
    | Arg { label = Some l; _ } -> l.text ^ ":"
  in
  "(" ^ String.concat "" (List.map one supplied) ^ ")"

(* The edits that give the arguments [expected]'s labels: rename, remove or add. *)
let edits_for (expected : Def.label list) supplied =
  List.concat
    (List.map2
       (fun (e : Def.label) s ->
         match (e, s) with
         | _, (Piped | Trailing) -> []
         | Some e, Arg { label = Some l; _ } when e <> l.text -> [ Diagnostic.replace l.span e ]
         | None, Arg { label = Some l; value; _ } ->
             [
               Diagnostic.replace
                 (Span.make ~file:l.span.file ~start:l.span.start ~stop:value.span.start)
                 "";
             ]
         | Some e, Arg ({ label = None; span; _ } as a) when pun a <> Some e ->
             [ Diagnostic.replace (Span.point ~file:span.file span.start) (e ^ ": ") ]
         | (Some _ | None), Arg _ -> [])
       expected supplied)

(** The candidate a call most likely meant, with the edits that would make the call fit it: the one
    of the same arity that needs the fewest. *)
let nearest candidates supplied =
  let n = List.length supplied in
  let options =
    List.filter_map
      (fun d ->
        match labels_of d with
        | Some labels when List.length labels = n ->
            Some (List.length (edits_for labels supplied), d, edits_for labels supplied)
        | Some _ | None -> None)
      candidates
  in
  match List.sort (fun (a, _, _) (b, _, _) -> compare a b) options with
  | (_, d, edits) :: _ when edits <> [] -> Some (d, edits)
  | _ :: _ | [] -> None
