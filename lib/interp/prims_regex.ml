(* The primitives for regexes and their matches (coverage.md, Regex and matches). A
   pattern in a match arm finds the first match anywhere in the text, as `=~` does; its
   anchors say where it may start and end. Regex_vm does the matching (D0102). *)

open Prim
module V = Value

let regex = function V.Regex r -> r | v -> V.wrong "a Regex" v
let as_match regex text slots = V.Match { regex; text; slots }

let match_of = function
  | V.Match { regex; text; slots } -> (regex, text, slots)
  | v -> V.wrong "a Match" v

let whole text slots = String.sub text slots.(0) (slots.(1) - slots.(0))

(* The text capture [name] took in a match, if it took any. *)
let capture m name =
  let regex, text, slots = match_of m in
  Regex_vm.group_text text slots (Regex_vm.group regex (V.to_string name))

let entries : entry list =
  [
    with_rt "Regex.compile" (fun rt ->
        A2
          (fun p f ->
            let program = Mori_core.Regex_prog.compile (V.to_string p) (V.to_string f) in
            Rt.work rt.st (Regex_vm.per_instruction * Array.length program.code);
            V.Regex program));
    pure "Regex.show" (A1 (fun r -> str (regex r).source));
    pure "Regex.debug" (A1 (fun r -> str (regex r).source));
    with_rt "=~" (fun rt ->
        A2 (fun s r -> bool (Regex_vm.matches ~charge:(Rt.work rt.st) (regex r) (V.to_string s))));
    with_rt "Regex.find(_:)" (fun rt ->
        A2
          (fun r s ->
            let r = regex r and s = V.to_string s in
            V.of_option (Option.map (as_match r s) (Regex_vm.find ~charge:(Rt.work rt.st) r s))));
    with_rt "Regex.find_all(_:)" (fun rt ->
        A2
          (fun r s ->
            let r = regex r and s = V.to_string s in
            V.of_list (List.map (as_match r s) (Regex_vm.all ~charge:(Rt.work rt.st) r s))));
    pure "Match.text()"
      (A1
         (fun m ->
           let _, text, slots = match_of m in
           str (whole text slots)));
    pure "Match.start()"
      (A1
         (fun m ->
           let _, _, slots = match_of m in
           int slots.(0)));
    pure "Match.capture"
      (A2
         (fun m name ->
           match capture m name with
           | Some text -> str text
           | None -> Mori_diag.Ice.fail "a capture that every match sets was not set"));
    pure "Match.optional_capture" (A2 (fun m name -> V.of_option (Option.map str (capture m name))));
    with_rt "String.scan(_:)" (fun rt ->
        A2
          (fun s r ->
            let s = V.to_string s in
            V.of_list
              (List.map
                 (fun slots -> str (whole s slots))
                 (Regex_vm.all ~charge:(Rt.work rt.st) (regex r) s))));
    (* Copy the text from the end of the last match, any scalar value skipped after an
       empty match included. *)
    with_rt "String.replace(matches:with:)" (fun rt ->
        A3
          (fun s r f ->
            let r = regex r and s = V.to_string s in
            let out = Buffer.create (String.length s) in
            let from =
              List.fold_left
                (fun from slots ->
                  Rt.work rt.st (slots.(0) - from);
                  Buffer.add_substring out s from (slots.(0) - from);
                  Buffer.add_string out (V.to_string (call1 rt f (as_match r s slots)));
                  slots.(1))
                0
                (Regex_vm.all ~charge:(Rt.work rt.st) r s)
            in
            Buffer.add_substring out s from (String.length s - from);
            str (Buffer.contents out)));
    (* A pattern: [Some] of its captures in order, each optional or not as [optional] says
       with a '1' or a '0', or [None] when it does not match. *)
    with_rt "Regex.match_pattern" (fun rt ->
        A3
          (fun r s optional ->
            let r = regex r and s = V.to_string s and optional = V.to_string optional in
            match Regex_vm.find ~charge:(Rt.work rt.st) r s with
            | None -> V.none
            | Some slots ->
                V.some
                  (V.Tuple
                     (Array.of_list
                        (List.mapi
                           (fun i _ ->
                             let text = Regex_vm.group_text s slots (i + 1) in
                             if i < String.length optional && optional.[i] = '1' then
                               V.of_option (Option.map str text)
                             else str (Option.value text ~default:""))
                           r.names)))));
  ]
