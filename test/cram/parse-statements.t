Statement errors. A newline ends a statement, so two on one line are an error, and an
`else` on its own line has no `if`.

  $ cat > two.mori <<'EOF'
  > let width = 4 let height = 3
  > while ready { step() }
  > EOF
  $ mori parse two.mori > /dev/null
  error[E0022]: expected the end of the statement, found keyword `let`
   --> two.mori:1:15
    |
  1 | let width = 4 let height = 3
    |               ^^^
    = note: a newline ends a statement; there are no `;` separators
  
  error[E0022]: expected the end of the statement, found `ready`
   --> two.mori:2:7
    |
  2 | while ready { step() }
    |       ^^^^^
    = note: Mori has no `while`; `for` is the only loop (D0020)
  
  [1]

  $ cat > else.mori <<'EOF'
  > if ready {
  >   start()
  > }
  > else {
  >   wait()
  > }
  > if a { 1 }
  > else if b { 2 }
  > EOF
  $ mori parse else.mori > /dev/null
  error[E0034]: `else` must follow the `}` on the same line
   --> else.mori:4:1
    |
  4 | else {
    | ^^^^
    = note: a newline after `}` ends the `if` (D0001)
    = help: move `else` up after the `}`
  
  error[E0034]: `else` must follow the `}` on the same line
   --> else.mori:8:1
    |
  8 | else if b { 2 }
    | ^^^^
    = note: a newline after `}` ends the `if` (D0001)
    = help: move `else` up after the `}`
  
  [1]

`=` in a condition, with a fix that compares.

  $ cat > cond.mori <<'EOF'
  > if x = 1 { print("one") }
  > EOF
  $ mori parse cond.mori > /dev/null
  error[E0017]: expected `{`, found `=`
   --> cond.mori:1:6
    |
  1 | if x = 1 { print("one") }
    |      ^
    = note: `=` binds or assigns; a condition compares with `==`
    = help: compare with `==`
  
  [1]

`=>` instead of `->`, in a match arm and a block. A missing `->` is reported, and the
arm still parses.

  $ cat > arms.mori <<'EOF'
  > let doubled = numbers.map { n => n * 2 }
  > match shape {
  >   Circle(r) => r
  >   Square(s) s
  > }
  > EOF
  $ mori parse arms.mori
  (let doubled (call-block (. numbers map) (block (params n) (* n 2))))
  (match shape (arm (Circle r) r) (arm (Square s) s))
  error[E0030]: expected `->`, found `=>`
   --> arms.mori:1:31
    |
  1 | let doubled = numbers.map { n => n * 2 }
    |                               ^^
    = note: match arms and block parameters use `->`; `=>` is only for map entries
    = help: write `->`
  
  error[E0030]: expected `->`, found `=>`
   --> arms.mori:3:13
    |
  3 |   Circle(r) => r
    |             ^^
    = note: match arms and block parameters use `->`; `=>` is only for map entries
    = help: write `->`
  
  error[E0017]: expected `->` after the pattern, found `s`
   --> arms.mori:4:13
    |
  4 |   Square(s) s
    |             ^
  
  [1]

A module holds items only.

  $ cat > module.mori <<'EOF'
  > module Pricing
  > 
  > let rate = 0.2
  > rate * 2
  > const ok = 0.2
  > EOF
  $ mori parse module.mori > /dev/null
  error[E0023]: a module holds only items; this statement belongs in a function
   --> module.mori:3:1
    |
  3 | let rate = 0.2
    | ^^^^^^^^^^^^^^
    = note: a file without a `module` header is a script, which may hold statements (D0012)
  
  error[E0023]: a module holds only items; this statement belongs in a function
   --> module.mori:4:1
    |
  4 | rate * 2
    | ^^^^^^^^
    = note: a file without a `module` header is a script, which may hold statements (D0012)
  
  [1]

`return` takes a value only on its own line, so the `1` below is a statement of its
own. `panic` needs parentheses.

  $ cat > jumps.mori <<'EOF'
  > fn f() -> Int {
  >   return
  >     1
  >   panic "no"
  > }
  > EOF
  $ mori parse jumps.mori
  (fn f (params) (-> Int) (body (return) 1 (panic <error>)))
  error[E0017]: expected `(`, found a string
   --> jumps.mori:4:9
    |
  4 |   panic "no"
    |         ^^^^
  
  [1]

A `for` without `in`, and a conditional expression written with `?` and `:`.

  $ cat > loops.mori <<'EOF'
  > for item items { print(item) }
  > let sign = x > 0 ? 1 : -1
  > EOF
  $ mori parse loops.mori > /dev/null
  error[E0017]: expected keyword `in`, found `items`
   --> loops.mori:1:10
    |
  1 | for item items { print(item) }
    |          ^^^^^
  
  error[E0022]: expected the end of the statement, found `1`
   --> loops.mori:2:20
    |
  2 | let sign = x > 0 ? 1 : -1
    |                    ^
    = note: `?` passes an error up; a conditional is written `if c { a } else { b }`
  
  [1]

A trailing block in a head, with the body's brace after it on the same line. The first
brace would open the body (D0003), so the block is read as the call's and reported, and
the fix puts the call in parentheses. A head whose block is already in parentheses is fine,
and one whose block spans lines, or that has no brace after it, is left to the usual rule.

  $ cat > heads.mori <<'EOF'
  > if values.any { it == 1 } {
  >   print("one")
  > }
  > for v in values.filter { it > 1 } {
  >   print(v)
  > }
  > match ready && values.find { it == 2 } {
  >   _ -> ()
  > }
  > if xs.fold(0) { a, b -> a + b } {
  > }
  > if (values.any { it == 1 }) {
  > }
  > for v in values.filter({ it > 1 }) {
  > }
  > EOF
  $ mori parse heads.mori > /dev/null
  error[E0107]: a trailing block in the head of an `if`, `for` or `match` needs parentheses
   --> heads.mori:1:15
    |
  1 | if values.any { it == 1 } {
    |               ^ this `{` would open the body
    = note: the first `{` at the top level of a head opens the body, so a block there must be inside parentheses (D0003)
    = help: put the call in parentheses
  
  error[E0107]: a trailing block in the head of an `if`, `for` or `match` needs parentheses
   --> heads.mori:4:24
    |
  4 | for v in values.filter { it > 1 } {
    |                        ^ this `{` would open the body
    = note: the first `{` at the top level of a head opens the body, so a block there must be inside parentheses (D0003)
    = help: put the call in parentheses
  
  error[E0107]: a trailing block in the head of an `if`, `for` or `match` needs parentheses
   --> heads.mori:7:28
    |
  7 | match ready && values.find { it == 2 } {
    |                            ^ this `{` would open the body
    = note: the first `{` at the top level of a head opens the body, so a block there must be inside parentheses (D0003)
    = help: put the call in parentheses
  
  error[E0107]: a trailing block in the head of an `if`, `for` or `match` needs parentheses
    --> heads.mori:10:15
     |
  10 | if xs.fold(0) { a, b -> a + b } {
     |               ^ this `{` would open the body
     = note: the first `{` at the top level of a head opens the body, so a block there must be inside parentheses (D0003)
     = help: put the call in parentheses
  
  [1]

Each fix opens a parenthesis before the call and closes one after its block.

  $ mori parse --json heads.mori | grep -o '"replacement": *"[()]"' |
  >   tr -d ' ' | sort | uniq -c | sed 's/^ *//'
  4 "replacement":"("
  4 "replacement":")"

A newline ends the value of a `const` or `state` too. A declaration after it on the line is read as
usual, and the fix moves it down. Anything else there is skipped. A closing brace may follow.

  $ cat > values.mori <<'MORI'
  > const a = 1 pub const b = a
  > const c = 3 print("#{a}")
  > const d = [
  >   4,
  > ] // the end
  > actor Counter {
  >   state x: Int = 0 state y: Int = 1
  >   state z: Int = 2 z
  > }
  > actor Small { state x: Int = b }
  > MORI
  $ mori check values.mori
  error[E0022]: expected the end of the line after a constant, found keyword `pub`
   --> values.mori:1:13
    |
  1 | const a = 1 pub const b = a
    |             ^^^
    = note: a newline ends its value; there are no `;` separators
    = help: start a new line
  
  error[E0022]: expected the end of the statement, found `print`
   --> values.mori:2:13
    |
  2 | const c = 3 print("#{a}")
    |             ^^^^^
    = note: a newline ends a statement; there are no `;` separators
  
  error[E0022]: expected the end of the line after a state field, found keyword `state`
   --> values.mori:7:20
    |
  7 |   state x: Int = 0 state y: Int = 1
    |                    ^^^^^
    = note: a newline ends its value; there are no `;` separators
    = help: start a new line
  
  error[E0022]: expected the end of the statement, found `z`
   --> values.mori:8:20
    |
  8 |   state z: Int = 2 z
    |                    ^
    = note: a newline ends a statement; there are no `;` separators
  
  [1]
  $ mori parse --json values.mori | grep -c '"replacement": *"\\n"'
  2
