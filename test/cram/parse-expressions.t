Expression errors. Most come with a fix; `mori parse --json` shows the edits.

  $ cat > ops.mori <<'EOF'
  > let inside = 0 <= x < width
  > let r = 0..count
  > let high = mask >> 4
  > let low = bits << 2 + 1
  > EOF
  $ mori parse ops.mori > /dev/null
  error[E0024]: comparisons do not chain
   --> ops.mori:1:21
    |
  1 | let inside = 0 <= x < width
    |                     ^
    = note: `a < b < c` would compare a `Bool` with `c`
    = help: compare each pair, joined with `&&`
  
  error[E0025]: `..` is not a range operator
   --> ops.mori:2:10
    |
  2 | let r = 0..count
    |          ^^
    = note: `..` only starts the base of a record update: `{ ..point, x: 0 }`
    = help: stop before the end: `..<`
    = help: include the end: `..=`
  
  error[E0026]: Mori has no `>>` operator
   --> ops.mori:3:17
    |
  3 | let high = mask >> 4
    |                 ^^
    = note: `<<` and `>>` delimit binary literals; shifts are methods (D0006)
    = help: call `.shr(...)`
  
  error[E0026]: Mori has no `<<` operator
   --> ops.mori:4:16
    |
  4 | let low = bits << 2 + 1
    |                ^^
    = note: `<<` and `>>` delimit binary literals; shifts are methods (D0006)
    = help: call `.shl(...)`
  
  [1]

So are the operators other languages have for an integer's bits, and the fix keeps what the
operator applied to (D0129).

  $ cat > bits.mori <<'MORI'
  > let low = word & 0xFF
  > let both = a + 1 | b ^ c
  > let none = ~(low)
  > let address = &low
  > MORI
  $ mori parse bits.mori
  (let low <error>)
  (let both <error>)
  (let none <error>)
  (let address <error>)
  error[E0026]: Mori has no `&` operator
   --> bits.mori:1:16
    |
  1 | let low = word & 0xFF
    |                ^
    = note: an integer's bits are methods (D0129)
    = note: `&&` joins two `Bool`s
    = help: call `.bit_and(...)`
  
  error[E0026]: Mori has no `|` operator
   --> bits.mori:2:18
    |
  2 | let both = a + 1 | b ^ c
    |                  ^
    = note: an integer's bits are methods (D0129)
    = note: `||` joins two `Bool`s
    = help: call `.bit_or(...)`
  
  error[E0026]: Mori has no `^` operator
   --> bits.mori:2:22
    |
  2 | let both = a + 1 | b ^ c
    |                      ^
    = note: an integer's bits are methods (D0129)
    = note: `**` raises to a power
    = help: call `.bit_xor(...)`
  
  error[E0026]: Mori has no `~` operator
   --> bits.mori:3:12
    |
  3 | let none = ~(low)
    |            ^
    = note: an integer's bits are methods (D0129)
    = help: call `.bit_not()`
  
  error[E0019]: expected an expression, found `&`
   --> bits.mori:4:15
    |
  4 | let address = &low
    |               ^
  
  [1]

A missing operand, element or condition.

  $ cat > missing.mori <<'EOF'
  > let ratio = (done +) / total
  > let items = [1, , 2]
  > if { go() }
  > EOF
  $ mori parse missing.mori > /dev/null
  error[E0019]: expected an expression, found `)`
   --> missing.mori:1:20
    |
  1 | let ratio = (done +) / total
    |                    ^
  
  error[E0019]: expected an expression, found `,`
   --> missing.mori:2:17
    |
  2 | let items = [1, , 2]
    |                 ^
  
  error[E0019]: expected an expression, found `{`
   --> missing.mori:3:4
    |
  3 | if { go() }
    |    ^
  
  [1]

`try`, `send` and `async` take a message send; `?` belongs outside the parentheses.

  $ cat > send.mori <<'EOF'
  > let value = try store.get(key)?
  > send counter
  > let task = async compute(1)
  > EOF
  $ mori parse send.mori > /dev/null
  error[E0028]: `try` takes a message send, such as `ref.name(args)`
   --> send.mori:1:17
    |
  1 | let value = try store.get(key)?
    |                 ^^^^^^^^^^^^^^^
    |             --- this needs a message send
    = help: apply `?` to the result of the send
  
  error[E0028]: `send` takes a message send, such as `ref.name(args)`
   --> send.mori:2:6
    |
  2 | send counter
    |      ^^^^^^^
    | ---- this needs a message send
  
  error[E0028]: `async` takes a message send, such as `ref.name(args)`
   --> send.mori:3:18
    |
  3 | let task = async compute(1)
    |                  ^^^^^^^^^^
    |            ----- this needs a message send
  
  [1]

Only a place can be assigned to.

  $ cat > place.mori <<'EOF'
  > total() = 0
  > items.first()?.count += 1
  > var n = 0
  > n += 1
  > EOF
  $ mori parse place.mori > /dev/null
  error[E0029]: this cannot be assigned to
   --> place.mori:1:1
    |
  1 | total() = 0
    | ^^^^^^^
    = note: a place is a `var` binding, a `state` field or `self`, followed by any `[...]` or `.field`
  
  error[E0029]: this cannot be assigned to
   --> place.mori:2:1
    |
  2 | items.first()?.count += 1
    | ^^^^^^^^^^^^^^^^^^^^
    = note: a place is a `var` binding, a `state` field or `self`, followed by any `[...]` or `.field`
  
  [1]

A tuple needs two or more elements, and a stray piece in an interpolation is
reported where it starts.

  $ cat > tuple.mori <<'EOF'
  > let one = (1,)
  > let s = "a #{x y} b"
  > EOF
  $ mori parse tuple.mori > /dev/null
  error[E0019]: a tuple needs two or more elements
   --> tuple.mori:1:11
    |
  1 | let one = (1,)
    |           ^^^^
  
  error[E0017]: expected `}` to end the interpolation, found `y`
   --> tuple.mori:2:16
    |
  2 | let s = "a #{x y} b"
    |                ^
  
  [1]

The fixes in JSON, for tools that apply them.

  $ echo 'let r = 0..10' > range.mori
  $ mori parse --json range.mori | grep -E '"(code|title|replacement)"'
      "code": "E0025",
      "title": "range without `<` or `=`",
          "title": "stop before the end: `..<`",
              "replacement": "..<"
          "title": "include the end: `..=`",
              "replacement": "..="

A map literal written as JSON writes it gets a fix for each `:`.

  $ echo 'let ages = %{ "ada": 36, "alan": 41 }' > map.mori
  $ mori parse map.mori
  (let ages (map (=> "ada" 36) (=> "alan" 41)))
  error[E0017]: expected `=>` between a key and its value, found `:`
   --> map.mori:1:20
    |
  1 | let ages = %{ "ada": 36, "alan": 41 }
    |                    ^
    = help: write `=>`
  
  error[E0017]: expected `=>` between a key and its value, found `:`
   --> map.mori:1:32
    |
  1 | let ages = %{ "ada": 36, "alan": 41 }
    |                                ^
    = help: write `=>`
  
  [1]
