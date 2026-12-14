(* The diagnostics for a call whose labels fit no function, or fit two. Both point at the
   argument where the call parts from the function it most likely meant, and fix the
   labels to match it. *)

open Mori_diag
module P = Program

let arg_span (s : Labels.supplied) =
  match s with
  | Arg { label = Some l; _ } -> Some l.span
  | Arg { label = None; span; _ } -> Some span
  | Piped | Trailing -> None

(* The first argument whose label [expected] does not accept, and what it expected there. *)
let first_mismatch (expected : Def.label list) supplied =
  List.find_map
    (fun (e, s) ->
      if Labels.fits e s then None else Option.map (fun span -> (span, e)) (arg_span s))
    (List.combine expected supplied)

(* What the candidates take, as D0007 writes identities. *)
let signatures (defs : Def.t list) =
  let quoted = List.map (fun d -> Printf.sprintf "`%s`" (Def.signature d)) defs in
  match quoted with
  | [ one ] -> [ Printf.sprintf "it is declared as %s" one ]
  | _ :: _ :: _ when List.length defs <= 4 ->
      [ Printf.sprintf "the candidates are %s" (String.concat ", " quoted) ]
  | [] | _ :: _ :: _ -> []

let no_match (ctx : Ctx.t) ~(span : Span.t) (defs : Def.t list) supplied =
  let name = Def.qualified_name (List.hd defs) in
  let notes = signatures defs in
  match Labels.nearest defs supplied with
  | Some (d, edits) ->
      let expected = Option.value (Labels.labels_of d) ~default:[] in
      let primary, label =
        match first_mismatch expected supplied with
        | Some (at, Some l) -> (at, Some (Printf.sprintf "expected `%s:`" l))
        | Some (at, None) -> (at, Some "expected no label")
        | None -> (span, None)
      in
      Ctx.report ctx
        (Diagnostic.error Codes.call_labels primary
           (Printf.sprintf "no `%s` takes the labels `%s`" name (Labels.shape supplied))
           ?label ~notes
           ~fixes:[ Diagnostic.fix (Printf.sprintf "call `%s`" (Def.signature d)) edits ])
  | None ->
      let n = List.length supplied in
      Ctx.report ctx
        (Diagnostic.error Codes.call_labels span
           (Printf.sprintf "no `%s` takes %d argument%s" name n (if n = 1 then "" else "s"))
           ~notes)

(* The labels to write out so the call fits [d] and no other: each punned argument's. *)
let explicit (d : Def.t) supplied =
  match Labels.labels_of d with
  | None -> []
  | Some expected ->
      List.concat
        (List.map2
           (fun (e : Def.label) (s : Labels.supplied) ->
             match (e, s) with
             | Some l, Arg { label = None; span; _ } ->
                 [ Diagnostic.replace (Span.point ~file:span.file span.start) (l ^ ": ") ]
             | (Some _ | None), (Arg _ | Piped | Trailing) -> [])
           expected supplied)

let ambiguous (ctx : Ctx.t) ~(span : Span.t) (defs : Def.t list) supplied =
  let names = List.map (fun d -> Printf.sprintf "`%s`" (Def.signature d)) defs in
  let fixes =
    List.filter_map
      (fun d ->
        match explicit d supplied with
        | [] -> None
        | edits -> Some (Diagnostic.fix (Printf.sprintf "call `%s`" (Def.signature d)) edits))
      defs
  in
  Ctx.report ctx
    (Diagnostic.error Codes.ambiguous_call span
       (Printf.sprintf "this call could mean %s" (String.concat " or " names))
       ~notes:
         [
           (if fixes <> [] then
              "an argument named like a label may stand for it (D0046), so the call fits both"
            else "the piped value and a trailing block fit any label (D0025), so the call fits both");
         ]
       ~fixes)

(** Binds a call of [defs] to the one its arguments fit, or reports why none or two do. *)
let choose (ctx : Ctx.t) ~(span : Span.t) defs supplied =
  match Labels.choose defs supplied with
  | Found d ->
      P.use ctx.prog span (One d);
      let others =
        List.filter_map
          (fun (o : Def.t) ->
            if o.id = d.id then None else Option.map (fun l -> (o, l)) (Labels.labels_of o))
          defs
      in
      Option.iter
        (fun chosen ->
          List.iter (Ctx.report ctx)
            (Labels.deciding_puns ~chosen ~others ~signature:Def.signature supplied))
        (Labels.labels_of d)
  | No_match -> no_match ctx ~span defs supplied
  | Ambiguous ds -> ambiguous ctx ~span ds supplied
