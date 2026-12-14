(* The built-in derives (D0057): `Eq`, `Ord`, `Show` and `Json` work field by field, and
   `IntoResponse` shows a variant's fields in its answer (D0050). So a type derives one only
   when each field has it, given that the type's parameters do. M7 generates the methods;
   the checker makes sure each field has what they call. A user's derive, written with
   `comptime for` (D0034), becomes an ordinary impl (Mori_resolve.Derive_expand). *)

open Mori_diag
open Mori_syntax
module Def = Mori_resolve.Def
module P = Mori_resolve.Program
open Ast

(* What each field needs for the derive of [protocol], and why, if it is built in. *)
let field_need (k : Known.t) ~(into_response : Def.t option) (protocol : Def.t) =
  let because verb =
    Printf.sprintf "`derive(%s)` %s each field with `%s`" protocol.name verb protocol.name
  in
  if Known.is protocol k.eq then Some (protocol, because "compares")
  else if Known.is protocol k.ord then Some (protocol, because "orders by")
  else if Known.is protocol k.show then Some (protocol, because "shows")
  else if Known.is protocol k.json then Some (protocol, because "encodes")
  else
    match into_response with
    | Some r when Known.is protocol r ->
        Some (k.show, "`derive(IntoResponse)` shows each field with `Show` in its answer (D0050)")
    | Some _ | None -> None

(* Each field's type, from the declaration the checker made, with its span in the source,
   so a field type in error is not read, nor reported, twice. *)
let fields (decl : Decl.t) (body : type_body) =
  let spans (written : type_expr list) types =
    if List.length written = List.length types then
      List.map2 (fun (w : type_expr) t -> (w.span, t)) written types
    else []
  in
  match (decl.body, body) with
  | Variants declared, Variants vs ->
      List.concat_map
        (fun (v : variant) ->
          match List.find_opt (fun ((c : Def.t), _) -> c.name = v.variant_name.text) declared with
          | Some (_, types) ->
              spans (List.map (fun (f : variant_field) -> f.field_type) v.fields) types
          | None -> [])
        vs
  | Record declared, Record fs ->
      spans (List.map (fun (f : record_field) -> f.field_type) fs) (List.map snd declared)
  | Opaque inner, Alias t -> [ (t.span, inner) ]
  | ( (Variants _ | Record _ | Opaque _ | Built_in | Other),
      (Variants _ | Record _ | Alias _ | Built_in) ) ->
      []

(* Within the derive, the type's parameters have the protocol, as the impl requires. *)
let with_bounds (env : Env.t) (params : Ty.param list) (protocol : Def.t) f =
  let saved = List.map (fun (p : Ty.param) -> (p, Hashtbl.find_opt env.bounds p.pid)) params in
  List.iter
    (fun (p : Ty.param) ->
      let own = Option.value (Hashtbl.find_opt env.bounds p.pid) ~default:[] in
      Hashtbl.replace env.bounds p.pid (protocol :: own))
    params;
  Fun.protect f ~finally:(fun () ->
      List.iter
        (fun ((p : Ty.param), b) ->
          match b with
          | Some b -> Hashtbl.replace env.bounds p.pid b
          | None -> Hashtbl.remove env.bounds p.pid)
        saved)

(* A protocol that is neither built in nor derived by a `derive P for T` item. *)
let no_derive (env : Env.t) (n : name) (protocol : Def.t) =
  Env.report env
    (Diagnostic.error Codes.no_derive n.span
       (Printf.sprintf "nothing derives `%s`" protocol.name)
       ~label:"asks for a derive that does not exist"
       ~notes:
         [
           (if Known.is protocol env.known.json_key then
              "only `String` and the integer types implement `JsonKey` (D0076)"
            else
              "only `Eq`, `Ord`, `Show`, `Json` and `IntoResponse` derive without help; another \
               protocol needs a `derive P for T` item in its package (D0034), or an `impl`");
         ])

let check_type (ctx : Ctx.t) ~into_response (decl : Decl.t) fields (derived : name list) =
  List.iter
    (fun (n : name) ->
      match Env.def_at ctx.env n.span with
      | Some ({ kind = Protocol; _ } as protocol) -> (
          match field_need (Ctx.known ctx) ~into_response protocol with
          | None when Hashtbl.mem ctx.env.prog.user_derives protocol.id -> ()
          | None -> no_derive ctx.env n protocol
          | Some (needed, because) ->
              with_bounds ctx.env decl.params needed (fun () ->
                  Infer.within_item ctx (fun () ->
                      List.iter (fun (span, t) -> Solve.require ctx ~span ~because needed t) fields))
          )
      | Some _ | None -> ())
    derived

(** Checks every built-in derive in [m]. *)
let check (env : Env.t) (m : P.module_) =
  let ctx = Infer.context env m in
  let into_response =
    Option.bind (P.find_module env.prog "std/prelude") (fun p ->
        Hashtbl.find_opt p.types "IntoResponse")
  in
  List.iter
    (function
      | Top_item { item = I_type { type_name; type_body; derives; _ }; _ } -> (
          match
            Option.bind (Hashtbl.find_opt m.types type_name.text) (fun (d : Def.t) ->
                Hashtbl.find_opt env.decls d.id)
          with
          | Some decl -> check_type ctx ~into_response decl (fields decl type_body) derives
          | None -> ())
      | Top_item _ | Top_stmt _ -> ())
    m.file.top
