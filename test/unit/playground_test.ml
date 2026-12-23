(* The playground's requests (D0142), without a browser: playground/test/ runs them in one. *)

let ask fields = print_endline (Mori_playground.Api.handle (Yojson.Safe.to_string (`Assoc fields)))
let program op source = [ ("op", `String op); ("source", `String source) ]

let%expect_test "formatting gives the text" =
  ask (program "format" "let  x=1\n");
  [%expect {| {"diagnostics":[],"report":"","text":"let x = 1\n"} |}]

let%expect_test "a program's error exit is its answer's, not the process's" =
  ask
    (program "run"
       "module Main\n\npub fn main(env: Env) -> Result[(), String] {\n  Err(\"no\")\n}\n");
  [%expect {|
    error: no
    {"diagnostics":[],"report":"","exit":1}
    |}]

let%expect_test "an import reads the request's modules" =
  let source = "import lib/greet.{greeting}\n\nprint(greeting())\n" in
  let greet = "module Greet\n\npub fn greeting() -> String {\n  \"hi\"\n}\n" in
  ask (("modules", `Assoc [ ("lib/greet.mori", `String greet) ]) :: program "run" source);
  [%expect {|
    hi
    {"diagnostics":[],"report":"","exit":0}
    |}]

let%expect_test "arguments that are not strings, seeds that are not hex and unknown operations" =
  ask (("args", `List [ `Int 1 ]) :: program "run" "");
  ask (("seed", `String "xyz") :: program "run" "");
  ask (program "dance" "");
  print_endline (Mori_playground.Api.handle "not json");
  [%expect
    {|
    {"error":"`args` is missing or malformed"}
    {"error":"`seed` is missing or malformed"}
    {"error":"there is no operation `dance`"}
    {"error":"Line 1, bytes 0-8:\nInvalid token 'not json'"}
    |}]

(* {1 Files in memory} *)

module Files = Mori_interp.Files

let show what f =
  match f () with
  | text -> Printf.printf "%s: %s\n" what text
  | exception Sys_error why -> Printf.printf "%s: error: %s\n" what why

let%expect_test "files in memory need their directory, and no path climbs past the root" =
  let files = Files.in_memory () in
  let write path text () =
    files.write path text;
    "written"
  in
  let read path () = files.read path in
  show "no directory" (write "a/b/c.txt" "1");
  files.make_dir "a/b";
  show "with it" (write "a/b/c.txt" "1");
  show "by another path" (read "./a/x/../b//c.txt");
  show "from above the root" (read "../../a/b/c.txt");
  show "a directory" (read "a/b");
  show "over a directory" (write "a/b" "2");
  show "a directory over a file" (fun () ->
      files.make_dir "a/b/c.txt/d";
      "made");
  [%expect
    {|
    no directory: error: a/b/c.txt: no such file or directory
    with it: written
    by another path: 1
    from above the root: 1
    a directory: error: a/b: no such file or directory
    over a directory: error: a/b: no such file or directory
    a directory over a file: error: a/b/c.txt/d: no such file or directory
    |}]

let%expect_test "each run starts with no files" =
  show "another run's" (fun () -> (Files.in_memory ()).read "a/b/c.txt");
  [%expect {| another run's: error: a/b/c.txt: no such file or directory |}]
