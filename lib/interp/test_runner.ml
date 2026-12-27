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

let failed_line ~position t (c : Rt.crashed) =
  let report = String.concat "\n" (c.message :: Trace.lines ~position ~bottom:Test c) in
  Printf.printf "%s ... FAILED\n%s\n%!" (title t) (indent report)

type test = {
  case : Mori_core.Ir.test_case;
  body : (unit -> V.t) Lazy.t;
      (** its body, compiled once: compiling notes each call site for good (Rt.site) *)
}

type t = {
  rt : Rt.t;
  position : Mori_diag.Span.t -> string;
  tests : test list;
  mutable simulating : test list;
      (** those whose latest run called `simulate`, which is what `--explore` repeats (D0172) *)
}
(** A program's tests, loaded to run. *)

let load rt (program : Mori_core.Ir.program) ~position =
  let compile = Eval.prepare rt program in
  let test (case : Mori_core.Ir.test_case) = { case; body = lazy (compile case.test_body) } in
  { rt; position; tests = List.map test program.tests; simulating = [] }

(* Runs one test, and gives the crash that failed it, if one did. *)
let attempt { rt; _ } t =
  rt.st.test_name <- t.case.test_name;
  rt.st.cases <- 0;
  rt.st.runs <- 0;
  match Rt.catching rt (fun () -> Sched.main rt (Lazy.force t.body)) with
  | Ok _ -> None
  | Error c -> Some c

(* Runs one test, printing its line. *)
let run_one loaded t =
  let crash = attempt loaded t in
  (match crash with
  | None -> Printf.printf "%s ... ok%s\n%!" (title t.case) (counts loaded.rt)
  | Some c -> failed_line ~position:loaded.position t.case c);
  if Option.is_none crash then Passed else Failed

(** Runs every test, and says whether all passed. *)
let run loaded =
  let outcomes =
    List.map
      (fun t ->
        let outcome = run_one loaded t in
        if loaded.rt.st.runs > 0 then loaded.simulating <- loaded.simulating @ [ t ];
        outcome)
      loaded.tests
  in
  let passed = List.length (List.filter (( = ) Passed) outcomes) in
  let failed = List.length outcomes - passed in
  Printf.printf "%d passed, %d failed\n%!" passed failed;
  failed = 0

(** Runs [t] whole with [seed], as `--seed` would, printing its line only if it fails. Gives whether
    it passed, and how many simulated runs it made. *)
let replay loaded t seed =
  loaded.rt.st.replay <- Some seed;
  let crash = attempt loaded t in
  Option.iter (failed_line ~position:loaded.position t.case) crash;
  (Option.is_none crash, loaded.rt.st.runs)
