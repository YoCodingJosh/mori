(* `mori test` (D0039): runs a file's doc examples and tests in file order, and prints one
   line for each, `example at line 9 ... ok`, `test "name" ... ok (100 cases)` or
   `test "name" ... ok (200 runs)` (D0048), then `N passed, M failed`. A failure prints what went wrong under its line, indented, with
   where. *)

module V = Value

type outcome = Passed | Failed

let title (t : Mori_core.Ir.test_case) =
  if t.example then t.test_name else Printf.sprintf "test %S" t.test_name

let indent text = String.concat "\n" (List.map (fun l -> "  " ^ l) (String.split_on_char '\n' text))

(* What a passing test's line says it ran, besides its body: [ (100 cases)], [ (200 runs)]. *)
let counts (rt : Rt.t) =
  let count n one = if n = 1 then "1 " ^ one else Printf.sprintf "%d %ss" n one in
  match
    List.filter_map
      (fun (n, one) -> if n > 0 then Some (count n one) else None)
      [ (rt.st.cases, "case"); (rt.st.runs, "run") ]
  with
  | [] -> ""
  | parts -> Printf.sprintf " (%s)" (String.concat ", " parts)

(* Runs one test, printing its line. *)
let run_one (rt : Rt.t) eval ~position (t : Mori_core.Ir.test_case) =
  rt.st.test_name <- t.test_name;
  rt.st.cases <- 0;
  rt.st.runs <- 0;
  match Rt.catching rt (fun () -> eval t.test_body) with
  | Ok _ ->
      Printf.printf "%s ... ok%s\n%!" (title t) (counts rt);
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
