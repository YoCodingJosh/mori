(* The Markdown that doc comments are written in (D0158). *)

open Mori_doc

let link = function "Money.of" -> Some "#Money.of" | _ -> None
let show text = print_string (Markdown.html ~link text)

let%expect_test "blocks" =
  show
    "One line\n\
     and its next.\n\n\
     - first\n\
    \  goes on\n\
     - second\n\n\
     1. a\n\
     2. b\n\n\
     ## A part\n\
     ```\n\
     let x = 1 < 2\n\n\
     - not a list\n\
     ```\n\
     End.";
  [%expect
    {|
    <p>One line
    and its next.</p>
    <ul>
    <li>first
    goes on</li>
    <li>second</li>
    </ul>
    <ol>
    <li>a</li>
    <li>b</li>
    </ol>
    <h4>A part</h4>
    <pre><code>let x = 1 &lt; 2

    - not a list</code></pre>
    <p>End.</p>
    |}]

let%expect_test "examples are the ones `mori test` runs" =
  show "Doubles.\n> double(2)\n4\n> double(3)\n6\nAfter.\n\n> only a quotation";
  [%expect
    {|
    <p>Doubles.</p>
    <pre class="examples"><code><span class="example">double(2)</span>
    <span class="value">4</span>
    <span class="example">double(3)</span>
    <span class="value">6</span></code></pre>
    <p>After.</p>
    <p>&gt; only a quotation</p>
    |}]

let%expect_test "code, emphasis and links in a line" =
  show
    "`Money.of` and `other`, *soft*, **strong `x`**, snake_case_name, 2 * 3 * 4, \
     [web](https://a.b/c) [entry `x`](https://a.b) `open";
  [%expect
    {| <p><a href="#Money.of"><code>Money.of</code></a> and <code>other</code>, <em>soft</em>, <strong>strong <code>x</code></strong>, snake_case_name, 2 * 3 * 4, <a href="https://a.b/c">web</a> <a href="https://a.b">entry <code>x</code></a> `open</p> |}]

let%expect_test "nothing in a comment becomes markup of its own" =
  show
    "<script>alert(1)</script> `<b>` [x](javascript:alert(1)) [y](https://a.b/\"onclick=\"z) \
     **<i>**";
  [%expect
    {| <p>&lt;script&gt;alert(1)&lt;/script&gt; <code>&lt;b&gt;</code> [x](javascript:alert(1)) <a href="https://a.b/&quot;onclick=&quot;z">y</a> <strong>&lt;i&gt;</strong></p> |}]

let%expect_test "the first sentence, plain" =
  List.iter
    (fun text -> print_endline (Markdown.plain (Markdown.summary text)))
    [
      "A `Map.get` & *more*. Then this.";
      "Shows `a. b` whole, version 1.5 too";
      "Two\nlines. And";
      "> 1\n1";
      "";
    ];
  [%expect {|
    A Map.get & more.
    Shows a. b whole, version 1.5 too
    Two lines.
    |}]

let%test_unit "any text can be shown" =
  let marks =
    QCheck.Gen.oneof_list
      [ '<'; '&'; '>'; '`'; '*'; '_'; '['; ']'; '('; ')'; '.'; '-'; ' '; '\n'; 'a'; '1'; '#' ]
  in
  let text = QCheck.make ~print:Fun.id QCheck.Gen.(string_size ~gen:marks (0 -- 60)) in
  QCheck.Test.check_exn
    (QCheck.Test.make ~count:5000 ~name:"markdown" text (fun text ->
         ignore (Markdown.html ~link text);
         ignore (Markdown.plain (Markdown.summary text));
         true))
