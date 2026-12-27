(* CLAUDE.md asks every diagnostic code for a page in docs/errors and a cram test.
   This test reads both, so a code added without them fails the build. *)

open Mori_diag

let read path = In_channel.with_open_bin path In_channel.input_all

let cram_tests () =
  Sys.readdir "../cram" |> Array.to_list
  |> List.filter (fun name -> Filename.check_suffix name ".t")
  |> List.map (fun name -> read (Filename.concat "../cram" name))

let contains text pattern =
  let n = String.length pattern in
  let rec from i = i + n <= String.length text && (String.sub text i n = pattern || from (i + 1)) in
  from 0

let problems (code : Codes.t) ~crams =
  let page = Printf.sprintf "../../docs/errors/%s.md" code.id in
  let heading = Printf.sprintf "# %s: %s\n" code.id code.title in
  let page_problem =
    if not (Sys.file_exists page) then [ "has no page " ^ page ]
    else if not (String.starts_with ~prefix:heading (read page)) then
      [ Printf.sprintf "page should start with %S" heading ]
    else []
  in
  let shown = Printf.sprintf "[%s]" code.id in
  let cram_problem =
    if List.exists (fun cram -> contains cram shown) crams then []
    else [ "appears in no cram test" ]
  in
  List.map (fun p -> code.id ^ " " ^ p) (page_problem @ cram_problem)

let%expect_test "every code has a page and a cram test" =
  let crams = cram_tests () in
  List.iter print_endline (List.concat_map (problems ~crams) Codes.all);
  [%expect {| |}]

(* The other way round: a code declared but left out of [Codes.all] would have a page that `mori
   explain` cannot find. *)
let%expect_test "every page is of a listed code" =
  let known = Codes.retired @ List.map (fun (c : Codes.t) -> c.id) Codes.all in
  Sys.readdir "../../docs/errors" |> Array.to_list |> List.sort String.compare
  |> List.filter (fun name -> Filename.check_suffix name ".md")
  |> List.iter (fun name ->
      let id = Filename.chop_suffix name ".md" in
      if id <> "README" && not (List.mem id known) then
        print_endline (id ^ " has a page and is not in Codes.all"));
  [%expect {| |}]

(* Error codes start with E, warnings with W and holes with H; each prefix is numbered from
   1, in the order the registry lists them. A retired code keeps its number and its page. *)
let%expect_test "codes are unique and numbered in order" =
  let ids = List.map (fun (c : Codes.t) -> c.id) Codes.all in
  let numbered prefix =
    let mine =
      List.filter (fun id -> String.starts_with ~prefix id) (ids @ Codes.retired)
      |> List.sort_uniq String.compare
    in
    List.mapi (fun i id -> (id, Printf.sprintf "%s%04d" prefix (i + 1))) mine
  in
  List.iter
    (fun (id, expected) -> if id <> expected then Printf.printf "%s should be %s\n" id expected)
    (numbered "E" @ numbered "W" @ numbered "H");
  List.iter
    (fun id ->
      if not (List.exists (fun prefix -> String.starts_with ~prefix id) [ "E"; "W"; "H" ]) then
        print_endline (id ^ " starts with none of E, W and H"))
    ids;
  List.iter
    (fun id ->
      if List.mem id ids then print_endline (id ^ " is retired and in use");
      if not (contains (read (Printf.sprintf "../../docs/errors/%s.md" id)) "no longer") then
        print_endline (id ^ " has no page that says it is retired"))
    Codes.retired;
  [%expect {| |}]

(* The text of each string in an OCaml file, by OCaml's own lexer, which skips comments. *)
let strings path =
  let lexbuf = Lexing.from_string (read path) in
  let rec go found =
    match Lexer.token lexbuf with
    | Parser.EOF -> List.rev found
    | STRING (text, _, _) -> go (text :: found)
    | _ -> go found
  in
  Lexer.init ();
  go []

let rec sources dir =
  Sys.readdir dir |> Array.to_list |> List.sort String.compare
  |> List.concat_map (fun name ->
      let path = Filename.concat dir name in
      if Sys.is_directory path then if name.[0] = '.' then [] else sources path
      else if Filename.check_suffix name ".ml" then [ path ]
      else [])

(* Someone with an error has the error's page and not this repository, so neither a message nor a page
   sends them to a decision record or to a section of the design (D0174). The comments in the C that Mori writes may, since they are
   for whoever works on the compiler, and so may the prelude and the runtime, which two generated
   files hold as strings. *)
let%expect_test "no message or error page cites a record or the design" =
  let cited =
    Re.(
      compile
        (alt
           [
             seq [ bow; char 'D'; char '0'; repn digit 3 (Some 3); eow ];
             seq [ str "(design"; set ":," ];
             seq [ alt [ str "design"; str "grammar"; str "decisions"; str "PLAN" ]; str ".md" ];
           ]))
  in
  let comment text =
    let text = String.trim text in
    String.starts_with ~prefix:"/*" text || String.starts_with ~prefix:"//" text
  in
  let report path texts =
    List.iter
      (fun text ->
        Option.iter
          (fun found -> Printf.printf "%s cites %s\n" path (Re.Group.get found 0))
          (Re.exec_opt cited text))
      texts
  in
  let generated path =
    List.mem (Filename.basename path) [ "checked_prelude.ml"; "runtime_files.ml" ]
  in
  let files =
    List.filter (fun path -> not (generated path)) (sources "../../lib" @ sources "../../bin")
  in
  if List.length files < 100 then print_endline "the compiler's sources are missing";
  List.iter (fun path -> report path (List.filter (fun s -> not (comment s)) (strings path))) files;
  Sys.readdir "../../docs/errors" |> Array.to_list |> List.sort String.compare
  |> List.iter (fun name ->
      let path = Filename.concat "../../docs/errors" name in
      report path [ read path ]);
  [%expect {| ../../lib/native/lower.ml cites PLAN.md |}]
