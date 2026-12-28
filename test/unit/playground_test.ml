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

(* {1 Questions about the text} *)

let at op ?(modules = []) marked =
  let i = String.index marked '^' in
  let source = String.sub marked 0 i ^ String.sub marked (i + 1) (String.length marked - i - 1) in
  let request = ("offset", `Int i) :: ("modules", `Assoc modules) :: program op source in
  Yojson.Safe.from_string (Mori_playground.Api.handle (Yojson.Safe.to_string (`Assoc request)))

let field name = function
  | `Assoc fields -> Option.value (List.assoc_opt name fields) ~default:`Null
  | _ -> `Null

(* The first few completions at the `^`, with what the first one says. *)
let complete ?modules marked =
  let answer = at "complete" ?modules marked in
  match field "items" answer with
  | `List items ->
      let some = List.filteri (fun i _ -> i < 4) items in
      Printf.printf "from %s, %d:"
        (Yojson.Safe.to_string (field "start" answer))
        (List.length items);
      List.iter (fun i -> Printf.printf " %s" (Yojson.Safe.to_string (field "text" i))) some;
      print_newline ();
      Option.iter (fun i -> print_endline (Yojson.Safe.to_string i)) (List.nth_opt items 0)
  | _ -> print_endline (Yojson.Safe.to_string answer)

let%expect_test "a name is completed where the editor asks, in bytes" =
  complete "type Leaf = { width: Int }\nlet leaf = Leaf { width: 1 }\nprint(\"森\" + leaf.^)\n";
  complete "/// Adds one.\nfn bump(_ n: Int) -> Int { n + 1 }\nprint(bu^)\n";
  [%expect
    {|
    from 75, 1: "width"
    {"text":"width","detail":"Int","docs":""}
    from 55, 109: "bump" "Clock" "Crashed" "Dir"
    {"text":"bump","detail":"fn bump(_ n: Int) -> Int","docs":"Adds one."}
    |}]

let%expect_test "a method whose only call is `()` says so" =
  let calls marked =
    match field "items" (at "complete" marked) with
    | `List items ->
        let called i = field "calls" i = `Bool true in
        let names = List.map (fun i -> Yojson.Safe.to_string (field "text" i)) in
        let yes, no = List.partition called items in
        let first = List.filteri (fun i _ -> i < 6) in
        Printf.printf "yes: %s\nno: %s\n"
          (String.concat " " (names (first yes)))
          (String.concat " " (names (first no)))
    | json -> print_endline (Yojson.Safe.to_string json)
  in
  calls "let text = \"Mori\"\nprint(text.up^)\n";
  calls
    "type Leaf = { width: Int, grow: () -> Int }\n\
     fn Leaf.area(self) -> Int { self.width }\n\
     fn Leaf.scale(self) -> Int { 1 }\n\
     fn Leaf.scale(self, by n: Int) -> Int { n }\n\
     fn Leaf.wider(self, than n: Int) -> Bool { self.width > n }\n\
     fn Leaf.make() -> Int { 1 }\n\
     let leaf = Leaf { width: 1, grow: { 2 } }\n\
     print(leaf.^)\n";
  calls "actor Pen {\n  on lift() {}\n  on draw(_ n: Int) {}\n}\nlet pen = spawn Pen()\npen.^\n";
  calls "type Leaf = { width: Int }\nfn Leaf.area(self) -> Int { self.width }\nlet f = Leaf.^\n";
  [%expect
    {|
    yes: "capitalized" "chars" "is_empty" "length" "lines" "lower"
    no: "contains" "drop" "drop_last" "ends_with" "pad_left" "pad_right"
    yes: "area"
    no: "grow" "width" "scale" "wider"
    yes: "lift"
    no: "draw"
    yes:
    no: "area"
    |}]

let%expect_test "an import is completed from the request's modules" =
  let greet = "module Greet\n\npub fn greeting() -> String { \"hi\" }\n" in
  let modules = [ ("lib/greet.mori", `String greet); ("main.mori", `String "") ] in
  complete ~modules "import ^\n";
  complete ~modules "import lib/^\n";
  complete ~modules "import lib/greet.{^}\n";
  [%expect
    {|
    from 7, 2: "std/" "lib/"
    {"text":"std/","detail":"","docs":""}
    from 11, 1: "greet"
    {"text":"greet","detail":"","docs":""}
    from 18, 1: "greeting"
    {"text":"greeting","detail":"pub fn greeting() -> String","docs":""}
    |}]

let%expect_test "a name shows its declaration and docs, and other code its type" =
  let hover marked = print_endline (Yojson.Safe.to_string (at "hover" marked)) in
  hover "/// Adds one.\nfn bump(_ n: Int) -> Int { n + 1 }\nprint(\"#{bu^mp(1)}\")\n";
  hover "let ok = 1 ^< 2\nlet broken: Int = \"a\"\n";
  hover "let a = 1\n^\n";
  [%expect
    {|
    {"start":58,"end":62,"code":"fn bump(_ n: Int) -> Int","docs":"Adds one."}
    {"start":9,"end":14,"code":"Bool","docs":""}
    {}
    |}]

let%expect_test "asking runs no code, and an offset is in the text" =
  complete
    "comptime fn spin(n: Int) -> Int { if n < 0 { 0 } else { spin(n + 1) } }\n\
     const forever = spin(0)\n\
     let m = forever.^\n";
  ask (("offset", `Int 9) :: program "hover" "let a");
  [%expect
    {|
    from 112, 21: "abs" "bit_and" "bit_not" "bit_or"
    {"text":"abs","detail":"pub fn Int.abs(self) -> Int","docs":"The number without its sign. It crashes for the smallest `Int`, whose opposite does not fit.\n\n> (-3).abs()\n3","calls":true}
    {"error":"`offset` is missing or malformed"}
    |}]

(* {1 Files in memory} *)

module Files = Mori_interp.Files

let show what f =
  match f () with
  | text -> Printf.printf "%s: %s\n" what text
  | exception Files.Refused Missing -> Printf.printf "%s: missing\n" what
  | exception Files.Refused Beyond -> Printf.printf "%s: outside\n" what
  | exception Files.Refused (Because why) -> Printf.printf "%s: %s\n" what why

let%expect_test "files in memory need their directory, and no path climbs past the root" =
  let files = Files.in_memory () in
  let write path text () =
    files.write "." path text;
    "written"
  in
  let read path () = files.read "." path in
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
  let append path text () =
    files.append "." path text;
    files.read "." path
  and list path () =
    files.list "." path
    |> List.map (fun (name, (kind : Files.kind)) ->
        match kind with Directory -> name ^ "/" | File -> name | Symlink | Other -> "?")
    |> String.concat " "
  in
  show "added to" (append "a/b/c.txt" "2");
  show "added to nothing" (append "a/b/a.txt" "3");
  show "added to a directory" (append "a/b" "4");
  show "the root's list" (list "");
  show "a list" (list "a/x/../b");
  show "a file's list" (list "a/b/c.txt");
  show "no list" (list "b");
  [%expect
    {|
    no directory: missing
    with it: written
    by another path: 1
    from above the root: 1
    a directory: is a directory
    over a directory: is a directory
    a directory over a file: not a directory
    added to: 12
    added to nothing: 3
    added to a directory: is a directory
    the root's list: a/
    a list: a.txt c.txt
    a file's list: not a directory
    no list: missing
    |}]

let%expect_test "each run starts with no files" =
  show "another run's" (fun () -> (Files.in_memory ()).read "." "a/b/c.txt");
  [%expect {| another run's: missing |}]

(* `env.random` gives what the system's bytes say and nothing else, and a program stops when there are
   none (D0169). *)
let%expect_test "where random strings come from" =
  let draw read =
    let source =
      "import std/random.{UrlSafe}\nprint(env.random.string(length: 12, from: UrlSafe))\n"
    in
    print_endline
      (Mori_playground.Api.handle ~entropy:(Mori_interp.Entropy.make read)
         (Yojson.Safe.to_string (`Assoc [ ("op", `String "run"); ("source", `String source) ])))
  in
  draw (fun n -> Some (String.make n '\000'));
  draw (fun n -> Some (String.make n '\255'));
  draw (fun _ -> None);
  [%expect
    {|
    AAAAAAAAAAAA
    {"diagnostics":[],"report":"","exit":0}
    ____________
    {"diagnostics":[],"report":"","exit":0}
    crash: the system gave no random bytes
      at main.mori:2:7
    {"diagnostics":[],"report":"","exit":101}
    |}]
