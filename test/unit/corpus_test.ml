(* The M2 and M3 gates: every corpus file lexes and parses without a diagnostic. *)

open Mori_diag
open Mori_syntax

let mori_files dir =
  Sys.readdir dir |> Array.to_list
  |> List.filter (fun name -> Filename.check_suffix name ".mori")
  |> List.sort compare
  |> List.map (Filename.concat dir)

let%expect_test "every corpus file lexes and parses cleanly" =
  let files = mori_files "../../examples" @ mori_files "../../examples/lib" in
  List.iteri
    (fun id path ->
      let src = Source.make ~id ~path (In_channel.with_open_bin path In_channel.input_all) in
      let result = Parser.parse src in
      List.iter
        (fun d -> print_string (Render.text ~source:(fun _ -> src) d))
        (Parser.diagnostics result))
    files;
  Printf.printf "%d files\n" (List.length files);
  [%expect {| 27 files |}]
