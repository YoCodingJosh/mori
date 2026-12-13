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
  rt.st.test_name <- t.test_name;
  rt.st.cases <- 0;
  match Rt.catching rt (fun () -> eval t.test_body) with
  | Ok _ ->
      let cases = if rt.st.cases > 0 then Printf.sprintf " (%d cases)" rt.st.cases else "" in
      Printf.printf "%s ... ok%s\n%!" (title t) cases;
      Passed
  | Error c ->
      let report = String.concat "\n" (c.message :: Trace.lines ~position ~bottom:Test c) in
      Printf.printf "%s ... FAILED\n%s\n%!" (title t) (indent report);
      Failed

(** Runs every test in [program], and says whether all passed. *)
let run rt (program : Mori_core.Ir.program) ~position =
  let eval = Eval.load rt program in
  let outcomes = List.map (run_one rt eval ~position) program.tests in
  let passed = List.length (List.filter (( = ) Passed) outcomes) in
  let failed = List.length outcomes - passed in
  Printf.printf "%d passed, %d failed\n%!" passed failed;
  failed = 0
