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

let%expect_test "codes are unique and numbered in order" =
  let ids = List.map (fun (c : Codes.t) -> c.id) Codes.all in
  let expected = List.mapi (fun i _ -> Printf.sprintf "E%04d" (i + 1)) ids in
  if ids <> expected then print_endline ("codes are " ^ String.concat " " ids);
  [%expect {| |}]
