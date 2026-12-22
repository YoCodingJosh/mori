After a syntax error the parser records an error node, skips to the end of the
statement or the closing bracket, and goes on, so one run reports every mistake and
the rest of the file still parses.

A call missing its `)` ends at the next line that starts with a keyword, and the
statements after it parse as usual.

  $ cat > call.mori <<'EOF'
  > fn main() {
  >   let total = sum(prices, tax
  >   let shown = "#{total}"
  >   print(shown)
  > }
  > EOF
  $ mori parse call.mori
  (fn main
    (params)
    (body (let total (call sum prices tax)) (let shown (str "" total "")) (call print shown)))
  error[E0018]: this `(` is never closed
   --> call.mori:2:18
    |
  2 |   let total = sum(prices, tax
    |                  ^
    |                              - expected `)` here
    = help: insert `)`
  
  [1]

Each broken statement is reported once, and the next line starts afresh.

  $ cat > lines.mori <<'EOF'
  > let a = 1 2
  > let b = (3 +)
  > let c = [1, , 2]
  > let d = a + b
  > EOF
  $ mori parse lines.mori
  (let a 1)
  (let b (paren (+ 3 <error>)))
  (let c (list 1 <error> 2))
  (let d (+ a b))
  error[E0022]: expected the end of the statement, found `2`
   --> lines.mori:1:11
    |
  1 | let a = 1 2
    |           ^
    = note: a newline ends a statement; there are no `;` separators
  
  error[E0019]: expected an expression, found `)`
   --> lines.mori:2:13
    |
  2 | let b = (3 +)
    |             ^
  
  error[E0019]: expected an expression, found `,`
   --> lines.mori:3:13
    |
  3 | let c = [1, , 2]
    |             ^
  
  [1]

An error inside one function leaves the next function whole.

  $ cat > functions.mori <<'EOF'
  > fn broken(x: Int) -> Int {
  >   let y = x +* 2
  >   y
  > }
  > 
  > fn fine(x: Int) -> Int { x * 2 }
  > EOF
  $ mori parse functions.mori
  (fn broken (params (x Int)) (-> Int) (body (let y (+ x (* <error> 2))) y))
  (fn fine (params (x Int)) (-> Int) (body (* x 2)))
  error[E0019]: expected an expression, found `*`
   --> functions.mori:2:14
    |
  2 |   let y = x +* 2
    |              ^
  
  [1]

A stray closing brace is reported, and the items after it still parse.

  $ cat > stray.mori <<'EOF'
  > fn a() { 1 }
  > }
  > fn b() { 2 }
  > EOF
  $ mori parse stray.mori
  (fn a (params) (body 1))
  (fn b (params) (body 2))
  error[E0017]: unexpected `}`, which closes nothing
   --> stray.mori:2:1
    |
  2 | }
    | ^
  
  [1]

