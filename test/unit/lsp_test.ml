(* The language server (D0144), as an editor talks to it but without a process: a message in,
   messages out. lsp.t runs the command itself. *)

open Mori_lsp

type json = Yojson.Safe.t

let note server name params =
  let message : json =
    `Assoc [ ("jsonrpc", `String "2.0"); ("method", `String name); ("params", params) ]
  in
  assert (Server.handle server (Yojson.Safe.to_string message) = [])

let field name : json -> json = function
  | `Assoc fields -> Option.value (List.assoc_opt name fields) ~default:`Null
  | _ -> `Null

let path names json = List.fold_left (fun json name -> field name json) json names

(** The result of a request, or its error. *)
let ask server name params =
  let message : json =
    `Assoc
      [ ("jsonrpc", `String "2.0"); ("id", `Int 1); ("method", `String name); ("params", params) ]
  in
  match Server.handle server (Yojson.Safe.to_string message) with
  | [ reply ] -> if field "error" reply = `Null then field "result" reply else field "error" reply
  | _ -> failwith "a request has one reply"

let start ?(encodings = []) () =
  let server =
    Server.create ~version:"test"
      ~std_file:(fun name _ -> Some ("/std/" ^ name))
      ~is_std:(fun path -> Filename.dirname path = "/std")
      ()
  in
  let encodings = `List (List.map (fun e -> `String e) encodings) in
  ignore
    (ask server "initialize"
       (`Assoc
          [ ("capabilities", `Assoc [ ("general", `Assoc [ ("positionEncodings", encodings) ]) ]) ]));
  server

