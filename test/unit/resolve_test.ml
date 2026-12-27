(* The M5 gate and the resolver's rules: every corpus file and std module resolves cleanly,
   names bind where D0061 says, and every fix leaves code that resolves. *)

open Mori_diag
open Mori_resolve

(* A program whose project modules are [files], under a source root of "/p". *)
let resolve ?(files = []) ?(path = "/p/main.mori") text =
  let read path =
    List.find_map
      (fun (name, text) -> if Filename.concat "/p" (name ^ ".mori") = path then Some text else None)
      files
  in
  Resolver.resolve ~read ~root:"/p" ~path text

let render (r : Resolver.result) =
  let source id = List.find (fun (s : Source.t) -> s.id = id) r.sources in
  String.concat "" (List.map (Render.text ~source) r.diagnostics)

let read_file path = In_channel.with_open_bin path In_channel.input_all

let%expect_test "every corpus file resolves cleanly" =
  let files =
    Corpus_test.mori_files "../../examples" @ Corpus_test.mori_files "../../examples/lib"
  in
  List.iter
    (fun path ->
      let r =
        Resolver.resolve
          ~read:(fun p -> Some (read_file p))
          ~root:(Filename.dirname path) ~path (read_file path)
      in
      print_string (render r))
    files;
  Printf.printf "%d files\n" (List.length files);
  [%expect {| 38 files |}]

let%expect_test "every std module resolves cleanly" =
  let modules =
    List.map fst Std_sources.all |> List.filter (fun m -> m <> "prelude" && m <> "script")
  in
  let r = resolve (String.concat "\n" (List.map (fun m -> "import std/" ^ m) modules) ^ "\n") in
  print_string (render r);
  Printf.printf "%d modules loaded\n" (List.length r.sources);
  [%expect {| 9 modules loaded |}]

(** {1 What names bind to} *)

(* Each use in the main file, by line and column, with the line of the definition it binds. *)
let bindings ?files text =
  let r = resolve ?files text in
  print_string (render r);
  let src = r.main.src in
  let rows =
    Hashtbl.fold
      (fun _ ((span : Span.t), binding) acc ->
        let defs = match binding with Program.One d -> [ d ] | Overloads ds -> ds in
        let where (d : Def.t) =
          match d.site with
          | Some site when site.file = src.id ->
              let p = Source.position src site.start in
              Printf.sprintf "%d:%d" p.line p.column
          | Some _ -> d.module_path
          | None -> "-"
        in
        let defined_here = List.exists (fun (d : Def.t) -> d.site = Some span) defs in
        if span.file = src.id && not defined_here then
          let here = Source.position src span.start in
          ( (here.line, here.column),
            Printf.sprintf "%d:%d %s -> %s %s" here.line here.column
              (String.sub src.text span.start (Span.length span))
              (Def.describe (List.hd defs))
              (String.concat " " (List.map where defs)) )
          :: acc
        else acc)
      r.program.uses []
  in
  List.iter (fun (_, row) -> print_endline row) (List.sort compare rows)

let%expect_test "a nested block may shadow, and a binding starts after its statement" =
  bindings
    {|fn f(line: String) -> String {
  let line = line.trim()
  if true {
    let line = 1
    line
  }
  line
}
|};
  [%expect
    {|
    1:12 String -> type std/prelude
    1:23 String -> type std/prelude
    2:14 line -> binding 1:6
    5:5 line -> binding 4:9
    7:3 line -> binding 2:7
    |}]

let%expect_test "`it` binds to the innermost block without parameters" =
  bindings
    "fn f(xs: List[List[Int]]) {\n\
    \  xs.map { it.map { x -> x + it } }\n\
    \  xs.map { x -> x.map { it } }\n\
     }\n";
  [%expect
    {|
    1:10 List -> type std/prelude
    1:15 List -> type std/prelude
    1:20 Int -> type std/prelude
    2:3 xs -> binding 1:6
    2:12 it -> binding 2:10
    2:26 x -> binding 2:21
    2:30 it -> binding 2:10
    3:3 xs -> binding 1:6
    3:17 x -> binding 3:12
    3:25 it -> binding 3:23
    |}]

let%expect_test "regex captures bind in their match arm" =
  bindings
    {|fn f(line: String) -> String {
  match line {
    /^(?<key>\w+)=(?<value>.*)$/ -> "#{key} is #{value}"
    _ -> line
  }
}
|};
  [%expect
    {|
    1:12 String -> type std/prelude
    1:23 String -> type std/prelude
    2:9 line -> binding 1:6
    3:40 key -> binding 3:10
    3:50 value -> binding 3:22
    4:10 line -> binding 1:6
    |}]

