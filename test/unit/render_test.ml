(* The human renderer: carets under the right characters, secondary labels, notes and
   fixes, and color only when asked. *)

open Mori_diag

let src = Source.make ~id:0 ~path:"r.mori" "let 森 = f(1,\n\t2\nlet x = 3\n"
let span start stop = Span.make ~file:0 ~start ~stop
let code = { Codes.id = "E9999"; title = "test" }

let%expect_test "labels on several lines, carets past wide characters and tabs" =
  let d =
    Diagnostic.error code (span 16 17) "expected `)`" ~label:"here"
      ~labels:[ Diagnostic.label (span 11 12) "this `(` is never closed" ]
      ~notes:[ "a note" ]
      ~fixes:[ Diagnostic.fix "close the call" [ Diagnostic.replace (span 16 16) ")" ] ]
  in
  print_string (Render.text ~source:(fun _ -> src) d);
  [%expect
    {|
    error[E9999]: expected `)`
     --> r.mori:2:2
      |
    1 | let 森 = f(1,
      |           - this `(` is never closed
    2 |     2
      |     ^ here
      = note: a note
      = help: close the call
    |}]

let%expect_test "color wraps the parts in ANSI styles" =
  let d = Diagnostic.warning code (span 0 3) "a warning" in
  print_string (String.escaped (Render.text ~color:true ~source:(fun _ -> src) d));
  [%expect
    {| \027[1;33mwarning[E9999]\027[0m\027[1m: a warning\027[0m\n \027[1;34m-->\027[0m r.mori:1:1\n  \027[1;34m|\027[0m\n\027[1;34m1 \027[0m\027[1;34m|\027[0m let \230\163\174 = f(1,\n  \027[1;34m|\027[0m \027[1;31m^^^\027[0m\n\n |}]
