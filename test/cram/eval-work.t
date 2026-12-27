A budget counts what built-ins do as well as calls and loop steps (D0167): 64 bytes of text to read
take a step, for example, and so does work that takes about as long. Without that, a plugin could
keep its host waiting for minutes in a few steps, since nothing else runs in the meantime. The
review's two plugins multiplied long numbers and matched a long text.

  $ cat > slow.mori <<'MORI'
  > let plugins = [
  >   "var x: BigInt = 3\nfor _ in 0..<24 { x = x * x }\nfor _ in 0..<900 { let _y = x * x }\n1",
  >   "let s = \"a\".repeat(1000000)\nfor _ in 0..<900 { let _m = /(?:a|a)*b/.find(s) }\n1",
  > ]
  > for code in plugins {
  >   let budget = Budget { reductions: 1_000, bytes: 64_000_000 }
  >   print("#{Mori.eval[Int](code, caps: [], budget)}")
  > }
  > MORI
  $ mori run slow.mori
  Err(OutOfBudget(1000 reductions))
  Err(OutOfBudget(1000 reductions))

Every kind of built-in whose work grows is charged. None of these could finish within its budget,
however few steps of its own it takes; one that did, or that ended in another way, would be shown.

  $ cat > work.mori <<'MORI'
  > // Each plugin repeats one built-in on a large value a million times.
  > let text = "let s = \"ab\".repeat(100_000)\nlet t = \"ab\".repeat(100_000)\n"
  > let list = "let xs = (0..<20_000).to_list()\nlet ys = (0..<20_000).to_list()\n"
  > let words = "let ws = (0..<10_000).map { \"word \#{it}\" }\nlet nested = [ws, ws]\n"
  > let map = "let m = Map.from_list((0..<10_000).map { (it, it) })\nlet n = Map.from_list((0..<10_000).map { (it, it) })\n"
  > let big = "let b: BigInt = 3 ** 100_000\nlet c: BigInt = 7 ** 30_000\n"
  > let decimal = "let d = 1.5d ** 5_000\nlet e = 2.5d ** 5_000\n"
  > let json = "import std/json\nlet doc = json.encode((0..<5_000).to_list())\nlet digits = \"7\".repeat(20_000)\n"
  > let far = "let tiny = 1.5d ** 1_000_000\nlet one = 1d\n"
  > let cases = [
  >   (text, ["s.length()", "s.upper()", "s.trim()", "s == t", "s < t", "s.chars()", "s.split(\"a\")", "s.replace(\"a\", with: \"xyz\")", "s.lines()", "s.take(90_000)", "s.starts_with(t)", "s.to_utf8().to_hex()", "\"\#{s}!\"", "\"\#{[s]}\"", "s =~ /(?:a|b)*c/", "/ab/.find_all(s)", "s.scan(/ab/)", "s.replace(matches: /b/) { \"c\" }", "s.to_int()", "[s, s].contains(\"\#{t}!\")", "[s, t].join(t)"]),
  >   (list, ["xs.reversed()", "xs == ys", "xs < ys", "xs.contains(-1)", "xs.index_of(-1)", "xs.sum()", "xs.max()", "xs.sorted_by { -it }", "xs.enumerate()", "xs.zip(ys)", "xs.drop(1)", "[xs, ys].flatten()", "\"\#{xs}\"", "xs.map { it }", "xs.group_by { it % 7 }"]),
  >   (words, ["ws.join(\", \")", "ws.sorted_by { it }", "nested == [ws, ws]", "ws.max()", "Map.from_list([(ws, 1)])"]),
  >   (map, ["m == n", "m.keys()", "m.entries()", "\"\#{m}\""]),
  >   (big, ["b * b", "b / c", "b % c", "b + b", "b == b + 1", "\"\#{b}\"", "-b", "c ** 5"]),
  >   (decimal, ["d * e", "d / e", "d + e", "d < e", "\"\#{d}\"", "d.to_fixed(9_000)"]),
  >   (far, ["one + tiny", "\"\#{tiny}\""]),
  >   (json, ["json.parse(doc)", "json.decode[List[Int]](doc)", "json.encode([doc])", "json.decode[BigInt](digits)", "json.decode[Decimal](digits)", "digits.to_decimal()"]),
  > ]
  > let budget = Budget { reductions: 500_000, bytes: 64_000_000 }
  > var stopped = 0
  > for (setup, ops) in cases {
  >   for op in ops {
  >     let code = "#{setup}for _ in 0..<1_000_000 { let _r = #{op} }\n1"
  >     let result = "#{Mori.eval[Int](code, caps: [], budget)}"
  >     if result == "Err(OutOfBudget(500000 reductions))" {
  >       stopped += 1
  >     } else {
  >       print("#{op}: #{result}")
  >     }
  >   }
  > }
  > print("#{stopped} ran out of reductions")
  > MORI
  $ mori run work.mori
  67 ran out of reductions

Skipping text means reading it, so these pay for what they skip as well as for what they give.

  $ cat > skipping.mori <<'MORI'
  > for op in ["drop", "drop_last"] {
  >   let code = "let s = \"a\".repeat(100_000)\nfor _ in 0..<200 { let _y = s.#{op}(99_999) }\n1"
  >   let budget = Budget { reductions: 10_000, bytes: 64_000_000 }
  >   print("#{op}: #{Mori.eval[Int](code, caps: [], budget)}")
  > }
  > MORI
  $ mori run skipping.mori
  drop: Err(OutOfBudget(10000 reductions))
  drop_last: Err(OutOfBudget(10000 reductions))

A value that holds one list many times is small, and takes for ever to compare or to write. It is
charged as it is gone through, so it stops too.

  $ cat > shared.mori <<'MORI'
  > let nest = "type Tree =\n  | Leaf\n  | Two(Tree, Tree)\n  derive(Eq, Show)\nfn grow(_ n: Int) -> Tree {\n  var t = Leaf\n  for _ in 0..<n { t = Two(t, t) }\n  t\n}\nlet a = grow(60)\nlet b = grow(60)\n"
  > for op in ["if a == b { 1 } else { 0 }", "\"\#{a}\".length()"] {
  >   let budget = Budget { reductions: 100_000, bytes: 64_000_000 }
  >   print("#{Mori.eval[Int]("#{nest}#{op}", caps: [], budget)}")
  > }
  > MORI
  $ mori run shared.mori
  Err(OutOfBudget(100000 reductions))
  Err(OutOfBudget(100000 reductions))

Code with room to spare gives what it always did.

  $ cat > fits.mori <<'MORI'
  > let code = "let x: BigInt = 3 ** 1_000\n\"\#{x % 1_000_007} \#{\"ab\".repeat(1_000).length()}\""
  > print("#{Mori.eval[String](code, caps: [], budget: Budget { reductions: 10_000, bytes: 1_000_000 })}")
  > MORI
  $ mori run fits.mori
  Ok("297623 2000")
