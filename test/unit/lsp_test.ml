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

(* The editor says so, since nothing else would (D0156). What reads the value does not run. *)
let%expect_test "a constant that takes too long has a warning" =
  let server = start () in
  let source last =
    "fn spin(_ n: Int) -> Int { if n < 0 { 0 } else { spin((n * 2 + 1) % 9) } }\n\
     const quick = 1 + 2\n\
     const forever = spin(0)\n\
     const after = forever + 1\n" ^ last
  in
  open_ server "/p/main.mori" (source "");
  settle server;
  (* Code runs only in a program without errors. *)
  change server "/p/main.mori" (source "let n: Int = \"one\"\n");
  settle server;
  [%expect
    {|
    file:///p/main.mori
      2:16 W0006 constant `forever` takes too long to run in an editor | stopped after 0.5 seconds | note: `mori check` gives it longer, and says if it never finishes (D0155) | note: it was still in spin(_:)
    file:///p/main.mori
      4:13 E0057 expected `Int`, found `String` | expected `Int`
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

    ```mori
    "né".length()
    // 2
    ```
    defined at file:///std/prelude.mori 542:14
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

    ```mori
    json.parse("[1, 2.5]")
    // Ok(json.Array([json.Int(1), json.Float(2.5)]))
    ```
    defined at file:///std/json.mori 32:7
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

let%expect_test "types are known around names that are not" =
  point "fn f(_ n: Int) -> Int {\n  let m = n + 1\n  mising(m)\n  ^m\n}\n";
  [%expect {|
    ```mori
    m: Int
    ```
    defined at file:///p/main.mori 1:6
    |}]

(** {1 Completion} *)

let declarations =
  "import std/json\n\n\
   /// A place.\n\
   type Point = { x: Int, y: Int }\n\
   type Shape = | Circle(radius: Float) | Dot\n\
   /// Moves it.\n\
   fn Point.shift(self, _ dx: Int, by dy: Int) -> Point { self }\n\
   fn Point.zero() -> Point { Point { x: 0, y: 0 } }\n\
   fn add(_ a: Int, to b: Int) -> Int { a + b }\n\
   fn add(_ a: Int) -> Int { a }\n\
   actor Pen {\n\
  \  on draw(_ s: Shape, times n: Int) -> Int { n }\n\
   }\n\
   let p = Point.zero()\n\
   let pen = spawn Pen()\n\
   let xs = [p]\n"

let ask_at name source =
  let server = start () in
  let source, line, character = marked source in
  open_ server "/p/main.mori" source;
  ask server name (position "/p/main.mori" line character)

(* Prints what completion offers at the `^` in [code], which comes after [declarations]: at most
   [most] items, with their details. *)
let complete ?(most = 4) ?(before = declarations) code =
  Printf.printf "--- %s\n" (String.concat "\\n" (String.split_on_char '\n' code));
  match path [ "items" ] (ask_at "textDocument/completion" (before ^ code)) with
  | `List items ->
      List.iteri
        (fun i item ->
          if i < most then
            Printf.printf "%s  %s\n"
              (text (path [ "textEdit"; "newText" ] item))
              (match field "detail" item with `String d -> d | _ -> ""))
        items;
      if List.length items > most then print_endline "..."
  | json -> print_endline (text json)