A body left open at the end of the file is closed, with the error at its `{`.

  $ cat > open.mori <<'EOF'
  > fn h() {
  >   let x = 1
  > EOF
  $ mori parse open.mori
  (fn h (params) (body (let x 1)))
  error[E0018]: this `{` is never closed
   --> open.mori:1:8
    |
  1 | fn h() {
    |        ^
  2 |   let x = 1
    |            - expected `}` here
    = help: insert `}`
  
  [1]

Lexical and syntax errors are reported together, in file order.

  $ printf 'let a = "open\nlet b = (1 +\nlet c = 3\n' > mixed.mori
  $ mori parse mixed.mori > /dev/null
  error[E0005]: this string has no closing quote
   --> mixed.mori:1:9
    |
  1 | let a = "open
    |         ^^^^^
    = help: close the string
  
  error[E0018]: this `(` is never closed
   --> mixed.mori:2:9
    |
  2 | let b = (1 +
    |         ^
    |             - expected `)` here
    = help: insert `)`
  
  error[E0019]: expected an expression, found keyword `let`
   --> mixed.mori:2:13
    |
  2 | let b = (1 +
    |             ^
  
  [1]

Brackets left open inside each other are each reported, and their fixes close them in
order.

  $ cat > nested.mori <<'EOF'
  > let total = sum(prices.map({ it * rate(tax
  > let shown = total
  > EOF
  $ mori parse nested.mori
  (let total (call sum (call (. prices map) (block (* it (call rate tax)) (let shown total)))))
  error[E0018]: this `(` is never closed
   --> nested.mori:1:16
    |
  1 | let total = sum(prices.map({ it * rate(tax
    |                ^
  2 | let shown = total
    |                  - expected `)` here
    = help: insert `)`
  
  error[E0018]: this `(` is never closed
   --> nested.mori:1:27
    |
  1 | let total = sum(prices.map({ it * rate(tax
    |                           ^
  2 | let shown = total
    |                  - expected `)` here
    = help: insert `)`
  
  error[E0018]: this `{` is never closed
   --> nested.mori:1:28
    |
  1 | let total = sum(prices.map({ it * rate(tax
    |                            ^
  2 | let shown = total
    |                  - expected `}` here
    = help: insert `}`
  
  error[E0018]: this `(` is never closed
   --> nested.mori:1:39
    |
  1 | let total = sum(prices.map({ it * rate(tax
    |                                       ^
    |                                           - expected `)` here
    = help: insert `)`
  
  [1]

A longer file with a mistake in each of three functions: each is reported once, and
everything else parses.

  $ cat > report.mori <<'EOF'
  > module Report
  > 
  > import std/json
  > 
  > /// Totals a list of prices.
  > pub fn total(prices: List[Decimal]) -> Decimal {
  >   var sum = 0.00d
  >   for price in prices { sum += price }
  >   sum
  > }
  > 
  > pub fn average(prices: List[Decimal]) -> Decimal? {
  >   return None if prices.is_empty()
  >   Some(total(prices) / prices.length().to_decimal(
  > }
  > 
  > pub fn label(count: Int) -> String {
  >   match count {
  >     0 -> "none"
  >     _ => "#{count} prices"
  >   }
  > }
  > 
  > pub fn summary(prices: List[Decimal]) -> json.Value {
  >   let count = prices.length() let sum = total(prices)
  >   json.object(%{ "count" => count, "sum" => sum })
  > }
  > EOF
  $ mori parse report.mori > /dev/null
  error[E0018]: this `(` is never closed
    --> report.mori:14:7
     |
  14 |   Some(total(prices) / prices.length().to_decimal(
     |       ^
     |                                                   - expected `)` here
     = help: insert `)`
  
  error[E0018]: this `(` is never closed
    --> report.mori:14:50
     |
  14 |   Some(total(prices) / prices.length().to_decimal(
     |                                                  ^
     |                                                   - expected `)` here
     = help: insert `)`
  
  error[E0030]: expected `->`, found `=>`
    --> report.mori:20:7
     |
  20 |     _ => "#{count} prices"
     |       ^^
     = note: match arms and block parameters use `->`; `=>` is only for map entries
     = help: write `->`
  
  error[E0022]: expected the end of the statement, found keyword `let`
    --> report.mori:25:31
     |
  25 |   let count = prices.length() let sum = total(prices)
     |                               ^^^
     = note: a newline ends a statement; there are no `;` separators
  
  [1]

What other languages write out of habit gets the edit that makes it Mori: elements with no
commas between their lines, and match arms that end with one or share a line.

  $ cat > habits.mori <<'MORI'
  > let sizes = [
  >   1
  >   2,
  >   (3)
  > ]
  > fn first(_ xs: List[Int]) -> Int {
  >   match xs.get(0) {
  >     Some(x) -> x,
  >     None -> 0,
  >   }
  > }
  > fn second(_ x: Int?) -> Int {
  >   match x { Some(n) -> n  None -> 0 }
  > }
  > let add = { x: Int -> x + 1 }
  > MORI
  $ mori parse habits.mori
  (let sizes (list 1 2 (paren 3)))
  (fn first
    (params (_ xs (List Int)))
    (-> Int)
    (body (match (call (. xs get) 0) (arm (Some x) x) (arm None 0))))
  (fn second (params (_ x (? Int))) (-> Int) (body (match x (arm (Some n) n) (arm None 0))))
  (let add (record (x Int)))
  error[E0017]: expected `,` or `]`, found `2`
   --> habits.mori:2:4
    |
  2 |   1
    |    ^
    = help: add a `,`
  
  error[E0022]: a match arm does not end with a `,`
   --> habits.mori:8:17
    |
  8 |     Some(x) -> x,
    |                 ^
    = note: each match arm is on a line of its own, with nothing after it
    = help: remove the `,`
  
  error[E0022]: a match arm does not end with a `,`
   --> habits.mori:9:14
    |
  9 |     None -> 0,
    |              ^
    = note: each match arm is on a line of its own, with nothing after it
    = help: remove the `,`
  
  error[E0022]: this match arm is on the same line as the last
    --> habits.mori:13:27
     |
  13 |   match x { Some(n) -> n  None -> 0 }
     |                           ^^^^
     = note: each match arm is on a line of its own, with nothing after it
     = help: start a new line
  
  error[E0017]: expected `,` or `}`, found `->`
    --> habits.mori:15:20
     |
  15 | let add = { x: Int -> x + 1 }
     |                    ^^
     = note: a block's parameters are written without types, as in `{ x -> x + 1 }`
  
  [1]

A keyword used as a name is reported once, where the name is made. What uses it is no further
mistake.

  $ cat > keywords.mori <<'MORI'
  > type Event = { type: String, on: Bool }
  > var state = 1
  > state = state + 1
  > fn show(_ type: Event) -> String { type.type }
  > for test in [1, 2] { print("#{state + test}") }
  > MORI
  $ mori check keywords.mori
  error[E0017]: `type` is a keyword, so it cannot be a field name
   --> keywords.mori:1:16
    |
  1 | type Event = { type: String, on: Bool }
    |                ^^^^
    = note: choose another name; only a label may be a keyword (D0056)
  
  error[E0017]: `on` is a keyword, so it cannot be a field name
   --> keywords.mori:1:30
    |
  1 | type Event = { type: String, on: Bool }
    |                              ^^
    = note: choose another name; only a label may be a keyword (D0056)
  
  error[E0020]: `state` is a keyword, so it cannot be a value's name
   --> keywords.mori:2:5
    |
  2 | var state = 1
    |     ^^^^^
    = note: choose another name; only a label may be a keyword (D0056)
  
  error[E0020]: `test` is a keyword, so it cannot be a value's name
   --> keywords.mori:5:5
    |
  5 | for test in [1, 2] { print("#{state + test}") }
    |     ^^^^
    = note: choose another name; only a label may be a keyword (D0056)
  
  [1]

A long line in the head of an `if` is only a long line.

  $ { printf 'if f { x -> x'; for i in $(seq 6000); do printf ' + x'; done; echo ' } { }'; } > long.mori
  $ mori check long.mori 2>&1 | grep -c '^error\[E0107\]'
  1

A constant's capitalized name is one error, however often the file uses it, and its fix
renames every use, those in strings too. There is none when the new name is already
something else's.

  $ cat > constants.mori <<'MORI'
  > const MAX_SIZE: Int = 10
  > const DefaultName = "x"
  > const TYPE = 4
  > const twice: Int = MAX_SIZE * 2
  > 
  > fn fits(_ n: Int) -> Bool { n < MAX_SIZE && n < twice }
  > 
  > print("#{fits(TYPE)} #{MAX_SIZE} #{DefaultName}")
  > MORI
  $ mori check constants.mori
  error[E0017]: a constant's name starts with a lowercase letter, found `MAX_SIZE`
   --> constants.mori:1:7
    |
  1 | const MAX_SIZE: Int = 10
    |       ^^^^^^^^
    = note: a capitalized name is a type or a constructor
    = help: name it `max_size`
  
  error[E0017]: a constant's name starts with a lowercase letter, found `DefaultName`
   --> constants.mori:2:7
    |
  2 | const DefaultName = "x"
    |       ^^^^^^^^^^^
    = note: a capitalized name is a type or a constructor
    = help: name it `default_name`
  
  error[E0017]: a constant's name starts with a lowercase letter, found `TYPE`
   --> constants.mori:3:7
    |
  3 | const TYPE = 4
    |       ^^^^
    = note: a capitalized name is a type or a constructor
  
  [1]
  $ mori check --json constants.mori | grep replacement
              "replacement": "max_size"
              "replacement": "max_size"
              "replacement": "max_size"
              "replacement": "max_size"
              "replacement": "default_name"
              "replacement": "default_name"