let%expect_test "labels pick an overload, through pipes, puns and trailing blocks" =
  bindings
    {|fn put(_ key: String, value: String) {}
fn put(_ key: String, at index: Int) {}
fn run(times times: Int, _ body: () -> ()) {}
fn f(value: String) {
  put("k", value)
  put("k", at: 1)
  "k" |> put(at: 2)
  run(times: 3) { put("k", value: "v") }
}
|};
  [%expect
    {|
    error[E0102]: write `value:` here, since the label chooses which function is called
     --> /p/main.mori:5:12
      |
    5 |   put("k", value)
      |            ^^^^^ the name `value` stands for the label `value:`
      = note: `put(_:at:)` takes as many arguments, so renaming `value` would call it instead (D0080)
      = help: write `value:`

    1:15 String -> type std/prelude
    1:30 String -> type std/prelude
    2:15 String -> type std/prelude
    2:33 Int -> type std/prelude
    3:21 Int -> type std/prelude
    4:13 String -> type std/prelude
    5:3 put -> function 1:4
    5:12 value -> binding 4:6
    6:3 put -> function 2:4
    7:10 put -> function 2:4
    8:3 run -> function 3:4
    8:19 put -> function 1:4
    |}]

let%expect_test "imports, qualified names and opaque constructors" =
  bindings
    ~files:
      [
        ( "lib/money",
          "module Money\n\n\
           pub opaque type Money = Int\n\n\
           pub fn Money.zero() -> Money { Money(0) }\n" );
      ]
    {|import std/json
import lib/money.{Money}

fn f(text: String) -> Money {
  let v = json.parse(text)
  let n = json.Null
  Money.zero()
}
|};
  [%expect
    {|
    2:19 Money -> type lib/money lib/money
    4:12 String -> type std/prelude
    4:23 Money -> type lib/money
    5:11 json -> module 1:8
    5:16 parse -> function std/json
    5:22 text -> binding 4:6
    6:11 json -> module 1:8
    6:16 Null -> constructor std/json
    7:3 Money -> type lib/money
    7:9 zero -> function lib/money
    |}]

let%expect_test "an actor sees its header, fields, functions and State" =
  bindings
    {|actor Counter(start: Int) {
  state count: Int = start
  on bump() -> Int {
    tick()
    count
  }
  on upgrade(from old: Old) -> State {
    State { count: old.count }
  }
  fn tick() { count += 1 }
}

type Old = { count: Int }
|};
  [%expect
    {|
    1:22 Int -> type std/prelude
    2:16 Int -> type std/prelude
    2:22 start -> binding 1:15
    3:16 Int -> type std/prelude
    4:5 tick -> function 10:6
    5:5 count -> binding 2:9
    7:24 Old -> type 13:6
    7:32 State -> type -
    8:5 State -> type -
    8:13 count -> binding 2:9
    8:20 old -> binding 7:19
    10:15 count -> binding 2:9
    13:21 Int -> type std/prelude
    |}]

let%expect_test "extensions are visible where their module is imported (D0038)" =
  let path = "../../examples/string-ext.mori" in
  let r =
    Resolver.resolve
      ~read:(fun p -> Some (read_file p))
      ~root:"../../examples" ~path (read_file path)
  in
  let show (m : Program.module_) =
    Printf.printf "%s: %s\n" m.path
      (String.concat " " (List.map Def.signature (Program.visible_extensions m)))
  in
  show r.main;
  Option.iter show (Program.find_module r.program "lib/inflect");
  Option.iter show (Program.find_module r.program "std/prelude");
  [%expect
    {|
    string-ext: String.truncated(to:) String.plural() String.title_case() String.slug() Int.ordinal() Int.counted(_:)
    lib/inflect: String.plural() String.title_case() String.slug() Int.ordinal() Int.counted(_:)
    std/prelude: List.flatten() List.join(_:) List.sum() List.sum() List.sum() Dir.create() Dir.write(_:text:) Dir.write(_:bytes:) Dir.append(_:text:)
    |}]

(** {1 Fixes} *)

let apply text (edits : Diagnostic.edit list) =
  let edits = List.sort (fun (a : Diagnostic.edit) b -> compare b.span.start a.span.start) edits in
  List.fold_left
    (fun text (e : Diagnostic.edit) ->
      String.sub text 0 e.span.start ^ e.replacement
      ^ String.sub text e.span.stop (String.length text - e.span.stop))
    text edits

(* Applies the first fix of each diagnostic in the main file and resolves the result again,
   which must come back clean. *)
let check ?files text =
  let r = resolve ?files text in
  let mine = List.filter (fun (d : Diagnostic.t) -> d.span.file = r.main.src.id) r.diagnostics in
  let edits =
    List.concat_map
      (fun (d : Diagnostic.t) -> match d.fixes with fix :: _ -> fix.edits | [] -> [])
      mine
  in
  let fixed = apply text edits in
  let codes = List.map (fun (d : Diagnostic.t) -> d.code.id) mine in
  let left = List.map (fun (d : Diagnostic.t) -> d.code.id) (resolve ?files fixed).diagnostics in
  Printf.printf "%s ->\n%s%s\n" (String.concat "," codes) (String.trim fixed)
    (match left with [] -> "" | ids -> "\n   STILL " ^ String.concat "," ids)

