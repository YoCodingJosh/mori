(* What an actor promises (D0041, D0047). An actor that declares a protocol after `:`
   handles each of its messages as the protocol declares it, so a `Ref` to the protocol
   reaches a handler. An actor that calls `monitor` handles `down`, which the runtime sends
   when a monitored actor ends. *)

open Mori_diag
open Mori_syntax
module Def = Mori_resolve.Def
module P = Mori_resolve.Program
open Ast

(** A handler as its declaration reads, with D0007's labels: [on get(_ key: String) -> Int?]. *)
let written ~here (h : Proto.handler) =
  let param i (name, t) =
    let label =
      match (i, List.nth_opt h.labels i) with
      | 0, (Some None | None) -> ""
      | _, Some (Some l) when i > 0 && l = name -> ""
      | _, Some (Some l) -> l ^ " "
      | _, (Some None | None) -> "_ "
    in
    Printf.sprintf "%s%s: %s" label name (Ty_print.to_string ~here t)
  in
  let params =
    if List.length h.names = List.length h.params then
      List.mapi param (List.combine h.names h.params)
    else []
  in
  Printf.sprintf "on %s(%s)%s" h.name (String.concat ", " params)
    (if Ty.is_unit h.result then "" else " -> " ^ Ty_print.to_string ~here h.result)

let same (a : Proto.handler) (b : Proto.handler) =
  Protocols.same_types a.params b.params && Protocols.same_type a.result b.result

(* Stubs before the actor's closing brace, each with a `todo` body, set off by a blank
   line from the members before them. *)
let stubs (m : P.module_) (actor : item) (written : string list) =
  let at = Protocols.closing_line m.src.text actor.span in
  let has_members =
    match actor.item with
    | I_actor { members; _ } -> members <> []
    | I_fn _ | I_type _ | I_protocol _ | I_impl _ | I_derive _ | I_extend _ | I_test _ | I_const _
    | I_extern _ | I_error ->
        false
  in
  let text =
    String.concat "\n" (List.map (fun w -> Printf.sprintf "  %s {\n    todo\n  }\n" w) written)
  in
  Diagnostic.replace
    (Span.make ~file:actor.span.file ~start:at ~stop:at)
    ((if has_members then "\n" else "") ^ text)

(** {1 Protocols} *)

let protocols (env : Env.t) (m : P.module_) (actor : item) (a : Def.t) (q : qualified) =
  let own = Option.value (Hashtbl.find_opt env.handlers a.id) ~default:[] in
  match Env.def_at env q.name.span with
  | Some ({ kind = Protocol; _ } as p) when not (Known.is p env.known.actor) ->
      let messages = Option.value (Hashtbl.find_opt env.handlers p.id) ~default:[] in
      let here = m.path in
      let missing =
        List.filter
          (fun (msg : Proto.handler) ->
            not
              (List.exists
                 (fun (h : Proto.handler) -> h.name = msg.name && h.labels = msg.labels)
                 own))
          messages
      in
      if missing <> [] then
        Env.report env
          (Diagnostic.error Codes.unhandled_message q.name.span
             (Printf.sprintf "`%s` does not handle %s, which `%s` declares" a.name
                (String.concat ", "
                   (List.map (fun (h : Proto.handler) -> "`" ^ Messages.signature h ^ "`") missing))
                p.name)
             ~label:"declared here"
             ~notes:[ "an actor handles every message of each protocol it declares (D0041)" ]
             ~fixes:
               [
                 Diagnostic.fix "add the handlers"
                   [ stubs m actor (List.map (written ~here) missing) ];
               ]);
      List.iter
        (fun (msg : Proto.handler) ->
          match
            List.find_opt
              (fun (h : Proto.handler) -> h.name = msg.name && h.labels = msg.labels)
              own
          with
          | Some h when not (same h msg) ->
              Env.report env
                (Diagnostic.error Codes.unhandled_message h.site
                   (Printf.sprintf "`%s` is not the `%s` that `%s` declares" h.name h.name p.name)
                   ~label:(Printf.sprintf "this is `%s`" (written ~here h))
                   ~notes:[ Printf.sprintf "`%s` declares `%s`" p.name (written ~here msg) ])
          | Some _ | None -> ())
        messages
  | Some _ | None -> ()

(** {1 Monitors} *)

(* The first call of the prelude's `monitor` inside the actor, if any. *)
let monitors (env : Env.t) (actor : item) =
  Hashtbl.fold
    (fun _ ((span : Span.t), binding) found ->
      match binding with
      | P.One ({ kind = Fn _; _ } as d)
        when d.name = "monitor" && d.module_path = "std/prelude" && span.file = actor.span.file
             && span.start >= actor.span.start && span.stop <= actor.span.stop -> (
          match found with
          | Some (f : Span.t) when f.start <= span.start -> found
          | Some _ | None -> Some span)
      | P.One _ | P.Overloads _ -> found)
    env.prog.uses None

(* The handler the runtime sends to: `on down(watch: Monitor, reason: ExitReason)`. [site] is
   the `monitor` call that needs it. *)
let down_handler (env : Env.t) ~(site : Span.t) : Proto.handler =
  let prelude name =
    match P.find_module env.prog "std/prelude" with
    | Some m -> Known.con (Known.find m name)
    | None -> Ty.Error
  in
  {
    owner = None;
    name = "down";
    labels = [ None; Some "reason" ];
    names = [ "watch"; "reason" ];
    params = [ prelude "Monitor"; prelude "ExitReason" ];
    result = Ty.unit;
    result_site = None;
    site;
  }

(* Whether [h] is the `down` the runtime sends: its labels, a monitor and an exit reason, and no
   result. *)
let is_down (env : Env.t) (h : Proto.handler) =
  let expected = down_handler env ~site:h.site in
  h.name = expected.name && h.labels = expected.labels
  && List.length h.params = List.length expected.params
  && same h expected

(** Whether actor [a] handles `down` as the runtime sends it, so it can monitor another (D0047). The
    runtime checks this when an actor calls `monitor`, since a helper function can make the call on
    an actor's behalf, where no check of the actor sees it. *)
let takes_down (env : Env.t) (a : Def.t) =
  List.exists (is_down env) (Option.value (Hashtbl.find_opt env.handlers a.id) ~default:[])

(* The edits that give handler [h] of [actor] the labels `down(_:reason:)` needs: none on the
   first parameter and `reason` on the second, keeping their names. *)
let relabel (actor : item) (h : Proto.handler) =
  let params =
    match actor.item with
    | I_actor { members; _ } ->
        List.find_map
          (fun (mem : member) ->
            match mem.member with
            | M_handler d when d.handler_name.span = h.site -> Some d.params
            | M_handler _ | M_fn _ | M_state _ | M_type _ | M_error -> None)
          members
    | I_fn _ | I_type _ | I_protocol _ | I_impl _ | I_derive _ | I_extend _ | I_test _ | I_const _
    | I_extern _ | I_error ->
        None
  in
  let at (s : Span.t) = Span.make ~file:s.file ~start:s.start ~stop:s.start in
  let label_span = function Label (l : name) -> l.span | No_label span -> span in
  let edit i (p : param) =
    match (i, p.param) with
    | 0, Param { label = Some l; name; _ } ->
        [
          Diagnostic.replace
            (Span.make ~file:name.span.file ~start:(label_span l).start ~stop:name.span.start)
            "";
        ]
    | 1, Param { label = Some (Label l); _ } when l.text = "reason" -> []
    | 1, Param { label = Some l; _ } -> [ Diagnostic.replace (label_span l) "reason" ]
    | 1, Param { label = None; name; _ } when name.text = "reason" -> []
    | 1, Param { label = None; name; _ } -> [ Diagnostic.replace (at name.span) "reason " ]
    | _, (Param _ | Self_param _) -> []
  in
  match params with
  | Some ps when List.length ps = 2 -> List.concat (List.mapi edit ps)
  | Some _ | None -> []

let down (env : Env.t) (m : P.module_) (actor : item) (a : Def.t) =
  match monitors env actor with
  | None -> ()
  | Some call -> (
      let expected = down_handler env ~site:call in
      let here = m.path in
      let own = Option.value (Hashtbl.find_opt env.handlers a.id) ~default:[] in
      let downs = List.filter (fun (h : Proto.handler) -> h.name = "down") own in
      let sends = Printf.sprintf "the runtime sends `%s` (D0047)" (written ~here expected) in
      match
        (downs, List.find_opt (fun (h : Proto.handler) -> h.labels = expected.labels) downs)
      with
      | [], _ ->
          Env.report env
            (Diagnostic.error Codes.no_down_handler call
               (Printf.sprintf "`%s` monitors an actor, but has no `down` handler" a.name)
               ~label:"monitored here"
               ~notes:
                 [
                   "the runtime sends `down` when a monitored actor ends, and an actor that \
                    monitors handles it (D0047)";
                 ]
               ~fixes:
                 [ Diagnostic.fix "add the handler" [ stubs m actor [ written ~here expected ] ] ])
      | h :: _, None ->
          let fixes =
            match relabel actor h with
            | [] -> []
            | edits -> [ Diagnostic.fix "label it as the runtime sends it" edits ]
          in
          Env.report env
            (Diagnostic.error Codes.no_down_handler h.site
               (Printf.sprintf "this `down` is `%s`, but the runtime sends `%s`"
                  (Messages.signature h) (Messages.signature expected))
               ~label:(Printf.sprintf "this is `%s`" (written ~here h))
               ~notes:[ sends ] ~fixes)
      | _ :: _, Some h when not (is_down env h) ->
          Env.report env
            (Diagnostic.error Codes.no_down_handler h.site
               "`down` takes the monitor and the reason its actor ended"
               ~label:(Printf.sprintf "this is `%s`" (written ~here h))
               ~notes:[ sends ])
      | _ :: _, Some _ -> ())

(* Whether protocol [q] an actor declares is `MainThread`. *)
let is_main_thread (env : Env.t) (q : qualified) =
  match Env.def_at env q.name.span with Some p -> Known.is p env.known.main_thread | None -> false

(** Whether actor [a] declares `MainThread`, so a built program keeps it on the main thread (D0115).
*)
let main_thread (env : Env.t) (a : Def.t) = Hashtbl.mem env.main_thread a.id

(** Checks every actor in [m]. *)
let check (env : Env.t) (m : P.module_) =
  List.iter
    (function
      | Top_item ({ item = I_actor { actor_name; protocols = qs; _ }; _ } as actor) -> (
          match Hashtbl.find_opt m.types actor_name.text with
          | Some a ->
              List.iter (protocols env m actor a) qs;
              if List.exists (is_main_thread env) qs then Hashtbl.replace env.main_thread a.id ();
              down env m actor a
          | None -> ())
      | Top_item _ | Top_stmt _ -> ())
    m.file.top
