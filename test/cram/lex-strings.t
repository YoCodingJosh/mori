An interpolated string is several tokens: a head, the expression's own tokens, a middle
for each further interpolation, and a tail. Inside `#{ }` the lexer counts braces, so a
map literal or a block can sit inside one, and a string can nest in it.

  $ cat > strings.mori <<'MORI'
  > print("hi #{name}, #{counts.get("forest", default: 0)} trees")
  > let json = "{#{pairs.join(", ")}}"
  > let both = "#{ %{ "a" => 1 }["a"] } and #{ { x -> x }(1) }"
  > let escapes = "\#{x} \"q\" \\ \t \u{e9}\u{1F332} 森"
  > let raw = r"C:\temp\n"
  > let day = ~d"2026-12-05"
  > comptime fn ~port(text: String)
  > MORI
  $ mori parse --tokens strings.mori
     1:1-1:6         lower print
     1:6-1:7         (
     1:7-1:13        string-head "hi "
     1:13-1:17       lower name
     1:17-1:22       string-middle ", "
     1:22-1:28       lower counts
     1:28-1:29       .
     1:29-1:32       lower get
     1:32-1:33       (
     1:33-1:41       string "forest"
     1:41-1:42       ,
     1:43-1:50       lower default
     1:50-1:51       :
     1:52-1:53       int 0
     1:53-1:54       )
     1:54-1:62       string-tail " trees"
     1:62-1:63       )
  nl 2:1-2:4         keyword let
     2:5-2:9         lower json
     2:10-2:11       =
     2:12-2:16       string-head "{"
     2:16-2:21       lower pairs
     2:21-2:22       .
     2:22-2:26       lower join
     2:26-2:27       (
     2:27-2:31       string ", "
     2:31-2:32       )
     2:32-2:35       string-tail "}"
  nl 3:1-3:4         keyword let
     3:5-3:9         lower both
     3:10-3:11       =
     3:12-3:15       string-head ""
     3:16-3:18       %{
     3:19-3:22       string "a"
     3:23-3:25       =>
     3:26-3:27       int 1
     3:28-3:29       }
     3:29-3:30       [
     3:30-3:33       string "a"
     3:33-3:34       ]
     3:35-3:43       string-middle " and "
     3:44-3:45       {
     3:46-3:47       lower x
     3:48-3:50       ->
     3:51-3:52       lower x
     3:53-3:54       }
     3:54-3:55       (
     3:55-3:56       int 1
     3:56-3:57       )
     3:58-3:60       string-tail ""
  nl 4:1-4:4         keyword let
     4:5-4:12        lower escapes
     4:13-4:14       =
     4:15-4:52       string "#{x} \"q\" \\ \t é🌲 森"
  nl 5:1-5:4         keyword let
     5:5-5:8         lower raw
     5:9-5:10        =
     5:11-5:23       raw "C:\\temp\\n"
  nl 6:1-6:4         keyword let
     6:5-6:8         lower day
     6:9-6:10        =
     6:11-6:25       sigil ~d "2026-12-05"
  nl 7:1-7:9         keyword comptime
     7:10-7:12       keyword fn
     7:13-7:14       ~
     7:14-7:18       lower port
     7:18-7:19       (
     7:19-7:23       lower text
     7:23-7:24       :
     7:25-7:31       upper String
     7:31-7:32       )
  nl 8:1-8:1         eof