let%expect_test "fixes leave code that resolves" =
  List.iter check
    [
      "fn f(length: Int) -> Int { lenght }\nlet z = nil\n";
      "fn f() -> Strng { \"\" }\n";
      "import std/jsn\n";
      "import std/http.{Reqest}\n";
      "let v = json.parse(\"1\")\n";
      "fn t(_ a: Int, from b: Int) {}\nt(1, form: 2)\nt(1, 2)\nt(from: 1, from: 2)\n";
      "fn put(_ k: Int, value: Int) {}\n\
       fn put(_ k: Int, _ v: Int) {}\n\
       let value = 1\n\
       put(1, value)\n";
      "type P = { width: Int, height: Int }\nlet p = P { width: 1, heigth: 2 }\n";
      "fn f() -> Int\nconst c: Int\nactor A {\n  on go()\n}\n";
      "let xs = [[1]]\nxs.map { it.map { it + 1 } + it }\n";
      "type T = | A\nfn T.go() -> T { self }\nfn T.stop(n: Int) -> T { self }\n";
      "let name = \"n\"\nprint(\"hi {name}\")\n";
      "/// Loud.\npub fn String.shout(self) -> String { self }\n";
      "type P = { x: Int }\n\
       extend P {\n\
      \  fn norm(self) -> Int { 0 }\n\
      \  fn zero() -> P { P { x: 0 } }\n\
       }\n";
      "var sum = 0\ncomptime for x in [1, 2] {\n  sum += x\n}\n";
    ];
  [%expect
    {|
    E0041,E0041 ->
    fn f(length: Int) -> Int { length }
    let z = None
    E0042 ->
    fn f() -> String { "" }
    E0043 ->
    import std/json
    E0044 ->
    import std/http.{Request}
    E0043 ->
    import std/json

    let v = json.parse("1")
    E0048,E0048,E0048 ->
    fn t(_ a: Int, from b: Int) {}
    t(1, from: 2)
    t(1, from: 2)
    t(1, from: 2)
    E0049 ->
    fn put(_ k: Int, value: Int) {}
    fn put(_ k: Int, _ v: Int) {}
    let value = 1
    put(1, value: value)
    E0050 ->
    type P = { width: Int, height: Int }
    let p = P { width: 1, height: 2 }
    E0052,E0052,E0052 ->
    fn f() -> Int { todo }
    const c: Int = todo
    actor A {
      on go() { todo }
    }
    E0053 ->
    let xs = [[1]]
    xs.map { x -> x.map { it + 1 } + x }
    E0054,E0054 ->
    type T = | A
    fn T.go(self) -> T { self }
    fn T.stop(self, n: Int) -> T { self }
    W0001 ->
    let name = "n"
    print("hi #{name}")
    E0055 ->
    /// Loud.
    extend String {
    pub fn shout(self) -> String { self }
    }
    E0055 ->
    type P = { x: Int }

      fn P.norm(self) -> Int { 0 }
      fn P.zero() -> P { P { x: 0 } }
    E0098 ->
    var sum = 0
    for x in [1, 2] {
      sum += x
    }
    |}]

let%expect_test "a header that does not match its file is fixed in that file" =
  let files = [ ("lib/inflect", "module Inflection\n"); ("lib/plain", "pub fn f() {}\n") ] in
  let r = resolve ~files "import lib/inflect\nimport lib/plain\n" in
  print_string (render r);
  [%expect
    {|
    error[E0056]: `lib/plain.mori` has no `module` header, so it cannot be imported
     --> /p/main.mori:2:8
      |
    2 | import lib/plain
      |        ^^^^^^^^^
      = note: a file without a header is a script, and only a module can be imported
      = help: add `module Plain`

    error[E0056]: the module in `lib/inflect.mori` is named `Inflection`
     --> /p/lib/inflect.mori:1:8
      |
    1 | module Inflection
      |        ^^^^^^^^^^ expected `Inflect`
      = note: a module's header names it after its file, in UpperCamelCase
      = help: name it `Inflect`
    |}]

(** {1 Robustness} *)

(* Deleting a span of a corpus file must never make the resolver raise. *)
let%test_unit "the resolver never raises on edited corpus files" =
  let files = Corpus_test.mori_files "../../examples" in
  let texts = List.map read_file files in
  let gen =
    QCheck2.Gen.(
      let* text = oneof_list texts in
      let n = String.length text in
      let* start = int_bound (n - 1) in
      let* len = int_bound 40 in
      return
        (String.sub text 0 start ^ String.sub text (min n (start + len)) (n - min n (start + len))))
  in
  QCheck2.Test.check_exn
    (QCheck2.Test.make ~count:400 ~name:"resolve never raises" gen (fun text ->
         ignore (resolve text);
         true))