let%expect_test "after a dot come the fields and methods of what is before it" =
  List.iter complete
    [
      "p.^";
      "p.sh^";
      "p.^\nlet z = 1";
      "xs.map { it.^ }";
      "print(\"#{p.^}\")";
      "xs.last()?.^";
      "pen.^";
      "missing(p.^";
      "fn f(_ q: Point) -> Int {\n  if q.^";
      "fn f[T: Show](_ t: T) { t.^ }";
      "Point.^";
      "Date.fr^";
      "protocol Blank { fn blank() -> Self }\nfn f[T: Blank]() -> T { T.^ }";
      "let v: json.^";
      "// p.^";
      "\"p.^\"";
      "let n = 1..^";
    ];
  [%expect
    {|
    --- p.^
    x  Int
    y  Int
    shift  fn Point.shift(self, _ dx: Int, by dy: Int) -> Point
    --- p.sh^
    x  Int
    y  Int
    shift  fn Point.shift(self, _ dx: Int, by dy: Int) -> Point
    --- p.^\nlet z = 1
    x  Int
    y  Int
    shift  fn Point.shift(self, _ dx: Int, by dy: Int) -> Point
    --- xs.map { it.^ }
    x  Int
    y  Int
    shift  fn Point.shift(self, _ dx: Int, by dy: Int) -> Point
    --- print("#{p.^}")
    x  Int
    y  Int
    shift  fn Point.shift(self, _ dx: Int, by dy: Int) -> Point
    --- xs.last()?.^
    x  Int
    y  Int
    shift  fn Point.shift(self, _ dx: Int, by dy: Int) -> Point
    --- pen.^
    draw  on draw(_ s: Shape, times n: Int) -> Int
    --- missing(p.^
    x  Int
    y  Int
    shift  fn Point.shift(self, _ dx: Int, by dy: Int) -> Point
    --- fn f(_ q: Point) -> Int {\n  if q.^
    x  Int
    y  Int
    shift  fn Point.shift(self, _ dx: Int, by dy: Int) -> Point
    --- fn f[T: Show](_ t: T) { t.^ }
    show  fn show(self) -> String
    --- Point.^
    shift  fn Point.shift(self, _ dx: Int, by dy: Int) -> Point
    zero  fn Point.zero() -> Point
    --- Date.fr^
    parse  pub fn Date.parse(_ text: String) -> Result[Date, DateError]
    from_json  fn from_json(_ value: json.Value) -> Result[Self, json.Error]
    --- protocol Blank { fn blank() -> Self }\nfn f[T: Blank]() -> T { T.^ }
    blank  fn blank() -> Self
    --- let v: json.^
    Error  pub type Error
    Value  pub type Value = | Null | Bool(Bool) | Int(Int) | Float(Float) | String(String) | Array(List[Value]) | Object(Map[String, Value]) derive(Eq, Show)
    --- // p.^
    --- "p.^"
    --- let n = 1..^
    |}]

let%expect_test "a name is completed from what is in scope there" =
  List.iter (complete ~most:3)
    [
      "xs.map { ^ }";
      "fn f(_ later: Int) {\n  ^\n  let last = 1\n}";
      "let q: ^";
      "fn Po^";
      "let q: po^";
      "add(1, ^)";
      "Point { x: 1, ^ }";
      "{ ..p, ^}";
      "match Dot {\n  ^\n}";
      "match Dot {\n  C^ -> 1\n}";
      "match json.parse(\"1\") {\n  Ok(^) -> 1\n}";
      (* A name that a pattern or parameter binds is new, so nothing completes it. *)
      "let q^ = 1";
      "fn f(q^";
      "1^";
      "// a comment.\n^";
    ];
  complete ~before:"module M\n\n" ~most:20 "f^";
  [%expect
    {|
    --- xs.map { ^ }
    it  Point
    p  Point
    pen  Ref[Pen]
    ...
    --- fn f(_ later: Int) {\n  ^\n  let last = 1\n}
    later  Int
    Circle  Circle(radius: Float)
    Dot  Dot
    ...
    --- let q: ^
    Pen  actor Pen
    Point  type Point = { x: Int, y: Int }
    Shape  type Shape = | Circle(radius: Float) | Dot
    ...
    --- fn Po^
    Pen  actor Pen
    Point  type Point = { x: Int, y: Int }
    Shape  type Shape = | Circle(radius: Float) | Dot
    --- let q: po^
    Pen  actor Pen
    Point  type Point = { x: Int, y: Int }
    Shape  type Shape = | Circle(radius: Float) | Dot
    ...
    --- add(1, ^)
    to:
    p  Point
    pen  Ref[Pen]
    ...
    --- Point { x: 1, ^ }
    y  Int
    --- { ..p, ^}
    x  Int
    y  Int
    --- match Dot {\n  ^\n}
    Circle  Circle(radius: Float)
    Dot  Dot
    --- match Dot {\n  C^ -> 1\n}
    Circle  Circle(radius: Float)
    Dot  Dot
    --- match json.parse("1") {\n  Ok(^) -> 1\n}
    json.Array  Array(List[Value])
    json.Bool  Bool(Bool)
    json.Float  Float(Float)
    ...
    --- let q^ = 1
    --- fn f(q^
    --- 1^
    --- // a comment.\n^
    p  Point
    pen  Ref[Pen]
    xs  List[Point]
    ...
    --- f^
    actor
    comptime
    const
    derive
    extend
    extern
    fn
    impl
    import
    on
    opaque
    protocol
    pub
    state
    test
    type
    |}]

let%expect_test "an import completes modules and their names" =
  List.iter (complete ~before:"" ~most:3) [ "import ^"; "import std/^"; "import std/json.{^}" ];
  [%expect
    {|
    --- import ^
    std/
    --- import std/^
    fs
    http
    json
    ...
    --- import std/json.{^}
    Array  Array(List[Value])
    Bool  Bool(Bool)
    Error  pub type Error
    ...
    |}]

let%expect_test "a call shows what it takes, and which parameter is being written" =
  let hint code =
    Printf.printf "--- %s\n" code;
    match ask_at "textDocument/signatureHelp" (declarations ^ code) with
    | `Null -> print_endline "nothing"
    | help -> (
        match
          (field "signatures" help, field "activeSignature" help, field "activeParameter" help)
        with
        | `List signatures, `Int active, `Int param -> (
            let signature = List.nth signatures active in
            let label = text (field "label" signature) in
            Printf.printf "%d: %s\n" (List.length signatures) label;
            match field "parameters" signature with
            | `List params when param < List.length params -> (
                match field "label" (List.nth params param) with
                | `List [ `Int start; `Int stop ] ->
                    Printf.printf "   %s\n" (String.sub label start (stop - start))
                | json -> print_endline (text json))
            | _ -> print_endline "   no parameter")
        | _ -> print_endline (text help))
  in
  List.iter hint
    [
      "add(^)";
      "add(1, ^)";
      "add(1^, to: 2)";
      "add(^";
      "p.shift(1, ^)";
      "1 |> add(^)";
      "pen.draw(Dot, ^)";
      "spawn Pen(^)";
      "Circle(^)";
      "json.parse(^)";
      "add(add(1, ^), 2)";
      "add({ ^ })";
      "add(1)^";
      "p.^shift(1, by: 2)";
    ];
  [%expect
    {|
    --- add(^)
    2: fn add(_ a: Int, to b: Int) -> Int
       _ a: Int
    --- add(1, ^)
    2: fn add(_ a: Int, to b: Int) -> Int
       to b: Int
    --- add(1^, to: 2)
    2: fn add(_ a: Int, to b: Int) -> Int
       _ a: Int
    --- add(^
    2: fn add(_ a: Int, to b: Int) -> Int
       _ a: Int
    --- p.shift(1, ^)
    1: fn Point.shift(self, _ dx: Int, by dy: Int) -> Point
       by dy: Int
    --- 1 |> add(^)
    2: fn add(_ a: Int, to b: Int) -> Int
       to b: Int
    --- pen.draw(Dot, ^)
    1: on draw(_ s: Shape, times n: Int) -> Int
       times n: Int
    --- spawn Pen(^)
    1: actor Pen
       no parameter
    --- Circle(^)
    1: Circle(radius: Float)
       radius: Float
    --- json.parse(^)
    1: pub fn parse(_ text: String) -> Result[Value, Error]
       _ text: String
    --- add(add(1, ^), 2)
    2: fn add(_ a: Int, to b: Int) -> Int
       to b: Int
    --- add({ ^ })
    nothing
    --- add(1)^
    nothing
    --- p.^shift(1, by: 2)
    nothing
    |}]

(* Typing any example through, one name at a time, offers each name in it. A name written in a
   sigil's text is none. *)
let%expect_test "completion offers the name that is there, at names all over the corpus" =
  let dir = Filename.concat (Sys.getcwd ()) "../../examples" in
  let asked = ref 0 in
  Sys.readdir dir
  |> Array.iter (fun file ->
      if Filename.extension file = ".mori" && file <> "config-loader.mori" then begin
        let path_ = Filename.concat dir file in
        let source = In_channel.with_open_bin path_ In_channel.input_all in
        let src = Mori_diag.Source.make ~id:0 ~path:path_ source in
        let read p =
          try Some (In_channel.with_open_bin p In_channel.input_all) with Sys_error _ -> None
        in
        let check =
          Mori_interp.Pipeline.check ~prelude:Mori_driver.Checked_prelude.fresh
            ~load:Mori_interp.Eval.load ~comptime:false ~partial:raise ~read ~root:dir ~first_file:0
            ~path:path_
        in
        let c = check source in
        let uses =
          Hashtbl.fold
            (fun (f, _) ((span : Mori_diag.Span.t), (binding : Mori_resolve.Program.binding)) acc ->
              let defines (d : Mori_resolve.Def.t) = d.site = Some span in
              let ds = match binding with One d -> [ d ] | Overloads ds -> ds in
              if f <> 0 || List.exists defines ds then acc
              else
                let name = String.sub source span.start (Mori_diag.Span.length span) in
                if name = "self" || String.contains name '/' then acc else (span.start, name) :: acc)
            c.resolved.program.uses []
          |> List.sort compare
        in
        List.iteri
          (fun i (offset, name) ->
            if i mod 25 = 0 then begin
              incr asked;
              let { Mori_query.Complete.items; _ } =
                Mori_query.Complete.at ~check ~entries:(fun _ -> []) src ~offset
              in
              if not (List.exists (fun (i : Mori_query.Complete.item) -> i.text = name) items) then
                Printf.printf "%s: `%s` is not offered at %d\n" file name offset
            end)
          uses
      end);
  Printf.printf "asked enough: %b\n" (!asked > 80);
  [%expect {| asked enough: true |}]

(* The checker must take whatever half-typed code the resolver gives it (D0145). *)
let%expect_test "code cut off or broken anywhere is still typed" =
  let dir = "../../examples" in
  let runs = ref 0 in
  Sys.readdir dir
  |> Array.iter (fun file ->
      if Filename.extension file = ".mori" then begin
        let source = In_channel.with_open_bin (Filename.concat dir file) In_channel.input_all in
        let check text =
          incr runs;
          ignore
          @@ Mori_query.Mentions.of_checked
               (Mori_interp.Pipeline.check ~prelude:Mori_driver.Checked_prelude.fresh
                  ~load:Mori_interp.Eval.load ~comptime:false ~partial:raise
                  ~read:(fun _ -> None)
                  ~root:dir ~first_file:0 ~path:file text)
        in
        let rec at offset =
          if offset < String.length source then begin
            let before = String.sub source 0 offset in
            check before;
            check (before ^ String.sub source (offset + 1) (String.length source - offset - 1));
            at (offset + 397)
          end
        in
        at 5
      end);
  (* What fuzzing found: each once stopped the checker. *)
  List.iter
    (fun text ->
      ignore
        (Mori_interp.Pipeline.check ~prelude:Mori_driver.Checked_prelude.fresh
           ~load:Mori_interp.Eval.load ~comptime:false ~partial:raise
           ~read:(fun _ -> None)
           ~root:"." ~first_file:0 ~path:"a.mori" text))
    [ "module A\n\npub fn main"; "let a = 1 + \"" ];
  Printf.printf "checked enough: %b\n" (!runs > 300);
  [%expect {| checked enough: true |}]

(** {1 Every use of a name} *)

(* Opens [files], paths with their texts, one of which has a `^`; gives the server and the position
   it marks. *)
let project files =
  let server = start () in
  let at = ref `Null in
  List.iter
    (fun (path, source) ->
      if String.contains source '^' then begin
        let source, line, character = marked source in
        open_ server path source;
        at := position path line character
      end
      else open_ server path source)
    files;
  (server, !at)

let with_field name value : json -> json = function
  | `Assoc fields -> `Assoc ((name, value) :: fields)
  | json -> json

let references files =
  let server, at = project files in
  match ask server "textDocument/references" at with
  | `List places ->
      List.iter
        (fun p -> Printf.printf "%s %s\n" (text (field "uri" p)) (line_char (field "range" p)))
        places
  | json -> print_endline (text json)

(* Prints what [files] are once the name at the `^` is [name]. *)
let rename files name =
  let server, at = project files in
  let edit = ask server "textDocument/rename" (with_field "newName" (`String name) at) in
  match path [ "changes" ] edit with
  | `Assoc changes ->
      List.iter
        (fun (path_, source) ->
          match List.assoc_opt ("file://" ^ path_) changes with
          | None -> ()
          | Some edits ->
              let source =
                if String.contains source '^' then
                  let source, _, _ = marked source in
                  source
                else source
              in
              let src = Mori_diag.Source.make ~id:0 ~path:path_ source in
              let offset edge e =
                match (path [ "range"; edge; "line" ] e, path [ "range"; edge; "character" ] e) with
                | `Int l, `Int c -> Position.to_offset Utf16 src (l, c)
                | _ -> failwith "a position"
              in
              let edits = match edits with `List es -> List.rev es | _ -> [] in
              let apply source e =
                let start = offset "start" e and stop = offset "end" e in
                String.sub source 0 start
                ^ text (field "newText" e)
                ^ String.sub source stop (String.length source - stop)
              in
              Printf.printf "-- %s\n%s" path_ (List.fold_left apply source edits))
        files
  | _ -> print_endline (text (if field "message" edit = `Null then edit else field "message" edit))

let main_ = "/p/main.mori"
let one source = [ (main_, source) ]

let two =
  [
    ( main_,
      "import lib/bird.{Bird, sing}\n\
       import lib/bird\n\n\
       let b = Bird { name: \"wren\" }\n\
       print(sing(b, times: 2))\n\
       print(bird.sing(b, times: 3))\n\
       print(b.name)\n" );
    ( "/p/lib/bird.mori",
      "module Bird\n\n\
       pub type Bird = { name: String }\n\n\
       pub fn si^ng(_ bird: Bird, times: Int) -> String {\n\
      \  if times == 0 { \"\" } else { \"#{bird.name} #{sing(bird, times: times - 1)}\" }\n\
       }\n" );
    ("/p/other.mori", "let sing = 1\nprint(sing)\n");
  ]

let%expect_test "references are found in every program that imports the file" =
  references two;
  [%expect
    {|
    file:///p/lib/bird.mori 4:7
    file:///p/lib/bird.mori 5:46
    file:///p/main.mori 0:23
    file:///p/main.mori 4:6
    file:///p/main.mori 5:11
    |}]

let%expect_test "a rename changes the files that use the name" =
  rename two "chirp";
  [%expect
    {|
    -- /p/main.mori
    import lib/bird.{Bird, chirp}
    import lib/bird

    let b = Bird { name: "wren" }
    print(chirp(b, times: 2))
    print(bird.chirp(b, times: 3))
    print(b.name)
    -- /p/lib/bird.mori
    module Bird

    pub type Bird = { name: String }

    pub fn chirp(_ bird: Bird, times: Int) -> String {
      if times == 0 { "" } else { "#{bird.name} #{chirp(bird, times: times - 1)}" }
    }
    |}]

let%expect_test "a rename keeps what a name written once stands for" =
  (* A record's field and its value. *)
  rename (one "type P = { x: Int }\nlet x^ = 1\nlet p = P { x }\nprint(p.x)\n") "y";
  rename (one "type P = { x^: Int }\nlet x = 1\nlet p = P { x }\nprint(p.x)\n") "y";
  (* A label and its argument. *)
  rename (one "fn f(_ a: Int, by: Int) -> Int { a + by }\nlet by^ = 1\nprint(f(2, by))\n") "n";
  rename (one "fn f(_ a: Int, by^: Int) -> Int { a + by }\nlet by = 1\nprint(f(2, by))\n") "n";
  (* Both at once, in a function that calls itself. *)
  rename (one "fn f(_ a: Int, by^: Int) -> Int { if a > 9 { a } else { f(a + by, by) } }\n") "n";
  (* A label of the standard library's. *)
  rename
    (one
       "actor A {\n\
       \  on put(_ a: Int, by: Int) {}\n\
        }\n\
        let a = spawn A()\n\
        let by^ = 1\n\
        2 |> a.put(by) within 1s\n")
    "n";
  rename (one "let to^ = 3\nprint((1..9).step(by: 2))\nprint(\"a\".pad_left(to))\n") "n";
  [%expect
    {|
    -- /p/main.mori
    type P = { x: Int }
    let y = 1
    let p = P { x: y }
    print(p.x)
    -- /p/main.mori
    type P = { y: Int }
    let x = 1
    let p = P { y: x }
    print(p.y)
    -- /p/main.mori
    fn f(_ a: Int, by: Int) -> Int { a + by }
    let n = 1
    print(f(2, by: n))
    -- /p/main.mori
    fn f(_ a: Int, n: Int) -> Int { a + n }
    let by = 1
    print(f(2, n: by))
    -- /p/main.mori
    fn f(_ a: Int, n: Int) -> Int { if a > 9 { a } else { f(a + n, n) } }
    -- /p/main.mori
    actor A {
      on put(_ a: Int, by: Int) {}
    }
    let a = spawn A()
    let n = 1
    2 |> a.put(by: n) within 1s
    -- /p/main.mori
    let n = 3
    print((1..9).step(by: 2))
    print("a".pad_left(n))
    |}]

let%expect_test "a rename follows a protocol to what implements it" =
  rename
    (one
       "protocol Sing { fn sing(self, times: Int) -> String }\n\
        type Bird = { name: String }\n\
        impl Sing for Bird { fn si^ng(self, times: Int) -> String { self.name } }\n\
        fn all[T: Sing](_ t: T) -> String { t.sing(1) }\n\
        print(Bird { name: \"wren\" }.sing(2))\n")
    "chirp";
  rename
    (one
       "protocol Store { on get(_ key: String, or other: Int) -> Int }\n\
        actor Table: Store { on get(_ key: String, or other: Int) -> Int { other } }\n\
        let t = spawn Table()\n\
        let s: Ref[Store] = t\n\
        print(t.get(\"a\", or: 1))\n\
        print(s.get(\"a\", o^r: 1))\n")
    "else_";
  [%expect
    {|
    -- /p/main.mori
    protocol Sing { fn chirp(self, times: Int) -> String }
    type Bird = { name: String }
    impl Sing for Bird { fn chirp(self, times: Int) -> String { self.name } }
    fn all[T: Sing](_ t: T) -> String { t.chirp(1) }
    print(Bird { name: "wren" }.chirp(2))
    -- /p/main.mori
    protocol Store { on get(_ key: String, else_ other: Int) -> Int }
    actor Table: Store { on get(_ key: String, else_ other: Int) -> Int { other } }
    let t = spawn Table()
    let s: Ref[Store] = t
    print(t.get("a", else_: 1))
    print(s.get("a", else_: 1))
    |}]

let%expect_test "a rename knows overloads, sigils, captures, C functions and types' own names" =
  let lib =
    ( "/p/lib.mori",
      "module Lib\n\npub fn f^(_ a: Int) -> Int { a }\npub fn f(_ a: Int, by: Int) -> Int { a }\n"
    )
  in
  rename [ (main_, "import lib.{f}\nprint(f(1))\nprint(f(1, by: 2))\n"); lib ] "g";
  rename [ (main_, "import lib.f\nprint(f(1))\nprint(f(1, by: 2))\n"); lib ] "g";
  rename (one "comptime fn ~por^t(text: String) -> Int { 1 }\nlet p = ~port\"80\"\n") "door";
  rename (one "let m = /(?<year>\\d+)/.find(\"1970\")\nprint(m?.ye^ar ?? \"\")\n") "y";
  rename (one "extern \"C\" {\n  fn ab^s(_ n: CInt) -> CInt\n}\nlet n = unsafe { abs(1) }\n") "size";
  rename
    (one
       "type Poi^nt = { x: Int }\n\
        fn Point.zero() -> Point { Point { x: 0 } }\n\
        let p: Point = Point.zero()\n")
    "Spot";
  [%expect
    {|
    -- /p/main.mori
    import lib.{f, g}
    print(g(1))
    print(f(1, by: 2))
    -- /p/lib.mori
    module Lib

    pub fn g(_ a: Int) -> Int { a }
    pub fn f(_ a: Int, by: Int) -> Int { a }
    -- /p/main.mori
    import lib.{f, g}
    print(g(1))
    print(f(1, by: 2))
    -- /p/lib.mori
    module Lib

    pub fn g(_ a: Int) -> Int { a }
    pub fn f(_ a: Int, by: Int) -> Int { a }
    -- /p/main.mori
    comptime fn ~door(text: String) -> Int { 1 }
    let p = ~door"80"
    -- /p/main.mori
    let m = /(?<y>\d+)/.find("1970")
    print(m?.y ?? "")
    -- /p/main.mori
    extern "C" {
      fn size(_ n: CInt) -> CInt = "abs"
    }
    let n = unsafe { size(1) }
    -- /p/main.mori
    type Spot = { x: Int }
    fn Spot.zero() -> Spot { Spot { x: 0 } }
    let p: Spot = Spot.zero()
    |}]

let%expect_test "a rename that would change what a program means is refused" =
  let refused name source = rename (one source) name in
  refused "b" "let a^ = 1\nlet b = 2\n";
  (* The new name would be hidden where the old one is used, or hide another. *)
  refused "x"
    "let total^ = 1\nfn f(_ x: Int) -> Int { x }\nif true {\n  let x = 2\n  print(total + x)\n}\n";
  refused "x" "let x = 1\nif true {\n  let y^ = 2\n  print(x + y)\n}\n";
  refused "" "let a^ = 1\n";
  refused "B" "let a^ = 1\n";
  refused "let" "let a^ = 1\n";
  refused "a-b" "let a^ = 1\n";
  refused "most" "print(ma^x(1, 2))\n";
  refused "other" "print([1].map { i^t })\n";
  refused "other" "import std/json\nprint(js^on.parse(\"1\"))\n";
  refused "start" "module Main\n\npub fn ma^in(env: Env) -> Result[(), String] { Ok(()) }\n";
  refused "x" "// no^thing\n";
  [%expect
    {|
    renaming `a` to `b` would be an error at main.mori:2:5: `b` is already bound in this scope
    renaming `total` to `x` would change what the name at main.mori:5:9 means
    renaming `y` to `x` would change what the name at main.mori:4:9 means
    `` is not a name: one like `a` starts with a lowercase letter and has only letters, digits and `_`
    `B` is not a name: one like `a` starts with a lowercase letter and has only letters, digits and `_`
    `let` is a keyword
    `a-b` is not a name: one like `a` starts with a lowercase letter and has only letters, digits and `_`
    `max` is declared in the standard library
    `it` is a name of the language
    a module is named by its file: rename `json.mori` and its imports
    `main` cannot be renamed: a program starts at its `main`
    null
    |}]

let%expect_test "a rename says first what it would change" =
  let prepare source =
    let server, at = project (one source) in
    print_endline (text (ask server "textDocument/prepareRename" at))
  in
  prepare "let nam^e = 1\n";
  prepare "print(1^)\n";
  prepare "prin^t(1)\n";
  [%expect
    {|
    {"range":{"start":{"line":0,"character":4},"end":{"line":0,"character":8}},"placeholder":"name"}
    null
    {"code":-32803,"message":"`print` is declared in the standard library"}
    |}]

(* A rename must take whatever the corpus writes. A use it does not know of would be an error or
   mean something else once the rest are renamed, so it would refuse. *)
let%expect_test "names all over the corpus can be renamed" =
  let dir = "../../examples" in
  let read p =
    try Some (In_channel.with_open_bin p In_channel.input_all) with Sys_error _ -> None
  in
  let check ~path ~read text =
    Mori_interp.Pipeline.check ~prelude:Mori_driver.Checked_prelude.fresh
      ~load:Mori_interp.Eval.load ~comptime:false ~partial:raise ~read ~root:(Filename.dirname path)
      ~first_file:0 ~path text
  in
  let files = Mori_query.Workspace.below dir in
  let ws =
    { Mori_query.Workspace.read; check; near = (fun _ -> files); everywhere = (fun () -> files) }
  in
  let renamed = ref 0 in
  List.iter
    (fun path ->
      Option.iter
        (fun (p : Mori_query.References.program) ->
          List.filter (fun (m : Mori_query.Mentions.mention) -> m.path = path) p.names.mentions
          |> List.iteri (fun i (m : Mori_query.Mentions.mention) ->
              if i mod 60 = 30 then
                let source = List.assoc path p.names.sources in
                let old = String.sub source.text m.span.start (Mori_diag.Span.length m.span) in
                let name = (if Mori_syntax.Chars.is_upper old.[0] then "New" else "new_") ^ old in
                match Mori_query.Rename.edits ws ~path ~offset:m.span.start name with
                | Some (_ :: _) -> incr renamed
                | Some [] | None -> Printf.printf "%s: `%s` has no uses\n" path old
                | exception Mori_query.Rename.Refused why ->
                    let expected =
                      List.exists
                        (fun suffix -> String.ends_with ~suffix why)
                        [
                          "in the standard library";
                          "a name of the language";
                          "its imports";
                          "its `main`";
                        ]
                    in
                    if not expected then Printf.printf "%s: %s\n" path why))
        (Mori_query.References.program ws path))
    files;
  Printf.printf "renamed enough: %b\n" (!renamed > 40);
  [%expect {| renamed enough: true |}]

(** {1 The gate's session} *)

let%expect_test "a program is written: broken, completed, fixed" =
  let server = start () in
  let path_ = "/p/main.mori" in
  let first =
    "type Book = { title: String, year: Int }\nlet xs = [Book { title: \"Mori\", year: 1970 }]\n"
  in
  open_ server path_ (first ^ "let years = xs.map { it. }\n");
  settle server;
  let offered = ask server "textDocument/completion" (position path_ 2 24) in
  (match field "items" offered with
  | `List items ->
      List.iter (fun i -> Printf.printf "%s " (text (field "label" i))) items;
      print_newline ()
  | json -> print_endline (text json));
  change server path_ (first ^ "let years = xs.map { it.yer }\n");
  settle server;
  change server path_ (first ^ "let years = xs.map { it.year }\n");
  settle server;
  (* Its field gets another name, from a second file that uses it. *)
  let shelf = "/p/shelf.mori" in
  open_ server shelf "module Shelf\n\npub type Shelf = { width: Int }\n";
  let user = "import shelf.{Shelf}\nlet s = Shelf { width: 2 }\nprint(\"#{s.width}\")\n" in
  open_ server "/p/use.mori" user;
  settle server;
  let edit =
    ask server "textDocument/rename"
      (with_field "newName" (`String "length") (position "/p/use.mori" 2 12))
  in
  (match field "changes" edit with
  | `Assoc files ->
      List.iter
        (fun (uri, edits) ->
          match edits with
          | `List edits ->
              Printf.printf "%s:%s\n" uri
                (String.concat "" (List.map (fun e -> " " ^ line_char (field "range" e)) edits))
          | _ -> ())
        files
  | json -> print_endline (text json));
  change server shelf "module Shelf\n\npub type Shelf = { length: Int }\n";
  change server "/p/use.mori"
    "import shelf.{Shelf}\nlet s = Shelf { length: 2 }\nprint(\"#{s.length}\")\n";
  settle server;
  [%expect
    {|
    file:///p/main.mori
      2:25 E0017 expected a field or method name, found `}`
    title year
    file:///p/main.mori
      2:24 E0050 `Book` has no field `yer` | did you mean `year`? | note: its fields are `title`, `year`
    file:///p/main.mori
      nothing
    file:///p/shelf.mori: 2:19
    file:///p/use.mori: 1:16 2:11
    |}]

(* A project on the disk, since a `mori.toml` is looked for there. *)
let%expect_test "a nested file of a project finds its imports, and so does a rename" =
  let dir = Filename.temp_dir "mori" "" in
  let file name = Filename.concat dir name in
  let write name text = Out_channel.with_open_bin (file name) (fun oc -> output_string oc text) in
  List.iter (fun d -> Sys.mkdir (file d) 0o755) [ "src"; "src/lib" ];
  let b = "module B\n\npub fn two() -> Int { 2 }\n" in
  let a = "module A\n\nimport lib/b\n\npub fn four() -> Int { b.two() + b.two() }\n" in
  write "src/lib/b.mori" b;
  write "src/lib/a.mori" a;
  write "src/main.mori" "import lib/a\nimport lib/b\nprint(\"#{a.four() + b.two()}\")\n";
  let server = start () in
  open_ server (file "src/lib/a.mori") a;
  settle server;
  (* Then the project gets its manifest, which the editor says. *)
  write "mori.toml" "[package]\nname = \"forest\"\nversion = \"0.1.0\"\n";
  note server "workspace/didChangeWatchedFiles"
    (`Assoc [ ("changes", `List [ `Assoc [ ("uri", uri (file "mori.toml")); ("type", `Int 1) ] ]) ]);
  settle server;
  let edit =
    ask server "textDocument/rename"
      (with_field "newName" (`String "pair") (position (file "src/lib/a.mori") 4 28))
  in
  (match field "changes" edit with
  | `Assoc files -> List.iter (fun (uri, _) -> print_endline uri) (List.sort compare files)
  | _ -> print_endline (Yojson.Safe.to_string edit));
  change server (file "src/lib/a.mori") "module A\n\nimport lib/\n";
  let offered = ask server "textDocument/completion" (position (file "src/lib/a.mori") 2 11) in
  (match field "items" offered with
  | `List items -> List.iter (fun i -> print_endline (text (field "label" i))) items
  | _ -> print_endline (Yojson.Safe.to_string offered));
  let shown = Re.replace_string (Re.compile (Re.str dir)) ~by:"DIR" [%expect.output] in
  List.iter
    (fun name -> Sys.remove (file name))
    [ "src/lib/a.mori"; "src/lib/b.mori"; "src/main.mori"; "mori.toml" ];
  List.iter (fun name -> Sys.rmdir (file name)) [ "src/lib"; "src"; "" ];
  print_string shown;
  [%expect
    {|
    file://DIR/src/lib/a.mori
      2:7 E0043 there is no module `lib/b` | note: looked for DIR/src/lib/lib/b.mori
      4:23 E0041 unknown name `b`
      4:33 E0041 unknown name `b`
    file://DIR/src/lib/a.mori
      nothing
    file://DIR/src/lib/a.mori
    file://DIR/src/lib/b.mori
    file://DIR/src/main.mori
    b
    |}]

(* The package is in a folder: packages.t installs one from a repository. *)
let%expect_test "a package's modules are completed, found and not renamed" =
  let dir = Filename.temp_dir "mori" "" in
  let file name = Filename.concat dir name in
  let write name text = Out_channel.with_open_bin (file name) (fun oc -> output_string oc text) in
  let dirs = [ "shapes"; "shapes/src"; "app"; "app/src"; "app/src/lib" ] in
  List.iter (fun d -> Sys.mkdir (file d) 0o755) dirs;
  let manifest name = Printf.sprintf "[package]\nname = \"%s\"\nversion = \"1.0.0\"\n" name in
  let main = "module Main\n\nimport shapes/circle\n\npub fn n() -> Int { circle.sides() }\n" in
  let files =
    [
      ("shapes/mori.toml", manifest "shapes");
      ("shapes/src/circle.mori", "module Circle\n\npub fn sides() -> Int { 1 }\n");
      ("app/mori.toml", manifest "app" ^ "\n[dependencies]\nshapes = { path = \"../shapes\" }\n");
      ("app/src/lib/main.mori", main);
    ]
  in
  List.iter (fun (name, text) -> write name text) files;
  let server = start () in
  let main_file = file "app/src/lib/main.mori" in
  open_ server main_file main;
  settle server;
  (* `mori add` writes the lock, which the editor says. *)
  write "app/mori.lock" "[shapes]\nversion = \"1.0.0\"\npath = \"../shapes\"\n";
  note server "workspace/didChangeWatchedFiles"
    (`Assoc
       [ ("changes", `List [ `Assoc [ ("uri", uri (file "app/mori.lock")); ("type", `Int 1) ] ]) ]);
  settle server;
  let at = position main_file 4 30 in
  print_endline (Yojson.Safe.to_string (ask server "textDocument/definition" at));
  let renamed = ask server "textDocument/rename" (with_field "newName" (`String "edges") at) in
  print_endline (Yojson.Safe.to_string (field "message" renamed));
  let offer text character =
    change server main_file text;
    match field "items" (ask server "textDocument/completion" (position main_file 2 character)) with
    | `List items ->
        print_endline
          (String.concat " " (List.map (fun i -> Yojson.Safe.to_string (field "label" i)) items))
    | json -> print_endline (Yojson.Safe.to_string json)
  in
  offer "module Main\n\nimport \n" 7;
  offer "module Main\n\nimport shapes/\n" 14;
  offer "module Main\n\nimport shapes/circle.{s}\n" 23;
  let shown = Re.replace_string (Re.compile (Re.str dir)) ~by:"DIR" [%expect.output] in
  List.iter (fun name -> Sys.remove (file name)) ("app/mori.lock" :: List.map fst files);
  List.iter (fun d -> Sys.rmdir (file d)) (List.rev dirs @ [ "" ]);
  print_string shown;
  [%expect
    {|
    file://DIR/app/src/lib/main.mori
      2:7 E0124 the package `shapes` is not in `mori.lock` | note: `mori add` installs what `mori.toml` lists
      4:20 E0041 unknown name `circle`
    file://DIR/app/src/lib/main.mori
      nothing
    [{"uri":"file://DIR/shapes/src/circle.mori","range":{"start":{"line":2,"character":7},"end":{"line":2,"character":12}}}]
    "`sides` is declared in another package"
    "std/" "lib/" "shapes/"
    "circle"
    "sides"
    |}]

let%expect_test "mistakes in a mori.toml show as it is typed, and imports follow the saved one" =
  let dir = Filename.temp_dir "mori" "" in
  let file name = Filename.concat dir name in
  let write name text = Out_channel.with_open_bin (file name) (fun oc -> output_string oc text) in
  let good = "[package]\nname = \"app\"\nversion = \"1.0.0\"\n" in
  let misspelt = "[package]\nname = \"app\"\nversoin = \"1.0.0\"\n" in
  Sys.mkdir (file "src") 0o755;
  write "mori.toml" misspelt;
  let server = start () in
  let main = file "src/main.mori" and manifest = file "mori.toml" in
  let say what =
    print_endline ("-- " ^ what);
    settle server
  in
  let save () =
    note server "textDocument/didSave"
      (`Assoc [ ("textDocument", `Assoc [ ("uri", uri manifest) ]) ])
  in
  open_ server main "import shapes/circle\n";
  say "a program is open, and the manifest is not";
  open_ server manifest misspelt;
  say "now both are, which changes nothing";
  let at = position manifest 2 3 in
  let here = field "position" at in
  let range = `Assoc [ ("start", here); ("end", here) ] in
  (match ask server "textDocument/codeAction" (with_field "range" range at) with
  | `List actions ->
      List.iter
        (fun action ->
          print_endline (text (field "title" action));
          match path [ "edit"; "changes"; text (uri manifest) ] action with
          | `List edits -> print_string (apply misspelt edits)
          | _ -> print_endline "no edits")
        actions
  | json -> print_endline (text json));
  (* Nothing takes it for Mori code. *)
  List.iter
    (fun name -> Printf.printf "%s: %s\n" name (text (ask server ("textDocument/" ^ name) at)))
    [
      "hover";
      "definition";
      "references";
      "prepareRename";
      "completion";
      "signatureHelp";
      "documentSymbol";
      "formatting";
    ];
  change server manifest good;
  say "fixed, and not saved";
  write "mori.toml" good;
  save ();
  say "saved";
  change server manifest (good ^ "uses = [\"net\"]\n");
  say "a mistake that is not saved";
  close server manifest;
  say "closed without saving";
  Sys.remove manifest;
  note server "workspace/didChangeWatchedFiles"
    (`Assoc [ ("changes", `List [ `Assoc [ ("uri", uri manifest); ("type", `Int 3) ] ]) ]);
  say "removed";
  let shown = Re.replace_string (Re.compile (Re.str dir)) ~by:"DIR" [%expect.output] in
  Sys.rmdir (file "src");
  Sys.rmdir dir;
  print_string shown;
  [%expect
    {|
    -- a program is open, and the manifest is not
    file://DIR/mori.toml
      2:0 E0123 `mori.toml` has no key `versoin` | did you mean `version`? | note: it may have `name`, `version` and `uses`
    file://DIR/src/main.mori
      0:7 E0043 there is no module `shapes/circle` | note: looked for DIR/src/shapes/circle.mori | note: `mori.toml` has mistakes, so its packages are not known
    -- now both are, which changes nothing
    use `version`
    [package]
    name = "app"
    version = "1.0.0"
    hover: null
    definition: null
    references: null
    prepareRename: null
    completion: null
    signatureHelp: null
    documentSymbol: null
    formatting: null
    -- fixed, and not saved
    file://DIR/mori.toml
      nothing
    -- saved
    file://DIR/src/main.mori
      0:7 E0043 there is no module `shapes/circle` | note: looked for DIR/src/shapes/circle.mori
    -- a mistake that is not saved
    file://DIR/mori.toml
      3:8 E0123 a package cannot use `net` | note: `uses` may have "ffi", for code that calls C, and "unsafe"
    -- closed without saving
    file://DIR/mori.toml
      nothing
    -- removed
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
    {"jsonrpc":"2.0","id":"a","result":{"capabilities":{"positionEncoding":"utf-16","textDocumentSync":{"openClose":true,"change":1,"save":true},"hoverProvider":true,"definitionProvider":true,"referencesProvider":true,"renameProvider":{"prepareProvider":true},"completionProvider":{"triggerCharacters":[".","/"]},"signatureHelpProvider":{"triggerCharacters":["(",","]},"documentSymbolProvider":true,"documentFormattingProvider":true,"codeActionProvider":{"codeActionKinds":["quickfix"]}},"serverInfo":{"name":"mori","version":"test"}}}
    {"jsonrpc":"2.0","id":2,"error":{"code":-32601,"message":"mori lsp has no `textDocument/dance`"}}
    {"jsonrpc":"2.0","id":3,"error":{"code":-32602,"message":"file:///x is not open"}}
    {"jsonrpc":"2.0","id":4,"error":{"code":-32602,"message":"textDocument.uri should be a string"}}
    {"jsonrpc":"2.0","id":5,"result":null}
    {"jsonrpc":"2.0","id":6,"error":{"code":-32600,"message":"the server is shutting down"}}
    0
    |}]
