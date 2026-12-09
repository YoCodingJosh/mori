open Mori_diag

let show src offset =
  let { Source.line; column } = Source.position src offset in
  Printf.printf "%d -> %d:%d\n" offset line column

let%expect_test "offsets become lines and columns" =
  let src = Source.make ~id:0 ~path:"t.mori" "ab\ncd\n\nefg" in
  List.iter (show src) [ 0; 1; 2; 3; 5; 6; 7; 10 ];
  [%expect
    {|
    0 -> 1:1
    1 -> 1:2
    2 -> 1:3
    3 -> 2:1
    5 -> 2:3
    6 -> 3:1
    7 -> 4:1
    10 -> 4:4
    |}]

let%expect_test "columns count characters, not bytes" =
  (* 森 is three bytes in UTF-8. *)
  let src = Source.make ~id:0 ~path:"t.mori" "\"森は\" x" in
  List.iter (show src) [ 1; 4; 7; 8; 10 ];
  [%expect {|
    1 -> 1:2
    4 -> 1:3
    7 -> 1:4
    8 -> 1:5
    10 -> 1:7
    |}]

let%expect_test "line text drops the newline and a carriage return" =
  let src = Source.make ~id:0 ~path:"t.mori" "one\r\ntwo\n" in
  for line = 1 to Source.line_count src do
    Printf.printf "%d: %S\n" line (Source.line_text src line)
  done;
  [%expect {|
    1: "one"
    2: "two"
    3: ""
    |}]

let%expect_test "an offset past the end is a compiler bug" =
  let src = Source.make ~id:0 ~path:"t.mori" "x" in
  (try ignore (Source.position src 2) with Ice.Ice message -> print_endline message);
  [%expect {| Source.position: offset 2 outside t.mori (1 bytes) |}]