A string that reaches the end of its line gets a fix that closes it. A raw string or a
sigil's string is held to the same rule.

  $ cat > unclosed.mori <<'MORI'
  > print("hello)
  > let raw = r"C:\temp
  > MORI
  $ mori parse --tokens unclosed.mori 2>&1 >/dev/null
  error[E0005]: this string has no closing quote
   --> unclosed.mori:1:7
    |
  1 | print("hello)
    |       ^^^^^^^
    = help: close the string
  
  error[E0005]: this string has no closing quote
   --> unclosed.mori:2:11
    |
  2 | let raw = r"C:\temp
    |           ^^^^^^^^^
    = help: close the string
  
  [1]

Unknown escapes get a fix that doubles the backslash; malformed Unicode escapes say
what is wrong with them.

  $ cat > escapes.mori <<'MORI'
  > let path = "C:\qux"
  > let bad = "\u1F332 \u{} \u{110000} \u{D800}"
  > MORI
  $ mori parse --tokens escapes.mori 2>&1 >/dev/null
  error[E0006]: `\q` is not an escape
   --> escapes.mori:1:15
    |
  1 | let path = "C:\qux"
    |               ^^
    = note: the escapes are `\"`, `\\`, `\n`, `\t`, `\r`, `\0`, `\#` and `\u{...}`
    = help: write `\\` for a backslash
  
  error[E0007]: `\u` must be followed by hex digits in braces
   --> escapes.mori:2:12
    |
  2 | let bad = "\u1F332 \u{} \u{110000} \u{D800}"
    |            ^^
    = note: a Unicode escape is hex digits in braces, such as `\u{e9}` for é
  
  error[E0007]: `\u{` must be followed by hex digits
   --> escapes.mori:2:20
    |
  2 | let bad = "\u1F332 \u{} \u{110000} \u{D800}"
    |                    ^^^
    = note: a Unicode escape is hex digits in braces, such as `\u{e9}` for é
  
  error[E0007]: `\u{110000}` is not a Unicode scalar value
   --> escapes.mori:2:25
    |
  2 | let bad = "\u1F332 \u{} \u{110000} \u{D800}"
    |                         ^^^^^^^^^^
    = note: a Unicode escape is hex digits in braces, such as `\u{e9}` for é
  
  error[E0007]: `\u{D800}` is not a Unicode scalar value
   --> escapes.mori:2:36
    |
  2 | let bad = "\u1F332 \u{} \u{110000} \u{D800}"
    |                                    ^^^^^^^^
    = note: a Unicode escape is hex digits in braces, such as `\u{e9}` for é
  
  [1]

An interpolation must close on its own line. The lexer ends the string there, so the
next line lexes normally.

  $ cat > interpolation.mori <<'MORI'
  > print("total: #{total")
  > let next = 1
  > MORI
  $ mori parse --tokens interpolation.mori
     1:1-1:6         lower print
     1:6-1:7         (
     1:7-1:17        string-head "total: "
     1:17-1:22       lower total
     1:22-1:24       string ")"
     1:24-1:24       string-tail ""
  nl 2:1-2:4         keyword let
     2:5-2:9         lower next
     2:10-2:11       =
     2:12-2:13       int 1
  nl 3:1-3:1         eof
  error[E0008]: this interpolation has no closing `}`
   --> interpolation.mori:1:15
    |
  1 | print("total: #{total")
    |               ^^
  
  error[E0005]: this string has no closing quote
   --> interpolation.mori:1:22
    |
  1 | print("total: #{total")
    |                      ^^
    = help: close the string
  
  [1]

A sigil is checked while compiling, so its string cannot interpolate.

  $ echo 'let home = ~u"https://example.com/#{user}"' > sigil.mori
  $ mori parse --tokens sigil.mori 2>&1 >/dev/null
  error[E0009]: a sigil's string cannot interpolate
   --> sigil.mori:1:35
    |
  1 | let home = ~u"https://example.com/#{user}"
    |                                   ^^
    = note: a sigil is checked while compiling, so its text must be fixed
    = help: write `\#{` for a literal `#{`
  
  [1]

Single quotes are a string in another language's style. A pair on one line becomes a
string token with a fix; a lone quote is skipped.

  $ cat > quotes.mori <<'MORI'
  > let separator = ','
  > let word = don't
  > MORI
  $ mori parse --tokens quotes.mori
     1:1-1:4         keyword let
     1:5-1:14        lower separator
     1:15-1:16       =
     1:17-1:20       string ","
  nl 2:1-2:4         keyword let
     2:5-2:9         lower word
     2:10-2:11       =
     2:12-2:15       lower don
     2:16-2:17       lower t
  nl 3:1-3:1         eof
  error[E0010]: Mori strings use double quotes
   --> quotes.mori:1:17
    |
  1 | let separator = ','
    |                 ^^^
    = note: there is no character type; a one-character string stands for a character
    = help: use double quotes
  
  error[E0010]: unexpected `'`; Mori strings use double quotes
   --> quotes.mori:2:15
    |
  2 | let word = don't
    |               ^
  
  [1]
