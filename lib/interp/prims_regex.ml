(* The primitives for regexes and their matches (coverage.md, Regex and matches). A
   pattern in a match arm finds the first match anywhere in the text, as `=~` does; its
   anchors say where it may start and end. *)

open Prim
module V = Value

let regex = function V.Regex r -> r | v -> V.wrong "a Regex" v
let find (r : V.regex) s = Re.exec_opt r.re s
let as_match (r : V.regex) groups = V.Match { groups; regex = r }
let groups_of = function V.Match m -> (m.groups, m.regex) | v -> V.wrong "a Match" v

let entries : entry list =
  [
    pure "Regex.compile"
      (A2 (fun p f -> V.Regex (Regex_rt.compile (V.to_string p) (V.to_string f))));
    pure "Regex.show" (A1 (fun r -> str (regex r).source));
    pure "Regex.debug" (A1 (fun r -> str (regex r).source));
    pure "=~" (A2 (fun s r -> bool (Re.execp (regex r).re (V.to_string s))));
    pure "Regex.find(_:)"
      (A2
         (fun r s ->
           let r = regex r in
           V.of_option (Option.map (as_match r) (find r (V.to_string s)))));
    pure "Regex.find_all(_:)"
      (A2
         (fun r s ->
           let r = regex r in
           V.of_list (List.map (as_match r) (Re.all r.re (V.to_string s)))));
    pure "Match.text()" (A1 (fun m -> str (Re.Group.get (fst (groups_of m)) 0)));
    pure "Match.start()" (A1 (fun m -> int (Re.Group.start (fst (groups_of m)) 0)));
    pure "Match.capture"
      (A2
         (fun m name ->
           let groups, r = groups_of m in
           match Regex_rt.capture r groups (V.to_string name) with
           | Some text -> str text
           | None -> Mori_diag.Ice.fail "a capture that every match sets was not set"));
    pure "Match.optional_capture"
      (A2
         (fun m name ->
           let groups, r = groups_of m in
           V.of_option (Option.map str (Regex_rt.capture r groups (V.to_string name)))));
    pure "String.scan(_:)"
      (A2
         (fun s r ->
           V.of_list
             (List.map (fun g -> str (Re.Group.get g 0)) (Re.all (regex r).re (V.to_string s)))));
    with_rt "String.replace(matches:with:)" (fun rt ->
        A3
          (fun s r f ->
            let r = regex r in
            str
              (Re.replace r.re
                 ~f:(fun g -> V.to_string (call1 rt f (as_match r g)))
                 (V.to_string s))));
    (* A pattern: [Some] of its captures in order, each optional or not as [optional] says
       with a '1' or a '0', or [None] when it does not match. *)
    pure "Regex.match_pattern"
      (A3
         (fun r s optional ->
           let r = regex r and optional = V.to_string optional in
           match find r (V.to_string s) with
           | None -> V.none
           | Some groups ->
               let names = List.sort (fun (_, a) (_, b) -> Int.compare a b) r.names in
               V.some
                 (V.Tuple
                    (Array.of_list
                       (List.mapi
                          (fun i (_, n) ->
                            let text = Re.Group.get_opt groups n in
                            if i < String.length optional && optional.[i] = '1' then
                              V.of_option (Option.map str text)
                            else str (Option.value text ~default:""))
                          names)))));
  ]
