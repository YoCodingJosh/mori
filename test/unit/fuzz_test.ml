(* A short look for programs that make the compiler raise (test/fuzz): the same few thousand each
   time. A longer look, at others, is `dune exec test/fuzz/main.exe`. *)

open Mori_fuzz

let%expect_test "changed programs are rejected or run, and never raise" =
  let seeds = Seeds.all ~root:"../.." in
  (* What the programs print would be the test's output, so it goes elsewhere. *)
  flush_all ();
  let nowhere = Unix.openfile "/dev/null" [ O_WRONLY ] 0 in
  let out = Unix.dup Unix.stdout and err = Unix.dup Unix.stderr in
  Unix.dup2 nowhere Unix.stdout;
  Unix.dup2 nowhere Unix.stderr;
  let raised =
    List.filter_map
      (fun n ->
        match Oracle.outcome (Mutate.program ~seeds ~seed:0 n) with
        | Raised what -> Some (n, what)
        | Rejected | Passed -> None)
      (List.init 3000 Fun.id)
  in
  flush_all ();
  Unix.dup2 out Unix.stdout;
  Unix.dup2 err Unix.stderr;
  List.iter Unix.close [ nowhere; out; err ];
  List.iter
    (fun (n, what) ->
      Printf.printf "dune exec test/fuzz/main.exe -- --seed 0 --show %d: %s\n" n what)
    raised;
  [%expect {| |}]
