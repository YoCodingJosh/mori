(* QCheck properties for the M3 gate: the parser never raises, on any input, and every
   diagnostic it reports points inside the file. Text built from Mori's own tokens
   reaches deep into the grammar; corpus files with a few random edits look like code
   being typed, which is what the parser sees most. A stuck parser raises [Ice] (see
   Parse_ctx.stuck_after), so a hang fails the property too. *)

open Mori_diag
open Mori_syntax

let parses_safely text =
  let src = Source.make ~id:0 ~path:"prop.mori" text in
  let result = Parser.parse src in
  ignore (Ast_dump.to_string result.file);
  List.for_all
    (fun (d : Diagnostic.t) ->
      let inside (s : Span.t) = s.stop <= String.length text in
      inside d.span
      && List.for_all (fun (l : Diagnostic.label) -> inside l.label_span) d.labels
      && List.for_all
           (fun (f : Diagnostic.fix) ->
             List.for_all (fun (e : Diagnostic.edit) -> inside e.span) f.edits)
           d.fixes)
    (Parser.diagnostics result)

let words =
  Array.of_list
    (List.map Token.keyword_text Token.keywords
    @ [ "x"; "it"; "Some"; "json.Value"; "_"; "1"; "2.5"; "3d"; "5s"; "0xFF" ]
    @ List.map Token.punct_text Token.puncts_longest_first
    @ [ "\"s\""; "\"a #{x} b\""; "\"#{"; "\"\"\"\n  t\n  \"\"\""; "r\"raw\""; "~d\"x\"" ]
    @ [ "/re/i"; "<<1: u8>>"; "\n"; "\n"; "\n"; " "; "{"; "}"; "("; ")"; "//c\n"; "///d\n" ])

let token_soup =
  QCheck.Gen.(
    map (String.concat " ")
      (list_size (0 -- 80) (map (fun i -> words.(i)) (0 -- (Array.length words - 1)))))

let corpus =
  let dir = "../../examples" in
  Sys.readdir dir |> Array.to_list
  |> List.filter (fun name -> Filename.check_suffix name ".mori")
  |> List.sort compare
  |> List.map (fun name -> In_channel.with_open_bin (Filename.concat dir name) In_channel.input_all)
  |> Array.of_list

(* One edit: delete a short range, or insert a word, at a random offset. *)
let edit text =
  QCheck.Gen.(
    let n = String.length text in
    let* at = 0 -- n in
    let* delete = bool in
    if delete then
      let* length = 1 -- 12 in
      let stop = min n (at + length) in
      return (String.sub text 0 at ^ String.sub text stop (n - stop))
    else
      let* i = 0 -- (Array.length words - 1) in
      return (String.sub text 0 at ^ words.(i) ^ String.sub text at (n - at)))

let edited_corpus =
  QCheck.Gen.(
    let* file = 0 -- (Array.length corpus - 1) in
    let* edits = 1 -- 4 in
    let rec apply text k = if k = 0 then return text else edit text >>= fun t -> apply t (k - 1) in
    apply corpus.(file) edits)

let property ~count name gen =
  QCheck.Test.make ~count ~name (QCheck.make ~print:(Printf.sprintf "%S") gen) parses_safely

let%expect_test "the parser never raises and its diagnostics stay in the file" =
  List.iter QCheck.Test.check_exn
    [
      property ~count:2000 "random bytes" QCheck.Gen.(string_size (0 -- 200));
      property ~count:4000 "Mori tokens" token_soup;
      property ~count:1000 "corpus files with a few edits" edited_corpus;
    ];
  [%expect {| |}]
