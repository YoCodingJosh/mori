Types and patterns.

Type arguments in angle brackets: one error for each outermost list, with a fix for
every bracket in it.

  $ cat > angles.mori <<'EOF'
  > fn first<T>(items: List<T>) -> T? { items.get(0) }
  > let index: Map<String, List<Int>> = %{}
  > EOF
  $ mori parse angles.mori > /dev/null
  error[E0027]: type arguments go in `[ ]`, not `< >`
   --> angles.mori:1:9
    |
  1 | fn first<T>(items: List<T>) -> T? { items.get(0) }
    |         ^^^
    = help: use `[` and `]`
  
  error[E0027]: type arguments go in `[ ]`, not `< >`
   --> angles.mori:1:24
    |
  1 | fn first<T>(items: List<T>) -> T? { items.get(0) }
    |                        ^^^
    = help: use `[` and `]`
  
  error[E0027]: type arguments go in `[ ]`, not `< >`
   --> angles.mori:2:15
    |
  2 | let index: Map<String, List<Int>> = %{}
    |               ^^^^^^^^^^^^^^^^^^^
    = help: use `[` and `]`
  
  [1]

Lowercase type names from other languages get the Mori name.

  $ cat > lower.mori <<'EOF'
  > fn double(n: int, flag: bool) -> string { "#{n * 2}" }
  > fn other(x: thing) -> Int { 1 }
  > EOF
  $ mori parse lower.mori > /dev/null
  error[E0021]: expected a type, found `int`
   --> lower.mori:1:14
    |
  1 | fn double(n: int, flag: bool) -> string { "#{n * 2}" }
    |              ^^^
    = note: type names are capitalized, such as `Int` or `List[String]`
    = help: write `Int`
  
  error[E0021]: expected a type, found `bool`
   --> lower.mori:1:25
    |
  1 | fn double(n: int, flag: bool) -> string { "#{n * 2}" }
    |                         ^^^^
    = note: type names are capitalized, such as `Int` or `List[String]`
    = help: write `Bool`
  
  error[E0021]: expected a type, found `string`
   --> lower.mori:1:34
    |
  1 | fn double(n: int, flag: bool) -> string { "#{n * 2}" }
    |                                  ^^^^^^
    = note: type names are capitalized, such as `Int` or `List[String]`
    = help: write `String`
  
  error[E0021]: expected a type, found `thing`
   --> lower.mori:2:13
    |
  2 | fn other(x: thing) -> Int { 1 }
    |             ^^^^^
    = note: type names are capitalized, such as `Int` or `List[String]`
  
  [1]

A missing type, and parentheses around a single type.

  $ cat > missing.mori <<'EOF'
  > fn f(x: ) -> Int { 1 }
  > fn g(x: (Int)) -> Int { 1 }
  > EOF
  $ mori parse missing.mori > /dev/null
  error[E0021]: expected a type, found `)`
   --> missing.mori:1:9
    |
  1 | fn f(x: ) -> Int { 1 }
    |         ^
  
  error[E0017]: expected `->` after a parenthesized type, found `)`
   --> missing.mori:2:14
    |
  2 | fn g(x: (Int)) -> Int { 1 }
    |              ^
  
  [1]

Patterns: a pattern in parentheses alone, a decimal, and a missing pattern.

  $ cat > patterns.mori <<'EOF'
  > let (total) = sum(prices)
  > match price {
  >   1.50d -> "cheap"
  >   -> "none"
  >   _ -> "other"
  > }
  > for in items { }
  > EOF
  $ mori parse patterns.mori > /dev/null
  error[E0020]: a tuple pattern needs two or more elements
   --> patterns.mori:1:5
    |
  1 | let (total) = sum(prices)
    |     ^^^^^^^
  
  error[E0020]: expected a pattern, found `1.50d`
   --> patterns.mori:3:3
    |
  3 |   1.50d -> "cheap"
    |   ^^^^^
  
  error[E0020]: expected a pattern, found `->`
   --> patterns.mori:4:3
    |
  4 |   -> "none"
    |   ^^
  
  error[E0020]: expected a pattern, found keyword `in`
   --> patterns.mori:7:5
    |
  7 | for in items { }
    |     ^^
  
  [1]

Binary patterns: a segment is a number, a name or `_`, with an optional kind.

  $ cat > bits.mori <<'EOF'
  > match packet {
  >   <<0xCA, "x", size: u16be>> -> 1
  >   <<kind: , rest: bytes(>> -> 2
  >   _ -> 3
  > }
  > EOF
  $ mori parse bits.mori > /dev/null
  error[E0020]: expected a segment: a number, a name or `_`, found a string
   --> bits.mori:2:11
    |
  2 |   <<0xCA, "x", size: u16be>> -> 1
    |           ^^^
  
  error[E0017]: expected a segment kind, such as `u8` or `bytes`, found `,`
   --> bits.mori:3:11
    |
  3 |   <<kind: , rest: bytes(>> -> 2
    |           ^
  
  error[E0018]: this `(` is never closed
   --> bits.mori:3:24
    |
  3 |   <<kind: , rest: bytes(>> -> 2
    |                        ^
    |                         - expected `)` here
    = help: insert `)`
  
  error[E0017]: expected a size: a number or a name, found `>>`
   --> bits.mori:3:25
    |
  3 |   <<kind: , rest: bytes(>> -> 2
    |                         ^^
  
  [1]
