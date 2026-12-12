(* Patterns lowered to the decision tree compiler's patterns. A name becomes the variable
   its definition binds; a `var` pattern's names are variables that can change. *)

open Mori_syntax
open Ast
module Def = Mori_resolve.Def
module Ty = Mori_types.Ty
module Known = Mori_types.Known
module L = Lctx

let rec pattern (ctx : L.t) ~var (p : pattern) : Decision.pat =
  match p.pat with
  | P_wildcard -> Any None
  | P_bind _ -> (
      match L.def_at ctx p.span with
      | Some d ->
          let v = L.bind ctx d (L.pattern_type ctx p) in
          if var then L.mutable_ ctx v;
          Any (Some v)
      | None -> Mori_diag.Ice.fail "Lpat.pattern: a name pattern has no definition")
  | P_literal (L_regex _) -> Lbasic.unsupported p.span "a regex pattern"
  | P_literal (L_sigil _) -> Lbasic.unsupported p.span "a sigil pattern"
  | P_literal lit -> (
      match (Lbasic.literal ctx p.span (L.pattern_type ctx p) lit).e with
      | Lit l -> Lit l
      | _ -> Mori_diag.Ice.fail "Lpat.pattern: a literal pattern is not a literal")
  | P_constructor { name; args } -> (
      match L.def_at ctx name.name.span with
      | Some d ->
          let info = L.con_info ctx.st d in
          let args = List.map (pattern ctx ~var) (Option.value args ~default:[]) in
          if info.opaque then
            match args with
            | [ inner ] -> inner
            | _ -> Mori_diag.Ice.fail "Lpat.pattern: opaque `%s` takes one pattern" d.name
          else Con { con = info.con; count = info.count; args }
      | None -> Mori_diag.Ice.fail "Lpat.pattern: a constructor pattern has no definition")
  | P_tuple ps -> Tuple (List.map (pattern ctx ~var) ps)
  | P_binary _ -> Lbasic.unsupported p.span "a binary pattern"
  | P_error -> Mori_diag.Ice.fail "Lpat.pattern: a parse error reached lowering"