let uri path = `String ("file://" ^ path)

let open_ server path text =
  note server "textDocument/didOpen"
    (`Assoc
       [
         ("textDocument", `Assoc [ ("uri", uri path); ("version", `Int 1); ("text", `String text) ]);
       ])

let change server path text =
  note server "textDocument/didChange"
    (`Assoc
       [
         ("textDocument", `Assoc [ ("uri", uri path); ("version", `Int 2) ]);
         ("contentChanges", `List [ `Assoc [ ("text", `String text) ] ]);
       ])

let close server path =
  note server "textDocument/didClose" (`Assoc [ ("textDocument", `Assoc [ ("uri", uri path) ]) ])

let line_char json =
  match (path [ "start"; "line" ] json, path [ "start"; "character" ] json) with
  | `Int l, `Int c -> Printf.sprintf "%d:%d" l c
  | _ -> "?"

let text = function `String s -> s | json -> Yojson.Safe.to_string json

(* Prints what the server publishes once it has checked what changed. *)
let settle server =
  List.iter
    (fun message ->
      let params = field "params" message in
      Printf.printf "%s\n" (text (field "uri" params));
      match field "diagnostics" params with
      | `List [] -> print_endline "  nothing"
      | `List ds ->
          List.iter
            (fun d ->
              Printf.printf "  %s %s %s\n"
                (line_char (field "range" d))
                (text (field "code" d))
                (String.concat " | " (String.split_on_char '\n' (text (field "message" d)))))
            ds
      | _ -> failwith "diagnostics should be a list")
    (Server.settle server)

(* [text] with its first `^` taken out, and the position it marked. *)
let marked text =
  let i = String.index text '^' in
  let before = String.sub text 0 i in
  let line = List.length (String.split_on_char '\n' before) - 1 in
  let start = match String.rindex_opt before '\n' with Some n -> n + 1 | None -> 0 in
  (before ^ String.sub text (i + 1) (String.length text - i - 1), line, i - start)

let position path line character =
  `Assoc
    [
      ("textDocument", `Assoc [ ("uri", uri path) ]);
      ("position", `Assoc [ ("line", `Int line); ("character", `Int character) ]);
    ]

(* What hovering and going to the definition give at the `^` in [source]. *)
let point ?(show_text = true) source =
  let server = start () in
  let source, line, character = marked source in
  open_ server "/p/main.mori" source;
  let at = position "/p/main.mori" line character in
  let hover = ask server "textDocument/hover" at in
  if show_text then print_endline (text (path [ "contents"; "value" ] hover));
  match ask server "textDocument/definition" at with
  | `List [] -> print_endline "defined nowhere"
  | `List places ->
      List.iter
        (fun p ->
          Printf.printf "defined at %s %s\n" (text (field "uri" p)) (line_char (field "range" p)))
        places
  | json -> print_endline (text json)

(** {1 Diagnostics} *)

let%expect_test "diagnostics come with their labels and notes, and go when they are fixed" =
  let server = start () in
  open_ server "/p/a b.mori" "let n: Int = \"one\"\n";
  settle server;
  (* Nothing changed, so there is nothing to say. *)
  settle server;
  change server "/p/a b.mori" "let n: Int = 1\n";
  settle server;
  [%expect
    {|
    file:///p/a b.mori
      0:13 E0057 expected `Int`, found `String` | expected `Int`
    file:///p/a b.mori
      nothing
    |}]

let%expect_test "an import is read from the editor, then from the disk" =
  let server = start () in
  open_ server "/p/main.mori" "import lib/greet.{greeting}\n\nprint(greeting())\n";
  settle server;
  open_ server "/p/lib/greet.mori" "module Greet\n\npub fn greeting() -> String { 1 }\n";
  settle server;
  change server "/p/lib/greet.mori" "module Greet\n\npub fn greeting() -> String { \"hi\" }\n";
  settle server;
  close server "/p/lib/greet.mori";
  settle server;
  [%expect
    {|
    file:///p/main.mori
      0:7 E0043 there is no module `lib/greet` | note: looked for /p/lib/greet.mori
      2:6 E0041 unknown name `greeting`
    file:///p/lib/greet.mori
      2:30 E0057 expected `String`, found an integer | an integer literal | note: an integer literal has an integer type; a Float is written `2.0` and a Decimal `2d` (D0031)
    file:///p/main.mori
      nothing
    file:///p/lib/greet.mori
      nothing
    file:///p/main.mori
      0:7 E0043 there is no module `lib/greet` | note: looked for /p/lib/greet.mori
      2:6 E0041 unknown name `greeting`
    |}]

let%expect_test "code that never finishes compiling is stopped, and the rest still answers" =
  let source =
    "comptime fn spin(n: Int) -> Int {\n\
    \  if n < 0 { 0 } else { spin(n + 1) }\n\
     }\n\
     const ^forever = spin(0)\n"
  in
  point source;
  [%expect
    {|
    ```mori
    const forever = spin(0)
    ```
    defined at file:///p/main.mori 3:6
    |}]

(* The gate: every corpus file has the diagnostics that `mori check --json` gives. *)
let%expect_test "an editor shows what the command prints" =
  let root = "../../examples" in
  let files dir =
    Sys.readdir (Filename.concat root dir)
    |> Array.to_list
    |> List.filter (fun f -> Filename.extension f = ".mori")
    |> List.sort String.compare
    |> List.map (Filename.concat dir)
  in
  let absolute = Filename.concat (Sys.getcwd ()) root in
  (* Some examples have nothing wrong, so each is checked with its first `(` gone too. *)
  let without_paren text =
    match String.index_opt text '(' with
    | Some i -> String.sub text 0 i ^ String.sub text (i + 1) (String.length text - i - 1)
    | None -> text
  in
  let compared = ref 0 in
  let compare_ file source =
    let path_ = Filename.concat absolute file in
    let server = start ~encodings:[ "utf-8" ] () in
    open_ server path_ source;
    let shown =
      List.concat_map
        (fun m ->
          match path [ "params"; "diagnostics" ] m with
          | `List ds ->
              List.map
                (fun d ->
                  ( text (field "code" d),
                    List.hd (String.split_on_char '\n' (text (field "message" d))),
                    line_char (field "range" d) ))
                ds
          | _ -> [])
        (Server.settle server)
    in
    let read p =
      try Some (In_channel.with_open_bin p In_channel.input_all) with Sys_error _ -> None
    in
    let c =
      Mori_interp.Pipeline.check ~prelude:Mori_driver.Checked_prelude.fresh
        ~load:Mori_interp.Eval.load ~read ~root:(Filename.dirname path_) ~first_file:0 ~path:path_
        source
    in
    let printed =
      List.map
        (fun (d : Mori_diag.Diagnostic.t) ->
          let src =
            List.find (fun (s : Mori_diag.Source.t) -> s.id = d.span.file) c.resolved.sources
          in
          let line, character = Position.of_offset Utf8 src d.span.start in
          ( d.code.id,
            List.hd (String.split_on_char '\n' d.message),
            Printf.sprintf "%d:%d" line character ))
        c.diagnostics
    in
    compared := !compared + List.length printed;
    if shown <> printed then Printf.printf "%s differs\n" file
  in
  List.iter
    (fun file ->
      let source = In_channel.with_open_bin (Filename.concat absolute file) In_channel.input_all in
      compare_ file source;
      compare_ file (without_paren source))
    (files "" @ files "lib");
  Printf.printf "compared some: %b\n" (!compared > 30);
  [%expect {| compared some: true |}]

(** {1 Hover and definitions} *)

let%expect_test "a function shows its declaration and docs" =
  point
    "/// Adds one.\n\
     ///\n\
     /// It is quick.\n\
     pub fn bump(_ n: Int) -> Int { n + 1 }\n\
     print(\"#{b^ump(1)}\")\n";
  [%expect
    {|
    ```mori
    pub fn bump(_ n: Int) -> Int
    ```

    Adds one.

    It is quick.
    defined at file:///p/main.mori 3:7
    |}]

let%expect_test "methods, messages, fields, variants and bindings" =
  let program at =
    let source =
      "type Point = { x: Int, y: Int }\n\
       type Shape =\n\
      \  | Dot(at: Point)\n\
      \  | Nothing\n\n\
       fn Point.sum(self) -> Int { self.x + self.y }\n\n\
       actor Pen {\n\
      \  state drawn: Int = 0\n\n\
      \  /// Draws, and says how many.\n\
      \  on draw(_ s: Shape) -> Int {\n\
      \    drawn += 1\n\
      \    drawn\n\
      \  }\n\
       }\n\n\
       let p = Point { x: 1, y: 2 }\n\
       let pen = spawn Pen()\n\
       print(\"#{pen.draw(Dot(p))} #{p.sum()} #{p.x} #{\"hi\".length()}\")\n"
    in
    let re = Re.compile (Re.str at) in
    let start = Re.Group.start (Re.exec re source) 0 in
    let skip = String.length at - 1 in
    String.sub source 0 (start + skip)
    ^ "^"
    ^ String.sub source (start + skip) (String.length source - start - skip)
  in
  List.iter
    (fun at ->
      Printf.printf "--- %s\n" at;
      point (program at))
    [ "pen.dr"; "#{p.s"; "#{p.x"; "Point { x"; "draw(D"; "Dot(p"; "hi\".l"; "spawn P"; "    drawn" ];
  [%expect
    {|
    --- pen.dr
    ```mori
    on draw(_ s: Shape) -> Int
    ```

    Draws, and says how many.
    defined at file:///p/main.mori 11:5
    --- #{p.s
    ```mori
    fn Point.sum(self) -> Int
    ```
    defined at file:///p/main.mori 5:9
    --- #{p.x
    ```mori
    x: Int
    ```
    defined at file:///p/main.mori 0:15
    --- Point { x
    ```mori
    x: Int
    ```
    defined at file:///p/main.mori 0:15
    --- draw(D
    ```mori
    Dot(at: Point)
    ```
    defined at file:///p/main.mori 2:4
    --- Dot(p
    ```mori
    p: Point
    ```
    defined at file:///p/main.mori 17:4
    --- hi".l
    ```mori
    pub fn String.length(self) -> Int
    ```

    How many Unicode scalar values the text has.
    defined at file:///std/prelude.mori 192:14
    --- spawn P
    ```mori
    actor Pen
    ```
    defined at file:///p/main.mori 7:6
    ---     drawn
    ```mori
    state drawn: Int
    ```
    defined at file:///p/main.mori 8:8
    |}]

let%expect_test "a name in the standard library opens its source, which has no diagnostics" =
  point "import std/json\n\nlet v = json.p^arse(\"1\")\n";
  let server = start () in
  open_ server "/std/json.mori" "type Int\n";
  settle server;
  [%expect
    {|
    ```mori
    pub fn parse(_ text: String) -> Result[Value, Error]
    ```

    Parses a document. A number without a fraction or exponent is an `Int` when it fits.
    defined at file:///std/json.mori 21:7
    |}]

let%expect_test "names have answers in a file with errors" =
  point "fn twice(_ n: Int) -> Int { n * 2 }\nlet a = tw^ice(2)\nlet b =\n";
  [%expect
    {|
    ```mori
    fn twice(_ n: Int) -> Int
    ```
    defined at file:///p/main.mori 0:3
    |}]

(** {1 Positions} *)

let%expect_test "characters are UTF-16 units, or bytes when the editor offers them" =
  let source = "let t = \"\u{1F332}森\"\nlet u = \"\u{1F332}森\" + t\n" in
  List.iter
    (fun encodings ->
      let server = start ~encodings () in
      open_ server "/p/main.mori" source;
      List.iter
        (fun character ->
          let hover = ask server "textDocument/hover" (position "/p/main.mori" 1 character) in
          Printf.printf "%d: %s %s\n" character
            (line_char (field "range" hover))
            (match path [ "contents"; "value" ] hover with `String _ -> "found" | _ -> "nothing"))
        [ 8; 16; 20 ])
    [ []; [ "utf-8"; "utf-16" ] ];
  [%expect
    {|
    8: 1:8 found
    16: 1:16 found
    20: ? nothing
    8: 1:8 found
    16: 1:8 found
    20: 1:20 found
    |}]

let%test_unit "offsets survive a round trip through positions" =
  let src = Mori_diag.Source.make ~id:0 ~path:"a" "a\r\n\u{1F332}森x\n\nend" in
  List.iter
    (fun encoding ->
      List.iter
        (fun offset ->
          assert (Position.to_offset encoding src (Position.of_offset encoding src offset) = offset))
        [ 0; 1; 3; 7; 10; 11; 12; 13; 16 ];
      (* Past the end of a line is its end, and past the last line is the file's. *)
      assert (Position.to_offset encoding src (0, 99) = 1);
      assert (Position.to_offset encoding src (99, 0) = 16))
    [ Position.Utf8; Utf16 ]

let%test_unit "paths survive a round trip through URIs" =
  List.iter
    (fun path -> assert (Uri.to_path (Uri.of_path path) = Some path))
    [ "/a/b.mori"; "/a b/100%.mori"; "/森/x#y?.mori" ];
  assert (Uri.to_path "untitled:Untitled-1" = None);
  assert (Uri.to_path "file://localhost/a%20b" = Some "/a b")

(** {1 Edits} *)

(* Applies one document's edits, which are in order and apart. *)
let apply source edits =
  let src = Mori_diag.Source.make ~id:0 ~path:"a" source in
  let offset json =
    match (field "line" json, field "character" json) with
    | `Int l, `Int c -> Position.to_offset Utf16 src (l, c)
    | _ -> failwith "a position has a line and a character"
  in
  List.fold_left
    (fun text edit ->
      let start = offset (path [ "range"; "start" ] edit)
      and stop = offset (path [ "range"; "end" ] edit) in
      String.sub text 0 start
      ^ Yojson.Safe.Util.to_string (field "newText" edit)
      ^ String.sub text stop (String.length text - stop))
    source (List.rev edits)

let%expect_test "a fix is offered where its diagnostic is" =
  let server = start () in
  let source, line, character =
    marked
      "let email = /(?<user>[a-z]+)/\nif let Some(m) = email.find(\"ada\") {\n  print(m.u^sr)\n}\n"
  in
  open_ server "/p/main.mori" source;
  let actions line character =
    let here = `Assoc [ ("line", `Int line); ("character", `Int character) ] in
    ask server "textDocument/codeAction"
      (`Assoc
         [
           ("textDocument", `Assoc [ ("uri", uri "/p/main.mori") ]);
           ("range", `Assoc [ ("start", here); ("end", here) ]);
         ])
  in
  (match actions line character with
  | `List actions ->
      List.iter
        (fun action ->
          print_endline (text (field "title" action));
          match path [ "edit"; "changes"; "file:///p/main.mori" ] action with
          | `List edits -> print_string (apply source edits)
          | _ -> print_endline "no edits")
        actions
  | json -> print_endline (text json));
  print_endline (text (actions 0 0));
  [%expect
    {|
    use `user`
    let email = /(?<user>[a-z]+)/
    if let Some(m) = email.find("ada") {
      print(m.user)
    }
    []
    |}]

let%expect_test "formatting edits only the lines that change, and leaves a broken file alone" =
  let format source =
    let server = start () in
    open_ server "/p/main.mori" source;
    ask server "textDocument/formatting"
      (`Assoc [ ("textDocument", `Assoc [ ("uri", uri "/p/main.mori") ]) ])
  in
  print_endline (text (format "let a = 1\nlet   b=2\nlet c = 3\n"));
  print_endline (text (format "let a = 1\n"));
  print_endline (text (format "let a =\n"));
  (* On every corpus file, spoiled in a few ways, the edits give what the formatter does. *)
  Sys.readdir "../../examples"
  |> Array.iter (fun file ->
      if Filename.extension file = ".mori" then begin
        let good = In_channel.with_open_bin ("../../examples/" ^ file) In_channel.input_all in
        List.iter
          (fun spoiled ->
            match format spoiled with
            | `List edits ->
                let src = Mori_diag.Source.make ~id:0 ~path:file spoiled in
                if Mori_fmt.Formatter.format src <> Ok (apply spoiled edits) then
                  Printf.printf "%s differs\n" file
            | _ -> Printf.printf "%s is not formatted\n" file)
          [
            good;
            Re.replace_string (Re.compile (Re.str " = ")) ~by:"  =  " good ^ "\n\n";
            String.sub good 0 (String.length good - 1);
          ]
      end);
  [%expect
    {|
    [{"range":{"start":{"line":1,"character":0},"end":{"line":2,"character":0}},"newText":"let b = 2\n"}]
    []
    null
    |}]

(** {1 The outline} *)

let%expect_test "the outline is a tree of what the file declares, errors or not" =
  let source =
    "import std/json\n\n\
     const limit = 3\n\n\
     type Shape = | Circle(radius: Float) | Dot\n\
     type Point = { x: Int }\n\
     protocol Named { fn name(self) -> String }\n\
     impl Named for Point { fn name(self) -> String { \"p\" } }\n\
     extend List[Int] { fn total(self) -> Int { 0 } }\n\
     fn Point.zero() -> Point { Point { x: 0 } }\n\
     actor Pen(color: String) {\n\
    \  state drawn: Int = 0\n\
    \  on draw() { drawn += 1 }\n\
     }\n\
     test \"it draws\" { assert true }\n\
     let x =\n"
  in
  let server = start () in
  open_ server "/p/main.mori" source;
  let rec show depth = function
    | `List symbols ->
        List.iter
          (fun s ->
            Printf.printf "%s%s (%s) %s\n" (String.make depth ' ')
              (text (field "name" s))
              (text (field "kind" s))
              (line_char (field "selectionRange" s));
            show (depth + 2) (field "children" s))
          symbols
    | json -> print_endline (text json)
  in
  show 0
    (ask server "textDocument/documentSymbol"
       (`Assoc [ ("textDocument", `Assoc [ ("uri", uri "/p/main.mori") ]) ]));
  [%expect
    {|
    limit (14) 2:6
    Shape (10) 4:5
      Circle (22) 4:15
      Dot (22) 4:39
    Point (23) 5:5
      x (8) 5:15
    Named (11) 6:9
      name (6) 6:20
    impl Named for Point (19) 7:5
      name (6) 7:26
    extend List[Int] (19) 8:7
      total (6) 8:22
    Point.zero (6) 9:9
    Pen (5) 10:6
      drawn (8) 11:8
      draw (6) 12:5
    it draws (12) 14:5
    |}]

(** {1 The protocol} *)

let%expect_test "messages that make no sense are refused, and the server goes on" =
  let server = Server.create ~version:"test" () in
  let say text =
    List.iter (fun m -> print_endline (Yojson.Safe.to_string m)) (Server.handle server text)
  in
  say "{";
  say {|{"id": 1, "method": "textDocument/hover", "params": {}}|};
  say {|{"id": "a", "method": "initialize", "params": {}}|};
  say {|{"id": 2, "method": "textDocument/dance"}|};
  say
    {|{"id": 3, "method": "textDocument/hover", "params": {"textDocument": {"uri": "file:///x"}}}|};
  say {|{"id": 4, "method": "textDocument/hover", "params": {}}|};
  say {|{"method": "$/cancelRequest", "params": {"id": 1}}|};
  say {|{"id": 5, "method": "shutdown"}|};
  say {|{"id": 6, "method": "textDocument/hover"}|};
  say {|{"method": "exit"}|};
  print_endline (match server.exit with Some code -> string_of_int code | None -> "still running");
  [%expect
    {|
    {"jsonrpc":"2.0","id":null,"error":{"code":-32700,"message":"Line 1, bytes 0-1:\nUnexpected end of input"}}
    {"jsonrpc":"2.0","id":1,"error":{"code":-32002,"message":"the server is not initialized"}}
    {"jsonrpc":"2.0","id":"a","result":{"capabilities":{"positionEncoding":"utf-16","textDocumentSync":{"openClose":true,"change":1},"hoverProvider":true,"definitionProvider":true,"documentSymbolProvider":true,"documentFormattingProvider":true,"codeActionProvider":{"codeActionKinds":["quickfix"]}},"serverInfo":{"name":"mori","version":"test"}}}
    {"jsonrpc":"2.0","id":2,"error":{"code":-32601,"message":"mori lsp has no `textDocument/dance`"}}
    {"jsonrpc":"2.0","id":3,"error":{"code":-32602,"message":"file:///x is not open"}}
    {"jsonrpc":"2.0","id":4,"error":{"code":-32602,"message":"textDocument.uri should be a string"}}
    {"jsonrpc":"2.0","id":5,"result":null}
    {"jsonrpc":"2.0","id":6,"error":{"code":-32600,"message":"the server is shutting down"}}
    0
    |}]
