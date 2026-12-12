(* `mori test` (D0039): runs a file's doc examples and tests in file order, and prints one
   line for each, `example at line 9 ... ok` or `test "name" ... ok (100 cases)`, then
   `N passed, M failed`. A failure prints what went wrong under its line, indented, with
   where. *)

module V = Value

type outcome = Passed | Failed

let title (t : Mori_core.Ir.test_case) =
  if t.example then t.test_name else Printf.sprintf "test %S" t.test_name

let indent text = String.concat "\n" (List.map (fun l -> "  " ^ l) (String.split_on_char '\n' text))

(* Runs one test, printing its line. *)
let run_one (rt : Rt.t) eval ~position (t : Mori_core.Ir.test_case) =
  rt.test_name <- t.test_name;
  rt.cases <- 0;
  match eval t.test_body with
  | _ ->
      let cases = if rt.cases > 0 then Printf.sprintf " (%d cases)" rt.cases else "" in
      Printf.printf "%s ... ok%s\n%!" (title t) cases;
      Passed
  | exception V.Crash { message; at } ->
      Printf.printf "%s ... FAILED\n%s\n  at %s\n%!" (title t) (indent message) (position at);
      Failed

(** Runs every test in [program], and says whether all passed. *)
let run rt (program : Mori_core.Ir.program) ~position =
  let eval = Eval.load rt program in
  let outcomes = List.map (run_one rt eval ~position) program.tests in
  let passed = List.length (List.filter (( = ) Passed) outcomes) in
  let failed = List.length outcomes - passed in
  Printf.printf "%d passed, %d failed\n%!" passed failed;
  failed = 0
